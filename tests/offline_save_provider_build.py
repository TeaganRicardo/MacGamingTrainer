"""Build a shared-graph offline Save provider executable for the existing watchdog."""

from collections.abc import Sequence
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from headless_worker import worker_fixture_localization_files
from swift_build import build_probe, worker_headers


def save_sources() -> list[Path]:
    """Wire, filesystem publication and every implementation in the Worker Save engine."""
    backend = ROOT / "Sources/Backend"
    return [
        ROOT / "Sources/Core/Runtime/TrainerJSON.swift", ROOT / "Sources/Core/Runtime/BackendWire.swift",
        ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
        backend / "State/BackendFiles.swift", backend / "State/AtomicFilePublication.swift",
        backend / "State/LinuxSHA256.swift", *sorted((backend / "Save").glob("*.swift")),
    ]


def build_offline_save_provider(
    module_id: str,
    product: str,
    scratch: Path,
    *,
    sources: Sequence[Path],
    flags: Sequence[str] = (),
) -> Path:
    os.environ.setdefault("MGT_WORKER_LOCALIZATION_FILES", worker_fixture_localization_files(ROOT, module_id))
    scratch.mkdir(parents=True, exist_ok=True)
    probe = scratch / product
    build_probe(
        f"{module_id}_offline_save_provider",
        harness_sources=[*save_sources(), *sources],
        output=probe,
        flags=(*worker_headers(), *flags),
        cwd=ROOT,
    )
    if not probe.is_file():
        raise FileNotFoundError(f"Missing Save fixture executable: {probe}")
    return probe
