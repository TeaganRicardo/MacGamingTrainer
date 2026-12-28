#if canImport(Darwin)
import Darwin
import Foundation
import MGTMailboxClient

/// The Direct route: the one running Dead Cells that module.json describes,
/// and at most one session bound to it.
final class DeadCellsDirectRoute: DeadCellsLiveRoute {
    private struct Unsupported: Error {}

    private let probe: BackendTargetProbe
    private let game: UUID
    private let steamLaunch: WorkerSteamLaunch
    private let helper: URL
    private let appID: String
    private let journal: RuntimeRecoveryJournal
    private let lifecycle = WorkerMailboxLifecycle()
    private var metricAuthority = MetricPreEntryAuthority<WorkerMailboxLifecycle.Lease, Int32>()
    // Only a previously verified stopped installation can extend its provisional
    // grant across the first discovery, before the native lease is installed.
    private var pendingInstallation: URL?
    private var session: DeadCellsLiveSession?
    /// A bootstrap that the game refused without a mailbox. Reading again
    /// must not stop the same process again; a new process may try. A game
    /// that drew no frame in time may draw one later, so that one is not kept.
    private var refused: (lifetime: ProcessLifetime, failure: WorkerFailure)?
    /// For the live test path only: the game the last read located, and what
    /// the last first connection reported about the thread it stopped.
    private(set) var locatedPID: Int32?
    private(set) var boundaryThread: [String: Any]?

    init(dataDirectory: URL) throws {
        let manifest = WorkerConfiguration.manifestURL
        let fields = try BackendFiles.moduleManifest(at: manifest)
        guard let target = fields["targetApplication"] as? [String: Any],
              let build = fields["supportedBuild"] as? [String: Any],
              let uuid = (build["uuid"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw BackendTargetError.invalidManifest
        }
        probe = try BackendTargetProbe(targetApplication: target)
        game = uuid
        steamLaunch = WorkerSteamLaunch(manifest: fields, probe: probe)
        helper = manifest.deletingLastPathComponent().appendingPathComponent(DeadCellsDirect.helper)
        appID = fields["steamAppId"] as? String ?? ""
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("direct-request.json"),
                                         codec: DeadCellsRecoveryJournal.format)
    }

    /// Launch never connects. Only `observe` does.
    func launch() throws { try steamLaunch.open() }

    func observe(attaching: Bool) throws -> DeadCellsLiveRead {
        if let session {
            if session.isCurrent { return try keeping(session) { try session.status() } }
            close()
        }
        guard attaching, let target = try running() else { return .stopped }
        if let refused, refused.lifetime.same(target.lifetime) { throw refused.failure }
        boundaryThread = nil
        let fresh = try DeadCellsLiveSession(target, game: game, helper: helper, journal: journal, lifecycle: lifecycle) {
            [weak self] request in
            let reply = try DeadCellsDirect.handoff(request, target: target)
            self?.boundaryThread = reply["boundaryThread"] as? [String: Any]
            return reply
        }
        session = fresh
        do { return try keeping(fresh) { try fresh.connect() } }
        catch let failure as WorkerFailure where fresh.refusedBootstrap && failure.code != "runtime_not_ready" {
            refused = (target.lifetime, failure)
            throw failure
        }
    }

    func runs(_ pid: Int32) -> Bool { (try? locate())?.lifetime.pid == pid }

    func unresolvedEffects() throws -> [DeadCellsUnresolvedEffect] {
        guard let document = try journal.read() else { return [] }
        if let current = try? locate(), current.lifetime.replaces(document.lifetime) { return [] }
        // Observation alone does not retire the record. A bootstrap or old
        // status row is transport uncertainty, not an unconfirmed effect.
        return document.requests.compactMap { row in
            guard row.outcome == .unknown || row.outcome == .unconfirmed,
                  row.method != "status", row.method != "connect" else { return nil }
            let preferences = row.receipt?["affectsPreferences"] as? Bool
                ?? (row.method == "live_apply_preferences" || row.method == "live_disable"
                    || (row.method == "live_set" && row.ownedMailbox == nil))
            return DeadCellsUnresolvedEffect(method: row.method, requestID: row.requestID,
                                             affectsPreferences: preferences)
        }
    }

