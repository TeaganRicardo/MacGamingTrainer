import Foundation

/// The contract a game's journal format must keep once its rows can carry a
/// mailbox key. Files of the previous version are written by its own format.
func checkJournalFormat(_ format: JournalFormat, version: Int, previous declaredPrevious: JournalFormat? = nil, in directory: URL) throws {
    func check(_ condition: @autoclosure () throws -> Bool, _ line: Int = #line) rethrows {
        guard try condition() else {
            FileHandle.standardError.write(Data("Journal format check failed at line \(line)\n".utf8))
            exit(1)
        }
    }
    func fails(_ body: () throws -> Void, _ line: Int = #line) {
        do { try body() } catch { return }
        check(false, line)
    }
    var count = 0
    func file() -> URL {
        count += 1
        return directory.appendingPathComponent("journal-\(count)/requests.json")
    }
    func stored(_ url: URL) throws -> [String: Any] { try BackendFiles.json(Data(contentsOf: url)) }
    let owner = ProcessLifetime(pid: 4242, identity: "birth-A")
    let replacement = ProcessLifetime(pid: 4343, identity: "birth-B")
    // Composed and decomposed spellings are equal strings of different bytes.
    let requestID = "caf\u{e9}", lookalike = "cafe\u{301}"
    func key(sequence: UInt64 = 3, _ requestID: String = "caf\u{e9}") -> OwnedMailboxReceiptKey {
        OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: sequence, requestID: requestID)!
    }
    let previous: JournalFormat
    if let declaredPrevious { previous = declaredPrevious }
    else if case .availableReceipts(_, let migrated) = format { previous = migrated }
    else { previous = format.exclusive ? .singleRequest(version: version - 1) : .receipts(version: version - 1) }

    // The previous version loads, but its unknown request proves nothing.
    for finished in [false, true] {
        let url = file()
        let old = RuntimeRecoveryJournal(path: url, codec: previous)
        let request = try old.begin(owner, method: "write", requestID: requestID)
        if finished {
            try check(old.finish(request, outcome: .confirmed, receipt: ["requestId": requestID]))
            try check(stored(url)["schemaVersion"] as? Int == version - 1)
        }
        let before = try Data(contentsOf: url)
        let journal = RuntimeRecoveryJournal(path: url, codec: format)
        let row = try journal.read()?.requests.first
        check(row?.method == "write" && row?.outcome == (finished ? .confirmed : .unknown) && row?.ownedMailbox == nil)
        try check(journal.ownedMailboxRow(owner, requestID: requestID) == nil)
        do { try journal.requireClear(owner); check(false) }
        catch let failure as RecoveryFailure { check(failure == (finished ? .confirmed : .unknown)) }
        try check(Data(contentsOf: url) == before)
        // A restarted game retires it, and the next request has the current version.
        try journal.prepare(replacement)
        _ = try journal.begin(replacement, method: "write", receiptKey: key())
        try check(stored(url)["schemaVersion"] as? Int == version)
    }

    // The key is stored before submission. Only the same lifetime, key and ID bytes settle it, once.
    let url = file()
    _ = try RuntimeRecoveryJournal(path: url, codec: format).begin(owner, method: "write", receiptKey: key())
    let keyed = try Data(contentsOf: url)
    let journal = RuntimeRecoveryJournal(path: url, codec: format)
    let row = try journal.ownedMailboxRow(owner, requestID: requestID)
    check(row?.ownedMailbox == key() && row?.method == "write" && row?.outcome == .unknown)
    var releases = 0
    for (lifetime, wrong) in [(owner, key(sequence: 4)), (owner, key(lookalike)), (replacement, key())] {
        try check(!journal.settleOwnedMailbox(lifetime, key: wrong, receipt: [:]) { releases += 1 })
    }
    try check(journal.ownedMailboxRow(owner, requestID: lookalike) == nil)
    try check(journal.ownedMailboxRow(replacement, requestID: requestID) == nil)
    try check(Data(contentsOf: url) == keyed && releases == 0)

    // A newer version is refused, and nothing overwrites it.
    let newer = file()
    var document = try stored(url)
    document["schemaVersion"] = version + 1
    try FileManager.default.createDirectory(at: newer.deletingLastPathComponent(), withIntermediateDirectories: true)
    let future = try JSONSerialization.data(withJSONObject: document)
    try future.write(to: newer)
    let refused = RuntimeRecoveryJournal(path: newer, codec: format)
    do { _ = try refused.read(); check(false) }
    catch BackendStorageError.unsupportedVersion(let found) { check(found == version + 1) }
    fails { _ = try refused.ownedMailboxRow(owner, requestID: requestID) }
    fails { _ = try refused.settleOwnedMailbox(owner, key: key(), receipt: [:]) { releases += 1 } }
    fails { try refused.prepare(replacement) }
    fails { _ = try refused.begin(owner, method: "write", receiptKey: key()) }
    try check(Data(contentsOf: newer) == future && releases == 0)

    try check(journal.settleOwnedMailbox(owner, key: key(), receipt: ["requestId": requestID]) { releases += 1 })
    try check(!journal.settleOwnedMailbox(owner, key: key(), receipt: [:]) { releases += 1 })
    try journal.requireClear(owner)
    check(releases == 1)
}
