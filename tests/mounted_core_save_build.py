"""Build the mounted Core Save probes without moving their runtime fixtures."""

from __future__ import annotations

import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Mapping

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries  # noqa: E402


MOUNTED_SAVE_PRODUCTS = {
    "tests/test_core_generic_save_editor_macos.py": "MountedGenericSaveEditor",
    "tests/test_core_save_editor_offline_macos.py": "MountedOfflineSaveEditor",
    "tests/test_core_save_manager_macos.py": "MountedSaveManager",
}


def _build_products(outputs: Mapping[str, Path]) -> None:
    core = ROOT / "Sources/Core"
    sources = [path.relative_to(core).as_posix() for path in source_tree_entries(ROOT, core) if path.suffix == ".swift"]
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    env = dict(os.environ, SDKROOT=sdk, MGT_SWIFTPM_MODULES=":test-mounted-core-save",
               MGT_SWIFTPM_SOURCES=json.dumps({"Sources/Core": sources}))
    # Keep the original indexed graph and SDK. Publishing is serialized with
    # other mounted probes using this same checkout-wide build directory.
    scratch = ROOT / ".build" / "mounted-core-save"
    scratch.mkdir(parents=True, exist_ok=True)
    options = ["xcrun", "swift", "build", "--package-path", str(ROOT), "--scratch-path", str(scratch),
               "--manifest-cache", "none", "--configuration", "debug", "--sdk", sdk]
    selection = ["--product", next(iter(outputs))] if len(outputs) == 1 else []
    with (scratch / ".fixture-build.lock").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        subprocess.run([*options, *selection], env=env, check=True)
        products = Path(subprocess.check_output([*options, "--show-bin-path"], env=env, text=True).strip())
        for product, output in outputs.items():
            shutil.copy2(products / product, output)


def _lane_batch(product: str) -> Path | None:
    current = os.environ.get("MGT_MACOS_TEST_PATH")
    scope = os.environ.get("MGT_MACOS_TEST_SCOPE")
    shard = os.environ.get("MGT_MACOS_TEST_SHARD")
    lane = os.environ.get("TMPDIR")
    if MOUNTED_SAVE_PRODUCTS.get(current) != product or not (scope and shard and lane):
        return None
    planned = set(subprocess.check_output(
        [sys.executable, str(ROOT / "Tools/test_platform.py"), "macos", "--scope", scope, "--shard", shard],
        cwd=ROOT, text=True,
    ).splitlines())
    if not MOUNTED_SAVE_PRODUCTS.keys() <= planned:
        return None
    # The test runner creates and removes this private TMPDIR per lane.
    return Path(lane) / "mounted-core-save-batch"


def build_mounted_core_save_fixture(product: str, destination: Path) -> Path:
    batch = _lane_batch(product)
    if batch is None:
        _build_products({product: destination})
        return destination
    with batch.with_suffix(".lock").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        if not batch.is_dir():
            with tempfile.TemporaryDirectory(prefix="mounted-core-save-stage-", dir=batch.parent) as temporary:
                staged = Path(temporary) / "products"
                staged.mkdir()
                print("Building three scheduled mounted Core Save products in one SwiftPM graph.", flush=True)
                _build_products({name: staged / name for name in MOUNTED_SAVE_PRODUCTS.values()})
                staged.rename(batch)
        # Bundle.main and localization still see only this test's original path.
        shutil.copy2(batch / product, destination)
    return destination
