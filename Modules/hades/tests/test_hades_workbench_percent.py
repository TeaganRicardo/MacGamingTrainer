#!/usr/bin/env python3
# mgt-test: both
"""Run the Hades I offline preference and workbench XCTest in the module CI lane."""

from pathlib import Path
import re
import os
import json
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from numeric_catalog_fixtures import verify_readback_inventory

if __name__ == "__main__":
    module = ROOT / "Modules/hades"
    frontend = module / "frontend"
    declared = (frontend / "Sections/HadesWorkbenchPercent.swift").read_text(encoding="utf-8")
    percentages = set(re.findall(r'^\s*"([\w]+)":', declared, re.M))
    hero = (frontend / "Views/HadesValuesSection.swift").read_text(encoding="utf-8")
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
            [str(p) for p in (frontend / "Presentation/Localization").glob("*.json")])), check=True)
