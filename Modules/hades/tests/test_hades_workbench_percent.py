#!/usr/bin/env python3
"""Run the Hades I offline preference and workbench XCTest in the module CI lane."""

import json
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from offline_xctest import run_offline_xctest
from swift_build import worker_contract_sources, worker_headers

if __name__ == "__main__":
    module = ROOT / "Modules/hades"
    os.environ["MGT_HADES_PACK_FIXTURE_ROOT"] = str(module)
    os.environ["MGT_WORKER_LOCALIZATION_FILES"] = json.dumps(
        [str(p) for p in sorted((module / "presentation/Localization").glob("*.json"))]
    )
    with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-percent-") as scratch:
        run_offline_xctest(
            "hades_workbench_percent",
            test_class="HadesPreferenceTests",
            test_sources=[
                *worker_contract_sources("hades", Path(scratch), ["HadesCatalog", "HadesPackReadings", "HadesPreferences"]),
                ROOT / "tests/fixtures/PercentPathExpectations.swift",
                module / "tests/fixtures/DeclaredHadesWorkbench.swift",
                module / "tests/fixtures/HadesPreferenceTests.swift",
            ],
            support_flags=worker_headers(), inputs={"ROOT": ROOT},
        )
