# mgt-portable: isolated
"""Hades II recovery journal: version 1 migration, newer-version refusal, and the one keyed row a retained receipt may settle."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from swift_build import build_probe, worker_headers  # noqa: E402


def run() -> None:
    with TemporaryDirectory(prefix="mgt-hades2-journal-") as directory:
        work = Path(directory)
        swiftc = os.environ.get("SWIFTC", "swiftc")
        swiftc = shutil.which(swiftc) or swiftc
        state = ROOT / "Sources/Backend/State"
        binary = work / "journal"
        sources = [
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            *[state / name for name in ("BackendFiles.swift", "RuntimeRecovery.swift", "JournalFormat.swift", "LinuxSHA256.swift")],
            ROOT / "tests/fixtures/swift/JournalFormatContract.swift",
            ROOT / "Modules/hades2/worker/Hades2RecoveryJournal.swift",
            ROOT / "Modules/hades2/tests/fixtures/RecoveryJournal.swift",
        ]
        build_probe("hades2_recovery_journal", output=binary, harness_sources=sources,
                    flags=("-parse-as-library", "-swift-version", "6", *worker_headers()), swiftc=swiftc, timeout=180)
        cases = work / "cases"
        cases.mkdir()
        result = subprocess.run([binary, cases], timeout=30, capture_output=True, text=True)
        assert result.returncode == 0 and "hades2_recovery_journal_ok" in result.stdout, result.stdout + result.stderr


if __name__ == "__main__":
    run()
