"""A second status can synchronize state. Its receipt must survive worker replacement."""

import json


def check_status_recovery(root, run, journal):
    events = root / "transcript.json.closed.events"
    connect = dict(id="connect", command="connect")
    status = dict(id="refresh", command="status")
    observe = dict(id="passive", command="observe_status")
    owner = ["observe", json.dumps({4242: "birth-A"})]
    ack = ["ack", ""]
    first = dict(scene="run", status="ready", health=43, capabilities=dict(setFeature=True),
                 __trainerObservation=dict(generation="A", revision=1, retained=[]))
    second = dict(first, health=44, __trainerObservation=dict(generation="A", revision=2, retained=[]))
    start = [["status:0", json.dumps(first)], ack]

    def worker(requests, frames, *, identity="birth-A", admitted=True):
        # run waits for the previous worker to exit. Only the disposable home survives.
        events.unlink(missing_ok=True)
        script = dict(pid=4242, identity=identity, resultLimit=8192, seconds=2, connect="ready", frames=frames)
        (root / "transcript.json").write_text(json.dumps(script))
        (root / "requests.json").write_text(json.dumps([connect, *requests]))
        replies = run(root, "swift")
        expected = [name for name, _ in frames]
        if admitted:
            assert replies[0]["result"]["health"] == 43
            expected = ["bootstrap", "ping", "lease", *expected, "close"]
        assert (json.loads(events.read_bytes()) if events.exists() else []) == expected
        return replies

    def check_error(reply, **expected):
        assert reply["targetScope"] == {"kind": "process", "pid": 4242}
        keys = {"pid", "status", "connected", "scene", "catalogGeneration", "health", "recovery",
                "lastAction", "requestId", "actionOutcome", "applied"}
        observed = {k: v for k, v in reply["state"].items() if k in keys}
        assert observed == dict(pid=4242, **expected), observed

    journal.unlink(missing_ok=True)
    previous = dict(requestId="previous", actionOutcome="completed", applied=True,
                    lastAction=dict(command="set_resource", requestId="previous", outcome="completed"))
    unknown = dict(command="set_resource", requestId="earlier", outcome="outcome_unknown")
    for frames, confirmed, receipt in (
        ([["status:1", "{broken"]], False, None),
        ([["status:1", json.dumps(dict(second, runtimeOutcomeUnknown=True, lastAction=unknown))]], False, unknown),
        ([["status:1", json.dumps(dict(second, **previous))], ["ack", "fixture ACK lost"]], True, previous),
    ):
        _, failure, duplicate, fresh_id, passive = worker(
            [status, status, dict(status, id="again"), observe], [*start, *frames, owner])
        assert failure == duplicate
        error = failure["error"]
        assert fresh_id["error"]["code"] == error["code"]
        assert error["code"] == ("restart_required" if confirmed else "outcome_unknown")
        # A decoded status that reports an unknown action is not itself unknown.
        assert error.get("earlierAction", False) == (receipt is unknown)
        assert fresh_id["error"].get("earlierAction", False) == (not confirmed)
        assert error["presentation"] == ("hades2.error.commandResultConnectionLost" if confirmed
                                         else "host.backend.error.targetOutcomeUnknown")
        before = journal.read_bytes()
        document = json.loads(before)
        row, = document["requests"]
        assert row.pop("id")
        assert row == dict(method="status", requestId=None, outcome="confirmed" if confirmed else "unknown",
                           receipt=receipt)
        assert document["identity"] == "birth-A" and document["pid"] == 4242
        action = previous if confirmed else dict(lastAction=receipt)
        for reply in (failure, fresh_id):
            check_error(reply, status="restart_required", connected=not confirmed,
                        scene="unknown" if confirmed else "run", catalogGeneration=None if confirmed else "A",
                        health=44 if receipt else 43, recovery=dict(row, pid=4242), **action)
        state = passive["result"]
        assert not {"lastAction", "requestId", "actionOutcome", "applied"} & state.keys()
        assert state["status"] == "restart_required"
        assert state["recovery"]["method"] == "status" and "receipt" not in state["recovery"]
        if confirmed:
            worker([], start)  # A verified baseline retires the confirmed result, without repeating the action.
        else:
            refused, seen = worker([observe], [owner], admitted=False)
            assert refused["error"]["code"] == "outcome_unknown" and seen["result"]["status"] == "restart_required"
            assert journal.read_bytes() == before
            worker([], start, identity="birth-B")  # Only verified replacement retires uncertainty.
        assert not journal.exists()

    # A refusal has no action of its own, even when the preceding snapshot did.
    prior = ["status:0", json.dumps(dict(first, **previous))]
    _, refused, fresh = worker([status, dict(status, id="fresh")],
                               [prior, ack, ["status:1", "refusal"], ["status:1", json.dumps(second)], ack])
    check_error(refused, status="waiting", connected=True, scene="run", catalogGeneration="A",
                health=43, recovery=None, lastAction=None)
    assert refused["error"]["code"] == "waiting" and fresh["result"]["health"] == 44
    assert not journal.exists()
    print("Hades II warm status: clean refusal, durable unknown and confirmed receipts across worker replacement")
