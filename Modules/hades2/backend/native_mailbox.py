"""Install the game-thread mailbox once, behind the Hades debugger boundary."""

import time
from dataclasses import dataclass
from pathlib import Path

from core.adapter import AdapterError
from debugger.expression import expression_options
from core.command_mailbox import (  # noqa: F401 - re-exported install status values
    INSTALL_FAILURE,
    INSTALL_RESTART_REQUIRED,
    INSTALL_SUCCESS,
    check_install_status,
)
from .native_library import load_native_library
from .config import MODULE_NATIVE_DIR
from .operation_budgets import LUA_CLEANUP_TIMEOUT_SECONDS, LUA_EXPRESSION_TIMEOUT_SECONDS


BOOTSTRAP_RENDEZVOUS_UNAVAILABLE = -3


def _check_install_status(status, message, mailbox, transport):
    check_install_status(
        status,
        message,
        mailbox,
        transport,
        restart_required_key="hades2.error.restartRequired",
        refused_key="hades2.error.commandConnectionUnavailable",
    )


def _raise_install_unreturned(error, mailbox, transport):
    if mailbox is not None:
        mailbox.poison()
    transport.tainted = True
    raise AdapterError(
        "restart_required",
        "hades2.error.restartRequired",
        diagnostic="Mailbox installation did not return: " + str(error),
    )


@dataclass(frozen=True)
class CommandMailboxLibrary:
    path: Path
    target_header_base: int
    installer: int
    main_update: int
    bootstrap: int


def prepare_command_mailbox(transport, lldb):
    path = MODULE_NATIVE_DIR / "libMGTCommandMailbox.dylib"
    try:
        library = load_native_library(
            transport,
            lldb,
            path,
            abi_symbol="MGTMailboxABI",
            abi_version=2,
            exports=("MGTCommandMailboxInstall", "MGTCommandMailboxBootstrap"),
        )
        # This entry runs before the game's focus/paused-world checks. The
        # native installer verifies its exact original (or already-owned) bytes.
        # Do not put its original prefix in the ordinary symbol manifest: the
        # process-lifetime hook is legitimately present on a later attachment.
        matches = transport.target.GetModuleAtIndex(0).FindSymbols(
            "_ZN3sgg3App6UpdateEf",
            lldb.eSymbolTypeCode,
        )
        addresses = set()
        for index in range(matches.GetSize()):
            symbol = matches.GetContextAtIndex(index).GetSymbol()
            if symbol.IsValid():
                address = symbol.GetStartAddress().GetLoadAddress(transport.target)
                if address not in (0, lldb.LLDB_INVALID_ADDRESS):
                    addresses.add(address)
        if len(addresses) != 1:
            raise ValueError("Hades main update entry is missing or ambiguous")
        # Rendezvous immediately after the four displaced instructions, where
        # the native trampoline resumes. The debugger lease must retain its
        # stop-reason identity through expression unwind, without overlapping
        # the bytes installed by the process-lifetime hook.
        return CommandMailboxLibrary(
            library.path,
            library.target_header_base,
            library.addresses["MGTCommandMailboxInstall"],
            addresses.pop() + 16,
            library.addresses["MGTCommandMailboxBootstrap"],
        )
    except (OSError, ValueError) as error:
        raise AdapterError(
            "incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=str(error)
        ) from error


def install_command_mailbox(transport, lldb, mailbox, library):
    """Install a lease at the debugger boundary for the legacy transport."""
    _install_at_boundary(transport, lldb, library, str(mailbox.path), mailbox)


def bootstrap_command_mailbox(transport, lldb, library, socket_path):
    """Install the process-lifetime hook and leave the update stop for detach."""
    _install_at_boundary(transport, lldb, library, socket_path, None)