    func set(_ write: DeadCellsLiveWrite) throws -> DeadCellsLiveRead {
        guard let session, session.isCurrent else { throw WorkerFailure("not_connected", "deadcells.live.ioError") }
        return try keeping(session) { try session.set(write) }
    }

    func perform(_ request: DeadCellsLiveRequest,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        guard let session, session.isCurrent else { throw WorkerFailure("not_connected", "deadcells.live.ioError") }
        return try keeping(session) { try session.perform(request, verdict: verdict) }
    }

    /// Settle a lost worker's command from the game's retained receipt. Warm
    /// attach only.
    func recoverOutcome(requestID: String) throws -> Bool {
        guard session == nil, let target = try locate() else { return false }
        return try recoverOutcome(requestID: requestID, target: target)
    }

    private func recoverOutcome(requestID: String, target: BackendTarget) throws -> Bool {
        try journal.recoverOutcome(target.lifetime, requestID: requestID, acquire: { _ in
            try DeadCellsLiveSession.endpoint(target, game: game, helper: helper).recoveryLease()
        }, mayReleaseUnconfirmed: { _, receipt in
            // Dead Cells emits SUCCESS only after Boot.update publishes the
            // exact started/completed marker; abort or corrupt markers poison
            // the consumer instead. These ERROR statuses likewise terminate
            // the exact bridge request.
            receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue ||
                (receipt.outcome == MGT_MAILBOX_ERROR.rawValue &&
                    (DeadCellsLiveRefusal(rawValue: receipt.status) != nil ||
                     receipt.status == DeadCellsLiveRefusal.completedUnreadableStatus))
        }, prove: { row, receipt in
            DeadCellsLiveObservation.provenRetainedReceipt(receipt.bytes, method: row.method, requestID: requestID,
                                                           sequence: receipt.key.sequence, proofContext: row.ownedMailbox?.proofContext)
        })
    }

    func revert() throws -> UInt32 {
        guard let session, session.isCurrent else { throw WorkerFailure("not_connected", "deadcells.live.ioError") }
        return try keeping(session) { try session.revert() }
    }

    /// A definite refusal keeps a healthy lease. Anything else ends the session;
    /// its journal record, not this object, keeps the process fenced.
    private func keeping<T>(_ owner: DeadCellsLiveSession, _ body: () throws -> T) throws -> T {
        do { return try body() }
        catch {
            if !owner.usable, session === owner { close() }
            throw error
        }
    }

    /// The running game, nil when none runs. One that an earlier command left
    /// unresolved is refused here, before anything reaches it.
    private func running() throws -> BackendTarget? {
        guard let target = try locate() else { return nil }
        locatedPID = target.lifetime.pid
        do {
            try journal.prepare(target.lifetime, allowConfirmed: true)
            // If the last Worker persisted proof but exited before ACK,
            // release that exact retained ticket without claiming the effect
            // became unknown or sending another game command.
            if let document = try journal.read(),
               let known = document.requests.last(where: { $0.outcome == .confirmed && $0.ownedMailbox != nil }),
               let requestID = known.requestID {
                guard try recoverOutcome(requestID: requestID, target: target) else {
                    throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
                }
            }
        } catch { throw DeadCellsLiveSession.refusal(error, by: journal, for: target.lifetime) }
        return target
    }

    /// The running supported build, nil when none runs, or a definite failure.
    private func locate() throws -> BackendTarget? {
        let game = self.game
        do {
            return try probe.locate { candidate in
                guard Self.supportsExecutable(candidate.executable.url, game: game) else { throw Unsupported() }
            }
        } catch is Unsupported {
            throw WorkerFailure("incompatible", "deadcells.live.unsupportedBuild")
        } catch let error as BackendTargetError {
            throw error.workerFailure
        } catch {
            throw WorkerFailure("not_connected", "deadcells.live.ioError", diagnostic: String(describing: error))
        }
    }

