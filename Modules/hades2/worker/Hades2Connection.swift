import Foundation
import MGTMailboxClient

/// The acquisition deadline also bounds the first status, each continuation
/// and ACK. Only a promoted lease may switch to ordinary per-command budgets.
protocol Hades2ConnectingSource: Hades2ResidentSource {
    func didConnect()
}

/// A prepared, build-verified target, not a discovery or debugger interface.
/// The same peer owns Ping, optional warm-Ping, and lease acquisition.
protocol Hades2PreparedPeer: AnyObject {
    var target: BackendTarget { get }
    var socketPath: String { get }
    func current() -> ProcessLifetime?  // Local identity snapshot, not a blocking discovery.
    var currentProvider: () -> ProcessLifetime? { get }
    func warmPing(until deadline: ContinuousClock.Instant) throws -> MailboxReply?
    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any]
    func ping(until deadline: ContinuousClock.Instant) throws -> MailboxReply?
    func acquire(until deadline: ContinuousClock.Instant, isCurrent: @escaping () -> Bool) throws -> any Hades2ConnectingSource
}

extension Hades2PreparedPeer {
    var currentProvider: () -> ProcessLifetime? { { [weak self] in self?.current() } }
    func warmPing(until deadline: ContinuousClock.Instant) throws -> MailboxReply? { nil }
}

/// Each Connect requires fresh proof. Release, peer identity and an acknowledged
/// resident baseline are three different proofs. Never promote on an earlier one.
struct Hades2Connection {
    let peer: any Hades2PreparedPeer
    let journal: RuntimeRecoveryJournal
    let text: Hades2InstalledText
    let now: () -> ContinuousClock.Instant

    /// Holding a lease is enough to report waiting, never to run commands.
    /// The serial worker either accepts one first status or discards this lease.
    struct Candidate {
        let owner: ProcessLifetime
        let requireLease: () throws -> Void
        let clearConnectDeadline: () -> Void
        let firstStatus: () throws -> (reader: Hades2SnapshotReader, reply: WorkerReply)
        let discard: () throws -> Void
    }

    /// The only bootstrap answers that prove nothing changed in the game.
    private static let refusals: Set<String> = [
        "incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost",
    ]

    private static func refused(_ code: String, _ diagnostic: String?) -> WorkerFailure {
        switch code {
        case "attach_denied":
            return WorkerFailure(code, "hades2.error.attachDenied", diagnostic: diagnostic, arguments: [diagnostic ?? code])
        case "not_connected", "debugger_lost":
            return WorkerFailure("disconnected", "hades2.error.notAttached", diagnostic: diagnostic)
        default:
            return WorkerFailure(code, "hades2.error.commandConnectionUnavailable", diagnostic: diagnostic)
        }
    }

    func prepare(_ target: BackendTarget) throws -> Candidate {
        try translated { try acquire(target) }
    }

