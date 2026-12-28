"""Compile only storage and validation sources beside the portable numeric harness."""

from __future__ import annotations

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from generate_module_commands import render_commands  # noqa: E402


def worker_preference_sources(module: str, name: str, directory: Path) -> list[Path]:
    binding = directory / "SelectedCommand.swift"
    binding.write_text(render_commands(module, worker=True) + f"\ntypealias SelectedWorkerCommand = {name}Command\n")
    core = ROOT / "Sources/Core/Runtime"
    backend = ROOT / "Sources/Backend"
    return [
        binding, core / "BackendWire.swift", core / "TrainerJSON.swift",
        backend / "State/BackendFiles.swift", backend / "WorkerAdapter.swift",
        ROOT / "Modules" / module / "worker" / f"{name}Preferences.swift",
    ]
