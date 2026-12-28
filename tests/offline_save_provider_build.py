"""Build a shared-graph offline Save provider executable for the existing watchdog."""

from collections.abc import Sequence
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from headless_worker import worker_fixture_localization_files
from swift_fixture_layout import portable_linux_flags, portable_save_support_module
from swiftpm_offline_fixture import build_offline_fixture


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
    linux_flags = portable_linux_flags(ROOT)
    probe = scratch / product
    build_offline_fixture(
        f"{module_id}_offline_save_provider",
        modules=[portable_save_support_module(ROOT)],
        harness_sources=sources,
        output=probe,
        flags=(*linux_flags, *flags),
        support_flags=linux_flags,
        cwd=ROOT,
    )
    if not probe.is_file():
        raise FileNotFoundError(f"Missing SwiftPM Save fixture executable: {probe}")
    return probe
