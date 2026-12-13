"""Drive the real Reference worker on both platforms and both production Host pipes on macOS."""

import json
import os
from pathlib import Path
import shutil
import signal
import sys
import tempfile

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from portable_worker_fixture import launch_worker_fixture, worker_exchange
from reference_module_project import MODULE_ID, create_project, tool
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]

MGT_PLATFORM = "both"


# Exercise unusual receipts and abrupt exits without adding test commands to
# either module contract. Only the disposable fixture copies receive probes.
PYTHON_PROBES = r"""
_dispatch = ReferenceFixtureAdapter.dispatch
def dispatch(self, command, params, request_id):
    mode = params.get("probe")
    self.current_error = None
    if mode == "exit":
        import os
        os._exit(7)
    if mode == "hold":
        import time
        time.sleep(30)
    if mode == "echo":
        return {"echo": params["text"]}
    if mode == "unknown":
        _dispatch(self, command, params, request_id)
        self.current_error = ScopedReply({"gold": self.gold}, {"kind": "process", "pid": 42})
        raise AdapterError("outcome_unknown", "host.backend.error.outcomeUnknown")
    return _dispatch(self, command, params, request_id)

ReferenceFixtureAdapter.dispatch = dispatch
ReferenceFixtureAdapter.state_for_error = lambda self: getattr(self, "current_error", None)
"""

SWIFT_PROBES = r"""
        currentError = nil
        switch params["probe"] as? String {
        case "lease", "lose-mutation":
            let root = URL(fileURLWithPath: params["root"] as! String)
            let file = root.appendingPathComponent("owner.lock")
            lease = open(file.path, O_RDWR | O_CREAT, 0o600)
            precondition(lease >= 0 && flock(lease, LOCK_EX | LOCK_NB) == 0)
            closeMarker = root.appendingPathComponent("closed")
            let journal = RuntimeRecoveryJournal(path: root.appendingPathComponent("test-receipts.json"),
                                                 codec: JournalFormat.receipts(version: 4))
            let lifetime = ProcessLifetime(pid: 1234, identity: "stable")
            if params["probe"] as? String == "lose-mutation" {
                _ = try journal.begin(lifetime, method: command, requestID: requestID)
                kill(getpid(), SIGKILL)
                fatalError("unreachable")
            }
            let pending = try journal.describe(observing: lifetime)
            return WorkerReply(["pending": pending as Any])
        case "exit": exit(7)
        case "hold": sleep(30)
        case "echo": return WorkerReply(["echo": params["text"]!])
        case "unknown":
            _ = try dispatch(command, params: ["value": params["value"]!], requestID: requestID)
            currentError = WorkerReply(["gold": gold], target: ["kind": "process", "pid": 42])
            throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
        default: break
        }
"""

