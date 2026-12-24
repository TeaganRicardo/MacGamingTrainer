"""Detached synthetic settings peer for the mounted Dead Cells percent fields."""

import json
import os
from pathlib import Path
import sys
import time

initial = {"gameSpeed": 1.0, "movementSpeed": 1.125, "damageMultiplier": 2.675, "cellsMultiplier": 1}
profile = {"gameSpeed": 2.0, "movementSpeed": 1.12, "damageMultiplier": 2.67, "cellsMultiplier": 1}
desired = dict(initial)
requests = Path(__file__).with_name("numeric-requests.jsonl")
assert sys.argv[1:] == ['--game', 'deadcells']
host_protocol = int(os.environ['MGT_FIXTURE_HOST_PROTOCOL'])
module_protocol = int(os.environ['MGT_FIXTURE_MODULE_PROTOCOL'])
for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": host_protocol,
                          "moduleProtocolVersion": module_protocol, "gameID": "deadcells", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": host_protocol,
                                     "game": {"id": "deadcells"}}}), flush=True)
        continue
    command, params = request["command"], request["params"]
    with requests.open("a", encoding="utf-8") as ledger:
        ledger.write(json.dumps(request) + "\n")
    if command == "status":
        result = {"connected": False, "desired": desired}
    elif command == "diagnostics":
        reported = desired.copy()
        if Path(__file__).with_name("missing-multiplier-diagnostic").exists():
            reported.pop("damageMultiplier")
        result = {"connected": False, "diagnostics": {"state": {"connected": False, "desired": reported}, "checks": [
            {"id": "game_connection", "name": "deadcells.diagnostics.connection.name", "ok": False,
             "status": "warning", "detail": "deadcells.status.connectionUnavailable"},
            {"id": "profile_store", "name": "deadcells.diagnostics.profileStore.name", "ok": True,
             "detail": "deadcells.diagnostics.profileStore.detail", "detailArguments": ["3"]},
        ]}}
    elif command == "set_desired":
        feature, value = params["feature"], params["value"]
        assert set(params) == {"feature", "value"} and feature in desired, params
        assert type(value) is (int if feature == "cellsMultiplier" else float), params
        if feature != "gameSpeed":
            hold = Path(__file__).with_name("hold-multiplier")
            deadline = time.monotonic() + 4
            while hold.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert not hold.exists(), "multiplier fixture timed out waiting for acknowledgment"
        if feature == "gameSpeed":
            for flag, code in (("refuse-speed-receipt", "fixture_speed_refused"), ("unknown-speed-receipt", "outcome_unknown")):
                if Path(__file__).with_name(flag).exists():
                    print(json.dumps({"id": request["id"], "type": "result", "gameID": "deadcells",
                        "protocolVersion": host_protocol, "moduleProtocolVersion": module_protocol,
                        "ok": False, "error": {"code": code, "presentation": "deadcells.error.gameSpeedRange",
                                               "outcomeUnknown": code == "outcome_unknown"},
                        "targetScope": {"kind": "independent"}}), flush=True)
                    break
            else:
                code = None
            if code:
                continue
            hold_speed = Path(__file__).with_name("hold-speed")
            deadline = time.monotonic() + 3
            while hold_speed.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert not hold_speed.exists(), "speed fixture timed out waiting for acknowledgment"
        desired[feature] = value
        result = {"desired": desired}
    elif command == "load_profile":
        assert params == {"name": "Normalized legacy"}, params
        desired = dict(profile)
        result = {"desired": desired}
    elif command == "item_description_catalog":
        assert not params, params
        result = {"itemDescriptions": {}}
    else:
        raise AssertionError(f"unexpected command in detached numeric fixture: {request}")
    print(json.dumps({
        "id": request["id"], "type": "result", "gameID": "deadcells",
        "protocolVersion": host_protocol, "moduleProtocolVersion": module_protocol,
        "ok": True, "result": result, "targetScope": {"kind": "independent"},
    }), flush=True)
