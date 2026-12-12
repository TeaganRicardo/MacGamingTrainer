import Foundation
import MachO
import MachO.dyld.utils

/// Detached observations use the selected executable first. A Steam build update
/// is advisory; matching the supported Intel slice is the game's compatibility rule.
struct HadesPresence {
    struct Observation {
        var lifetime: ProcessLifetime?
        var status = "disconnected"
        var version = ""
        var warnings: [String]?

        func reply(preferences: [String: Any], recovery: [String: Any]?, error: Bool = false) -> WorkerReply {
            let pid = lifetime?.pid
            var state = HadesPreferences.detached(preferences)
            state["pid"] = pid as Any
            state["version"] = version
            state["releaseMetadataWarnings"] = error ? warnings ?? [] : warnings
            state["recovery"] = recovery as Any
            let requiresRestart = recovery != nil && (recovery?["outcome"] as? String == "unavailable" ||
                pid == nil || (recovery?["pid"] as? NSNumber)?.int32Value == pid)
            state["status"] = requiresRestart ? "restart_required" : status
            let target: [String: Any] = pid.map { ["kind": "process", "pid": $0] } ?? ["kind": "observation"]
            return WorkerReply(state, target: target)
        }
    }

    private let home: URL
    private let probe: BackendTargetProbe
    private let appID: String
    private let executableName: String
    private let supportedVersion: String
    private let supportedSteamBuild: String
    private let supportedUUID: String

    init(manifest: URL, home: URL) throws {
        let fields = try BackendFiles.json(Data(contentsOf: manifest))
        guard let target = fields["targetApplication"] as? [String: Any],
              let build = fields["supportedBuild"] as? [String: Any],
              let id = fields["steamAppId"] as? String, let name = target["processName"] as? String,
              let version = build["contentBuildInfo"] as? String, let steam = build["steamBuildID"] as? String,
              let uuid = build["uuid"] as? String else { throw BackendTargetError.invalidManifest }
        self.home = home
        probe = try BackendTargetProbe(targetApplication: target)
        appID = id
        executableName = name
        supportedVersion = version
        supportedSteamBuild = steam
        supportedUUID = uuid.uppercased()
    }

    func observe() throws -> Observation {
        var selected: Observation?
        do {
            let target = try probe.locate { candidate in selected = inspect(candidate) }
            if target != nil, let selected { return selected }
        } catch BackendTargetError.ambiguous {
            var result = inspect(nil)
            result.status = "disconnected"
            return result
        }
        return inspect(nil)
    }

    private func inspect(_ target: BackendTarget?) -> Observation {
        let path = target?.executable.url
        let active = path.flatMap { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? $0 : nil }
        let install = SteamBundleInstall.resolve(home: home, appID: appID, directory: "Hades",
                                                appName: "Game.macOS.app", executableName: executableName,
                                                selectedExecutable: active)
        let exists = (try? install.executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        var result = Observation(lifetime: target?.lifetime)
        if exists {
            let file = install.bundle.appendingPathComponent("Contents/Resources/Content/buildinfo.txt")
            if let text = try? Data(contentsOf: file) {
                result.version = String(decoding: text, as: UTF8.self).split(whereSeparator: \.isNewline)
                    .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
            }
        }
        if active != nil {
            let build = SteamBundleInstall.metadata(at: install.manifest)["buildid"] as? String ?? ""
            var warnings = [String]()
            if result.version != supportedVersion {
                warnings.append("contentBuildInfo \(result.version.isEmpty ? "?" : result.version) != \(supportedVersion)")
            }
            if !build.isEmpty && build != supportedSteamBuild {
                warnings.append("steamBuildID \(build) != \(supportedSteamBuild)")
            }
            result.warnings = warnings
            if !exists || Self.intelUUID(install.executable) != supportedUUID { result.status = "incompatible" }
        } else if target == nil {
            result.status = exists ? "not_running" : "not_installed"
        }
        return result
    }

    // Let dyld select slices, including universal files. Read only the Intel load
    // commands; this never executes the image or creates a debugger session.
    static func intelUUID(_ executable: URL) -> String? {
        var id: String?
        _ = macho_for_each_slice(executable.path) { header, _, size, stop in
            var cursor = MemoryLayout<mach_header_64>.size
            guard size >= cursor, header.pointee.magic == MH_MAGIC_64,
                  header.pointee.cputype == CPU_TYPE_X86_64 else { return }
            stop.pointee = true
            let end = cursor + Int(header.pointee.sizeofcmds)
            guard end <= size else { return }
            let bytes = UnsafeRawPointer(header)
            for _ in 0..<header.pointee.ncmds {
                guard cursor + MemoryLayout<load_command>.size <= end else { return }
                let command = bytes.loadUnaligned(fromByteOffset: cursor, as: load_command.self)
                let length = Int(command.cmdsize)
                guard length >= MemoryLayout<load_command>.size, cursor + length <= end else { return }
                if command.cmd == LC_UUID, length == MemoryLayout<uuid_command>.size {
                    id = UUID(uuid: bytes.loadUnaligned(fromByteOffset: cursor, as: uuid_command.self).uuid).uuidString
                    return
                }
                cursor += length
            }
        }
        return id
    }
}
