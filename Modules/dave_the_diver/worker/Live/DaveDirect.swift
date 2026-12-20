import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Only a verified, already resident ARM64 consumer can answer this probe.
/// Discovery never bootstraps a process or claims a mailbox.
final class DaveDirect {
    enum State: String { case absent, unsupported, incompatible, verified, ready, restart }
    private let probe: BackendTargetProbe
    private let uuid: UUID
    private let hash: String
    private let module: URL
    private let appID: String
    private let directory: URL
    private let name: String
    private let bundleID: String
    private var helper: URL { module.appendingPathComponent("native/libMGTCommandMailbox.dylib") }
    private var verified: ProcessLifetime?
    private(set) var observedPID: Int32?
    private(set) var state: State = .absent
    #if canImport(Darwin)
    private var endpoint: MailboxEndpoint?
    private var mailbox: CommandMailbox?
    #endif

    init(manifest: URL, directory: URL) throws {
        self.directory = directory
        let spec = try BackendFiles.json(Data(contentsOf: manifest))
        guard let target = spec["targetApplication"] as? [String: Any],
              let id = spec["steamAppId"] as? String, !id.isEmpty, id.allSatisfy(\.isNumber),
              let process = target["processName"] as? String,
              let identifier = target["bundleIdentifier"] as? String,
              let build = spec["supportedBuild"] as? [String: Any],
              build["architecture"] as? String == "arm64",
              let game = (build["uuid"] as? String).flatMap(UUID.init(uuidString:)),
              let executable = build["originalExecutableSHA256"] as? String else {
            throw BackendTargetError.invalidManifest
        }
        probe = try BackendTargetProbe(targetApplication: target)
        uuid = game
        appID = id
        name = process
        bundleID = identifier
        hash = executable
        module = manifest.deletingLastPathComponent()
    }

    private func verify(_ target: BackendTarget) throws {
        #if canImport(Darwin)
        var cpu = proc_archinfo()
        let size = Int32(MemoryLayout.size(ofValue: cpu))
        guard proc_pidinfo(target.lifetime.pid, PROC_PIDARCHINFO, 0, &cpu, size) == size,
              cpu.p_cputype == CPU_TYPE_ARM64 else {
            state = .unsupported
            throw DaveLive.unavailable
        }
        guard verified?.same(target.lifetime) != true else { return }
        try verifyFiles(target.executable.url)
        #endif
    }

    #if canImport(Darwin)
    private func verifyFiles(_ executable: URL) throws {
        let evidence = module.appendingPathComponent("dave_the_diver.installed_source_hashes.json")
        let spec = try BackendFiles.json(Data(contentsOf: evidence))
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard let files = spec["files"] as? [String: String], !files.isEmpty,
              try saveHash(Data(contentsOf: executable)) == hash else { throw DaveLive.unavailable }
        for (path, expected) in files {
            let data = try Data(contentsOf: contents.appendingPathComponent(path), options: .mappedIfSafe)
            guard saveHash(data) == expected else { throw DaveLive.unavailable }
        }
    }

    private var installation: SteamBundleInstall? {
        guard let home = ProcessInfo.processInfo.environment["HOME"] else { return nil }
        let install = SteamBundleInstall.resolve(home: URL(fileURLWithPath: home), appID: appID,
            directory: "Dave the Diver", appName: "DaveTheDiver.app", executableName: name, bundleID: bundleID)
        guard install.matches(executableName: name, bundleID: bundleID) else { return nil }
        return install
    }
    #endif

    var preparation: DaveUnityPlugin.State {
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation else { return .missing }
        return (try? DaveUnityPlugin(install: install, helper: helper, directory: directory).state) ?? .conflict
        #else
        return .missing
        #endif
    }

    func prepare(restore: Bool) throws {
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation, try !probe.isRunning() else { throw DaveLive.unavailable }
        if !restore {
            do { try verifyFiles(install.executable) } catch {
                throw WorkerFailure("incompatible", "daveTheDiver.status.incompatible")
            }
        }
        do {
            let plugin = try DaveUnityPlugin(install: install, helper: helper, directory: directory)
            try plugin.change(install: !restore) {
                guard try !probe.isRunning() else { throw DaveLive.unavailable }
            }
        } catch let failure as WorkerFailure { throw failure }
        catch { throw DaveUnityPlugin.conflict }
        #else
        throw DaveLive.unavailable
        #endif
    }

    // Opening the Steam title does not require a resident Unity plug-in.
    var canLaunch: Bool {
        #if canImport(Darwin) && arch(arm64)
        state == .absent && installation != nil
        #else
        false
        #endif
    }

    func launch() throws {
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation, try !probe.isRunning(),
              let url = URL(string: "steam://run/\(appID)") else { throw DaveLive.unavailable }
        do { try verifyFiles(install.executable) } catch {
            throw WorkerFailure("incompatible", "daveTheDiver.status.incompatible")
        }
        try WorkerSteamLaunch.open(url)
        #else
        throw DaveLive.unavailable
        #endif
    }

    func locate() throws -> BackendTarget? {
        observedPID = nil
        state = .incompatible
        #if canImport(Darwin)
        guard let target = try probe.locate(verifyBuild: verify) else { state = .absent; return nil }
        let lifetime = target.lifetime
        verified = lifetime
        observedPID = lifetime.pid
        state = .verified
        let endpoint = try MailboxEndpoint(
            tag: "dave", pid: lifetime.pid, game: uuid,
            helperFile: helper,
            cpu: CPU_TYPE_ARM64, isCurrent: {
                guard ProcessLifetime.identify(lifetime.pid)?.same(lifetime) == true,
                      let path = TrainerTargetExecutable.path(for: lifetime.pid) else { return false }
                return TrainerTargetExecutable(path).url == target.executable.url
            }
        )
        guard let ping = try endpoint.ping() else { return nil }
        guard !ping.tainted else { state = .restart; return target }
        guard ping.ready else { return nil }
        self.endpoint = endpoint
        state = .ready
        return target
        #else
        state = .absent
        return nil
        #endif
    }

    func connect() throws {
        #if canImport(Darwin)
        guard state == .ready, let endpoint else { throw DaveLive.unavailable }
        mailbox = try CommandMailbox(endpoint)
        #else
        throw DaveLive.unavailable
        #endif
    }

    func close() {
        #if canImport(Darwin)
        try? mailbox?.close()
        mailbox = nil
        #endif
    }

    func exchange<Result>(_ frame: [UInt8], decode: ([UInt32]) throws -> Result) throws -> Result {
        #if canImport(Darwin)
        guard let mailbox else { throw DaveLive.unavailable }
        let reply = try mailbox.execute(timeout: 2, classifyError: { _, reason in .unknown(reason) },
                                        packet: { _ in Data(frame) })
        let result = try decode(JSONDecoder().decode([UInt32].self, from: Data(reply.text.utf8)))
        try mailbox.acknowledge(reply.ticket)
        return result
        #else
        throw DaveLive.unavailable
        #endif
    }
}
