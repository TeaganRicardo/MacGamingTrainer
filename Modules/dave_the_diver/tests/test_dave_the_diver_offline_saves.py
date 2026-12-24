# mgt-test: both
"""Run the synthetic Dave Save XCTest under the same process watchdog."""

import os
import json
from pathlib import Path
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests")]

from macos_fixture_policy import launch_fixture

with tempfile.TemporaryDirectory(prefix="dave-offline-") as scratch:
    folder = Path(scratch)
    options = ["--package-path", str(ROOT), "--scratch-path", str(folder / "swiftpm"), "--manifest-cache", "none"]
    if sys.platform == "linux":
        # The native builder emits a directly selectable XCTest executable.
        # SwiftBuild instead emits its own test-runner front end on Linux.
        options.extend(["--build-system", "native"])
    build_environment = dict(os.environ, MGT_SWIFTPM_MODULES=":test:dave_the_diver:offline-saves")
    subprocess.run(["swift", "build", *options, "--build-tests"], env=build_environment, check=True)
    binaries = Path(subprocess.check_output(
        ["swift", "build", *options, "--show-bin-path"], env=build_environment, text=True,
    ).strip())
    aggregate = binaries / "MacGamingTrainerPackageTests.xctest"
    selector = "DaveOfflineSaveTests.DaveOfflineSaveTests/testSyntheticSnapshotLabelsAndRestore"
    if sys.platform == "darwin":
        # SwiftBuild emits a target bundle; the native builder emits the
        # package bundle. The scratch directory is fresh for each invocation.
        candidates = [p for p in (binaries / "DaveOfflineSaveTests.xctest", aggregate) if p.is_dir()]
        if len(candidates) != 1:
            raise RuntimeError(f"Expected one Dave Save test bundle in {binaries}, found {len(candidates)}")
        xctest = subprocess.check_output(["xcrun", "--find", "xctest"], text=True).strip()
        command = [xctest, "-XCTest", selector, candidates[0]]
    else:
        if not aggregate.is_file():
            raise RuntimeError(f"Dave Save test executable was not built: {aggregate}")
        command = [aggregate, selector]
    # Run the built test directly: the watchdog owns the process that exercises
    # the fixture, not a SwiftPM parent that starts it later.
    result = launch_fixture(
        command, journey="dave_the_diver.offline_snapshot", budgets={"dave_the_diver.offline_snapshot": 20.0},
        env=dict(os.environ, TMPDIR=str(folder), MGT_WORKER_LOCALIZATION_FILES=json.dumps([str(p) for p in (MODULE / "frontend/Presentation/Localization").glob("*.json")])), capture_output=True, text=True,
    )
    print(result.stdout, end="")
    print(result.stderr, file=sys.stderr, end="")
    result.check_returncode()
    assert "dave_offline_snapshot_xctest_ok" in result.stdout.splitlines(), result.stdout
    print("dave_offline_snapshot_ok")
