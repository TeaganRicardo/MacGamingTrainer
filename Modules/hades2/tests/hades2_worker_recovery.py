"""Replace a stopped diagnostic worker; never share a writable session."""

from hades2_test_resources import localization_file
import json
from pathlib import Path

from module_contract_helpers import load_strings_table


def snapshot(revision, generation="A", **fields):
    return dict(scene="run", status="ready", health=40 + revision,
                capabilities=dict(setFeature=True, setResource=True),
                __trainerObservation=dict(generation=generation, revision=revision, retained=[]), **fields)


def change(key, amount=123):
    return dict(id=key, command="set_resource", params=dict(resource="MetaCurrency", amount=amount))


def receipt(key):
    return dict(requestId=key, actionOutcome="completed", applied=True,
                lastAction=dict(command="set_resource", requestId=key, outcome="completed"))


def failed_observation(key):
    return dict(receipt(key), duplicate=False, __trainerActionObservationError="read failed")


def replacement():
    owners = ({"4242": "birth-A"}, {"4242": None}, {}, {"4242": "birth-B"})
    frames = [["observe", json.dumps(owner)] for owner in owners]
    queries = [dict(command="observe_status", id=f"presence-{i}") for i in range(len(frames))]
    return queries, frames


def check_action(reply, error, expected):
    assert reply["ok"] is False and reply["error"] == error
    assert reply["targetScope"] == {"kind": "process", "pid": 4242}
    # A missing receipt is not a partial one; keep absent fields distinct from JSON null.
    keys = {"health", "pid", "status", "scene", "connected", "catalogGeneration", "recovery",
            "requestId", "applied", "actionOutcome", "duplicate", "lastAction"}
    actual = {key: value for key, value in reply["state"].items() if key in keys}
    assert json.dumps(actual, sort_keys=True) == json.dumps(expected, sort_keys=True), (actual, expected)
    localization = localization_file("en").parent
    for lang in ("en", "zh-CN"):
        entries = json.loads((localization / f"hades2.{lang}.json").read_bytes())["entries"]
        host = Path(__file__).resolve().parents[3] / f"Resources/Localization/{lang}.lproj/Host.strings"
        entries.update(load_strings_table(host))
        assert entries[error["presentation"]]


def check_record(journal, key, outcome, result):
    raw = journal.read_text()
    doc = json.loads(raw)
    row, = doc["requests"]
    token = row.pop("id")
    assert isinstance(token, str) and token
    # Hades II's journal format (Hades2RecoveryJournal.format); an unkeyed row has no ownedMailbox.
    expected = dict(schemaVersion=3, pid=4242, identity="birth-A", requests=[
        dict(method="set_resource", requestId=key, outcome=outcome, receipt=result)])
    assert json.dumps(doc, sort_keys=True) == json.dumps(expected, sort_keys=True), (doc, expected)
    return raw


