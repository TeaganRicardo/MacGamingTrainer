"""Exercise Dave's production SwiftUI sections with local observations only."""

MGT_PLATFORM = "macos"

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test

WORKER = r'''
import json
from pathlib import Path
import sys

root = Path(__file__).parent
desired = set()
for line in sys.stdin:
    request = json.loads(line)
    command, args = request["command"], request["params"]
    result = {}
    if command == "diagnostics":
        result["diagnostics"] = {"checks": [
            {"id": name, "name": "daveTheDiver.saves." + name, "ok": ok,
             "status": "passed" if ok else "unknown",
             "detail": "daveTheDiver.saves.count" if ok else "daveTheDiver.saves.empty",
             "detailArguments": ["4", "1"] if ok else []}
            for name, ok in [("local", True), ("steam", False)]
        ]}
    elif command in {"set_value", "set_game_speed", "set_lock", "set_feature"}:
        with (root / "edits").open("a") as log:
            print(json.dumps([command, args]), file=log)
        if command == "set_game_speed":
            result["desiredSpeed"] = args["value"]
        if command == "set_feature":
            (desired.add if args["enabled"] else desired.discard)(args["feature"])
            result["desired"] = sorted(desired)
    else:
        assert command in {"status", "hello"}, request
    print(json.dumps({"id": request["id"], "type": "result", "gameID": "dave_the_diver",
                      "protocolVersion": 6, "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True,
                      "result": result, "targetScope": {"kind": "independent"}}), flush=True)
'''

with tempfile.TemporaryDirectory(prefix="mgt-dave-ui-") as scratch:
    home = Path(scratch)
    version = json.loads((MODULE / "module.json").read_text())["protocolVersion"]
    (home / "worker.py").write_text(WORKER.replace("__MODULE_PROTOCOL__", str(version)))
    for lang in ("en", "zh-CN"):
        folder = f"{lang}.lproj"
        (home / folder).mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / folder / "Host.strings", home / folder)
    binary = home / "DaveWorkbench"
    compile_swift_test(
        games=(MODULE.name,), output=binary,
        harness_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            MODULE / "tests/fixtures/DaveWorkbench.swift",
        ],
    )
    launch_fixture(
        [binary, home, FixtureWorker(sys.executable)], check=True, journey="dave_the_diver.workbench",
        env=dict(os.environ, HOME=scratch, CFFIXED_USER_HOME=scratch),
        budgets={"dave_the_diver.workbench": 15.0},
    )
    edits = [json.loads(line) for line in (home / "edits").read_text().splitlines()]
    assert edits == [
        ["set_feature", {"feature": "oxygen", "enabled": True}],
        ["set_value", {"field": "damageMultiplier", "value": 1.75}],
        ["set_value", {"field": "stamina", "value": 0.5}],
        ["set_value", {"field": "battery", "value": 50}],
        ["set_value", {"field": "gold", "value": 598}],
        ["set_game_speed", {"value": 1.125}],
        ["set_game_speed", {"value": 1.225}],
        ["set_game_speed", {"value": 1.325}],
        ["set_game_speed", {"value": 1.225}],
        ["set_game_speed", {"value": 1}],
        ["set_lock", {"field": "gold", "locked": False}],
        ["set_feature", {"feature": "ammo", "enabled": False}],
    ], edits
