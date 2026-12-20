"""ctypes view of the native command mailbox exports for Dead Cells contract tests.

Statuses, outcomes and install results are read from
``Native/CommandMailbox/MailboxProtocol.h``, the one definition the C consumer,
the Swift client and these tests share. The receipt struct mirrors
``MGTMailboxReceipt`` and the signatures mirror ``MailboxExports.h``; binding a
library with another ``MGTMailboxABI()`` fails.
"""

import ctypes
from pathlib import Path
import re

HEADER = Path(__file__).resolve().parents[4] / "Native/CommandMailbox/MailboxProtocol.h"
_SOURCE = HEADER.read_text(encoding="utf-8")
_VALUES = {name: int(value) for name, value in re.findall(r"\bMGT_MAILBOX_(\w+) = (-?\d+)\b", _SOURCE)}
ABI_VERSION = int(re.search(r"#define MGT_MAILBOX_ABI (\d+)u", _SOURCE).group(1))

# MGTMailboxResult
OK, POISONED = _VALUES["OK"], _VALUES["POISONED"]
# MGTMailboxOutcome
SUCCESS, ERROR, UNKNOWN = _VALUES["SUCCESS"], _VALUES["ERROR"], _VALUES["UNKNOWN"]
# MGTMailboxInstallStatus
INSTALL_SUCCESS = _VALUES["INSTALL_SUCCESS"]
INSTALL_FAILURE = _VALUES["INSTALL_FAILURE"]
INSTALL_RESTART_REQUIRED = _VALUES["INSTALL_RESTART_REQUIRED"]


class Receipt(ctypes.Structure):
    _fields_ = [
        ("generation_hi", ctypes.c_uint64),
        ("generation_lo", ctypes.c_uint64),
        ("sequence", ctypes.c_uint64),
        ("outcome", ctypes.c_uint32),
        ("status", ctypes.c_int32),
        ("length", ctypes.c_size_t),
        ("execution_ns", ctypes.c_uint64),
        ("queue_ns", ctypes.c_uint64),
    ]


def bind_library(path, label):
    """Load a library that links the mailbox exports and type its producer entry points."""
    library = ctypes.CDLL(str(path))
    pointer, u64 = ctypes.c_void_p, ctypes.c_uint64
    u32, size = ctypes.c_uint32, ctypes.c_size_t
    signatures = {
        "MGTMailboxABI": ([], u32),
        "MGTMailboxSize": ([], size),
        "MGTMailboxInit": ([pointer, size, u64, u64, u32, u32], ctypes.c_int),
        "MGTMailboxSubmit": ([pointer, u64, u64, u64, pointer, size], ctypes.c_int),
        "MGTMailboxRead": ([pointer, u64, u64, u64, ctypes.POINTER(Receipt), pointer, size], ctypes.c_int),
        "MGTMailboxAck": ([pointer, u64, u64, u64], ctypes.c_int),
        "MGTMailboxCancel": ([pointer, u64, u64, u64], ctypes.c_int),
        "MGTMailboxClose": ([pointer, u64, u64], ctypes.c_int),
        "MGTMailboxPoison": ([pointer, u64, u64], ctypes.c_int),
        "MGTMailboxDiagnostics": ([pointer, u64, u64, ctypes.POINTER(u64), size], ctypes.c_int),
    }
    for name, (arguments, result) in signatures.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    if library.MGTMailboxABI() != ABI_VERSION:
        raise ValueError(f"Incompatible {label} command mailbox ABI")
    return library
