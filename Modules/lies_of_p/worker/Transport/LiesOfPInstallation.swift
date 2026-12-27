import Foundation
#if canImport(Darwin)
import Darwin
import MachO
import MachO.dyld.utils
#endif

#if canImport(Darwin)
/// A verification belongs to one regular file at one canonical pathname.
/// Nanosecond change time catches writes even when modification time is
/// deliberately restored; generation/birth time also distinguish inode reuse.
/// Capture through the descriptor whose UUID is checked, not a prior path read.
struct LiesOfPExecutableIdentity: Equatable {
    let url: URL
    private let stamp: [String]

    private init?(url: URL, info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        self.url = url
        stamp = [String(info.st_dev), String(info.st_ino), String(info.st_gen), String(info.st_size),
                 String(info.st_mode), String(info.st_birthtimespec.tv_sec), String(info.st_birthtimespec.tv_nsec),
                 String(info.st_ctimespec.tv_sec), String(info.st_ctimespec.tv_nsec),
                 String(info.st_mtimespec.tv_sec), String(info.st_mtimespec.tv_nsec)]
    }

    static func canonical(_ executable: URL) -> URL {
        executable.resolvingSymlinksInPath().standardizedFileURL
    }

    static func capture(_ fd: Int32, at url: URL) -> Self? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return Self(url: url, info: info)
    }

    /// The filename still names the exact unchanged descriptor identity.
    /// Do not let a replacement inode (even with identical size and mtime),
    /// a symlink retarget, or a concurrent write inherit old verification.
    func isCurrent(at executable: URL) -> Bool {
        guard Self.canonical(executable) == url else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && Self(url: url, info: info) == self
    }
}

/// Compatibility follows the Direct modules' executable UUID contract.
/// Signing or other authorized local modifications need not preserve the
/// stock executable digest. The identity fence still prevents a live process
/// adopting any replacement on disk; the shared bootstrap verifies its live
/// main image independently.
final class LiesOfPExecutableVerifier {
    struct Verification {
        let identity: LiesOfPExecutableIdentity
        let cacheHit: Bool
        var buildWarnings: [String] = []

        func isCurrent(at executable: URL) -> Bool { identity.isCurrent(at: executable) }
    }

    private let uuid: UUID
    private var accepted: LiesOfPExecutableIdentity?
    private static let incompatible = WorkerFailure("incompatible", "liesOfP.error.incompatible")

    init(uuid: UUID) { self.uuid = uuid }

    func verify(_ executable: URL) throws -> Verification {
        var success = false
        defer { if !success { accepted = nil } }
        let url = LiesOfPExecutableIdentity.canonical(executable)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Self.incompatible }
        defer { Darwin.close(fd) }
        guard let before = LiesOfPExecutableIdentity.capture(fd, at: url),
              before.isCurrent(at: executable) else { throw Self.incompatible }
        let hit = accepted == before
        if !hit {
            guard Self.arm64UUID(fd) == uuid else { throw Self.incompatible }
        }
        guard LiesOfPExecutableIdentity.capture(fd, at: url) == before,
              before.isCurrent(at: executable) else { throw Self.incompatible }
        accepted = before
        success = true
        return Verification(identity: before, cacheHit: hit)
    }

    private static func arm64UUID(_ fd: Int32) -> UUID? {
        var id: UUID?
        let result = macho_for_each_slice_in_fd(fd) { header, _, size, stop in
            var cursor = MemoryLayout<mach_header_64>.size
            guard size >= cursor, header.pointee.magic == MH_MAGIC_64,
                  header.pointee.cputype == CPU_TYPE_ARM64 else { return }
            stop.pointee = true
            guard header.pointee.filetype == MH_EXECUTE else { return }
            let end = cursor + Int(header.pointee.sizeofcmds)
            guard end <= size else { return }
            let bytes = UnsafeRawPointer(header)
            for _ in 0..<header.pointee.ncmds {
                guard cursor + MemoryLayout<load_command>.size <= end else { return }
                let command = bytes.loadUnaligned(fromByteOffset: cursor, as: load_command.self)
                let length = Int(command.cmdsize)
                guard length >= MemoryLayout<load_command>.size, cursor + length <= end else { return }
                if command.cmd == LC_UUID, length == MemoryLayout<uuid_command>.size {
                    id = UUID(uuid: bytes.loadUnaligned(fromByteOffset: cursor, as: uuid_command.self).uuid)
                    return
                }
                cursor += length
            }
        }
        return result == 0 ? id : nil
    }
}
#endif

/// Steam opens the game normally. Runtime build provenance and the shared
/// preparation service are independent of the launch route.
struct LiesOfPInstallation {
    let probe: BackendTargetProbe
    let helper: URL
    let uuid: UUID
    let version: String
    private let steamLaunch: WorkerSteamLaunch
    #if canImport(Darwin)
    private let verifier: LiesOfPExecutableVerifier
    #endif
    private let appID: String
    private let executableName: String
    private let bundleIdentifier: String
    private let home: URL
    private let dataDirectory: URL
    private let originalSHA256: String
    private let steamBuild: String

