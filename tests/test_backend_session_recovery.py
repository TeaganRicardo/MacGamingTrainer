import os
import shutil
import subprocess
import tempfile
import textwrap
from pathlib import Path
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which('swiftc')
PYTHON = shutil.which('python3')
if not SWIFTC or not PYTHON:
    raise SystemExit('swiftc/python3 required for backend session recovery test')

worker = r'''
import argparse, json, os, sys, time
from pathlib import Path
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
log_path=Path(os.environ['MGT_DEV8_WORKER_LOG'])
scratch=log_path.parent

def record(command):
    with log_path.open('a', encoding='utf-8') as f:
        f.write(command + '\n')
        f.flush()

for raw in sys.stdin:
    req=json.loads(raw)
    command=req.get('command','')
    record(command)
    if command == 'held-sibling-read':
        (scratch / 'sibling-reading').touch()
        deadline = time.monotonic() + 10
        while not (scratch / 'release-sibling').exists():
            if time.monotonic() >= deadline:
                sys.exit('sibling read was not released')
            time.sleep(0.01)
    if command == 'commit-before-exit':
        with (scratch / 'synthetic-save').open('ab') as save:
            save.write(b'committed\n')
        sys.exit(7)
    if command in {'crash', 'quit-crash'}:
        sys.exit(7)
    if command == 'hang':
        time.sleep(5)
        continue
    if command == 'slow':
        time.sleep(0.20)
    if command in {'unknown-reply', 'read-only-unknown'}:
        print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6,
            'moduleProtocolVersion':5, 'gameID':args.game, 'ok':False,
            'error':{'code':'outcome_unknown', 'presentation':'host.backend.error.outcomeUnknown'},
            'state':{'lastAction':{'requestId':req['id'], 'command':command, 'outcome':'outcome_unknown'}}}), flush=True)
        continue
    print(json.dumps({
        'type':'result', 'id':req.get('id',''), 'protocolVersion':6,
        'moduleProtocolVersion':5, 'gameID':args.game, 'ok':True,
        'result':{'command':command}
    }), flush=True)
    if command == 'receipt-then-exit':
        sys.exit(7)
'''

harness = r'''
import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

// Normal requests must tolerate worker cold-start variance. The 0.15s hung-
// worker request below is the timeout behavior under test and remains short.
let requestTimeout: TimeInterval = 6.0
let waitBudget: TimeInterval = 4.0

'''

journey = r'''
let args = CommandLine.arguments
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
    if hostLogs.contains(where: { $0.contains("后端退出 status=") }) {
        fail("backend termination evidence leaked into the Host stream")
    }
    if !backendLogs.contains(where: { $0.contains("后端退出 status=7") }) {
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
            forceKillDelay: 0.10)),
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
    executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!), forceKillDelay: 0.10)))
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
'''

with tempfile.TemporaryDirectory(prefix='mgt-session-recovery-') as td:
    td = Path(td)
    worker_path = td / 'fake_backend.py'
    main_path = td / 'main.swift'
    binary = td / 'session_test'
    command_log = td / 'commands.log'
    worker_path.write_text(textwrap.dedent(worker), encoding='utf-8')
    main_path.write_text(harness + main_actor_entrypoint(journey), encoding='utf-8')
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files and a stub for GameModuleDescriptor.
    compile_swift_test(
        modules=[portable_runtime_core_module(ROOT)],
        harness_sources=[
            ROOT / 'ContractFixtures/reference_module/frontend/Generated/ReferenceFixtureCommand.generated.swift',
            main_path,
        ], output=binary, swiftc=SWIFTC, cwd=ROOT,
    )
    env = os.environ.copy()
    env['MGT_DEV8_WORKER_LOG'] = str(command_log)
    env['MGT_DEV8_PYTHON'] = PYTHON
    proc = subprocess.run([str(binary), str(worker_path)], cwd=ROOT, text=True, capture_output=True, timeout=20, env=env)
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    commands = command_log.read_text(encoding='utf-8').splitlines()
    if commands.count('hang') != 1:
        raise AssertionError(f'outcome-unknown timeout request was replayed: {commands!r}')
    if (commands.count('held-sibling-read') != 1 or commands.count('commit-before-exit') != 1
            or (td / 'synthetic-save').read_bytes() != b'committed\n'):
        raise AssertionError(f'peer recovery duplicated a request or local write: {commands!r}')
    if commands.count('crash') != 1:
        raise AssertionError(f'crash request was replayed: {commands!r}')
    if 'ping-after-stop' in commands:
        raise AssertionError(f'unavailable request reached a stopped worker: {commands!r}')
    if 'rejected-after-crash' in commands:
        raise AssertionError(f'same-target request reached recovered worker: {commands!r}')
    if 'invalid-before-write' in commands:
        raise AssertionError(f'encoding rejection reached worker: {commands!r}')
    if any(command in commands for command in ('queued-after-unknown', 'queued-during-unknown-status', 'stale-queued-target')) or commands.count('unknown-reply') != 2:
        raise AssertionError(f'unknown reply replayed or released queued target work: {commands!r}')
    if commands.count('set_enabled') != 1:
        raise AssertionError(f'detached durable edit was blocked or its connected counterpart executed: {commands!r}')
    for required in ('ping-after-crash', 'ping-after-timeout', 'ping-after-manual', 'independent-across-target', 'fresh-target-ping'):
        if commands.count(required) != 1:
            raise AssertionError(f'missing/duplicate post-recovery request {required}: {commands!r}')
    print(proc.stdout.strip())
