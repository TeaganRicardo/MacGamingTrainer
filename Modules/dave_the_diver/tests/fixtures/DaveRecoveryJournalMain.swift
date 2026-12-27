import Foundation
try checkJournalFormat(DaveRecoveryJournal.format, version: 3, previous: .ownedMailboxReceipts(version: 2, migratesReceipts: 1),
                       in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
