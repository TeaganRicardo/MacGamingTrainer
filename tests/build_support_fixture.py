"""Use the real Swift packaging helper to assemble disposable test inputs."""

import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def compile_build_tool(destination: Path) -> Path:
    subprocess.run(["bash", ROOT / "Tools/BuildSupport/compile.sh", destination], cwd=ROOT, check=True)
    return destination
