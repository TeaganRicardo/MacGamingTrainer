import Foundation

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("ASSERTION FAILED: \(message)\n", stderr)
        exit(1)
    }
}

private func expectLifetimeRefusal(_ body: () throws -> Void, _ message: String) {
    do {
        try body()
        check(false, "\(message): expected RecoveryFailure.lifetime")
    } catch RecoveryFailure.lifetime {
    } catch {
        check(false, "\(message): expected RecoveryFailure.lifetime, got \(error)")
    }
}

private func expectUnknownRefusal(_ body: () throws -> Void, _ message: String) {
    do {
        try body()
        check(false, "\(message): expected RecoveryFailure.unknown")
    } catch RecoveryFailure.unknown {
    } catch {
        check(false, "\(message): expected RecoveryFailure.unknown, got \(error)")
    }
}

private func makeJournal(_ root: URL, _ name: String) -> (URL, RuntimeRecoveryJournal) {
    let dir = root.appendingPathComponent(name)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appendingPathComponent("runtime-recovery.json")
    return (path, RuntimeRecoveryJournal(path: path, codec: JournalFormat.receipts(version: 1)))
}

private func checkRecoveryContracts(_ root: URL) throws {
    let fm = FileManager.default

    // 1. Missing or ambiguous identity never retires recovery at same or different PID.
    do {
        let (path, journal) = makeJournal(root, "ambiguous-identity")
        let owner = ProcessLifetime(pid: 4242, identity: "birth-A")
        _ = try journal.begin(owner, method: "spawn_reward", requestID: "once")
        let pending = try Data(contentsOf: path)
        for identity: String? in [nil, "", "  ", "birth-A\nbirth-B", "birth A"] {
            for pid: Int32 in [4242, 4343] {
                let candidate = ProcessLifetime(pid: pid, identity: identity)
                expectLifetimeRefusal({ try journal.prepare(candidate) },
                                      "identity \(String(describing: identity)) pid \(pid)")
                check(try Data(contentsOf: path) == pending, "journal mutated for invalid identity")
            }
        }
    }

    // 2. Positive PID reuse or new PID retires only the old lifetime.
    for (index, next) in [
        ProcessLifetime(pid: 4242, identity: "birth-B"),
        ProcessLifetime(pid: 4343, identity: "birth-A"),
    ].enumerated() {
        let (path, journal) = makeJournal(root, "retire-\(index)")
        let owner = ProcessLifetime(pid: 4242, identity: "birth-A")
        _ = try journal.begin(owner, method: "spawn_reward", requestID: "once")
        try journal.prepare(next)
        check(!fm.fileExists(atPath: path.path), "replacement lifetime did not retire old journal")
        let fresh = try journal.begin(next, method: "spawn_reward", requestID: "explicit-new-action")
        check(try journal.finish(fresh, outcome: nil), "replacement action could not complete")
        check(!fm.fileExists(atPath: path.path), "completed replacement left journal behind")
    }

    // 3. Missing prior identity requires a positively identified new PID.
    do {
        let (path, journal) = makeJournal(root, "missing-prior")
        let owner = ProcessLifetime(pid: 4242, identity: nil)
        _ = try journal.begin(owner, method: "spawn_reward", requestID: "once")
        let pending = try Data(contentsOf: path)
        expectLifetimeRefusal({ try journal.prepare(ProcessLifetime(pid: 4242, identity: "birth-B")) },
                              "same PID with missing prior identity must stay blocked")
        check(try Data(contentsOf: path) == pending, "same-PID prepare mutated missing-prior journal")
        try journal.prepare(ProcessLifetime(pid: 4343, identity: "birth-B"))
        check(!fm.fileExists(atPath: path.path), "new identified PID must retire missing-prior journal")
    }

    // 4. Uncertainty is persisted before any reply/finish and blocks a reopened journal.
    do {
        let (path, journal) = makeJournal(root, "crash-before-reply")
        let owner = ProcessLifetime(pid: 4242, identity: "birth-A")
        _ = try journal.begin(owner, method: "spawn_reward", requestID: "crashed-action")
        let pending = try Data(contentsOf: path)
        let doc = try JSONSerialization.jsonObject(with: pending) as! [String: Any]
        let requests = doc["requests"] as! [[String: Any]]
        check(requests.count == 1 && requests[0]["outcome"] as? String == "unknown",
              "begin did not persist unknown outcome")
        let reopened = RuntimeRecoveryJournal(path: path, codec: JournalFormat.receipts(version: 1))
        expectUnknownRefusal({ try reopened.prepare(owner) }, "reopened journal must block prepare")
        expectUnknownRefusal({ _ = try reopened.begin(owner, method: "spawn_reward", requestID: "retry") },
                             "reopened journal must block mutation")
        check(try Data(contentsOf: path) == pending, "blocked reopen mutated journal")
    }

    // 5. Late reply from an old lifetime cannot clear a replacement lifetime's journal.
    do {
        let (path, oldJournal) = makeJournal(root, "late-old-reply")
        let oldOwner = ProcessLifetime(pid: 4242, identity: "birth-A")
        let oldRequest = try oldJournal.begin(oldOwner, method: "spawn_reward", requestID: "old-action")
        let replacementJournal = RuntimeRecoveryJournal(path: path, codec: JournalFormat.receipts(version: 1))
        let newOwner = ProcessLifetime(pid: 4242, identity: "birth-B")
        try replacementJournal.prepare(newOwner)
        _ = try replacementJournal.begin(newOwner, method: "spawn_reward", requestID: "replacement-action")
        let replacementBytes = try Data(contentsOf: path)
        let cleared = try oldJournal.finish(oldRequest, outcome: nil)
        check(!cleared, "late old finish must not clear replacement journal")
        check(try Data(contentsOf: path) == replacementBytes, "replacement journal bytes changed")
    }

    print("hades2_runtime_recovery_contract_swift_ok")
}

