import Foundation
import MGTMailboxClient

/// The acquisition deadline also bounds the first status, each continuation
/// and ACK. Only a promoted lease may switch to ordinary per-command budgets.
protocol Hades2ConnectingSource: Hades2ResidentSource {
    func didConnect()
}

/// A prepared, build-verified target, not a discovery or debugger interface.
/// Only the recorded journey supplies one. The same peer owns Ping and lease.
protocol Hades2PreparedPeer: AnyObject {
    var target: BackendTarget { get }
    var socketPath: String { get }
    func current() -> ProcessLifetime?  // Local identity snapshot, not a blocking discovery.
    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any]
    func ping(until deadline: ContinuousClock.Instant) throws -> MailboxReply?
    func acquire(until deadline: ContinuousClock.Instant, isCurrent: @escaping () -> Bool) throws -> any Hades2ConnectingSource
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
        let firstStatus: () throws -> (reader: Hades2SnapshotReader, reply: WorkerReply)
        let discard: () throws -> Void
    }

    func prepare(_ target: BackendTarget) throws -> Candidate {
        try translated { try acquire(target) }
    }

    private func translated<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch MailboxFailure.wrongPeer, MailboxFailure.incompatible, MailboxFailure.notSent, RecoveryFailure.lifetime {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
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

    private func acquire(_ target: BackendTarget) throws -> Candidate {
        let deadline = now().advanced(by: .seconds(SelectedWorkerCommand.connect.timeout))
        let lost = WorkerFailure("disconnected", "hades2.error.notAttached")
        let restart = WorkerFailure("restart_required", "hades2.error.restartRequired")
        guard target.lifetime.pid > 0, peer.current()?.same(target.lifetime) == true, now() < deadline else { throw lost }
        let session = RuntimeTargetSession<Void, Void>(journal: journal, desired: ())
        let owner = try session.bind(target)
        let current = { [weak peer] in
            session.binding == owner && peer?.current()?.same(owner.lifetime) == true
        }
        // Synchronous journal I/O cannot be preempted. Recheck after it rather
        // than racing an orphaned task or authorizing a late ACK/publication.
        func requireCurrent() throws {
            guard current(), now() < deadline else { throw lost }
        }
        var acquired = false
        defer { if !acquired { session.detach() } }
        switch try session.bootstrapMailbox(owner, method: "transport.bootstrap_mailbox",
            socketPath: peer.socketPath, deadline: deadline, definiteRefusals: ["incompatible"],
            allowConfirmed: true, current: peer.current, dispatch: peer.bootstrap) {
        case .notSent: throw lost
        case .refused: throw WorkerFailure("incompatible", "hades2.error.commandConnectionUnavailable")
        case .unknown: throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
        case .released: break
        }

        // A successful Core Ping has already authenticated its peer and image IDs.
        try requireCurrent()
        guard let pong = try peer.ping(until: deadline) else { throw lost }
        guard !pong.tainted else { throw restart }
        guard pong.status == MGT_RDV_OK, pong.ready, pong.value == owner.lifetime.pid else { throw lost }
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
        func firstStatus() throws -> (reader: Hades2SnapshotReader, reply: WorkerReply) {
            try requireLease()
            let reader = Hades2SnapshotReader(source: source, text: text, releaseOwner: session.detach)
            // The first status can synchronize resident state. Persist its own
            // receipt before ACK, independently of the completed bootstrap.
            let pending = try journal.begin(owner.lifetime, method: "status", allowConfirmed: true)
            let reply: WorkerReply
            var decoded = false
            do {
                try requireLease()
                let initial = Hades2SnapshotReader.InitialStatus(deadline: deadline, requireLease: requireLease) {
                    decoded = true
                    try requireLease()
                    guard try journal.finish(pending, outcome: .confirmed, receipt: [:]) else { throw lost }
                }
                reply = try reader.status(initial: initial)
            } catch let failure as WorkerFailure where !decoded && !source.tainted &&
                ["waiting", "disconnected", "resident_generation_missing"].contains(failure.code) {
                // A proved pre-execution refusal leaves no uncertain status. A
                // lost owner after decoding must never reach this branch.
                guard try journal.finish(pending) else { throw lost }
                throw failure
            }
            try requireLease()
            guard try journal.finish(pending) else { throw restart }
            try requireLease()
            try session.observe((), for: owner, verifiedReady: true, retireConfirmed: true)
            guard session.ready else { throw restart }
            try requireLease()
            source.didConnect()
            try requireLease()
            return (reader, reply)
        }
        acquired = true
        return Candidate(owner: owner.lifetime, requireLease: requireLease,
                         firstStatus: { try translated(firstStatus) }, discard: discard)
    }
}
