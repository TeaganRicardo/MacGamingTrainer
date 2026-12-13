"""Compare Hades II Host replies and exercise real mailbox receipts in an owned child."""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend"), str(ROOT / "tests")]
import build_swift_worker
from build_inputs import runtime_source_files
from games.hades2 import config, operation_budgets
from hades2_owned_mailbox import verify_owned_mailbox
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module

HOST = r"""
let args = CommandLine.arguments
let base = URL(fileURLWithPath: args[3])
let input = try Data(contentsOf: base.appendingPathComponent("requests.json"))
let requests = try JSONSerialization.jsonObject(with: input) as! [[String: Any]]
let python = args[4] == "python"
let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]),
                             argumentsPrefix: python ? ["-I", "-B", "-u"] : [])
var replies = [[String: Any]]()
var exited = false
try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades2",
    onMessage: { replies.append($0) }, onProtocolError: { fatalError($0) },
    onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
let deadline = Date().addingTimeInterval(20)
for (index, var request) in requests.enumerated() {
    if let text = request.removeValue(forKey: "fixtureText") as? String {
        // Modify only the synthetic startup bundle, after receipt of the previous report.
        while replies.count < index && !exited && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(replies.count == index)
        let resident = request.removeValue(forKey: "fixtureResident") as? Bool == true
        let source = base.appendingPathComponent(resident
            ? "Fixture.app/Contents/Resources/Content/Game/Text/zh-CN/HelpText.sjson"
            : "Selected.app/Contents/Resources/Content/Game/Text/zh-CN/AltText.sjson")
        try Data(text.utf8).write(to: source)
    }
    process.send(request) { error in precondition(error == nil) }
}
while replies.count < requests.count && !exited && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.005))
}
precondition(replies.count == requests.count, "Missing reply: \(replies.count) of \(requests.count)")
process.stop()
while !exited && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
precondition(exited)
try JSONSerialization.data(withJSONObject: replies).write(to: base.appendingPathComponent(args[4] + ".json"))
"""


def build(root, optimize=False):
    def files(checkout, directory):
        for path in runtime_source_files(checkout, directory):
            yield FIXTURES / "Hades2RecordedReads.swift" if path.name == "Hades2WorkerEntry.swift" else path

    with patch.object(build_swift_worker, "runtime_source_files", files):
        build_swift_worker.build_worker("hades2", root / "worker", optimize=optimize)
    main = root / "main.swift"
    main.write_text("import Foundation\n" + main_actor_entrypoint(HOST))
    compile_swift_test(modules=[portable_runtime_core_module(ROOT)], harness_sources=[main], output=root / "host")
    shutil.copyfile(MODULE / "module.json", root / "module.json")
    shutil.copyfile(config.supported_reference_path("ui_terminology.json"), root / "ui_terminology.json")