    private static func supportsExecutable(_ url: URL, game: UUID) -> Bool {
        var uuid = UUID().uuid
        let read = withUnsafeMutableBytes(of: &uuid) {
            mgtRdvReadFileUuid(url.path, UInt32(CPU_TYPE_X86_64), UInt32(MH_EXECUTE),
                               $0.bindMemory(to: UInt8.self).baseAddress)
        }
        return read != 0 && UUID(uuid: uuid) == game
    }

    private func verifiedInstallation() -> URL? {
        guard !appID.isEmpty,
              let candidate = SteamBundleInstall.uniqueExecutable("deadcells", home: BackendDataLayout.home,
                                                                   appID: appID, directory: "Dead Cells"),
              Self.supportsExecutable(candidate, game: game),
              (try? DeadCellsDirect.verifiedOverlay(
                  executablePath: candidate.path,
                  patchURL: WorkerConfiguration.manifestURL.deletingLastPathComponent()
                      .appendingPathComponent(DeadCellsDirect.patchResource))) != nil else { return nil }
        return TrainerTargetExecutable(candidate.path).url
    }

    func metricPreEntry(_ opportunity: DeadCellsMetricOpportunity) -> MetricPreEntry? {
        switch opportunity {
        case .unavailable:
            pendingInstallation = nil
            metricAuthority.retire()
            return nil
        case .stopped:
            // A stopped page alone is not evidence. Use the exact compatible,
            // unique installation only when no running target exists, or pin
            // the same selected installation's first actual process before a
            // verified lease arrives. This read neither attaches nor launches.
            do {
                guard let installed = verifiedInstallation() else {
                    pendingInstallation = nil
                    metricAuthority.retire()
                    return nil
                }
                let running = try locate()
                guard running == nil || (pendingInstallation == installed && running?.executable.url == installed) else {
                    pendingInstallation = nil
                    metricAuthority.retire()
                    return nil
                }
                let grant = metricAuthority.observe(acquisition: installed.path, lifetime: running?.lifetime,
                                                     lease: nil, owner: nil)
                pendingInstallation = grant == nil ? nil : installed
                return grant
            } catch {
                pendingInstallation = nil
                metricAuthority.retire()
                return nil
            }
        case .waiting, .ready:
            pendingInstallation = nil
            guard let session, session.isCurrent, session.usable, let lease = session.metricLease else {
                metricAuthority.retire()
                return nil
            }
            let owner: Int32?
            if case .ready(let token) = opportunity { owner = token } else { owner = nil }
            return metricAuthority.observe(acquisition: session.target.executable.url.path,
                                           lifetime: session.target.lifetime, lease: lease, owner: owner)
        }
    }

    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        lifecycle.setEmitter(emit)
        return lifecycle
    }

    func close() {
        pendingInstallation = nil
        metricAuthority.retire()
        session?.close()
        session = nil
    }
}

/// One bound game process: its rendezvous endpoint, the Core lease, and a
/// journal records for mutations. A completed but unconfirmed effect may
/// coexist with a fresh observation. An in-flight/broken transport may not.
final class DeadCellsLiveSession {
    typealias Handoff = (MailboxBootstrapRequest) throws -> [String: Any]
    private typealias Session = RuntimeTargetSession<Void, DeadCellsLiveReceipt>

    /// The only bootstrap answers that prove the game was let go without a mailbox.
    private static let refusals = [
        "incompatible": "deadcells.live.unsupportedBuild", "attach_denied": "deadcells.live.ioError",
        "debugger_start": "deadcells.live.ioError", "debugger_lost": "deadcells.live.ioError",
        "not_connected": "deadcells.live.ioError", "runtime_not_ready": "deadcells.live.waitingForRun",
    ]
    /// One first connection may wait for the player to approve the attach.
    static let connectSeconds: Int64 = 90
    static let exchangeSeconds: Int64 = 5

