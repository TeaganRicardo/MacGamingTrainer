import Foundation

/// Hades II's runtime recovery journal. Version 2 rows may carry the mailbox
/// key that a lost worker's retained receipt must match. Version 1 rows load
/// without a key, so they stay unknown and can never be proven.
enum Hades2RecoveryJournal {
    static let format = JournalFormat.ownedMailboxReceipts(version: 2, migratesReceipts: 1)
}
