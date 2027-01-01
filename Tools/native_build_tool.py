"""Invoke the checked-out native tooling from portable fixture/developer Python."""

from __future__ import annotations

from functools import cache
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


@cache
def native_tool() -> Path:
    return Path(subprocess.check_output(
        ["bash", ROOT / "Tools/BuildSupport/run.sh", "--tool-path"], cwd=ROOT, text=True).strip())


def native_run(root: Path, *arguments: str | Path, check: bool = True, input: str | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run([native_tool(), *arguments], cwd=root,
                          env={**os.environ, "MGT_BUILD_ROOT": str(root)},
                          input=input, capture_output=True, text=True, check=check)
