"""The journal format that keys a lost Dead Cells worker's command.

test_deadcells_live_commands.py checks which retained receipts settle it.
"""

from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
STATE = ROOT / "Sources/Backend/State"

with tempfile.TemporaryDirectory(prefix="mgt-deadcells-reconnect-") as tmp:
    root = Path(tmp)
    main, binary = root / "main.swift", root / "journal"
    main.write_text((Path(__file__).with_name("fixtures") / "ReconnectRecovery/main.swift").read_text())
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        *(["-I", ROOT / "Native/LinuxWorker"] if sys.platform == "linux" else []),
        *[STATE / f"{name}.swift" for name in ("BackendFiles", "JournalFormat", "RuntimeRecovery", "LinuxSHA256")],
        ROOT / "Modules/deadcells/worker/DeadCellsRecoveryJournal.swift",
        ROOT / "tests/fixtures/swift/JournalFormatContract.swift", main, "-o", binary,
    ], check=True, timeout=90)
    subprocess.run([binary, root], check=True, timeout=30)
print("deadcells_reconnect_recovery_ok")
