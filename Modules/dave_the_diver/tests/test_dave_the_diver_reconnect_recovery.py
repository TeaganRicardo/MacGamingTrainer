# mgt-test: both
"""The journal format and native filter behind a lost Dave worker's command.

test_dave_the_diver_settings.py checks which retained receipts settle it.
"""

import ctypes
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
STATE = ROOT / "Sources/Backend/State"


def check_journal(root: Path) -> None:
    main, binary = root / "main.swift", root / "journal"
    main.write_text("""import Foundation
try checkJournalFormat(DaveRecoveryJournal.format, version: 2,
                       in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
""")
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        *[STATE / f"{name}.swift" for name in ("BackendFiles", "JournalFormat", "RuntimeRecovery")],
        ROOT / "Modules/dave_the_diver/worker/Live/DaveRecoveryJournal.swift",
        ROOT / "tests/fixtures/swift/JournalFormatContract.swift", main, "-o", binary,
    ], check=True, timeout=90)
    subprocess.run([binary, root], check=True, timeout=30)


def check_native_filter(root: Path) -> None:
    source, library = root / "filter.c", root / "filter.dylib"
    source.write_text("""#define _DARWIN_C_SOURCE 1
#include "CommandMailbox.c"
__attribute__((visibility("default")))
int definite(uint32_t outcome, int32_t status, const unsigned char *bytes, size_t length) {
    return mgtMailboxReceiptIsDefinite(outcome, status, bytes, length);
}
__attribute__((visibility("default"))) const uint32_t success = MGT_MAILBOX_SUCCESS, error = MGT_MAILBOX_ERROR;
""")
    subprocess.run([
        "/usr/bin/cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Wno-unused-function", "-dynamiclib",
        "-I", ROOT / "Modules/dave_the_diver/native", "-I", ROOT / "Native/CommandMailbox", source, "-o", library,
    ], check=True, timeout=60)
    native = ctypes.CDLL(str(library))
    native.definite.argtypes = [ctypes.c_uint32, ctypes.c_int32, ctypes.c_char_p, ctypes.c_size_t]
    success, error = (ctypes.c_uint32.in_dll(native, name).value for name in ("success", "error"))
    for reply in (b"[218,1,0]", b"[0]"):
        assert native.definite(success, 0, reply, len(reply)) == 1, reply
        assert native.definite(error, 0, reply, len(reply)) == 0
        assert native.definite(success, 1, reply, len(reply)) == 0
    for reply in (b"", b"[]", b"{}", b"[1,-2]", b"[1,a]", b"[1", b"MGT_OUTCOME_UNKNOWN: lost"):
        assert native.definite(success, 0, reply, len(reply)) == 0, reply


with tempfile.TemporaryDirectory(prefix="mgt-dave-reconnect-") as tmp:
    check_journal(Path(tmp))
    # The consumer needs Darwin headers.
    if sys.platform == "darwin":
        check_native_filter(Path(tmp))
print("dave_reconnect_recovery_ok")
