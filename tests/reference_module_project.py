"""An isolated checkout with the Reference template installed as a source module."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import sys

from swiftpm_offline_fixture import _driver
from build_inputs import runtime_source_files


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


def build_reference_worker(
    checkout: Path, output: Path, *, game_id: str = MODULE_ID, optimize: bool = False,
) -> None:
    """Build a disposable installed Reference variant with the product worker graph."""
    checkout = checkout.resolve()
    worker_path = Path("Modules") / game_id / "worker"
    # Build the wired fixture from this checkout, including caller-owned
    # adapter, backend patches, and manifests, not the built-in Reference.
    for relative in ("Package.swift", "app.json", "Sources/App.swift"):
        destination = checkout / relative
        if not destination.exists():
            shutil.copy2(ROOT / relative, destination)
    plugins = checkout / "Plugins/GenerateBindings"
    if not plugins.exists():
        shutil.copytree(ROOT / "Plugins/GenerateBindings", plugins)
    installed_sources = {
        worker_path.as_posix(): [
            path.relative_to(checkout / worker_path).as_posix()
            for path in runtime_source_files(checkout, checkout / worker_path) if path.suffix == ".swift"
        ],
    }
    swift, env, sdk = _driver(None)
    env.update(MGT_SWIFTPM_MODULES=game_id, MGT_SWIFTPM_SOURCES=json.dumps(installed_sources))
    command = [
        str(swift), "build", "--build-system", "native", "--package-path", str(checkout),
        "--scratch-path", str(checkout / ".build" / "reference-fixture"),
        "--manifest-cache", "none", "--configuration", "release" if optimize else "debug",
        "--disable-index-store",
    ]
    if sdk:
        command += ["--sdk", sdk]
    product = f"{game_id}-worker"
    subprocess.run([*command, "--product", product], cwd=checkout, env=env, check=True)
    bin_path = subprocess.check_output([*command, "--show-bin-path"], cwd=checkout, env=env, text=True)
    shutil.copy2(Path(bin_path.strip()) / product, output)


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
