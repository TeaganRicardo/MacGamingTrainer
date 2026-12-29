import Foundation

/// Hades II's production recovery journal format: the previous version loads
/// as unkeyed rows that prove nothing, a newer version is refused untouched,
/// and only the one keyed unknown row with the same lifetime, key and request
/// ID bytes can be settled by a lost worker's retained receipt.
@main
struct RecoveryJournalProbe {
    static func check(_ condition: @autoclosure () throws -> Bool, _ line: Int = #line) rethrows {
        guard try condition() else {
            FileHandle.standardError.write(Data("RecoveryJournal check failed at line \(line)\n".utf8))
            exit(1)
        }
    }

    static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func stored(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    static let owner = ProcessLifetime(pid: 4242, identity: "birth-A")

    static func document(_ version: Int, _ rows: [[String: Any]]) -> [String: Any] {
        ["schemaVersion": version, "pid": owner.pid, "identity": owner.identity!, "requests": rows]
    }

    static func row(_ id: String, _ outcome: String, requestID: Any = "request-1", method: String = "spawn_reward",
                    receipt: Any = NSNull(), key: [String: String]? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "method": method, "requestId": requestID, "outcome": outcome,
                                  "receipt": receipt]
        if let key { row["ownedMailbox"] = key }
        return row
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkJournalFormat(Hades2RecoveryJournal.format, version: 4, in: root)
        var index = 0
        func makeJournal(_ contents: [String: Any]? = nil) throws -> (URL, RuntimeRecoveryJournal) {
            index += 1
            let url = root.appendingPathComponent("case-\(index)/runtime-recovery.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let contents { try json(contents).write(to: url) }
            return (url, RuntimeRecoveryJournal(path: url, codec: Hades2RecoveryJournal.format))
        }
        let storedKey = ["generationHigh": "18446744073709551615", "generationLow": "7", "sequence": "3"]
        let key = OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 3, requestID: "request-1")!
        let dispatch = RecoveryDocument.Entry(id: "keyed", method: "spawn_reward", requestID: key.requestID,
                                              outcome: .unknown, ownedMailbox: key)
        var releases = 0
        func release() { releases += 1 }
        let receipt: [String: Any] = ["requestId": "request-1", "actionOutcome": "completed", "applied": true]

        // A request without an ID has no key, so its outcome can never be proven.
        check(OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 3, requestID: "") == nil)
        check(OwnedMailboxReceiptKey(generationHigh: 0, generationLow: 0, sequence: 3, requestID: "x") == nil)
        check(OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 0, requestID: "x") == nil)

        // 1. The previous version migrates as unkeyed rows: still unknown, never provable.
        do {
            let (url, previous) = try makeJournal(document(1, [row("old", "unknown")]))
            let before = try Data(contentsOf: url)
            let loaded = try previous.read()!
            check(loaded.requests.count == 1 && loaded.requests[0].outcome == .unknown)
            check(loaded.requests[0].ownedMailbox == nil && loaded.requests[0].requestID == "request-1")
            try check(previous.ownedMailboxRow(owner, requestID: "request-1") == nil)
            try check(!previous.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt, release: release))
            do { try previous.prepare(owner, allowConfirmed: true); check(false) } catch RecoveryFailure.unknown {}
            try check(Data(contentsOf: url) == before && releases == 0)
        }
        // A previous-version row never carried a key; one that claims to is malformed.
        do {
            let (url, previous) = try makeJournal(document(1, [row("old", "unknown", key: storedKey)]))
            let before = try Data(contentsOf: url)
            do { _ = try previous.read(); check(false) } catch BackendStorageError.malformed {}
            try check(Data(contentsOf: url) == before)
        }
        // The first write after a migration publishes the current version and keeps old rows.
        do {
            let (url, previous) = try makeJournal(document(1, [row("kept", "confirmed", receipt: ["applied": true])]))
            _ = try previous.begin(owner, method: "status", allowConfirmed: true)
            let migrated = try stored(url)
            let rows = migrated["requests"] as! [[String: Any]]
            check(migrated["schemaVersion"] as? Int == 4 && rows.count == 2)
            check(rows[0]["id"] as? String == "kept" && rows[0]["outcome"] as? String == "confirmed"
                  && rows[0]["ownedMailbox"] == nil)
            check(rows[1]["method"] as? String == "status" && rows[1]["ownedMailbox"] == nil)
        }

        // A v2 keyed unknown still carries its exact native receipt key.
        do {
            let (url, previous) = try makeJournal(document(2, [row("v2", "unknown", key: storedKey)]))
            let before = try Data(contentsOf: url)
            try check(previous.ownedMailboxRow(owner, requestID: "request-1")?.ownedMailbox == key)
            try check(previous.unresolvedRequestID(for: owner) == "request-1")
            try check(Data(contentsOf: url) == before)
        }
        // A terminal unconfirmed row is evidence but not an unfinished
        // reservation. A subsequent distinct call neither clears nor repeats it.
        do {
            let (url, current) = try makeJournal()
            let first = try current.begin(owner, method: "set_resource", requestID: "terminal")
            try check(current.finish(first, outcome: .unconfirmed, receipt: ["ackSequence": 7]))
            let before = try Data(contentsOf: url)
            try current.prepare(owner)
            try current.requireClear(owner)
            try check(current.unresolvedRequestID(for: owner) == nil)
            try check(current.unconfirmed(in: owner).first?.requestID == "terminal")
            let next = try current.begin(owner, method: "status", requestID: "distinct")
            try check(current.finish(next))
            try check(Data(contentsOf: url) == before)
        }

        // 2. A newer version is refused, and nothing overwrites it, not even a replacement lifetime.
        do {
            let (url, newer) = try makeJournal(document(5, [row("future", "unknown", key: storedKey)]))
            let before = try Data(contentsOf: url)
            func refused(_ body: () throws -> Void) {
                do { try body(); check(false) } catch BackendStorageError.unsupportedVersion(let version) {
                    check(version == 5)
                } catch { check(false) }
            }
            refused { _ = try newer.read() }
            refused { _ = try newer.ownedMailboxRow(owner, requestID: "request-1") }
            refused { _ = try newer.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt, release: release) }
            refused { try newer.prepare(ProcessLifetime(pid: 4343, identity: "birth-B")) }
            refused { _ = try newer.beginOwnedMailbox(owner, method: "spawn_reward", key: key) }
            try check(Data(contentsOf: url) == before && releases == 0)
        }

        // 3. The key is journaled before submission, with the exact request ID bytes.
        let composed = OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 3,
                                              requestID: "e\u{301}")!
        do {
            let (url, sender) = try makeJournal()
            _ = try sender.beginOwnedMailbox(owner, method: "spawn_reward", key: composed)
            let keyed = try RuntimeRecoveryJournal(path: url, codec: Hades2RecoveryJournal.format)
                .ownedMailboxRow(owner, requestID: "e\u{301}")
            check(keyed?.ownedMailbox == composed && keyed?.method == "spawn_reward" && keyed?.outcome == .unknown)
            let written = try stored(url)
            check(written["schemaVersion"] as? Int == 4)
            check((written["requests"] as! [[String: Any]])[0]["ownedMailbox"] as? [String: String] == storedKey)
            // Visually equal text, another lifetime or an unbound identity proves nothing.
            try check(sender.ownedMailboxRow(owner, requestID: "\u{e9}") == nil)
            try check(sender.ownedMailboxRow(ProcessLifetime(pid: 4242, identity: "birth-B"), requestID: "e\u{301}") == nil)
            try check(sender.ownedMailboxRow(ProcessLifetime(pid: 4343, identity: "birth-A"), requestID: "e\u{301}") == nil)
            try check(sender.ownedMailboxRow(ProcessLifetime(pid: 4242, identity: nil), requestID: "e\u{301}") == nil)
            let before = try Data(contentsOf: url)
            // 4. Another generation, sequence or request ID settles nothing.
            for wrong in [
                OwnedMailboxReceiptKey(generationHigh: .max - 1, generationLow: 7, sequence: 3, requestID: "e\u{301}")!,
                OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 6, sequence: 3, requestID: "e\u{301}")!,
                OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 4, requestID: "e\u{301}")!,
                OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 3, requestID: "\u{e9}")!,
                OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 3, requestID: "other")!,
            ] {
                var stale = keyed!
                stale.ownedMailbox = wrong
                try check(!sender.settleOwnedMailbox(owner, expected: stale, receipt: receipt, release: release))
            }
            try check(!sender.settleOwnedMailbox(ProcessLifetime(pid: 4242, identity: "birth-B"), expected: keyed!,
                                                 receipt: receipt, release: release))
            try check(Data(contentsOf: url) == before && releases == 0)
        }

        // A second unknown row, a recorded unknown receipt or an unkeyed row proves nothing.
        for rows in [
            [row("keyed", "unknown", key: storedKey), row("other", "unknown", requestID: NSNull(), method: "status")],
            [row("keyed", "unknown", receipt: ["actionOutcome": "outcome_unknown"], key: storedKey)],
            [row("status", "unknown", requestID: NSNull(), method: "status")],
            [row("unkeyed", "unknown")],
        ] {
            let (url, subject) = try makeJournal(document(2, rows))
            let before = try Data(contentsOf: url)
            try check(subject.ownedMailboxRow(owner, requestID: "request-1") == nil)
            try check(!subject.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt, release: release))
            try check(Data(contentsOf: url) == before && releases == 0)
        }

        // 5. A failed release leaves the outcome known but the game unresolved.
        do {
            let (url, subject) = try makeJournal(document(2, [row("keyed", "unknown", key: storedKey)]))
            struct Lost: Error {}
            do {
                _ = try subject.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt) { throw Lost() }
                check(false)
            } catch is Lost {}
            let rows = try stored(url)["requests"] as! [[String: Any]]
            check(rows.count == 1 && rows[0]["outcome"] as? String == "confirmed"
                  && (rows[0]["receipt"] as? [String: Any])?["requestId"] as? String == "request-1")
            // The result is known but its ACK was not delivered. Retain
            // the original key for exact same-receipt ACK recovery, while
            // ordinary dispatch remains blocked until that ACK is resolved.
            let confirmed = try subject.ownedMailboxRow(owner, requestID: "request-1")
            check(confirmed?.outcome == .confirmed && confirmed?.ownedMailbox == key)
            do { try subject.requireClear(owner); check(false) } catch RecoveryFailure.confirmed {}
            let before = try Data(contentsOf: url)
            try check(subject.ownedMailboxRow(owner, requestID: "another-request") == nil)
            try check(Data(contentsOf: url) == before)
            var resumedReleases = 0
            try check(subject.settleOwnedMailbox(owner, expected: confirmed!, receipt: receipt) { resumedReleases += 1 })
            check(resumedReleases == 1 && FileManager.default.fileExists(atPath: url.path))
            try subject.requireClear(owner)
            try check(!subject.settleOwnedMailbox(owner, expected: confirmed!, receipt: receipt) { resumedReleases += 1 })
            check(resumedReleases == 1)
        }

        // 6. The matching row settles once, as an acknowledged success, and other rows stay.
        do {
            let (url, subject) = try makeJournal(document(2, [
                row("kept", "confirmed", requestID: "earlier", receipt: ["applied": true]),
                row("keyed", "unknown", key: storedKey),
            ]))
            try check(subject.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt, release: release))
            check(releases == 1)
            let rows = try stored(url)["requests"] as! [[String: Any]]
            check(rows.count == 2 && rows[0]["id"] as? String == "kept" && rows[1]["outcome"] as? String == "settled")
            try check(subject.ownedMailboxRow(owner, requestID: "request-1")?.outcome == .settled)
            try check(!subject.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt, release: release) && releases == 1)
        }
        do {
            let (url, subject) = try makeJournal(document(2, [row("keyed", "unknown", key: storedKey)]))
            try check(subject.settleOwnedMailbox(owner, expected: dispatch, receipt: receipt, release: release) && releases == 2)
            let reopened = RuntimeRecoveryJournal(path: url, codec: Hades2RecoveryJournal.format)
            let row = try subject.ownedMailboxRow(owner, requestID: key.requestID)!
            try check(row.outcome == .settled && reopened.matchesTerminal(owner, expected: row))
            try subject.requireClear(owner)
        }
        print("hades2_recovery_journal_ok")
    }
}
