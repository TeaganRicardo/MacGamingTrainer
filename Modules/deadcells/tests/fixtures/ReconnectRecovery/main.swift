import Foundation
try checkJournalFormat(DeadCellsRecoveryJournal.format, version: 2,
                       in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
