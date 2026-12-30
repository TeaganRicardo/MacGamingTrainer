import Foundation

@main
struct Probe {
    static func expect(_ condition: @autoclosure () throws -> Bool) rethrows {
        let passed = try condition()
        precondition(passed)
    }

    /// An unresolved *terminal* operation is evidence, not the active reservation
    /// of a native write. The same durable journal must allow a new operation
    /// without erasing or repeating the earlier one. Old unresolved rows do not
    /// get that privilege simply because the Worker was restarted.
    private static func checkUnconfirmedRecoveryRows(_ root: URL, owner: ProcessLifetime,
                                              other: ProcessLifetime, uncertain: ProcessLifetime) throws {
        let previousFormats: [JournalFormat] = [
            .ownedMailboxRequest(version: 2, migratesRequest: 1),
            .ownedMailboxReceipts(version: 2, migratesReceipts: 1),
        ]
        for previous in previousFormats {
            let format = JournalFormat.availableReceipts(version: 3, previous: previous)
            let oldPath = root.appendingPathComponent(UUID().uuidString)
            let key = OwnedMailboxReceiptKey(generationHigh: 3, generationLow: 4, sequence: 1, requestID: "old-live-write")!
            let old = RuntimeRecoveryJournal(path: oldPath, codec: previous)
            _ = try old.begin(owner, method: "edit", receiptKey: key)
            let oldBytes = try Data(contentsOf: oldPath)
            let migrating = RuntimeRecoveryJournal(path: oldPath, codec: format)
            try expect(try migrating.ownedMailboxRow(owner, requestID: key.requestID)?.ownedMailbox == key)
            try expect(try migrating.unresolvedRequestID(for: owner) == key.requestID)
            do {
                try migrating.prepare(owner)
                fatalError("an old unresolved live reservation was downgraded on Worker replacement")
            } catch RecoveryFailure.unknown {}
            try expect(try Data(contentsOf: oldPath) == oldBytes)
            try expect(try migrating.unconfirmed(in: owner).isEmpty)

            let path = root.appendingPathComponent(UUID().uuidString)
            let journal = RuntimeRecoveryJournal(path: path, codec: format)
            let original = try journal.begin(owner, method: "item edit", receiptKey: key)
            try expect(try journal.finish(original, outcome: .unconfirmed, receipt: ["requestId": key.requestID]))
            let terminalBytes = try Data(contentsOf: path)
            // The app and Worker restarted, but the game did not.
            let reopened = RuntimeRecoveryJournal(path: path, codec: format)
            try expect(try reopened.unconfirmed(in: owner).map(\.requestID) == [key.requestID])
            try expect(try reopened.ownedMailboxRow(owner, requestID: key.requestID)?.ownedMailbox == key)
            try expect(try reopened.unresolvedRequestID(for: owner) == nil)
            try reopened.prepare(owner)
            try expect(try reopened.lifecycle(bound: owner, verifiedReady: true, inFlight: nil).phase == .ready)
            try expect(try Data(contentsOf: path) == terminalBytes)

            // A new write has a new action identity; the old action is not a replay queue.
            do {
                _ = try reopened.begin(owner, method: "item edit", receiptKey: key)
                fatalError("the original action ID can be submitted twice")
            } catch RecoveryFailure.unknown {}
            let independent = try reopened.begin(owner, method: "unaffected edit", requestID: "new-write")
            try expect(try reopened.current(independent, lifetime: owner))
            try expect(try reopened.unresolvedRequestID(for: owner) == "new-write")
            try expect(try reopened.ownedMailboxRow(owner, requestID: key.requestID) == nil)
            try expect(try reopened.finish(independent))
            try expect(try reopened.unconfirmed(in: owner).map(\.requestID) == [key.requestID])
            try expect(try reopened.unconfirmed(in: uncertain).isEmpty)
            do {
                try reopened.prepare(uncertain)
                fatalError("an unverifiable owner retired the original action")
            } catch RecoveryFailure.lifetime {}
            try expect(try reopened.unconfirmed(in: owner).map(\.requestID) == [key.requestID])
            try reopened.prepare(other)
            try reopened.requireClear(other)
            let fresh = try reopened.begin(other, method: "edit", requestID: "new-owner")
            try expect(try reopened.current(fresh, lifetime: other))
            try expect(try reopened.finish(fresh))
        }
    }

