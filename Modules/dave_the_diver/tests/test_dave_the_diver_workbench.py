# mgt-test: both dave_the_diver.workbench dave_workbench_ok
"""Exercise Dave's production SwiftUI sections with local observations only."""


import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from manifest_contract import HOST_PROTOCOL_VERSION
from numeric_catalog_fixtures import verify_readback_inventory
from offline_xctest import run_offline_xctest
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import portable_runtime_core_module, SwiftModule

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


MATRIX = ROOT / "tests/fixtures/percent_migration_paths.tsv"
EXPECTATIONS = ROOT / "tests/fixtures/PercentPathExpectations.swift"


def portable_numeric():
    declaration = json.loads((MODULE / "workbench.json").read_bytes())
    values, gains = {"gameSpeed"}, set()
    integer_fields, real_fields = set(), set()
    for section in declaration["sections"]:
        for group in section["groups"]:
            for metric in group.get("metrics", []):
                values.add(metric["id"])
                bounds = metric["edit"]
                (integer_fields if "count" in bounds and bounds["count"].get("whole", True) else real_fields).add(metric["id"])
                if maximum := metric.get("maximumEdit"):
                    values.add(maximum["id"])
                    integer_fields.add(maximum["id"])
            for row in group.get("rows", []):
                if multiplier := row.get("multiplier"):
                    gains.add(multiplier["action"]["params"]["feature"])
    packet = (MODULE / "worker/Live/DavePacket.swift").read_text()
    native_fields = set(json.loads(re.search(r"private static let fields = (\[.*?\])", packet, re.S)[1]))
    assert values == native_fields
    native_integers = set(json.loads(re.search(r"static let integerFields: Set<String> = (\[.*?\])", packet, re.S)[1]))
    assert integer_fields == native_integers
    assert real_fields | {"gameSpeed"} == native_fields - native_integers
    verify_readback_inventory(MODULE, values=values - {"gameSpeed"}, resources=gains | {"item[store,id]"})
    with tempfile.TemporaryDirectory(prefix="mgt-dave-numeric-") as temp:
        directory = Path(temp)
        main = MODULE / "tests/fixtures/DavePackNumericTests.swift"
        matrix = MATRIX.read_text().splitlines(keepends=True)
        battery = next(row for row in matrix if row.startswith("dave_the_diver\tworkbench\tbattery\t"))
        missing = directory / "missing.tsv"
        missing.write_text("".join(row for row in matrix if row != battery))
        wrong = directory / "wrong.tsv"
        wrong.write_text("".join(row.replace("\tpercentage\t", "\tfactor\t") if row == battery else row for row in matrix))
        core = portable_runtime_core_module(ROOT)
        run_offline_xctest("dave_the_diver_workbench_portable",
            modules=[SwiftModule(core.name, core.sources, core.dependencies, private=True)],
            test_sources=[main],
            methods=["testNumericMatrix"],
            inputs={"MATRIX": MATRIX, "MISSING": missing, "WRONG": wrong, "WORKBENCH": MODULE / "workbench.json"},
        )
        print("dave_portable_numeric_ok: 30 classified values, 10 percent definitions")


def item_catalog():
    """The worker and the game address every shipped item by its store."""
    build = json.loads((MODULE / "module.json").read_text())["supportedBuild"]
    catalog = json.loads(next((MODULE / "evidence").glob(f"*-{build['steamBuildID']}/item_catalog.json")).read_text())
    declared = re.search(r"static let stores = (\[.*?\])", (MODULE / "worker/Live/DavePacket.swift").read_text())
    items = catalog["items"]
    assert {item["params"]["store"] for item in items} == set(json.loads(declared[1])), declared[1]
    assert len({(item["params"]["store"], item["params"]["item"]) for item in items}) == len(items)
    assert {item["group"] for item in items} == {group["id"] for group in catalog["groups"]}
    shown = [row[key].get(lang) for lang in ("en", "zh-CN") for key, rows in (
        ("names", items + catalog["groups"]), ("descriptions", items)) for row in rows]
    assert all(shown) and not any(re.search(r"\\n|</?(?:b|i|color|size|sprite)\b", text) for text in shown)
    print(f"dave_item_catalog_ok: {len(items)} items")


portable_numeric()
item_catalog()
if sys.platform != "darwin" or "--portable" in sys.argv:
    raise SystemExit(0)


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

with tempfile.TemporaryDirectory(prefix="mgt-dave-ui-") as scratch:
    home = Path(scratch)
    version = json.loads((MODULE / "module.json").read_text())["protocolVersion"]
    (home / "worker.py").write_text(
        WORKER.replace("__HOST__", str(HOST_PROTOCOL_VERSION)).replace("__MODULE_PROTOCOL__", str(version))
    )
    for lang in ("en", "zh-CN"):
        folder = f"{lang}.lproj"
        (home / folder).mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / folder / "Host.strings", home / folder)
    binary = home / "DaveWorkbench"
    build_offline_fixture("dave_the_diver_workbench_mounted",
        games=(MODULE.name,), output=binary,
        harness_sources=[
            EXPECTATIONS, ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            MODULE / "tests/fixtures/DaveWorkbench.swift", MODULE / "tests/fixtures/DaveNumericFixture.swift",
        ],
    )
    result = launch_fixture(
        [binary, home, FixtureWorker(sys.executable), MATRIX], journey=NATIVE_NUMERIC_COVERAGE[0],
        env=dict(os.environ, HOME=scratch, CFFIXED_USER_HOME=scratch),
        budgets={"dave_the_diver.workbench": 15.0}, text=True, capture_output=True,
        native_completion=NATIVE_NUMERIC_COVERAGE[1],
    )
    if result.returncode:
        raise SystemExit(result.stdout + "\n" + result.stderr)
    assert NATIVE_NUMERIC_COVERAGE[1] in result.stdout.splitlines(), result.stdout
    print(result.stdout.strip())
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
