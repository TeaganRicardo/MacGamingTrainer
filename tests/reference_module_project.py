"""An isolated checkout with the Reference template installed as a source module."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
MODULE_ID = "reference_fixture"


def create_project(checkout: Path) -> Path:
    for relative in ("Backend/core", "Sources/Core", "Tools", "Native", "Resources"):
        shutil.copytree(ROOT / relative, checkout / relative, ignore=shutil.ignore_patterns("__pycache__"))
    for relative in ("Backend/games/__init__.py", "Sources/App.swift", "Info.plist", "build.sh"):
        target = checkout / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / relative, target)

    module = checkout / "Modules" / MODULE_ID
    shutil.copytree(ROOT / "ContractFixtures/reference_module", module)
    manifest_path = module / "module.json"
    (module / "backend/module.json").rename(manifest_path)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    manifest["frontend"].update(sourceDirectory="frontend", swiftModule="ReferenceFixture")
    for item in manifest["appResources"]:
        item["source"] = "frontend/" + item["source"].split("/", 2)[2]
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    return module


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


def stage_project(checkout: Path, resources: Path) -> Path:
    selection = checkout / "reference-selection.json"
    selection.write_text(tool(checkout, "product_support.py", MODULE_ID).stdout, encoding="utf-8")
    tool(checkout, "package_app.py", "stage-runtime", selection, checkout, resources)
    return resources / "Backend"
