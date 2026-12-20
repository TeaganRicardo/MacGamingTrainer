#!/usr/bin/env python3
"""Run the Hades I offline preference and workbench XCTest in the module CI lane."""

import os
from pathlib import Path
import subprocess
import tempfile

MGT_PLATFORM = "both"
ROOT = Path(__file__).resolve().parents[3]

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-percent-") as scratch:
        subprocess.run([
            "swift", "test", "--package-path", str(ROOT), "--scratch-path", scratch,
            "--manifest-cache", "none", "--filter", "HadesPreferenceTests",
        ], env=dict(os.environ, MGT_SWIFTPM_MODULES=":test-hades-preferences"), check=True)