def _install_at_boundary(transport, lldb, library, path, mailbox):
    if getattr(transport, "cleanup_pending", False):
        raise transport._quarantined_error()
    if getattr(transport, "tainted", False):
        raise AdapterError("restart_required", "hades2.error.restartRequired")
    scratch = None
    breakpoint = None
    transport._boundary_initial_stop_pending = False
    cleanup_depth = getattr(transport, "_boundary_cleanup_depth", 0)
    transport._boundary_cleanup_depth = cleanup_depth + 1
    try:
        boundary_options = {"entry_address": library.main_update}
        if mailbox is None:
            boundary_options["require_lua"] = False
        thread, state, breakpoint = transport.boundary(**boundary_options)
        path_bytes = path.encode("utf-8") + b"\0"
        capacity = 4096
        error = lldb.SBError()
        scratch = transport.process.AllocateMemory(
            len(path_bytes) + capacity,
            lldb.ePermissionsReadable | lldb.ePermissionsWritable,
            error,
        )
        if error.Fail() or not scratch:
            raise AdapterError("memory_error", "hades2.error.commandConnectionUnavailable", diagnostic=str(error))
        if transport.process.WriteMemory(scratch, path_bytes, error) != len(path_bytes) or error.Fail():
            raise AdapterError("memory_error", "hades2.error.commandConnectionUnavailable", diagnostic=str(error))
        query = transport.native_runtime_installer
        if query is None:
            raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable")
        out = scratch + len(path_bytes)
        if mailbox is None:
            expression = (
                f"((int(*)(unsigned long,unsigned long,const char*,char*,unsigned long)){library.bootstrap})"
                f"({library.target_header_base},{query.installer},(const char*){scratch},(char*){out},{capacity})"
            )
        else:
            expression = (
                f"((int(*)(void*,unsigned long,const char*,unsigned long long,unsigned long long,"
                f"unsigned long,char*,unsigned long)){library.installer})"
                f"((void*){state},{library.target_header_base},(const char*){scratch},"
                f"{mailbox.generation_hi}ULL,{mailbox.generation_lo}ULL,"
                f"{query.installer},(char*){out},{capacity})"
            )
        options = expression_options(lldb, int(LUA_EXPRESSION_TIMEOUT_SECONDS * 1_000_000))
        result = thread.GetFrameAtIndex(0).EvaluateExpression(expression, options)
        if result.GetError().Fail():
            _raise_install_unreturned(result.GetError(), mailbox, transport)
        status = result.GetValueAsSigned()
        message = ""
        if status != INSTALL_SUCCESS:
            message = transport.process.ReadCStringFromMemory(out, capacity, error)
            if error.Fail():
                message = "Cannot read mailbox installation diagnostic"
        if mailbox is not None:
            _check_install_status(status, message, mailbox, transport)
            mailbox.installed_in_target()
        elif status == INSTALL_RESTART_REQUIRED:
            transport.tainted = True
            raise AdapterError("restart_required", "hades2.error.restartRequired", diagnostic=message)
        elif status == BOOTSTRAP_RENDEZVOUS_UNAVAILABLE:
            raise AdapterError(
                "rendezvous_unavailable", "hades2.error.commandConnectionUnavailable", diagnostic=message
            )
        elif status != INSTALL_SUCCESS:
            raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=message)
    finally:
        initial_stop_failed = getattr(transport, "_boundary_initial_stop_pending", False)
        transport._boundary_initial_stop_pending = False
        transport._boundary_cleanup_depth = cleanup_depth
        if breakpoint is not None and transport.target:
            transport.target.BreakpointDelete(breakpoint.GetID())
        if not initial_stop_failed and transport.process and transport.alive():
            try:
                transport.stop(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS, phase="mailbox.install_cleanup")
                transport.restore_focus()
                if scratch is not None:
                    transport.process.DeallocateMemory(scratch)
                if mailbox is not None:
                    transport.resume(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS)
            except BaseException:
                if mailbox is not None:
                    mailbox.poison()
                transport.tainted = True
                raise
