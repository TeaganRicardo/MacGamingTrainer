"""Compatibility adapter for callers of the native test Worker compiler."""

from __future__ import annotations
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
FIXTURE_WORKER = ROOT / "Tools/fixture_worker.sh"
WORKER_SCRATCH_ENV = "MGT_SWIFTPM_WORKER_SCRATCH_DIR"


def build_swiftpm_worker(
    root: Path, worker: Path | None, game_id: str, output: Path, *, optimize: bool = True,
    scratch: Path | None = None,
) -> None:
    root = root.resolve()
    manifest = root / "Package.swift"
    if not manifest.is_file():
        raise FileNotFoundError(f"Missing Worker package manifest: {manifest}")
    command = ["bash", str(FIXTURE_WORKER), "build", str(root), str(worker) if worker is not None else "--declared", game_id, str(output),
               "release" if optimize else "debug"]
    if scratch is not None:
        command.append(str(scratch))
    subprocess.run(command, check=True)


def stage_worker_runtime(root: Path, selection: str, resources: Path, *, plan: Path | None = None) -> None:
    command = ["bash", str(FIXTURE_WORKER), "stage", str(root), selection, str(resources)]
    if plan is not None:
        command.append(str(plan))
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        raise AssertionError(result.stdout + result.stderr)
