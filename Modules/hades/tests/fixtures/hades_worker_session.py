"""Run the real Hades session router with a cooperating release child and a typed mailbox."""

import json
from pathlib import Path
import platform
import shutil
import subprocess
import sys
from time import perf_counter

import build_swift_worker
from diagnostics_report_contract import assert_diagnostic_report
from hades_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture


def check_stale_session(root, launcher, invoke, worker):
    for boundary in ("disconnect", "disable_all", "finish_session", "status"):
        home = root / ("disconnect-stale-" + boundary)
        home.mkdir()
        (home / "received").touch()
        stale = dict(id="stale", command="spawn_reward",
                     params={"target": {"heroId": "hero"}, "reward": "ZeusUpgrade"})
        commands = [
            dict(id="intent", command="set_feature", params={"feature": "invincibility", "value": True}),
            dict(id="speed", command="set_feature", params={"feature": "gameSpeed", "value": 2.5}),
            dict(id="join", command="connect"), stale, stale,
            dict(id="after", command=boundary),
        ]
        if boundary == "status":
            commands.append(dict(id="report", command="diagnostics"))
        if boundary in ("status", "disable_all"):
            commands.append(dict(id="cleanup", command="disconnect"))
        rows = invoke(home, launcher, commands, worker=worker)["replies"]
        assert rows[2]["result"]["features"]["gameSpeed"]["actual"] == 2.5
        assert rows[3] == rows[4] and rows[3]["error"]["presentation"] == "hades.error.staleRoom"
        state = rows[3]["state"]
        assert state["connected"] and not state["heroReady"] and state["status"] == "waiting", state
        assert not state["target"].get("heroId") and not state.get("resourcesReady")
        assert "world" not in state and "traits" not in state
        assert all(row["ok"] for row in rows[5:]), rows[5:]
        if boundary == "status":
            assert rows[5]["result"]["heroReady"] and rows[5]["result"]["connected"]
            checks = {check["id"]: check for check in assert_diagnostic_report(rows[6])["checks"]}
            assert checks["luaRevision"]["ok"] and checks["luaRevision"]["detail"] == "fixture-gameplay-42"
            assert checks["nativeMailbox"]["ok"] and checks["nativeMailbox"]["detail"] == "hades.diagnostics.detail.commandReceived"
            if platform.machine() == "arm64":
                assert checks["rosetta"]["ok"] and checks["rosetta"]["detail"] == "hades.diagnostics.detail.rosettaActive"
            else:
                assert checks["rosetta"]["status"] == "unknown"
        events = (home / "trace").read_text().splitlines()
        assert events.count("stale-room") == 1 and events.count("ping") == 1, events
        assert events.index("stale-room") < events.index("disable_all") < events.index("speed:1.0") < events.index("close"), events
        assert not (home / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json").exists()
    print("Hades stale scene: stale controls retired, status refresh and cleanup on the same session passed")


def check_worker_session(root, launcher, invoke, metric_manifest=None):
    worker = root / "session-worker"
    home = root / "session"
    home.mkdir()
    started = perf_counter()
    build_swift_worker.build_worker("hades", worker, optimize=False, source_overrides={
        "HadesWorkerRuntime.swift": Path(__file__).with_name("WorkerSession.swift").read_text(encoding="utf-8"),
    })
    print(f"mgt_hades_catalog_compile build=session-worker wall_seconds={perf_counter() - started:.3f}", flush=True)
    started = perf_counter()
    subprocess.run(["swiftc", build_swift_worker.ROOT / "tests/fixtures/swift/BootstrapChild.swift",
                    "-o", home / "Child"], check=True, timeout=90)
    print(f"mgt_hades_catalog_compile build=session-child wall_seconds={perf_counter() - started:.3f}", flush=True)

    commands = ["launch", "connect", "connect", "status", "connect", "observe_status", "diagnostics",
                "disconnect", "connect", "set_feature", "status", "connect", "status", "disconnect"]
    batch = [dict(id=str(i), command=command) for i, command in enumerate(commands)]
    batch[2] = batch[1]
    batch[9]["params"] = {"feature": "invincibility", "value": True}
    result = invoke(home, launcher, batch, worker=worker)
    rows = result["replies"]
    # The game runs already, so Steam is not asked to open it.
    assert rows[0]["error"]["code"] == "game_running", rows[0]
    assert rows[1] == rows[2] and rows[1]["result"]["status"] == "waiting" and not rows[1]["result"]["heroReady"]
    for seq, index in enumerate([1, 3, 4, 6, 8], start=1):
        assert rows[index]["targetScope"] == {"kind": "process", "pid": result["pid"]}
        assert rows[index]["result"]["connected"] and rows[index]["result"]["target"]["heroId"] == f"hero-{seq}"
    for index in [5, 7, 12, 13]:
        assert not rows[index]["result"]["connected"]
    report = {check["id"]: check for check in assert_diagnostic_report(rows[6])["checks"]}
    assert report["connection"]["ok"] and report["hero"]["detail"] == "hero-4"
    assert report["luaRevision"]["status"] == "unknown" and not report["luaRevision"]["ok"]
    assert not rows[9]["ok"] and rows[9]["state"]["connected"]
    assert all(rows[i]["error"]["code"] == "restart_required" and not rows[i]["state"]["connected"] for i in [10, 11])
    data = home / "Library/Application Support/MacGamingTrainer/hades"
    assert not (data / "preferences.json").exists()
    document = json.loads((data / "runtime-request.json").read_bytes())
    assert document["schemaVersion"] == 5 and len(document["requests"]) == 1
    receipt = document["requests"][0]
    assert receipt["outcome"] == "confirmed" and receipt["receipt"]["heroId"] == "hero-6"
    assert (home / "trace").read_text().splitlines() == [
        "ping", "bootstrap", "ping", "configure", "ack",
        "status", "ack", "status", "ack", "status", "ack", "disable_all", "disable-ack", "close", "ping", "status", "ack", "status", "close",
    ]
    print("Hades worker session: cold, duplicate, passive, fresh status, warm reuse, lost ACK and non-replay")

    if metric_manifest is not None:
        other = root / "metric-preentry"
        other.mkdir()
        shutil.copy2(home / "Child", other / "Child")
        replies = invoke(other, launcher, [dict(id=str(i), command=command) for i, command in
                         enumerate(("status", "connect", "status", "status"))],
                         worker=worker, module=metric_manifest)["replies"]
        controls = [row["result"]["workbench"]["controls"] for row in replies]
        tokens = [row["health"]["preEntry"] for row in controls]
        assert [row["phase"] for row in tokens] == ["awaitingOwner", "awaitingOwner", "eligibleOwner", "eligibleOwner"]
        assert tokens[0]["token"] == tokens[1]["token"] == tokens[2]["token"] != tokens[3]["token"]
        assert "value" not in controls[0]["health"] and "value" not in controls[1]["health"]
        assert controls[2]["health"]["value"] == 30 and controls[2]["maxHealth"]["value"] == 50
        assert controls[2]["healthLock"]["preEntry"] == tokens[2]
        assert controls[2]["health"]["binding"]["target"]["metricOwner"] == "same-Hero/map-A"
        assert controls[3]["health"]["binding"]["target"]["metricOwner"] == "same-Hero/map-B"
        assert not any(method in (other / "trace").read_text().splitlines() for method in ("set_value", "lock_vital"))

    # A failed preference write outlives its session, even when the save
    # remains readable and the hero is still loading. Only Connect can clear it.
    for boundary in ("disconnect", "reload_preferences"):
        other = root / ("lock-recovery-" + boundary)
        other.mkdir()
        (other / "received").touch()
        edit = dict(command="lock_resource", params={"resource": "Gems", "locked": True,
                                                    "expectedResourceOwner": "fixture/save-A"})
        requests = [
            dict(id="seed", command="disable_all"),
            dict(id="initial", command="connect"),
            dict(id="failed", **edit),
            dict(id="boundary", command=boundary),
            dict(id="offline", command="set_feature", params={"feature": "invincibility", "value": True}),
            dict(id="stale", command="connect"),
            dict(id="blocked", **edit),
            dict(id="matched", command="status"),
            dict(id="unverified", **edit),
            dict(id="verified", command="connect"),
            dict(id="allowed", **edit),
        ]
        replies = {row["id"]: row for row in invoke(other, launcher, requests, worker=worker)["replies"]}
        for key in ("seed", "initial", "boundary", "matched", "verified", "allowed"):
            assert replies[key]["ok"], replies[key]
        for key in ("failed", "offline", "stale", "blocked", "unverified"):
            assert replies[key]["error"]["code"] == "preferences_failed", replies[key]
        for key in ("failed", "stale"):
            assert replies[key]["state"]["resourceLocks"] == {"Gems": 3}
        for key in ("matched", "verified"):
            assert not replies[key]["result"]["heroReady"] and replies[key]["result"]["resourceLocks"] == {}
        stored = other / "Library/Application Support/MacGamingTrainer/hades/preferences.json"
        assert json.loads(stored.read_bytes())["features"]["resourceLocks"] == {"Gems": 3}
        assert (other / "trace").read_text().splitlines().count("lock_resource") == 2

    # A connection made before a save is loaded still shows the lock that will be restored, as intent only.
    if metric_manifest is not None:
        waiting = root / "saved-lock/metric-preentry"
        seeded = waiting / stored.relative_to(other)
        seeded.parent.mkdir(parents=True)
        shutil.copy2(stored, seeded)
        (waiting / "received").touch()
        row, = invoke(waiting, launcher, [dict(id="join", command="connect")], worker=worker, module=metric_manifest)["replies"]
        assert row["ok"] and row["result"]["connected"] and not row["result"]["heroReady"], row
        assert row["result"]["workbench"]["controls"]["permanentResources"]["resource"]["items"] == {
            "Gems": {"locked": True, "active": False, "issue": {"key": "hades.error.resourcesNotReady"}}}, row

    # A profile supplies speed intent, never an observed clock. Check the
    # first waiting reply, ready state, warm rejoin and both error paths.
    other = root / "profile-speed"
    other.mkdir()
    shutil.copy2(home / "Child", other / "Child")
    requests = [
        dict(id="intent", command="set_feature", params={"feature": "gameSpeed", "value": 2.5}),
        dict(id="save", command="save_profile", params={"name": "Fast"}),
        dict(id="reset", command="disable_all"),
        dict(id="load", command="load_profile", params={"name": "Fast"}),
        *batch[1:],
    ]
    replies = invoke(other, launcher, requests, worker=worker)["replies"]
    assert all(row["ok"] for row in replies[:4])
    assert replies[3]["result"]["loadedProfile"] == "Fast"
    assert replies[2]["result"]["features"]["gameSpeed"]["desired"] == 1
    speed = dict(desired=2.5, actual=None, active=None, errorPresentation=None, errorArguments=[])
    assert replies[3]["result"]["features"]["gameSpeed"] == speed
    for previous, row in zip(rows[1:], replies[4:], strict=True):
        assert row["ok"] == previous["ok"]
        if not row["ok"]:
            assert row["error"]["code"] == previous["error"]["code"]
        key = "result" if row["ok"] else "state"
        observed = row[key]
        assert observed["status"] == previous[key]["status"]
        assert observed["features"]["gameSpeed"] == speed, row["id"]
        if observed["connected"] and observed["heroReady"]:
            assert observed["features"] == {"infiniteMoney": True, "gameSpeed": speed}
        if "diagnostics" in observed:
            assert observed["diagnostics"]["state"]["features"]["gameSpeed"] == speed
    files = other / "Library/Application Support/MacGamingTrainer/hades"
    assert json.loads((files / "preferences.json").read_bytes())["features"]["gameSpeed"] == 2.5
    document = json.loads((files / "runtime-request.json").read_bytes())
    assert document["schemaVersion"] == 5 and len(document["requests"]) == 1
    assert document["requests"][0]["outcome"] == "confirmed"
    assert (other / "trace").read_text().splitlines() == (home / "trace").read_text().splitlines()

    # Ownership reacquisition must drop the previous ready Hero, whether or
    # not another writer has left a same-process marker in the meantime.
    for changed in (True, False):
        other = root / ("replaced" if changed else "clean")
        other.mkdir()
        shutil.copy2(home / "Child", other / "Child")
        marker = other / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
        requests = [dict(id="connect", command="connect"), dict(id="ready", command="status"),
                    dict(id="changed-receipt" if changed else "reload", command="reload_preferences"),
                    dict(id="probe", command="status")]
        if changed:
            requests.append(dict(id="retry", command="connect"))
        rows = invoke(other, launcher, requests, worker=worker, replace_journal=marker if changed else None)["replies"]
        assert rows[1]["result"]["connected"] and rows[1]["result"]["heroReady"]
        for row in rows[2:4]:
            observed = row["result"]
            assert not observed["connected"] and not observed["heroReady"], observed
            if changed:
                assert observed["status"] == "restart_required" and observed["recovery"]["outcome"] == "unknown"
            else:
                assert observed["status"] == "disconnected" and observed["recovery"] is None
        if changed:
            assert rows[4]["error"]["code"] == "outcome_unknown" and rows[4]["error"]["earlierAction"], rows[4]
            assert marker.read_bytes() == marker.with_suffix(".json.next").read_bytes()
        else:
            assert not marker.exists()
        assert (other / "trace").read_text().splitlines() == [
            "ping", "bootstrap", "ping", "configure", "ack", "status", "ack", "close",
        ]

    # A blocked live route still admits independent durable preferences;
    # do not dispatch another gameplay write or alter the earlier marker.
    other = root / "replaced-edit"
    other.mkdir()
    shutil.copy2(home / "Child", other / "Child")
    data = other / "Library/Application Support/MacGamingTrainer/hades"
    rows = invoke(other, launcher, [dict(id="connect", command="connect"), dict(id="ready", command="status"),
                                    dict(batch[9], id="changed-receipt")],
                  worker=worker, replace_journal=data / "runtime-request.json")["replies"]
    assert rows[1]["result"]["heroReady"], rows[1]
    assert rows[2]["ok"], rows[2]
    state = rows[2]["result"]
    assert not state["connected"] and not state["heroReady"] and state["recovery"]["outcome"] == "unknown", state
    assert json.loads((data / "preferences.json").read_bytes())["features"]["invincibility"] is True
    marker = data / "runtime-request.json"
    assert marker.read_bytes() == marker.with_suffix(".json.next").read_bytes()
    assert (other / "trace").read_text().splitlines() == [
        "ping", "bootstrap", "ping", "configure", "ack", "status", "ack", "close",
    ]

    # A new lease can supersede a confirmed status before the ACK returns.
    # Same lifetime and method are not enough to identify the receipt.
    other = root / "handoff"
    other.mkdir()
    shutil.copy2(home / "Child", other / "Child")
    marker = other / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
    batch = [dict(id=str(i), command=action) for i, action in enumerate(
        ("connect", "disconnect", "connect", "status", "connect"))]
    rows = invoke(other, launcher, batch, worker=worker)["replies"]
    assert rows[0]["result"]["connected"] and not rows[1]["result"]["connected"]
    for index, code in ((2, "restart_required"), (4, "outcome_unknown")):
        assert not rows[index]["ok"] and rows[index]["error"]["code"] == code, rows[index]
        assert rows[index]["error"].get("earlierAction", False) == (index == 4), rows[index]
        assert not rows[index]["state"]["connected"] and not rows[index]["state"]["heroReady"]
    assert rows[3]["result"]["status"] == "restart_required" and rows[3]["result"]["recovery"]["outcome"] == "unknown"
    assert marker.read_bytes() == marker.with_suffix(".json.next").read_bytes()
    assert (other / "trace").read_text().splitlines() == [
        "ping", "bootstrap", "ping", "configure", "ack", "disable_all", "disable-ack", "close", "ping", "status", "ack", "close",
    ]

    # A command that never queried the clock keeps the last trusted sample.
    # A failed check, missing measurement or new session cannot borrow it.
    other = root / "clock-readback"
    other.mkdir()
    (other / "received").touch()
    marker = other / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"

    def toggle(label, enabled):
        return dict(id=label, command="set_feature", params={"feature": "invincibility", "value": enabled})

    requests = [
        dict(id="seed", command="set_feature", params={"feature": "gameSpeed", "value": 2.5}),
        dict(id="ready", command="connect"),
        toggle("toggle-on", True),
        dict(id="healthy", command="status"),
        dict(id="fault", command="status"),
        toggle("toggle-off", False),
        dict(id="still-fault", command="status"),
        dict(id="recovered", command="status"),
        dict(id="write-failed", command="set_feature", params={"feature": "gameSpeed", "value": 2}),
        dict(id="no-sample", command="status"),
        toggle("unknown-on", True),
        toggle("unknown-off", False),
        dict(id="verified", command="status"),
        dict(id="close", command="disconnect"),
        dict(id="rejoined", command="connect"),
        dict(id="rechecked", command="status"),
        dict(id="changed-receipt", command="status"),
    ]
    rows = invoke(other, launcher, requests, worker=worker, replace_journal=marker)["replies"]
    replies = {row["id"]: row for row in rows}
    for row in rows:
        assert row["ok"] == (row["id"] != "write-failed"), row
    unknown = dict(desired=2.5, actual=None, active=None, errorPresentation=None, errorArguments=[])
    healthy = dict(unknown, actual=2.5, active=True)
    warning = dict(unknown, errorPresentation="host.timeWarp.error.verifyFailed", errorArguments=["2.5", "-"])
    for key in ("ready", "toggle-on", "healthy", "recovered", "verified", "rechecked"):
        assert replies[key]["result"]["features"]["gameSpeed"] == healthy, replies[key]
    for key in ("fault", "toggle-off", "still-fault"):
        assert replies[key]["result"]["features"]["gameSpeed"] == warning, replies[key]
    assert replies["write-failed"]["state"]["features"]["gameSpeed"] == warning
    for key in ("seed", "no-sample", "unknown-on", "unknown-off", "close", "rejoined", "changed-receipt"):
        assert replies[key]["result"]["features"]["gameSpeed"] == unknown, replies[key]
    assert replies["changed-receipt"]["result"]["status"] == "restart_required"
    trace = (other / "trace").read_text().splitlines()
    assert trace.count("sample") == 9 and trace.count("reset") == 1, trace
    # The matching first sample still gets one write. Later reads get none.
    assert trace.count("write") == 1 and trace.index("write") == trace.index("sample") + 1, trace

    # Another writer can leave a journal row between a successful status
    # and an explicit disconnect. A live speed reset must not start, nor
    # may its refusal be disguised as a generic operation failure.
    for outcome, code in (("unknown", "outcome_unknown"), ("confirmed", "restart_required")):
        other = root / ("clock-exit-replaced-" + outcome)
        other.mkdir()
        (other / "received").touch()
        marker = other / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
        requests = [
            dict(id="seed", command="set_feature", params={"feature": "gameSpeed", "value": 2.5}),
            dict(id="join", command="connect"),
            dict(id="sample", command="status"),
            dict(id="changed-receipt", command="disconnect"),
            dict(id="after", command="status"),
            dict(id="retry", command="connect"),
        ]
        rows = invoke(other, launcher, requests, worker=worker, replace_journal=marker)["replies"]
        assert all(row["ok"] for row in rows[:3]), rows
        assert rows[2]["result"]["features"]["gameSpeed"] == healthy, rows[2]
        assert rows[3]["ok"] and not rows[3]["result"]["connected"], rows[3]
        assert rows[3]["result"]["localCleanup"] == "host.backend.error.effectsUnconfirmed", rows[3]
        assert not rows[5]["ok"] and rows[5]["error"]["code"] == code, rows[5]
        assert rows[5]["error"].get("earlierAction", False) == (outcome == "unknown"), rows[5]
        assert not rows[4]["result"]["connected"], rows[4]
        assert rows[4]["result"]["recovery"]["outcome"] == outcome, rows[4]
        assert marker.read_bytes() == marker.with_suffix(".json.next").read_bytes()
        assert (other / "trace").read_text().splitlines() == [
            "ping", "status", "ack", "sample", "speed:2.5", "status", "ack", "sample", "close",
        ]

    # Explicit Disconnect disables resident settings, preserves the exact
    # durable bytes, and fences wrong/lost receipts without a speed follow-up.
    for mode, error in (("clean", None), ("lost", "outcome_unknown"),
                        ("wrong-id", "outcome_unknown"), ("lost-ack", "restart_required")):
        other = root / ("disconnect-" + mode)
        other.mkdir()
        (other / "received").touch()
        commands = [
            dict(id="intent", command="set_feature", params={"feature": "invincibility", "value": True}),
            dict(id="speed", command="set_feature", params={"feature": "gameSpeed", "value": 2.5}),
            dict(id="join", command="connect"), dict(id="leave", command="disconnect"),
            dict(id="detached", command="status"), dict(id="return", command="connect"),
        ]
        rows = invoke(other, launcher, commands, worker=worker)["replies"]
        assert all(row["ok"] for row in rows[:3]), rows
        assert rows[2]["result"]["features"]["invincibility"] is True, rows[2]
        stored = other / "Library/Application Support/MacGamingTrainer/hades/preferences.json"
        assert stored.read_bytes() == (other / "before-disconnect.json").read_bytes()
        assert json.loads(stored.read_bytes())["features"]["invincibility"] is True
        events = (other / "trace").read_text().splitlines()
        assert events.count("disable_all") == 1, events
        reset = events.index("disable_all")
        assert not rows[4]["result"]["connected"], rows[4]
        if error:
            assert rows[3]["error"]["code"] == error and not rows[5]["ok"], rows
            assert rows[4]["result"]["status"] == "restart_required", rows[4]
            expected_outcome = "confirmed" if mode == "lost-ack" else "unknown"
            assert rows[4]["result"]["recovery"]["outcome"] == expected_outcome, rows[4]
            assert rows[5]["error"]["code"] == error, rows[5]
            assert rows[5]["error"].get("earlierAction", False) is (error == "outcome_unknown"), rows[5]
            marker = other / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
            document = json.loads(marker.read_bytes())
            assert document["schemaVersion"] == 5 and len(document["requests"]) == 1
            assert document["requests"][0]["outcome"] == expected_outcome
            assert events[reset + 1:] == ["close"], events
        else:
            assert rows[3]["ok"] and rows[5]["ok"], rows
            assert rows[5]["result"]["features"]["invincibility"] is True
            assert rows[5]["result"]["features"]["gameSpeed"]["actual"] == 2.5
            assert events[reset + 1:reset + 4] == ["disable-ack", "speed:1.0", "close"], events
    print("Hades explicit disconnect: desired bytes, reapply, lost/wrong receipt and lost ACK checked")
    check_stale_session(root, launcher, invoke, worker)

    # A wrong-request-ID receipt on a live command keeps the outcome unknown and fences further work.
    other = root / "command-wrong-id"
    other.mkdir()
    (other / "received").touch()
    bad_edit = dict(id="bad", command="set_feature", params={"feature": "invincibility", "value": True})
    blocked_action = dict(id="blocked", command="spawn_reward",
                          params={"target": {"heroId": "hero"}, "reward": "ZeusUpgrade"})
    wrong_rows = invoke(other, launcher, [
        dict(id="join", command="connect"), bad_edit,
        dict(id="after", command="status"), blocked_action, dict(id="rejoin", command="connect"),
    ], worker=worker)["replies"]
    assert wrong_rows[0]["ok"] and wrong_rows[1]["error"]["code"] == "outcome_unknown", wrong_rows
    assert "earlierAction" not in wrong_rows[1]["error"], wrong_rows[1]
    assert not wrong_rows[2]["result"]["connected"] and wrong_rows[2]["result"]["status"] == "restart_required", wrong_rows[2]
    assert wrong_rows[2]["result"]["recovery"]["outcome"] == "unknown", wrong_rows[2]
    assert not wrong_rows[3]["ok"] and wrong_rows[3]["error"]["code"] == "not_connected", wrong_rows[3]
    assert not wrong_rows[4]["ok"] and wrong_rows[4]["error"]["code"] == "outcome_unknown", wrong_rows[4]
    assert wrong_rows[4]["error"].get("earlierAction") is True, wrong_rows[4]
    assert not (other / "Library/Application Support/MacGamingTrainer/hades/preferences.json").exists()
    marker = other / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
    document = json.loads(marker.read_bytes())
    assert document["schemaVersion"] == 5 and len(document["requests"]) == 1
    record = document["requests"][0]
    assert record["method"] == "set_feature" and record["outcome"] == "unknown", record
    assert (other / "trace").read_text().splitlines() == ["ping", "status", "ack", "set_feature", "close"]

    launch_fixture(
        [sys.executable, "-I", "-S", str(Path(__file__).with_name("hades_clock_exit.py").resolve()),
         str(root / "host"), str(launcher), FixtureWorker(str(worker)), str(root / "module.json")],
        check=True, cwd=root, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
    )
