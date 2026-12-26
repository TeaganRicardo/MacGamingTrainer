#!/usr/bin/env python3
# mgt-test: both
"""Run the Hades I offline preference and workbench XCTest in the module CI lane."""

from pathlib import Path
import os
import json
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from numeric_catalog_fixtures import verify_readback_inventory

if __name__ == "__main__":
    module = ROOT / "Modules/hades"
    workbench = json.loads((module / "workbench.json").read_text())
    sections = {section["id"]: section["groups"] for section in workbench["sections"]}
    metrics = [metric for group in sections["values"] for metric in group.get("metrics", [])]
    values = {metric["id"] for metric in metrics}
    values |= {metric["maximumEdit"]["id"] for metric in metrics if "maximumEdit" in metric}
    resources = {row["multiplier"]["id"] for group in sections["resources"]
                 for row in group.get("rows", []) if "multiplier" in row}
    assert sum(group["kind"] == "resourceEditor" for group in sections["resources"]) == 1
    verify_readback_inventory(module, values=values, resources=resources | {"resource[id]"})
    # The staged bundled frontend is still shipped, so retain its independent
    # readback inventory witness as long as that module exists in the manifest.
    manifest = json.loads((module / "module.json").read_bytes())
    if frontend := manifest.get("frontend"):
        legacy = module / frontend["sourceDirectory"]
        declared = (legacy / "Sections/HadesWorkbenchPercent.swift").read_text(encoding="utf-8")
        percentages = set(re.findall(r'^\s*"([\w]+)":', declared, re.M))
        hero = (legacy / "Views/HadesValuesSection.swift").read_text(encoding="utf-8")
        hero_fields = hero.split("private static let heroValues:", 1)[1].splitlines()[0]
        vitals = set(re.findall(r"\.(\w+)", hero_fields))
        factors = {"moneyMultiplier", "resourceMultiplier"}
        verify_readback_inventory(module, values=vitals | {"dashBonus"} | (percentages - factors),
                                  resources=factors | {"resource[id]"})
    with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-percent-") as scratch:
        subprocess.run([
            "swift", "test", "--package-path", str(Path(__file__).with_name("SwiftPM")), "--scratch-path", scratch,
            "--filter", "HadesPreferenceTests",
        ], env=dict(os.environ, MGT_HADES_PACK_FIXTURE_ROOT=str(module), MGT_WORKER_LOCALIZATION_FILES=json.dumps(
            [str(p) for p in (module / "presentation/Localization").glob("*.json")])), check=True)
