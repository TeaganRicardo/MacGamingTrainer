"""Build the mounted Core Save probes without moving their runtime fixtures."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries  # noqa: E402


def build_mounted_core_save_fixture(product: str, destination: Path) -> Path:
    core = ROOT / "Sources/Core"
    sources = [path.relative_to(core).as_posix() for path in source_tree_entries(ROOT, core) if path.suffix == ".swift"]
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    env = dict(os.environ, SDKROOT=sdk, MGT_SWIFTPM_MODULES=":test-mounted-core-save",
               MGT_SWIFTPM_SOURCES=json.dumps({"Sources/Core": sources}))
    # Share SwiftPM's build-only TrainerCore artifacts across the three tests.
    scratch = ROOT / ".build" / "mounted-core-save"
    options = ["xcrun", "swift", "build", "--package-path", str(ROOT), "--scratch-path", str(scratch),
               "--manifest-cache", "none", "--configuration", "debug", "--sdk", sdk]
    subprocess.run([*options, "--product", product], env=env, check=True)
    products = Path(subprocess.check_output([*options, "--show-bin-path"], env=env, text=True).strip())
    # Bundle.main and localization lookup still see the existing private fixture path.
    shutil.copy2(products / product, destination)
    return destination
