import Foundation

/// Version 4 distinguishes terminal unconfirmed effects from a potentially
/// in-flight command and retains both without discarding their exact witness.
/// Earlier exclusive journals are read without rewriting any pending record.
enum DeadCellsRecoveryJournal {
    static let format = JournalFormat.availableReceipts(version: 4, previous: .ownedMailboxRequest(version: 3, migratesRequest: 1, migratesOwnedRequest: 2))
}
