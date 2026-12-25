# mgt-test: both
"""Run the offline Hades II preference XCTest group in the module CI lane."""

import os
import json
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[3]

with tempfile.TemporaryDirectory(prefix="h2-durable-rules-") as scratch:
    subprocess.run([
        "swift", "test", "--package-path", str(Path(__file__).with_name("SwiftPM")), "--scratch-path", scratch,
        "--filter", "Hades2PreferenceTests",
    ], env=dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps([str(p) for p in (ROOT / "Modules/hades2/frontend/Presentation/Localization").glob("*.json")])), check=True)

print("hades2_schema_migrations_ok")
