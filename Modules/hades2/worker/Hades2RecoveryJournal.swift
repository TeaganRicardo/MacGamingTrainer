import Foundation

/// V3 retains completed-but-unconfirmed receipts alongside new requests;
/// v1/v2 evidence remains readable and is never upgraded into stronger proof.
enum Hades2RecoveryJournal {
    static let format = JournalFormat.availableReceipts(version: 3,
        previous: .ownedMailboxReceipts(version: 2, migratesReceipts: 1))
}
