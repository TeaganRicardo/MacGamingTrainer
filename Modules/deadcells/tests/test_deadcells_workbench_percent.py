#!/usr/bin/env python3
"""Dead Cells structured numeric inputs: declared UI units and untouched legacy storage."""
import csv
from decimal import Decimal
import json
import re
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from numeric_catalog_fixtures import verify_readback_inventory
from offline_xctest import run_offline_xctest
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule, portable_runtime_core_module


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
    check_offline_matrix()
    fixtures = Path(__file__).with_name("fixtures")
    core = SwiftModule(
        SWIFT_CORE_MODULE,
        (
            *portable_runtime_core_module(ROOT).sources,
            ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift",
            ROOT / "Sources/Core/Runtime/WorkbenchState.swift",
        ),
    )
    run_offline_xctest(
        "deadcells_workbench_percent",
        test_class="DeadCellsPreferenceTests",
        methods=[
            "testEachMultiplierRequiresItsOwnExactReceiptAndLiveOwner",
            "testOfflineNumericSchemaAndHistoricalPreferences",
        ],
        modules=[core],
        test_sources=[
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Sources/Backend/WorkerAdapter.swift",
            module / "worker/DeadCellsLiveFields.swift",
            module / "worker/DeadCellsPackWorkbench.swift",
            module / "worker/DeadCellsPreferences.swift",
            fixtures / "DeadCellsPreferenceTests.swift",
            fixtures / "OfflineWorkbenchPreferences.swift",
        ],
        inputs={"ROOT": ROOT},
        cwd=ROOT,
    )
