"""Load and install the universal x86_64/arm64 Hades I command mailbox."""

from dataclasses import dataclass
from pathlib import Path
import sys
import time

from core.adapter import AdapterError
from core.command_mailbox import (  # noqa: F401 - re-exported install status values
    INSTALL_FAILURE,
    INSTALL_RESTART_REQUIRED,
    INSTALL_SUCCESS,
    check_install_status,
)
from core.macho import (  # noqa: F401 - Mach-O constants re-exported for module tests
    CPU_TYPE_ARM64,
    CPU_TYPE_X86_64,
    FAT_MAGIC,
    LC_UUID,
    MH_DYLIB,
    MH_MAGIC_64,
    macho_slice_uuid,
)
from core.module_manifest import module_manifest_path
from debugger.expression import expression_options
from debugger.native_image import load_native_image
from .operation_budgets import (
    EXPRESSION_TIMEOUT_MICROSECONDS,
    PROCESS_CONTROL_TIMEOUT_SECONDS,
)

# Instruction boundary immediately after `subq $0x58, %rsp` in sgg::HadesApp::Update(float),
# outside the verified 16-byte entry prologue so the stack frame is established.
HADES_APP_UPDATE_RENDEZVOUS_OFFSET = 0x11


def slice_uuid(path, *, target_cputype=CPU_TYPE_X86_64):
    """Return the uppercase hex UUID (without dashes) of a Mach-O slice in a thin or Fat dylib."""
    return macho_slice_uuid(
        path,
        target_cputype=target_cputype,
        require_filetype=MH_DYLIB,
        dashed=False,
    )


def _check_install_status(status, message, mailbox, transport):
    check_install_status(
        status,
        message,
        mailbox,
        transport,
        restart_required_key='hades.error.restartRequired',
        refused_key='hades.error.unsupportedBuild',
    )


def _raise_install_unreturned(error, mailbox, transport, *, phase_bytes, phase_read_failed):
    mailbox.poison()
    transport.tainted = True
    if phase_read_failed or phase_bytes not in (b'\x00', b'\x02'):
        transport._unsafe_vm_pid = transport.pid
        raise AdapterError(
            'outcome_unknown',
            'hades.error.luaInterrupted',
            diagnostic='Mailbox installation interrupted inside Lua: ' + str(error),
        )
    raise AdapterError(
        'restart_required',
        'hades.error.restartRequired',
        diagnostic='Mailbox installation did not return: ' + str(error),
    )


@dataclass(frozen=True)
class CommandMailboxLibrary:
    path: Path
    target_header_base: int
    installer: int
    main_update: int
    bootstrap: int = 0
    start_rendezvous: int = 0


def command_mailbox_library_path() -> Path:
    """Locate the built mailbox in the module's native folder."""
    return module_manifest_path(__package__).parent / 'native' / 'libMGTHadesCommandMailbox.dylib'


def prepare_command_mailbox(transport, lldb):
    """Load the universal mailbox dylib into the verified stopped Hades x86_64 target."""
    path = command_mailbox_library_path().resolve(strict=True)
    try:
        image = load_native_image(
            transport.target,
            transport.process,
            lldb,
            path,
            game_uuid=transport.supported_build['uuid'],
            cputype=CPU_TYPE_X86_64,
            allow_fat=True,
            abi_symbol='MGTMailboxABI',
            exports=(
                'MGTCommandMailboxInstall',
                'MGTCommandMailboxBootstrap',
                'MGTCommandMailboxStartRendezvous',
            ),
        )
        update_entry = transport.addresses['_ZN3sgg8HadesApp6UpdateEf'] + HADES_APP_UPDATE_RENDEZVOUS_OFFSET
        return CommandMailboxLibrary(
            path,
            image.target_header_base,
            image.addresses['MGTCommandMailboxInstall'],
            update_entry,
            image.addresses['MGTCommandMailboxBootstrap'],
            image.addresses['MGTCommandMailboxStartRendezvous'],
        )
    except (OSError, ValueError, KeyError) as error:
        raise AdapterError(
            'incompatible',
            'hades.error.unsupportedBuild',
            diagnostic=str(error),
        ) from error


