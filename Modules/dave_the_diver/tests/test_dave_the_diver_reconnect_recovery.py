"""The journal format behind a lost Dave worker's command.

test_dave_the_diver_settings.py checks which retained receipts settle it.
"""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
STATE = ROOT / "Sources/Backend/State"
FIXTURES = Path(__file__).resolve().parent / "fixtures"


def check_journal(root: Path) -> None:
    main, binary = root / "main.swift", root / "journal"
    shutil.copyfile(FIXTURES / "DaveRecoveryJournalMain.swift", main)
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        *(["-I", ROOT / "Native/LinuxWorker"] if sys.platform == "linux" else []),
        *[STATE / f"{name}.swift" for name in ("BackendFiles", "JournalFormat", "RuntimeRecovery", "LinuxSHA256")],
        ROOT / "Modules/dave_the_diver/worker/Live/DaveRecoveryJournal.swift",
        ROOT / "tests/fixtures/swift/JournalFormatContract.swift", main, "-o", binary,
    ], check=True, timeout=90)
    subprocess.run([binary, root], check=True, timeout=30)


with tempfile.TemporaryDirectory(prefix="mgt-dave-reconnect-") as tmp:
    check_journal(Path(tmp))
print("dave_reconnect_recovery_ok")
