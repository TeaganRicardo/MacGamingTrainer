"""The original bundled-frontend native IO contract, only used before its retirement."""
import json
import os
from pathlib import Path
import shutil
import sys

from manifest_contract import HOST_PROTOCOL_VERSION
from macos_fixture_policy import FixtureWorker, launch_fixture

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]

WORKER = r'''
import json
from pathlib import Path
import sys
import time

root = Path(__file__).parent
desired = set()
for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": __HOST__,
                          "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": "dave_the_diver", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": __HOST__,
                                     "game": {"id": "dave_the_diver"}}}), flush=True)
        continue
    command, args = request["command"], request["params"]
    result = {}
    if command == "observe_scene":
        assert args == {}
        with (root / "observations").open("a") as log:
            print("read", file=log)
        deadline = time.monotonic() + 3
        while (root / "hold").exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert not (root / "hold").exists()
        if (root / "scene").exists():
            result = json.loads((root / "scene").read_text())
    elif command == "status":
        assert args == {}
        with (root / "status_reads").open("a") as log:
            print("status", file=log)
        deadline = time.monotonic() + 3
        while (root / "hold").exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert not (root / "hold").exists()
        if (root / "scene").exists():
            result = json.loads((root / "scene").read_text())
    elif command == "disconnect":
        result = {"liveAvailable": True, "connected": False, "pid": 901}
    elif command == "diagnostics":
        result["diagnostics"] = {"checks": [
            {"id": name, "name": "daveTheDiver.saves." + name, "ok": ok,
             "status": "passed" if ok else "unknown",
             "detail": "daveTheDiver.saves.count" if ok else "daveTheDiver.saves.empty",
             "detailArguments": ["4", "1"] if ok else []}
            for name, ok in [("local", True), ("steam", False)]
        ]}
    elif command == "observe_items":
        result["items"] = {"ingredients": {"1023001": 12}, "inventory": {"1015001": 4}}
    elif command in {"set_value", "set_game_speed", "set_lock", "set_feature", "set_multiplier",
                     "set_item_count", "ripen_crops"}:
        with (root / "edits").open("a") as log:
            print(json.dumps([command, args]), file=log)
        if command == "set_game_speed":
            result["desiredSpeed"] = args["value"]
        if command == "set_feature":
            (desired.add if args["enabled"] else desired.discard)(args["feature"])
            result["desired"] = sorted(desired)
            override = root / "feature-reply"
            if override.exists():
                result.update(json.loads(override.read_text()))
                hold = root / "hold-feature-reply"
                if hold.exists():
                    (root / "feature-held").touch()
                    deadline = time.monotonic() + 3
                    while hold.exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    assert not hold.exists(), "feature reply was not released"
        if command == "set_multiplier":
            result["desiredRates"] = {"moneyMultiplier": 2, args["feature"]: args["value"]}
        if command == "set_item_count":
            result["itemUpdate"] = {"store": args["store"], "item": args["item"], "count": 99}
        if command == "ripen_crops":
            result["changed"] = 6
    else:
        assert command in {"status", "hello"}, request
    scope = {"kind": "process", "pid": result["pid"]} if "pid" in result else {"kind": "independent"}
    print(json.dumps({"id": request["id"], "type": "result", "gameID": "dave_the_diver",
                      "protocolVersion": __HOST__, "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True,
                      "result": result, "targetScope": scope}), flush=True)
'''

def run_legacy_workbench(home, binary, matrix, marker):
    home.mkdir()
    version = json.loads((MODULE / "module.json").read_text())["protocolVersion"]
    (home / "worker.py").write_text(
        WORKER.replace("__HOST__", str(HOST_PROTOCOL_VERSION)).replace("__MODULE_PROTOCOL__", str(version))
    )
    for lang in ("en", "zh-CN"):
        folder = f"{lang}.lproj"
        (home / folder).mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / folder / "Host.strings", home / folder)
    result = launch_fixture(
        [binary, home, FixtureWorker(sys.executable), matrix], journey="dave_the_diver.workbench.legacy",
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_DAVE_FIXTURE_MODE="legacy-workbench"),
        budgets={"dave_the_diver.workbench.legacy": 15.0}, text=True, capture_output=True,
        native_completion=marker,
    )
    if result.returncode:
        raise SystemExit(result.stdout + "\n" + result.stderr)
    assert marker in result.stdout.splitlines(), result.stdout
    edits = [json.loads(line) for line in (home / "edits").read_text().splitlines()]
    assert edits == [
        ["set_feature", {"feature": "oxygen", "enabled": True}],
        ["set_value", {"field": "damageMultiplier", "value": 1.75, "generation": 1}],
        ["set_value", {"field": "stamina", "value": 0.5, "generation": 1}],
        ["set_value", {"field": "battery", "value": 50, "generation": 1}],
        ["set_value", {"field": "gold", "value": 598, "generation": 1}],
        ["set_game_speed", {"value": 1.125}],
        ["set_game_speed", {"value": 1.225}],
        ["set_game_speed", {"value": 1.325}],
        ["set_game_speed", {"value": 1.225}],
        ["set_game_speed", {"value": 1}],
        ["set_lock", {"field": "gold", "locked": False, "generation": 1}],
        ["set_feature", {"feature": "ammo", "enabled": False}],
        ["set_item_count", {"store": "inventory", "item": 1015001, "count": 5000, "generation": 4}],
        ["set_multiplier", {"feature": "itemMultiplier", "value": 2.5}],
        ["ripen_crops", {}],
        # Exact receipt journeys: offline release, confirmed enable/release,
        # eligible-but-unconfirmed, missing readback, scene-ineligible and
        # held retired-epoch enable. Every key press dispatches only once.
        ["set_feature", {"feature": "oxygen", "enabled": False}],
        ["set_feature", {"feature": "oxygen", "enabled": True}],
        ["set_feature", {"feature": "oxygen", "enabled": False}],
        ["set_feature", {"feature": "oxygen", "enabled": True}],
        ["set_feature", {"feature": "oxygen", "enabled": True}],
        ["set_feature", {"feature": "oxygen", "enabled": True}],
        ["set_feature", {"feature": "oxygen", "enabled": True}],
    ], edits
    print("dave_legacy_workbench_ok")
