"""Build a SwiftPM probe and hand its executable to the existing watchdog."""

import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def build_offline_save_provider(product: str, scratch: Path) -> Path:
    env = dict(os.environ, MGT_SWIFTPM_MODULES=":test-offline-save-providers")
    options = ["swift", "build", "--package-path", str(ROOT), "--scratch-path", str(scratch),
               "--manifest-cache", "none", "--configuration", "debug"]
    subprocess.run([*options, "--product", product], env=env, check=True)
    bin_path = subprocess.check_output([*options, "--show-bin-path"], env=env, text=True).strip()
    probe = Path(bin_path) / product
    if not probe.is_file():
        raise FileNotFoundError(f"Missing SwiftPM Save fixture executable: {probe}")
    return probe