def install_command_mailbox(transport, lldb, mailbox, library):
    """Install the shared-memory slot and __DATA vtable hook at an idle main-thread boundary."""
    if getattr(transport, 'cleanup_pending', False):
        raise transport._quarantined_error()
    if getattr(transport, 'tainted', False):
        raise AdapterError('restart_required', 'hades.error.restartRequired')
    scratch = None
    transport._boundary_initial_stop_pending = False
    try:
        thread, state = transport._boundary(entry_address=library.main_update, touch_focus=False)
        path_bytes = str(mailbox.path).encode('utf-8') + b'\0'
        capacity = 4096
        error = lldb.SBError()
        scratch = transport.process.AllocateMemory(
            len(path_bytes) + 1 + capacity,
            lldb.ePermissionsReadable | lldb.ePermissionsWritable,
            error,
        )
        if error.Fail() or not scratch:
            raise AdapterError('memory_error', 'hades.error.debuggerCall', diagnostic=str(error))
        if transport.process.WriteMemory(scratch, path_bytes, error) != len(path_bytes) or error.Fail():
            raise AdapterError('memory_error', 'hades.error.debuggerCall', diagnostic=str(error))
        phase_addr = scratch + len(path_bytes)
        out_addr = phase_addr + 1
        if transport.process.WriteMemory(phase_addr, b'\x00', error) != 1 or error.Fail():
            raise AdapterError('memory_error', 'hades.error.debuggerCall', diagnostic=str(error))
        installer = library.installer
        expression = (
            f'((int(*)(void*,unsigned long,const char*,unsigned long long,unsigned long long,'
            f'volatile unsigned char*,char*,unsigned long)){installer})'
            f'((void*){state},{library.target_header_base},(const char*){scratch},'
            f'{mailbox.generation_hi}ULL,{mailbox.generation_lo}ULL,'
            f'(volatile unsigned char*){phase_addr},(char*){out_addr},{capacity})'
        )
        result = thread.GetFrameAtIndex(0).EvaluateExpression(
            expression,
            expression_options(lldb, EXPRESSION_TIMEOUT_MICROSECONDS),
        )
        if result.GetError().Fail():
            phase_error = lldb.SBError()
            observed_phase = transport.process.ReadMemory(phase_addr, 1, phase_error)
            _raise_install_unreturned(
                result.GetError(),
                mailbox,
                transport,
                phase_bytes=observed_phase,
                phase_read_failed=phase_error.Fail(),
            )
        status = result.GetValueAsSigned()
        message = ''
        if status != INSTALL_SUCCESS:
            message = transport.process.ReadCStringFromMemory(out_addr, capacity, error)
            if error.Fail():
                message = 'Cannot read mailbox installation diagnostic'
        _check_install_status(status, message, mailbox, transport)
        mailbox.installed_in_target()
    finally:
        primary_error = sys.exc_info()[1]
        initial_stop_failed = getattr(transport, '_boundary_initial_stop_pending', False)
        transport._boundary_initial_stop_pending = False
        if not initial_stop_failed and (getattr(transport, 'vm_interrupted', False) or transport.alive()):
            try:
                if getattr(transport, 'vm_interrupted', False):
                    transport._terminate_interrupted_process()
                else:
                    transport._stop(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
                    transport.target.DeleteAllBreakpoints()
                    transport._restore_focus()
                    if scratch is not None:
                        transport.process.DeallocateMemory(scratch)
                    transport._resume(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
            except Exception as error:
                mailbox.poison()
                transport.tainted = True
                detail = getattr(error, 'diagnostic', None) or str(error)
                if primary_error is not None:
                    original = getattr(primary_error, 'diagnostic', None) or str(primary_error)
                    detail = original + '; cleanup: ' + detail
                key = 'luaTerminationFailed' if getattr(transport, 'vm_interrupted', False) else 'outcomeUnknown'
                raise AdapterError('outcome_unknown', 'hades.error.' + key, diagnostic=detail) from error


def bootstrap_command_mailbox(transport, lldb, library, socket_path, *, resume_after=True):
    """Install the __DATA vtable hook and start the private AF_UNIX rendezvous."""
    if getattr(transport, 'cleanup_pending', False):
        raise transport._quarantined_error()
    if getattr(transport, 'tainted', False):
        raise AdapterError('restart_required', 'hades.error.restartRequired')
    if not library.bootstrap:
        raise AdapterError(
            'incompatible',
            'hades.error.unsupportedBuild',
            diagnostic='Native Hades mailbox library does not export bootstrap',
        )
    if not isinstance(socket_path, str) or not socket_path:
        raise ValueError('socket_path must be a non-empty string')
    path_bytes = socket_path.encode('utf-8') + b'\0'
    if len(path_bytes) > 256:
        raise ValueError('socket_path exceeds native bootstrap path budget')
    scratch = None
    transport._boundary_initial_stop_pending = False
    try:
        thread, _state = transport._boundary(
            entry_address=library.main_update,
            touch_focus=False,
            require_lua=False,
        )
        capacity = 4096
        error = lldb.SBError()
        scratch = transport.process.AllocateMemory(
            len(path_bytes) + capacity,
            lldb.ePermissionsReadable | lldb.ePermissionsWritable,
            error,
        )
        if error.Fail() or not scratch:
            raise AdapterError('memory_error', 'hades.error.debuggerCall', diagnostic=str(error))
        if transport.process.WriteMemory(scratch, path_bytes, error) != len(path_bytes) or error.Fail():
            raise AdapterError('memory_error', 'hades.error.debuggerCall', diagnostic=str(error))
        out_addr = scratch + len(path_bytes)
        bootstrap = library.bootstrap
        expression = (
            f'((int(*)(unsigned long,const char*,char*,unsigned long)){bootstrap})'
            f'({library.target_header_base},(const char*){scratch},(char*){out_addr},{capacity})'
        )
        result = thread.GetFrameAtIndex(0).EvaluateExpression(
            expression,
            expression_options(lldb, EXPRESSION_TIMEOUT_MICROSECONDS),
        )
        if result.GetError().Fail():
            transport.tainted = True
            raise AdapterError(
                'restart_required',
                'hades.error.restartRequired',
                diagnostic='Mailbox bootstrap did not return: ' + str(result.GetError()),
            )
        status = result.GetValueAsSigned()
        if status != INSTALL_SUCCESS:
            message = transport.process.ReadCStringFromMemory(out_addr, capacity, error)
            if error.Fail():
                message = 'Cannot read mailbox bootstrap diagnostic'
            if status == INSTALL_RESTART_REQUIRED:
                transport.tainted = True
                raise AdapterError('restart_required', 'hades.error.restartRequired', diagnostic=message)
            raise AdapterError('incompatible', 'hades.error.unsupportedBuild', diagnostic=message)
    finally:
        primary_error = sys.exc_info()[1]
        initial_stop_failed = getattr(transport, '_boundary_initial_stop_pending', False)
        transport._boundary_initial_stop_pending = False
        if not initial_stop_failed and (getattr(transport, 'vm_interrupted', False) or transport.alive()):
            try:
                if getattr(transport, 'vm_interrupted', False):
                    transport._terminate_interrupted_process()
                else:
                    transport._stop(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
                    transport.target.DeleteAllBreakpoints()
                    transport._restore_focus()
                    if scratch is not None:
                        transport.process.DeallocateMemory(scratch)
                    if resume_after:
                        transport._resume(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
            except Exception as error:
                transport.tainted = True
                detail = getattr(error, 'diagnostic', None) or str(error)
                if primary_error is not None:
                    original = getattr(primary_error, 'diagnostic', None) or str(primary_error)
                    detail = original + '; cleanup: ' + detail
                key = 'luaTerminationFailed' if getattr(transport, 'vm_interrupted', False) else 'outcomeUnknown'
                raise AdapterError('outcome_unknown', 'hades.error.' + key, diagnostic=detail) from error
