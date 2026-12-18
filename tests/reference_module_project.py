"""An isolated checkout with the Reference template installed as a source module."""

from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
MODULE_ID = "reference_fixture"
TEMPLATE = ROOT / "ContractFixtures/reference_module"


def create_swift_project(checkout: Path) -> Path:
    for relative in ("Sources/Core", "Sources/Backend", "Tools", "Native", "Resources"):
        shutil.copytree(ROOT / relative, checkout / relative, ignore=shutil.ignore_patterns("__pycache__"))
    for relative in ("Sources/App.swift", "Info.plist", "build.sh"):
        shutil.copy2(ROOT / relative, checkout / relative)
    module = checkout / "Modules" / MODULE_ID
    shutil.copytree(TEMPLATE, module)
    return module


def swift_source(module: Path, declaration: str) -> Path:
    """Find the unique owner of an instrumentation point in the copied module."""
    matches = [path for path in (module / "frontend").rglob("*.swift") if declaration in path.read_text()]
    assert len(matches) == 1, (declaration, matches)
    return matches[0]


def tool(checkout: Path, name: str, *arguments: str | Path, check: bool = True) -> subprocess.CompletedProcess[str]:
    completed = subprocess.run(
        [sys.executable, "-B", checkout / "Tools" / name, *arguments],
        cwd=checkout,
        text=True,
        capture_output=True,
    )
    if check and completed.returncode:
        raise AssertionError(completed.stdout + completed.stderr)
    return completed


def stage_project(checkout: Path, resources: Path, game_selection: str = MODULE_ID) -> Path:
    selection = checkout / "reference-selection.json"
    selection.write_text(tool(checkout, "product_support.py", game_selection).stdout, encoding="utf-8")
    tool(checkout, "package_app.py", "stage-runtime", selection, checkout, resources)
    return resources / "Backend"