private final class LiveLuaPipe {
    private let process = Process()
    private let stdinHandle: FileHandle
    private let stdoutHandle: FileHandle
    private var buffer = Data()
    private var serial = 0

    init(luaBinary: String, fixtureScript: String, runtimeScript: String) throws {
        let inPipe = Pipe()
        let outPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: luaBinary)
        process.arguments = [fixtureScript, runtimeScript, "1", "0", "4", "4", "serve-mailbox"]
        var env = ProcessInfo.processInfo.environment
        env["MGT_PROFILE_OPERATIONS"] = "0"
        process.environment = env
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        stdinHandle = inPipe.fileHandleForWriting
        stdoutHandle = outPipe.fileHandleForReading
    }

    deinit {
        try? stdinHandle.close()
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }

    private func readLine() throws -> String {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let slice = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                return String(decoding: slice, as: UTF8.self)
            }
            let chunk = stdoutHandle.availableData
            if chunk.isEmpty {
                fputs("ASSERTION FAILED: Lua fixture exited unexpectedly\n", stderr)
                exit(1)
            }
            buffer.append(chunk)
        }
    }

    @discardableResult
    func eval(_ label: String, _ source: String) throws -> String {
        serial += 1
        let line = "s-\(serial)\t\(label)\t\(Hades2LuaCodec.literal(source))\n"
        try stdinHandle.write(contentsOf: Data(line.utf8))
        let raw = try readLine()
        let envelope = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
        guard (envelope["ok"] as? Bool) == true, let text = envelope["text"] as? String else {
            fputs("ASSERTION FAILED: Lua eval \(label) failed: \(raw)\n", stderr)
            exit(1)
        }
        return text
    }

    func observe() throws -> [String: Any] {
        let jsonText = try eval("status", "return __MacGamingTrainerV1.json(__MacGamingTrainerV1.dispatch(\"status\",{includeCatalogs=false}))")
        return try JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as! [String: Any]
    }
}

