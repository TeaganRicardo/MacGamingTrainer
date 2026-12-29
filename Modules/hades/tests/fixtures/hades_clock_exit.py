"""Stdlib-only clock and recovery contract for the prebuilt session fixture."""

import json
import os
from pathlib import Path
import subprocess
import sys


def check_clock_exit(host, launcher, worker, module):
    def environment(home):
        return dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH=os.defpath, TMPDIR=str(home))

    def invoke(home, executable, batch):
        inputs, output = home / "requests", home / "replies"
        inputs.write_text(json.dumps(batch))
        subprocess.run([executable, worker, module, inputs, output],
                       check=True, timeout=25, env=environment(home))
        rows = json.loads(output.read_bytes())["replies"]
        assert [row["id"] for row in rows] == [request["id"] for request in batch]
        return rows

    seed = dict(id="seed", command="set_feature", params={"feature": "gameSpeed", "value": 2.5})
    connect = dict(id="join", command="connect")
    status = dict(id="sample", command="status")
    disconnect = dict(id="leave", command="disconnect")
    observed = dict(desired=2.5, actual=2.5, active=True, errorPresentation=None, errorArguments=[])
    restore = ["ping", "status", "ack", "sample", "speed:2.5"]
    reset = ["speed:1.0", "close"]

    def prepare(mode):
        home = host.parent / ("clock-exit-" + mode)
        home.mkdir()
        (home / "received").touch()
        return home

    # First disconnect explicitly, then let the ordinary Host stop the
    # rejoined worker. Each lease must reset exactly once, before release.
    home = prepare("clean")
    batch = [seed, connect, status, disconnect, dict(connect, id="again"), dict(status, id="seen")]
    rows = invoke(home, launcher, batch)
    assert all(row["ok"] for row in rows), rows
    for i in (1, 2, 4, 5):
        assert rows[i]["result"]["features"]["gameSpeed"] == observed
    assert not rows[3]["result"]["connected"]
    assert (home / "trace").read_text().splitlines() == (
        restore + ["status", "ack", "sample", "disable_all", "disable-ack"] + reset
        + restore + ["status", "ack", "sample"] + reset
    )

    home = prepare("failed")
    rows = invoke(home, launcher, [seed, connect, disconnect, status])
    assert rows[2]["error"]["code"] == "time_warp_verify_failed", rows[2]
    assert not rows[3]["result"]["connected"]
    assert (home / "trace").read_text().splitlines() == restore + ["disable_all", "disable-ack", "reset-refused", "close"]

    # A valid coefficient different from the requested one is an observed
    # reading, not an unknown dispatch. Disconnect still must verify reset.
    # A finite, non-1x reset result must not be advertised as clean teardown.
    adjusted = prepare("adjusted")
    rows = invoke(adjusted, launcher, [seed, connect, status, disconnect, status | {"id": "after"}])
    actual = dict(observed, actual=2.0)
    assert rows[1]["result"]["features"]["gameSpeed"] == actual
    assert rows[2]["result"]["features"]["gameSpeed"] == actual
    assert rows[3]["error"]["code"] == "effects_unconfirmed", rows[3]
    assert not rows[3]["error"].get("outcomeUnknown", False), rows[3]
    assert not rows[4]["result"]["connected"] and rows[4]["result"]["recovery"] is None
    assert not (adjusted / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json").exists()
    assert (adjusted / "trace").read_text().splitlines() == (
        restore[:-1] + ["adjusted:2.0", "status", "ack", "sample", "disable_all", "disable-ack", "adjusted:1.25", "close"]
    )

    # A stopped target cannot supply a reading or receive another reset.
    (home / "trace").unlink()
    rows = invoke(home, host, [connect, status])
    assert rows[0]["error"]["code"] == "game_not_running", rows[0]
    assert rows[1]["result"]["features"]["gameSpeed"]["actual"] is None
    assert not (home / "trace").exists()

    # The game already runs at the saved speed, but refuses the new lease's
    # claim. The worker saw that speed, so it still resets it on the way out.
    home = prepare("refused")
    rows = invoke(home, launcher, [seed, connect])
    assert rows[1]["error"]["code"] == "runtime_not_ready", rows[1]
    assert (home / "trace").read_text().splitlines() == restore[:-1] + ["claim-refused"] + reset

    # A worker exiting mid-reset proves no successful cleanup. Even with the
    # same target still alive the next worker must not invent a readback.
    home = prepare("interrupted")
    with subprocess.Popen([launcher], stdin=subprocess.PIPE, env=environment(home)) as owner:
        rows = invoke(home, host, [seed, connect])
        assert rows[1]["targetScope"]["pid"] == owner.pid
        assert rows[1]["result"]["features"]["gameSpeed"] == observed
        assert (home / "trace").read_text().splitlines() == restore + ["interrupted"]
        rows = invoke(home, host, [status])
        assert not rows[0]["result"]["connected"]
        assert rows[0]["result"]["features"]["gameSpeed"] == dict(observed, actual=None, active=None)
        assert (home / "trace").read_text().splitlines() == restore + ["interrupted"]

    # Keep one inert target alive while two separate Hosts launch fresh
    # workers. Neither a missing reply nor a missing ACK permits a reset.
    reward = dict(id="once", command="spawn_reward", params={"target": {"heroId": "hero"}, "reward": "ZeusUpgrade"})
    for outcome, code in (("unknown", "outcome_unknown"), ("confirmed", "restart_required")):
        home = prepare(outcome)
        marker = home / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
        trace = home / "trace"
        with subprocess.Popen([launcher], stdin=subprocess.PIPE, env=environment(home)) as owner:
            rows = invoke(home, host, [seed, connect, reward])
            assert rows[1]["targetScope"] == {"kind": "process", "pid": owner.pid}, rows[1]
            assert rows[2]["error"]["code"] == code, rows[2]
            before = marker.read_bytes()
            document = json.loads(before)
            assert document["pid"] == owner.pid and document["schemaVersion"] == 5 and len(document["requests"]) == 1
            record = document["requests"][0]
            assert record["method"] == "spawn_reward" and record["requestId"] == "once", record
            assert record["outcome"] == outcome
            if outcome == "confirmed":
                assert record["receipt"]["requestId"] == "once"
            else:
                assert record["receipt"] is None, record
            assert trace.read_text().splitlines() == restore + ["spawn_reward", "close"]
            trace.unlink()
            retries = [connect, status, reward, dict(reward, id="new")]
            rows = invoke(home, host, retries)
            # The Host fences the game again on an unknown answer, but not as Connect's own result.
            assert rows[0]["error"]["code"] == code, rows[0]
            assert rows[0]["error"].get("earlierAction", False) == (outcome == "unknown"), rows[0]
            assert rows[1]["result"]["recovery"]["outcome"] == outcome, rows[1]
            assert all(row["error"]["code"] == "not_connected" for row in rows[2:])
            assert marker.read_bytes() == before and not trace.exists()

        # A new target may restore intent only after fresh, acknowledged
        # status. No reward is repeated, and shutdown resets the new lease.
        rows = invoke(home, launcher, [connect])
        assert rows[0]["result"]["features"]["gameSpeed"] == observed, rows[0]
        assert not marker.exists() and trace.read_text().splitlines() == restore + reset
    print("Hades clock: disconnect, graceful stop, failed/interrupted reset, lost target, unknown/confirmed recovery")


if __name__ == "__main__":
    check_clock_exit(*map(Path, sys.argv[1:]))
