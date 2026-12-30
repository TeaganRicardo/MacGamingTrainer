import Foundation

/// Keep one exact settled Host request across Worker loss between native ACK
/// and Host delivery. Earlier v1/v2 ledgers still expose their original
/// pending, confirmed and terminal-unconfirmed evidence.
enum DemonicMahjongRecoveryJournal {
    static let format = JournalFormat.availableReceipts(
        version: 3,
        previous: .availableReceipts(version: 2, previous: .receipts(version: 1)),
        retainAcknowledged: true
    )
}
