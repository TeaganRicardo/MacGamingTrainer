# mgt-test: both
"""Exercise the app-owned C mailbox and Swift journal without an installed game."""
from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "Native/CommandMailbox/Owned"
FIXTURES = ROOT / "tests/fixtures/owned_mailbox"


def run() -> None:
    with TemporaryDirectory(prefix="mgt-owned-mailbox-") as directory:
        work = Path(directory)
        cc = os.environ.get("CC", "cc")
        swiftc = os.environ.get("SWIFTC", "swiftc")
        strict = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-pedantic", "-pthread"]
        native = work / "OwnedMailbox.o"
        subprocess.run([cc, *strict, "-c", NATIVE / "OwnedMailbox.c", "-o", native], check=True, timeout=60)
        c_test = work / "concurrency"
        subprocess.run([cc, *strict, "-I", NATIVE, FIXTURES / "concurrency.c", native, "-o", c_test],
                       check=True, timeout=60)
        subprocess.run([c_test], check=True, timeout=15)
        v2_test = work / "receipt_protocol_v2"
        subprocess.run([cc, *strict, "-I", ROOT / "Native/CommandMailbox",
                        FIXTURES / "receipt_protocol_v2.c", native, "-o", v2_test],
                       check=True, timeout=60)
        subprocess.run([v2_test], check=True, timeout=15)
        state = ROOT / "Sources/Backend/State"
        swift_test = work / "recovery"
        subprocess.run([
            swiftc, "-swift-version", "6", "-package-name", "MacGamingTrainer", "-I", NATIVE,
            "-module-cache-path", work / "modules", "-o", swift_test, native,
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/Mailbox/OwnedMailboxReceiptClient.swift",
            *[state / name for name in ("BackendFiles.swift", "RuntimeRecovery.swift", "JournalFormat.swift")],
            FIXTURES / "Recovery.swift",
        ], check=True, timeout=120)
        subprocess.run([swift_test, work / "journal.json"], check=True, timeout=15)


if __name__ == "__main__":
    run()
