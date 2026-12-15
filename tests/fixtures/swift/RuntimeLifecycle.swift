import Foundation

func checkRuntimeLifecycle(_ root: URL) throws {
    let owner = ProcessLifetime(pid: 19, identity: "ps-utc-v1:Mon Dec  7 19:01:00 2026")
    let same = ProcessLifetime(pid: 19, identity: " ps-utc-v1:Mon Dec  7 19:01:00 2026 ")
    let uncertain = ProcessLifetime(pid: 19, identity: nil)
    let otherUnverified = ProcessLifetime(pid: 20, identity: nil)
    let otherVerified = ProcessLifetime(pid: 20, identity: "fresh")
    let reused = ProcessLifetime(pid: 19, identity: "ps-utc-v1:Mon Dec 7 19:02:00 2026")
    try checkEmptyRecoveryRows(root, owner: owner, other: reused, uncertain: uncertain)
    for codec in [JournalFormat.singleRequest(version: 2), .receipts(version: 2)] {
        let path = root.appendingPathComponent(UUID().uuidString)
        let journal = RuntimeRecoveryJournal(path: path, codec: codec)
        func detached(_ observing: ProcessLifetime? = nil) throws -> RuntimeLifecycle {
            try journal.lifecycle(bound: nil, verifiedReady: false, inFlight: nil, observing: observing)
        }
        try require(try detached() == .init(phase: .detached, recovery: .none))
        try require(try journal.lifecycle(bound: owner, verifiedReady: false, inFlight: nil) ==
                    .init(phase: .waitingForObservation, recovery: .none))
        try require(try journal.lifecycle(bound: owner, verifiedReady: true, inFlight: nil) ==
                    .init(phase: .ready, recovery: .none))
        let request = try journal.begin(owner, method: "sample")
        let bytes = try Data(contentsOf: path)
        try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: request) ==
                    .init(phase: .inFlight, recovery: .none))
        try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: nil, observing: reused) ==
                    .init(phase: .blocked, recovery: .receipt(.unknown, .verifiedSame)))
        do {
            _ = try journal.lifecycle(bound: reused, verifiedReady: true, inFlight: nil)
            fatalError("replacement must not authorize a stale binding")
        } catch RecoveryFailure.lifetime {}
        try require(try detached() == .init(phase: .detached, recovery: .receipt(.unknown, .notObserved)))
        try require(try detached(same) == .init(phase: .detached, recovery: .receipt(.unknown, .verifiedSame)))
        try require(try detached(uncertain) == .init(phase: .detached, recovery: .receipt(.unknown, .unverified)))
        try require(try detached(otherUnverified) == detached(uncertain))
        try require(try detached(otherVerified) == .init(phase: .detached, recovery: .superseded))
        try require(try detached(reused) == detached(otherVerified))
        try require(try journal.describe(observing: uncertain)?["outcome"] as? String == "unknown")
        try require(try journal.describe(observing: reused) == nil)
        try require(try Data(contentsOf: path) == bytes)
        try require(try journal.current(request, lifetime: same))
        let reopened = RuntimeRecoveryJournal(path: path, codec: codec)
        try require(try reopened.lifecycle(bound: nil, verifiedReady: false, inFlight: nil) == detached())
        if codec.exclusive {
            try require(try reopened.lifecycle(bound: same, verifiedReady: true, inFlight: request) ==
                        .init(phase: .blocked, recovery: .receipt(.unknown, .verifiedSame)))
        }
        try require(try journal.finish(request, outcome: .confirmed))
        try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: nil) ==
                    .init(phase: .blocked, recovery: .receipt(.confirmed, .verifiedSame)))
        try require(try detached(same) == .init(phase: .detached, recovery: .receipt(.confirmed, .verifiedSame)))
        try require(try detached() == .init(phase: .detached, recovery: .receipt(.confirmed, .notObserved)))
        try require(try detached(uncertain) == .init(phase: .detached, recovery: .receipt(.confirmed, .unverified)))
        try require(try detached(reused) == .init(phase: .detached, recovery: .superseded))
        try require(try journal.describe()?["outcome"] as? String == "confirmed")
        if !codec.exclusive {
            let next = try journal.begin(owner, method: "independent", allowConfirmed: true)
            try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: next) ==
                        .init(phase: .inFlight, recovery: .receipt(.confirmed, .verifiedSame)))
        }
    }
}

private struct EmptyRowsCodec: RecoveryCodec {
    let lifetime: ProcessLifetime
    let exclusive = false

    func decode(_ document: [String: Any]) throws -> RecoveryDocument {
        RecoveryDocument(lifetime: lifetime, requests: [])
    }

    func encode(_ document: RecoveryDocument) -> [String: Any] { [:] }
}

private func checkEmptyRecoveryRows(_ root: URL, owner: ProcessLifetime,
                                    other: ProcessLifetime, uncertain: ProcessLifetime) throws {
    let path = root.appendingPathComponent(UUID().uuidString)
    let bytes = Data("{}".utf8)
    try bytes.write(to: path)
    let journal = RuntimeRecoveryJournal(path: path, codec: EmptyRowsCodec(lifetime: owner))
    try require(try journal.lifecycle(bound: owner, verifiedReady: true, inFlight: nil) ==
                .init(phase: .blocked, recovery: .journalWithoutReceipt))
    do {
        try journal.requireClear(owner)
        fatalError("an empty journal must not grant admission")
    } catch RecoveryFailure.confirmed {}
    for observer in [other, uncertain] {
        do {
            _ = try journal.lifecycle(bound: observer, verifiedReady: true, inFlight: nil)
            fatalError("an empty journal must still check lifetime")
        } catch RecoveryFailure.lifetime {}
    }
    try require(try journal.lifecycle(bound: nil, verifiedReady: false, inFlight: nil, observing: other) ==
                .init(phase: .detached, recovery: .superseded))
    try require(try journal.describe() == nil)
    try require(try Data(contentsOf: path) == bytes)
}
