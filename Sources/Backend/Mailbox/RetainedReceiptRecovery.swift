#if canImport(Darwin)
import Foundation
import MGTMailboxClient

extension CommandMailbox: RetainedReceiptLease {}

extension MailboxEndpoint {
    /// Lease a mailbox that is already in the game. Nil without a healthy one,
    /// which then has no receipt to read. Never bootstraps.
    func recoveryLease() throws -> CommandMailbox? {
        guard let peer = try ping(), !peer.tainted else { return nil }
        guard peer.ready else { throw MailboxFailure.rejected(Int32(MGT_RDV_WAITING), "Game mailbox is not ready") }
        return try CommandMailbox(self)
    }
}

extension RuntimeRecoveryJournal {
    /// Settle the outcome a lost worker left unknown for `requestID`, from the
    /// game's retained receipt alone. Nothing is sent that could run it again.
    ///
    /// Only this lifetime's one unknown row, keyed before its submission with
    /// these exact request ID bytes, can be proven, and only by a successful
    /// receipt under that key for which `prove` returns the record to journal.
    /// Installing the lease is what makes the game keep the lost lease's
    /// receipt. A receipt that proves nothing is rejected, which leaves the game
    /// needing a restart. Another key's receipt cannot be dropped without that
    /// key; it blocks every command until the game restarts.
    ///
    /// True only when the row is settled and the game unblocked. Fails with
    /// `waiting`, having settled nothing, when the game was briefly too busy to
    /// answer: only then may the Host ask again. Call it on a fresh worker,
    /// before it binds the game.
    func recoverOutcome(
        _ owner: ProcessLifetime, requestID: String, now: () -> ContinuousClock.Instant = { .now },
        acquire: (ContinuousClock.Instant) throws -> (any RetainedReceiptLease)?,
        prove: (_ row: RecoveryDocument.Entry, _ receipt: MailboxRetainedReceipt) -> [String: Any]?
    ) throws -> Bool {
        let deadline = now().advanced(by: .seconds(BackendOutcomeRecovery.workerDeadline))
        guard let row = try ownedMailboxRow(owner, requestID: requestID), let key = row.ownedMailbox,
              let lease = try Self.unsettled({ try acquire(deadline) }) else { return false }
        defer { try? lease.close() }
        guard lease.receiptPending else { return false }
        let receipt: MailboxRetainedReceipt
        do { receipt = try Self.unsettled { try lease.readRetained(key.retained) } }
        catch MailboxFailure.receiptMismatch { return false }
        if receipt.key == key.retained, receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue, receipt.status == 0,
           let proven = prove(row, receipt),
           try settleOwnedMailbox(owner, key: key, receipt: proven, release: {
               try Self.accept(key.retained, on: lease, until: deadline, now: now)
           }) {
            return true
        }
        try Self.unsettled { try lease.resolveRetained(key.retained, accept: false) }
        return false
    }

    /// The row is still unknown here, so a later attempt can find it again.
    private static func unsettled<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch MailboxFailure.rejected(let status, let detail) where status == MGT_RDV_WAITING {
            throw WorkerFailure("waiting", "host.backend.error.operationFailed", diagnostic: detail)
        }
    }

    /// The row is already confirmed, so another attempt would no longer find
    /// it. Retry here while the game's main thread has not taken the request
    /// and another exchange still fits before the deadline.
    private static func accept(_ key: MailboxRetainedKey, on lease: any RetainedReceiptLease,
                               until deadline: ContinuousClock.Instant, now: () -> ContinuousClock.Instant) throws {
        while true {
            do { return try lease.resolveRetained(key, accept: true) }
            catch MailboxFailure.rejected(let status, _) where status == MGT_RDV_WAITING
                && now().advanced(by: .seconds(MailboxEndpoint.exchangeSeconds)) < deadline {
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
    }
}
#endif
