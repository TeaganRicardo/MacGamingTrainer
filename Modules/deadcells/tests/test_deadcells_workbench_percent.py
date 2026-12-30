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
from offline_xctest import run_offline_xctest
from swift_build import worker_contract_sources, worker_headers
import tempfile


def check_offline_matrix():
    # Saved and current Assist Mode both have explicit percent bounds.
    with (ROOT / "tests/fixtures/percent_migration_paths.tsv").open() as source:
        matrix = list(csv.DictReader(source, delimiter="\t"))
    keys = {(r["module"], r["surface"], r["id"]) for r in matrix}
    assert len(keys) == len(matrix), "duplicate percent matrix path"
    rows = [r for r in matrix if r["module"] == "deadcells"]
    data = ROOT / "Modules/deadcells/data"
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
    rows = set(re.findall(r'Metric\("([^"]+)"', projection))
    assert rows.intersection(declared) == declared - {"ammo", "ammoSecondary", "movementSpeed", "damageMultiplier", "cellsMultiplier"}
    check_offline_matrix()
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-contracts-") as tmp:
        run_offline_xctest(
            "deadcells_workbench_percent",
            test_class="DeadCellsPreferenceTests",
            test_sources=[
                *worker_contract_sources("deadcells", Path(tmp), [
                    "DeadCellsLiveFields", "DeadCellsPackWorkbench", "DeadCellsPreferences",
                    "DeadCellsLiveObservation", "DeadCellsLivePayload", "DeadCellsLiveReceipt", "Catalog/DeadCellsLiveCatalog",
                ]),
                fixtures / "DeadCellsPreferenceTests.swift", fixtures / "OfflineWorkbenchPreferences.swift",
                module / "tests/fixtures/DeadCellsFixtureState.swift",
            ],
            inputs={"ROOT": ROOT}, support_flags=worker_headers(),
        )
