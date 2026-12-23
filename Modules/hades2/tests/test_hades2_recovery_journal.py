# mgt-test: both
"""Hades II recovery journal: version 1 migration, newer-version refusal, and the one keyed row a retained receipt may settle."""
from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[3]


def run() -> None:
    with TemporaryDirectory(prefix="mgt-hades2-journal-") as directory:
        work = Path(directory)
        swiftc = os.environ.get("SWIFTC", "swiftc")
        state = ROOT / "Sources/Backend/State"
        binary = work / "journal"
        subprocess.run([
            swiftc, "-swift-version", "6", "-package-name", "MacGamingTrainer",
            "-module-cache-path", work / "modules", "-o", binary,
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            *[state / name for name in ("BackendFiles.swift", "RuntimeRecovery.swift", "JournalFormat.swift")],
            ROOT / "Modules/hades2/worker/Hades2RecoveryJournal.swift",
            ROOT / "Modules/hades2/tests/fixtures/RecoveryJournal.swift",
        ], check=True, timeout=180)
        cases = work / "cases"
        cases.mkdir()
        result = subprocess.run([binary, cases], check=True, timeout=30, capture_output=True, text=True)
        assert "hades2_recovery_journal_ok" in result.stdout, result.stdout + result.stderr


if __name__ == "__main__":
    run()