def check_recovery(root, run, directory):
    journal = directory / "runtime-recovery.json"
    journal.unlink(missing_ok=True)  # Start after the independent Connect fixture.
    trace = root / "transcript.json.closed.events"
    connect = dict(id="connect", command="connect", params=dict(probeRuntime=True, recoverLostAttach=True))
    status = dict(id="refresh", command="status")
    observe = dict(id="owner", command="observe_status")
    reset = dict(id="reset", command="runtime_reset")
    detach = dict(id="detach", command="disconnect")
    owner = ["observe", json.dumps({4242: "birth-A"})]
    ack = ["ack", ""]
    start = [["status:0", json.dumps(snapshot(1))], ack]

    def worker(requests, frames, *, identity="birth-A", admitted=True, mode="ready", deferred=False):
        # BackendProcess.stop waits for exit before the next writer starts.
        trace.unlink(missing_ok=True)
        script = dict(pid=4242, identity=identity, resultLimit=8192, seconds=2, connect=mode, frames=frames)
        (root / "transcript.json").write_text(json.dumps(script))
        opening = dict(connect, params={**connect["params"], "probeRuntime": False}) if deferred else connect
        (root / "requests.json").write_text(json.dumps([opening, *requests]))
        connected, *replies = run(root, "swift")
        assert connected["id"] == connect["id"] and connected["ok"] is admitted
        assert [reply["id"] for reply in replies] == [request["id"] for request in requests]
        expected = [name for name, data in frames]
        if admitted:
            assert connected["result"]["connected"]
            expected = ["bootstrap", "ping", "lease", *expected, "close"]
        elif mode == "wrongPeer":
            expected = ["bootstrap", "ping"]
        events = json.loads(trace.read_bytes()) if trace.exists() else []
        assert events == expected, (events, expected)
        return connected, replies

    actions, records = {}, {}
    baseline = dict(health=41, pid=4242, status="ready", scene="run", connected=True, catalogGeneration="A", recovery=None)
    _, (no, following) = worker([change("no"), status], [
        *start, ["set:A:1:no:MetaCurrency:123", "refusal"], ["status:1", json.dumps(snapshot(2))], ack,
    ])
    check_action(no, dict(code="waiting", presentation="hades2.error.commandNotExecuted"),
                 dict(baseline, status="waiting"))
    actions["no"] = no
    assert following["result"]["health"] == 42 and not journal.exists()
    partial = failed_observation("first")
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
    check_action(first, dict(code="action_observation_failed", presentation="hades2.error.actionObservationFailed",
                             diagnostic="read failed"), dict(baseline, duplicate=False, **receipt("first")))
    actions["first"] = first
    assert first == replay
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
        ("both", failed_observation("both"), 41),
    ):
        _, (confirmed, replay, blocked, read, cached) = worker([
            change(key), change(key), change("blocked"), status, observe,
        ], [*start, [f"set:A:1:{key}:MetaCurrency:123", json.dumps(result)], ["ack", "lost ACK"], owner])
        error = dict(code="restart_required", presentation="hades2.error.commandResultConnectionLost",
                     diagnostic="lost ACK")
        pending = dict(pid=4242, method="set_resource", requestId=key, outcome="confirmed", receipt=receipt(key))
        state = dict(pid=4242, status="restart_required", scene="unknown", connected=False, catalogGeneration=None,
                     health=health, recovery=pending, **receipt(key))
        if key == "both":
            state["duplicate"] = False
        check_action(confirmed, error, state)
        actions[key] = confirmed
        assert confirmed == replay
        for reply in (blocked, read):
            assert reply["error"] == error
        projected = cached["result"]
        assert projected["status"] == "restart_required" and not projected["connected"] and projected["health"] == health
        assert projected["recovery"]["outcome"] == "confirmed" and "receipt" not in projected["recovery"]
        assert not {"lastAction", "requestId", "applied"} & projected.keys()
        records[key] = check_record(journal, key, "confirmed", receipt(key))
        failed_connect, _ = worker([], [], admitted=False, mode="wrongPeer")
        assert failed_connect["error"]["code"] == "disconnected"
        before = records[key].encode()
        assert journal.read_bytes() == before

        # A replacement worker can acquire a deferred lease for this owner,
        # but that is not evidence to retire the prior confirmed receipt.
        for end, status_frames in ((detach, []), (status, [["status:0", "refusal"]])):
            waiting, (passive, denied, stopped) = worker(
                [observe, change("too-early"), end], [owner, *status_frames], deferred=True)
            lease = waiting["result"]
            assert lease["status"] == "waiting" and lease["connected"]
            assert not lease["hasCurrentRuntimeObservations"] and lease["catalogGeneration"] is None
            state = passive["result"]
            assert state["status"] == "restart_required"
            assert state["recovery"] == {field: value for field, value in pending.items() if field != "receipt"}
            assert not {"health", "requestId", "lastAction", "actionOutcome", "applied"} & state.keys()
            assert denied["error"]["code"] == "disconnected"
            if end == detach:
                assert stopped["result"]["status"] == "disconnected" and not stopped["result"]["connected"]
            else:
                assert stopped["error"] == dict(code="waiting", presentation="hades2.error.commandNotExecuted")
            assert journal.read_bytes() == before

        # An acknowledged first status permits a fresh equal-effect request,
        # never an automatic replay of the original ID.
        fresh = f"fresh-{key}"
        _, (done, repeated) = worker([change(fresh), change(fresh)], [
            *start, [f"set:A:1:{fresh}:MetaCurrency:123", json.dumps(snapshot(2, **receipt(fresh)))], ack,
        ])
        assert done == repeated and done["ok"] is True
        assert all(done["result"][field] == value for field, value in receipt(fresh).items())
        assert not journal.exists()

    # A valid terminal ERROR permits the next fresh read and a new edit,
    # but never replays the earlier command or rewrites its evidence.
    _, (terminal, replay, blocked, fresh, next_edit) = worker([
        change("terminal"), change("terminal"), change("blocked-before-read"), status, change("new"),
    ], [*start, ["set:A:1:terminal:MetaCurrency:123", "terminal-error"], ack,
        ["status:0", json.dumps(snapshot(2))], ack,
        ["set:A:2:new:MetaCurrency:123", json.dumps(snapshot(3, **receipt("new")))], ack])
    assert terminal == replay
    assert terminal["error"]["code"] == "outcome_unknown" and terminal["error"]["completedUnconfirmed"]
    assert terminal["state"]["status"] == "waiting" and terminal["state"]["connected"]
    assert blocked["error"]["code"] == "disconnected"
    assert fresh["ok"] and fresh["result"]["health"] == 42
    assert next_edit["ok"] and next_edit["result"]["requestId"] == "new"
    before = journal.read_bytes()
    terminal_row, = json.loads(before)["requests"]
    assert terminal_row["method"] == "set_resource" and terminal_row["requestId"] == "terminal"
    assert terminal_row["outcome"] == "unconfirmed" and terminal_row["receipt"]["ackSequence"] > 0
    # An independent Worker for the same lifetime may start from new state.
    worker([], start)
    assert journal.read_bytes() == before
    worker([], start, identity="birth-B")
    assert not journal.exists()

    _, (unknown, duplicate, blocked, read, reset_state, stale, cached) = worker([
        change("once"), change("once"), change("blocked"), status, reset, change("stale"), observe,
    ], [*start, ["set:A:1:once:MetaCurrency:123", "lost"], owner, owner])
    lost = dict(code="outcome_unknown", presentation="host.backend.error.targetOutcomeUnknown")
    pending = dict(pid=4242, method="set_resource", requestId="once", outcome="unknown")
    check_action(unknown, lost, dict(baseline, status="restart_required", connected=False, scene="unknown", catalogGeneration=None,
                                          recovery=dict(pending, receipt=None)))
    actions["once"] = unknown
    assert duplicate == unknown
    earlier = dict(lost, earlierAction=True, earlierRequestID="once")  # Refused because of "once", so the warning must not name them.
    for reply in (blocked, read, stale):
        assert reply["error"] == earlier
    for reply in (reset_state, cached):
        assert reply["result"]["status"] == "restart_required"
        assert reply["result"]["recovery"]["outcome"] == "unknown"
        assert "receipt" not in reply["result"]["recovery"]
    records["once"] = check_record(journal, "once", "unknown", None)

    # Replacement only sees the durable record, not the old worker's reply cache.
    before = journal.read_bytes()
    queries, frames = replacement()
    rejected, replies = worker([change("once"), *queries], frames, admitted=False)
    assert rejected["error"] == earlier
    assert replies[0]["error"]["code"] == "disconnected"
    presence = replies[1:]
    statuses = ("restart_required", "restart_required", "not_running", "disconnected")
    for reply, status in zip(presence, statuses, strict=True):
        assert reply["ok"] is True
        state = reply["result"]
        assert state["status"] == status and not state["connected"] and not state["hasCurrentRuntimeObservations"]
        assert state["recovery"] == (pending if status == "restart_required" else None)
        assert not {"lastAction", "requestId", "applied", "health"} & state.keys()
        target = {"kind": "observation"} if status == "not_running" else {"kind": "process", "pid": 4242}
        assert reply["targetScope"] == target
    assert journal.read_bytes() == before
    unidentified, _ = worker([], [], identity=None, admitted=False)
    assert unidentified["error"]["code"] == "disconnected"
    assert journal.read_bytes() == before
    worker([], start, identity="birth-B")
    assert not journal.exists()
    print("Hades II command recovery: outcomes, generation, replacement and PID reuse checked")
    return dict(actions=actions, records=records, rejected=rejected["error"], presence=presence)
