import Foundation

/// Durable recovery journal format for Vampire Survivors mailbox writes.
enum VampireSurvivorsRecoveryJournal {
    static let format = JournalFormat.availableReceipts(
        version: 1,
        previous: .ownedMailboxReceipts(version: 1),
        retainAcknowledged: true
    )
}
