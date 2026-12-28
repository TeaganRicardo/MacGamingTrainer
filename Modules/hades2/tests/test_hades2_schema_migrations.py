"""Run the offline Hades II preference XCTest group in the module CI lane."""

import json
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from hades2_test_resources import localization_files
from offline_xctest import run_offline_xctest
from swift_fixture_layout import (
    generate_command_fixture,
    portable_linux_flags,
    portable_worker_state_module,
)

HADES2_PREFERENCE_METHODS = [
    "testDurablePreferenceNormalization",
    "testHistoricalPercentagesAndCurrentBounds",
    "testCompatibleReplayKeepsLegacyBytes",
    "testRetiredWorldFieldsDoNotReappear",
    "testHistoricalProfileFixtureDesiredPayloads",
    "testProfileNestedSchemaBoundaries",
]

module = ROOT / "Modules/hades2"
os.environ["MGT_WORKER_LOCALIZATION_FILES"] = json.dumps([str(p) for p in localization_files()])

with tempfile.TemporaryDirectory(prefix="h2-durable-rules-") as scratch:
    selected_command = generate_command_fixture(module, Path(scratch) / "commands")
    run_offline_xctest(
        "hades2_schema_migrations",
        test_class="Hades2PreferenceTests",
        methods=HADES2_PREFERENCE_METHODS,
        modules=[portable_worker_state_module(ROOT)],
        test_sources=[
            module / "worker/Hades2CommandValidation.swift",
            module / "worker/Hades2DesiredReconciler.swift",
            module / "worker/Hades2Preferences.swift",
            selected_command,
            Path(__file__).with_name("fixtures") / "Hades2PreferenceTests.swift",
        ],
        inputs={"FIXTURES": Path(__file__).with_name("fixtures") / "profiles"},
        support_flags=portable_linux_flags(ROOT),
        cwd=ROOT,
    )

print("hades2_schema_migrations_ok")
