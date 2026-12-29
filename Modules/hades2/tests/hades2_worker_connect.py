"""The Connect boundary with a scripted peer, never a debugger or a game."""

import json


def check_connect(root, run, directory):
    journal = directory / "runtime-recovery.json"
    journal.parent.mkdir(parents=True, exist_ok=True)
    trace = root / "transcript.json.closed.events"
    closed = root / "transcript.json.closed"
    connect = dict(id="connect", command="connect", params=dict(probeRuntime=True, recoverLostAttach=True))
    status = dict(id="status", command="status")
    row = dict(scene="run", status="ready", health=42, capabilities=dict(setFeature=True, setResource=False),
               __trainerObservation=dict(generation="first", revision=1, retained=[]))
    bootstrap = ["bootstrap"]
    ping = [*bootstrap, "ping"]
    attempt = [*ping, "lease", "status:0"]
    acknowledged = [*attempt, "ack"]

    def check(mode, expected, failure=None, prior=None, method="set_resource", presentation=None):
        trace.unlink(missing_ok=True)
        closed.unlink(missing_ok=True)
        journal.unlink(missing_ok=True)
        if prior:
            previous = dict(id="prior", method=method, requestId="before", outcome=prior,
                            receipt={"applied": True} if prior == "confirmed" else None)
            journal.write_text(json.dumps(dict(schemaVersion=1, pid=4242, identity="birth-A", requests=[previous])))
        first = dict(row)
        if mode == "missing":
            del first["__trainerObservation"]
        elif mode == "numeric":
            first["capabilities"] = dict(setFeature=1)
        elif mode == "waiting":
            first.update(scene="loading", status="waiting")
        second = dict(row, health=43, __trainerObservation=dict(generation="first", revision=2, retained=[]))
        first_body = json.dumps(first)
        if mode in ("missing", "numeric"):
            first_body = "terminal:" + first_body
        frames = [["status:0", first_body], ["ack", "lost" if mode == "ackLost" else ""],
                  ["status:1", json.dumps(second)], ["ack", ""]]
        if mode in ("paged", "latePage"):
            encoded = json.dumps(dict(first, padding="a" * 8200))
            frames[:1] = [["status:0", json.dumps(dict(__trainerStatusPage=encoded[:4096], offset=0, totalBytes=len(encoded)))],
                          ["ack", ""],
                          ["page::4096", json.dumps(dict(__trainerStatusPage=encoded[4096:], offset=4096, totalBytes=len(encoded)))]]
        transcript = dict(pid=4242, identity="birth-A", resultLimit=8192, seconds=2, connect=mode, frames=frames)
        (root / "transcript.json").write_text(json.dumps(transcript))
        requests = [connect, connect, status]
        if failure == "restart_required":
            # A new ID revalidates the route. Explicit taint/retained peer
            # evidence or the actual journal still prevents a new lease.
            requests.append(dict(connect, id="second-connect"))
        (root / "requests.json").write_text(json.dumps(requests))
        reply, replay, refresh, *retry = run(root, "swift")
        assert reply == replay
        if failure == "restart_required":
            assert retry[0]["error"]["code"] == failure
        events = json.loads(trace.read_bytes()) if trace.exists() else []
        assert events == expected, (mode, events, expected)
        if "lease" in events:
            release = json.loads(closed.read_bytes())
            assert release["calls"] == 1 and release["allowSpeedReset"] == (failure is None)
        else:
            assert not closed.exists()
        if failure:
            assert reply["error"]["code"] == failure, (mode, reply)
            # Only Connect's own lost result may be named after Connect.
            assert reply["error"].get("earlierAction", False) == (failure == "outcome_unknown" and prior == "unknown"), reply
            if mode in ("missing", "numeric"):
                assert reply["error"]["completedUnconfirmed"]
            if prior == "unknown" and failure == "outcome_unknown":
                assert reply["error"]["earlierRequestID"] == "before"
            if presentation:
                assert reply["error"]["presentation"] == "hades2.error." + presentation, (mode, reply)
                assert reply["error"].get("diagnostic") == "recorded reason", (mode, reply)
            if presentation == "attachDenied":  # Keep the reason in the wire evidence.
                assert reply["error"].get("arguments") == ["recorded reason"], reply
            assert refresh["error"]["code"] == "disconnected"
        else:
            assert reply["targetScope"] == {"kind": "process", "pid": 4242}
            result = reply["result"]
            assert result["connected"] and result["catalogGeneration"] == "first" and result["health"] == 42
            assert result["status"] == first["status"] and not result["capabilities"]["setResource"]
            assert refresh["result"]["health"] == 43
        return json.loads(journal.read_bytes())["requests"] if journal.exists() else []

    success = [*acknowledged, "status:1", "ack", "close"]
    assert not check("ready", success, prior="confirmed")
    assert not check("waiting", success)
    assert not check("paged", [*acknowledged, "page::4096", "ack", "status:1", "ack", "close"])
    # The deadline passes as the status reply, its journal row or its ACK completes.
    # The game has run the status, so the connection is made, never refused.
    for mode in ("lateStatus", "lateConfirm", "lateACK"):
        assert not check(mode, success)
    expired = check("latePage", [*acknowledged, "close"], "outcome_unknown")
    assert len(expired) == 1 and expired[0]["outcome"] == "unknown"
    assert not check("beforeSend", [], "disconnected")
    # A clean refusal keeps no receipt, so the player may connect again without a restart.
    for code, failure, presentation in (
        ("incompatible", "incompatible", "commandConnectionUnavailable"),
        ("runtime_not_ready", "runtime_not_ready", "commandConnectionUnavailable"),
        ("attach_denied", "attach_denied", "attachDenied"),
        ("not_connected", "disconnected", "notAttached"),
        ("debugger_lost", "disconnected", "notAttached"),
    ):
        assert not check("refusal:" + code, bootstrap, failure, presentation=presentation)
    for code in ("outcome_unknown", "unlisted"):
        kept, = check("refusal:" + code, bootstrap, "outcome_unknown")
        assert (kept["method"], kept["outcome"]) == ("transport.bootstrap_mailbox", "unknown")
    assert not check("notStarted", [*attempt, "close"], "waiting")
    assert not check("wrongPeer", ping, "disconnected")
    assert not check("notReady", ping, "disconnected")
    assert not check("rejectedPing", ping, "disconnected")
    assert not check("latePing", ping, "disconnected")
    assert not check("replacedLease", [*ping, "lease", "close"], "disconnected")
    assert not check("stalledLease", ping, "waiting")
    assert not check("taintedLease", [*ping, "lease", "close", "warmPing"], "restart_required")
    assert not check("tainted", [*ping, "warmPing"], "restart_required")
    # Warm Connect reuses a healthy resident without re-running bootstrap,
    # refuses tainted/invalid peers without bootstrapping, and still honors
    # unresolved recovery journal entries before any peer IPC.
    assert not check("warm:ready", ["warmPing", "lease", "status:0", "ack", "status:1", "ack", "close"], prior="confirmed")
    assert not check("warm:absent", ["warmPing", *success])
    assert not check("warm:tainted", ["warmPing", "warmPing"], "restart_required")
    assert not check("warm:notReady", ["warmPing"], "waiting")
    assert not check("warm:wrongPeer", ["warmPing"], "disconnected")
    check("warm:ready", [], "restart_required", prior="unknown", method="transport.bootstrap_mailbox")
    check("ready", [], "restart_required", prior="unknown", method="transport.bootstrap_mailbox")
    prior = check("ready", [], "outcome_unknown", prior="unknown")
    assert len(prior) == 1 and prior[0]["id"] == "prior" and prior[0]["outcome"] == "unknown"
    pending = check("pending", bootstrap, "outcome_unknown", prior="confirmed")
    assert [(r["method"], r["outcome"]) for r in pending] == [
        ("set_resource", "confirmed"), ("transport.bootstrap_mailbox", "unknown")]
    for mode in ("missing", "numeric"):
        rows = check(mode, [*acknowledged, "close"], "outcome_unknown")
        assert len(rows) == 1 and rows[0]["method"] == "status" and rows[0]["outcome"] == "unconfirmed"
    rows = check("beforeACK", [*attempt, "close"], "disconnected")
    assert len(rows) == 1 and rows[0]["method"] == "status" and rows[0]["outcome"] == "unknown"
    for mode in ("ackLost", "replaced"):
        steps = [*acknowledged, "close"] + (["warmPing"] if mode == "ackLost" else [])
        rows = check(mode, steps, "restart_required" if mode == "ackLost" else "disconnected")
        assert len(rows) == 1 and rows[0]["method"] == "status" and rows[0]["outcome"] == "confirmed"
    print("Hades II scripted Connect: release, peer, status, ACK, journal and replay checked")

    # A deferred Connect owns a verified lease, not an observed generation.
    # Only the first explicit status may publish the reader. All commands here
    # run in one worker, including release and re-acquisition of the same peer.
    defer = dict(id="defer", command="connect", params=dict(probeRuntime=False))
    observe = dict(id="observe", command="observe_status")
    disconnect = dict(id="detach", command="disconnect")
    owner = ["observe", json.dumps({4242: "birth-A"})]
    lease = [*ping, "lease"]
    ack = ["ack", ""]
    first = ["status:0", json.dumps(row)]

    def journey(mode, requests, frames, events, *, reset=False, after_close=0, profiles=False):
        journal.unlink(missing_ok=True)
        trace.unlink(missing_ok=True)
        closed.unlink(missing_ok=True)
        transcript = dict(pid=4242, identity="birth-A", resultLimit=8192, seconds=2, connect=mode, frames=frames)
        if profiles: transcript["profiles"] = True
        (root / "transcript.json").write_text(json.dumps(transcript))
        (root / "requests.json").write_text(json.dumps(requests))
        replies = run(root, "swift")
        assert json.loads(trace.read_bytes()) == events, (mode, replies)
        assert json.loads(closed.read_bytes()) == dict(
            calls=events.count("close"), frames=len(frames) - after_close, allowSpeedReset=reset)
        return replies

    fresh = dict(row, health=66, __trainerObservation=dict(generation="second", revision=1, retained=[]))
    blocked = dict(id="blocked", command="set_resource", params=dict(resource="MetaCurrency", amount=7))
    catalog = dict(id="catalog", command="catalog", params=dict(generation="first"))
    replies = journey("ready", [
        dict(id="invalid", command="connect", params=dict(probeRuntime=0)), defer, defer, observe,
        blocked, catalog, dict(connect, id="busy"), status, status, disconnect, disconnect,
        dict(status, id="offline"), connect,
    ], [owner, first, ack,
        ["mutate:disable_all:first:1", json.dumps(dict(row, __trainerObservation=dict(generation="first", revision=2, retained=[]),
                                                     actionOutcome="completed", applied=True,
                                                     lastAction=dict(command="disable_all", outcome="completed")))], ack,
        ["status:0", json.dumps(fresh)], ack],
        [*lease, "observe", "status:0", "ack", "mutate:disable_all:first:1", "ack", "close", *acknowledged, "close"], reset=True)
    invalid, waiting, repeated, passive, write, empty, busy, ready, same, detached, again, offline, warm = replies
    assert invalid["error"]["code"] == busy["error"]["code"] == "invalid_request"
    assert waiting == repeated and ready == same and detached == again
    for reply in (waiting, passive):
        state = reply["result"]
        assert reply["targetScope"] == {"kind": "process", "pid": 4242}
        assert state["connected"] and state["status"] == "waiting" and state["scene"] == "loading"
        assert not state["hasCurrentRuntimeObservations"] and state["catalogGeneration"] is None
        assert not state["capabilities"]["setFeature"] and "health" not in state
    assert write["error"]["code"] == offline["error"]["code"] == "disconnected"
    assert not empty["result"] and ready["result"]["health"] == 42
    released = detached["result"]
    assert not released["connected"] and released["status"] == "disconnected" and released["health"] == 42
    assert released["catalogGeneration"] is None and not released["capabilities"]["setFeature"]
    assert warm["result"]["health"] == 66 and warm["result"]["catalogGeneration"] == "second"
    assert not journal.exists()

    # Disconnect's native reset is separate from local retirement. A
    # definitely refused or terminal unconfirmed reset leaves a healthy
    # route that can reconnect, unlike actual loss or a withheld ACK.
    cleared = dict(row, __trainerObservation=dict(generation="first", revision=2, retained=[]),
                   actionOutcome="completed", applied=True,
                   lastAction=dict(command="disable_all", outcome="completed"))
    for fault, reset_reply, acknowledgement, code, outcome in (
        ("refused", "refusal", [], "waiting", None),
        ("lost", "lost", [], "outcome_unknown", "unknown"),
        ("malformed", "terminal:{}", [["ack", ""]], "outcome_unknown", "unconfirmed"),
        ("lost-ack", json.dumps(cleared), [["ack", "lost reset ACK"]], "restart_required", "confirmed"),
    ):
        reattach = fault in ("refused", "malformed")
        events = [*acknowledged, "mutate:disable_all:first:1", *(["ack"] if acknowledgement else []), "close"]
        frames = [first, ack, ["mutate:disable_all:first:1", reset_reply], *acknowledgement]
        if reattach:
            # A fresh Connect, not an automatic retry of the old reset.
            frames.extend([first, ack])
            events.extend([*acknowledged, "close"])
        elif fault == "lost-ack":
            events.append("warmPing")
        joined, failed, duplicate, retried = journey("ready", [
            connect, disconnect, disconnect, dict(connect, id="retry"),
        ], frames, events, reset=reattach)
        assert joined["ok"] and failed == duplicate, (fault, joined, failed, duplicate)
        assert failed["error"]["code"] == code and retried["ok"] is reattach, (fault, failed, retried)
        if fault == "malformed":
            assert failed["error"]["completedUnconfirmed"]
        state = failed["state"]
        assert not state["connected"], (fault, state)
        assert state["hasCurrentRuntimeObservations"] is False and state["catalogGeneration"] is None
        assert not any(state["activeFeatures"].values()), (fault, state)
        if outcome is None:
            assert state["recovery"] is None and not journal.exists(), (fault, state)
        else:
            assert state["recovery"]["outcome"] == outcome, (fault, state)
            record, = json.loads(journal.read_bytes())["requests"]
            assert record["method"] == "disable_all" and record["outcome"] == outcome, (fault, record)
    # Lua can release local hooks after an earlier action closed native trust.
    # ACK that cleanup and release the independent speed lease, but do not
    # claim that the native effects were restored or settle the earlier action.
    earlier = dict(command="set_rerolls", requestId="prior", outcome="outcome_unknown")
    def uncertain(revision):
        return json.dumps(dict(row, __trainerObservation=dict(generation="first", revision=revision, retained=[]),
                               runtimeOutcomeUnknown=True, lastAction=earlier))
    for reset in (False, True):
        commands, frames, events = [connect], [first, ack], [*acknowledged]
        if reset:
            commands.append(dict(id="disable", command="disable_all"))
        commands.append(disconnect)
        for revision in range(1, len(commands)):
            event = f"mutate:disable_all:first:{revision}"
            frames.extend([[event, uncertain(revision + 1)], ack])
            events.extend([event, "ack"])
        replies = journey("ready", commands, frames, [*events, "close"], reset=True)
        assert all(reply["ok"] for reply in replies), replies
        if reset:
            assert replies[1]["result"]["localCleanup"] == "host.backend.error.intentClearedEffectsUnconfirmed"
        detached = replies[-1]["result"]
        assert not detached["connected"] and detached["localCleanup"] == "host.backend.error.effectsUnconfirmed"
        record, = json.loads(journal.read_bytes())["requests"]
        assert record["outcome"] == "unconfirmed" and record["receipt"] == earlier

    print("Hades II explicit disconnect: reset receipt, refusal, unknown fence and lost ACK checked")

    def paged(key, body):
        # A page ACK releases the bytes, never the pending business outcome.
        encoded = json.dumps(dict(json.loads(body), padding="a" * 8200))
        return [[key, json.dumps(dict(__trainerStatusPage=encoded[:4096], offset=0, totalBytes=len(encoded)))],
                ack, ["page::4096", json.dumps(dict(__trainerStatusPage=encoded[4096:], offset=4096,
                                                   totalBytes=len(encoded)))], ack]

    # Both locks carry a Host request ID for deduplication. Their resident
    # response is a plain observation, so it may need continuation pages.
    for command, params in (("lock_resource", dict(resource="MetaCurrency", locked=True)),
                            ("lock_rerolls", dict(locked=True))):
        lock = dict(id="lock", command=command, params=params)
        event = "mutate:" + command + ":first:1"
        body = json.dumps(dict(row, health=64, __trainerObservation=dict(generation="first", revision=2, retained=[])))
        joined, locked, repeated = journey("ready", [connect, lock, lock],
            [first, ack, *paged(event, body)], [*acknowledged, event, "ack", "page::4096", "ack", "close"], reset=True)
        assert joined["ok"] and locked["ok"] and locked == repeated, locked
        assert locked["result"]["health"] == 64 and not journal.exists()
    print("Hades II paged resource and reroll locks completed once and retired their journals")

    # The Pack sends one Quit command. The existing same-lifetime Worker
    # performs the durable reset, native cleanup and release, never an attach.
    # Connect first replays the saved setting in the same lease.
    prefs = directory / "desired-state.json"
    old_prefs = prefs.read_bytes()
    try:
        prefs.write_text('{"invincibility":true}')
        quit_request = dict(id="quit", command="finish_session")
        def completed(command, revision):
            return json.dumps(dict(row, __trainerObservation=dict(generation="first", revision=revision, retained=[]),
                                   actionOutcome="completed", applied=True, lastAction=dict(command=command, outcome="completed")))

        join = [first, ack, ["replay:first:1:invincibility", completed("replay_preferences", 2)], ack]
        joining = [*acknowledged, "replay:first:1:invincibility", "ack"]
        joined, finished = journey("ready", [connect, quit_request],
            [first, ack, *paged(*join[2]), owner, owner, owner,
             *paged("mutate:disable_all:first:2", completed("disable_all", 3)),
             owner, ["mutate:disable_all:first:3", completed("disable_all", 4)], ack],
            [*joining, "page::4096", "ack", "observe", "observe", "observe", "mutate:disable_all:first:2",
             "ack", "page::4096", "ack", "observe", "mutate:disable_all:first:3", "ack", "close"],
            reset=True, profiles=True)
        assert joined["ok"] and finished["ok"] and finished["result"]["connected"] is False, finished
        assert json.loads(prefs.read_bytes())["invincibility"] is False
        assert not journal.exists()

        # A replacement with the same PID but a different lifetime is never
        # touched. The reset is durable and the captured lease still closes.
        prefs.write_text('{"invincibility":true}')
        replacement = ["observe", json.dumps({4242: "birth-B"})]
        joined, finished = journey("ready", [connect, quit_request], [*join, replacement],
            [*joining, "observe", "close"], reset=True, profiles=True)
        assert joined["ok"] and finished["ok"] and finished["result"]["connected"] is False, finished
        assert json.loads(prefs.read_bytes())["invincibility"] is False
        assert not journal.exists()
    finally:
        prefs.write_bytes(old_prefs)
    print("Hades II Pack quit: durable reset, owned native cleanup, and replacement-lifetime refusal checked")

    # A warm status refused before dispatch has no receipt, even when the
    # previous snapshot did. Reacquire explicitly; never reuse its generation.
    prior = ["status:0", json.dumps(dict(row, hasCurrentRuntimeObservations=True, requestId="old",
                                        actionOutcome="completed", applied=True,
                                        lastAction=dict(command="set_resource", requestId="old", outcome="completed")))]
    refused = ["status:1", "disconnected"]
    reconnect = dict(connect, id="again")
    _, lost, replay, passive, write, empty, ready, repeated, latest = journey("ready", [
        connect, status, status, observe, blocked, catalog, reconnect, status, dict(observe, id="latest"),
    ], [prior, ack, refused, owner, ["status:0", json.dumps(fresh)], ack, owner],
        [*acknowledged, "status:1", "close", "observe", *acknowledged, "observe", "close"], reset=True)
    assert lost == replay == repeated
    assert lost["error"] == dict(code="disconnected", presentation="hades2.error.notConnected")
    assert lost["targetScope"] == dict(kind="process", pid=4242)
    state = lost["state"]
    assert state["status"] == "disconnected" and not state["connected"] and state["scene"] == "unknown"
    assert state["health"] == 42 and state["catalogGeneration"] is None and not state["capabilities"]["setFeature"]
    assert not state["hasCurrentRuntimeObservations"] and state["lastAction"] is None and state["recovery"] is None
    assert not {"requestId", "actionOutcome", "applied"} & state.keys()
    assert passive["result"]["status"] == "disconnected" and "health" not in passive["result"]
    assert write["error"]["code"] == "disconnected" and not empty["result"]
    for reply in (ready, latest):
        assert reply["result"]["health"] == 66 and reply["result"]["catalogGeneration"] == "second"
    assert not journal.exists()

    _, lost, passive, retry = journey("closeLost", [connect, status, observe, reconnect],
        [prior, ack, refused, owner], [*acknowledged, "status:1", "close", "observe", "warmPing"], after_close=1)
    assert lost["error"]["code"] == retry["error"]["code"] == "restart_required"
    assert lost["state"]["status"] == passive["result"]["status"] == "restart_required"
    assert not lost["state"]["connected"] and not lost["state"]["hasCurrentRuntimeObservations"]
    assert lost["state"]["lastAction"] is None and not journal.exists()

    waiting_row = ["status:0", json.dumps(dict(row, scene="loading", status="waiting"))]
    _, still_waiting = journey("ready", [defer, status], [waiting_row, ack], [*acknowledged, "close"], reset=True)
    assert still_waiting["result"]["status"] == "waiting" and still_waiting["result"]["catalogGeneration"] == "first"
    journey("ready", [defer], [], [*lease, "close"])  # EOF before any observation.
    _, canceled, fresh = journey("ready", [defer, disconnect, connect], [first, ack],
                                [*lease, "close", *acknowledged, "close"], reset=True)
    assert not canceled["result"]["connected"] and fresh["result"]["status"] == "ready"
    for mode in ("replacedDeferred", "lateDeferred"):
        _, _, failed, refused = journey(mode, [defer, observe, status, dict(status, id="after")],
                                        [owner], [*lease, "observe", "close"])
        assert failed["error"]["code"] == refused["error"]["code"] == "disconnected"
        assert not journal.exists()
    _, failed, replay, refused, retry = journey("ready", [defer, status, status, dict(status, id="after"), connect],
                                                [first, ["ack", "lost"]], [*acknowledged, "close", "warmPing"])
    assert failed == replay and failed["error"]["code"] == retry["error"]["code"] == "restart_required"
    assert refused["error"]["code"] == "disconnected"
    receipt, = json.loads(journal.read_bytes())["requests"]
    assert receipt["method"] == "status" and receipt["outcome"] == "confirmed"
    _, failed, blocked, same_owner, replacement = journey(
        "closeLost", [defer, disconnect, connect, observe, dict(observe, id="replacement")],
        [owner, ["observe", json.dumps({4242: "birth-B"})]], [*lease, "close", "warmPing", "observe", "observe"], after_close=2)
    assert failed["error"]["code"] == blocked["error"]["code"] == "restart_required"
    assert not journal.exists()
    assert same_owner["result"]["status"] == "restart_required" and not same_owner["result"]["connected"]
    assert replacement["result"]["status"] == "disconnected" and not replacement["result"]["connected"]
    print("Hades II deferred Connect: waiting, first ACK, ownership, release and clean reconnect checked")

    from hades2_worker_status_recovery import check_status_recovery
    check_status_recovery(root, run, journal)
