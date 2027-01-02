import Foundation
#if canImport(Darwin)
import Darwin
#endif

final class LiesOfPTransport: LiesOfPTransporting {
    static let bootstrap = SocketDirectBootstrap(library: "libMGTLiesOfP.dylib")
    private let installation: LiesOfPInstallation
    private let journal: RuntimeRecoveryJournal
    private let lifecycle = WorkerMailboxLifecycle()
    private static let unavailable = WorkerFailure("not_ready", "liesOfP.error.notReady")
    private static let unknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
    private static let observationFailure = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")

    static let restartRequired = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")

    /// A recorded success with a lost final ACK is a blocked transport, not
    /// an unknown gameplay result. Identify only an actual earlier unknown.
    static func recoveryFailure(_ failure: RecoveryFailure, journal: RuntimeRecoveryJournal,
                                owner: ProcessLifetime, requestID: String? = nil) -> WorkerFailure {
        guard failure == .unknown,
              let earlier = journal.earlierMailboxOutcome(for: owner, requestID: requestID) else {
            return restartRequired
        }
        let result = unknown.aboutEarlierAction(requestID: earlier.requestID)
        return earlier.completedUnconfirmed ? result.asCompletedUnconfirmed : result
    }
    #if canImport(Darwin)
    private var verified: (target: BackendTarget, proof: LiesOfPExecutableVerifier.Verification)?
    private var connected: BackendTarget?
    private var channel: LiesOfPReceiptChannel?
    private var initialReadPending = false
    // Once a compatible listener was seen, its temporary absence cannot
    // authorize another bootstrap of that same process.
    private var residentSeen: ProcessLifetime?
    #endif

