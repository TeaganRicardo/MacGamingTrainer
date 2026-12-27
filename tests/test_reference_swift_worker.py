"""Drive real Swift Reference workers through the production Host pipes."""

import base64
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
from diagnostics_report_contract import assert_diagnostic_report
from portable_worker_fixture import launch_worker_fixture, worker_exchange
from reference_percent_profile import check_reference_percent_profile
from reference_module_project import MODULE_ID, build_reference_worker, create_swift_project
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import portable_runtime_core_module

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

HOST = (ROOT / "tests/fixtures/reference_fixture/WorkerHostJourney.swift").read_text(encoding="utf-8")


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
    source_manifest = module / "module.json"
    declaration = json.loads(source_manifest.read_bytes())
    declaration["packVersion"] = "7.8.9"
    source_manifest.write_text(json.dumps(declaration))
    worker = root / "SwiftWorker"
    build_reference_worker(checkout, worker, optimize=True)
    runtime = root / "relocated-runtime"
    runtime.mkdir()
    manifest = runtime / "module.json"
    shutil.copy2(source_manifest, manifest)
    for asset in declaration["appResources"]:
        destination = runtime / asset["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(module / asset["source"], destination)
    shutil.rmtree(checkout)
    assert not checkout.exists()
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    hello, = worker_exchange(worker, manifest, home, [{"id": "relocated-hello", "command": "hello"}])
    assert hello["ok"] is True and hello["gameID"] == MODULE_ID
    assert hello["protocolVersion"] == 6 and hello["moduleProtocolVersion"] == 1
    assert hello["result"]["backendVersion"] == "7.8.9"
    assert hello["result"]["game"]["displayName"] == "Reference Fixture"
    assert "saveManagement" in hello["result"]["game"]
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
    report = assert_diagnostic_report(diagnosed)
    assert set(report) == {"schemaVersion", "checks", "state", "gameID", "protocolVersion", "moduleProtocolVersion",
                           "backendVersion", "generatedAt", "supportedBuild", "passed", "total"}
    assert report["supportedBuild"] is None
    assert {key: value for key, value in diagnosed["result"].items() if key != "diagnostics"} == report["state"]
    assert {key: value for key, value in profile.items() if key not in ("profiles", "shortcuts")} == report["state"]
    assert profile["profiles"] == [row] and profile["shortcuts"] == row["shortcuts"]
    assert all(set(row) == {"id", "name", "ok", "detail", "detailArguments"} for row in report["checks"])
    assert report["checks"][1]["id"] == "profile_store" and report["checks"][1]["detailArguments"] == ["1"]
    assert deleted["result"] == {"profiles": []}
    profiles_dir = home / "Library/Application Support/MacGamingTrainer" / MODULE_ID / "profiles"
    future = profiles_dir / "opaque-future.json"
    future_bytes = json.dumps({"schemaVersion": 9, "name": "Future profile", "updatedAt": "2026-01-01"}).encode()
    future.write_bytes(future_bytes)
    try:
        incompat, absent, invalid, exported, copied, dup_copy, bad_id = worker_exchange(worker, manifest, home, [
            {"id": "rpc-future", "command": "list_profiles"},
            {"id": "rpc-absent", "command": "load_profile", "params": {"name": profile_name}},
            {"id": "rpc-invalid", "command": "save_profile", "params": {"name": 3}},
            {"id": "rpc-export", "command": "manage_newer_profile", "params": {"action": "export", "profileId": "opaque-future"}},
            {"id": "rpc-copy", "command": "manage_newer_profile", "params": {"action": "copy", "profileId": "opaque-future", "name": "Future copy"}},
            {"id": "rpc-dup", "command": "manage_newer_profile", "params": {"action": "copy", "profileId": "opaque-future", "name": "Future copy"}},
            {"id": "rpc-bad-id", "command": "manage_newer_profile", "params": {"action": "export", "profileId": "../bad"}},
        ])
        assert incompat["result"] == {"profiles": [{"id": "opaque-future", "name": "Future profile",
                                                    "updatedAt": "2026-01-01", "newerSchemaVersion": "9"}]}
        assert absent["ok"] is False and absent["error"]["code"] == "profile_not_found" and "result" not in absent
        assert invalid["ok"] is False and invalid["error"]["code"] == "profile_invalid" and "result" not in invalid
        assert exported["ok"] and base64.b64decode(exported["result"]["profileBytes"]) == future_bytes, exported
        copy_entry = next(item for item in copied["result"]["profiles"] if item["name"] == "Future copy")
        assert copy_entry["newerSchemaVersion"] == "9", copy_entry
        assert not dup_copy["ok"] and dup_copy["error"]["code"] == "profile_write_failed", dup_copy
        assert not bad_id["ok"] and bad_id["error"]["code"] == "profile_invalid", bad_id
        deleted_copy, = worker_exchange(worker, manifest, home, [
            {"id": "rpc-delete-copy", "command": "manage_newer_profile", "params": {"action": "delete", "profileId": copy_entry["id"]}},
        ])
        assert deleted_copy["ok"] and deleted_copy["result"] == {"profiles": [{
            "id": "opaque-future", "name": "Future profile", "updatedAt": "2026-01-01", "newerSchemaVersion": "9",
        }]}, deleted_copy
        assert future.read_bytes() == future_bytes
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

    # Integers beyond 64 bits that round to one Double are different requests
    # in any field of any command. Only the same digits repeat a request.
    def beyond(value):
        return {"id": "beyond", "command": "status", "params": {"note": [value], "probe": "echo", "text": "first"}}
    first, repeated, neighbor, real = worker_exchange(worker, manifest, home, [
        beyond(2**64), beyond(2**64), beyond(2**64 + 1), beyond(float(2**64)),
    ])
    assert first == repeated and first["result"]["echo"] == "first"
    assert neighbor["error"]["code"] == real["error"]["code"] == "duplicate_conflict"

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
    assert before[1]["result"] == {"connected": False, "enabled": False, "active": False, "sampleScale": 1, "sampleChance": 25, "sampleOutput": 80}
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