    /// Settlement is implemented by RuntimeRecoveryJournal, independently of
    /// the owner codec. Exercise byte equality and one-time release here.
    private static func checkJournalSettlement(in directory: URL) throws {
        let url = directory.appendingPathComponent("settlement.json")
        let owner = ProcessLifetime(pid: 4242, identity: "birth-A")
        let replacement = ProcessLifetime(pid: 4343, identity: "birth-B")
        let requestID = "caf\u{e9}", lookalike = "cafe\u{301}"
        func key(sequence: UInt64 = 3, _ requestID: String = "caf\u{e9}") -> OwnedMailboxReceiptKey {
            OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: sequence, requestID: requestID)!
        }
        let format = JournalFormat.availableReceipts(version: 3, previous: .ownedMailboxReceipts(version: 2, migratesReceipts: 1))
        _ = try RuntimeRecoveryJournal(path: url, codec: format).begin(owner, method: "write", receiptKey: key())
        let keyed = try Data(contentsOf: url)
        let journal = RuntimeRecoveryJournal(path: url, codec: format)
        let row = try journal.ownedMailboxRow(owner, requestID: requestID)!
        var releases = 0
        for (lifetime, wrong) in [(owner, key(sequence: 4)), (owner, key(lookalike)), (owner, key("wrong-id")), (replacement, key())] {
            var stale = row
            stale.ownedMailbox = wrong
            try expect(!journal.settleOwnedMailbox(lifetime, expected: stale, receipt: ["requestId": requestID]) { releases += 1 })
        }
        try expect(journal.ownedMailboxRow(owner, requestID: lookalike) == nil)
        try expect(journal.ownedMailboxRow(replacement, requestID: requestID) == nil)
        try expect(Data(contentsOf: url) == keyed && releases == 0)

