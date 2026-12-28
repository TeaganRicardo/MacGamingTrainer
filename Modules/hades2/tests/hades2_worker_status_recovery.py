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
    # The absence of a terminal ticket and a lost ACK are still real
    # transport failures. Neither is a business-level completed mismatch.
    for frames, confirmed, receipt in (
        ([["status:1", "{broken"]], False, None),
        ([["status:1", json.dumps(dict(second, **previous))], ["ack", "fixture ACK lost"]], True, previous),
    ):
        _, failure, duplicate, fresh_id, passive = worker(
            [status, status, dict(status, id="again"), observe], [*start, *frames, owner])
        assert failure == duplicate
        error = failure["error"]
        assert fresh_id["error"]["code"] == error["code"]
        assert error["code"] == ("restart_required" if confirmed else "outcome_unknown")
        assert not error.get("completedUnconfirmed", False)
        assert not error.get("earlierAction", False)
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
        action = previous if confirmed else dict(lastAction=None)
        for reply in (failure, fresh_id):
            check_error(reply, status="restart_required", connected=False,
                        scene="unknown", catalogGeneration=None,
                        health=44 if confirmed else 43, recovery=dict(row, pid=4242), **action)
        state = passive["result"]
        assert not {"lastAction", "requestId", "actionOutcome", "applied"} & state.keys()
        assert state["status"] == "restart_required" and not state["connected"]
        assert not state["hasCurrentRuntimeObservations"]
        assert state["recovery"]["method"] == "status" and "receipt" not in state["recovery"]
        if confirmed:
            worker([], start)  # A verified baseline retires the confirmed result, without repeating the action.
        else:
            refused, seen = worker([observe], [owner], admitted=False)
            assert refused["error"]["code"] == "outcome_unknown" and seen["result"]["status"] == "restart_required"
            assert journal.read_bytes() == before
            worker([], start, identity="birth-B")  # Only verified replacement retires unfinished execution.
        assert not journal.exists()

    # A current status may observe the earlier terminal async result. It is
    # not a second unknown command and must not disable fresh observations.
    third = dict(second, health=45, __trainerObservation=dict(generation="A", revision=3, retained=[]))
    async_status = lambda row: json.dumps(dict(row, runtimeOutcomeUnknown=True, lastAction=unknown))
    _, seen, replay, blocked, fresh, passive = worker(
        [status, status, dict(id="blocked", command="set_resource", params=dict(resource="MetaCurrency", amount=5)),
         dict(status, id="fresh"), observe],
        [*start, ["status:1", async_status(second)], ack,
         ["status:2", async_status(third)], ack, owner])
    assert seen == replay
    assert seen["ok"] is True and seen["result"]["health"] == 44
    assert seen["result"]["runtimeOutcomeUnknown"] and seen["result"]["lastAction"] == unknown
    assert blocked["error"]["code"] == "outcome_unknown" and blocked["error"]["earlierAction"]
    assert blocked["error"]["earlierRequestID"] == "earlier"
    assert fresh["ok"] and fresh["result"]["health"] == 45
    projected = passive["result"]
    assert projected["connected"] and projected["status"] == "ready" and projected["health"] == 45
    assert not {"lastAction", "requestId", "actionOutcome", "applied"} & projected.keys()
    saved = json.loads(journal.read_bytes())
    row, = saved["requests"]
    assert (row["method"], row["requestId"], row["outcome"]) == ("set_resource", "earlier", "unconfirmed")
    assert row["receipt"] == unknown and projected["recovery"]["requestId"] == "earlier"
    # A verified replacement lifetime is the only thing that retires the
    # historical row, not the subsequent status or its successful ACK.
    worker([], start, identity="birth-B")
    assert not journal.exists()

    # A terminal native ERROR has an explicit ACK ticket, unlike the lost
    # transport above. A later status establishes a new current baseline.
    # The intermediate page ACK transfers bytes; it must not settle the status.
    first_page = json.dumps(dict(__trainerStatusPage="{", offset=0, totalBytes=9000))
    for terminal_frames in ([["status:1", "terminal-error"]],
                            [["status:1", first_page], ack, ["page::1", "terminal-error"]]):
        _, terminal, replay, fresh, passive = worker(
            [status, status, dict(status, id="again"), observe],
            [*start, *terminal_frames, ack, ["status:0", json.dumps(second)], ack, owner])
        assert terminal == replay
        assert terminal["error"]["code"] == "outcome_unknown" and terminal["error"]["completedUnconfirmed"]
        waiting = terminal["state"]
        assert waiting["connected"] and waiting["status"] == "waiting"
        assert not waiting["hasCurrentRuntimeObservations"] and waiting["catalogGeneration"] is None
        assert fresh["ok"] and fresh["result"]["health"] == 44
        assert passive["ok"] and passive["result"]["status"] == "ready"
        row, = json.loads(journal.read_bytes())["requests"]
        assert row["method"] == "status" and row["outcome"] == "unconfirmed"
        assert row["receipt"]["ackSequence"] > 0
        before = journal.read_bytes()
        worker([], start)
        assert journal.read_bytes() == before
        worker([], start, identity="birth-B")
        assert not journal.exists()

    # A refusal has no action of its own, even when the preceding snapshot did.
    prior = ["status:0", json.dumps(dict(first, **previous))]
    _, refused, fresh = worker([status, dict(status, id="fresh")],
                               [prior, ack, ["status:1", "refusal"], ["status:1", json.dumps(second)], ack])
    check_error(refused, status="waiting", connected=True, scene="run", catalogGeneration="A",
                health=43, recovery=None, lastAction=None)
    assert refused["error"]["code"] == "waiting" and fresh["result"]["health"] == 44
    assert not journal.exists()
    print("Hades II warm status: clean refusal, prior async uncertainty, terminal ACK, true unknown and confirmed receipts")