def fixture(root):
    for lang, title in (("en", "Root"), ("zh-CN", "树根")):
        directory = root / "Fixture.app/Contents/Resources/Content/Game/Text" / lang
        directory.mkdir(parents=True)
        (directory / "HelpText.sjson").write_text(
            f'Id="Leaf" InheritFrom="Root" Id="Root" DisplayName="{title}" Description="{title} 🌱"'
        )
    limit = config.LUA_TRANSPORT_RESULT_LIMIT_BYTES
    frames, requests = [], []

    def request(command, **params):
        requests.append({"id": str(len(requests)), "command": command, "params": params})

    def reply(key, data, *, stale=False, ack=True):
        raw = json.dumps(data, ensure_ascii=False)
        total = len(raw.encode())
        if total <= limit:
            frames.append([key, raw])
        else:
            offset = 0
            generation = key.split(":")[1] if key.startswith("catalog:") else ""
            for start in range(0, len(raw), limit // 6):
                fragment = raw[start:start + limit // 6]
                if offset:
                    frames.append(["ack", ""])
                    key = f"page:{generation}:{offset}"
                    if stale:
                        frames.append([key, '{"catalogUnavailable":true}'])
                        break
                page = {"__trainerStatusPage": fragment, "offset": offset, "totalBytes": total}
                frames.append([key, json.dumps(page, ensure_ascii=False)])
                offset += len(fragment.encode())
        if ack:
            frames.append(["ack", ""])

    def observation(generation, revision, **fields):
        retained = fields.pop("retained", [])
        return dict(fields, scene="run", status="ready",
                    __trainerObservation=dict(generation=generation, revision=revision, retained=retained))

    a, b = "A", "B"
    rewards = [{"kind": "trait", "trait": "Leaf", "group": "exact"}]
    catalog = dict(catalogGeneration=a, rewards=rewards, boons=[], occurrenceTargets=[], nativeRarityOrder=[])
    rows = dict(resources=[{"id": "Leaf", "count": 12}], currentRunTraits=[{"name": "Leaf"}], elements=[])
    large = "月🌙" * (limit // 6)
    request("hello")
    request("catalog", generation=a)
    request("status")
    reply("status:0", observation(a, 1, **rows, pageText=large, pid=1))
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, pageText=large, pid=1))
    requests.append(requests[-1])
    requests.append(dict(requests[-1], params={"generation": b}))
    request("status")
    reply("status:1", observation(a, 2, money=4, retained=list(rows)))
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, pageText=large), stale=True)
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, rewards=None))
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, catalogGeneration=b))
    request("catalog", generation=a)
    reply("catalog:A", catalog)
    request("status")
    reply("status:2", observation(b, 1, **rows, capabilities={"hotRestore": True}))
    request("catalog", generation=a)
    request("catalog", generation=b)
    reply("catalog:B", dict(catalog, catalogGeneration=b))
    request("catalog", generation=b)
    frames.extend([["catalog:B", '{"catalogGeneration":"B",}'], ["ack", ""]])
    request("status")
    reply("status:1", observation(b, 1, **rows), ack=False)  # Stale revision: do not ACK or retry.
    request("catalog", generation=b)
    request("status")  # Explicit read after a tainted receipt; no silent reissue.
    reply("status:1", observation(b, 2, **rows, lastAction={"outcome": "outcome_unknown"}), ack=False)
    request("status")
    reply("status:2", observation(b, 3, **rows), ack=False)
    frames.append(["ack", "fixture release failed"])
    request("status")  # Lost release: surface the same connection error without a resident call.
    transcript = dict(pid=4242, resultLimit=limit, seconds=operation_budgets.LUA_EXPRESSION_TIMEOUT_SECONDS,
                      frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript, ensure_ascii=False))
    (root / "requests.json").write_text(json.dumps(requests))


def run(root, mode, *, journey=None):
    worker, entry = ((sys.executable, FIXTURES / "hades2_recorded_reads.py")
                     if mode == "python" else (root / "worker", root / "module.json"))
    launch_fixture([str(root / "host"), FixtureWorker(str(worker)), str(entry), str(root), mode],
                   env=dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root)),
                   journey=journey or "hades2.worker_reads." + mode, provisional=True, check=True, capture_output=True)
    return json.loads((root / (mode + ".json")).read_bytes())


def failed_page_release(root):
    # The old Python finally block acknowledges twice; only the first error is authoritative.
    source = root / "transcript.json"
    data = json.loads(source.read_bytes())
    frames = data["frames"]
    index = next(i for i, (key, value) in enumerate(frames) if key == "catalog:A")
    data["frames"] = frames[:index + 1] + [["ack", "lost non-final ACK"]]
    source.write_text(json.dumps(data))
    requests = root / "requests.json"
    rows = json.loads(requests.read_bytes())[:4]
    rows.append({"id": "after-loss", "command": "status", "params": {}})
    requests.write_text(json.dumps(rows))
    replies = run(root, "swift")
    error = replies[3]["error"]
    assert error["code"] == "restart_required" and error["diagnostic"] == "lost non-final ACK"
    assert replies[4]["error"] == error


