# mgt-test: both
"""Run the Dave preference and snapshot contracts without launching a worker or a game."""


from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import launch_fixture
from offline_xctest import run_offline_xctest

with tempfile.TemporaryDirectory(prefix="mgt-dave-settings-") as scratch:
    directory = Path(scratch)
    sources = [
        ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Backend/State/BackendFiles.swift",
        ROOT / "Sources/Backend/State/VersionedDocumentStore.swift",
        MODULE / "worker/Live/DavePacket.swift",
        MODULE / "worker/Live/DavePreferences.swift",
    ]
    # The C fixture is still an independent executable and oracle.
    scenes = directory / "DaveScenes"
    subprocess.run([
        shutil.which("clang") or "cc", "-std=c11", "-Wall", "-Wextra", "-Werror",
        str(MODULE / "tests/fixtures/DaveScenes.c"), "-lm", "-o", str(scenes),
    ], check=True)
    receipts = directory / "observations.jsonl"
    result = launch_fixture(
        [scenes], check=True, journey="dave_the_diver.scenes", budgets={"dave_the_diver.scenes": 5.0},
        capture_output=True, text=True,
    )
    receipts.write_text(result.stdout)
    tests = MODULE / "tests/fixtures/DavePreferenceTests.swift"
    run_offline_xctest("dave_the_diver_settings",
        test_sources=[*sources, tests],
        methods=["testPreferencesAndSnapshot", "testCSceneReceiptProjection"],
        inputs={"SETTINGS": directory / "settings.json", "RECEIPTS": receipts},
    )
    print("dave_settings_ok")
