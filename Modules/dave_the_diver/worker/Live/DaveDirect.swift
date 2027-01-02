import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

/// Discovery never bootstraps a process or claims a mailbox. A running build is
/// live-available when either a compatible mailbox is already resident (warm
/// reconnect) or its ARM64 signature allows cold Mach bootstrap.
final class DaveDirect {
    enum State: String { case absent, unsupported, incompatible, verified, ready, restart }
    enum PreparationState: String { case missing, stock, prepared, repair, conflict, newer }

    /// Core proved this packet never ran (no publication or verified cancellation).
    /// The reservation can be withdrawn; a lost/refused lease must still close.
    struct NotStarted: Error {
        let targetLost: Bool
        var requiresRestart = false
        var retainedReceiptPending = false
    }

    /// The longest that one packet, and one rendezvous exchange, can take.
    static let packetSeconds: TimeInterval = 2
    #if canImport(Darwin)
    static let rendezvousSeconds = MailboxEndpoint.exchangeSeconds
    #else
    static let rendezvousSeconds: TimeInterval = 0
    #endif

    private let probe: BackendTargetProbe
    private let steamLaunch: WorkerSteamLaunch
    private let uuid: UUID
    private let hash: String
    private let module: URL
    private let appID: String
    private let directory: URL
    private let name: String
    private let bundleID: String
    private var helper: URL { module.appendingPathComponent("native/libMGTCommandMailbox.dylib") }
    private var verified: ProcessLifetime?
    var observedLifetime: ProcessLifetime? { observedPID == nil ? nil : verified }
    private(set) var observedPID: Int32?
    // A draft may wait for only the first verified process at this installation.
    // This is discovery evidence, not a live session or a writable native owner.
    private(set) var metricAcquisition: String?
    private(set) var state: State = .absent
    /// Why the last discovery could not single out the running game.
    private(set) var targetIssue: WorkerFailure?
    private(set) var isWarmReady = false
    private(set) var retainedReceiptPending = false
    /// The installed game when it is not the supported build.
    private(set) var unsupportedBuild: String?
    private let build: [String: Any]
    #if canImport(Darwin)
    private var verifiedFile: (lifetime: ProcessLifetime, proof: ExecutableUUIDProof)?
    private var activeTarget: BackendTarget?
    private var endpoint: MailboxEndpoint?
    private var mailbox: CommandMailbox?
    #endif

    init(manifest: URL, directory: URL) throws {
        self.directory = directory
        let spec = try BackendFiles.moduleManifest(at: manifest)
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
        steamLaunch = WorkerSteamLaunch(manifest: spec, probe: probe)
        uuid = game
        self.build = build
        appID = id
        name = process
        bundleID = identifier
        hash = executable.lowercased()
        module = manifest.deletingLastPathComponent()
    }

