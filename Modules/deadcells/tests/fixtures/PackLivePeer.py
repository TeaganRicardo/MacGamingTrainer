"""Bridge the existing production Swift command harness to the Core Host fixture.

Only the independent Direct packet oracle is scripted. All declared Workbench
results, target scopes and native action admission are produced by the actual
Dead Cells Swift controller/session/projection. No game process or real save is
opened, and no module-specific frontend is used.
"""

import json
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from test_deadcells_live_commands import Harness  # noqa: E402


def serve(fixture, stdin=sys.stdin, stdout=sys.stdout):
    config = json.loads((fixture / "config.json").read_text())
    marker = fixture / "target.json"
    harness_dir = fixture / "overlay"
    harness_dir.mkdir(exist_ok=True)
    harness = Harness(config["binary"], harness_dir)
    overlay = harness.overlay
    route_pid = 1234
    try:
        for line in stdin:
            request = json.loads(line)
            command, params = request["command"], request["params"]
            state = json.loads(marker.read_text())
            overlay.no_game = not state["running"]
            overlay.waiting_for_profile = state.get("waiting", False)
            overlay.refusal = state.get("refusal")
            overlay.run_id = state.get("run", 12)
            pid = state.get("pid", 1234)
            if pid != route_pid:
                harness.ok("fixture_pid", pid=pid)
                route_pid = pid
            overlay.fields.update(state.get("readings", {}))
            overlay.no_infection = state.get("omitInfection", False)
            if "ammo" in state:
                overlay.loadout[0]["ammo"] = state["ammo"]
            for slot, readings in state.get("equipmentReadings", {}).items():
                item = next(item for item in overlay.loadout if item and item["slot"] == slot)
                item.update(readings)
            if state.get("refusePreferences", False):
                overlay.force_outcome[142] = "blocked"
            else:
                overlay.force_outcome.pop(142, None)
            if state.get("unknownPreferences", False):
                overlay.skip_effect.add(142)
            else:
                overlay.skip_effect.discard(142)

            if command == "hello":
                packet = {"ok": True, "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                    "game": {"id": "deadcells"}}}
                calls = []
            elif command == "shutdown":
                packet = {"ok": True, "result": {}}
                calls = []
            elif command == "core.save.apply_staged":
                # The isolated test has no pending save job.
                packet = {"ok": True, "result": {}}
                calls = []
            else:
                assert command.startswith("pack_"), request
                reply = harness.send(command, **params)
                calls = reply["calls"]
                packet = {"ok": reply["ok"]}
                if reply["ok"]:
                    packet["result"] = reply["result"]
                    packet["targetScope"] = reply["target"]
                else:
                    packet["error"] = reply["error"]
                    # The Swift fixture exposes provenance beside its
                    # diagnostic fields; carry it into the real Host wire.
                    for key in ("completedUnconfirmed", "earlierAction", "earlierRequestID"):
                        if reply.get(key):
                            packet["error"][key] = reply[key]
                    if "state" in reply:
                        packet["state"] = reply["state"]
                        packet["targetScope"] = reply["stateTarget"]

            with (fixture / "requests.jsonl").open("a", encoding="utf-8") as trace:
                trace.write(json.dumps({"command": command, "params": params, "calls": calls,
                                        "run": overlay.run_id, "money": overlay.fields["money"]}) + "\n")
            hold = fixture / "hold-read"
            if command == "pack_status" and hold.exists():
                hold.unlink()
                held = fixture / "held-read"
                held.touch()
                release = fixture / "release-read"
                deadline = time.monotonic() + 8
                while not release.exists() and time.monotonic() < deadline:
                    time.sleep(0.005)
                assert release.exists(), "actual Swift read receipt not released"
                release.unlink()
            packet.update(id=request["id"], type="result", gameID="deadcells",
                          protocolVersion=6, moduleProtocolVersion=config["protocol"])
            print(json.dumps(packet), file=stdout, flush=True)
            if command == "shutdown":
                break
    finally:
        harness.close()


if __name__ == "__main__":
    serve(Path.home() / "DeadCellsPackFixtures/live-peer")
