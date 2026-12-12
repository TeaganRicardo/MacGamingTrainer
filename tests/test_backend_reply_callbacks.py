import shutil
import subprocess
import tempfile
import textwrap
from pathlib import Path
from swift_test_compiler import compile_swift_test, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required for backend reply callback test")

worker = r'''
import argparse, json, sys
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
previous_reply = None
for raw in sys.stdin:
    req=json.loads(raw)
    command=req['command']
    envelope = {
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,
    }
    if 'receipt' in req['params']:
        print(json.dumps({**envelope, **req['params']['receipt']}), flush=True)
        continue
    if command == 'fail':
        previous_reply = {
            **envelope, 'ok':False,
            'error': {
                'code':'fixture_failure',
                'presentation':'Visible failure',
                'diagnostic':'developer detail',
                'recoveryPath':'/tmp/recovery-copy',
                'arguments':['first argument', 'second argument'],
                'outcomeUnknown':False,
                'terminal':False,
            },
            'state':{'observed':True},
        }
        print(json.dumps(previous_reply), flush=True)
        continue
    if command == 'status' and previous_reply is not None:
        print(json.dumps(previous_reply), flush=True)
    result = {'snapshots':[{'id':'snap-1'}]} if command == 'core.save.list' else {'connected':True}
    print(json.dumps({**envelope, 'ok':True, 'result':result, 'targetScope': {'kind': 'observation'}}), flush=True)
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

// A fresh Python worker may spend meaningful time starting under load. These
// waits observe callback ordering, not startup latency, so keep startup noise
// outside the assertion budget.
let waitBudget: TimeInterval = 4.0

@main
struct Main {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count != 3 { fail("expected python + worker") }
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
            "core.save.list",
            operation: "list",
            reply: { reply in
                snapshots = (reply.result?["snapshots"] as? [[String: Any]])?.count ?? 0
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
            "fail",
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
        if applied.last?["profile"] as? String != "stored" || session.acceptsCurrentReply(independent) {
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
            let fixtureProcess = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), forceKillDelay: 0.10)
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

        let failureFields: [String: Any] = ["code": "fixture_failure", "presentation": "Visible failure"]
        let incompleteReceipts: [(String, [String: Any])] = [
            ("missing status", ["result": [:]]),
            ("missing result", ["ok": true]),
            ("numeric status", ["ok": 1, "result": [:]]),
            ("missing error", ["ok": false]),
            ("scalar result", ["ok": true, "result": "saved"]),
            ("scalar error", ["ok": false, "error": "failed"]),
            ("missing error code", ["ok": false, "error": ["presentation": "Visible failure"]]),
            ("wrong error presentation type", ["ok": false, "error": ["code": "fixture_failure", "presentation": 1]]),
            ("wrong error argument type", ["ok": false, "error": failureFields.merging(["arguments": [1]]) { _, new in new }]),
            ("wrong error outcome type", ["ok": false, "error": failureFields.merging(["outcomeUnknown": 0]) { _, new in new }]),
            ("wrong terminal flag type", ["ok": false, "error": failureFields.merging(["terminal": 0]) { _, new in new }]),
            ("wrong state type", ["ok": false, "error": failureFields, "state": [1, 2]]),
            ("extra error on success", ["ok": true, "result": [:], "error": failureFields]),
            ("extra result on failure", ["ok": false, "error": failureFields, "result": [:]]),
            ("contradictory outcome flag", ["ok": false, "error": ["code": "outcome_unknown",
                "presentation": "Unknown outcome", "outcomeUnknown": false]]),
        ]
        for (name, receipt) in incompleteReceipts {
            try checkUnconfirmedReceipt(name, receipt, recover: name == "missing status")
        }
        try checkUnconfirmedReceipt("unconfirmed disk write", ["ok": true], requiresTrustedTarget: false, recover: true)
        print("backend_reply_callbacks_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-reply-callbacks-") as td:
    td = Path(td)
    worker_path = td / "worker.py"
    main_path = td / "main.swift"
    binary = td / "reply_test"
    worker_path.write_text(textwrap.dedent(worker), encoding="utf-8")
    main_path.write_text(textwrap.dedent(harness), encoding="utf-8")
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files and a stub for GameModuleDescriptor.
    compile_swift_test(
        modules=[portable_runtime_core_module(ROOT)],
        harness_sources=[main_path], output=binary, swiftc=SWIFTC, cwd=ROOT,
    )
    proc = subprocess.run([str(binary), PYTHON, str(worker_path)], cwd=ROOT, text=True, capture_output=True, timeout=10)
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    print(proc.stdout.strip())
