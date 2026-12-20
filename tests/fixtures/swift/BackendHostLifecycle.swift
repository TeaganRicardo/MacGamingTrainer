import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

private func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

// A freshly spawned worker must start Python and begin reading stdin before it
// can answer anything, and that startup is variable rather than a fixed cost:
// it has been measured anywhere from ~0.15s on an idle machine to ~1.0s while
// the machine was busy. A request timeout or a wait budget at or below ~1s
// therefore races process startup instead of exercising the client -- with 1.0s
// budgets this suite failed roughly one run in six on a loaded machine, and
// widening the wait budgets alone did not help because the client's own request
// timeout fired first. requestTimeout matches the client's documented default.
private let requestTimeout: TimeInterval = 6.0
private let waitBudget: TimeInterval = 4.0

@MainActor
private final class Probe {
    let client: BackendClient
    var replies: [String] = []
    var failures: [BackendFailure] = []
    var mismatches: [BackendFailure] = []
    var terminations: [Int32] = []
    var completions: [String: [Bool]] = [:]

    init(python: String, worker: String, game: String, maxBuffer: Int = 1_048_576, queueDepth: Int = 64) throws {
        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: python),
            argumentsPrefix: ["-u"],
            maxStdoutBufferBytes: maxBuffer,
            forceKillDelay: 0.10
        )
        client = BackendClient(process: process, maxQueueDepth: queueDepth)
        try client.start(
            scriptURL: URL(fileURLWithPath: worker),
            expectation: BackendProtocolExpectation(gameID: game, hostProtocolVersion: 6, moduleProtocolVersion: 1),
            onRequestStarted: { _, _ in },
            onReply: { [weak self] reply in self?.replies.append(reply.command) },
            onProtocolMismatch: { [weak self] failure in self?.mismatches.append(failure) },
            onStderr: { _ in },
            onLog: { _ in },
            onTermination: { [weak self] status, _ in self?.terminations.append(status) },
            onClientError: { [weak self] failure, _ in self?.failures.append(failure) }
        )
    }

    func send(_ command: String, timeout: TimeInterval = requestTimeout, completion: ((Bool) -> Void)? = nil) {
        client.send(command, operation: command, timeout: timeout, completion: completion)
    }

    func stopAndWait() {
        client.stop()
        _ = waitUntil(waitBudget) { !self.client.isStarted }
    }
}

@MainActor
private func checkClientReliability(args: [String]) throws {
    if args.count != 3 { fail("expected python + worker") }
    let python = args[1], worker = args[2]

    // A hung worker must time out, fail the request, stop, and eventually be killed
    // even though the child explicitly ignores SIGTERM.
    do {
        let p = try Probe(python: python, worker: worker, game: "timeout")
        var result: Bool? = nil
        p.send("hang", timeout: 0.15) { result = $0 }
        if !waitUntil(waitBudget, { result != nil && !p.terminations.isEmpty }) { fail("timeout did not resolve/terminate") }
        if result != false { fail("timeout completion must be false") }
        if !p.failures.contains(where: { $0.code == "backend_timeout" }) { fail("timeout failure identity missing") }
        if p.client.isStarted { fail("timed-out backend still marked started") }
    }

    // Stop before the deadline task has a turn. The active write has an
    // unknown outcome, the queued write was never sent, and neither callback
    // can fire a second time when the former deadline passes.
    do {
        let p = try Probe(python: python, worker: worker, game: "timeout")
        var events: [String] = []
        for command in ["active", "queued"] {
            p.client.send(command, operation: command, timeout: 0.10,
                failed: { events.append($0.outcomeUnknown ? "unknown" : $0.code) },
                completion: { events.append($0 ? "unexpected-success" : command) })
        }
        p.stopAndWait()
        _ = waitUntil(0.15) { p.failures.count > 1 }
        if events != ["unknown", "active", "backend_cancelled", "queued"]
            || p.failures.map({ $0.code }) != ["backend_interrupted"] || p.terminations.count != 1 {
            fail("stop lost request ownership or a deadline fired after cancellation")
        }
    }

    // Malformed stdout must fail immediately instead of leaving current busy until timeout.
    do {
        let p = try Probe(python: python, worker: worker, game: "malformed")
        var result: Bool? = nil
        p.send("bad", timeout: requestTimeout) { result = $0 }
        if !waitUntil(waitBudget, { result != nil && !p.terminations.isEmpty }) { fail("malformed stdout did not fail") }
        if result != false || !p.failures.contains(where: { $0.code == "backend_protocol_error" }) { fail("malformed stdout semantics wrong") }
    }

    // Protocol mismatch has a stable identity and keeps version detail diagnostic-only.
    do {
        let p = try Probe(python: python, worker: worker, game: "mismatch")
        var result: Bool? = nil
        p.send("probe", timeout: requestTimeout) { result = $0 }
        if !waitUntil(waitBudget, { result != nil && !p.mismatches.isEmpty }) { fail("protocol mismatch did not resolve") }
        if result != false { fail("protocol mismatch completion must fail") }
        guard let mismatch = p.mismatches.first else { fail("protocol mismatch failure missing") }
        if mismatch.code != "protocol_mismatch" { fail("protocol mismatch identity changed") }
        if mismatch.presentation.contains("99") || mismatch.presentation.contains("v6") {
            fail("protocol version detail leaked into user presentation")
        }
        if !(mismatch.diagnostic?.contains("99") ?? false) || !(mismatch.diagnostic?.contains("v6") ?? false) {
            fail("protocol mismatch diagnostic detail missing")
        }
    }

    // An independent pre-Codable JSON peer can still greet the development
    // Host. A valid outer success cannot stand in for a malformed greeting.
    for (game, succeeds) in [("hello-v1", true), ("hello-empty", false), ("hello-invalid-version", false),
                             ("hello-body-mismatch", false), ("hello-wrong-module", false),
                             ("hello-null-game", false), ("hello-blank-version", false)] {
        let p = try Probe(python: python, worker: worker, game: game)
        var accepted: Bool? = nil
        p.client.sendHello { accepted = $0 }
        guard waitUntil(waitBudget, { accepted != nil }), accepted == succeeds else {
            fail("\(game) development greeting compatibility changed")
        }
        p.stopAndWait()
    }

    // A wrong request ID is ignored; the correct reply can still complete the request.
    do {
        let p = try Probe(python: python, worker: worker, game: "wrong_then_right")
        var result: Bool? = nil
        p.send("probe", timeout: requestTimeout) { result = $0 }
        if !waitUntil(waitBudget, { result != nil }) { fail("correct reply after wrong id not accepted") }
        if result != true || p.replies != ["probe"] { fail("wrong-id handling corrupted active request") }
        p.stopAndWait()
    }

    // Completion callbacks may enqueue follow-up work, but cannot cut in front of
    // requests that were already queued before the first reply.
    do {
        let p = try Probe(python: python, worker: worker, game: "ordering")
        var done = 0
        p.send("first") { ok in
            if !ok { fail("first failed") }
            p.send("third") { if $0 { done += 1 } }
            done += 1
        }
        p.send("second") { if $0 { done += 1 } }
        if !waitUntil(waitBudget, { done == 3 }) { fail("ordered requests did not finish") }
        if p.replies != ["first", "second", "third"] { fail("completion jumped queue: \(p.replies)") }
        p.stopAndWait()
    }

    // Queue overflow rejects only the new request and leaves accepted work ordered.
    do {
        let p = try Probe(python: python, worker: worker, game: "queue", queueDepth: 2)
        var accepted = 0
        var rejected: Bool? = nil
        p.send("hold") { if $0 { accepted += 1 } }
        p.send("q1") { if $0 { accepted += 1 } }
        p.send("q2") { if $0 { accepted += 1 } }
        p.send("q3") { rejected = $0 }
        if !waitUntil(0.5, { rejected != nil }) || rejected != false { fail("queue overflow not rejected") }
        if !p.failures.contains(where: { $0.code == "backend_queue_full" }) { fail("queue overflow failure identity missing") }
        if !waitUntil(waitBudget, { accepted == 3 }) { fail("accepted queue work did not finish") }
        p.stopAndWait()
    }

    // Child exit while a request is active fails the request and reports termination.
    do {
        let p = try Probe(python: python, worker: worker, game: "exit")
        var result: Bool? = nil
        p.send("exit") { result = $0 }
        if !waitUntil(waitBudget, { result != nil && !p.terminations.isEmpty }) { fail("process exit did not resolve request") }
        if result != false { fail("process-exit completion must fail") }
    }

    // A runaway stdout line is bounded and treated as protocol corruption.
    do {
        let p = try Probe(python: python, worker: worker, game: "huge", maxBuffer: 4096)
        var result: Bool? = nil
        p.send("huge", timeout: requestTimeout) { result = $0 }
        if !waitUntil(waitBudget, { result != nil && !p.terminations.isEmpty }) { fail("stdout overflow did not fail") }
        if result != false || !p.failures.contains(where: {
            $0.code == "backend_protocol_error" && ($0.diagnostic?.contains("stdout") ?? false)
        }) { fail("stdout overflow semantics wrong") }
    }

    print("backend_client_reliability_ok")
}

