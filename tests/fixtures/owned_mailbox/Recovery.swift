import Foundation
import MGTOwnedMailbox

@main
struct Probe {
    static func expect(_ condition: @autoclosure () throws -> Bool) rethrows {
        let passed = try condition()
        precondition(passed)
    }

    static func withIdentity<T>(_ key: OwnedMailboxReceiptKey,
                                _ body: (MGTOwnedMailboxIdentity) -> T) -> T {
        Array(key.requestID.utf8).withUnsafeBytes {
            body(.init(generation_hi: key.generationHigh, generation_lo: key.generationLow,
                       sequence: key.sequence, request_id: $0.baseAddress, request_id_length: $0.count))
        }
    }

    static func main() throws {
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let lifetime = ProcessLifetime(pid: 42, identity: "owned-e\u{301}")
        let codec = JournalFormat.ownedMailboxReceipts(version: 1)
        func create(_ target: ProcessLifetime) -> OpaquePointer {
            Array(target.nativeReceiptStartToken!.utf8).withUnsafeBytes {
                mgt_owned_mailbox_create(.max, 7, 24,
                    .init(pid: UInt32(target.pid), start_token: $0.baseAddress, start_token_length: $0.count))!
            }
        }
        let owner = create(lifetime)
        defer { mgt_owned_mailbox_destroy(owner) }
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
        let sender = RuntimeRecoveryJournal(path: path, codec: codec)
        let request = try sender.beginOwnedMailbox(lifetime, method: "synthetic-write", key: key)
        let payload = Data([0, 14, 255, 1])
        func submit(_ key: OwnedMailboxReceiptKey, _ payload: Data, to selected: OpaquePointer? = nil) -> Int32 {
            withIdentity(key) { identity in
                payload.withUnsafeBytes { mgt_owned_mailbox_submit(selected ?? owner, identity, $0.baseAddress, $0.count) }
            }
        }
        expect(submit(key, payload) == MGT_MAILBOX_OK.rawValue)
        let immutable = try Data(contentsOf: path)

        // A fresh journal/client has no in-memory dispatch token or original result.
        let observer = RuntimeRecoveryJournal(path: path, codec: codec)
        let client = OwnedMailboxReceiptClient(owner: owner)
        func check(_ expected: OwnedMailboxReceipt) throws {
            try expect(observer.queryOwnedMailbox(lifetime, requestID: key.requestID, query: client.query) == expected)
            try expect(Data(contentsOf: path) == immutable)
            do {
                try observer.requireClear(lifetime)
                fatalError("read-only observation opened the recovery fence")
            } catch RecoveryFailure.unknown {}
        }
        try check(.inFlightOrUnknown)
        let replacement = ProcessLifetime(pid: lifetime.pid, identity: "new-target")
        for other in [replacement, .init(pid: lifetime.pid, identity: nil), .init(pid: 3, identity: lifetime.identity)] {
            try expect(observer.queryOwnedMailbox(other, requestID: key.requestID) { _, _ in
                fatalError("queried an unverified or replaced lifetime")
            } == .inFlightOrUnknown)
        }
        try expect(observer.queryOwnedMailbox(lifetime, requestID: "é") { _, _ in
            fatalError("queried a canonically equal but byte-distinct identity")
        } == .inFlightOrUnknown)
        let wrongGeneration = OwnedMailboxReceiptKey(generationHigh: key.generationHigh, generationLow: 8,
                                                       sequence: 1, requestID: key.requestID)!
        let wrongID = OwnedMailboxReceiptKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                             sequence: 1, requestID: "é")!
        let wrongSequence = OwnedMailboxReceiptKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                                   sequence: .max, requestID: key.requestID)!
        for other in [wrongGeneration, wrongID, wrongSequence] { expect(client.query(other, lifetime) == .inFlightOrUnknown) }
        try expect(observer.queryOwnedMailbox(lifetime, requestID: "wrong-id") { _, _ in
            fatalError("queried a mismatched ASCII request ID")
        } == .inFlightOrUnknown)
        let wrongASCIIKey = OwnedMailboxReceiptKey(generationHigh: key.generationHigh, generationLow: key.generationLow,
                                                   sequence: 1, requestID: "wrong-id")!
        expect(client.query(wrongASCIIKey, lifetime) == .inFlightOrUnknown)
        for mismatched in [wrongID, wrongASCIIKey] {
            try expect(!observer.settleOwnedMailbox(lifetime, key: mismatched, receipt: ["requestId": mismatched.requestID]) {
                fatalError("released mailbox on wrong request ID")
            })
        }
        try expect(Data(contentsOf: path) == immutable)
        do {
            try observer.requireClear(lifetime)
            fatalError("wrong request ID opened the recovery fence")
        } catch RecoveryFailure.unknown {}

        let equivalentSpelling = ProcessLifetime(pid: lifetime.pid, identity: "owned-é")
        expect(equivalentSpelling.same(lifetime)) // Legacy lifetime equality remains unchanged.
        for other in [replacement, ProcessLifetime(pid: 43, identity: lifetime.identity), equivalentSpelling] {
            let another = create(other)
            defer { mgt_owned_mailbox_destroy(another) }
            let distinct = Data([207, 61])
            expect(submit(key, distinct, to: another) == MGT_MAILBOX_OK.rawValue)
            expect(mgt_owned_mailbox_dispatch(another, { req, _ in
                .init(outcome: MGT_MAILBOX_SUCCESS, status: 0, bytes: req.source, length: req.length,
                      classified_refusal: 0)
            }, nil) == MGT_MAILBOX_OK.rawValue)
            let otherClient = OwnedMailboxReceiptClient(owner: another)
            expect(otherClient.query(key, other) == .completedOK(distinct))
            try expect(observer.queryOwnedMailbox(lifetime, requestID: key.requestID, query: otherClient.query)
                       == .inFlightOrUnknown)
            try expect(observer.queryOwnedMailbox(other, requestID: key.requestID) { _, _ in
                fatalError("queried a mismatching stored lifetime")
            } == .inFlightOrUnknown)
        }

        var calls = 0
        let dispatch = withUnsafeMutablePointer(to: &calls) { calls in
            mgt_owned_mailbox_dispatch(owner, { req, count in
                count!.assumingMemoryBound(to: Int.self).pointee += 1
                return .init(outcome: MGT_MAILBOX_SUCCESS, status: 0, bytes: req.source, length: req.length,
                             classified_refusal: 0)
            }, calls)
        }
        expect(dispatch == MGT_MAILBOX_OK.rawValue)
        for _ in 0..<3 { try check(.completedOK(payload)) }
        expect(calls == 1)
        let next = OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: 2, requestID: "second")!
        expect(submit(next, Data([5])) == MGT_MAILBOX_BUSY.rawValue)
        expect(withIdentity(key) { mgt_owned_mailbox_acknowledge(owner, $0) } == MGT_MAILBOX_OK.rawValue)
        try check(.completedOK(payload))

        // A later journal change to an internal unknown marker wins over evidence.
        let changed = try observer.queryOwnedMailbox(lifetime, requestID: key.requestID) { lookUp, target in
            try expect(sender.finish(request, outcome: .unknown, receipt: ["reason": "internal corruption"]))
            return client.query(lookUp, target)
        }
        expect(changed == .inFlightOrUnknown)
        try expect(observer.queryOwnedMailbox(lifetime, requestID: key.requestID) { _, _ in
            fatalError("queried a classified internal unknown")
        } == .inFlightOrUnknown)

        let emptyDir = path.deletingLastPathComponent().appendingPathComponent("missing")
        let empty = RuntimeRecoveryJournal(path: emptyDir.appendingPathComponent("journal.json"), codec: codec)
        try expect(empty.queryOwnedMailbox(lifetime, requestID: key.requestID, query: client.query) == .inFlightOrUnknown)
        expect(!FileManager.default.fileExists(atPath: emptyDir.path))

        let legacyPath = path.deletingLastPathComponent().appendingPathComponent("legacy.json")
        let legacy = RuntimeRecoveryJournal(path: legacyPath, codec: JournalFormat.receipts(version: 1))
        _ = try legacy.begin(lifetime, method: "bootstrap", requestID: key.requestID)
        try expect(legacy.queryOwnedMailbox(lifetime, requestID: key.requestID) { _, _ in
            fatalError("queried a bootstrap marker")
        } == .inFlightOrUnknown)
        do {
            _ = try legacy.beginOwnedMailbox(lifetime, method: "bootstrap", key: key)
            fatalError("a legacy codec accepted a native ownership key")
        } catch RecoveryFailure.unknown {}

        let readOnlyPath = path.deletingLastPathComponent().appendingPathComponent("bootstrap.json")
        let readOnly = RuntimeRecoveryJournal(path: readOnlyPath, codec: codec)
        _ = try readOnly.begin(lifetime, method: "bootstrap", requestID: key.requestID)
        try expect(readOnly.queryOwnedMailbox(lifetime, requestID: key.requestID) { _, _ in
            fatalError("queried an unbound bootstrap marker using the owned codec")
        } == .inFlightOrUnknown)

        // Classified refusal and proven pre-claim cancel are distinct.
        let refused = Data("native refusal".utf8)
        expect(submit(next, refused) == MGT_MAILBOX_OK.rawValue)
        expect(mgt_owned_mailbox_dispatch(owner, { req, _ in
            .init(outcome: MGT_MAILBOX_ERROR, status: -1000, bytes: req.source, length: req.length,
                  classified_refusal: 1)
        }, nil) == MGT_MAILBOX_OK.rawValue)
        expect(client.query(next, lifetime) == .completedError(status: -1000, detail: refused))
        expect(withIdentity(next) { mgt_owned_mailbox_acknowledge(owner, $0) } == MGT_MAILBOX_OK.rawValue)
        let cancelled = OwnedMailboxReceiptKey(generationHigh: .max, generationLow: 7, sequence: .max,
                                               requestID: "third")!
        expect(submit(cancelled, Data([5])) == MGT_MAILBOX_OK.rawValue)
        expect(withIdentity(cancelled) { mgt_owned_mailbox_cancel(owner, $0) } == MGT_MAILBOX_OK.rawValue)
        expect(client.query(cancelled, lifetime) == .notClaimedProven)
        expect(mgt_owned_mailbox_dispatch(owner, { _, _ in fatalError("replayed cancelled native work") },
                                          nil) == MGT_MAILBOX_EMPTY.rawValue)
        print("owned_mailbox_recovery_ok")
    }
}
