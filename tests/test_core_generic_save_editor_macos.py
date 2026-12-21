"""Native macOS end-to-end tests for Core Generic Save Editor and TrainerStructuredSaveEditorClient."""

import os
import sys
import tempfile
from pathlib import Path

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import launch_fixture, FixtureWorker
from reference_generic_save_worker import prepare_generic_save_worker
from mounted_core_save_build import build_mounted_core_save_fixture

MGT_PLATFORM = "macos"

if sys.platform != "darwin":
    raise SystemExit("macOS-only Core Generic Save Editor test")

ROOT = Path(__file__).resolve().parents[1]

with tempfile.TemporaryDirectory(prefix="mgt-core-save-editor-macos-") as temporary:
    base = Path(temporary)
    home = base / "home"
    home.mkdir()
    worker_path, manifest = prepare_generic_save_worker(base)
    binary = build_mounted_core_save_fixture("MountedGenericSaveEditor", base / "core-generic-save-editor-macos")
    env = dict(
        os.environ,
        HOME=str(home),
        CFFIXED_USER_HOME=str(home),
        TMPDIR=str(base),
    )
    run = launch_fixture(
        [str(binary), FixtureWorker(str(worker_path)), str(manifest)],
        journey="native.core_generic_save_editor",
        budgets=JOURNEY_BUDGETS,
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
    )
    if run.returncode != 0 or "core_generic_save_editor_macos_ok" not in run.stdout:
        print(run.stdout)
        print(run.stderr)
        raise SystemExit(run.returncode or 1)
    print("core_generic_save_editor_macos_ok")
