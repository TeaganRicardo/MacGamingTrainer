# mgt-test: both
"""Exercise the app-owned C mailbox and Swift journal without an installed game."""
from pathlib import Path
import os
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
MAILBOX_HEADERS = ROOT / "Native/CommandMailbox"
FIXTURES = ROOT / "tests/fixtures/owned_mailbox"


def run() -> None:
    with TemporaryDirectory(prefix="mgt-owned-mailbox-") as directory:
        work = Path(directory)
        cc = os.environ.get("CC", "cc")
        swiftc = os.environ.get("SWIFTC", "swiftc")
        strict = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-pedantic", "-pthread"]
        wire = work / "wire-version"
        subprocess.run([cc, *strict, "-I", MAILBOX_HEADERS, FIXTURES / "wire_version.c", "-o", wire],
                       check=True, timeout=60)
        subprocess.run([wire], check=True, timeout=15)
        observation = work / "observation"
        for flags in ([], ["-DMGT_MAILBOX_RETAINS_RECEIPT"]):
            subprocess.run([cc, *strict, *flags, "-I", MAILBOX_HEADERS, FIXTURES / "observation.c", "-o", observation],
                           check=True, timeout=60)
            subprocess.run([observation], check=True, timeout=15)
        native = work / "OwnedMailbox.o"
        subprocess.run([cc, *strict, "-I", MAILBOX_HEADERS, "-c", FIXTURES / "OwnedMailbox.c", "-o", native], check=True, timeout=60)
        c_test = work / "concurrency"
        subprocess.run([cc, *strict, "-I", MAILBOX_HEADERS, "-I", FIXTURES, FIXTURES / "concurrency.c", native, "-o", c_test],
                       check=True, timeout=60)
        subprocess.run([c_test], check=True, timeout=15)
        state = ROOT / "Sources/Backend/State"
        swift_test = work / "recovery"
        subprocess.run([
            swiftc, "-swift-version", "6", "-package-name", "MacGamingTrainer", "-I", FIXTURES,
            "-Xcc", f"-I{MAILBOX_HEADERS}", *(["-I", ROOT / "Native/LinuxWorker"] if sys.platform == "linux" else []),
            "-module-cache-path", work / "modules", "-o", swift_test, native,
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            FIXTURES / "OwnedMailboxReceiptClient.swift",
            *[state / name for name in ("BackendFiles.swift", "RuntimeRecovery.swift", "JournalFormat.swift", "LinuxSHA256.swift")],
            FIXTURES / "Recovery.swift",
        ], check=True, timeout=120)
        subprocess.run([swift_test, work / "journal.json"], check=True, timeout=15)


if __name__ == "__main__":
    run()