@MainActor
private func checkReplyCallbacks(args: [String]) throws {
    if args.count != 4 { fail("expected python + worker + receipt vectors") }
    let data = try Data(contentsOf: URL(fileURLWithPath: args[3]))
    let vectors = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let process = BackendProcess(
        executableURL: URL(fileURLWithPath: args[1]),
        argumentsPrefix: ["-u"],
        forceKillDelay: 0.10
    )
    let session = TrainerBackendSession(client: BackendClient(process: process))
    let descriptor = GameModuleDescriptor(
        id: "test",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5
    )

    var applied: [[String: Any]] = []
    var retired: [([String: Any], Bool)] = []
    try session.start(
        descriptor: descriptor,
        backendScriptURL: URL(fileURLWithPath: args[2]),
        applyPayload: { applied.append($0) },
        resetGameState: {},
        log: { _ in },
        targetPresence: { (true, 42) },
        applyStalePayload: { retired.append(($0, $1)) }
    )

    var events: [String] = []
    var snapshots = 0
    session.send(
        "core.save.list", params: ["receipt": vectors["success"]!],
        operation: "list",
        reply: { reply in
            guard let save = reply.save else { fail("Core data did not reach the typed reply") }
            snapshots = save.snapshots?.count ?? 0
            if save.snapshots?.first?["storageBytes"] != .integer(9_007_199_254_740_993)
                || save.pendingRestore != .null || save.pendingRestoreSnapshotIds != []
                || save.retention != nil || save.operation?["staged"] != .bool(true) {
                fail("typed Core reply changed numeric precision, nulls, or independent fields")
            }
            events.append("reply")
        },
        completion: { ok in
            if !ok { fail("core request failed") }
            events.append("completion")
        }
    )
    if !waitUntil(waitBudget, { events.count == 2 }) { fail("core callback did not complete") }
    if events != ["reply", "completion"] { fail("reply/completion order changed: \(events)") }
    if snapshots != 1 { fail("request-specific reply did not receive Core payload") }
    if !applied.isEmpty { fail("Core payload leaked into game applyPayload") }

    var failureReply: BackendReply? = nil
    var failureDone: Bool? = nil
    session.send(
        "fail", params: ["receipt": vectors["refusal"]!],
        operation: "failure",
        reply: { failureReply = $0 },
        completion: { failureDone = $0 }
    )
    if !waitUntil(waitBudget, { failureReply != nil && failureDone != nil }) { fail("failure callback did not complete") }
    if failureDone != false { fail("failure completion unexpectedly succeeded") }
    guard let failure = failureReply?.failure else { fail("failure value missing") }
    if failure.code != "fixture_failure" { fail("wrong failure code") }
    if failure.presentation != "Visible failure" { fail("wrong failure presentation") }
    if failure.diagnostic != "developer detail" { fail("wrong failure diagnostic") }
    if failure.recoveryPath != "/tmp/recovery-copy" { fail("wrong recovery path") }
    if failure.presentationArguments != ["first argument", "second argument"] || failure.outcomeUnknown {
        fail("valid error arguments or outcome flag did not reach the callback")
    }
    if applied.count != 1 || applied[0]["observed"] as? Bool != true {
        fail("optional game state did not reach the payload handler")
    }

    var gameDone = false
    session.send("status", operation: "status", completion: { ok in gameDone = ok })
    if !waitUntil(waitBudget, { gameDone && applied.count >= 2 }) { fail("game payload was not applied") }
    if applied.count != 2 || applied[1]["connected"] as? Bool != true {
        fail("a late receipt changed the game payload")
    }

    func scoped(_ name: String, _ evidence: [String: Any], _ payload: [String: Any],
                retireSamePID: Bool = false, success: Bool = true) -> BackendReply {
        var outcome: BackendReply?
        var completed: Bool?
        let receipt: [String: Any] = success
            ? ["ok": true, "result": payload, "targetScope": evidence]
            : ["ok": false, "state": payload, "targetScope": evidence,
               "error": ["code": "refused", "presentation": "fixture.refused"]]
        session.send("fixture.scope", params: ["receipt": receipt], operation: name,
                     started: { if retireSamePID { session.invalidateTargetObservation() } },
                     reply: { outcome = $0 }, completion: { completed = $0 })
        if !waitUntil(waitBudget, { completed != nil }) || completed != success {
            fail("\(name): an observation decision changed command settlement")
        }
        guard let outcome else { fail("\(name): missing exact reply callback") }
        return outcome
    }

    // Busy clears before a reply callback, even when another request
    // already has the next slot and could supersede the refreshed owner.
    var editAdmission: [Bool] = []
    for _ in 0..<2 {
        session.send("status", operation: "read", reply: { reply in
            editAdmission.append(session.canCommitEdit(after: reply))
        })
    }
    if !waitUntil(waitBudget, { editAdmission.count == 2 }) || editAdmission != [false, true] {
        fail("a refresh offered the wrong follow-up write slot")
    }
    let refused = scoped("failed read", ["kind": "process", "pid": 42], [:], success: false)
    if session.canCommitEdit(after: refused) { fail("a failed read admitted an edit") }

    let current = scoped("current sparse reply", ["kind": "process", "pid": 42], ["health": 81])
    if !session.acceptsCurrentReply(current) || applied.last?["health"] as? Int != 81 {
        fail("a verified sparse observation did not reach the current renderer/export")
    }
    let wrong = scoped("different process", ["kind": "process", "pid": 41], ["health": 10])
    if session.acceptsCurrentReply(wrong) || retired.last?.0["health"] as? Int != 10 || retired.last?.1 != true {
        fail("a prior PID was accepted")
    }
    let explicitNull = scoped("unproven process", ["kind": "process", "pid": NSNull()], ["health": 11])
    if session.acceptsCurrentReply(explicitNull) || retired.last?.0["health"] as? Int != 11 {
        fail("an explicitly unknown PID inherited current process evidence")
    }
    let reset = scoped("same-PID owner reset", ["kind": "process", "pid": 42], ["health": 1], retireSamePID: true)
    if session.acceptsCurrentReply(reset) || session.canCommitEdit(after: reset)
        || retired.last?.0["health"] as? Int != 1 {
        fail("a matching PID superseded the observation epoch")
    }
    let independent = scoped("independent profile", ["kind": "independent"], ["profile": "stored"], retireSamePID: true)
    if !independent.targetAccepted || applied.last?["profile"] as? String != "stored"
        || session.acceptsCurrentReply(independent) {
        fail("an independent result was lost or reused as a diagnostic")
    }
    let staleError = scoped("retired error with committed receipt", ["kind": "process", "pid": 42],
                            ["profile": "retained", "action": "completed"], retireSamePID: true, success: false)
    if staleError.failure?.code != "refused" || retired.last?.0["profile"] as? String != "retained"
        || retired.last?.0["action"] as? String != "completed" {
        fail("stale projection lost the durable effect or exact failure receipt")
    }

    session.stop()
    _ = waitUntil(waitBudget) { !session.isStarted }

    func checkUnconfirmedReceipt(_ name: String, _ receipt: [String: Any],
                                 requiresTrustedTarget: Bool = true, recover: Bool = false) throws {
        let fixtureProcess = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.10)
        let fixture = TrainerBackendSession(client: BackendClient(process: fixtureProcess))
        defer {
            fixture.stop()
            if !waitUntil(waitBudget, { !fixture.isStarted }) { fail("\(name): fixture worker did not stop") }
        }
        try fixture.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in fail("\(name): unconfirmed receipt applied a game payload") },
            resetGameState: {}, log: { _ in })
        let generation = fixture.lifecycleID
        let command = requiresTrustedTarget ? "fixture.change" : "core.save.backup"
        var activeFailure: BackendFailure?
        var activeDone: [Bool] = []
        var queuedFailure: BackendFailure?
        var queuedDone: [Bool] = []
        fixture.send(command, params: ["receipt": receipt], operation: command,
            requiresTrustedTarget: requiresTrustedTarget,
            reply: { _ in fail("\(name): unconfirmed receipt reached the reply callback") },
            failed: { activeFailure = $0 }, completion: { activeDone.append($0) })
        fixture.send("fixture.queued", operation: "queued change",
            started: { fail("\(name): queued change was dispatched") }, failed: { queuedFailure = $0 },
            completion: { queuedDone.append($0) })
        if !waitUntil(waitBudget, { !activeDone.isEmpty && !queuedDone.isEmpty }) {
            fail("\(name): active and queued requests did not settle")
        }
        if activeDone != [false] || activeFailure?.code != "backend_protocol_error" || activeFailure?.outcomeUnknown != true {
            fail("\(name): active request did not retain its unconfirmed outcome")
        }
        if queuedDone != [false] || queuedFailure?.code != "backend_cancelled" || queuedFailure?.outcomeUnknown != false {
            fail("\(name): unsent work did not receive a separate cancellation")
        }
        if fixture.currentStatus.requiresTargetRestart != requiresTrustedTarget {
            fail("\(name): unconfirmed outcome was assigned to the wrong owner")
        }
        if recover {
            if !waitUntil(waitBudget, { fixture.currentStatus.notice == "host.backend.notice.recovered" && fixture.isRunning }) {
                fail("\(name): worker did not recover from an unusable receipt")
            }
            if fixture.lifecycleID == generation || fixture.currentStatus.requiresTargetRestart != requiresTrustedTarget {
                fail("\(name): worker recovery changed target trust")
            }
            if requiresTrustedTarget {
                var sameTargetFailure: BackendFailure?
                fixture.send("fixture.change", operation: "same target",
                    started: { fail("\(name): same target dispatched new work after recovery") },
                    failed: { sameTargetFailure = $0 })
                if sameTargetFailure?.presentation != "host.backend.error.targetRestartRequired" {
                    fail("\(name): same target did not receive restart guidance")
                }
                fixture.targetLifetimeChanged()
                if fixture.currentStatus.requiresTargetRestart { fail("\(name): new target did not restore trust") }
            }
            var readDone: Bool?
            fixture.send("core.save.list", operation: "list", requiresTrustedTarget: false,
                completion: { readDone = $0 })
            if !waitUntil(waitBudget, { readDone != nil }) || readDone != true {
                fail("\(name): new worker could not deliver a confirmed receipt")
            }
        }
    }

    let incompleteReceipts = vectors["invalid"] as! [String: [String: Any]]
    for (name, receipt) in incompleteReceipts {
        try checkUnconfirmedReceipt(name, receipt, recover: name == "missing status")
    }
    try checkUnconfirmedReceipt("unconfirmed disk write", ["ok": true], requiresTrustedTarget: false, recover: true)
    print("backend_reply_callbacks_ok")
}

