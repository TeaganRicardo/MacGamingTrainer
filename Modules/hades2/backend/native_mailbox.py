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
    bootstrap: int = 0
    start_rendezvous: int = 0


_APP_UPDATE_RVA = 0x320428
_APP_UPDATE_TRAMPOLINE_OFFSET = 16


def prepare_command_mailbox(transport, lldb):
    path = MODULE_NATIVE_DIR / "libMGTCommandMailbox.dylib"
    try:
        library = load_native_library(
            transport,
            lldb,
            path,
            abi_symbol="MGTMailboxABI",
            abi_version=2,
            exports=(
                "MGTCommandMailboxInstall",
                "MGTCommandMailboxBootstrap",
                "MGTCommandMailboxStartRendezvous",
            ),
        )
        # This entry runs before the game's focus/paused-world checks. The
        # native installer verifies its exact original (or already-owned) bytes.
        # Do not put its original prefix in the ordinary symbol manifest: the
        # process-lifetime hook is legitimately present on a later attachment.
        main_update_entry = None
        if getattr(transport, "runtime_uuid", None) is not None and getattr(transport, "runtime_uuid", None) == getattr(
            transport, "known_uuid", None
        ):
            main_update_entry = library.target_header_base + _APP_UPDATE_RVA
        if main_update_entry is None:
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
            main_update_entry = addresses.pop()
        # Rendezvous immediately after the four displaced instructions, where
        # the native trampoline resumes. The debugger lease must retain its
        # stop-reason identity through expression unwind, without overlapping
        # the bytes installed by the process-lifetime hook.
        return CommandMailboxLibrary(
            library.path,
            library.target_header_base,
            library.addresses["MGTCommandMailboxInstall"],
            main_update_entry + _APP_UPDATE_TRAMPOLINE_OFFSET,
            library.addresses["MGTCommandMailboxBootstrap"],
            library.addresses["MGTCommandMailboxStartRendezvous"],
        )
    except (OSError, ValueError) as error:
        raise AdapterError(
            "incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=str(error)
        ) from error


def install_command_mailbox(transport, lldb, mailbox, library):
    """No resident command is submitted until this installation has completed."""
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
        thread, state, breakpoint = transport.boundary(entry_address=library.main_update)
        path = str(mailbox.path).encode("utf-8") + b"\0"
        capacity = 4096
        error = lldb.SBError()
        scratch = transport.process.AllocateMemory(
            len(path) + capacity,
            lldb.ePermissionsReadable | lldb.ePermissionsWritable,
            error,
        )
        if error.Fail() or not scratch:
            raise AdapterError("memory_error", "hades2.error.commandConnectionUnavailable", diagnostic=str(error))
        if transport.process.WriteMemory(scratch, path, error) != len(path) or error.Fail():
            raise AdapterError("memory_error", "hades2.error.commandConnectionUnavailable", diagnostic=str(error))
        query = transport.native_runtime_installer
        if query is None:
            raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable")
        out = scratch + len(path)
        installer = library.installer
        expression = (
            f"((int(*)(void*,unsigned long,const char*,unsigned long long,unsigned long long,"
            f"unsigned long,char*,unsigned long)){installer})"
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
        _check_install_status(status, message, mailbox, transport)
        mailbox.installed_in_target()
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
                transport.resume(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS)
            except BaseException:
                mailbox.poison()
                transport.tainted = True
                raise


def bootstrap_command_mailbox(transport, lldb, library, socket_path, *, resume_after=True):
    """Install the process-lifetime hook and start the private AF_UNIX rendezvous."""
    if getattr(transport, "cleanup_pending", False):
        raise transport._quarantined_error()
    if getattr(transport, "tainted", False):
        raise AdapterError("restart_required", "hades2.error.restartRequired")
    if not library.bootstrap:
        raise AdapterError(
            "incompatible",
            "hades2.error.commandConnectionUnavailable",
            diagnostic="Native mailbox library does not export bootstrap",
        )
    if not isinstance(socket_path, str) or not socket_path:
        raise ValueError("socket_path must be a non-empty string")
    path = socket_path.encode("utf-8") + b"\0"
    if len(path) > 256:
        raise ValueError("socket_path exceeds native bootstrap path budget")
    scratch = None
    breakpoint = None
    transport._boundary_initial_stop_pending = False
    cleanup_depth = getattr(transport, "_boundary_cleanup_depth", 0)
    transport._boundary_cleanup_depth = cleanup_depth + 1
    try:
        thread, _state, breakpoint = transport.boundary(
            entry_address=library.main_update,
            require_lua=False,
        )
        capacity = 4096
        error = lldb.SBError()
        scratch = transport.process.AllocateMemory(
            len(path) + capacity,
            lldb.ePermissionsReadable | lldb.ePermissionsWritable,
            error,
        )
        if error.Fail() or not scratch:
            raise AdapterError("memory_error", "hades2.error.commandConnectionUnavailable", diagnostic=str(error))
        if transport.process.WriteMemory(scratch, path, error) != len(path) or error.Fail():
            raise AdapterError("memory_error", "hades2.error.commandConnectionUnavailable", diagnostic=str(error))
        query = transport.native_runtime_installer
        if query is None:
            raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable")
        out = scratch + len(path)
        bootstrap = library.bootstrap
        expression = (
            f"((int(*)(unsigned long,unsigned long,const char*,char*,unsigned long)){bootstrap})"
            f"({library.target_header_base},{query.installer},(const char*){scratch},(char*){out},{capacity})"
        )
        options = expression_options(lldb, int(LUA_EXPRESSION_TIMEOUT_SECONDS * 1_000_000))
        result = thread.GetFrameAtIndex(0).EvaluateExpression(expression, options)
        if result.GetError().Fail():
            transport.tainted = True
            raise AdapterError(
                "restart_required",
                "hades2.error.restartRequired",
                diagnostic="Mailbox bootstrap did not return: " + str(result.GetError()),
            )
        status = result.GetValueAsSigned()
        if status != INSTALL_SUCCESS:
            message = transport.process.ReadCStringFromMemory(out, capacity, error)
            if error.Fail():
                message = "Cannot read mailbox bootstrap diagnostic"
            if status == INSTALL_RESTART_REQUIRED:
                transport.tainted = True
                raise AdapterError("restart_required", "hades2.error.restartRequired", diagnostic=message)
            raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=message)
    finally:
        initial_stop_failed = getattr(transport, "_boundary_initial_stop_pending", False)
        transport._boundary_initial_stop_pending = False
        transport._boundary_cleanup_depth = cleanup_depth
        if breakpoint is not None and transport.target:
            transport.target.BreakpointDelete(breakpoint.GetID())
        if not initial_stop_failed and transport.process and transport.alive():
            try:
                transport.stop(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS, phase="mailbox.bootstrap_cleanup")
                transport.restore_focus()
                if scratch is not None:
                    transport.process.DeallocateMemory(scratch)
                if resume_after:
                    transport.resume(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS)
            except BaseException:
                transport.tainted = True
                raise
