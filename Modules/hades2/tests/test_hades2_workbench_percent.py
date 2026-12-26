#!/usr/bin/env python3
# mgt-test: both
"""Hades II desired factors vs. stat percentages, tested with offline preference decoding."""
import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from numeric_catalog_fixtures import verify_readback_inventory, worker_preference_sources
from offline_xctest import run_offline_xctest
from swift_fixture_layout import portable_runtime_core_module

HARNESS = (Path(__file__).parent / "fixtures/Hades2WorkbenchPercentTests.swift").read_text(encoding="utf-8")

if __name__ == "__main__":
    module = ROOT / "Modules/hades2"
    workbench = json.loads((module / "workbench.json").read_bytes())
    metrics = [metric for section in workbench["sections"] if section["id"] == "values"
               for group in section["groups"] for metric in group.get("metrics", [])]
    stats = {metric["id"] for metric in metrics if metric["style"] == "stat"}
    verify_readback_inventory(module, values=stats | {
        "health", "maxHealth", "mana", "maxMana", "armor", "money", "rerolls", "spellCharge",
        "spellChargeCost", "biomeTime", "damageMultiplier",
    }, resources={"moneyMultiplier", "resourceMultiplier", "material[id]"})
    bindings = json.loads((module / "data/feature_bindings.json").read_bytes())
    assert {"moneyMultiplierEnabled", "resourceMultiplierEnabled"} <= set(bindings["toggles"])
    factors = {
        field: {"default": default, "min": 1.0, "max": 100.0, "runtime": "resident"}
        for field, default in {"damageMultiplier": 1.0, "moneyMultiplier": 2.0, "resourceMultiplier": 2.0}.items()
    }
    factors["gameSpeed"] = {"default": 1.0, "min": 0.0, "max": 10.0, "runtime": "core"}
    assert bindings["multipliers"] == factors, (
        f"hades2: game settings inventory; expected {factors}, got {bindings['multipliers']}"
    )
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-workbench-percent-") as temp:
        directory = Path(temp)
        main = directory / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        worker = worker_preference_sources("hades2", "Hades2", directory)
        run_offline_xctest("hades2_workbench_percent",
            modules=[portable_runtime_core_module(ROOT)],
            test_sources=[
                main, ROOT / "tests/fixtures/PercentPathExpectations.swift",
                *worker,
            ],
            methods=["testWorkbenchPercent"],
            inputs={"MATRIX": ROOT / "tests/fixtures/percent_migration_paths.tsv", "WORKBENCH": module / "workbench.json"}, cwd=ROOT,
        )
        print("hades2_workbench_percent_ok")