    private static let disconnected = WorkerFailure("not_connected", "deadcells.live.ioError")
    private static let restartRequired = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
    private static let observationUnavailable = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
    /// An earlier unresolved write refuses this new request; keep its original ID.
    private static let earlierUnknown = WorkerFailure("outcome_unknown", "host.backend.error.earlierOutcomeUnresolved")

    private struct Refused: Error { let refusal: DeadCellsLiveRefusal }

    let target: BackendTarget
    private let endpoint: MailboxEndpoint
    private let journal: RuntimeRecoveryJournal
    private let session: Session
    private let lifecycle: WorkerMailboxLifecycle
    private var lifecycleLease: WorkerMailboxLifecycle.Lease?
    private let handoff: Handoff
    private var lease: CommandMailbox?
    /// The game answered the first connection with a definite refusal.
    private(set) var refusedBootstrap = false

    var isCurrent: Bool { endpoint.isCurrent() }
    var usable: Bool { lease != nil && lease?.tainted == false && session.binding != nil }
    var metricLease: WorkerMailboxLifecycle.Lease? { usable && isCurrent ? lifecycleLease : nil }

    init(_ target: BackendTarget, game: UUID, helper: URL, journal: RuntimeRecoveryJournal,
         lifecycle: WorkerMailboxLifecycle,
         handoff: @escaping Handoff) throws {
        guard FileManager.default.fileExists(atPath: helper.path) else {
            throw WorkerFailure("incompatible", "deadcells.live.unsupportedBuild",
                                diagnostic: "Missing packaged Dead Cells mailbox library.")
        }
        do { endpoint = try Self.endpoint(target, game: game, helper: helper) }
        catch { throw Self.transport(error) }
        self.target = target
        self.journal = journal
        self.lifecycle = lifecycle
        self.handoff = handoff
        session = Session(journal: journal, desired: ())
    }

    static func endpoint(_ target: BackendTarget, game: UUID, helper: URL) throws -> MailboxEndpoint {
        try MailboxEndpoint.forTarget(target, tag: "dc", game: game, helperFile: helper, cpu: CPU_TYPE_X86_64)
    }

