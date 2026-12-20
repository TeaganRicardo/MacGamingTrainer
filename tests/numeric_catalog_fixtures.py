"""Compile only storage and validation sources beside the portable numeric harness."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from generate_module_commands import render_commands  # noqa: E402


def worker_preference_sources(module: str, directory: Path) -> tuple[list[Path], list[str]]:
    binding = directory / "SelectedCommand.swift"
    name = {"deadcells": "DeadCells", "hades": "Hades", "hades2": "Hades2"}[module]
    binding.write_text(render_commands(module, worker=True) + f"\ntypealias SelectedWorkerCommand = {name}Command\n")
    core = ROOT / "Sources/Core/Runtime"
    backend = ROOT / "Sources/Backend"
    sources = [
        binding, core / "BackendWire.swift", core / "TrainerJSON.swift", backend / "WorkerAdapter.swift",
        ROOT / "Modules" / module / "worker" / f"{name}Preferences.swift",
    ]
    flags = ["-parse-as-library"]
    if module in {"deadcells", "hades"}:
        sources.append(backend / "State/BackendFiles.swift")
    if module == "hades":
        sources.extend(backend / "State" / f"{state}.swift" for state in (
            "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256",
        ))
        if sys.platform == "linux":
            flags.extend(("-I", str(ROOT / "Native/LinuxWorker")))
    return sources, flags
