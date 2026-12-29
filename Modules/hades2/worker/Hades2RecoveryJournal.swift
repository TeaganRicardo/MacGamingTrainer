import Foundation

/// Keep one exact settled Host request. Older ledgers still expose their
/// original pending, confirmed and terminal-unconfirmed evidence.
enum Hades2RecoveryJournal {
    static let format = JournalFormat.availableReceipts(version: 4,
        previous: .availableReceipts(version: 3,
            previous: .ownedMailboxReceipts(version: 2, migratesReceipts: 1)),
        retainAcknowledged: true)
}
