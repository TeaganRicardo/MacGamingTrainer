import Foundation

/// Dave the Diver's runtime recovery journal. A version 2 row may carry the mailbox
/// key that a lost worker's retained receipt must match. Version 1 rows load
/// without a key, so they stay unknown and can never be proven.
enum DaveRecoveryJournal {
    static let format = JournalFormat.ownedMailboxReceipts(version: 2, migratesReceipts: 1)
}