private func checkSceneOwnerTransport(luaBinary: String, fixtureScript: String, runtimeScript: String) throws {
    let lua = try LiveLuaPipe(luaBinary: luaBinary, fixtureScript: fixtureScript, runtimeScript: runtimeScript)

    // Simulate a return to Hero-less Crossroads without resetting the resident.
    try lua.eval("setup", """
        __MacGamingTrainerV1.dispatch("disable_all", {includeCatalogs=false})
        CalculateDamageMultipliers = function() return 1 end
        SetUnitProperty = function(args)
          if args.Property == "Speed" then lastSpeedWrite = args.Value end
        end
        priorRun = CurrentRun
        CurrentRun = nil
        CurrentHubRoom = {}
        return "ok"
        """)
    let generation = try lua.eval("gen", "return __MacGamingTrainerV1.traitInventoryGeneration")
    let baseline = try lua.observe()
    check(baseline["scene"] as? String == "crossroads", "expected crossroads baseline")

    let desired: [String: Any] = [
        "damageMultiplier": 2.0,
        "moneyMultiplier": 2.0,
        "resourceMultiplier": 2.0,
        "statLocks": ["moveSpeed": 150.0],
        "vitalLocks": ["health": ["current": 60.0, "max": 100.0]],
        "rerollsLock": 4.0,
    ]
    let calls = Hades2DesiredReconciler.executableCalls(desired: desired, observed: baseline, forceFull: true)
    check(!calls.isEmpty, "expected executable replay calls in crossroads")
    let batch = try Hades2LuaCodec.batchSource(calls: calls, generation: generation, acknowledgedRevision: nil)
    let hubText = try lua.eval("replay", batch)
    let hub = try JSONSerialization.jsonObject(with: Data(hubText.utf8)) as! [String: Any]
    let activeFeatures = hub["activeFeatures"] as? [String: Any] ?? [:]
    let desiredLocks = hub["residentDesiredLocks"] as? [String: Any] ?? [:]
    let statLocks = desiredLocks["statLocks"] as? [String: Any] ?? [:]
    let vitalLocks = desiredLocks["vitalLocks"] as? [String: Any] ?? [:]
    let healthLock = vitalLocks["health"] as? [String: Any] ?? [:]
    check(hub["scene"] as? String == "crossroads", "expected crossroads after replay")
    check(activeFeatures["damageMultiplier"] as? Bool == true, "damageMultiplier not active in crossroads")
    check(activeFeatures["damageEnabled"] == nil, "retired damageEnabled leaked into activeFeatures")
    check(Hades2DesiredReconciler.number(statLocks["moveSpeed"]) == 150.0, "moveSpeed desired lock lost")
    check(Hades2DesiredReconciler.number(healthLock["current"]) == 60.0, "health desired lock lost")
    check(Hades2DesiredReconciler.number(desiredLocks["rerollsLock"]) == 4.0, "rerolls desired lock lost")
    let outcome = Hades2DesiredReconciler.evaluate(desired: desired, after: hub, executedBatch: true)
    check(!outcome.confirmed, "absent Hero locks must not be falsely confirmed")
    check(try lua.eval("run-nil", "return tostring(CurrentRun)") == "nil", "CurrentRun should remain nil")

    // Hero returns with same PID and no Host notification; UpdateTimers(0) is the only stimulus.
    try lua.eval("restore-hero", "CurrentRun = priorRun; CurrentHubRoom = nil; UpdateTimers(0); return \"ok\"")
    let recovered = try lua.observe()
    let recoveredStats = recovered["stats"] as? [String: Any] ?? [:]
    let recoveredMoveSpeed = recoveredStats["moveSpeed"] as? [String: Any] ?? [:]
    check(recovered["scene"] as? String == "run", "expected run after Hero restored")
    check(Hades2DesiredReconciler.number(recovered["health"]) == 60.0, "health not recovered")
    check(Hades2DesiredReconciler.number(recovered["maxHealth"]) == 100.0, "maxHealth not recovered")
    check(Hades2DesiredReconciler.number(recovered["rerolls"]) == 4.0, "rerolls not recovered")
    check(recovered["healthLocked"] as? Bool == true, "healthLocked not recovered")
    check(recoveredMoveSpeed["locked"] as? Bool == true, "moveSpeed lock not recovered")
    check(try lua.eval("speed-write", "return tostring(lastSpeedWrite)") == "1.5", "native speed write mismatch")

    // Unlock while Hero is absent; next Hero owner must not inherit previous targets.
    try lua.eval("leave-hero", "CurrentRun = nil; CurrentHubRoom = {}; return \"ok\"")
    let hubBeforeUnlock = try lua.observe()
    let clearedDesired: [String: Any] = [
        "damageMultiplier": 1.0,
        "moneyMultiplier": 2.0,
        "resourceMultiplier": 2.0,
        "statLocks": [String: Any](),
        "vitalLocks": [String: Any](),
    ]
    let unlockCalls = Hades2DesiredReconciler.executableCalls(desired: clearedDesired, observed: hubBeforeUnlock, forceFull: true)
    let unlockBatch = try Hades2LuaCodec.batchSource(calls: unlockCalls, generation: generation, acknowledgedRevision: nil)
    let releasedText = try lua.eval("unlock-replay", unlockBatch)
    let released = try JSONSerialization.jsonObject(with: Data(releasedText.utf8)) as! [String: Any]
    let releasedLocks = released["residentDesiredLocks"] as? [String: Any] ?? [:]
    check((releasedLocks["vitalLocks"] as? [String: Any] ?? [:]).isEmpty, "vitalLocks not cleared")
    check(releasedLocks["rerollsLock"] == nil || releasedLocks["rerollsLock"] is NSNull, "rerollsLock not cleared")

    try lua.eval("next-hero", """
        CurrentRun = priorRun; CurrentHubRoom = nil
        CurrentRun.Hero.Health = 37; CurrentRun.NumRerolls = 2
        UpdateTimers(0)
        return "ok"
        """)
    let nextObserved = try lua.observe()
    check(Hades2DesiredReconciler.number(nextObserved["health"]) == 37.0, "next Hero inherited old health target")
    check(nextObserved["healthLocked"] as? Bool == false, "next Hero inherited healthLocked")
    check(Hades2DesiredReconciler.number(nextObserved["rerolls"]) == 2.0, "next Hero inherited old rerolls target")
    check(nextObserved["rerollsLocked"] as? Bool == false, "next Hero inherited rerollsLocked")

    print("hades2_scene_owner_transport_swift_ok")
}

@main
struct Hades2SceneRecoveryContractMain {
    static func main() throws {
        let args = CommandLine.arguments
        check(args.count == 4, "usage: <lua5.2> <offline_resident.lua> <hades.lua>")
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mgt-h2-scene-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try checkRecoveryContracts(root)
        try checkSceneOwnerTransport(luaBinary: args[1], fixtureScript: args[2], runtimeScript: args[3])
    }
}
