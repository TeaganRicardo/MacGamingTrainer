import Foundation

func checkRuntimeLifecycle(_ root: URL) throws {
    let owner = ProcessLifetime(pid: 19, identity: "ps-utc-v1:Mon Dec  7 19:01:00 2026")
    let same = ProcessLifetime(pid: 19, identity: " ps-utc-v1:Mon Dec  7 19:01:00 2026 ")
    let uncertain = ProcessLifetime(pid: 19, identity: nil)
    let otherUnverified = ProcessLifetime(pid: 20, identity: nil)
    let otherVerified = ProcessLifetime(pid: 20, identity: "fresh")
    let reused = ProcessLifetime(pid: 19, identity: "ps-utc-v1:Mon Dec 7 19:02:00 2026")
    for codec in [JournalFormat.singleRequest(version: 2), .receipts(version: 2)] {
        let path = root.appendingPathComponent(UUID().uuidString)
        let journal = RuntimeRecoveryJournal(path: path, codec: codec)
        func detached(_ observing: ProcessLifetime? = nil) throws -> RuntimeLifecycle {
            try journal.lifecycle(bound: nil, verifiedReady: false, inFlight: nil, observing: observing)
        }
        try require(try detached() == .detached)
        try require(try journal.lifecycle(bound: owner, verifiedReady: false, inFlight: nil) == .waiting)
        try require(try journal.lifecycle(bound: owner, verifiedReady: true, inFlight: nil) == .ready)
        let request = try journal.begin(owner, method: "sample")
        let bytes = try Data(contentsOf: path)
        try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: request) == .waiting)
        try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: nil) == .fenced)
        do {
            _ = try journal.lifecycle(bound: reused, verifiedReady: true, inFlight: nil)
            fatalError("replacement must not authorize a stale binding")
        } catch RecoveryFailure.lifetime {}
        try require(try detached() == .fenced)
        try require(try detached(same) == .fenced)
        try require(try detached(uncertain) == .fenced)
        try require(try detached(otherUnverified) == .fenced)
        try require(try detached(otherVerified) == .detached)
        try require(try detached(reused) == .detached)
        try require(try journal.describe(observing: reused) == nil)
        try require(try Data(contentsOf: path) == bytes)
        try require(try journal.current(request, lifetime: same))
        let reopened = RuntimeRecoveryJournal(path: path, codec: codec)
        try require(try reopened.lifecycle(bound: nil, verifiedReady: false, inFlight: nil) == .fenced)
        if codec.exclusive {
            try require(try reopened.lifecycle(bound: same, verifiedReady: true, inFlight: request) == .fenced)
        }
        try require(try journal.finish(request, outcome: .confirmed))
        try require(try journal.lifecycle(bound: same, verifiedReady: true, inFlight: nil) == .waiting)
        try require(try detached(same) == .detached)
        try require(try journal.describe()?["outcome"] as? String == "confirmed")
    }
}