HOST = r'''
import Foundation

func wait(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(6)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(condition(), "missing Host callback")
}

final class Context {
    let worker: BackendProcess
    let entry: URL
    var messages: [[String: Any]] = []
    var status: Int32?

    init(_ path: String, _ entry: String, python: Bool) {
        worker = BackendProcess(executableURL: URL(fileURLWithPath: path),
                                argumentsPrefix: python ? ["-I", "-B", "-u"] : [])
        self.entry = URL(fileURLWithPath: entry)
    }

    func start() throws {
        status = nil
        try worker.start(scriptURL: entry, gameID: "reference_fixture",
            onMessage: { self.messages.append($0) }, onProtocolError: { fatalError($0) },
            onStderr: { _ in }, onTermination: { self.status = $0 })
    }

    func send(_ id: String, _ command: String, _ params: [String: Any] = [:]) {
        worker.send(["id": id, "command": command, "params": params]) { error in
            precondition(error == nil, "Host write failed")
        }
    }

    func stop() {
        worker.stop()
        wait { self.status != nil }
    }
}

@MainActor
func exercise(_ executable: String, _ entry: String, python: Bool) throws -> Data {
    let a = Context(executable, entry, python: python)
    let b = Context(executable, entry, python: python)
    try a.start()
    try b.start()
    let payload = String(repeating: "合法\n", count: 27000)
    a.send("1", "hello")
    a.send("2", "status")
    a.send("3", "set_gold", ["value": 5])
    a.send("4", "connect")
    a.send("5", "set_gold", ["value": 123])
    a.send("6", "set_gold", ["value": 456])
    a.send("5", "set_gold", ["value": 123])
    a.send("5", "set_gold", ["value": 321])
    a.send("7", "status")
    a.send("8", "set_enabled", ["value": true])
    a.send("9", "diagnostics")
    a.send("10", "fail")
    a.send("11", "set_gold", ["value": true])
    a.send("12", "status", ["probe": "echo", "text": payload])
    a.send("13", "disable_all")
    a.send("14", "set_gold", ["value": 72, "probe": "unknown"])
    a.send("15", "status")
    a.send("16", "disconnect")
    wait { a.messages.count == 18 }
    let m = a.messages
    func code(_ index: Int) -> String? { (m[index]["error"] as? [String: Any])?["code"] as? String }
    func result(_ index: Int) -> [String: Any] { m[index]["result"] as! [String: Any] }
    precondition(code(2) == "not_connected" && result(6)["gold"] as? Int == 123)
    precondition(code(7) == "duplicate_conflict" && result(8)["gold"] as? Int == 456)
    precondition(code(11) == "reference_failure" && code(12) == "invalid_value")
    precondition(result(13)["echo"] as? String == payload)
    precondition(code(15) == "outcome_unknown" && result(16)["gold"] as? Int == 72)
    precondition((m[15]["targetScope"] as? [String: Any])?["pid"] as? Int == 42)
    a.send("17", "status", ["probe": "exit"])
    wait { a.status != nil }
    precondition(a.status == 7)
    try a.start()
    a.send("18", "connect")
    wait { a.messages.count == 19 }
    precondition((a.messages.last?["result"] as? [String: Any])?["gold"] as? Int == 0)
    a.send("19", "status", ["probe": "hold"])
    a.send("20", "connect")
    b.send("21", "status")
    wait { b.messages.count == 1 }
    precondition((b.messages[0]["result"] as? [String: Any])?["connected"] as? Bool == false)
    a.stop()
    precondition(a.messages.count == 19)
    b.send("22", "connect")
    wait { b.messages.count == 2 }
    b.stop()

    // Now enter through the production session. An uncertain mutation retires
    // the already queued write, but status must still observe the first effect.
    let session = TrainerBackendSession(client: BackendClient(process: a.worker))
    let descriptor = GameModuleDescriptor(id: "reference_fixture",
        expectedHostProtocolVersion: m[0]["protocolVersion"] as! Int,
        expectedModuleProtocolVersion: m[0]["moduleProtocolVersion"] as! Int)
    try session.start(descriptor: descriptor, backendScriptURL: a.entry, applyPayload: { _ in },
                      resetGameState: {}, log: { _ in }, targetPresence: { (true, 42) })
    var outcomes: [Bool] = []
    var observed: Int?
    session.send("connect", operation: "connect", completion: { outcomes.append($0) })
    session.send("set_gold", params: ["probe": "unknown", "value": 77], operation: "first",
                 completion: { outcomes.append($0) })
    session.send("set_gold", params: ["value": 99], operation: "queued",
                 started: { fatalError("dispatched after uncertain write") }, completion: { outcomes.append($0) })
    session.send("status", operation: "observe", requiresTrustedTarget: false,
                 reply: { observed = $0.result?["gold"] as? Int }, completion: { outcomes.append($0) })
    wait { outcomes.count == 4 }
    precondition(outcomes == [true, false, false, true] && observed == 77)
    precondition(session.currentStatus.requiresTargetRestart)
    session.stop()
    wait { !session.isStarted }
    return try JSONSerialization.data(withJSONObject: a.messages + b.messages, options: .sortedKeys)
}

''' + main_actor_entrypoint(r'''
let args = CommandLine.arguments
if args.count == 7 {
    let old = Context(args[1], args[2], python: true)
    let new = Context(args[3], args[4], python: false)
    let reverse = args[5] == "swift"
    try exerciseSaves(reverse ? new : old, reverse ? old : new, directory: URL(fileURLWithPath: args[6]))
    return
}
let python = try exercise(args[1], args[2], python: true)
let swift = try exercise(args[3], args[4], python: false)
precondition(python == swift, "Reference replies diverged")
// A Python-authored profile survives a Swift edit, then the old worker reads
// that same file back without losing shortcut metadata or a Unicode name.
let original = Context(args[1], args[2], python: true)
let native = Context(args[3], args[4], python: false)
let name = "测试档案"
let chords: [String: Any] = ["_layoutVersion": 2, "toggleFeature": [
    "keyCode": 18, "modifiers": 6144, "keyLabel": "1"
]]
try original.start()
original.send("p1", "set_enabled", ["value": true])
original.send("p2", "save_profile", ["name": name, "shortcuts": chords])
wait { original.messages.count == 2 }
precondition(original.messages.last?["ok"] as? Bool == true)
original.stop()
try native.start()
native.send("s1", "load_profile", ["name": name])
native.send("s2", "disable_all")
native.send("s3", "save_profile", ["name": name])
native.send("s4", "diagnostics")
wait { native.messages.count == 4 }
let loaded = native.messages[0]["result"] as! [String: Any]
precondition(loaded["enabled"] as? Bool == true && loaded["shortcuts"] as? NSDictionary == chords as NSDictionary)
precondition(native.messages[2]["ok"] as? Bool == true)
let report = (native.messages[3]["result"] as! [String: Any])["diagnostics"] as! [String: Any]
let checks = report["checks"] as! [[String: Any]]
precondition(checks.last?["detailArguments"] as? [String] == ["1"])
native.stop()
try original.start()
original.send("p3", "load_profile", ["name": name])
original.send("p4", "delete_profile", ["name": name])
wait { original.messages.count == 4 }
let rollback = original.messages[2]["result"] as! [String: Any]
precondition(rollback["enabled"] as? Bool == false && rollback["shortcuts"] as? NSDictionary == chords as NSDictionary)
precondition(original.messages.last?["ok"] as? Bool == true)
original.stop()
// SIGTERM must reach adapter.close on an ordinary Host stop. An abrupt
// death must release the OS lease while leaving the in-flight record intact.
let scratch = URL(fileURLWithPath: args[5])
let marker = scratch.appendingPathComponent("closed")
let worker = Context(args[3], args[4], python: false)
try worker.start()
worker.send("normal", "status", ["probe": "lease", "root": scratch.path])
wait { worker.messages.count == 1 }
worker.stop()
precondition(worker.status == 0 && FileManager.default.fileExists(atPath: marker.path))
try FileManager.default.removeItem(at: marker)
try worker.start()
worker.send("lost", "set_gold", ["probe": "lose-mutation", "root": scratch.path])
wait { worker.status != nil }
precondition(worker.status == SIGKILL && !FileManager.default.fileExists(atPath: marker.path))
try worker.start()
worker.send("observe", "status", ["probe": "lease", "root": scratch.path])
wait { worker.messages.count == 2 }
let status = worker.messages[1]["result"] as! [String: Any]
let receipt = status["pending"] as! [String: Any]
precondition(receipt["outcome"] as? String == "unknown" && receipt["requestId"] as? String == "lost")
worker.stop()
precondition(worker.status == 0 && FileManager.default.fileExists(atPath: marker.path))
print("reference_swift_worker_ok")
''')


