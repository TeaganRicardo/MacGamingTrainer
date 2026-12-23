import Foundation

/// Hades's runtime recovery journal. A version 3 row may carry the mailbox
/// key that a lost worker's retained receipt must match. Version 2 rows load
/// without a key, so they stay unknown and can never be proven.
enum HadesRecoveryJournal {
    static let format = JournalFormat.ownedMailboxRequest(version: 3, migratesRequest: 2)
}