    private func translated<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch MailboxFailure.wrongPeer, MailboxFailure.incompatible, MailboxFailure.notSent, RecoveryFailure.lifetime {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        } catch MailboxFailure.rejected(let status, let detail) where status == MGT_RDV_WAITING {
            throw WorkerFailure("waiting", "hades2.error.commandNotExecuted", diagnostic: detail)
        } catch MailboxFailure.rejected(_, let detail) {
            throw WorkerFailure("mailbox_unavailable", "hades2.error.commandConnectionUnavailable", diagnostic: detail)
        } catch MailboxFailure.notStarted(let lost) {
            throw WorkerFailure(lost ? "disconnected" : "waiting", "hades2.error.commandNotExecuted")
        } catch MailboxFailure.unknown(let detail) {
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic: detail)
        } catch MailboxFailure.unacknowledged {
            throw WorkerFailure("mailbox_unacknowledged", "hades2.error.commandConnectionUnavailable")
        } catch MailboxFailure.invalidRequest {
            throw WorkerFailure("invalid_request", "hades2.error.featureCodeTooLong")
        } catch RecoveryFailure.unknown {
            // Like Python bind, distinguish an unresolved command from an
            // interrupted bootstrap. Neither may dispatch another bootstrap.
            if try journal.describe()?["method"] as? String == "transport.bootstrap_mailbox" {
                throw WorkerFailure("restart_required", "hades2.error.restartRequired")
            }
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
        } catch RecoveryFailure.confirmed, MailboxFailure.restartRequired {
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        }
    }

    /// Settle the outcome a lost worker left unknown for `requestID`, from the
    /// game's retained receipt alone, and never send anything that could run it
    /// again. Only this game lifetime's one unknown row, keyed before submission
    /// with these exact request ID bytes, can be proven, and only by a receipt
    /// under that key whose action record passes a strict check (exact request
    /// ID bytes and command). The game is told to drop a receipt that fails the
    /// check, which leaves it needing a restart. Returns true only when the row
    /// is settled and the game unblocked.
    func recoverOutcome(_ target: BackendTarget, requestID: String) throws -> Bool {
        try translated { () throws -> Bool in
            let deadline = now().advanced(by: .seconds(BackendOutcomeRecovery.workerDeadline))
            let owner = target.lifetime
            guard owner.pid > 0, peer.current()?.same(owner) == true,
                  let row = try journal.ownedMailboxRow(owner, requestID: requestID),
                  let key = row.ownedMailbox else { return false }
            // Warm attach only. A game without a healthy resident mailbox has no receipt to read.
            guard let warm = try peer.warmPing(until: deadline), warm.status == MGT_RDV_OK,
                  warm.value == owner.pid, !warm.tainted else { return false }
            let checkCurrent = peer.currentProvider
            // Installing this lease is what makes the game keep the lost lease's receipt.
            let source = try peer.acquire(until: deadline, isCurrent: { checkCurrent()?.same(owner) == true })
            defer { try? source.close(allowSpeedReset: false) }
            guard source.receiptPending else { return false }
            let retained = MailboxRetainedKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                              sequence: key.sequence)
            let receipt: MailboxRetainedReceipt
            do { receipt = try source.readRetained(retained) }
            catch MailboxFailure.receiptMismatch {
                // The game kept another key's receipt. Without that key it cannot be
                // dropped; it keeps blocking every command until the game restarts.
                return false
            }
            guard receipt.key == retained, receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue, receipt.status == 0,
                  let proven = Hades2SnapshotReader.provenRetainedReceipt(receipt.bytes, method: row.method,
                                                                          requestID: requestID) else {
                try source.resolveRetained(retained, accept: false)
                return false
            }
            guard try journal.settleOwnedMailbox(owner, key: key, receipt: proven, release: {
                try self.acceptRetained(source, retained, owner: owner, until: deadline)
            }) else {
                try source.resolveRetained(retained, accept: false)
                return false
            }
            return true
        }
    }

    /// Retry ACCEPT while the game main thread is transiently busy (`MGT_RDV_WAITING`).
    /// `settleOwnedMailbox` has already recorded the row as confirmed, so returning
    /// `waiting` to the Host would strand the row on retry even though the game
    /// never dequeued ACCEPT.
    private func acceptRetained(_ source: any Hades2ConnectingSource, _ key: MailboxRetainedKey,
                                owner: ProcessLifetime, until deadline: ContinuousClock.Instant) throws {
        while true {
            do {
                try source.resolveRetained(key, accept: true)
                return
            } catch MailboxFailure.rejected(let status, let detail) where status == MGT_RDV_WAITING {
                guard peer.current()?.same(owner) == true else { throw MailboxFailure.notSent(ESRCH) }
                guard now() < deadline else { throw MailboxFailure.rejected(status, detail) }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
    }

    private func acquire(_ target: BackendTarget) throws -> Candidate {
        let deadline = now().advanced(by: .seconds(SelectedWorkerCommand.connect.timeout))
        let lost = WorkerFailure("disconnected", "hades2.error.notAttached")
        let restart = WorkerFailure("restart_required", "hades2.error.restartRequired")
        guard target.lifetime.pid > 0, peer.current()?.same(target.lifetime) == true, now() < deadline else { throw lost }
        let session = RuntimeTargetSession<Void, Void>(journal: journal, desired: ())
        let owner = try session.bind(target)
        let checkCurrent = peer.currentProvider
        let current = {
            session.binding == owner && checkCurrent()?.same(owner.lifetime) == true
        }
        var enforceDeadline = true
        // Synchronous journal I/O cannot be preempted. Recheck after it rather
        // than racing an orphaned task or authorizing a late ACK/publication.
        func requireCurrent() throws {
            guard current(), !enforceDeadline || now() < deadline else { throw lost }
        }
        var acquired = false
        defer { if !acquired { session.detach() } }
        try requireCurrent()
        try journal.prepare(owner.lifetime, allowConfirmed: true)
        var warmReady = false
        if let warm = try peer.warmPing(until: deadline) {
            guard !warm.tainted else { throw restart }
            guard warm.status == MGT_RDV_OK, warm.value == owner.lifetime.pid else { throw lost }
            guard warm.ready else { throw WorkerFailure("waiting", "hades2.error.commandNotExecuted") }
            warmReady = true
        }
        if !warmReady {
            var diagnostic: String?
            switch try session.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox",
                socketPath: peer.socketPath, deadline: deadline, definiteRefusals: Self.refusals,
                allowConfirmed: true, current: peer.current, dispatch: { request in
                    let reply = try peer.bootstrap(request)
                    diagnostic = (reply["error"] as? [String: Any])?["diagnostic"] as? String
                    return reply
                }) {
            case .notSent: throw lost
            case .refused(let code): throw Self.refused(code, diagnostic)
            case .unknown: throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
            case .released: break
            }

            // A successful Core Ping has already authenticated its peer and image IDs.
            try requireCurrent()
            guard let pong = try peer.ping(until: deadline) else { throw lost }
            guard !pong.tainted else { throw restart }
            guard pong.status == MGT_RDV_OK, pong.ready, pong.value == owner.lifetime.pid else { throw lost }
        }
        try requireCurrent()
        let source = try peer.acquire(until: deadline, isCurrent: current)
        func requireLease() throws {
            try requireCurrent()
            guard source.lifetime.same(owner.lifetime) else { throw lost }
            guard !source.tainted else { throw restart }
        }
        func discard() throws {
            defer { session.detach() }
            try source.close(allowSpeedReset: false)
        }
        var didConnectSource = false
        func markSourceConnected() {
            guard !didConnectSource else { return }
            didConnectSource = true
            source.didConnect()
        }
        func firstStatus() throws -> (reader: Hades2SnapshotReader, reply: WorkerReply) {
            try requireLease()
            let reader = Hades2SnapshotReader(source: source, text: text, journal: journal, releaseOwner: session.detach)
            let initial = Hades2SnapshotReader.InitialStatus(
                deadline: enforceDeadline ? deadline : now().advanced(by: .seconds(SelectedWorkerCommand.status.timeout)),
                requireLease: requireLease
            )
            let reply = try reader.status(initial: initial)
            try requireLease()
            try session.observe((), for: owner, verifiedReady: true, retireConfirmed: true)
            guard session.ready else { throw restart }
            try requireLease()
            markSourceConnected()
            try requireLease()
            return (reader, reply)
        }
        acquired = true
        return Candidate(
            owner: owner.lifetime,
            requireLease: requireLease,
            clearConnectDeadline: {
                enforceDeadline = false
                markSourceConnected()
            },
            firstStatus: { try translated(firstStatus) },
            discard: discard
        )
    }
}
