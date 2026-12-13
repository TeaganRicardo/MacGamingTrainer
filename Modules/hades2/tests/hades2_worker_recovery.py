"""Replace a stopped diagnostic worker; never share a writable session."""

import json
from pathlib import Path
from tempfile import mkdtemp

from core.adapter import AdapterError
from core.protocol import JsonlRequestRouter
from games.hades2.adapter import Hades2Adapter
from games.hades2.recovery import Hades2RecoveryJournal
from hades2_adapter_fixture import hades2_adapter_context
from test_hades2_durable_recovery import FixtureTransport


def snapshot(revision, generation="A", **fields):
    return dict(scene="run", status="ready", health=40 + revision,
                capabilities=dict(setFeature=True, setResource=True),
                __trainerObservation=dict(generation=generation, revision=revision, retained=[]), **fields)


def change(key, amount=123):
    return dict(id=key, command="set_resource", params=dict(resource="MetaCurrency", amount=amount))


def receipt(key):
    return dict(requestId=key, actionOutcome="completed", applied=True,
                lastAction=dict(command="set_resource", requestId=key, outcome="completed"))


def python_outcome(root, key, result, *, lose_ack=False):
    def lost():
        raise OSError("lost ACK")

    # Cross the real adapter and router: a receipt can be acknowledged
    # successfully while the adapter must still return a typed error.
    transport = FixtureTransport(snapshot(1))
    transport.pid = 4242
    context = hades2_adapter_context(mkdtemp(prefix=f"python-{key}-", dir=root))
    adapter = Hades2Adapter(context=context, transport=transport, identity=lambda pid: "birth-A")
    adapter.runtime.set_game_path(root / "Fixture.app")
    router = JsonlRequestRouter(adapter)
    assert router.handle(dict(id="initial", command="status"))["result"]["health"] == 41
    transport.result = result
    transport.acknowledge = lost if lose_ack else None
    outcome = router.handle(change(key))
    assert not outcome["ok"] and router.handle(change(key)) == outcome
    assert len(transport.calls) == 2  # One baseline and exactly one action.
    return outcome, adapter.recovery


def same_outcome(reply, expected):
    assert reply["ok"] is False and reply["error"] == expected["error"]
    assert reply["targetScope"] == expected["targetScope"] == {"kind": "process", "pid": 4242}
    for key in ("health", "pid", "status", "scene", "connected", "catalogGeneration", "recovery",
                "requestId", "applied", "actionOutcome", "duplicate", "lastAction"):
        assert reply["state"].get(key) == expected["state"].get(key), (key, reply, expected)
    localization = Path(__file__).resolve().parents[1] / "frontend/Presentation/Localization"
    for lang in ("en", "zh-CN"):
        entries = json.loads((localization / f"hades2.{lang}.json").read_bytes())["entries"]
        assert entries[expected["error"]["presentation"]]


def same_record(journal, expected):
    # Each dispatch mints its own UUID. Compare every other field, including the receipt.
    actual = Hades2RecoveryJournal(journal).read()
    reference = expected.read()
    for doc in (actual, reference):
        row, = doc["requests"]
        assert row.pop("id")
    assert actual == reference, (actual, reference)