    init(dataDirectory: URL) throws {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        installation = try LiesOfPInstallation(manifest: WorkerConfiguration.manifestURL, home: URL(fileURLWithPath: home), dataDirectory: dataDirectory)
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-recovery.json"),
                                         codec: JournalFormat.availableReceipts(version: 2, previous: .receipts(version: 1)))
    }

    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        lifecycle.setEmitter(emit)
        return lifecycle
    }

    func launch() throws {
        try installation.launch()
    }

    func prepare(restore: Bool) throws -> LiesOfPObservation {
        #if canImport(Darwin)
        try installation.prepare(restore: restore)
        close()
        return try status(passive: true)
        #else
        throw Self.unavailable
        #endif
    }

    #if canImport(Darwin)
    private func locate() throws -> BackendTarget? {
        var verification: LiesOfPExecutableVerifier.Verification?
        let found = try installation.probe.locate { target in
            var cpu = proc_archinfo()
            let size = Int32(MemoryLayout.size(ofValue: cpu))
            guard proc_pidinfo(target.lifetime.pid, PROC_PIDARCHINFO, 0, &cpu, size) == size,
                  cpu.p_cputype == CPU_TYPE_ARM64 else {
                throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
            }
            let proof = try installation.verify(target.executable.url)
            // A known running process cannot inherit a different on-disk
            // executable/metadata identity, even if replacement bytes hash
            // identically. Its loaded image is not a newly launched one.
            if let verified,
               !Self.admitsFile(proof.identity, for: target.lifetime, previous: verified.proof.identity,
                                owner: verified.target.lifetime) {
                throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
            }
            verification = proof
        }
        guard let found else { return nil }
        guard let verification, verification.isCurrent(at: found.executable.url) else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        if let owner = residentSeen, found.lifetime.replaces(owner) { residentSeen = nil }
        verified = (found, verification)
        return found
    }

    /// The verified on-disk identity can change only for a different
    /// verified process lifetime. In particular a still-running PID cannot
    /// adopt a replacement inode or pathname with matching bytes.
    static func admitsFile(_ proof: LiesOfPExecutableIdentity, for lifetime: ProcessLifetime,
                           previous: LiesOfPExecutableIdentity, owner: ProcessLifetime) -> Bool {
        lifetime.same(owner) ? proof == previous : lifetime.replaces(owner)
    }

    /// Both the presence query and the kernel executable read must still
    /// name the admitted lifetime. A process can exec a different binary in
    /// the same bundle without changing its PID or start time.
    static func matchesCurrent(_ target: BackendTarget, observed: ProcessLifetime, bundle: URL?,
                               path: String?, reidentified: ProcessLifetime?) -> Bool {
        guard observed.same(target.lifetime), bundle == target.executable.bundle,
              let path, let reidentified, reidentified.same(target.lifetime) else { return false }
        return TrainerTargetExecutable(path).url == target.executable.url
    }

    private func current(_ target: BackendTarget) throws -> Bool {
        guard let verified, target.lifetime.same(verified.target.lifetime),
              target.executable.url == verified.target.executable.url,
              let observed = try installation.probe.observedApplication() else { return false }
        let path = TrainerTargetExecutable.path(for: observed.lifetime.pid)
        return Self.matchesCurrent(target, observed: observed.lifetime, bundle: observed.bundle,
            path: path, reidentified: ProcessLifetime.identify(observed.lifetime.pid)) &&
            verified.proof.isCurrent(at: target.executable.url)
    }

    private func decorate(_ observation: LiesOfPObservation, for target: BackendTarget) -> LiesOfPObservation {
        var result = observation
        if let verified, target.lifetime.same(verified.target.lifetime),
           verified.proof.isCurrent(at: target.executable.url) {
            #if arch(arm64)
            result.preparation = Arm64MachBootstrap.isEligible(target.lifetime.pid) ? .prepared : .stock
            #endif
            result.buildWarnings = verified.proof.buildWarnings
        }
        return result
    }

    private func eligible(_ target: BackendTarget) throws -> Bool {
        #if arch(arm64)
        guard try current(target) else { throw Self.unavailable }
        let eligible = Arm64MachBootstrap.isEligible(target.lifetime.pid)
        guard try current(target) else { throw Self.unavailable }
        return eligible
        #else
        return false
        #endif
    }

    private func noteListener(_ target: BackendTarget) throws {
        guard try current(target) else { throw Self.unavailable }
        residentSeen = target.lifetime
    }

    /// A fixed admission order: authenticated warm listener first, then
    /// previous resident fence, then (only for a genuinely cold target)
    /// the shared OS eligibility gate.
    enum ListenerAdmission: Equatable { case cold, ready, waiting, restart, signatureRequired }

    static func listenerAdmission(_ ping: MailboxReply?, seen: Bool,
                                  eligible: () throws -> Bool) rethrows -> ListenerAdmission {
        if let ping {
            if ping.tainted || ping.receiptPending { return .restart }
            return ping.ready ? .ready : .waiting
        }
        if seen { return .restart }
        return try eligible() ? .cold : .signatureRequired
    }

    /// Small shared-session adapter. Explicit release or definite no-start
    /// retires only this reservation; unknown survives Worker restart.
    static func bootstrap(journal: RuntimeRecoveryJournal, target: BackendTarget, socketPath: String,
                          deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
                          dispatch: (MailboxBootstrapRequest) throws -> [String: Any]) throws -> MailboxBootstrapResult {
        let session = RuntimeTargetSession<LiesOfPSettings, LiesOfPObservation>(journal: journal, desired: .init())
        let owner = try session.bind(target)
        return try session.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox", socketPath: socketPath,
                                            deadline: deadline, definiteRefusals: Self.bootstrapRefusals,
                                            current: current, dispatch: dispatch)
    }

    private static let signatureRequired = WorkerFailure("attach_denied", "liesOfP.error.signatureRequired")
    private static let bootstrapRefusals: Set<String> = [
        "incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost",
    ]

    private static func bootstrapRefused(_ code: String) -> WorkerFailure {
        switch code {
        case "attach_denied": return signatureRequired
        case "incompatible": return WorkerFailure("incompatible", "liesOfP.error.incompatible")
        default: return unavailable
        }
    }
    #endif

    func status(passive: Bool) throws -> LiesOfPObservation {
        #if canImport(Darwin)
        let found: BackendTarget?
        do { found = try locate() }
        catch let refusal as WorkerFailure where refusal.code == "incompatible" {
            close()
            return .init(state: .incompatible, preparation: .conflict,
                         unsupportedBuild: installation.steam.flatMap(installation.unsupportedBuild) ?? "")
        } catch {
            close()
            throw error
        }
        guard let target = found else {
            close()
            // A briefly unobservable target does not prove its lifetime
            // retired. Keep the last verified file fence; a known replacement
            // lifetime, not a missing sample, may adopt another identity.
            guard let install = installation.steam else { return .init(state: .notInstalled) }
            let preparation = installation.preparationState(for: install)
            // Opening an installed build is always ordinary Steam launch.
            // A stopped unsupported executable cannot be prepared, but
            // must not prevent the user from opening the game.
            return .init(state: .notRunning, preparation: preparation,
                         canPrepare: LiesOfPInstallation.canPrepareSignature(preparation),
                         canRestore: LiesOfPInstallation.canRestoreSignature(preparation),
                         unsupportedBuild: preparation == .conflict ? installation.unsupportedBuild(install) : nil)
        }
        let owner = target.lifetime
        do {
            if let pending = try journal.read(), !owner.replaces(pending.lifetime),
               pending.requests.contains(where: { $0.outcome != .unconfirmed }) {
                close()
                let earlier = journal.earlierMailboxOutcome(for: owner)
                return decorate(.init(state: earlier == nil ? .transportUnavailable : .restartRequired,
                                      pid: owner.pid, earlierRequestID: earlier?.requestID), for: target)
            }
            if connected?.lifetime.same(owner) == true, let channel {
                guard channel.isUsable else {
                    close()
                    return decorate(.init(state: .transportUnavailable, pid: owner.pid), for: target)
                }
                if initialReadPending {
                    // A Connect has installed a lease, but its first native
                    // read has not completed. Only Connect may finish attach
                    // and restore settings, never an ordinary status read.
                    return decorate(.init(state: .available, pid: owner.pid), for: target)
                }
                if passive {
                    // Passive diagnostics/readiness must not turn an owned, active
                    // session into detached intent or issue a native read. Only
                    // the exact admitted lifetime and lease own this snapshot.
                    guard let saved = try channel.passive(for: owner, current: { try current(target) }) else {
                        close()
                        return .init(state: .unchecked)
                    }
                    return decorate(saved, for: target)
                }
                return try exchange(.read)
            }
        } catch {
            // A terminal read fault may have released its receipt without
            // producing current readings; keep that verified lease for the
            // next readiness event. Physical route loss still retires it.
            if channel?.isUsable != true || channel?.awaitingObservation != true {
                close()
            }
            throw error
        }
        // A different lifetime (or a missing lease) retires the old snapshot,
        // including during passive discovery.
        close()
        do {
            let endpoint = try installation.endpoint(for: target)
            let ping = try endpoint.ping()
            if ping != nil { try noteListener(target) }
            let admission = try Self.listenerAdmission(ping, seen: residentSeen?.same(owner) == true,
                                                       eligible: { try eligible(target) })
            let state: LiesOfPObservation.State = switch admission {
            case .cold, .waiting, .ready: .available
            case .restart: .transportUnavailable
            case .signatureRequired: .signatureRequired
            }
            return decorate(.init(state: state, pid: owner.pid), for: target)
        } catch MailboxFailure.incompatible {
            return decorate(.init(state: .incompatible, pid: owner.pid), for: target)
        }
        #else
        return .init(state: .notInstalled)
        #endif
    }

    func connect(until deadline: ContinuousClock.Instant) throws -> LiesOfPObservation {
        #if canImport(Darwin) && arch(arm64)
        guard let target = try locate() else { throw WorkerFailure("not_running", "liesOfP.error.notRunning") }
        let lifetime = target.lifetime
        if connected?.lifetime.same(lifetime) == true, channel != nil {
            return try readForConnect(target)
        }
        close()
        do { try journal.prepare(lifetime) }
        catch let failure as RecoveryFailure { throw Self.recoveryFailure(failure, journal: journal, owner: lifetime) }
        let endpoint = try installation.endpoint(for: target)
        func requireTime(_ seconds: TimeInterval) throws {
            guard ContinuousClock.now.advanced(by: .seconds(seconds)) < deadline else { throw Self.unavailable }
        }
        // Reserve the ordinary rendezvous and packet budget before starting
        // anything. No retries of bootstrap or lease installation.
        try requireTime(MailboxEndpoint.exchangeSeconds)
        var ping = try endpoint.ping()
        if ping != nil { try noteListener(target) }
        let admission = try Self.listenerAdmission(ping, seen: residentSeen?.same(lifetime) == true,
                                                   eligible: { try eligible(target) })
        switch admission {
        case .ready, .waiting: break
        case .restart: throw Self.observationFailure
        case .signatureRequired: throw Self.signatureRequired
        case .cold:
            try requireTime(8)
            do {
                let result = try Self.bootstrap(
                    journal: journal, target: target, socketPath: endpoint.path,
                    deadline: deadline - .seconds(8),
                    current: { (try? self.current(target)) == true ? lifetime : nil },
                    dispatch: { try Self.bootstrap.handoff($0, target: target) }
                )
                switch result {
                case .notSent: throw Self.unavailable
                case .refused(let code): throw Self.bootstrapRefused(code)
                case .unknown: throw Self.unknown
                case .released: try noteListener(target)
                }
            } catch let failure as RecoveryFailure { throw Self.recoveryFailure(failure, journal: journal, owner: lifetime) }
            // A successful debugger release is not a ready mailbox. Require
            // a fresh authenticated listener; no attach fallback if missing.
            try requireTime(MailboxEndpoint.exchangeSeconds)
            ping = try endpoint.ping()
            guard ping != nil else { throw Self.observationFailure }
        }

        // Poll only readiness within the current explicit connect request,
        // never in the background. Healthy not-ready listeners must not
        // cause another bootstrap, even on a later connect.
        while let state = ping {
            if state.tainted || state.receiptPending { throw Self.observationFailure }
            if state.ready {
                try requireTime(5)
                guard try current(target) else { throw Self.unavailable }
                do {
                    let mailbox = try lifecycle.installLiesOfPLease(for: lifetime.pid, current: endpoint.isCurrent) { listener in
                        try CommandMailbox(endpoint, wakeConsumer: true, onWakeEvent: listener)
                    }
                    channel = LiesOfPReceiptChannel(lifetime: lifetime, mailbox: mailbox, journal: journal,
                                                    version: installation.version, lifecycle: lifecycle)
                } catch MailboxFailure.restartRequired { throw Self.observationFailure }
                connected = target
                initialReadPending = true
                return try readForConnect(target)
            }
            guard try current(target) else { throw Self.unavailable }
            if ContinuousClock.now.advanced(by: .seconds(8.1)) >= deadline { break }
            Thread.sleep(forTimeInterval: 0.1)
            ping = try endpoint.ping()
            guard ping != nil else { throw Self.observationFailure }
        }
        guard try current(target) else { throw Self.unavailable }
        return decorate(.init(state: .available, pid: lifetime.pid), for: target)
        #else
        throw Self.unavailable
        #endif
    }

    #if canImport(Darwin)
    private func readForConnect(_ target: BackendTarget) throws -> LiesOfPObservation {
        var result = try exchange(.read)
        if initialReadPending {
            guard !result.awaitingObservation else {
                return decorate(.init(state: .available, pid: target.lifetime.pid), for: target)
            }
            initialReadPending = false
            if result.activeMask == 0, result.activeAttributes == 0, result.criticalRate == nil, !result.speedOwned,
               result.speed == nil || result.speed == 1 {
                result.freshDefaultLease = true
            }
        }
        return result
    }
    #endif

    func apply(_ settings: LiesOfPSettings, requestID: String, preserveSpeed: Bool) throws -> LiesOfPObservation {
        try exchange(.apply, settings: settings, preserveSpeed: preserveSpeed, requestID: requestID)
    }

    func setWeightPenalty(_ enabled: Bool, binding: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.weight,value:enabled ? 1 : 0,binding:binding,requestID:requestID)
    }

    func disableAll(requestID: String) throws -> LiesOfPObservation {
        // The Worker needs the same lease to distinguish a definite
        // refusal from a completed action awaiting a fresh observation.
        try exchange(.disableAll, requestID: requestID)
    }

    func queryHumanity(binding: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.queryHumanity,binding:binding,requestID:requestID)
    }

    func increaseHumanity(_ amount: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.increaseHumanity,value:amount,binding:binding,acquisitionNonce:nonce,confirmed:true,requestID:requestID)
    }

    func queryWheel(binding: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.queryWheel,binding:binding,requestID:requestID)
    }

    func grantWheel(_ amount: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.grantWheel,value:amount,binding:binding,acquisitionNonce:nonce,confirmed:true,requestID:requestID)
    }

    func querySelectedItem(binding: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.querySelectedItem, binding: binding, requestID: requestID)
    }

    func setSelectedItemCount(_ value: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.setSelectedItemCount, value: value, binding: binding, selectedNonce: nonce, requestID: requestID)
    }

    func lockErgo(_ target: Int?, binding: String, requestID: String) throws -> LiesOfPObservation {
        // Zero releases the lock. A target of zero has its own operand.
        try exchange(.lockErgo, value: target.map { $0 + 1 } ?? 0, binding: binding, requestID: requestID)
    }

    func setErgo(_ value: Int, binding: String, requestID: String) throws -> LiesOfPObservation {
        try exchange(.ergo, value: value, binding: binding, requestID: requestID)
    }

    func setMetric(_ metric: LiesOfPMetric, to value: Int, binding: String, weaponOwner: String?, requestID: String) throws -> LiesOfPObservation {
        try exchange(.setMetric, value: value, binding: binding, metric: metric, weaponOwner: weaponOwner, requestID: requestID)
    }

    func disconnect(requestID: String) throws {
        lifecycle.retire()
        #if canImport(Darwin)
        guard let channel, let target = connected else { close(); return }
        defer { close() }
        guard channel.isUsable else { throw Self.observationFailure }
        if channel.speedMayBeOwned || channel.weightMayBeOwned || channel.balanceMayBeLocked {
            // Explicit native coefficient restoration must have its own
            // confirmed receipt before a successful disconnect. A blocked
            // or unknown command still closes the lease in defer; it must
            // never report a restored world without the native readback.
            let result=try channel.exchange(.disableAll, requestID: requestID, current: { try current(target) })
            if result.weightPending { throw WorkerFailure("cleanup_pending","liesOfP.error.weightCleanupPending") }
            guard !result.speedOwned && !result.weightArmed && result.weightActive != true && result.criticalRate == nil && result.activeMask==0 else {
                throw Self.unknown
            }
        }
        try channel.close()
        #else
        close()
        #endif
    }

    func close() {
        lifecycle.retire()
        #if canImport(Darwin)
        try? channel?.close()
        channel = nil
        connected = nil
        initialReadPending = false
        #endif
    }

    private func exchange(_ operation: LiesOfPWire.Operation, settings: LiesOfPSettings = .init(),
                          value: Int = 0, binding: String? = nil, selectedNonce: String? = nil,
                          acquisitionNonce: String? = nil, confirmed: Bool = false, preserveSpeed: Bool = false,
                          metric: LiesOfPMetric? = nil, weaponOwner: String? = nil, requestID: String? = nil) throws -> LiesOfPObservation {
        #if canImport(Darwin)
        guard let target = connected, let channel else {
            throw WorkerFailure("target_changed", "liesOfP.error.changed")
        }
        do {
            let result = try channel.exchange(operation, settings: settings, value: value, binding: binding,
                                              selectedNonce: selectedNonce, acquisitionNonce: acquisitionNonce, confirmed: confirmed, preserveSpeed: preserveSpeed,
                                              metric: metric, weaponOwner: weaponOwner, requestID: requestID, current: { try current(target) })
            return decorate(result, for: target)
        } catch let failure as WorkerFailure where operation == .read && (failure.code == "runtime_not_ready" || failure.code == "not_ready") {
            if channel.awaitingObservation,
               let waiting = try channel.passive(for: target.lifetime, current: { try current(target) }) {
                return decorate(waiting, for: target)
            }
            throw failure
        }
        #else
        throw Self.unavailable
        #endif
    }
}
