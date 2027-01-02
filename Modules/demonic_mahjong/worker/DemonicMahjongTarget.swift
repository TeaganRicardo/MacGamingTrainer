import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

/// A recorded build is development evidence, not a native session or permission
/// to enable gameplay. Discovery never starts the game or installs a helper.
final class DemonicMahjongTarget {
    enum Status: String { case absent, unknown, unsupported, incompatible, verified }
    private let probe: BackendTargetProbe
    private let launcher: WorkerSteamLaunch
    let version: String
    let uuid: UUID
    private let hashes: [String: String]
    private let build: [String: Any]
    private let appID: String
    private let bundleID: String
    private let executableName: String
    private let stockHash: String
    private let dataDirectory: URL

    #if canImport(Darwin)
    private struct Proof {
        let owner: ProcessLifetime
        let executable: ExecutableUUIDProof
        let files: [URL: RegularFileIdentity]
    }
    // Only a positively verified different lifetime may replace this proof.
    // An observation refusal/temporary absence cannot attest new files for a
    // process that might still own the old mapped image.
    private var verified: Proof?
    private var installedProof: (ExecutableUUIDProof, [URL: RegularFileIdentity])?
    #endif

    init(manifestURL: URL, dataDirectory: URL) throws {
        let manifest = try BackendFiles.moduleManifest(at: manifestURL)
        guard let target = manifest["targetApplication"] as? [String: Any],
              let build = manifest["supportedBuild"] as? [String: Any],
              build["architecture"] as? String == "arm64",
              let version = build["buildVersion"] as? String,
              let appID = manifest["steamAppId"] as? String,
              let bundleID = target["bundleIdentifier"] as? String,
              let executableName = target["processName"] as? String,
              let stockHash = build["originalExecutableSHA256"] as? String,
              let uuid = (build["uuid"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw BackendTargetError.invalidManifest
        }
        let resource = manifestURL.deletingLastPathComponent()
            .appendingPathComponent("demonic_mahjong.installed_source_hashes.json")
        let evidence = try BackendFiles.json(Data(contentsOf: resource))
        guard let files = evidence["files"] as? [String: String], !files.isEmpty else {
            throw BackendTargetError.invalidManifest
        }
        probe = try BackendTargetProbe(targetApplication: target)
        launcher = WorkerSteamLaunch(manifest: manifest, probe: probe)
        self.version = version
        self.uuid = uuid
        hashes = files
        self.appID = appID
        self.bundleID = bundleID
        self.executableName = executableName
        self.stockHash = stockHash
        self.build = build
        self.dataDirectory = dataDirectory
    }

    #if canImport(Darwin)
    private enum BuildFailure: Error { case unsupported, incompatible }

    private func verify(_ target: BackendTarget) throws -> Proof {
        var cpu = proc_archinfo()
        let size = Int32(MemoryLayout.size(ofValue: cpu))
        guard proc_pidinfo(target.lifetime.pid, PROC_PIDARCHINFO, 0, &cpu, size) == size,
              cpu.p_cputype == CPU_TYPE_ARM64 else { throw BuildFailure.unsupported }

        let executable = target.executable.url
        if let verified, verified.owner.same(target.lifetime) {
            guard verified.executable.isCurrent(at: executable),
                  verified.files.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) else {
                throw BuildFailure.incompatible
            }
            return verified
        }
        let (proof, files) = try verifyInstalled(target.executable)
        return Proof(owner: target.lifetime, executable: proof, files: files)
    }

