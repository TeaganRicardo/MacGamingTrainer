import Foundation

/// Version 3 records the Legendary conversion's expected readback beside its
/// mailbox key. A version 2 row retains its key but has no conversion proof;
/// version 1 rows had neither. Loading never rewrites an unresolved row.
enum DeadCellsRecoveryJournal {
    static let format = JournalFormat.ownedMailboxRequest(version: 3, migratesRequest: 1, migratesOwnedRequest: 2)
}
