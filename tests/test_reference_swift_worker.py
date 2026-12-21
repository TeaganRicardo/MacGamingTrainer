"""Drive real Swift Reference workers through the production Host pipes."""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from module_contract_helpers import LANGUAGES, load_strings_table
from portable_worker_fixture import launch_worker_fixture, worker_exchange
from reference_percent_profile import check_reference_percent_profile
from reference_module_project import MODULE_ID, build_reference_worker, create_swift_project
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import main_actor_entrypoint, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]


# Exercise unusual receipts and abrupt exits without adding test commands to
# either module contract. Only the disposable fixture copies receive probes.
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
        case "unencodable":
            _ = try dispatch(command, params: ["value": params["value"]!], requestID: requestID)
            currentError = WorkerReply(["gold": Double.nan])
            return WorkerReply(["gold": Double.nan])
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

@MainActor
final class Context {
    let worker: BackendProcess
    let entry: URL
    var messages: [[String: Any]] = []
    var status: Int32?

    init(_ path: String, _ entry: String) {
        worker = BackendProcess(executableURL: URL(fileURLWithPath: path),
                                argumentsPrefix: [])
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
func exercise(_ executable: String, _ entry: String) throws {
    let a = Context(executable, entry)
    let b = Context(executable, entry)
    try a.start()
    try b.start()
    let payload = String(repeating: "合法\n", count: 27000)
    let exact = "-18446744073709551617"
    let rawDecimal = NSDecimalNumber(string: exact, locale: Locale(identifier: "en_US_POSIX"))
    let framed = try BackendRequest(id: "decimal", command: "save_editor_stage",
                                    params: ["value": BackendValue(rawDecimal)]).encoded()
    precondition(String(decoding: framed, as: UTF8.self).contains(#""value":"# + exact),
                 "Foundation decimal must reach the Save codec without losing integer digits")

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
    precondition(m.map { $0["id"] as! String } == ["1", "2", "3", "4", "5", "6", "5", "5", "7", "8", "9", "10",
                                                      "11", "12", "13", "14", "15", "16"])
    precondition(m[0]["gameID"] as? String == "reference_fixture")
    precondition(result(1)["connected"] as? Bool == false && result(3)["connected"] as? Bool == true)
    precondition(m[4] as NSDictionary == m[6] as NSDictionary)
    precondition(result(9)["enabled"] as? Bool == true && result(14)["enabled"] as? Bool == false)
    precondition(result(17)["connected"] as? Bool == false)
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
    // Raw Swift doubles must remain doubles, even when JSONEncoder would
    // spell the value as 1. Also exercise the same rule in private files.
    b.send("23", "set_gold", ["value": 1.0])
    b.send("23", "set_gold", ["value": 1])
    b.send("24", "set_gold", ["value": 2.0, "extra": [payload, "2.0"]])
    b.send("25", "status")
    wait { b.messages.count == 6 }
    let codes = b.messages[2...4].map { ($0["error"] as? [String: Any])?["code"] as? String }
    precondition(codes == ["invalid_value", "duplicate_conflict", "invalid_value"])
    precondition((b.messages[5]["result"] as? [String: Any])?["gold"] as? Int == 0)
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

    // Offline Save requests use the same client queue but must not inherit
    // the unrelated game's trust requirement. Exercise the typed Host encoder
    // through the real Reference worker, including the largest allowed limit.
    var limits: [Int] = []
    for request in [TrainerSaveRequest.retention(maxCount: 9, maxBytes: 9_007_199_254_740_991), .list] {
        let wire = request.wire
        session.send(wire.command.rawValue, typedParameters: BackendTypedParameters(wire.params),
                     operation: wire.command.rawValue, requiresTrustedTarget: false, reply: { reply in
            let retention = reply.result?["retention"] as? [String: Any]
            limits.append(retention?["maxBytes"] as? Int ?? -1)
        })
    }
    wait { limits.count == 2 }
    precondition(limits == [9_007_199_254_740_991, 9_007_199_254_740_991])
    session.stop()
    wait { !session.isStarted }

    // Exercise the real Worker encoder failure through the queued Host
    // client as well as the independent frozen-receipt stream below.
    let terminalClient = BackendClient(process: a.worker)
    try terminalClient.start(scriptURL: a.entry,
        expectation: BackendProtocolExpectation(gameID: "reference_fixture",
            hostProtocolVersion: m[0]["protocolVersion"] as! Int, moduleProtocolVersion: m[0]["moduleProtocolVersion"] as! Int),
        onRequestStarted: { _, _ in }, onReply: { _ in },
        onProtocolMismatch: { _ in fatalError("unexpected protocol mismatch") },
        onStderr: { _ in }, onLog: { _ in }, onTermination: { _, _ in }, onClientError: { _, _ in })
    var connected: Bool?
    var terminal: BackendFailure?
    var rejected: BackendFailure?
    var completions: [Bool] = []
    terminalClient.send("connect", operation: "connect", completion: { connected = $0 })
    wait { connected != nil }
    precondition(connected == true)
    terminalClient.send("set_gold", body: .legacy(["probe": "unencodable", "value": 88]), operation: "typed",
        reply: { terminal = $0.failure; precondition($0.state == nil) },
        completion: { completions.append($0) })
    terminalClient.send("set_gold", body: .legacy(["value": 99]), operation: "queued",
        started: { fatalError("sent an unsafe write after terminal encoding failure") },
        failed: { rejected = $0 }, completion: { completions.append($0) })
    wait { completions.count == 2 && !terminalClient.isStarted }
    precondition(completions == [false, false] && terminal?.outcomeUnknown == true && terminal?.terminal == true)
    precondition(rejected?.code == "backend_cancelled" && rejected?.outcomeUnknown == false)
}

''' + main_actor_entrypoint(r'''
let args = CommandLine.arguments
if args.count == 5 {
    try exerciseSaves(Context(args[1], args[2]), Context(args[1], args[2]),
                      directory: URL(fileURLWithPath: args[4]))
    return
}
try exercise(args[1], args[2])
// Independent worker lifetimes persist edits and preserve shortcut metadata
// and Unicode names without an in-memory handoff.
let original = Context(args[1], args[2])
let successor = Context(args[1], args[2])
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
try successor.start()
successor.send("s1", "load_profile", ["name": name])
successor.send("s2", "disable_all")
successor.send("s3", "save_profile", ["name": name])
successor.send("s4", "diagnostics")
wait { successor.messages.count == 4 }
let loaded = successor.messages[0]["result"] as! [String: Any]
precondition(loaded["enabled"] as? Bool == true && loaded["shortcuts"] as? NSDictionary == chords as NSDictionary)
precondition(successor.messages[2]["ok"] as? Bool == true)
let report = (successor.messages[3]["result"] as! [String: Any])["diagnostics"] as! [String: Any]
let checks = report["checks"] as! [[String: Any]]
precondition(checks.last?["detailArguments"] as? [String] == ["1"])
successor.stop()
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
let scratch = URL(fileURLWithPath: args[3])
let marker = scratch.appendingPathComponent("closed")
let worker = Context(args[1], args[2])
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


def exercise_host(root, worker, manifest, env):
    host = root / "host"
    main = root / "main.swift"
    main.write_text(HOST)
    build_offline_fixture("reference_swift_worker", modules=[portable_runtime_core_module(ROOT)], harness_sources=[main, ROOT / "tests/fixtures/reference_fixture/WorkerSaveJourney.swift"],
                       output=host, swiftc=shutil.which("swiftc"), cwd=ROOT)
    launch_fixture([str(host), FixtureWorker(str(worker)), str(manifest), str(root)], env=env, check=True,
                   journey="native.reference_swift_worker", budgets=JOURNEY_BUDGETS)

    from reference_save_data import ORIGINAL
    spec = json.loads(manifest.read_text())
    spec["saveManagement"]["roots"].append(
        {"id": "mirror", "path": "~/ReferenceFixture/Mirror", "include": ["Slot1.json"]}
    )
    manifest.write_text(json.dumps(spec))
    isolated = root / "save-restart"
    for name in ("Saves", "Mirror"):
        slot = isolated / "ReferenceFixture" / name / "Slot1.json"
        slot.parent.mkdir(parents=True)
        slot.write_bytes(ORIGINAL)
    launch_fixture([str(host), FixtureWorker(str(worker)), str(manifest), str(root), str(isolated)],
                   env=dict(env, HOME=str(isolated), CFFIXED_USER_HOME=str(isolated)), check=True,
                   journey="native.reference_worker_saves", budgets={"native.reference_worker_saves": 30.0})


with tempfile.TemporaryDirectory(prefix="mgt-reference-worker-") as directory:
    root = Path(directory)
    checkout = root / "project"
    module = create_swift_project(checkout)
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
    func stateForError() -> WorkerErrorObservation? { currentError?.errorObservation }
}
""")
    worker = root / "SwiftWorker"
    build_reference_worker(checkout, worker, optimize=True)
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    manifest = module / "module.json"
    check_reference_percent_profile(worker, manifest, root / "percentage-profile")
    exercise_host(root, worker, manifest, env)

    # The independent peer checks both data and scopes, including where the
    # observation and profile metadata sit in the existing flat result.
    profile_name = "档案 Reply Contract"
    saved, listed, loaded, diagnosed, deleted = worker_exchange(worker, manifest, home, [
        {"id": "rpc-save", "command": "save_profile", "params": {"name": profile_name}},
        {"id": "rpc-list", "command": "list_profiles"},
        {"id": "rpc-load", "command": "load_profile", "params": {"name": profile_name}},
        {"id": "rpc-diagnostics", "command": "diagnostics"},
        {"id": "rpc-delete", "command": "delete_profile", "params": {"name": profile_name}},
    ])
    assert all(receipt["ok"] is True for receipt in (saved, listed, loaded, diagnosed, deleted))
    assert [receipt["targetScope"]["kind"] for receipt in (saved, listed, loaded, diagnosed, deleted)] == [
        "independent", "independent", "observation", "observation", "independent"
    ]
    row = saved["result"]["profiles"][0]
    assert row["name"] == profile_name and row["id"] and row["updatedAt"]
    assert set(row) == {"name", "id", "updatedAt", "shortcuts"}
    assert saved["result"] == listed["result"] == {"profiles": [row]}
    profile = loaded["result"]
    report = diagnosed["result"]["diagnostics"]
    assert set(report) == {"checks", "state"}
    assert {key: value for key, value in diagnosed["result"].items() if key != "diagnostics"} == report["state"]
    assert {key: value for key, value in profile.items() if key not in ("profiles", "shortcuts")} == report["state"]
    assert profile["profiles"] == [row] and profile["shortcuts"] == row["shortcuts"]
    assert all(set(row) == {"id", "name", "ok", "detail", "detailArguments"} for row in report["checks"])
    assert report["checks"][1]["id"] == "profile_store" and report["checks"][1]["detailArguments"] == ["1"]
    assert deleted["result"] == {"profiles": []}
    profiles_dir = home / "Library/Application Support/MacGamingTrainer" / MODULE_ID / "profiles"
    future = profiles_dir / "opaque-future.json"
    future.write_text(json.dumps({"schemaVersion": 9, "name": "Future profile", "updatedAt": "2026-01-01"}))
    try:
        incompat, absent, invalid = worker_exchange(worker, manifest, home, [
            {"id": "rpc-future", "command": "list_profiles"},
            {"id": "rpc-absent", "command": "load_profile", "params": {"name": profile_name}},
            {"id": "rpc-invalid", "command": "save_profile", "params": {"name": 3}},
        ])
        assert incompat["result"] == {"profiles": [{"id": "opaque-future", "name": "Future profile",
                                                    "updatedAt": "2026-01-01", "newerSchemaVersion": "9"}]}
        assert absent["ok"] is False and absent["error"]["code"] == "profile_not_found" and "result" not in absent
        assert invalid["ok"] is False and invalid["error"]["code"] == "profile_invalid" and "result" not in invalid
    finally:
        future.unlink()

    # Exact JSON numbers and replay identity survive the same dispatch as
    # ordinary Reference commands. Dictionary insertion order is irrelevant.
    wide = [-(2**63), 2**63 - 1, 2**64 - 1, True, False, None, {"n": "0"}]
    echoed, duplicate, conflict, missing, explicit, rejected = worker_exchange(worker, manifest, home, [
        {"id": "wide", "command": "status", "params": {"probe": "echo", "text": wide}},
        {"id": "wide", "command": "status", "params": {"text": wide, "probe": "echo"}},
        {"id": "wide", "command": "status", "params": {"probe": "echo", "text": [*wide, 0]}},
        {"id": "omitted", "command": "status"},
        {"id": "omitted", "command": "status", "params": {}},
        {"id": "null", "command": "status", "params": None},
    ])
    assert echoed == duplicate and echoed["result"]["echo"] == wide
    assert [type(value) for value in echoed["result"]["echo"]] == [int, int, int, bool, bool, type(None), dict]
    assert conflict["error"]["code"] == explicit["error"]["code"] == "duplicate_conflict"
    assert missing["ok"] and rejected["error"]["code"] == "invalid_request"

    # The adapter applies the command but returns a result the router cannot encode.
    # Reusing the request ID must settle from the receipt, not reset a later edit.
    unencodable = {"id": "unencodable", "command": "set_gold", "params": {"value": 72, "probe": "unencodable"}}
    connected, failure, first, changed, replay, last = worker_exchange(
        worker, manifest, root / "reply-encoding", [
            {"id": "connect", "command": "connect"},
            unencodable,
            {"id": "first", "command": "status"},
            {"id": "change", "command": "set_gold", "params": {"value": 91}},
            unencodable,
            {"id": "last", "command": "status"},
        ],
    )
    assert connected["ok"] and first["result"]["gold"] == 72
    assert failure["id"] == "unencodable" and failure["ok"] is False and "state" not in failure
    assert failure["error"]["code"] == "outcome_unknown"
    assert failure["error"]["outcomeUnknown"] is True and failure["error"]["terminal"] is True
    assert changed["result"]["gold"] == 91 and last["result"]["gold"] == 91
    assert replay == failure
    print("reference_swift_worker_reply_encoding_ok")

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
    assert before[1]["result"] == {"connected": False, "enabled": False, "sampleScale": 1, "sampleChance": 25, "sampleOutput": 80}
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

    # Move the exchange path, including its helpers, outside the test checkout.
    # Its isolated interpreter cannot resolve the retired Python framing code.
    independent = root / "exchange"
    independent.mkdir()
    for name in ("portable_worker_fixture.py", "macos_fixture_policy.py"):
        shutil.copy2(ROOT / "tests" / name, independent)
    shutil.copy2(ROOT / "tests/fixtures/reference_fixture/worker_exchange_probe.py", independent)
    # The copied launcher owns the native watchdog inside this Python child.
    subprocess.run(
        [sys.executable, "-I", "-S", str(independent / "worker_exchange_probe.py"), str(worker), str(manifest)],
        cwd=independent, check=True, timeout=120,
    )

    driver = ROOT / "tests/fixtures/reference_fixture/worker_framing.py"
    shared_host_keys = set.intersection(*(set(load_strings_table(ROOT / f"Resources/Localization/{lang}.lproj/Host.strings"))
                                          for lang in LANGUAGES))
    keys = root / "host-presentation-keys.json"
    keys.write_text(json.dumps(sorted(shared_host_keys)), encoding="utf-8")
    launch_worker_fixture(
        [sys.executable, "-I", "-S", str(driver), str(worker), str(manifest), str(keys)],
        cwd=root, check=True, journey="native.reference_swift_worker_controls", budgets=JOURNEY_BUDGETS,
    )