    /// Reuse a mailbox already in the game, even one a previous worker
    /// installed. Only a verified absence may attach, and only once.
    func connect() throws -> DeadCellsLiveRead {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.connectSeconds))
        guard session.binding == nil, endpoint.isCurrent() else { throw Self.disconnected }
        let owner = try recovering(target.lifetime) {
            try session.bind(target)
        }
        if try !acquireLease(owner, deadline) {
            // Do not bootstrap anew around an unresolved/known old receipt.
            try recovering(owner.lifetime) { try journal.requireClear(owner.lifetime) }
            let socket = endpoint.path
            let result = try recovering(owner.lifetime) {
                try session.bootstrapMailbox(
                    owner, method: "connect", socketPath: socket, deadline: deadline,
                    definiteRefusals: Set(Self.refusals.keys),
                    current: { ProcessLifetime.identify(owner.lifetime.pid) }
                ) { request in
                    guard request.lifetime.same(owner.lifetime), request.socketPath == socket,
                          endpoint.isCurrent(), lease == nil else { throw MailboxBootstrapPipes.NotSent(request) }
                    return try handoff(request)
                }
            }
            switch result {
            case .notSent:
                throw Self.disconnected
            case .refused(let code):
                refusedBootstrap = true
                throw WorkerFailure(code, Self.refusals[code] ?? "deadcells.live.ioError")
            case .unknown:
                // An indeterminate bootstrap is a transport limitation, not a gameplay write.
                throw Self.restartRequired
            case .released:
                guard try acquireLease(owner, deadline) else { throw Self.disconnected }
            }
        }
        // The authenticated, healthy existing lease has no retained result
        // pending. Any remaining confirmed non-keyed record was already
        // acknowledged, never a reason to replay the effect.
        try recovering(owner.lifetime) { try journal.retireConfirmed(owner.lifetime) }
        return try status(deadline: deadline)
    }

    func status() throws -> DeadCellsLiveRead {
        try status(deadline: ContinuousClock.now.advanced(by: .seconds(Self.exchangeSeconds)))
    }

    private func status(deadline: ContinuousClock.Instant) throws -> DeadCellsLiveRead {
        do {
            return try exchange("status", mutating: false, deadline: deadline, packet: {
                DeadCellsLivePacket.encode(sequence: $0, operation: DeadCellsLivePacket.status)
            }, verdict: { receipt in
                // An opaque or incomplete observation does not confirm a ready snapshot.
                guard let observation = DeadCellsLiveObservation(tokens: receipt.rawTokens,
                                                                 sequence: receipt.sequence),
                      observation.outcome == "-" || observation.outcome == "blocked" else { return .contradicted }
                return .accepted
            })
        } catch let refused as Refused where refused.refusal == .notInRun || refused.refusal == .notStarted {
            // Nothing may be written to the last run now.
            if let owner = session.binding, let previous = session.observed {
                try? session.observe(previous, for: owner, verifiedReady: false)
            }
            return .waiting(pid: target.lifetime.pid, verifiedNoRun: refused.refusal == .notInRun)
        } catch let refused as Refused {
            if let owner = session.binding, let previous = session.observed {
                try session.observe(previous, for: owner, verifiedReady: false)
            }
            throw refused.refusal.failure
        } catch let failure as WorkerFailure where failure.code == "runtime_not_ready" {
            if let owner = session.binding, let previous = session.observed {
                try session.observe(previous, for: owner, verifiedReady: false)
            }
            return .waiting(pid: target.lifetime.pid)
        }
    }

    /// A value is written only in the run the last read observed. The
    /// consumer reads it back; a mismatch there is an unknown outcome.
    func set(_ write: DeadCellsLiveWrite) throws -> DeadCellsLiveRead {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.exchangeSeconds))
        guard let previous = session.observed, session.ready else {
            throw WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
        }
        let run = previous.runID
        let scoped = DeadCellsLiveFields.metricOwnerFields.contains(write.field)
        guard !scoped || previous.metricOwner != nil else { throw Self.disconnected }
        do {
            return try exchange("live_set", affectsPreferences: DeadCellsPreferences.tracks(field: write.field), deadline: deadline, packet: {
                DeadCellsLivePacket.encode(sequence: $0, operation: write.operation, value: write.argument, run: run,
                                           target: scoped ? previous.metricOwner! : 0)
            }, verdict: { receipt in
                // Another run or explicit scope refusal lowers the request to a read.
                guard receipt.runID == run, receipt.outcome != "stale_metric_owner" else { return .stale }
                guard !scoped || receipt.metricOwner == previous.metricOwner else { return .contradicted }
                return write.confirmed(by: receipt) ? .accepted : .contradicted
            })
        } catch let refused as Refused {
            throw refused.refusal.failure
        }
    }

    /// One journaled live command in the observed run. The verdict classifies
    /// the decoded receipt before the journal is confirmed; a contradiction
    /// leaves the record unknown and fences the process.
    func perform(_ request: DeadCellsLiveRequest,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.exchangeSeconds))
        guard session.observed != nil, session.ready else {
            throw WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
        }
        do {
            return try exchange(request.method, requestID: request.requestID, recoverableID: request.recoverableID,
                                recoveryContext: request.recoveryContext, affectsPreferences: request.affectsPreferences,
                                deadline: deadline, packet: { sequence in
                DeadCellsLivePacket.encode(sequence: sequence, operation: request.operation, value: request.value,
                                           run: request.run, target: request.target, payload: request.payload)
            }, verdict: verdict)
        } catch let refused as Refused {
            throw refused.refusal.failure
        }
    }

    /// True once a ready mailbox is leased; false only for a verified absence.
    private func acquireLease(_ owner: Session.Binding, _ deadline: ContinuousClock.Instant) throws -> Bool {
        guard valid(owner, deadline) else { throw Self.disconnected }
        do {
            guard let peer = try endpoint.ping() else { return false }
            guard !peer.tainted else { throw MailboxFailure.restartRequired }
            guard peer.ready else { throw WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun") }
            guard valid(owner, deadline), lease == nil else { throw MailboxFailure.notSent(ETIMEDOUT) }
            let lifecycle = self.lifecycle
            lifecycleLease = try lifecycle.installLease(pid: owner.lifetime.pid, current: endpoint.isCurrent) { token in
                lease = try CommandMailbox(endpoint, onWakeEvent: { code in
                    if code == 2 { lifecycle.receive(.runtimeReady, from: token) }
                })
                return token
            }
            if let lease, lease.receiptPending {
                // A lost producer's completed slot may become retained only
                // during INSTALL. Authenticate its exact key before naming
                // the earlier request; a later lost read has no such key.
                defer { close() }
                throw try pendingReceipt(owner.lifetime, lease: lease)
            }
            return true
        } catch { throw Self.transport(error) }
    }

    private func pendingReceipt(_ lifetime: ProcessLifetime, lease: CommandMailbox) throws -> WorkerFailure {
        guard let requestID = try journal.recoveryRequestID(for: lifetime),
              let row = try journal.ownedMailboxRow(lifetime, requestID: requestID),
              let key = row.ownedMailbox else { return Self.restartRequired }
        do {
            let receipt = try lease.readRetained(key.retained)
            guard receipt.key == key.retained else { return Self.restartRequired }
        } catch MailboxFailure.receiptMismatch { return Self.restartRequired }
        // No native change is sent; Core can now recover the exact old
        // receipt instead of treating this refused connect as a new write.
        return Self.earlierUnknown.aboutEarlierAction(requestID: requestID)
    }

    /// A mutation reserves its original identity before dispatch. Reads do not
    /// reserve a write row. A terminal transport ticket can be acknowledged
    /// after recording an unconfirmed effect, without claiming it succeeded.
    private func exchange(_ method: String, requestID: String? = nil, recoverableID: String? = nil,
                          recoveryContext: Data? = nil, mutating: Bool = true, affectsPreferences: Bool = false,
                          deadline: ContinuousClock.Instant,
                          packet: (UInt64) -> Data?,
                          verdict: (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        guard let owner = session.binding, let lease, valid(owner, deadline) else { throw Self.disconnected }
        let nextKey = lease.nextReceiptKey
        let receiptKey = OwnedMailboxReceiptKey(nextKey, requestID: recoverableID,
                                                lifetime: owner.lifetime, proofContext: recoveryContext)
        let transaction: OnlineMailboxTransaction?
        if mutating {
            if let earlier = try journal.earlierUnconfirmedRequestID(requestID, for: owner.lifetime) {
                throw Self.earlierUnknown.aboutEarlierAction(requestID: earlier).asCompletedUnconfirmed
            }
            transaction = try recovering(owner.lifetime) {
                try journal.beginOnline(owner.lifetime, method: method, requestID: requestID, receiptKey: receiptKey)
            }
        } else { transaction = nil }
        func retireObservation() throws {
            if let previous = session.observed {
                try session.observe(previous, for: owner, verifiedReady: false)
            }
        }
        func withdraw(_ error: Error) -> Error {
            do { try transaction?.withdrawNotStarted(); return error }
            catch { return unknown("Cannot withdraw the \(method) record") }
        }
        func retireReadTransport() -> WorkerFailure {
            // A lost read did not mutate gameplay. If its same native
            // lifetime really is poisoned, report that route limitation.
            retire(endpoint.isCurrent() ? Self.restartRequired : Self.observationUnavailable)
        }
        func transportFailure(_ detail: String) throws -> Never {
            try retireObservation()
            if mutating { throw unknown(detail) }
            throw retireReadTransport()
        }
        func completedUnconfirmed(_ ticket: MailboxTicket, _ detail: String) throws -> Never {
            if let transaction {
                let evidence: [String: Any] = ["method": method, "affectsPreferences": affectsPreferences,
                                               "ackSequence": nextKey.sequence]
                do { try transaction.recordUnconfirmed(evidence) }
                catch { throw unknown("Cannot record the \(method) completion") }
            }
            // Exact transport completion is independent of semantic success.
            // Keep the effect unresolved, but do not strand an otherwise
            // healthy lease. The next real read must establish readiness.
            let failure = mutating
                ? WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown",
                                diagnostic: detail).asCompletedUnconfirmed
                : Self.observationUnavailable
            do {
                if let transaction {
                    try transaction.acknowledgeUnconfirmed { try lease.acknowledge(ticket) }
                } else { try lease.acknowledge(ticket) }
            } catch {
                // Completion is preserved in the journal, but ACK failed:
                // native transport is no longer safe. Do not mark the
                // route reusable just because its business result ended.
                if mutating { throw unknown("Cannot acknowledge completed \(method) receipt") }
                throw retireReadTransport()
            }
            try retireObservation()
            throw failure
        }
        guard valid(owner, deadline) else { throw withdraw(Self.disconnected) }
        let (seconds, fraction) = min(Duration.seconds(8), ContinuousClock.now.duration(to: deadline)).components
        let reply: MailboxCommandReply
        var terminalStatus: Int32?
        do {
            reply = try lease.execute(timeout: Double(seconds) + Double(fraction) / 1e18, classifyError: { status, detail in
                guard let refusal = DeadCellsLiveRefusal(rawValue: status) else {
                    terminalStatus = status
                    return .unknown(detail)
                }
                return .refusal(Refused(refusal: refusal))
            }, packet: { sequence in
                guard let data = packet(sequence) else { throw MailboxFailure.invalidRequest }
                return data
            })
        } catch let refused as Refused {
            throw withdraw(refused)
        } catch MailboxFailure.notStarted(let lost) {
            throw withdraw(lost ? Self.disconnected : WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun"))
        } catch MailboxFailure.rejected, MailboxFailure.invalidRequest, MailboxFailure.notSent {
            let failure = withdraw(Self.disconnected)
            if self.lease != nil {
                retireLifecycleLease()
                try? self.lease?.close()
                self.lease = nil
            }
            throw failure
        } catch MailboxFailure.restartRequired, MailboxFailure.unacknowledged {
            let failure = withdraw(Self.restartRequired)
            if self.lease != nil {
                retireLifecycleLease()
                self.lease?.poison()
                self.lease = nil
            }
            throw failure
        } catch let terminal as MailboxUnconfirmed {
            if terminalStatus == DeadCellsLiveRefusal.completedUnreadableStatus {
                try completedUnconfirmed(terminal.ticket, terminal.detail)
            }
            try transportFailure(terminal.detail)
        } catch {
            try transportFailure(String(describing: error))
        }
        // The transport has already authenticated the exact ticket. A bad
        // domain receipt is a completed but unconfirmed effect, not an
        // in-flight command, while a read simply lacks a usable observation.
        guard let receipt = DeadCellsLiveReceipt(reply.text, sequence: reply.sequence) else {
            try completedUnconfirmed(reply.ticket, "Unrecognized Dead Cells \(method) receipt")
        }
        let outcome = verdict(receipt)
        var refusal: (failure: WorkerFailure, stateful: Bool)?
        switch outcome {
        case .contradicted:
            try completedUnconfirmed(reply.ticket, "The \(method) receipt contradicts its readback")
        case .accepted, .stale:
            break
        case .targetChanged(let failure), .mismatch(let failure):
            refusal = (failure, true)
        case .refused(let failure):
            refusal = (failure, false)
        }
        if let transaction {
            let confirmation: [String: Any] = ["method": method, "ackSequence": reply.sequence, "runId": Int(receipt.runID)]
            do { try transaction.recordConfirmation(confirmation) }
            catch { throw unknown("Cannot record the \(method) receipt") }
        }
        do {
            let acknowledge = {
                guard self.valid(owner, deadline) else { throw Self.disconnected }
                try lease.acknowledge(reply.ticket)
            }
            if let transaction {
                try transaction.acknowledgeConfirmed(acknowledge)
                try transaction.retireConfirmedAfterAck()
            } else { try acknowledge() }
        } catch {
            throw mutating ? retire(Self.restartRequired) : retireReadTransport()
        }
        do { try session.observe(receipt, for: owner, verifiedReady: true) }
        catch {
            throw retire(WorkerFailure("recovery_failed", "deadcells.live.ioError", diagnostic: String(describing: error)))
        }
        let pid = owner.lifetime.pid
        if case .stale = outcome { throw DeadCellsLiveStale(pid: pid, receipt: receipt) }
        if let refusal {
            throw DeadCellsLiveMismatch(pid: pid, receipt: receipt, failure: refusal.failure,
                                        stateful: refusal.stateful)
        }
        return .ready(pid: pid, receipt: receipt)
    }

    private func valid(_ owner: Session.Binding, _ deadline: ContinuousClock.Instant) -> Bool {
        ContinuousClock.now < deadline && session.binding == owner && endpoint.isCurrent()
    }

    private func recovering<T>(_ lifetime: ProcessLifetime, _ body: () throws -> T) throws -> T {
        do { return try body() } catch { throw Self.refusal(error, by: journal, for: lifetime) }
    }

    /// Why `journal` did not admit or settle a request.
    static func refusal(_ error: Error, by journal: RuntimeRecoveryJournal, for lifetime: ProcessLifetime) -> WorkerFailure {
        var reason = error
        if case RecoveryFailure.unknown = error {
            // A new reservation reports any row already there as unknown, even a confirmed one.
            reason = RecoveryFailure.lifetime
            do { try journal.requireClear(lifetime) } catch { reason = error }
        }
        switch reason {
        case let failure as WorkerFailure: return failure
        case RecoveryFailure.unknown:
            // Bootstrap/read journals from earlier versions can represent a
            // transport limitation, not a prior gameplay mutation.
            if let document = try? journal.read(), document.requests.contains(where: {
                $0.outcome == .unknown && ($0.method == "connect" || $0.method == "status")
            }) { return restartRequired }
            return earlierUnknown.aboutEarlierAction(requestID: try? journal.unresolvedRequestID(for: lifetime))
        case is RecoveryFailure: return restartRequired
        default: return WorkerFailure("recovery_failed", "deadcells.live.ioError", diagnostic: String(describing: reason))
        }
    }

    private func retireLifecycleLease() {
        if let token = lifecycleLease { lifecycle.retireLease(token) }
        lifecycleLease = nil
    }

    /// Poison the lease, so the consumer refuses every later one, and drop it.
    private func retire(_ failure: WorkerFailure) -> WorkerFailure {
        retireLifecycleLease()
        lease?.poison()
        lease = nil
        return failure
    }

    private func unknown(_ detail: String) -> WorkerFailure {
        retire(WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: detail))
    }

    static func transport(_ error: Error) -> WorkerFailure {
        if let failure = error as? WorkerFailure { return failure }
        guard let mailbox = error as? MailboxFailure else {
            return WorkerFailure("not_connected", "deadcells.live.ioError", diagnostic: String(describing: error))
        }
        switch mailbox {
        case .restartRequired: return restartRequired
        case .unknown(let detail):
            return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: detail)
        case .incompatible: return WorkerFailure("incompatible", "deadcells.live.unsupportedBuild")
        default: return WorkerFailure("not_connected", "deadcells.live.ioError", diagnostic: String(describing: error))
        }
    }

    func revert() throws -> UInt32 {
        guard let lease else { throw Self.disconnected }
        do {
            let (reply, _) = try lease.control(MailboxControl(1), mutating: true) { reply in
                if reply.status == MGT_RDV_OK { return .accepted }
                return .failed(.refusal(WorkerFailure("operation_failed", "deadcells.live.actionUnavailable",
                                                      diagnostic: reply.diagnostic)))
            }
            return reply.value
        } catch {
            throw Self.transport(error)
        }
    }

    func close() {
        // Invalidate readiness authority before closing the socket. A
        // scheduled read callback may still be executing on its own queue.
        retireLifecycleLease()
        // Closing a lease with an unacknowledged receipt poisons it.
        try? lease?.close()
        lease = nil
        session.detach()
    }
}
#endif