def check_runtime_reset(root):
    # Each observe frame is a process query, not a resident call. No status,
    # release or mutation may slip in between the reset and the explicit read.
    frames, requests = [], []
    owner = {4242: "birth-A"}

    def send(command, **params):
        index = len(requests)
        requests.append(dict(id=str(index), command=command, params=params))
        return index

    def replay(index):
        requests.append(requests[index])
        return len(requests) - 1

    def observe(command="observe_status", targets=owner):
        frames.append(["observe", json.dumps(targets)])
        return send(command)

    def status(generation, health):
        row = dict(scene="run", status="ready", health=health, resources=[{"id": "Leaf", "count": health}],
                   activeFeatures={"invincibility": True}, capabilities={"setResource": True},
                   __trainerObservation=dict(generation=generation, revision=1, retained=[]))
        frames.extend([["status:0", json.dumps(row)], ["ack", ""]])
        return send("status")

    first = status("A", 37)
    reset = observe("runtime_reset")
    stale = send("catalog", generation="A")
    blocked = send("set_resource", resource="Leaf", amount=7)
    previous = replay(first)  # An immutable receipt is not a new observation.
    waiting = observe()
    replaced = observe(targets={4242: "birth-B"})
    fresh = status("B", 42)
    repeated = replay(reset)  # Replaying a reset cannot retire the new generation.
    old = send("catalog", generation="A")
    current = send("catalog", generation="B")
    catalog = dict(catalogGeneration="B", rewards=[], boons=[], nativeRarityOrder=[], occurrenceTargets=[])
    frames.extend([["catalog:B", json.dumps(catalog)], ["ack", ""]])
    again = observe("runtime_reset")
    # Even the same generation token cannot resurrect the retired collection baseline.
    row = dict(scene="run", status="ready", __trainerObservation=dict(generation="B", revision=2, retained=["resources"]))
    frames.append(["status:0", json.dumps(row)])
    invalid = send("status")
    tainted = observe("runtime_reset")
    locked = observe()

    transcript = dict(pid=4242, identity="birth-A", resultLimit=8192, seconds=2, frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript))
    (root / "requests.json").write_text(json.dumps(requests))
    actual = run(root, "swift")
    assert actual[first] == actual[previous] and actual[reset] == actual[repeated]
    for index in (reset, waiting, again):
        result = actual[index]["result"]
        assert actual[index]["targetScope"] == {"kind": "process", "pid": 4242}
        assert result["connected"] and result["status"] == "waiting" and result["scene"] == "loading"
        assert result["catalogGeneration"] is None and not result["hasCurrentRuntimeObservations"]
        assert not result["capabilities"]["setResource"] and not result["activeFeatures"]["invincibility"]
        assert not {"health", "resources"} & result.keys()
    assert actual[stale]["result"] == actual[old]["result"] == {}
    assert actual[blocked]["error"]["code"] == "disconnected"
    assert actual[replaced]["result"]["status"] == "disconnected"
    assert actual[fresh]["result"]["health"] == 42 and actual[current]["result"]["catalogGeneration"] == "B"
    assert actual[invalid]["error"]["code"] == "outcome_unknown"
    assert actual[tainted]["result"]["status"] == actual[locked]["result"]["status"] == "restart_required"


