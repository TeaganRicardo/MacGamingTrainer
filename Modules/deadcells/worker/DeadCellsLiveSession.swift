#if canImport(Darwin)
import Darwin
import Foundation
import MGTMailboxClient

/// The Direct route: the one running Dead Cells that module.json describes,
/// and at most one session bound to it, plus bounded Steam URL launch.
final class DeadCellsDirectRoute: DeadCellsLiveRoute {
    private struct Unsupported: Error {}

    private let probe: BackendTargetProbe
    private let game: UUID
    private let steamAppID: String
    private let helper: URL
    private let journal: RuntimeRecoveryJournal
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
        let fields = try BackendFiles.json(Data(contentsOf: manifest))
        guard let target = fields["targetApplication"] as? [String: Any],
              let build = fields["supportedBuild"] as? [String: Any],
              let uuid = (build["uuid"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw BackendTargetError.invalidManifest
        }
        probe = try BackendTargetProbe(targetApplication: target)
        game = uuid
        steamAppID = (fields["steamAppId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "588650"
        helper = manifest.deletingLastPathComponent().appendingPathComponent(DeadCellsDirect.helper)
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("direct-request.json"),
                                         codec: JournalFormat.singleRequest(version: 1, supportsOwnedMailbox: true))
    }

    func launch() throws {
        guard let url = URL(string: "steam://rungameid/\(steamAppID)") else {
            throw WorkerFailure("operation_failed", "deadcells.live.ioError")
        }
        try WorkerSteamLaunch.open(url)
    }

    func observe() throws -> DeadCellsLiveRead {
        if let session {
            if session.isCurrent { return try keeping(session) { try session.status() } }
            close()
        }
        guard let target = try locate() else { return .stopped }
        locatedPID = target.lifetime.pid
        if let refused, refused.lifetime.same(target.lifetime) { throw refused.failure }
        boundaryThread = nil
        let fresh = try DeadCellsLiveSession(target, game: game, helper: helper, journal: journal) {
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

    func set(_ write: DeadCellsLiveWrite) throws -> DeadCellsLiveRead {
        try set(write, requestID: nil)
    }

    func set(_ write: DeadCellsLiveWrite, requestID: String?) throws -> DeadCellsLiveRead {
        guard let session, session.isCurrent else { throw WorkerFailure("not_connected", "deadcells.live.ioError") }
        return try keeping(session) { try session.set(write, requestID: requestID) }
    }

    func perform(_ request: DeadCellsLiveRequest,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        try perform(request, requestID: nil, verdict: verdict)
    }

    func perform(_ request: DeadCellsLiveRequest, requestID: String?,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        guard let session, session.isCurrent else { throw WorkerFailure("not_connected", "deadcells.live.ioError") }
        return try keeping(session) { try session.perform(request, requestID: requestID, verdict: verdict) }
    }

    /// Settle a lost worker's unknown request from the game's retained receipt
    /// on a fresh worker before binding. Fails closed when the journal row or
    /// (genHi, genLo, seq) proof is missing, non-unique, or invalid.
    func recoverOutcome(requestID: String) throws -> Bool {
        guard session == nil else { return false }
        let deadline = ContinuousClock.now.advanced(by: .seconds(BackendOutcomeRecovery.workerDeadline))
        guard let target = try locate(),
              let row = try journal.ownedMailboxRow(target.lifetime, requestID: requestID),
              let key = row.ownedMailbox else {
            return false
        }
        let owner = target.lifetime
        let executable = target.executable.url
        let endpoint: MailboxEndpoint
        do {
            endpoint = try MailboxEndpoint(tag: "dc", pid: owner.pid, game: game, helperFile: helper,
                                           cpu: CPU_TYPE_X86_64) {
                guard ProcessLifetime.identify(owner.pid)?.same(owner) == true,
                      let path = TrainerTargetExecutable.path(for: owner.pid) else { return false }
                return TrainerTargetExecutable(path).url == executable
            }
        } catch {
            return false
        }
        guard let peer = try? endpoint.ping(), !peer.tainted, peer.ready else { return false }
        let lease: CommandMailbox
        do { lease = try CommandMailbox(endpoint) } catch { return false }
        defer { try? lease.close() }
        guard lease.receiptPending else { return false }
        let retained = MailboxRetainedKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                          sequence: key.sequence)
        let receipt: MailboxRetainedReceipt
        do { receipt = try lease.readRetained(retained) }
        catch MailboxFailure.receiptMismatch { return false }
        guard receipt.key == retained, receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue, receipt.status == 0,
              let proven = DeadCellsLiveReceipt.provenRetainedReceipt(receipt.bytes, method: row.method,
                                                                      requestID: requestID, sequence: key.sequence) else {
            try? lease.resolveRetained(retained, accept: false)
            return false
        }
        guard try journal.settleOwnedMailbox(owner, key: key, receipt: proven, release: {
            try self.acceptRetained(lease, retained, owner: owner, until: deadline)
        }) else {
            try? lease.resolveRetained(retained, accept: false)
            return false
        }
        return true
    }

    private func acceptRetained(_ lease: CommandMailbox, _ key: MailboxRetainedKey,
                                owner: ProcessLifetime, until deadline: ContinuousClock.Instant) throws {
        while true {
            do {
                try lease.resolveRetained(key, accept: true)
                return
            } catch MailboxFailure.rejected(let status, let detail) where status == MGT_RDV_WAITING {
                guard ProcessLifetime.identify(owner.pid)?.same(owner) == true else {
                    throw MailboxFailure.notSent(ESRCH)
                }
                guard ContinuousClock.now < deadline else { throw MailboxFailure.rejected(status, detail) }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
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

    /// The running supported build, nil when none runs, or a definite failure.
    private func locate() throws -> BackendTarget? {
        let game = self.game
        do {
            return try probe.locate { candidate in
                var uuid = UUID().uuid
                let read = withUnsafeMutableBytes(of: &uuid) {
                    mgtRdvReadFileUuid(candidate.executable.url.path, UInt32(CPU_TYPE_X86_64), UInt32(MH_EXECUTE),
                                       $0.bindMemory(to: UInt8.self).baseAddress)
                }
                guard read != 0, UUID(uuid: uuid) == game else { throw Unsupported() }
            }
        } catch is Unsupported {
            throw WorkerFailure("incompatible", "deadcells.live.unsupportedBuild")
        } catch BackendTargetError.ambiguous {
            throw WorkerFailure("ambiguous_target", "deadcells.live.ioError")
        } catch {
            throw WorkerFailure("not_connected", "deadcells.live.ioError", diagnostic: String(describing: error))
        }
    }

    func close() {
        session?.close()
        session = nil
    }
}

/// One bound game process: its rendezvous endpoint, the Core lease, and a
/// journal record around every exchange. A record that is not resolved keeps
/// the process fenced across worker restarts until the game restarts.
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
    private static let restartRequired = WorkerFailure("restart_required", "deadcells.live.unknownOutcome")

    private struct Refused: Error { let refusal: DeadCellsLiveRefusal }

    let target: BackendTarget
    private let endpoint: MailboxEndpoint
    private let journal: RuntimeRecoveryJournal
    private let session: Session
    private let handoff: Handoff
    private var lease: CommandMailbox?
    /// The game answered the first connection with a definite refusal.
    private(set) var refusedBootstrap = false

    var isCurrent: Bool { endpoint.isCurrent() }
    var usable: Bool { lease != nil && lease?.tainted == false && session.binding != nil }

    init(_ target: BackendTarget, game: UUID, helper: URL, journal: RuntimeRecoveryJournal,
         handoff: @escaping Handoff) throws {
        guard FileManager.default.fileExists(atPath: helper.path) else {
            throw WorkerFailure("incompatible", "deadcells.live.unsupportedBuild",
                                diagnostic: "Missing packaged Dead Cells mailbox library.")
        }
        let owner = target.lifetime, executable = target.executable.url
        do {
            endpoint = try MailboxEndpoint(tag: "dc", pid: owner.pid, game: game, helperFile: helper,
                                           cpu: CPU_TYPE_X86_64) {
                guard ProcessLifetime.identify(owner.pid)?.same(owner) == true,
                      let path = TrainerTargetExecutable.path(for: owner.pid) else { return false }
                return TrainerTargetExecutable(path).url == executable
            }
        } catch { throw DeadCellsLiveSession.transport(error) }
        self.target = target
        self.journal = journal
        self.handoff = handoff
        session = Session(journal: journal, desired: ())
    }

    /// Reuse a mailbox already in the game, even one a previous worker
    /// installed. Only a verified absence may attach, and only once.
    func connect() throws -> DeadCellsLiveRead {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.connectSeconds))
        guard session.binding == nil, endpoint.isCurrent() else { throw Self.disconnected }
        let owner = try recovering {
            let binding = try session.bind(target)
            try journal.requireClear(binding.lifetime)
            return binding
        }
        if try !acquireLease(owner, deadline) {
            let socket = endpoint.path
            let result = try recovering {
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
                throw WorkerFailure("outcome_unknown", "deadcells.live.unknownOutcome")
            case .released:
                guard try acquireLease(owner, deadline) else { throw Self.disconnected }
            }
        }
        return try status(deadline: deadline)
    }

    func status() throws -> DeadCellsLiveRead {
        try status(deadline: ContinuousClock.now.advanced(by: .seconds(Self.exchangeSeconds)))
    }

    private func status(deadline: ContinuousClock.Instant) throws -> DeadCellsLiveRead {
        do {
            return try exchange("status", deadline: deadline, packet: {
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
            return .waiting(pid: target.lifetime.pid)
        } catch let refused as Refused {
            throw refused.refusal.failure
        }
    }

    /// A value is written only in the run the last read observed. The
    /// consumer reads it back; a mismatch there is an unknown outcome.
    func set(_ write: DeadCellsLiveWrite, requestID: String? = nil) throws -> DeadCellsLiveRead {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.exchangeSeconds))
        guard let run = session.observed?.runID, session.ready else {
            throw WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
        }
        do {
            return try exchange("live_set", requestID: requestID, deadline: deadline, packet: {
                DeadCellsLivePacket.encode(sequence: $0, operation: write.operation, value: write.argument, run: run)
            }, verdict: { receipt in
                // Another run lowers the request to a read.
                guard receipt.runID == run else { return .stale }
                return write.confirmed(by: receipt) ? .accepted : .contradicted
            })
        } catch let refused as Refused {
            throw refused.refusal.failure
        }
    }

    /// One journaled live command in the observed run. The verdict classifies
    /// the decoded receipt before the journal is confirmed; a contradiction
    /// leaves the record unknown and fences the process.
    func perform(_ request: DeadCellsLiveRequest, requestID: String? = nil,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.exchangeSeconds))
        guard session.observed != nil, session.ready else {
            throw WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
        }
        do {
            return try exchange(request.method, requestID: requestID, deadline: deadline, packet: { sequence in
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
            lease = try CommandMailbox(endpoint)
            return true
        } catch { throw Self.transport(error) }
    }

    /// One journaled command. The record is written before the packet and
    /// stays unknown unless the consumer proves that nothing ran or a decoded
    /// receipt confirms it. Nothing is ever sent again for an unknown one.
    private func exchange(_ method: String, requestID: String? = nil, deadline: ContinuousClock.Instant,
                          packet: (UInt64) -> Data?,
                          verdict: (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        guard let owner = session.binding, let lease, valid(owner, deadline) else { throw Self.disconnected }
        let next = lease.nextReceiptKey
        let receiptKey: OwnedMailboxReceiptKey?
        if let requestID, owner.lifetime.nativeReceiptStartToken != nil {
            receiptKey = OwnedMailboxReceiptKey(generationHigh: next.generationHigh, generationLow: next.generationLow,
                                                sequence: next.sequence, requestID: requestID)
        } else {
            receiptKey = nil
        }
        let pending: RecoveryRequest
        do {
            if let receiptKey, journal.codec.supportsOwnedMailbox {
                pending = try journal.beginOwnedMailbox(owner.lifetime, method: method, key: receiptKey)
            } else {
                pending = try journal.begin(owner.lifetime, method: method)
            }
        }
        catch is RecoveryFailure { throw Self.restartRequired }
        catch { throw WorkerFailure("recovery_failed", "deadcells.live.ioError", diagnostic: String(describing: error)) }
        // Nothing reached the game: withdraw this reservation, and only this one.
        func withdraw(_ error: Error) -> Error {
            if (try? journal.finish(pending)) == true { return error }
            return unknown("Cannot withdraw the \(method) record")
        }
        guard valid(owner, deadline) else { throw withdraw(Self.disconnected) }
        let (seconds, fraction) = min(Duration.seconds(8), ContinuousClock.now.duration(to: deadline)).components
        let reply: MailboxCommandReply
        do {
            reply = try lease.execute(timeout: Double(seconds) + Double(fraction) / 1e18, classifyError: { status, detail in
                guard let refusal = DeadCellsLiveRefusal(rawValue: status) else { return .unknown(detail) }
                return .refusal(Refused(refusal: refusal))
            }, packet: { sequence in
                guard let data = packet(sequence) else { throw MailboxFailure.invalidRequest }
                return data
            })
        } catch let refused as Refused {
            // The consumer proved that nothing ran, and Core acknowledged it.
            throw withdraw(refused)
        } catch MailboxFailure.notStarted(let lost) {
            throw withdraw(lost ? Self.disconnected : WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun"))
        } catch MailboxFailure.rejected, MailboxFailure.invalidRequest, MailboxFailure.notSent {
            let failure = withdraw(Self.disconnected)
            if self.lease != nil {
                try? self.lease?.close()
                self.lease = nil
            }
            throw failure
        } catch MailboxFailure.restartRequired, MailboxFailure.unacknowledged {
            let failure = withdraw(Self.restartRequired)
            if self.lease != nil {
                self.lease?.poison()
                self.lease = nil
            }
            throw failure
        } catch {
            throw unknown(String(describing: error))
        }
        guard valid(owner, deadline), reply.sequence > 0,
              let receipt = DeadCellsLiveReceipt(reply.text, sequence: reply.sequence) else {
            throw unknown("Unrecognized Dead Cells \(method) receipt")
        }
        let outcome = verdict(receipt)
        var refusal: (failure: WorkerFailure, stateful: Bool)?
        switch outcome {
        case .contradicted:
            throw unknown("The \(method) receipt contradicts its readback")
        case .accepted, .stale:
            break
        case .targetChanged(let failure), .mismatch(let failure):
            refusal = (failure, true)
        case .refused(let failure):
            refusal = (failure, false)
        }
        let confirmation: [String: Any] = ["method": method, "ackSequence": reply.sequence, "runId": Int(receipt.runID)]
        guard (try? journal.finish(pending, outcome: .confirmed, receipt: confirmation)) == true else {
            throw unknown("Cannot record the \(method) receipt")
        }
        // The receipt is recorded; a lost acknowledgement leaves it confirmed.
        guard valid(owner, deadline) else { throw retire(Self.restartRequired) }
        do { try lease.acknowledge(reply.ticket) } catch { throw retire(Self.restartRequired) }
        guard (try? journal.finish(pending)) == true else { throw retire(Self.restartRequired) }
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

    private func recovering<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch let failure as WorkerFailure { throw failure }
        catch is RecoveryFailure { throw Self.restartRequired }
        catch { throw WorkerFailure("recovery_failed", "deadcells.live.ioError", diagnostic: String(describing: error)) }
    }

    /// Poison the lease, so the consumer refuses every later one, and drop it.
    private func retire(_ failure: WorkerFailure) -> WorkerFailure {
        lease?.poison()
        lease = nil
        return failure
    }

    private func unknown(_ detail: String) -> WorkerFailure {
        retire(WorkerFailure("outcome_unknown", "deadcells.live.unknownOutcome", diagnostic: detail))
    }

    static func transport(_ error: Error) -> WorkerFailure {
        if let failure = error as? WorkerFailure { return failure }
        guard let mailbox = error as? MailboxFailure else {
            return WorkerFailure("not_connected", "deadcells.live.ioError", diagnostic: String(describing: error))
        }
        switch mailbox {
        case .restartRequired: return restartRequired
        case .unknown(let detail):
            return WorkerFailure("outcome_unknown", "deadcells.live.unknownOutcome", diagnostic: detail)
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
        // Closing a lease with an unacknowledged receipt poisons it.
        try? lease?.close()
        lease = nil
        session.detach()
    }
}
#endif
