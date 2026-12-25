"""Build a SwiftPM probe and hand its executable to the existing watchdog."""

import os
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def build_offline_save_provider(module_id: str, product: str, scratch: Path) -> Path:
    tables = ROOT / "Modules" / module_id / "frontend/Presentation/Localization"
    os.environ.setdefault("MGT_WORKER_LOCALIZATION_FILES", json.dumps([str(p) for p in tables.glob("*.json")]))
    package = ROOT / "Modules" / module_id / "tests/SwiftPMOfflineSave"
    options = ["swift", "build", "--package-path", str(package), "--scratch-path", str(scratch),
               "--configuration", "debug"]
    subprocess.run([*options, "--product", product], check=True)
    bin_path = subprocess.check_output([*options, "--show-bin-path"], text=True).strip()
    probe = Path(bin_path) / product
    if not probe.is_file():
        raise FileNotFoundError(f"Missing SwiftPM Save fixture executable: {probe}")
    return probe
