"""Standard-library-only detached peer for the Host preference recovery journey."""

import json
from pathlib import Path
import sys

root = Path.cwd()
settings = json.loads((root / "preferences.json").read_bytes())
defaults = settings["defaults"]
desired = defaults.copy()
profile = root / "profile.json"
entry = {"id": "recovery", "name": "Recovery", "updatedAt": "2026-01-01T00:00:00Z"}

def record(name, snapshot):
    with (root / name).open("a", encoding="utf-8") as trace:
        trace.write(json.dumps(snapshot) + "\n")


for line in sys.stdin:
    request = json.loads(line)
    command, params = request["command"], request["params"]
    kind = "independent"
    if command == "status":
        result = {"connected": False, "desired": desired}
        kind = "observation"
    elif command == "core.save.apply_staged":
        result = {}  # No staged restore in the temporary home.
    elif command == "set_desired":
        feature, value = params["feature"], params["value"]
        desired[feature] = value
        if feature == "gameSpeed" and value == 2.75:
            # The fixture accepted the edit, but the Host never got a receipt.
            record("unacknowledged.jsonl", desired)
            sys.exit(17)
        result = {"desired": desired}
    elif command == "restore_desired":
        assert params.keys() == defaults.keys(), params
        desired = params
        record("restored.jsonl", desired)
        result = {"connected": False, "desired": desired}
        kind = "observation"
    elif command == "disable_all":
        desired = defaults.copy()
        result = {"desired": desired}
    elif command == "save_profile":
        assert params["name"] == entry["name"], params
        profile.write_text(json.dumps({"features": desired, "shortcuts": params["shortcuts"]}), encoding="utf-8")
        result = {"profiles": [entry]}
    elif command == "load_profile":
        assert params["name"] == entry["name"], params
        result = {**json.loads(profile.read_bytes()), "profiles": [entry]}
        desired = result.pop("features")
        result["desired"] = desired
    else:
        raise AssertionError(f"non-detached request: {command}")

    print(json.dumps({"id": request["id"], "type": "result", "gameID": "deadcells",
                      "protocolVersion": 6, "moduleProtocolVersion": settings["protocol"],
                      "ok": True, "result": result, "targetScope": {"kind": kind}}), flush=True)