    init(manifest: URL, home: URL, dataDirectory: URL) throws {
        let spec = try BackendFiles.moduleManifest(at: manifest)
        guard let target = spec["targetApplication"] as? [String: Any],
              let name = target["processName"] as? String,
              let bundleID = target["bundleIdentifier"] as? String,
              let steam = spec["steamAppId"] as? String, !steam.isEmpty,
              steam.utf8.allSatisfy({ (48...57).contains($0) }),
              let build = spec["supportedBuild"] as? [String: Any],
              build["architecture"] as? String == "arm64",
              let uuid = (build["uuid"] as? String).flatMap(UUID.init(uuidString:)),
              let hash = build["originalExecutableSHA256"] as? String,
              let version = build["buildVersion"] as? String, !version.isEmpty,
              let steamBuild = build["steamBuildID"] as? String, !steamBuild.isEmpty else {
            throw BackendTargetError.invalidManifest
        }
        self.home = home
        self.dataDirectory = dataDirectory
        self.uuid = uuid
        self.version = version
        self.steamBuild = steamBuild
        originalSHA256 = hash.lowercased()
        #if canImport(Darwin)
        verifier = LiesOfPExecutableVerifier(uuid: uuid)
        #endif
        appID = steam
        executableName = name
        bundleIdentifier = bundleID
        helper = manifest.deletingLastPathComponent().appendingPathComponent("native/libMGTLiesOfP.dylib")
        let probe = try BackendTargetProbe(targetApplication: target)
        self.probe = probe
        steamLaunch = WorkerSteamLaunch(manifest: spec, probe: probe)
    }

    private func resolve(executable: URL? = nil) -> SteamBundleInstall? {
        let install = SteamBundleInstall.resolve(home: home, appID: appID, directory: "Lies of P",
                                                  appName: "LiesofP.app", executableName: executableName,
                                                  bundleID: bundleIdentifier, selectedExecutable: executable)
        guard install.matches(executableName: executableName, bundleID: bundleIdentifier) else { return nil }
        if let executable, TrainerTargetExecutable(install.executable.path).url != TrainerTargetExecutable(executable.path).url {
            return nil
        }
        return install
    }

    var steam: SteamBundleInstall? { resolve() }

    func launch() throws {
        guard steam != nil else { throw WorkerFailure("not_installed", "liesOfP.error.notInstalled") }
        try steamLaunch.open()
    }

    #if canImport(Darwin)
    private func signature(_ install: SteamBundleInstall) -> DebugSignaturePreparation {
        DebugSignaturePreparation(install: install, directory: dataDirectory, bundleIdentifier: bundleIdentifier,
                                  executableName: executableName, supportedUUID: uuid.uuidString,
                                  supportedOriginalSHA256: originalSHA256,
                                  extraEntitlements: [[
                                    "com.apple.security.cs.allow-unsigned-executable-memory",
                                    "com.apple.security.cs.disable-executable-page-protection",
                                  ]])
    }

    // Shared Direct eligibility is checked independently against the live
    // process. Repair only admits a verified matching backup, not an
    // externally signed executable with no matching preparation record.
    static func canPrepareSignature(_ state: LiesOfPPreparationState) -> Bool {
        state == .stock || state == .repair
    }

    static func canRestoreSignature(_ state: LiesOfPPreparationState) -> Bool {
        state == .prepared || state == .repair
    }

    func verify(_ executable: URL) throws -> LiesOfPExecutableVerifier.Verification {
        #if arch(arm64)
        guard let install = resolve(executable: executable) else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        let warnings = try verifyMetadata(install)
        var result = try verifier.verify(executable)
        guard try verifyMetadata(install) == warnings, result.isCurrent(at: executable) else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        result.buildWarnings = warnings
        return result
        #else
        throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        #endif
    }

    /// Known conflicting version/build identity is not supported. A lost
    /// Steam manifest is diagnostic only, as with the other Direct modules:
    /// the exact known bundle version and ARM64 image UUID remain required.
    private func verifyMetadata(_ install: SteamBundleInstall) throws -> [String] {
        let plist = install.bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleShortVersionString"] as? String == version else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        let metadata = SteamBundleInstall.metadata(at: install.manifest)
        return try Self.buildWarnings(metadata, appID: appID, build: steamBuild)
    }

    static func buildWarnings(_ metadata: [String: Any], appID: String, build: String) throws -> [String] {
        let foundApp = metadata["appid"] as? String ?? ""
        let foundBuild = metadata["buildid"] as? String ?? ""
        guard foundApp.isEmpty || foundApp == appID,
              foundBuild.isEmpty || foundBuild == build else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        if foundApp == appID, foundBuild == build { return [] }
        return ["Steam build metadata unavailable; executable UUID and bundle version verified."]
    }

    func preparationState(for install: SteamBundleInstall) -> LiesOfPPreparationState {
        // This state is only for reversible, explicitly requested stopped
        // maintenance. A shared record is never required for live attach.
        guard (try? verify(install.executable)) != nil else { return .conflict }
        let state = signature(install).inspect().state
        return LiesOfPPreparationState(rawValue: state.rawValue) ?? .conflict
    }

    func prepare(restore: Bool) throws {
        let stopped = {
            guard try !probe.isRunning() else {
                throw WorkerFailure("game_running", "host.backend.error.gameRunning",
                                    arguments: [WorkerConfiguration.displayName])
            }
        }
        try stopped()
        guard let install = steam else { throw WorkerFailure("not_installed", "liesOfP.error.notInstalled") }
        let verified = try verify(install.executable)
        let prep = signature(install)
        let state = LiesOfPPreparationState(rawValue: prep.inspect().state.rawValue) ?? .conflict
        guard restore ? Self.canRestoreSignature(state) : Self.canPrepareSignature(state) else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        if restore {
            try prep.restore(restoreOther: {
                guard verified.isCurrent(at: install.executable) else {
                    throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
                }
                return false
            }, stopped: stopped)
        } else {
            try prep.prepare(beforeChange: { needsBackup, supported in
                guard (!needsBackup || supported), verified.isCurrent(at: install.executable) else {
                    throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
                }
            }, stopped: stopped)
        }
    }

    func endpoint(for target: BackendTarget) throws -> MailboxEndpoint {
        try .forTarget(target, tag: "lop", game: uuid, helperFile: helper, cpu: CPU_TYPE_ARM64)
    }
    #endif
}
