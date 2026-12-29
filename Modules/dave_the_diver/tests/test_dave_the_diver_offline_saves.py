# mgt-test: macos
"""Run the synthetic Dave Save XCTest under the same process watchdog."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests")]

from macos_fixture_policy import launch_fixture
from offline_xctest import build_offline_xctest, xctest_command
from offline_save_provider_build import save_sources
from swift_build import worker_headers

with tempfile.TemporaryDirectory(prefix="dave-offline-") as scratch:
    folder = Path(scratch)
    artifact = build_offline_xctest(
        "dave_the_diver_offline_save",
        output_directory=folder,
        core=True, test_class="DaveOfflineSaveTests",
        test_sources=[
            *save_sources(),
            MODULE / "worker/Save/DaveTheDiverSaves.swift",
            Path(__file__).with_name("fixtures") / "DaveOfflineSaveTests.swift",
        ],
        support_flags=worker_headers(),
        cwd=ROOT,
    )
    selector = "OfflineFixtureTests.DaveOfflineSaveTests/testSyntheticSnapshotLabelsAndRestore"
    command = xctest_command(artifact, selector)
    # Run the built test directly: the watchdog owns the process that exercises
    # the fixture, not a SwiftPM parent that starts it later.
    locales = [
        str(MODULE / row["source"])
        for row in json.loads((MODULE / "module.json").read_bytes())["appResources"]
        if row["destination"] in ("dave_the_diver.en.json", "dave_the_diver.zh-CN.json")
    ]
    result = launch_fixture(
        command,
        journey="dave_the_diver.offline_snapshot",
        budgets={"dave_the_diver.offline_snapshot": 20.0},
        env=dict(
            os.environ,
            TMPDIR=str(folder),
            MGT_XCTEST_MODULE=str(MODULE),
            MGT_WORKER_LOCALIZATION_FILES=json.dumps(locales),
        ),
        capture_output=True,
        text=True,
    )
    print(result.stdout, end="")
    print(result.stderr, file=sys.stderr, end="")
    result.check_returncode()
    assert "dave_offline_snapshot_xctest_ok" in result.stdout.splitlines(), result.stdout
    print("dave_offline_snapshot_ok")
