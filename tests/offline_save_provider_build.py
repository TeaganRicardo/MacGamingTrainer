"""Build a SwiftPM probe and hand its executable to the existing watchdog."""

import os
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def build_offline_save_provider(module_id: str, product: str, scratch: Path) -> Path:
    tables = ROOT / "Modules" / module_id / "frontend/Presentation/Localization"
    os.environ.setdefault("MGT_WORKER_LOCALIZATION_FILES", json.dumps([str(p) for p in tables.glob("*.json")]))
    env = dict(os.environ, MGT_SWIFTPM_MODULES=f":test:{module_id}:offline-save-provider")
    options = ["swift", "build", "--package-path", str(ROOT), "--scratch-path", str(scratch),
               "--manifest-cache", "none", "--configuration", "debug"]
    subprocess.run([*options, "--product", product], env=env, check=True)
    bin_path = subprocess.check_output([*options, "--show-bin-path"], env=env, text=True).strip()
    probe = Path(bin_path) / product
    if not probe.is_file():
        raise FileNotFoundError(f"Missing SwiftPM Save fixture executable: {probe}")
    return probe