@MainActor
private func checkSessionRecovery(args: [String]) throws {
    // The disposable App's helper is this same native harness. Accept only the
    // packaged manifest and module arguments, never Python flags or a script.
    if args.count == 4 && args[2] == "--game" && args[3] == "test" {
        let manifest = URL(fileURLWithPath: args[1])
        guard try String(contentsOf: manifest, encoding: .utf8) == "owned" else { fail("wrong manifest") }
        while let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let reply: [String: Any] = ["type": "result", "id": request["id"]!, "protocolVersion": 6,
                "moduleProtocolVersion": 5, "gameID": "test", "ok": true, "result": ["native": true]]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: reply) + Data([10]))
        }
        return
    }
    if args.count != 2 { fail("expected worker path") }
    let worker = args[1]
    let descriptor = GameModuleDescriptor(id: "test", expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5)
    let backendProcess = BackendProcess(
        executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
        argumentsPrefix: ["-u"],
        maxStdoutBufferBytes: 1_048_576,
        forceKillDelay: 0.10
    )
    let session = TrainerBackendSession(client: BackendClient(process: backendProcess, maxQueueDepth: 1))
    var states: [TrainerBackendStatus] = []
    var payloadCommands: [String] = []
    var hostLogs: [String] = []
    var backendLogs: [String] = []
    var expectingActionReceipt = false
    var actionReceiptApplied = false
    var errorBeforeActionReceipt = false
    var admittedDuringReply = false
    var duringReplyStarted = false
    var duringReplyDone: Bool?

    session.observeStatus { _, state in
        states.append(state)
        if expectingActionReceipt, !state.busy, !actionReceiptApplied, !admittedDuringReply {
            admittedDuringReply = true
            session.send("queued-during-unknown-status", operation: "must-not-run",
                coalesceKey: "unknown-queue", started: { duringReplyStarted = true },
                    completion: { duringReplyDone = $0 })
        }
        if expectingActionReceipt, state.errorCode == "outcome_unknown", !actionReceiptApplied {
            errorBeforeActionReceipt = true
        }
    }
    try session.start(
        descriptor: descriptor,
        backendScriptURL: URL(fileURLWithPath: worker),
        applyPayload: { payload in
            if let command = payload["command"] as? String { payloadCommands.append(command) }
            if let receipt = payload["lastAction"] as? [String: Any], receipt["outcome"] as? String == "outcome_unknown" {
                actionReceiptApplied = true
            }
        },
        resetGameState: {},
        log: { hostLogs.append($0) },
        backendLog: { backendLogs.append($0) }
    )
    if !session.currentStatus.backendAvailable { fail("backend not available after start") }

    // Keep an unrelated script worker running. Neither a missing packaged helper
    // nor a missing manifest may redirect a selected module to that worker.
    do {
        let contents = URL(fileURLWithPath: worker).deletingLastPathComponent().appendingPathComponent("测试 App/Contents")
        let helper = contents.appendingPathComponent("Helpers/test-worker")
        let manifest = contents.appendingPathComponent("Resources/Modules/test/module.json")
        let native = GameModuleDescriptor(id: "test", expectedHostProtocolVersion: 6,
                                          expectedModuleProtocolVersion: 5, swiftWorker: true)
        let fm = FileManager.default
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let selected = TrainerBackendSession(bundledFor: native, contentsURL: contents)
        func startSelected() throws {
            try selected.start(descriptor: native, backendScriptURL: URL(fileURLWithPath: worker),
                               applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        }
        for missing in [helper, manifest] {
            do {
                try startSelected()
                fail("missing worker component fell back to script")
            } catch {
                guard selected.currentStatus.isStartFailure, !selected.isStarted,
                      error.localizedDescription.contains(missing.path) else { fail("bad startup diagnostic: \(error)") }
            }
            if missing == helper {
                try fm.copyItem(at: URL(fileURLWithPath: args[0]), to: helper)
            } else {
                try "owned".write(to: manifest, atomically: true, encoding: .utf8)
            }
        }
        // Neither a packaged module without a Swift binding nor an injected client without
        // its explicit entrypoint may discover another worker.
        let unbound = TrainerBackendSession(bundledFor: descriptor, contentsURL: contents)
        let injected = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: helper)))
        for (candidate, entry) in [(unbound, Optional(URL(fileURLWithPath: worker))), (injected, nil)] {
            do {
                try candidate.start(descriptor: descriptor, backendScriptURL: entry, applyPayload: { _ in },
                                    resetGameState: {}, log: { _ in })
                fail("unconfigured session unexpectedly selected a worker")
            } catch {
                guard candidate.currentStatus.isStartFailure, !candidate.isStarted else {
                    fail("unconfigured session did not publish startup failure")
                }
            }
        }
        try startSelected()
        for attempt in 0...1 {
            if attempt == 1 {
                selected.restart()
                guard waitUntil(waitBudget, { selected.currentStatus.notice == "host.backend.notice.restarted" }) else {
                    fail("native restart did not settle")
                }
            }
            var nativeReply: Bool?
            selected.send("hello", operation: "hello", reply: { nativeReply = $0.result?["native"] as? Bool })
            guard waitUntil(waitBudget, { nativeReply == true }), session.isRunning else { fail("wrong worker selected") }
        }
        selected.stop()
        guard waitUntil(waitBudget, { !selected.isStarted }) else { fail("helper did not exit") }

        // A manual recovery scheduled without a live worker can be cancelled
        // before the actor first runs it. No old task may launch another process.
        let stoppedGeneration = selected.lifecycleID
        selected.restart()
        if !selected.currentStatus.busy { fail("manual recovery was never scheduled") }
        selected.stop()
        _ = waitUntil(0.15) { selected.isStarted }
        if selected.isStarted || selected.lifecycleID != stoppedGeneration {
            fail("cancelled recovery resurrected a stopped process")
        }
    }

    func waitForRecovery(after stateIndex: Int, notice: String) {
        var sawUnavailable = false
        let ok = waitUntil(waitBudget) {
            if states.dropFirst(stateIndex).contains(where: { !$0.backendAvailable }) { sawUnavailable = true }
            return sawUnavailable && session.currentStatus.backendAvailable && session.currentStatus.notice.contains(notice) && !session.currentStatus.busy
        }
        if !ok { fail("recovery did not complete: \(notice) status=\(session.currentStatus)") }
    }

    // A local write may reach disk before its worker exits without a receipt.
    // A sibling's in-flight read stays owned by the sibling across recovery.
    do {
        let scratch = URL(fileURLWithPath: worker).deletingLastPathComponent()
        let sibling = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
            argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
        let siblingDescriptor = GameModuleDescriptor(id: "sibling", expectedHostProtocolVersion: 6,
                                                    expectedModuleProtocolVersion: 5)
        var siblingResets = 0
        try sibling.start(descriptor: siblingDescriptor, backendScriptURL: URL(fileURLWithPath: worker),
                          applyPayload: { _ in }, resetGameState: { siblingResets += 1 }, log: { _ in })
        let siblingGeneration = sibling.lifecycleID
        var siblingUnavailable = false
        sibling.observeStatus { _, state in
            if !state.backendAvailable { siblingUnavailable = true }
        }
        var siblingReplies: [String] = []
        var siblingCompletions: [Bool] = []
        sibling.send("held-sibling-read", operation: "read sibling save", timeout: requestTimeout + waitBudget,
                     requiresTrustedTarget: false,
                     reply: { siblingReplies.append($0.gameID) },
                     completion: { siblingCompletions.append($0) })
        let reading = scratch.appendingPathComponent("sibling-reading")
        if !waitUntil(waitBudget, { FileManager.default.fileExists(atPath: reading.path) }) {
            fail("sibling worker did not start its read")
        }

        let startIndex = states.count
        let generation = session.lifecycleID
        var writeFailures: [BackendFailure] = []
        var writeCompletions: [Bool] = []
        session.send("commit-before-exit", operation: "save offline", timeout: requestTimeout,
                     requiresTrustedTarget: false,
                     failed: { writeFailures.append($0) }, completion: { writeCompletions.append($0) })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if session.lifecycleID == generation || session.currentStatus.requiresTargetRestart
            || writeCompletions != [false] || writeFailures.map(\.outcomeUnknown) != [true] {
            fail("offline write loss did not preserve its own uncertain result")
        }
        if !sibling.currentStatus.busy || !siblingReplies.isEmpty || !siblingCompletions.isEmpty {
            fail("recovering a worker prematurely settled its sibling's held read")
        }
        try Data().write(to: scratch.appendingPathComponent("release-sibling"), options: .atomic)
        if !waitUntil(waitBudget, { !siblingCompletions.isEmpty }) || siblingReplies != ["sibling"]
            || siblingCompletions != [true] || sibling.lifecycleID != siblingGeneration
            || siblingUnavailable || siblingResets != 0 {
            fail("a sibling worker exit disturbed the surviving worker or its reply")
        }
        sibling.stop()
        if !waitUntil(waitBudget, { !sibling.isStarted }) { fail("sibling worker did not stop") }
    }

    // A hard child crash is recovered globally without any module-specific restart code.
    // Per-request start is execution evidence, not acceptance/queueing evidence.
    do {
        var events: [String] = []
        session.send("slow", operation: "slow", timeout: requestTimeout,
                     started: { events.append("start-slow") },
                     completion: { _ in events.append("finish-slow") })
        session.send("queued", operation: "queued", timeout: requestTimeout,
                     started: { events.append("start-queued") },
                     completion: { _ in events.append("finish-queued") })
        if events != ["start-slow"] { fail("queued request was reported started before execution: \(events)") }
        var rejectedStarted = false
        var rejectedCompletion: Bool? = nil
        session.send("overflow", operation: "overflow", timeout: requestTimeout,
                     started: { rejectedStarted = true }, completion: { rejectedCompletion = $0 })
        if rejectedStarted || rejectedCompletion != false { fail("queue-full request started or retained its completion") }
        if !session.currentStatus.busy || session.currentStatus.errorCode != "backend_queue_full" {
            fail("queue-full rejection hid the active request: \(session.currentStatus)")
        }
        if !waitUntil(waitBudget, { events.count == 4 }) { fail("request start/completion callbacks did not settle") }
        if events != ["start-slow", "finish-slow", "start-queued", "finish-queued"] {
            fail("request start/completion callbacks changed FIFO order: \(events)")
        }
    }

    do {
        let startIndex = states.count
        let workerGeneration = session.lifecycleID
        var crashCompletion: Bool? = nil
        session.send("crash", operation: "crash", timeout: requestTimeout, completion: { crashCompletion = $0 })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if crashCompletion != false { fail("crash request completion must fail") }
        if session.currentStatus.errorCode != "outcome_unknown" {
            fail("worker recovery erased the unknown in-flight action result: \(session.currentStatus)")
        }
        if !session.currentStatus.requiresTargetRestart { fail("crashed in-flight action did not constrain its target") }
        if session.lifecycleID == workerGeneration { fail("recovery reused the departed worker generation") }
        var rejected: Bool? = nil
        var rejectedStarted = false
        var rejectedFailure: BackendFailure?
        session.send("rejected-after-crash", operation: "unsafe", started: { rejectedStarted = true },
                     failed: { rejectedFailure = $0 }, completion: { rejected = $0 })
        if rejected != false || rejectedStarted { fail("same-target work crossed the unknown outcome gate") }
        if rejectedFailure?.presentation != "host.backend.error.targetRestartRequired"
            || rejectedFailure?.outcomeUnknown != false {
            fail("gate refusal did not direct a game restart for unsent work: \(String(describing: rejectedFailure))")
        }
        if hostLogs.contains(where: { $0.contains("Backend exited status=") }) {
            fail("backend termination evidence leaked into the Host stream")
        }
        if !backendLogs.contains(where: { $0.contains("Backend exited status=7") }) {
            fail("backend termination evidence did not reach the Backend stream")
        }
        var ping: Bool? = nil
        session.send("ping-after-crash", operation: "ping", timeout: requestTimeout,
                     requiresTrustedTarget: false, completion: { ping = $0 })
        if !waitUntil(waitBudget, { ping != nil }) || ping != true { fail("recovered backend cannot accept request") }
        if session.currentStatus.errorCode != "outcome_unknown" { fail("safe request hid the unresolved action") }
        session.targetLifetimeChanged()
        if session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil {
            fail("definitive new target lifetime did not release its predecessor's gate")
        }
    }

    // A timeout is outcome-unknown: stop/recover the worker but never replay the request.
    do {
        let startIndex = states.count
        var hangCompletion: Bool? = nil
        var hangFailure: BackendFailure?
        session.send("hang", operation: "hang", timeout: 0.15, failed: { hangFailure = $0 }, completion: { hangCompletion = $0 })
        var queuedStarted = false
        var queuedCompletion: Bool? = nil
        var queuedFailure: BackendFailure?
        session.send("cancelled-on-timeout", operation: "cancelled", timeout: requestTimeout,
                     started: { queuedStarted = true }, failed: { queuedFailure = $0 }, completion: { queuedCompletion = $0 })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if hangCompletion != false { fail("timeout request completion must fail") }
        if queuedStarted || queuedCompletion != false { fail("terminal cancellation started or retained a queued request") }
        if hangFailure?.outcomeUnknown != true || queuedFailure?.outcomeUnknown != false {
            fail("active unknown action and unsent queued work lost their separate outcomes")
        }
        var ping: Bool? = nil
        session.send("ping-after-timeout", operation: "ping", timeout: requestTimeout,
                     requiresTrustedTarget: false, completion: { ping = $0 })
        if !waitUntil(waitBudget, { ping != nil }) || ping != true { fail("timeout recovery backend cannot accept request") }
        if session.currentStatus.errorCode != "outcome_unknown" || !session.currentStatus.requiresTargetRestart {
            fail("timeout recovery lost the unknown action or its target constraint")
        }
    }

    // Explicit restart works while the worker is already running; no focus/UI round trip is required by the runtime layer.
    do {
        let startIndex = states.count
        session.restart()
        waitForRecovery(after: startIndex, notice: "host.backend.notice.restarted")
        if !session.currentStatus.requiresTargetRestart { fail("manual worker restart released target trust") }
        session.targetLifetimeChanged()
        var ping: Bool? = nil
        session.send("ping-after-manual", operation: "ping", timeout: requestTimeout, completion: { ping = $0 })
        if !waitUntil(waitBudget, { ping != nil }) || ping != true { fail("manual restart backend cannot accept request") }
    }

    // A read-only Save Manager request may have an unknown reply without creating
    // a sticky game-target mutation gate. The next read and offline-intent action
    // remain available because this command never crossed the game boundary.
    do {
        session.targetLifetimeChanged()
        var readDone: Bool? = nil
        var readReply: BackendReply?
        session.send("read-only-unknown", operation: "save inventory", requiresTrustedTarget: false,
                     reply: { readReply = $0 }, completion: { readDone = $0 })
        if !waitUntil(waitBudget, { readDone != nil }) || readDone != false
            || readReply?.failure?.outcomeUnknown != true {
            fail("read-only listing did not preserve its individual unknown receipt")
        }
        if session.currentStatus.requiresTargetRestart {
            fail("read-only listing created a game-target mutation gate")
        }
        var nextRead: Bool? = nil
        session.send("ping-after-read-only-unknown", operation: "save inventory", requiresTrustedTarget: false,
                     completion: { nextRead = $0 })
        if !waitUntil(waitBudget, { nextRead != nil }) || nextRead != true
            || session.currentStatus.errorCode == "outcome_unknown" {
            fail("a successful read remained blocked by a prior read-only unknown result")
        }
        var offlineIntent: Bool? = nil
        session.send("offline-intent-after-read-only-unknown", operation: "desired settings",
                     requiresTrustedTarget: false, completion: { offlineIntent = $0 })
        if !waitUntil(waitBudget, { offlineIntent != nil }) || offlineIntent != true {
            fail("a read-only unknown result blocked a subsequent offline-intent mutation")
        }
    }

    // A trustworthy action receipt precedes exit; recovery retains its success.
    do {
        let startIndex = states.count
        var receipt: Bool? = nil
        session.send("receipt-then-exit", operation: "receipt", completion: { receipt = $0 })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if receipt != true || session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil {
            fail("a confirmed action was reclassified by the later worker exit")
        }
        var encodeFailure: BackendFailure?
        var encodeCompletion: Bool?
        session.send("invalid-before-write", params: ["value": Double.nan], operation: "invalid",
            failed: { encodeFailure = $0 }, completion: { encodeCompletion = $0 })
        if !waitUntil(waitBudget, { encodeCompletion != nil }) || encodeCompletion != false
            || encodeFailure?.outcomeUnknown != false || session.currentStatus.requiresTargetRestart {
            fail("a pre-write encoding rejection became an unknown target action")
        }
    }

    // A valid module unknown-outcome reply constrains its target and cancels
    // unsent work while keeping the healthy worker available for safe disk work.
    do {
        let workerGeneration = session.lifecycleID
        var unknownDone: Bool?
        var queuedDone: Bool?
        var queuedStarted = false
        actionReceiptApplied = false
        errorBeforeActionReceipt = false
        admittedDuringReply = false
        duringReplyStarted = false
        duringReplyDone = nil
        expectingActionReceipt = true
        session.send("unknown-reply", operation: "unknown", completion: { unknownDone = $0 })
        session.send("queued-after-unknown", operation: "must-not-run", coalesceKey: "unknown-queue",
            started: { queuedStarted = true }, completion: { queuedDone = $0 })
        if !waitUntil(waitBudget, { unknownDone != nil && queuedDone != nil }) {
            fail("unknown reply and its cancelled queue did not settle")
        }
        expectingActionReceipt = false
        if errorBeforeActionReceipt || !actionReceiptApplied {
            fail("unknown error was presented before its trustworthy action receipt")
        }
        if unknownDone != false || queuedDone != false || queuedStarted || !session.currentStatus.requiresTargetRestart {
            fail("a nonterminal module unknown-outcome reply let queued runtime work execute")
        }
        if !admittedDuringReply || duringReplyStarted || duringReplyDone != false {
            fail("work admitted by the first reply status escaped unknown-outcome cancellation")
        }
        let tainted = session.currentStatus
        if tainted.admissionIssue(for: ReferenceFixtureCommand.setEnabled, connected: false) != nil
            || tainted.admissionIssue(for: ReferenceFixtureCommand.setEnabled, connected: true)?.key
                != "host.backend.admission.targetRestartRequired"
            || tainted.admissionIssue(for: ReferenceFixtureCommand.diagnostics, connected: true) != nil {
            fail("admission disagreed with what an unknown outcome lets the session send")
        }
        var offlineDone: Bool?
        session.send(
            ReferenceFixtureCommand.setEnabled,
            connected: false,
            params: ["value": true],
            operation: "offline intent",
            completion: { offlineDone = $0 }
        )
        if !waitUntil(waitBudget, { offlineDone != nil }) || offlineDone != true || !session.currentStatus.requiresTargetRestart {
            fail("a detached durable edit was blocked or cleared target uncertainty")
        }
        if session.lifecycleID != workerGeneration || !session.currentStatus.backendAvailable {
            fail("a valid module unknown-outcome reply replaced its healthy worker")
        }
        var connectedDone: Bool?
        var connectedStarted = false
        session.send(
            ReferenceFixtureCommand.setEnabled,
            connected: true,
            params: ["value": false],
            operation: "connected intent",
            started: { connectedStarted = true },
            completion: { connectedDone = $0 }
        )
        if connectedDone != false || connectedStarted { fail("connected desired edit bypassed target uncertainty") }
        session.invalidateTargetObservation()
        if !session.currentStatus.requiresTargetRestart { fail("target absence released unknown runtime trust") }
        session.targetLifetimeChanged()
        if session.currentStatus.requiresTargetRestart { fail("a kernel-path target replacement after absence did not restore trust") }
    }

    // Trusted work admitted before a target change never reaches the old worker
    // from the queue. Target-independent work still completes across that boundary.
    do {
        var activeDone: Bool?
        var queuedDone: Bool?
        var queuedFailure: BackendFailure?
        var queuedStarted = false
        session.send("slow", operation: "old target", completion: { activeDone = $0 })
        session.send("stale-queued-target", operation: "stale target",
            started: { queuedStarted = true }, failed: { queuedFailure = $0 }, completion: { queuedDone = $0 })
        session.targetLifetimeChanged()
        if !waitUntil(waitBudget, { activeDone != nil && queuedDone != nil })
            || activeDone != true || queuedDone != false || queuedStarted
            || queuedFailure?.code != "backend_cancelled" || queuedFailure?.outcomeUnknown != false {
            fail("old target work was not cancelled before dispatch")
        }
        activeDone = nil
        queuedDone = nil
        session.send("slow", operation: "old target", completion: { activeDone = $0 })
        session.send("independent-across-target", operation: "settings", requiresTrustedTarget: false,
            completion: { queuedDone = $0 })
        session.targetLifetimeChanged()
        if !waitUntil(waitBudget, { activeDone != nil && queuedDone != nil })
            || activeDone != true || queuedDone != true {
            fail("target change cancelled independent settings work")
        }
    }

    // An already dispatched old-lifetime unknown result remains a receipt, while
    // it cannot constrain or keep reasserting an error on the replacement target.
    do {
        var oldDone: Bool?
        var oldReceipt: BackendReply?
        var freshDone: Bool?
        session.send("unknown-reply", operation: "old action", reply: { oldReceipt = $0 }, completion: { oldDone = $0 })
        session.targetLifetimeChanged()
        session.send("fresh-target-ping", operation: "new target", completion: { freshDone = $0 })
        if !waitUntil(waitBudget, { oldDone != nil }) || oldDone != false
            || oldReceipt?.failure?.outcomeUnknown != true || session.currentStatus.requiresTargetRestart {
            fail("old target result was lost or constrained the replacement")
        }
        if !waitUntil(waitBudget, { freshDone != nil }) || freshDone != true
            || session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil {
            fail("old target uncertainty leaked into a successful new target request")
        }
    }

    // Quit freezes recovery before finalization without cancelling an existing
    // write or dropping its completion. Subsequent restart requests are inert.
    do {
        var writeFinished: Bool? = nil
        session.send("slow-before-quit", operation: "write", completion: { writeFinished = $0 })
        session.beginTermination()
        let generation = session.lifecycleID
        session.restart()
        if !waitUntil(waitBudget, { writeFinished != nil }) || writeFinished != true {
            fail("quit freeze dropped the in-flight result")
        }
        if session.lifecycleID != generation { fail("quit freeze allowed a worker restart") }
    }

    // Durable intent belongs to the Host that owns the target. The command
    // contract, not the call site, stops a second Host's offline edit before the
    // worker, and admission reports the same reason.
    do {
        let nonOwner = TrainerBackendSession(
            client: BackendClient(process: BackendProcess(
                executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
                argumentsPrefix: ["-u"], forceKillDelay: 0.10)),
            acquireTargetOwnership: { .occupied(ownerPID: nil) })
        try nonOwner.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: worker), applyPayload: { _ in },
            resetGameState: {}, log: { _ in })
        let status = nonOwner.currentStatus
        if status.targetOwnershipIssue?.key != "host.liveSession.occupied"
            || status.admissionIssue(for: ReferenceFixtureCommand.setEnabled, connected: false) != status.targetOwnershipIssue
            || status.admissionIssue(for: ReferenceFixtureCommand.diagnostics, connected: false) != nil {
            fail("a second Host was offered durable intent or refused a local read")
        }
        var nonOwnerDone: Bool?
        nonOwner.send(ReferenceFixtureCommand.setEnabled, connected: false, params: ["value": true],
            operation: "second Host intent", completion: { nonOwnerDone = $0 })
        if nonOwnerDone != false { fail("a second Host sent a durable intent") }
        nonOwner.stop()
    }

    // An exit already scheduled for recovery cannot resurrect a terminating context.
    let quitting = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!), argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
    quitting.observeStatus { _, state in
        if !state.backendAvailable && state.busy { quitting.beginTermination() }
    }
    try quitting.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: worker), applyPayload: { _ in },
        resetGameState: {}, log: { _ in })
    quitting.send("quit-crash", operation: "quit-crash")
    if !waitUntil(waitBudget, { !quitting.isStarted && !quitting.currentStatus.busy }) { fail("quit recovery did not settle") }
    let quitGeneration = quitting.lifecycleID
    quitting.restart()
    _ = waitUntil(0.5) { quitting.isStarted }
    if quitting.isStarted || quitting.lifecycleID != quitGeneration { fail("queued recovery restarted a terminating worker") }

    session.stop()
    _ = waitUntil(2.0) { !session.isStarted }

    // Sending after the worker is already unavailable has no termination event
    // left to own a recovery transition. It must settle as a terminal unavailable
    // failure instead of latching the Host in a recovering/busy presentation.
    do {
        var unavailableCompletion: Bool? = nil
        session.send(
            "ping-after-stop",
            operation: "ping",
            timeout: 1.0,
            completion: { unavailableCompletion = $0 }
        )
        if !waitUntil(1.0, { unavailableCompletion != nil }) || unavailableCompletion != false {
            fail("unavailable send must fail exactly once")
        }
        let unavailable = session.currentStatus
        if unavailable.backendAvailable { fail("stopped backend reported available after terminal send") }
        if unavailable.busy { fail("unavailable send latched busy without a recovery owner") }
        if unavailable.errorCode != "backend_unavailable" {
            fail("unavailable send lost stable error code: \(String(describing: unavailable.errorCode))")
        }
        if unavailable.error != "host.backend.error.unavailable" {
            fail("unavailable send lost Host presentation key: \(unavailable.error)")
        }
        if !unavailable.operation.key.isEmpty {
            fail("unavailable send retained a recovery operation: \(unavailable.operation.key)")
        }
        if unavailable.notice == "host.backend.notice.recovering" {
            fail("unavailable send advertised recovery with no scheduled transition")
        }
    }

    print("backend_session_recovery_ok")
}