    #if canImport(Darwin)
    private static func canColdBootstrap(_ pid: pid_t) -> Bool {
        typealias CsopsFn = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer, Int) -> Int32
        guard let raw = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops") else { return false }
        let csops = unsafeBitCast(raw, to: CsopsFn.self)
        let status: UInt32 = 0, getTaskAllow: UInt32 = 0x4, enforcement: UInt32 = 0x1000
        var flags: UInt32 = 0
        guard csops(pid, status, &flags, MemoryLayout<UInt32>.size) == 0 else { return false }
        return (flags & getTaskAllow) != 0 && (flags & enforcement) == 0
    }
    #endif

    private func verify(_ target: BackendTarget) throws {
        #if canImport(Darwin)
        var cpu = proc_archinfo()
        let size = Int32(MemoryLayout.size(ofValue: cpu))
        guard proc_pidinfo(target.lifetime.pid, PROC_PIDARCHINFO, 0, &cpu, size) == size,
              cpu.p_cputype == CPU_TYPE_ARM64 else {
            state = .unsupported
            throw DaveLive.unavailable
        }
        do {
            if let verifiedFile, verifiedFile.lifetime.same(target.lifetime) {
                // A copy with the same bytes and UUID is not this process's verified file.
                guard verifiedFile.proof.isCurrent(at: target.executable.url) else { throw DaveLive.unavailable }
            } else {
                verifiedFile = (target.lifetime, try verifyFiles(target.executable.url))
            }
        } catch {
            state = .incompatible
            throw error
        }
        #endif
    }

    #if canImport(Darwin)
    @discardableResult private func verifyFiles(_ executable: URL) throws -> ExecutableUUIDProof {
        guard let proof = ExecutableUUIDProof.read(executable, cpu: CPU_TYPE_ARM64), proof.uuid == uuid else {
            throw DaveLive.unavailable
        }
        let evidence = module.appendingPathComponent("dave_the_diver.installed_source_hashes.json")
        let spec = try BackendFiles.json(Data(contentsOf: evidence))
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard let files = spec["files"] as? [String: String], !files.isEmpty else {
            throw DaveLive.unavailable
        }
        let resolvedExecutable = executable.resolvingSymlinksInPath().path
        for (path, expected) in files {
            let candidate = contents.appendingPathComponent(path)
            if candidate.resolvingSymlinksInPath().path == resolvedExecutable { continue }
            let data = try Data(contentsOf: candidate, options: .mappedIfSafe)
            guard saveHash(data) == expected else { throw DaveLive.unavailable }
        }
        guard proof.isCurrent(at: executable) else { throw DaveLive.unavailable }
        return proof
    }

    private func installation(verifyUniqueness: Bool = false) -> SteamBundleInstall? {
        guard let home = ProcessInfo.processInfo.environment["HOME"] else { return nil }
        let install = SteamBundleInstall.resolve(
            home: URL(fileURLWithPath: home), appID: appID,
            directory: "Dave the Diver", appName: "DaveTheDiver.app", executableName: name, bundleID: bundleID,
            verifyUniqueness: verifyUniqueness
        )
        guard install.matches(executableName: name, bundleID: bundleID) else { return nil }
        return install
    }

    private func makePreparation(_ install: SteamBundleInstall) -> DavePreparation {
        DavePreparation(
            install: install,
            helper: helper,
            directory: directory,
            bundleIdentifier: bundleID,
            executableName: name,
            expectedUUID: uuid,
            originalExecutableSHA256: hash
        )
    }
    #endif

    // The existing stopped status observes preparation once. A merely
    // launchable or fallback Steam path is not compatible-install evidence.
    func observeStoppedPreparation() -> PreparationState {
        metricAcquisition = nil
        unsupportedBuild = nil
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation(verifyUniqueness: true) else { return .missing }
        let preparation = PreparationState(rawValue: makePreparation(install).state.rawValue) ?? .conflict
        // Repair names its own files. They are no sign of another game version.
        guard preparation != .repair, preparation != .newer else { return preparation }
        guard (try? verifyFiles(install.executable)) != nil else {
            unsupportedBuild = install.build(like: build)
            return preparation
        }
        if state == .absent, targetIssue == nil, install.uniqueInstallation,
           preparation == .stock || preparation == .prepared {
            metricAcquisition = install.executable.resolvingSymlinksInPath().path
        }
        return preparation
        #else
        return .missing
        #endif
    }

    func prepare(restore: Bool) throws {
        #if canImport(Darwin) && arch(arm64)
        guard let install = installation(), try !probe.isRunning() else { throw DaveLive.unavailable }
        if !restore {
            do { try verifyFiles(install.executable) } catch {
                throw WorkerFailure("incompatible", "daveTheDiver.status.incompatible")
            }
        }
        let prep = makePreparation(install)
        let checkStopped: () throws -> Void = {
            guard try !self.probe.isRunning() else { throw DaveLive.unavailable }
        }
        if restore {
            try prep.restore(stopped: checkStopped)
        } else {
            try prep.prepare(stopped: checkStopped)
        }
        #else
        throw DaveLive.unavailable
        #endif
    }

    var canLaunch: Bool {
        #if canImport(Darwin) && arch(arm64)
        state == .absent && targetIssue == nil && installation() != nil
        #else
        false
        #endif
    }

    func launch() throws {
        #if canImport(Darwin) && arch(arm64)
        guard installation() != nil else { throw DaveLive.unavailable }
        try steamLaunch.open()
        #else
        throw DaveLive.unavailable
        #endif
    }

    var socketPath: String? {
        #if canImport(Darwin)
        endpoint?.path
        #else
        nil
        #endif
    }

    func currentTarget(_ target: BackendTarget) -> ProcessLifetime? {
        target.currentLifetime()
    }

    /// Verify the already-connected mailbox still belongs to the sole matching
    /// live process without re-hashing files or opening a rendezvous ping.
    /// Identity alone cannot distinguish a second matching game that launched
    /// since the lease was installed. The ordinary discovery path reports any
    /// ambiguity (or other unavailable target) before further commands.
    func activeBoundTarget(matching lifetime: ProcessLifetime) -> BackendTarget? {
        #if canImport(Darwin)
        guard state == .ready, let mailbox, !mailbox.tainted, !mailbox.receiptPending,
              let target = activeTarget, target.lifetime.same(lifetime),
              let observed = try? probe.observedApplication(), observed.lifetime.same(lifetime),
              currentTarget(target)?.same(lifetime) == true else { return nil }
        return target
        #else
        nil
        #endif
    }

    #if canImport(Darwin)
    func ping() throws -> MailboxReply? {
        try endpoint?.ping()
    }

    private func makeEndpoint(_ target: BackendTarget) throws -> MailboxEndpoint {
        try MailboxEndpoint.forTarget(
            target, tag: "dave", game: uuid,
            helperFile: helper, cpu: CPU_TYPE_ARM64
        )
    }

    /// The running, verified game, whether or not its mailbox answers.
    func running() throws -> BackendTarget? { try probe.locate(verifyBuild: verify) }

    func recoveryLease(_ target: BackendTarget) throws -> (any RetainedReceiptLease)? {
        try makeEndpoint(target).recoveryLease()
    }
    #endif

    func locate(beforePing: () throws -> Void = {}) throws -> BackendTarget? {
        observedPID = nil
        metricAcquisition = nil
        isWarmReady = false
        retainedReceiptPending = false
        state = .absent
        targetIssue = nil
        #if canImport(Darwin)
        let located: BackendTarget?
        do { located = try probe.locate(verifyBuild: verify) }
        catch let error as BackendTargetError {
            targetIssue = error.workerFailure
            throw error.workerFailure
        }
        guard let target = located else { return nil }
        let lifetime = target.lifetime
        verified = lifetime
        observedPID = lifetime.pid
        state = .verified
        let endpoint = try makeEndpoint(target)
        try beforePing()
        if let ping = try endpoint.ping() {
            // A kept receipt that recovery did not settle blocks every command.
            guard !ping.tainted, !ping.receiptPending else {
                retainedReceiptPending = !ping.tainted && ping.receiptPending
                state = .restart
                return target
            }
            guard ping.ready else { return nil }
            self.endpoint = endpoint
            isWarmReady = true
            state = .ready
            metricAcquisition = target.executable.url.resolvingSymlinksInPath().path
            return target
        }
        #if arch(arm64)
        if Self.canColdBootstrap(lifetime.pid) {
            self.endpoint = endpoint
            isWarmReady = false
            state = .ready
            metricAcquisition = target.executable.url.resolvingSymlinksInPath().path
            return target
        }
        #endif
        self.endpoint = nil
        return nil
        #else
        return nil
        #endif
    }

    func connect(to target: BackendTarget) throws {
        #if canImport(Darwin)
        guard state == .ready, let endpoint, endpoint.pid == target.lifetime.pid,
              endpoint.isCurrent(), currentTarget(target)?.same(target.lifetime) == true else {
            throw DaveLive.unavailable
        }
        mailbox = try CommandMailbox(endpoint, wakeConsumer: true)
        // Discovery is not a binding. Record the target only after its actual
        // lease was installed; Connect closes the old session after discovery.
        activeTarget = target
        #else
        throw DaveLive.unavailable
        #endif
    }

    var nextReceiptKey: MailboxRetainedKey? {
        #if canImport(Darwin)
        mailbox?.nextReceiptKey
        #else
        nil
        #endif
    }

    func close() {
        #if canImport(Darwin)
        try? mailbox?.close()
        mailbox = nil
        activeTarget = nil
        #endif
    }

    // A terminal receipt proves that one packet stopped running, not what it
    // did. Persist an unconfirmed mutation before releasing its ticket; a
    // terminal read failure needs no mutation record.
    func exchange<Result>(_ frame: [UInt8],
                          settle: ((Result?, UInt64, () throws -> Void) throws -> Void)? = nil,
                          decode: ([UInt32]) throws -> Result) throws -> Result {
        #if canImport(Darwin)
        guard let mailbox else { throw NotStarted(targetLost: true) }
        func release(_ result: Result?, _ sequence: UInt64, _ ticket: MailboxTicket) throws {
            if let settle { try settle(result, sequence) { try mailbox.acknowledge(ticket) } }
            else { try mailbox.acknowledge(ticket) } // Observation only.
        }
        let reply: MailboxCommandReply
        do {
            reply = try mailbox.execute(
                timeout: Self.packetSeconds, classifyError: { status, reason in
                    // DaveControls validates INVALID_PACKET before reading or editing.
                    status == -1000 ? .refusal(NotStarted(targetLost: false)) : .unknown(reason)
                },
                packet: { _ in Data(frame) }
            )
        } catch let failure as MailboxUnconfirmed {
            try release(nil, failure.sequence, failure.ticket)
            throw settle == nil ? DaveLive.observationUnavailable : DaveLive.unknown.asCompletedUnconfirmed
        } catch MailboxFailure.notStarted(let targetLost) {
            throw NotStarted(targetLost: targetLost)
        } catch MailboxFailure.notSent, MailboxFailure.rejected {
            // execute rejected publication before submitting this packet.
            // Discard the unusable lease but do not fence a new action as unknown.
            throw NotStarted(targetLost: true)
        } catch MailboxFailure.invalidRequest {
            // Validation happened before publication; the lease is still usable.
            throw NotStarted(targetLost: false)
        } catch MailboxFailure.restartRequired {
            // The game can retain a lost worker's receipt, even from a read.
            // This packet did not run. Retire its own reservation, and identify
            // the previous outcome separately to the Host.
            throw NotStarted(targetLost: true, requiresRestart: true,
                             retainedReceiptPending: !mailbox.tainted && mailbox.receiptPending)
        } catch MailboxFailure.unacknowledged {
            // The current lease already has an unacknowledged local ticket.
            // The new packet was not submitted; a fresh session is required.
            throw NotStarted(targetLost: true, requiresRestart: true)
        }
        let result: Result
        do { result = try decode(JSONDecoder().decode([UInt32].self, from: Data(reply.text.utf8))) }
        catch {
            try release(nil, reply.sequence, reply.ticket)
            throw settle == nil ? DaveLive.observationUnavailable : DaveLive.unknown.asCompletedUnconfirmed
        }
        try release(result, reply.sequence, reply.ticket)
        return result
        #else
        throw DaveLive.unavailable
        #endif
    }
}