def exercise_host(root, checkout, worker, manifest, env):
    host = root / "host"
    main = root / "main.swift"
    main.write_text(HOST)
    compile_swift_test(modules=[portable_runtime_core_module(ROOT)], harness_sources=[main, ROOT / "tests/fixtures/reference_fixture/WorkerSaveJourney.swift"],
                       output=host, swiftc=shutil.which("swiftc"), cwd=ROOT)
    launch_fixture([str(host), FixtureWorker(sys.executable), str(checkout / "Backend/core/server.py"),
                    FixtureWorker(str(worker)), str(manifest), str(root)], env=env, check=True,
                   journey="native.reference_swift_worker", budgets=JOURNEY_BUDGETS)

    # Opposite directions on disjoint disposable trees. Each worker reads
    # checkpoints made by its peer, then migrates back to the initial worker.
    from test_reference_module_save_editor import ORIGINAL
    spec = json.loads(manifest.read_text())
    spec["saveManagement"]["roots"].append(
        {"id": "mirror", "path": "~/ReferenceFixture/Mirror", "include": ["Slot1.json"]}
    )
    manifest.write_text(json.dumps(spec))
    replies = []
    for order in ("python", "swift"):
        isolated = root / order
        for name in ("Saves", "Mirror"):
            slot = isolated / "ReferenceFixture" / name / "Slot1.json"
            slot.parent.mkdir(parents=True)
            slot.write_bytes(ORIGINAL)
        launch_fixture([str(host), FixtureWorker(sys.executable), str(checkout / "Backend/core/server.py"),
                        FixtureWorker(str(worker)), str(manifest), order, str(isolated)],
                       env=dict(env, HOME=str(isolated), CFFIXED_USER_HOME=str(isolated)), check=True,
                       journey="native.reference_worker_saves", budgets={"native.reference_worker_saves": 30.0})
        # Retain equality relationships across every occurrence of generated IDs.
        identities = {}
        def normalized(row):
            for key in ("workspaceId", "baselineGeneration", "previousSnapshotId", "snapshotId"):
                value = row.get(key)
                if value:
                    row[key] = identities.setdefault(value, len(identities))
            row.pop("diagnostic", None)
            return row
        ordered = json.dumps(json.loads((isolated / "responses.json").read_text()), sort_keys=True)
        replies.append(json.loads(ordered, object_hook=normalized))
    assert replies[0] == replies[1], [(a, b) for a, b in zip(*replies) if a != b]