def check_recovery(root, run):
    journal = hades2_adapter_context(root).data_dir / "runtime-recovery.json"
    journal.unlink(missing_ok=True)  # Start after the independent Connect fixture.
    trace = root / "transcript.json.closed.events"
    connect = dict(id="connect", command="connect", params=dict(probeRuntime=True, recoverLostAttach=True))
    status = dict(id="refresh", command="status")
    observe = dict(id="owner", command="observe_status")
    reset = dict(id="reset", command="runtime_reset")
    owner = ["observe", json.dumps({4242: "birth-A"})]
    ack = ["ack", ""]
    start = [["status:0", json.dumps(snapshot(1))], ack]

    def worker(requests, frames, *, identity="birth-A", admitted=True, mode="ready"):
        # BackendProcess.stop waits for exit before the next writer starts.
        trace.unlink(missing_ok=True)
        script = dict(pid=4242, identity=identity, resultLimit=8192, seconds=2, connect=mode, frames=frames)
        (root / "transcript.json").write_text(json.dumps(script))
        (root / "requests.json").write_text(json.dumps([connect, *requests]))
        connected, *replies = run(root, "swift")
        expected = [name for name, data in frames]
        if admitted:
            assert connected["result"]["connected"]
            expected = ["bootstrap", "ping", "lease", *expected, "close"]
        elif mode == "wrongPeer":
            expected = ["bootstrap", "ping"]
        events = json.loads(trace.read_bytes()) if trace.exists() else []
        assert events == expected, (events, expected)
        return connected, replies

    refused, reference = python_outcome(root, "no", AdapterError("waiting", "hades2.error.commandNotExecuted"))
    assert reference.read() is None
    _, (no, following) = worker([change("no"), status], [
        *start, ["set:A:1:no:MetaCurrency:123", "refusal"], ["status:1", json.dumps(snapshot(2))], ack,
    ])
    same_outcome(no, refused)
    assert following["result"]["health"] == 42 and not journal.exists()
    partial = dict(receipt("first"), duplicate=False, __trainerActionObservationError="read failed")
    accepted, reference = python_outcome(root, "first", partial)
    assert reference.read() is None
    _, replies = worker([
        change("first"), change("first"), change("first", 124), change("blocked"), observe, status,
        change("second"), reset, change("stale"), dict(status, id="fresh"), change("third"),
    ], [
        *start, ["set:A:1:first:MetaCurrency:123", json.dumps(partial)], ack, owner,
        ["status:0", json.dumps(snapshot(2))], ack,
        ["set:A:2:second:MetaCurrency:123", json.dumps(snapshot(3, **receipt("second")))], ack,
        owner, ["status:0", json.dumps(snapshot(1, "B"))], ack,
        ["set:B:1:third:MetaCurrency:123", json.dumps(snapshot(2, "B", **receipt("third")))], ack,
    ])
    first, replay, conflict, blocked, cached, refreshed, second, waiting, stale, fresh, third = replies
    same_outcome(first, accepted)
    assert first == replay and first["error"]["code"] == "action_observation_failed"
    assert first["state"]["health"] == cached["result"]["health"] == 41
    assert not {"lastAction", "requestId", "applied"} & cached["result"].keys()
    assert conflict["error"]["code"] == "duplicate_conflict"
    assert blocked["error"]["code"] == stale["error"]["code"] == "disconnected"
    assert refreshed["result"]["health"] == 42 and waiting["result"]["status"] == "waiting"
    assert fresh["result"]["catalogGeneration"] == "B"
    for reply, key in ((second, "second"), (third, "third")):
        assert all(reply["result"][field] == value for field, value in receipt(key).items())
    assert not journal.exists()

    # A lost ACK takes precedence even if the post-action observation also failed.
    for key, result, health in (
        ("ack", snapshot(2, **receipt("ack")), 42),
        ("both", dict(receipt("both"), duplicate=False, __trainerActionObservationError="read failed"), 41),
    ):
        failed, reference = python_outcome(root, key, result, lose_ack=True)
        _, (confirmed, replay, blocked, read, cached) = worker([
            change(key), change(key), change("blocked"), status, observe,
        ], [*start, [f"set:A:1:{key}:MetaCurrency:123", json.dumps(result)], ["ack", "lost ACK"], owner])
        same_outcome(confirmed, failed)
        assert confirmed == replay and confirmed["error"]["code"] == "restart_required"
        for reply in (blocked, read):
            assert reply["error"] == failed["error"]
        projected = cached["result"]
        assert projected["status"] == "restart_required" and not projected["connected"] and projected["health"] == health
        assert projected["recovery"]["outcome"] == "confirmed" and "receipt" not in projected["recovery"]
        assert not {"lastAction", "requestId", "applied"} & projected.keys()
        same_record(journal, reference)
        failed_connect, _ = worker([], [], admitted=False, mode="wrongPeer")
        assert failed_connect["error"]["code"] == "disconnected"
        same_record(journal, reference)
        worker([], start)
        assert not journal.exists()  # Verified baseline, no replay.

    lost, reference = python_outcome(root, "once", AdapterError("outcome_unknown", "hades2.error.outcomeUnknownGeneric"))
    _, (unknown, duplicate, blocked, read, reset_state, stale, cached) = worker([
        change("once"), change("once"), change("blocked"), status, reset, change("stale"), observe,
    ], [*start, ["set:A:1:once:MetaCurrency:123", "lost"], owner, owner])
    same_outcome(unknown, lost)
    assert duplicate == unknown
    for reply in (blocked, read, stale):
        assert reply["error"] == lost["error"]
    for reply in (reset_state, cached):
        assert reply["result"]["status"] == "restart_required"
        assert reply["result"]["recovery"]["outcome"] == "unknown"
        assert "receipt" not in reply["result"]["recovery"]
    same_record(journal, reference)

    # Replacement only sees the durable record, not the old worker's reply cache.
    before = journal.read_bytes()
    frames = [owner, ["observe", '{"4242":null}'], ["observe", "{}"], ["observe", '{"4242":"birth-B"}']]
    queries = [dict(observe, id=f"presence-{i}") for i in range(len(frames))]
    rejected, replies = worker([change("once"), *queries], frames, admitted=False)
    try:
        reference.bind(4242)
    except AdapterError as error:
        assert rejected["error"] == {"code": error.code, "presentation": error.presentation}
    else:
        raise AssertionError("Python accepted an unresolved action")
    assert replies[0]["error"]["code"] == "disconnected"
    (root / "requests.json").write_text(json.dumps(queries))
    assert replies[1:] == run(root, "python")
    assert [row["result"]["status"] for row in replies[1:]] == [
        "restart_required", "restart_required", "not_running", "disconnected"]
    assert journal.read_bytes() == before
    unidentified, _ = worker([], [], identity=None, admitted=False)
    assert unidentified["error"]["code"] == "disconnected"
    assert journal.read_bytes() == before
    worker([], start, identity="birth-B")
    assert not journal.exists()
    print("Hades II command recovery: outcomes, generation, replacement and PID reuse checked")
