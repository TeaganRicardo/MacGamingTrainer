import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try checkJournalFormat(DeadCellsRecoveryJournal.format, version: 5, in: directory)

let owner = ProcessLifetime(pid: 1234, identity: "birth-A")
let oldKey = OwnedMailboxReceiptKey(generationHigh: 7, generationLow: 8, sequence: 33, requestID: "lost")!

// Prior formats remain readable. The retained keys survive, but neither has
// the before-loadout needed to prove a Legendary conversion.
let previousFormats: [JournalFormat] = [
    .singleRequest(version: 1),
    .ownedMailboxRequest(version: 2, migratesRequest: 1),
    .ownedMailboxRequest(version: 3, migratesRequest: 1, migratesOwnedRequest: 2),
]
for (index, format) in previousFormats.enumerated() {
    let url = directory.appendingPathComponent("previous-\(index).json")
    let old = RuntimeRecoveryJournal(path: url, codec: format)
    _ = try old.begin(owner, method: "live_make_legendary", receiptKey: oldKey)
    let before = try Data(contentsOf: url)
    let restarted = RuntimeRecoveryJournal(path: url, codec: DeadCellsRecoveryJournal.format)
    let row = try restarted.read()!.requests[0]
    precondition(row.outcome == .unknown && row.ownedMailbox == (index == 0 ? nil : oldKey))
    precondition(row.ownedMailbox?.proofContext == nil)
    let after = try Data(contentsOf: url)
    precondition(before == after)
}

let firstVersion = directory.appendingPathComponent("first-version-confirmed.json")
let legacy = RuntimeRecoveryJournal(path: firstVersion, codec: JournalFormat.singleRequest(version: 1))
let prior = try legacy.begin(owner, method: "live_make_legendary")
let confirmed = try legacy.finish(prior, outcome: .confirmed, receipt: ["requestId": "lost"])
precondition(confirmed)
let legacyBytes = try Data(contentsOf: firstVersion)
let migrated = try RuntimeRecoveryJournal(path: firstVersion, codec: DeadCellsRecoveryJournal.format).read()!
precondition(migrated.requests[0].outcome == .confirmed && migrated.requests[0].ownedMailbox == nil)
let migratedBytes = try Data(contentsOf: firstVersion)
precondition(legacyBytes == migratedBytes)

// A fresh worker recovers the exact proof bytes from the journal. A key with
// the same generation/sequence/ID but replaced proof is not the same record.
let url = directory.appendingPathComponent("with-proof.json")
let writer = RuntimeRecoveryJournal(path: url, codec: DeadCellsRecoveryJournal.format)
let key = OwnedMailboxReceiptKey(generationHigh: 7, generationLow: 8, sequence: 33, requestID: "lost",
                                proofContext: Data("expected loadout".utf8))!
_ = try writer.begin(owner, method: "live_make_legendary", receiptKey: key)
let restarted = RuntimeRecoveryJournal(path: url, codec: DeadCellsRecoveryJournal.format)
let row = try restarted.ownedMailboxRow(owner, requestID: "lost")!
precondition(row.ownedMailbox == key && row.outcome == .unknown)
let wrong = OwnedMailboxReceiptKey(generationHigh: 7, generationLow: 8, sequence: 33, requestID: "lost",
                                  proofContext: Data("different loadout".utf8))!
for wrongKey in [oldKey, wrong] {
    var stale = row
    stale.ownedMailbox = wrongKey
    let settled = try restarted.settleOwnedMailbox(owner, expected: stale, receipt: ["requestId": "lost"]) {
        fatalError("A different proof must not retire the native receipt")
    }
    precondition(!settled)
}
let settled = try restarted.settleOwnedMailbox(owner, expected: row, receipt: ["requestId": "lost"]) {}
precondition(settled)
let history = try restarted.read()!.requests
precondition(history.count == 1 && history[0].outcome == .settled && history[0].ownedMailbox == key)
try restarted.requireClear(owner)
