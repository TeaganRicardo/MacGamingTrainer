import Foundation

/// Keeps one exact settled Host request across Worker loss between the game's
/// acknowledgement and Host delivery. Version 1 has no older ledger to read.
enum VampireSurvivorsRecoveryJournal {
    static let format = JournalFormat.availableReceipts(
        version: 1,
        previous: .ownedMailboxReceipts(version: 1),
        retainAcknowledged: true
    )
}
