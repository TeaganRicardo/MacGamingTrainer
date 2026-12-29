import Foundation

/// Keep one exact settled Host request. Older ledgers still expose their
/// original pending, confirmed and terminal-unconfirmed evidence.
enum DeadCellsRecoveryJournal {
    static let format = JournalFormat.availableReceipts(version: 5,
        previous: .availableReceipts(version: 4,
            previous: .ownedMailboxRequest(version: 3, migratesRequest: 1, migratesOwnedRequest: 2)),
        retainAcknowledged: true)
}