def check_observations(root):
    from hades2_adapter_fixture import hades2_adapter_context

    journal = hades2_adapter_context(root).data_dir / "runtime-recovery.json"
    journal.parent.mkdir(parents=True, exist_ok=True)
    pending = dict(schemaVersion=1, pid=4242, identity="birth-A", requests=[
        dict(id="operation", method="set_resource", requestId="prior", outcome="unknown", receipt=None),
        dict(id="known", method="set_resource", requestId="later", outcome="confirmed", receipt={"applied": True}),
    ])
    owner = {4242: "birth-A"}
    frames, requests = [], []

    def observe(targets):
        requests.append({"command": "observe_status", "id": str(len(requests))})
        frames.append(["observe", json.dumps(targets)])

    def status(health, fault=None):
        revision = 1 if health == 37 else 2
        requests.append({"command": "status", "id": str(len(requests))})
        row = dict(scene="run", status="ready", health=health, requestId="old", duplicate=False, applied=True,
                   activeFeatures={"invincibility": True}, capabilities={"setFeature": True},
                   runtimeDiagnostics={"gameSpeedAppliedValue": 2},
                   actionOutcome="completed", lootObjectId=4, lastAction={"command": "example"},
                   __trainerObservation=dict(generation="A", revision=revision, retained=[]))
        if fault == "unknown":
            row["runtimeOutcomeUnknown"] = True
        if fault == "stale":
            row["__trainerObservation"]["revision"] = 1
        frames.append([f"status:{revision - 1}", json.dumps(row)])
        if fault not in ("unknown", "stale"):
            frames.append(["ack", "fixture release failed" if fault == "release" else ""])

    observe(owner)  # No earlier resident state, even with the same recovery lifetime.
    status(37)
    observe(owner)
    observe({4242: None})
    observe({4242: "birth-B"})
    observe({99: "other"})
    observe({})
    observe({**owner, 99: "other"})
    observe(None)
    status(42)
    requests.append(requests[1])  # Serve the old receipt without replacing the current observation.
    observe(owner)
    n = 0

    def compare(raw, *, allow_reset=True):
        nonlocal n
        transcript = dict(pid=4242, identity="birth-A", refused=True, resultLimit=8192, seconds=2, frames=frames)
        (root / "transcript.json").write_text(json.dumps(transcript))
        (root / "requests.json").write_text(json.dumps(requests))
        if raw is None:
            journal.unlink(missing_ok=True)
        else:
            journal.write_text(raw)
        closed = root / "transcript.json.closed"
        closed.unlink(missing_ok=True)
        expected, actual = run(root, "python"), run(root, "swift")
        # BackendProcess.stop has waited for worker termination. Release the
        # source exactly once, without another resident read or ACK.
        assert json.loads(closed.read_bytes()) == dict(calls=1, frames=len(frames), allowSpeedReset=allow_reset)
        for index, (left, right) in enumerate(zip(expected, actual, strict=True)):
            assert left == right, (index, left, right)
        assert (journal.read_text() if journal.exists() else None) == raw
        n += len(actual)
        return actual

    for raw in (json.dumps(pending), json.dumps(dict(pending, requests=pending["requests"][1:])), "bad", None):
        actual = compare(raw)
        assert actual[1] == actual[10]
        first = actual[0]["result"]
        assert not first["connected"] and not first["capabilities"]["setFeature"]
        assert first["status"] == ("restart_required" if raw else "disconnected")
        assert "health" not in first and actual[11]["result"]["health"] == 42
        seen = actual[2]["result"]
        assert seen["health"] == 37 and seen["runtimeImageRequired"] and "receipt" not in (seen["recovery"] or {})
        assert not {"lastAction", "duplicate", "applied", "requestId", "actionOutcome", "lootObjectId"} & seen.keys()
        assert all("health" not in row["result"] for row in actual[3:7])
        assert all("state" not in row and not row["ok"] for row in actual[7:9])
        assert actual[3]["result"]["runtimeImageRequired"] and not actual[4]["result"]["runtimeImageRequired"]
        if raw and raw != "bad":
            assert actual[3]["result"]["status"] == "restart_required"
            assert actual[4]["result"]["recovery"] is None

    for fault in ("release", "unknown", "stale"):
        frames, requests = [], []
        status(37)
        status(42, fault)
        observe(owner)
        observe({4242: "birth-B"})
        observe({4242: None})
        observe({})
        requests.append(requests[0])  # Replaying a successful reply must not revive the earlier owner state.
        observe(owner)
        for raw in (None, json.dumps(pending)):
            actual = compare(raw, allow_reset=False)
            assert actual[1]["error"]["code"] == ("restart_required" if fault == "release" else "outcome_unknown")
            seen = actual[2]["result"]
            assert seen["status"] == "restart_required" and seen["health"] == (37 if fault == "stale" else 42)
            assert seen["connected"] == seen["capabilities"]["setFeature"] == (fault != "release")
            assert seen["activeFeatures"]["invincibility"] == (fault != "release")
            assert actual[2]["result"] == actual[7]["result"] and actual[0] == actual[6]
            assert actual[3]["result"]["status"] == "disconnected"
            assert all("health" not in row["result"] for row in actual[3:6])
    print(f"Hades II host-only observation: {n} replies match Python; recovery files unchanged")


if __name__ == "__main__":
    # Short private socket pathname also fits Darwin's sockaddr_un.
    with tempfile.TemporaryDirectory(prefix="mgt-h2-", dir="/tmp") as directory:
        root = Path(directory).resolve()
        build(root)
        from hades2_worker_profiles import check_legacy, check_profiles
        from hades2_worker_scan import check_scan
        check_scan(root, run)
        check_legacy(root, run)
        check_profiles(root, run)
        fixture(root)
        expected, actual = run(root, "python"), run(root, "swift")
        for index, (left, right) in enumerate(zip(expected, actual, strict=True)):
            assert left == right, (index, str(left)[:250], str(right)[:250])
        assert actual[2]["targetScope"] == {"kind": "process", "pid": 4242}
        assert actual[2]["result"]["resources"][0]["officialDescription"]["en"]["text"] == "Root 🌱"
        assert actual[3] == actual[4] and actual[5]["error"]["code"] == "duplicate_conflict"
        assert actual[6]["result"]["resources"] == actual[2]["result"]["resources"]
        assert all(actual[i]["result"] == {} for i in (1, 7, 8, 9, 12, 14, 16))
        assert actual[13]["result"]["catalogGeneration"] == "B"
        assert all(actual[i]["error"]["code"] == "outcome_unknown" for i in (15, 17))
        assert actual[18]["error"]["code"] == "restart_required"
        assert actual[19]["error"] == actual[18]["error"]
        failed_page_release(root)
        print(f"Hades II diagnostic worker: {len(actual)} Host IPC replies match Python")
        from hades2_worker_scenes import check_scenes
        check_scenes(root, run)
        check_runtime_reset(root)
        check_observations(root)
        from hades2_worker_connect import check_connect
        check_connect(root, run)
        from hades2_worker_recovery import check_recovery
        check_recovery(root, run)
        verify_owned_mailbox(root, run)
