"""Isolated source-only Worker fixture, with an optional inert App-build probe."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import sys

from swift_fixture_layout import ROOT
from fixture_worker_build import build_fixture_worker, stage_worker_runtime
from headless_worker import stage_worker_localizations


MODULE_ID = "reference_fixture"
TEMPLATE = ROOT / "ContractFixtures/reference_module"


def create_swift_project(checkout: Path, *, legacy_app: bool = False) -> Path:
    for relative in ("Sources/Core", "Sources/Backend", "Tools", "Native", "Resources"):
        shutil.copytree(ROOT / relative, checkout / relative, ignore=shutil.ignore_patterns("__pycache__"))
    for relative in ("Sources/App.swift", "Sources/ProductMigrations.swift", "Info.plist", "build.sh"):
        shutil.copy2(ROOT / relative, checkout / relative)
    module = checkout / "Modules" / MODULE_ID
    shutil.copytree(TEMPLATE, module)
    if legacy_app:
        # Some existing archive/build-input negatives exercise the retained
        # App tool's selection/staging paths. Use only an inert source probe in
        # that disposable directory; no game model, view or frontend template.
        declaration = module / "module.json"
        raw = json.loads(declaration.read_bytes())
        platform = raw["buildRequirements"]
        raw["frontend"] = {
            "sourceDirectory": "frontend", "swiftModule": "ReferenceFixture",
            "moduleType": "ReferenceFixtureGameModule",
            "architectures": platform.pop("architectures"),
            "minimumMacOS": platform.pop("minimumMacOS"),
        }
        raw["commandContract"]["sharedNumericEditorInventory"] = {}
        declaration.write_text(json.dumps(raw))
        frontend = module / "frontend"
        frontend.mkdir()
        (frontend / "BuildProbe.swift").write_text("let referenceFixtureBuildProbe = true\n")
    return module


def build_reference_worker(
    checkout: Path, output: Path, *, game_id: str = MODULE_ID, optimize: bool = False,
) -> None:
    """Build a disposable installed Reference variant with the product worker graph."""
    checkout = checkout.resolve()
    # Build the caller's adapter, backend patches, and declarations. A
    # disposable Worker does not need the App package or its SwiftPM plugins.
    build_fixture_worker(checkout, game_id, output, optimize=optimize,
                         scratch=checkout / ".build" / "reference-fixture")
    module = checkout / "Modules" / game_id
    stage_worker_localizations(module / "module.json", module)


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
    stage_worker_runtime(checkout, game_selection, resources, plan=checkout / "reference-selection.json")
    return resources / "Backend"
