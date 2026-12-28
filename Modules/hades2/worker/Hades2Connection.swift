import Foundation
import MGTMailboxClient

/// The acquisition deadline also bounds the first status, each continuation
/// and ACK. Only a promoted lease may switch to ordinary per-command budgets.
protocol Hades2ConnectingSource: Hades2ResidentSource {
    func didConnect()
    /// The lease that can resolve a lost worker's retained receipt.
    var recoveryLease: (any RetainedReceiptLease)? { get }
}

extension Hades2ConnectingSource {
    var recoveryLease: (any RetainedReceiptLease)? { nil }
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
        let metricBinding: RuntimeTargetSession<Void, Void>.Binding
        let metricExecutable: URL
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
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: detail)
        } catch MailboxFailure.unacknowledged {
            throw WorkerFailure("mailbox_unacknowledged", "hades2.error.commandConnectionUnavailable")
        } catch MailboxFailure.invalidRequest {
            throw WorkerFailure("invalid_request", "hades2.error.featureCodeTooLong")
        } catch RecoveryFailure.unknown {
            // Like Python bind, distinguish an unresolved command from an
            // interrupted bootstrap. Neither may dispatch another bootstrap.
            if try journal.describe()?["method"] as? String == "transport.bootstrap_mailbox" {
                throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
            }
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
                .aboutEarlierAction(requestID: try? journal.unresolvedRequestID(for: peer.target.lifetime))
        } catch RecoveryFailure.confirmed, MailboxFailure.restartRequired {
            throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        }
    }

    /// Settle a lost worker's request from the game's retained receipt. Warm
    /// attach only: a game without a healthy resident mailbox has no receipt.
    func recoverOutcome(_ target: BackendTarget, requestID: String) throws -> Bool {
        let owner = target.lifetime
        guard owner.pid > 0, peer.current()?.same(owner) == true else { return false }
        return try journal.recoverOutcome(owner, requestID: requestID, now: now, acquire: { deadline in
            guard let warm = try peer.warmPing(until: deadline), warm.status == MGT_RDV_OK,
                  warm.value == owner.pid, !warm.tainted else { return nil }
            guard warm.ready else { throw MailboxFailure.rejected(Int32(MGT_RDV_WAITING), "Game mailbox is not ready") }
            let checkCurrent = peer.currentProvider
            return try peer.acquire(until: deadline, isCurrent: { checkCurrent()?.same(owner) == true }).recoveryLease
        }, mayReleaseUnconfirmed: { row, receipt in
            guard receipt.status == 0 else { return false }
            return Hades2SnapshotReader.mayReleaseRetainedReceipt(receipt.bytes, method: row.method, requestID: requestID)
        }, prove: { row, receipt in
            Hades2SnapshotReader.provenRetainedReceipt(receipt.bytes, method: row.method, requestID: requestID)
        })
    }

    private func acquire(_ target: BackendTarget) throws -> Candidate {
        // The Host's own deadline, less the time a reply needs, bounds every step.
        var deadline = now().advanced(by: .seconds(SelectedWorkerCommand.connect.timeout))
        if let requestDeadline = Hades2Mailbox.requestDeadline { deadline = min(deadline, requestDeadline) }
        let lost = WorkerFailure("disconnected", "hades2.error.notAttached")
        let restart = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        guard target.lifetime.pid > 0, peer.current()?.same(target.lifetime) == true, now() < deadline else { throw lost }
        let session = RuntimeTargetSession<Void, Void>(journal: journal, desired: ())
        let owner = try session.bind(target)
        let checkCurrent = peer.currentProvider
        let current = {
            session.binding == owner && checkCurrent()?.same(owner.lifetime) == true
        }
        var enforceDeadline = true
        // Synchronous journal I/O cannot be preempted. Recheck after it rather
        // than racing an orphaned task or authorizing a late request.
        func requireCurrent() throws {
            guard current(), !enforceDeadline || now() < deadline else { throw lost }
        }
        // Do not start a rendezvous exchange that could still be running at the deadline.
        func requireExchange() throws {
            try requireCurrent()
            guard now().advanced(by: .seconds(MailboxEndpoint.exchangeSeconds)) < deadline else { throw lost }
        }
        var acquired = false
        defer { if !acquired { session.detach() } }
        try requireCurrent()
        try journal.prepare(owner.lifetime, allowConfirmed: true)
        var warmReady = false
        try requireExchange()
        if let warm = try peer.warmPing(until: deadline) {
            guard !warm.tainted else { throw restart }
            if warm.receiptPending {
                if let id = try journal.recoveryRequestID(for: owner.lifetime) {
                    throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction(requestID: id)
                }
                throw restart
            }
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
            case .unknown: throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            case .released: break
            }

            // A successful Core Ping has already authenticated its peer and image IDs.
            try requireExchange()
            guard let pong = try peer.ping(until: deadline) else { throw lost }
            guard !pong.tainted else { throw restart }
            if pong.receiptPending {
                if let id = try journal.recoveryRequestID(for: owner.lifetime) {
                    throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction(requestID: id)
                }
                throw restart
            }
            guard pong.status == MGT_RDV_OK, pong.ready, pong.value == owner.lifetime.pid else { throw lost }
        }
        try requireExchange()
        let source = try peer.acquire(until: deadline, isCurrent: current)
        // After a reply, only the process and its lease still matter: a passed
        // deadline cannot make what the game already ran a definite failure.
        func requireOwner() throws {
            guard current(), source.lifetime.same(owner.lifetime) else { throw lost }
            guard !source.tainted else { throw restart }
        }
        func requireLease() throws {
            try requireCurrent()
            try requireOwner()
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
            let reader = Hades2SnapshotReader(source: source, text: text, journal: journal, releaseOwner: session.detach,
                                              metricBinding: owner, metricExecutable: target.executable.url.resolvingSymlinksInPath())
            let initial = Hades2SnapshotReader.InitialStatus(
                deadline: enforceDeadline ? deadline : now().advanced(by: .seconds(SelectedWorkerCommand.status.timeout)),
                requireLease: requireLease, requireOwner: requireOwner
            )
            let reply = try reader.status(initial: initial)
            try requireOwner()
            try session.observe((), for: owner, verifiedReady: true, retireConfirmed: true)
            guard session.ready else { throw restart }
            try requireOwner()
            markSourceConnected()
            try requireOwner()
            // The connection is made. Each later command has its own budget.
            enforceDeadline = false
            return (reader, reply)
        }
        acquired = true
        return Candidate(
            owner: owner.lifetime,
            metricBinding: owner,
            metricExecutable: target.executable.url.resolvingSymlinksInPath(),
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
