import Foundation

/// V4 retains completed-but-unconfirmed receipts alongside new requests;
/// v2/v3 evidence remains readable and is never upgraded into stronger proof.
enum HadesRecoveryJournal {
    static let format = JournalFormat.availableReceipts(version: 4,
        previous: .ownedMailboxRequest(version: 3, migratesRequest: 2))
}
