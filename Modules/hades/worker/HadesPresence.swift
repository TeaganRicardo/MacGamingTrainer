import Foundation
import MachO

/// Detached observations use the selected executable first. A Steam build update
/// is advisory; matching the supported Intel slice is the game's compatibility rule.
struct HadesPresence {
    struct Build {
        let bundle: URL
        let selected: Bool
        let uniqueInstallation: Bool
        let steam: String
        let uuid: String?
        let mismatch: String?
        let name: String
        let warnings: [String]
    }

    struct Observation {
        var lifetime: ProcessLifetime?
        var status = "disconnected"
        var version = ""
        var executable: URL?
        var ambiguous = false
        var build: Build?
        var warnings: [String]?

        // Diagnostics may report an installed fallback when the selected
        // executable disappeared. Only an inspected selection can own a lease.
        var verifiedTarget: BackendTarget? {
            guard !ambiguous, let lifetime, let executable, let build, build.selected,
                  build.uuid != nil, build.mismatch == nil else { return nil }
            return BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable(executable.path))
        }

        /// Detached authority is only the unique verified install, not a
        /// save, guessed process, or an old native owner.
        var metricAcquisition: String? {
            guard !ambiguous, let build, let uuid = build.uuid, build.mismatch == nil else { return nil }
            if lifetime == nil {
                guard !build.selected, build.uniqueInstallation, status == "not_running" else { return nil }
            } else if verifiedTarget == nil { return nil }
            return build.bundle.resolvingSymlinksInPath().path + ":" + uuid
        }

        func reply(preferences: [String: Any], recovery: [String: Any]?, error: Bool = false) -> WorkerReply {
            let pid = lifetime?.pid
            var state = HadesPreferences.detached(preferences)
            state["pid"] = pid as Any
            state["version"] = version
            state["releaseMetadataWarnings"] = error ? warnings ?? [] : warnings
            // An unreadable image proves no other build while the game is closed.
            state["unsupportedBuild"] = build.flatMap {
                $0.mismatch != nil && ($0.uuid != nil || status == "incompatible") ? $0.name : nil
            }
            state["recovery"] = recovery as Any
            let requiresRestart = recovery != nil && recovery?["outcome"] as? String != "unconfirmed" &&
                (recovery?["outcome"] as? String == "unavailable" ||
                pid == nil || (recovery?["pid"] as? NSNumber)?.int32Value == pid)
            state["status"] = requiresRestart ? "restart_required" : status
            let target: [String: Any] = pid.map { ["kind": "process", "pid": $0] } ?? ["kind": "observation"]
            return WorkerReply(state, target: target)
        }
    }

    private let home: URL
    private let probe: BackendTargetProbe
    private let appID: String
    let steamLaunch: WorkerSteamLaunch
    private let executableName: String
    let supportedBuild: [String: Any]
    private let supportedVersion: String
    private let supportedSteamBuild: String
    private let supportedUUID: String

    init(manifest: URL, home: URL) throws {
        let fields = try BackendFiles.moduleManifest(at: manifest)
        guard let target = fields["targetApplication"] as? [String: Any],
              let build = fields["supportedBuild"] as? [String: Any],
              let id = fields["steamAppId"] as? String, let name = target["processName"] as? String,
              let version = build["contentBuildInfo"] as? String, let steam = build["steamBuildID"] as? String,
              let uuid = build["uuid"] as? String else { throw BackendTargetError.invalidManifest }
        self.home = home
        probe = try BackendTargetProbe(targetApplication: target)
        appID = id
        steamLaunch = WorkerSteamLaunch(manifest: fields, probe: probe)
        executableName = name
        supportedBuild = build
        supportedVersion = version
        supportedSteamBuild = steam
        supportedUUID = uuid.uppercased()
    }

    func observe(diagnostics: Bool = false) throws -> Observation {
        var selected: Observation?
        do {
            let target = try probe.locate { candidate in selected = inspect(candidate, diagnostics: diagnostics) }
            if target != nil, let selected { return selected }
        } catch BackendTargetError.ambiguous {
            var result = inspect(nil, diagnostics: diagnostics)
            result.ambiguous = true
            result.status = "disconnected"
            return result
        }
        return inspect(nil, diagnostics: diagnostics)
    }

    private func inspect(_ target: BackendTarget?, diagnostics: Bool) -> Observation {
        let path = target?.executable.url
        let active = path.flatMap { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? $0 : nil }
        let install = SteamBundleInstall.resolve(home: home, appID: appID, directory: "Hades",
                                                appName: "Game.macOS.app", executableName: executableName,
                                                selectedExecutable: active, verifyUniqueness: target == nil)
        let exists = (try? install.executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        var result = Observation(lifetime: target?.lifetime, executable: path)
        if exists {
            let file = install.bundle.appendingPathComponent("Contents/Resources/Content/buildinfo.txt")
            if let text = try? Data(contentsOf: file) {
                result.version = String(decoding: text, as: UTF8.self).split(whereSeparator: \.isNewline)
                    .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
            }
        }
        if exists && (active != nil || diagnostics || install.uniqueInstallation) {
            let build = SteamBundleInstall.metadata(at: install.manifest)["buildid"] as? String ?? ""
            var warnings = [String]()
            if result.version != supportedVersion {
                warnings.append("contentBuildInfo \(result.version.isEmpty ? "?" : result.version) != \(supportedVersion)")
            }
            if !build.isEmpty && build != supportedSteamBuild {
                warnings.append("steamBuildID \(build) != \(supportedSteamBuild)")
            }
            let uuid = install.sliceUUID(cpu: CPU_TYPE_X86_64)
            let mismatch = uuid == supportedUUID ? nil : "uuid \(uuid ?? "?") != \(supportedUUID)"
            if active != nil { result.warnings = warnings }
            result.build = Build(bundle: install.bundle, selected: active != nil, uniqueInstallation: install.uniqueInstallation, steam: build,
                                 uuid: uuid, mismatch: mismatch, name: install.build(like: supportedBuild), warnings: warnings)
        }
        if active != nil && (!exists || result.build?.mismatch != nil) {
            result.status = "incompatible"
        } else if target == nil {
            result.status = exists ? "not_running" : "not_installed"
        }
        return result
    }
}
