"""Run the offline Hades II preference XCTest group in the module CI lane."""

import os
from pathlib import Path
import subprocess
import tempfile

MGT_PLATFORM = "both"

ROOT = Path(__file__).resolve().parents[3]

with tempfile.TemporaryDirectory(prefix="h2-durable-rules-") as scratch:
    subprocess.run([
        "swift", "test", "--package-path", str(ROOT), "--scratch-path", scratch,
        "--manifest-cache", "none", "--filter", "Hades2PreferenceTests",
    ], env=dict(os.environ, MGT_SWIFTPM_MODULES=":test-hades2-preferences"), check=True)

print("hades2_schema_migrations_ok")
