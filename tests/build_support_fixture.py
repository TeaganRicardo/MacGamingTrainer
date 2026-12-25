"""Use the checkout's canonical Swift packaging tool for disposable test inputs."""

import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def compile_build_tool(destination: Path, *, timeout: float | None = None) -> Path:
    # Reuse the source/toolchain-keyed native bootstrap for unchanged tools.
    # Each test still owns the executable it passes to its disposable checkout.
    tool = subprocess.check_output(
        ["bash", ROOT / "Tools/BuildSupport/run.sh", "--tool-path"], cwd=ROOT, text=True, timeout=timeout,
    ).strip()
    shutil.copy2(tool, destination)
    return destination