    private func verifyInstalled(_ target: TrainerTargetExecutable) throws -> (ExecutableUUIDProof, [URL: RegularFileIdentity]) {
        let executable = target.url
        if let installedProof, installedProof.0.isCurrent(at: executable),
           installedProof.1.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) {
            return installedProof
        }
        guard let proof = ExecutableUUIDProof.read(executable, cpu: CPU_TYPE_ARM64),
              proof.uuid == uuid, let bundle = target.bundle else { throw BuildFailure.incompatible }
        let contents = bundle.appendingPathComponent("Contents")
        var files: [URL: RegularFileIdentity] = [:]
        for (path, hash) in hashes {
            let file = contents.appendingPathComponent(path)
            guard let identity = RegularFileIdentity.at(file),
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  saveHash(data) == hash,
                  RegularFileIdentity.at(file) == identity else { throw BuildFailure.incompatible }
            files[file] = identity
        }
        guard proof.isCurrent(at: executable),
              files.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) else { throw BuildFailure.incompatible }
        installedProof = (proof, files)
        return (proof, files)
    }

    private func locate() throws -> BackendTarget? {
        var proof: Proof?
        let target = try probe.locate { proof = try verify($0) }
        if let target, let proof {
            guard proof.executable.isCurrent(at: target.executable.url),
                  proof.files.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) else {
                throw BuildFailure.incompatible
            }
            verified = proof
        }
        return target
    }

    func current(_ target: BackendTarget) -> Bool {
        guard let verified, verified.owner.same(target.lifetime),
              let observed = try? probe.observedApplication(),
              observed.lifetime.same(target.lifetime),
              observed.bundle == target.executable.bundle,
              target.currentLifetime() != nil else { return false }
        return verified.executable.isCurrent(at: target.executable.url)
            && verified.files.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value })
    }
    private func installation() -> SteamBundleInstall? {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        let install = SteamBundleInstall.resolve(home: URL(fileURLWithPath: home), appID: appID,
            directory: "DemonicMahjong", appName: "Demonic Mahjong.app", executableName: executableName,
            bundleID: bundleID)
        return install.matches(executableName: executableName, bundleID: bundleID) ? install : nil
    }

    private func signature(_ install: SteamBundleInstall) -> DebugSignaturePreparation {
        DebugSignaturePreparation(install: install, directory: dataDirectory, bundleIdentifier: bundleID,
            executableName: executableName, supportedUUID: uuid.uuidString, supportedOriginalSHA256: stockHash,
            extraEntitlements: [[
                "com.apple.security.cs.allow-unsigned-executable-memory",
                "com.apple.security.cs.disable-executable-page-protection",
            ]])
    }

    #endif

    func preparationState() -> String {
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation() else { return "absent" }
        guard (try? verifyInstalled(TrainerTargetExecutable(install.executable.path))) != nil else {
            return "incompatible"
        }
        return signature(install).inspect().state.rawValue
        #else
        return "unsupported"
        #endif
    }

    /// The installed or running game when it is not the supported build.
    func unsupportedBuild(_ status: Status) -> String? {
        #if canImport(Darwin) && arch(arm64)
        guard status == .incompatible || status == .absent else { return nil }
        let install = installation()
        if status == .absent {
            guard let install, (try? verifyInstalled(TrainerTargetExecutable(install.executable.path))) == nil else { return nil }
        }
        return install?.build(like: build) ?? ""
        #else
        return nil
        #endif
    }

    func maintenanceAvailability() -> (prepare: Bool, restore: Bool) {
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation(),
              (try? verifyInstalled(TrainerTargetExecutable(install.executable.path))) != nil else {
            return (false, false)
        }
        let state = signature(install).inspect().state
        return (state == .stock || state == .repair, state == .prepared || state == .repair)
        #else
        return (false, false)
        #endif
    }

    func launchAvailable() -> Bool {
        #if canImport(Darwin)
        return installation() != nil
        #else
        return false
        #endif
    }

    func launch() throws {
        #if canImport(Darwin)
        guard launchAvailable() else {
            throw WorkerFailure("not_installed", "demonicMahjong.status.notInstalled")
        }
        #endif
        try launcher.open()
    }

    func prepare(restore: Bool) throws {
        #if canImport(Darwin) && arch(arm64)
        let stopped = {
            guard try !self.probe.isRunning() else {
                throw WorkerFailure("game_running", "host.backend.error.gameRunning",
                                    arguments: [WorkerConfiguration.displayName])
            }
        }
        try stopped()
        guard let install = installation() else {
            throw WorkerFailure("not_installed", "demonicMahjong.status.absent")
        }
        let verified: (ExecutableUUIDProof, [URL: RegularFileIdentity])
        do { verified = try verifyInstalled(TrainerTargetExecutable(install.executable.path)) }
        catch { throw WorkerFailure("incompatible", "demonicMahjong.status.incompatible") }
        let signature = signature(install)
        let state = signature.inspect().state
        guard restore ? (state == .prepared || state == .repair) : (state == .stock || state == .repair) else {
            throw WorkerFailure("incompatible", "demonicMahjong.status.incompatible")
        }
        func current() throws {
            guard verified.0.isCurrent(at: install.executable),
                  verified.1.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) else {
                throw WorkerFailure("incompatible", "demonicMahjong.status.incompatible")
            }
        }
        if restore {
            try signature.restore(restoreOther: { try current(); return false }, stopped: stopped)
        } else {
            try signature.prepare(beforeChange: { needsBackup, supported in
                guard !needsBackup || supported else {
                    throw WorkerFailure("incompatible", "demonicMahjong.status.incompatible")
                }
                try current()
            }, stopped: stopped)
        }
        #else
        throw WorkerFailure("not_ready", "demonicMahjong.status.unsupported")
        #endif
    }

    func discover() throws -> (Status, BackendTarget?) {
        #if canImport(Darwin)
        do {
            if let target = try locate() { return (.verified, target) }
            return (.absent, nil)
        } catch BuildFailure.unsupported {
            return (.unsupported, nil)
        } catch BuildFailure.incompatible {
            return (.incompatible, nil)
        } catch let failure as BackendTargetError {
            throw failure // Preserve the shared exact target/refusal explanation.
        } catch {
            return (.unknown, nil)
        }
        #else
        return (.unknown, nil)
        #endif
    }

    // An already accepted independent setting/release does not require
    // choosing a game process. Its incidental availability cannot reclassify
    // the acknowledged local result as a failed mutation.
    func independentStatus() -> Status { (try? discover().0) ?? .unknown }
}