private func checkRequestInteraction() {
    typealias Interaction = TrainerRequestInteraction
    guard Interaction.barrier.blocksFollowingAction,
          !Interaction.queuedEdit.blocksFollowingAction,
          !Interaction.observation.blocksFollowingAction else { fail("request reservation policy changed") }

    for active: Interaction in [.queuedEdit, .observation] {
        guard Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: active),
              !Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: active, waitingForObservation: true),
              !Interaction.permitsFollowingAction(busy: true, blockingRequests: 1, active: active)
        else { fail("a permitted follower bypassed its dependency or a queued barrier: \(active)") }
    }
    guard Interaction.permitsFollowingAction(busy: false, blockingRequests: 0, active: nil),
          !Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: nil),
          !Interaction.permitsFollowingAction(busy: false, blockingRequests: 0, active: nil, waitingForObservation: true),
          !Interaction.permitsFollowingAction(busy: false, blockingRequests: 1, active: nil),
          !Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: .barrier)
    else { fail("idle, pending, unclassified busy or barrier admission changed") }
    print("backend_request_interaction_ok")
}

@main
struct BackendHostLifecycle {
    @MainActor
    static func main() throws {
        let command = CommandLine.arguments
        // The session test installs a copy as a disposable native Worker.
        if command.count == 4 && command[2] == "--game" && command[3] == "test" {
            try checkSessionRecovery(args: command)
            return
        }
        precondition(command.count >= 2, "expected a Host lifecycle case")
        let args = [command[0]] + command.dropFirst(2)
        switch command[1] {
        case "ownership":
            let acquired = try TrainerTargetOwnership.acquire(
                directory: URL(fileURLWithPath: args[1]), processName: "Fixture", bundleIdentifier: args[2])
            switch acquired {
            case .occupied(let pid):
                print("occupied:\(pid ?? -1)")
            case .acquired(let lease):
                print("acquired")
                fflush(stdout)
                if args.count == 4 { withExtendedLifetime(lease) { _ = readLine() } }
            }
        case "client":
            try checkClientReliability(args: args)
        case "reply":
            try checkReplyCallbacks(args: args)
        case "interaction":
            checkRequestInteraction()
        case "session":
            try checkSessionRecovery(args: args)
        case "pipe":
            try checkPipeLifetime(python: args[1], worker: args[2])
        case "stdout":
            try checkStdoutOrdering(python: args[1], worker: args[2])
        case "stderr":
            try checkStderrBackpressure(args: args)
        case "large":
            try checkLargeMessageLifecycle(args: args)
        default:
            fail("unknown Host lifecycle case")
        }
    }
}