        try expect(journal.settleOwnedMailbox(owner, expected: row, receipt: ["requestId": requestID]) { releases += 1 })
        try expect(!journal.settleOwnedMailbox(owner, expected: row, receipt: [:]) { releases += 1 })
        try journal.requireClear(owner)
        expect(releases == 1)
    }

    private static func checkOnlineSettlement(_ root: URL, owner: ProcessLifetime) throws {
        let format = JournalFormat.availableReceipts(version: 3, previous: .ownedMailboxReceipts(version: 2, migratesReceipts: 1))
        let path = root.appendingPathComponent("online")
        let journal = RuntimeRecoveryJournal(path: path, codec: format)
        let request = try journal.beginOnline(owner, method: "set", requestID: "original")
        expect(journal.earlierMailboxOutcome(for: owner)?.requestID == "original")
        var acks = 0
        // A final ACK may not precede the durable business proof.
        do {
            try request.acknowledgeConfirmed { acks += 1 }
            fatalError("unproved ACK")
        } catch RecoveryFailure.lifetime {}
        try request.recordConfirmation(["result": 17])
        do {
            try request.retireConfirmedAfterAck()
            fatalError("retired before ACK")
        } catch RecoveryFailure.lifetime {}
        do {
            try request.retireConfirmedWithoutTicket()
            fatalError("bypassed required ACK")
        } catch RecoveryFailure.lifetime {}
        struct LostACK: Error {}
        do {
            try request.acknowledgeConfirmed {
                try expect(journal.read()?.requests.first?.outcome == .confirmed)
                acks += 1
                throw LostACK()
            }
            fatalError("lost ACK was hidden")
        } catch is LostACK {}
        do {
            try request.acknowledgeConfirmed { acks += 1 }
            fatalError("repeated ACK")
        } catch RecoveryFailure.lifetime {}
        try expect(journal.read()?.requests.first?.outcome == .confirmed && acks == 1)
        let replacement = ProcessLifetime(pid: owner.pid, identity: "new-online-owner")
        try journal.prepare(replacement)
        let terminal = try journal.beginOnline(replacement, method: "set", requestID: "terminal")
        try terminal.recordUnconfirmed(["ackSequence": 9])
        try terminal.acknowledgeUnconfirmed {
            try expect(journal.read()?.requests.first?.outcome == .unconfirmed)
            acks += 1
        }
        expect(terminal.recordedUnconfirmed)
        expect(journal.earlierMailboxOutcome(for: replacement, requestID: "terminal")?.completedUnconfirmed == true)
        expect(journal.earlierMailboxOutcome(for: replacement, requestID: "different") == nil)
        let next = try journal.beginOnline(replacement, method: "set", requestID: "next")
        try next.recordConfirmation(["result": 20])
        try next.acknowledgeConfirmed { acks += 1 }
        try next.retireConfirmedAfterAck()
        try expect(journal.unconfirmed(in: replacement).map(\.requestID) == ["terminal"])
        let refused = try journal.beginOnline(replacement, method: "set", requestID: "refused")
        try refused.withdrawNotStarted()
        expect(journal.earlierMailboxOutcome(for: replacement) == nil)
        let stale = try journal.beginOnline(replacement, method: "set", requestID: "stale")
        try stale.recordConfirmation(["result": 21])
        let other = ProcessLifetime(pid: owner.pid + 1, identity: "other")
        try journal.prepare(other)
        let fresh = try journal.beginOnline(other, method: "set", requestID: "fresh")
        do {
            try stale.acknowledgeConfirmed { acks += 1 }
            fatalError("released replaced reservation")
        } catch RecoveryFailure.lifetime {}
        expect(acks == 3)
        expect(journal.earlierMailboxOutcome(for: other)?.requestID == "fresh")
        try fresh.withdrawNotStarted()
        let read = try journal.beginOnline(other, method: "control", permitsTicketlessReply: true)
        try read.recordConfirmation(["result": 22])
        try read.retireConfirmedWithoutTicket()
        try journal.requireClear(other)
        let failedRelease = try journal.beginOnline(other, method: "set", requestID: "terminal-2")
        try failedRelease.recordUnconfirmed(["ackSequence": 10])
        do {
            try failedRelease.acknowledgeUnconfirmed { throw LostACK() }
            fatalError("lost terminal ACK was hidden")
        } catch is LostACK {}
        expect(failedRelease.recordedUnconfirmed)

        // Even preserving the row's generated ID and confirmed phase cannot
        // transfer the original physical ticket to a changed key or proof.
        for change in ["key", "proof"] {
            let file = root.appendingPathComponent("online-replaced-" + change)
            let journal = RuntimeRecoveryJournal(path: file, codec: format)
            let key = OwnedMailboxReceiptKey(generationHigh: 3, generationLow: 1, sequence: 2, requestID: "bound")!
            let bound = try journal.beginOnline(owner, method: "set", receiptKey: key)
            try bound.recordConfirmation(["result": 42])
            var document = try journal.read()!
            if change == "proof" { document.requests[0].receipt = ["result": 99] }
            else {
                document.requests[0].ownedMailbox = OwnedMailboxReceiptKey(generationHigh: 3, generationLow: 1,
                                                                           sequence: 3, requestID: "bound")!
            }
            let replacement = try JSONSerialization.data(withJSONObject: format.encode(document), options: [.sortedKeys])
            try replacement.write(to: file)
            do {
                try bound.acknowledgeConfirmed { fatalError("released changed ticket or proof") }
                fatalError("accepted a replaced key or proof")
            } catch RecoveryFailure.lifetime {}
            try expect(Data(contentsOf: file) == replacement)
        }
    }

    static func main() throws {
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        try checkJournalSettlement(in: path.deletingLastPathComponent())
        let lifetime = ProcessLifetime(pid: 42, identity: "owned-e\u{301}")
        try checkOnlineSettlement(path.deletingLastPathComponent(), owner: lifetime)
        try checkUnconfirmedRecoveryRows(path.deletingLastPathComponent(), owner: lifetime,
                                         other: .init(pid: lifetime.pid, identity: "fresh"),
                                         uncertain: .init(pid: lifetime.pid, identity: nil))
        let codec = JournalFormat.ownedMailboxReceipts(version: 1)
        let key = OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 1,
                                          requestID: "e\u{301}")!
        let invalid = path.deletingLastPathComponent().appendingPathComponent("invalid")
        let invalidBegin = RuntimeRecoveryJournal(path: invalid.appendingPathComponent("journal.json"), codec: codec)
        for (target, method) in [(ProcessLifetime(pid: 0, identity: lifetime.identity), "write"),
                                 (ProcessLifetime(pid: -1, identity: lifetime.identity), "write"),
                                 (ProcessLifetime(pid: 42, identity: nil), "write"),
                                 (lifetime, "")] {
            do {
                _ = try invalidBegin.beginOwnedMailbox(target, method: method, key: key)
                fatalError("invalid binding was persisted")
            } catch RecoveryFailure.unknown {}
            expect(!FileManager.default.fileExists(atPath: invalid.path))
        }
        print("owned_mailbox_recovery_ok")
    }
}
