import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ line: Int = #line) rethrows {
    guard try condition() else {
        FileHandle.standardError.write(Data("Journal format check failed at line \(line)\n".utf8))
        exit(1)
    }
}

/// The contract a game's journal format must keep once its rows can carry a
/// mailbox key. Files of the previous version are written by its own format.
func checkJournalFormat(_ format: JournalFormat, version: Int, previous declaredPrevious: JournalFormat? = nil, in directory: URL) throws {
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
    let requestID = "caf\u{e9}"
    func key(sequence: UInt64 = 3, _ requestID: String = "caf\u{e9}") -> OwnedMailboxReceiptKey {
        OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: sequence, requestID: requestID)!
    }
    let previous: JournalFormat
    if let declaredPrevious { previous = declaredPrevious }
    else if case .availableReceipts(_, let migrated, _) = format { previous = migrated }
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

    // The owner codec must preserve the key and refuse future versions.
    let url = file()
    _ = try RuntimeRecoveryJournal(path: url, codec: format).begin(owner, method: "write", receiptKey: key())
    let journal = RuntimeRecoveryJournal(path: url, codec: format)
    let row = try journal.ownedMailboxRow(owner, requestID: requestID)
    check(row?.ownedMailbox == key() && row?.method == "write" && row?.outcome == .unknown)
    var releases = 0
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
    fails { _ = try refused.settleOwnedMailbox(owner, expected: row!, receipt: [:]) { releases += 1 } }
    fails { try refused.prepare(replacement) }
    fails { _ = try refused.begin(owner, method: "write", receiptKey: key()) }
    try check(Data(contentsOf: newer) == future && releases == 0)

    try check(journal.settleOwnedMailbox(owner, expected: row!, receipt: ["requestId": requestID]) { releases += 1 })
    check(releases == 1)
    let settled = try stored(url)
    let record = (settled["requests"] as! [[String: Any]])[0]
    check(record["outcome"] as? String == "settled" && record["proofDigest"] is String)
    try journal.requireClear(owner)
    // Old Workers must refuse the new schema rather than silently dropping
    // proof they cannot reproduce, including during a process replacement.
    let old = RuntimeRecoveryJournal(path: url, codec: previous)
    let before = try Data(contentsOf: url)
    fails { try old.prepare(replacement) }
    try check(Data(contentsOf: url) == before)

    // Alter one component of a historical result at a time. The replacement
    // must fail closed even for substitutions that remain structurally valid.
    func corrupt(_ body: (inout [String: Any], inout [String: Any]) -> Void) throws {
        var document = settled, row = record
        body(&document, &row)
        document["requests"] = [row]
        let bad = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        try bad.write(to: url)
        fails { _ = try journal.read() }
        fails { try journal.prepare(replacement) }
        fails { _ = try journal.begin(owner, method: "next", receiptKey: key(sequence: 4, "next")) }
        try check(Data(contentsOf: url) == bad)
    }
    try corrupt { document, _ in document["identity"] = replacement.identity }
    try corrupt { document, _ in document["pid"] = replacement.pid }
    try corrupt { _, row in row["requestId"] = "cafe\u{301}" }
    try corrupt { _, row in row["id"] = "another-dispatch" }
    try corrupt { _, row in row["method"] = "another-method" }
    try corrupt { _, row in row["ownedMailbox"] = nil }
    for name in ["generationHigh", "generationLow", "sequence", "proofContext"] {
        var stored = key().storedGeneration
        stored[name] = name == "proofContext" ? "YQ==" : "9"
        try corrupt { _, row in row["ownedMailbox"] = stored }
    }
    try corrupt { _, row in row["outcome"] = "confirmed" }
    try corrupt { _, row in row["receipt"] = NSNull() }
    try corrupt { _, row in row["receipt"] = [String: Any]() }
    try corrupt { _, row in row["receipt"] = ["requestId": "other"] }
    try corrupt { _, row in row["proofDigest"] = nil }
    try corrupt { _, row in row["proofDigest"] = "wrong" }

    // Migrating a keyed dispatch must preserve the previous version's
    // proof, including its effect context. Merely inspecting it never writes.
    for confirmed in [false, true] {
        let path = file()
        let prior = RuntimeRecoveryJournal(path: path, codec: previous)
        let bound = OwnedMailboxReceiptKey(generationHigh: 8, generationLow: 9, sequence: .max,
                                           requestID: requestID, proofContext: Data("context".utf8))!
        let transaction = try prior.beginOnline(owner, method: "set", receiptKey: bound)
        let proof = ["actual": 3]
        if confirmed { try transaction.recordConfirmation(proof) }
        let original = try Data(contentsOf: path)
        let upgraded = RuntimeRecoveryJournal(path: path, codec: format)
        let pending = try upgraded.ownedMailboxRow(owner, requestID: requestID)
        check(pending?.ownedMailbox == bound && pending?.outcome == (confirmed ? .confirmed : .unknown))
        if confirmed {
            try check(!upgraded.settleOwnedMailbox(owner, expected: pending!, receipt: ["actual": 4]) { check(false) })
        }
        try check(Data(contentsOf: path) == original)
        try check(upgraded.settleOwnedMailbox(owner, expected: pending!, receipt: proof) { releases += 1 })
        try check(stored(path)["schemaVersion"] as? Int == version)
        let retained = try upgraded.ownedMailboxRow(owner, requestID: requestID)
        check(retained?.outcome == .settled && retained?.ownedMailbox == bound && retained?.receipt?["actual"] as? Int == 3)
        try upgraded.requireClear(owner)
    }
    check(releases == 3)
}
