"""Build a SwiftPM probe and hand its executable to the existing watchdog."""

import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from headless_worker import worker_fixture_localization_files


def build_offline_save_provider(module_id: str, product: str, scratch: Path) -> Path:
    os.environ.setdefault("MGT_WORKER_LOCALIZATION_FILES", worker_fixture_localization_files(ROOT, module_id))
    package = ROOT / "Modules" / module_id / "tests/SwiftPMOfflineSave"
    options = ["swift", "build", "--package-path", str(package), "--scratch-path", str(scratch),
               "--configuration", "debug"]
    subprocess.run([*options, "--product", product], check=True)
    bin_path = subprocess.check_output([*options, "--show-bin-path"], text=True).strip()
    probe = Path(bin_path) / product
    if not probe.is_file():
        raise FileNotFoundError(f"Missing SwiftPM Save fixture executable: {probe}")
    return probe
