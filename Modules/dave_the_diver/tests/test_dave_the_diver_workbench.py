# mgt-test: both dave_the_diver.workbench dave_workbench_ok
"""Exercise Dave's production SwiftUI sections with local observations only."""


import json
import os
from pathlib import Path
import re
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from numeric_catalog_fixtures import verify_readback_inventory
from offline_xctest import run_offline_xctest
from swift_fixture_layout import portable_runtime_core_module, SwiftModule

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


MATRIX = ROOT / "tests/fixtures/percent_migration_paths.tsv"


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


# The original native test route now mounts the real verified standalone
# pack, drives its real Worker and game-side mailbox, and keeps the watchdog.
from fixture_worker_build import build_fixture_worker
from dave_pack_fixture import build_fixture_mailbox, build_pack_host, declare_fixture_identity, seal_fixture_pack, has_legacy_frontend

with tempfile.TemporaryDirectory(prefix="mgt-dave-ui-") as scratch:
    directory = Path(scratch)
    home = directory / "home"
    home.mkdir()
    binary = directory / "DaveWorkbenchHost"
    worker = directory / "DaveWorkbenchWorker"
    build_fixture_worker(ROOT, MODULE.name, worker, optimize=False)
    build_pack_host(directory, binary, "dave_the_diver_pack_mounted", legacy_mode="workbench")
    if has_legacy_frontend():
        from dave_legacy_workbench_fixture import run_legacy_workbench
        run_legacy_workbench(directory / "legacy-home", binary, MATRIX, NATIVE_NUMERIC_COVERAGE[1])
    declaration = json.loads((MODULE / "module.json").read_bytes())
    declaration["targetApplication"] = declare_fixture_identity(directory, declaration, binary)
    build_fixture_mailbox(directory, declaration, cold=False)
    manifest, packaged_worker = seal_fixture_pack(directory, declaration, worker, name="MountedDavePack")
    with tempfile.TemporaryDirectory(prefix="mgt-dave-", dir="/private/tmp") as rendezvous:
        phase = directory / "numeric-phase.txt"
        result = launch_fixture(
            [str(binary), str(manifest), FixtureWorker(str(packaged_worker)), str(home / "ui.log"), "numeric"],
            journey=NATIVE_NUMERIC_COVERAGE[0],
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                     MGT_MAILBOX_RENDEZVOUS_DIR=rendezvous, MGT_DAVE_FIXTURE_MODE="pack",
                     MGT_FIXTURE_PHASE_FILE=str(phase)),
            phase_file=phase,
            budgets={"dave_the_diver.workbench": 15.0}, text=True, capture_output=True,
            native_completion=NATIVE_NUMERIC_COVERAGE[1],
        )
    if result.returncode:
        raise SystemExit(result.stdout + "\n" + result.stderr)
    assert NATIVE_NUMERIC_COVERAGE[1] in result.stdout.splitlines(), result.stdout
    print(result.stdout.strip())
