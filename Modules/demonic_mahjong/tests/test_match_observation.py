"""Portable typed match observation fixture; no game process or Mac required."""
from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
with TemporaryDirectory() as directory:
    binary = Path(directory) / "match"
    subprocess.run([
        os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
        "-Wno-unused-function", "-I", str(MODULE / "native"),
        "-I", str(ROOT / "Native" / "CommandMailbox"),
        str(MODULE / "tests" / "fixtures" / "MatchObservation.c"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
