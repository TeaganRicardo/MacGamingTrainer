#!/usr/bin/env python3
# mgt-test: both deadcells.offline_workbench_percent deadcells_multiplier_clears_pending_receipts_diagnostics_bilingual_ok
"""Dead Cells structured numeric inputs: declared UI units and untouched legacy storage."""
import csv
from decimal import Decimal
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from numeric_catalog_fixtures import swift_enum_cases, verify_readback_inventory
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import harness_layout

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


MODULE = ROOT / "Modules/deadcells"
FIXTURES = Path(__file__).with_name("fixtures")

def check_offline_matrix():
    # Keep the two domains distinct. Do not infer a percent from an arbitrary JSON key.
    with (ROOT / "tests/fixtures/percent_migration_paths.tsv").open() as source:
        matrix = list(csv.DictReader(source, delimiter="\t"))
    keys = {(r["module"], r["surface"], r["id"]) for r in matrix}
    assert len(keys) == len(matrix), "duplicate percent matrix path"
    rows = [r for r in matrix if r["module"] == "deadcells"]
    data = ROOT / "Modules/deadcells/data"
    rules = json.loads((data / "workshop/rules.json").read_text(), parse_float=Decimal)
    observed = {r["name"]: (r["operation"], r["minimum"] * 100, r["maximum"] * 100)
                for r in rules if r["operation"] in {"scale", "chance", "discount"}}
    expected = {r["id"]: (r["meaning"], Decimal(r["minPercent"]), Decimal(r["maxPercent"]))
                for r in rows if r["surface"] == "workshop"}
    assert observed == expected, "Workshop percent IDs, operations or bounds changed"
    assert all(r["unit"] == "factor" and r["stepPercent"] == "-"
               and r["basis"] == "deadcells.workshop." + r["id"]
               for r in rows if r["surface"] == "workshop")
    settings = json.loads((data / "editor/settings_fields.json").read_text(), parse_float=Decimal)
    observed = {r["name"]: (r["minimum"] * 100, r["maximum"] * 100)
                for r in settings["assist"] if r["kind"] == "number"}
    for domain in ("assist", "assistCurrent"):
        expected = {r["id"]: (Decimal(r["minPercent"]), Decimal(r["maxPercent"]))
                    for r in rows if r["surface"] == domain}
        assert observed == expected, f"{domain}: review the classification or bounds of numeric Assist fields"
        assert all(r["unit"] == "factor" and r["meaning"] == "relativeScale"
                   and r["basis"] == r["id"] and r["stepPercent"] == "-"
                   for r in rows if r["surface"] == domain)


def check_native_offline_percent(directory):
    worker = directory / "offline-settings.py"
    shutil.copyfile(FIXTURES / "OfflineWorkbenchPercentPeer.py", worker)
    for language in ("en", "zh-CN"):
        lproj = f"{language}.lproj"
        (directory / lproj).mkdir()
        shutil.copyfile(ROOT / "Resources/Localization" / lproj / "Host.strings",
                        directory / lproj / "Host.strings")
    tables = directory / "Modules/deadcells"
    tables.mkdir(parents=True)
    manifest = json.loads((MODULE / "module.json").read_bytes())
    for resource in manifest["appResources"]:
        if resource["destination"] in ("deadcells.en.json", "deadcells.zh-CN.json"):
            shutil.copyfile(MODULE / resource["source"], tables / resource["destination"])
    binary = build_offline_fixture("deadcells_workbench_percent",
        modules=harness_layout(("deadcells",), directory / "generated"), output=directory / "offline-percent",
        cwd=ROOT, harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            ROOT / "tests/fixtures/swift/SpeedFeedbackFixture.swift",
            FIXTURES / "OfflineWorkbenchPercentJourney.swift",
        ],
    )
    home = directory / "home"
    home.mkdir()
    result = launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(worker)], cwd=directory,
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_MODULE_RESOURCES_ROOT=str(directory),
                 MGT_FIXTURE_HOST_PROTOCOL="6", MGT_FIXTURE_MODULE_PROTOCOL=str(manifest["protocolVersion"])),
        journey=NATIVE_NUMERIC_COVERAGE[0], native_completion=NATIVE_NUMERIC_COVERAGE[1],
        provisional=True, text=True, capture_output=True,
    )
    assert result.returncode == 0 and "deadcells_native_offline_numeric_no_write_ok" in result.stdout.splitlines(), (
        result.stdout, result.stderr, (directory / "numeric-requests.jsonl").read_text()
        if (directory / "numeric-requests.jsonl").exists() else "",
    )
    print(result.stdout.strip())


if __name__ == "__main__":
    module = Path(__file__).resolve().parents[1]
    workbench = json.loads((module / "workbench.json").read_bytes())
    values = next(section for section in workbench["sections"] if section["id"] == "values")
    declared = {metric["id"] for group in values["groups"] for metric in group.get("metrics", [])}
    projection = (module / "worker/DeadCellsPackWorkbench.swift").read_text()
    rows = dict(re.findall(r'Metric\("([^"]+)", "([^"]+)"', projection))
    cells = {rows[id] for id in declared if id in rows}
    assert set(rows).intersection(declared) == declared - {"ammo", "ammoSecondary", "movementSpeed", "damageMultiplier", "cellsMultiplier"}
    cells.add("maxLife")
    equipment = {f"ammunition.{slot}.{part}" for slot in ("weapon1", "weapon2") for part in ("current", "capacity")}
    verify_readback_inventory(module, values=cells | equipment | {"movementSpeed", "damageMultiplier", "cellsMultiplier"})
    # The bundled frontend still owns a separately compiled native page.
    # Keep its readback inventory until the pack actually replaces it.
    manifest = json.loads((module / "module.json").read_bytes())
    if manifest.get("frontend"):
        legacy_frontend = module / manifest["frontend"]["sourceDirectory"]
        legacy_cells = swift_enum_cases(legacy_frontend / "Views/DeadCellsValuesSection.swift", "LiveField")
        verify_readback_inventory(module, values=legacy_cells | equipment | {"movementSpeed", "damageMultiplier", "cellsMultiplier"})
    check_offline_matrix()
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-workbench-percent-") as temp:
        directory = Path(temp)
        subprocess.run([
            "swift", "test", "--package-path", str(Path(__file__).with_name("SwiftPM")), "--scratch-path", str(directory / "swiftpm"),
            "--filter", "DeadCellsPreferenceTests",
        ], check=True)
        if sys.platform == "darwin":
            check_native_offline_percent(directory)
