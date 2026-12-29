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
    /// A structurally authenticated terminal receipt may release transport
    /// without proving the business effect only when the module confirms the
    /// runtime route itself remains usable; its unresolved row stays.
    /// A different key or invalid transport never receives that release.
    ///
    /// True only when the row is settled and the game unblocked. Fails with
    /// `waiting`, having settled nothing, when the game was briefly too busy to
    /// answer: only then may the Host ask again. Call it on a fresh worker,
    /// before it binds the game.
    func recoverOutcome(
        _ owner: ProcessLifetime, requestID: String, now: () -> ContinuousClock.Instant = { .now },
        acquire: (ContinuousClock.Instant) throws -> (any RetainedReceiptLease)?,
        mayReleaseUnconfirmed: (_ row: RecoveryDocument.Entry, _ receipt: MailboxRetainedReceipt) -> Bool = { _, _ in false },
        provesNotStarted: (_ row: RecoveryDocument.Entry, _ receipt: MailboxRetainedReceipt) -> Bool = { _, _ in false },
        prove: (_ row: RecoveryDocument.Entry, _ receipt: MailboxRetainedReceipt) -> [String: Any]?
    ) throws -> Bool {
        let deadline = now().advanced(by: .seconds(BackendOutcomeRecovery.workerDeadline))
        guard let row = try ownedMailboxRow(owner, requestID: requestID), let key = row.ownedMailbox,
              let lease = try Self.unsettled({ try acquire(deadline) }) else { return false }
        defer { try? lease.close() }
        // The old producer may have recorded its terminal proof and ACKed
        // before its JSONL response was lost. A verified new lease with no
        // retained receipt proves that the transport is released, not that
        // an unconfirmed game effect has succeeded.
        if !lease.receiptPending {
            if let status = row.refusalStatus,
               try settleRefusedOwnedMailbox(owner, key: key, status: status, release: {}) {
                throw RecoveredNotStartedOutcome()
            }
            if row.outcome == .unconfirmed { throw RecoveredUnconfirmedOutcome() }
            if row.outcome == .confirmed, let receipt = row.receipt {
                return try settleOwnedMailbox(owner, key: key, receipt: receipt, release: {})
            }
            return false
        }
        let receipt: MailboxRetainedReceipt
        do { receipt = try Self.unsettled { try lease.readRetained(key.retained) } }
        catch MailboxFailure.receiptMismatch { return false }
        let complete = receipt.key == key.retained &&
            (receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue && receipt.status == 0 ||
             receipt.outcome == MGT_MAILBOX_ERROR.rawValue && receipt.status != 0)
        if complete, receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue, row.outcome == .confirmed, let recorded = row.receipt,
           try settleOwnedMailbox(owner, key: key, receipt: recorded, release: {
               try Self.accept(key.retained, on: lease, until: deadline, now: now)
           }) { return true }
        if complete, receipt.outcome == MGT_MAILBOX_ERROR.rawValue,
           row.refusalStatus == receipt.status || row.outcome == .unknown && provesNotStarted(row, receipt),
           try settleRefusedOwnedMailbox(owner, key: key, status: receipt.status, release: {
               try Self.accept(key.retained, on: lease, until: deadline, now: now)
           }) {
            throw RecoveredNotStartedOutcome()
        }
        if row.outcome == .confirmed || row.outcome == .refused {
            try Self.unsettled { try lease.resolveRetained(key.retained, accept: false) }
            return false
        }
        if receipt.key == key.retained, receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue, receipt.status == 0,
           let proven = prove(row, receipt),
           try settleOwnedMailbox(owner, key: key, receipt: proven, release: {
               try Self.accept(key.retained, on: lease, until: deadline, now: now)
           }) {
            return true
        }
        // Transport completion and business success are different facts.
        // The authenticated retained envelope is terminal, even when the
        // module cannot prove the requested effect. Keep the original row;
        // never acknowledge it as a confirmed game mutation.
        if complete, (row.outcome == .unconfirmed || mayReleaseUnconfirmed(row, receipt)),
           try releaseUnconfirmedOwnedMailbox(owner, key: key, release: {
            try Self.accept(key.retained, on: lease, until: deadline, now: now)
        }) {
            throw RecoveredUnconfirmedOutcome()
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
