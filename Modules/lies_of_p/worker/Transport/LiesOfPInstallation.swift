import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

#if canImport(Darwin)
typealias LiesOfPExecutableIdentity = ExecutableUUIDProof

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
        guard let proof = ExecutableUUIDProof.read(executable, cpu: CPU_TYPE_ARM64, reusing: accepted),
              proof.uuid == uuid else {
            accepted = nil
            throw Self.incompatible
        }
        let hit = proof == accepted
        accepted = proof
        return Verification(identity: proof, cacheHit: hit)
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
    private let build: [String: Any]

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
        self.build = build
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

    /// The installed game when it is not the supported build.
    func unsupportedBuild(_ install: SteamBundleInstall) -> String? {
        (try? verify(install.executable)) == nil ? install.build(like: build) : nil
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