with tempfile.TemporaryDirectory(prefix="mgt-reference-worker-") as directory:
    root = Path(directory)
    checkout = root / "project"
    module = create_project(checkout)
    with (module / "backend/adapter.py").open("a") as adapter:
        adapter.write(PYTHON_PROBES)
    adapter = module / "worker/ReferenceWorker.swift"
    source = adapter.read_text().replace("func close() {", """
    private var lease: Int32 = -1
    private var closeMarker: URL?
    func close() {
        if let closeMarker {
            try! Data("closed".utf8).write(to: closeMarker, options: .withoutOverwriting)
            #if canImport(Darwin)
            Darwin.close(lease)
            #else
            Glibc.close(lease)
            #endif
        }
    """)
    start = source.index("{", source.index("func dispatch(")) + 1
    source = source[:start] + SWIFT_PROBES + source[start:]
    adapter.write_text(source.rstrip()[:-1] + """
    private var currentError: WorkerReply?
    func stateForError() -> WorkerReply? { currentError }
}
""")
    worker = root / "SwiftWorker"
    tool(checkout, "build_swift_worker.py", MODULE_ID, "--output", worker)
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    manifest = module / "module.json"
    if sys.platform == "darwin":
        exercise_host(root, checkout, worker, manifest, env)

    # Kill the worker after reserving a mutation, then restart with the same
    # home and synthetic lifetime. Unknown is a durable receipt, not a replay.
    scratch = root / "restart"
    scratch.mkdir()
    name = "临时档案"
    requests = [
        {"id": "hello", "command": "hello"},
        {"id": "initial", "command": "status"},
        {"id": "on", "command": "set_enabled", "params": {"value": True}},
        {"id": "save", "command": "save_profile", "params": {"name": name}},
        {"id": "nullable", "command": "status", "params": {"note": None}},
        {"id": "nullable", "command": "status", "params": {}},
        {"id": "invalid", "command": "status", "params": None},
        {"id": "lost", "command": "set_gold", "params": {"probe": "lose-mutation", "root": str(scratch)}},
    ]
    before = worker_exchange(worker, manifest, home, requests, expected=-signal.SIGKILL)
    assert [row["id"] for row in before] == [row["id"] for row in requests[:-1]]
    assert before[0]["gameID"] == MODULE_ID and before[0]["result"]["game"]["id"] == MODULE_ID
    assert before[1]["result"] == {"connected": False, "enabled": False}
    assert before[2]["result"]["enabled"] is True and before[3]["ok"] and before[4]["ok"]
    assert before[5]["error"]["code"] == "duplicate_conflict"
    assert before[6]["error"]["code"] == "invalid_request"
    assert not (scratch / "closed").exists()
    loaded, observed = worker_exchange(worker, manifest, home, [
        {"id": "load", "command": "load_profile", "params": {"name": name}},
        {"id": "observe", "command": "status", "params": {"probe": "lease", "root": str(scratch)}},
    ])
    assert loaded["result"]["enabled"] is True
    pending = observed["result"]["pending"]
    assert pending["requestId"] == "lost" and pending["outcome"] == "unknown" and pending["receipt"] is None
    assert (scratch / "closed").read_bytes() == b"closed"

    # Controls a real Host won't send. A rejected line must leave the next request intact.
    session = root / "session"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
    env["MGT_JSONL_SESSION_V1"] = str(session)
    raw = root / "controls"
    def frame(identity, data):
        data = data.ljust(4500)
        name = "payload-" + identity.zfill(32) + ".json"
        (session / name).write_bytes(data)
        return json.dumps(dict(type="mgt.file", id=identity, file=name, bytes=len(data))).encode() + b"\n"

    raw.write_bytes(b'garbage\n' + b'x' * 40000 + b'\n'
                    b'{"id":"bad","type":"mgt.file","file":"other","bytes":4096}\n'
                    b'{"id":"bad-params","command":"status","params":false}\n'
                    b'{"id":"ok","command":"connect"}\n'
                    b'{"id":"number","command":"set_gold","params":{"value":1.0}}\n'
                    b'{"id":"number","command":"set_gold","params":{"value":1}}\n'
                    b'{"id":"comma","command":"set_gold","params":{"value":456, }}\n'
                    b'{"id":"outer","command":"set_enabled","params":{"value":true},}\n'
                    b'{"id":"list","command":"set_enabled","params":{"value":[true,\t]}}\n'
                    + frame("10", b'{"id":"10","command":"set_gold","params":{"value":123,\r }}')
                    + b'{"id":"after","command":"status","params":{"note":"\\\", }"}}\n'
                    b'{"id":"zero","command":"set_gold","params":{"value":-0}}\n'
                    b'{"id":"later","command":"set_gold","params":{"value":17}}\n'
                    + frame("14", b'{"id":"14","command":"set_gold","params":{"value":-0}}')
                    + b'{"id":"last","command":"set_gold","params":{"value":42}}\n'
                    b'{"id":"zero","command":"set_gold","params":{"value":0}}\n'
                    b'{"id":"14","command":"set_gold","params":{"value":0}}\n'
                    b'{"id":"end","command":"status"}\n')
    with raw.open("rb") as stdin:
        result = launch_worker_fixture([str(worker), str(manifest), "--game", MODULE_ID], env=env,
                                stdin=stdin, capture_output=True, check=True,
                                journey="native.reference_swift_worker_controls", budgets=JOURNEY_BUDGETS)
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    assert [row["id"] for row in rows[:7]] == [None, None, "bad", "bad-params", "ok", "number", "number"]
    assert all(row["error"]["code"] == "invalid_request" for row in rows[:4])
    assert rows[5]["error"]["code"] == "invalid_value"
    assert rows[6]["error"]["code"] == "duplicate_conflict"
    assert all(row["error"]["code"] == "invalid_request" for row in rows[7:11])
    assert [row["id"] for row in rows[7:11]] == [None, None, None, "10"]
    assert rows[11]["result"] == {"connected": True, "enabled": False, "gold": 0}
    assert [row["result"]["gold"] for row in rows[12:]] == [0, 17, 0, 42, 0, 0, 42]
    assert rows[12] == rows[16] and rows[14] == rows[17]
    assert not list(session.glob("payload-*.json"))
