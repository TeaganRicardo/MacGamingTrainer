"""Exact-build x86_64 Hades Lua calls via shared-memory mailbox or LLDB fallback."""

import json
import os
from pathlib import Path
import signal
import sys
import time

from core.adapter import AdapterError
from debugger.lldb_python import bundled_lldb_packages
from . import config
from .debugger_toolchain import import_hades_lldb
from .lldb_diagnostics import emit_boundary
from .mailbox import DEFAULT_TRANSPORT_MODE, HadesCommandMailbox, KNOWN_LUA_REFUSAL_KEYS, LUA_SOURCE_LIMIT_BYTES
from .native_mailbox import bootstrap_command_mailbox, install_command_mailbox, prepare_command_mailbox
from .operation_budgets import (
    EXPRESSION_TIMEOUT_MICROSECONDS,
    LLDB_MODULE_PATH_TIMEOUT_SECONDS,
    PROCESS_CONTROL_TIMEOUT_SECONDS,
)

lldb = import_hades_lldb(LLDB_MODULE_PATH_TIMEOUT_SECONDS)


def failure(code, key, detail=None):
    return AdapterError(code, 'hades.error.' + key, diagnostic=detail)


class HadesLuaTransport:
    def __init__(self):
        self.mailbox_mode = os.environ.get('MGT_HADES_TRANSPORT', DEFAULT_TRANSPORT_MODE)
        if self.mailbox_mode not in ('mailbox', 'lldb'):
            raise ValueError('MGT_HADES_TRANSPORT must be mailbox or lldb')
        self.manifest = json.loads((Path(__file__).parents[1] / 'runtime/symbols.json').read_text())
        self.supported_build = dict(config.SUPPORTED_BUILD)
        lldb.SBDebugger.Initialize()
        self.debugger = lldb.SBDebugger.Create()
        self.debugger.SetAsync(True)
        settings = (
            ('symbols.enable-external-lookup', 'false'),
            ('target.preload-symbols', 'false'),
            # Rosetta's shared-cache fallback needs fewer remote reads with 4 KiB lines.
            ('target.process.memory-cache-line-size', '4096'),
            ('target.load-script-from-symbol-file', 'false'),
            ('symbols.load-on-demand', 'true'),
        )
        if bundled_lldb_packages() is not None:
            settings += (('script-lang', 'none'),)
        for setting, value in settings:
            result = lldb.SBCommandReturnObject()
            self.debugger.GetCommandInterpreter().HandleCommand('settings set ' + setting + ' ' + value, result)
            if not result.Succeeded():
                raise failure('debugger_configuration', 'debuggerStart', result.GetError())
        self.listener = self.debugger.GetListener()
        self.target = None
        self.process = None
        self.pid = None
        self.addresses = {}
        self.focus_original = None
        self._mailbox = None
        self.native_mailbox_library = None
        self.last_mailbox_profile = {}
        self._real_attached_pid = None
        self._tainted_pid = None
        self._unsafe_vm_pid = None
        self.tainted = False
        self._cleanup_pending = False
        self._cleanup_failure = None

    @property
    def tainted(self):
        mailbox = getattr(self, '_mailbox', None)
        return self._tainted_pid is not None or (mailbox is not None and mailbox.tainted)

    @tainted.setter
    def tainted(self, value):
        self._tainted_pid = self.pid if value else None
        mailbox = getattr(self, '_mailbox', None)
        if value and mailbox is not None:
            mailbox.poison()

    @property
    def vm_interrupted(self):
        return self.pid is not None and self._unsafe_vm_pid == self.pid

    @property
    def pending_acknowledgement_sequence(self):
        mailbox = getattr(self, '_mailbox', None)
        if mailbox is None:
            return None
        return getattr(mailbox, '_pending_sequence', None)

    @property
    def has_pending_acknowledgement(self):
        return self.pending_acknowledgement_sequence is not None

    def _drain(self):
        event = lldb.SBEvent()
        while self.listener.GetNextEvent(event):
            pass

    def _wait_for_process_event(self, remaining):
        # LLDB exposes whole-second timeouts. Do not exceed the deadline
        # during its final fractional second.
        wait = getattr(getattr(self, 'listener', None), 'WaitForEvent', None)
        if wait is not None and remaining >= 1:
            wait(1, lldb.SBEvent())
        else:
            time.sleep(min(0.001, remaining))

    def alive(self):
        self._drain()
        return self.process is not None and self.process.GetState() not in (
            lldb.eStateExited,
            lldb.eStateDetached,
            lldb.eStateInvalid,
        )

    def attach(self, pid, executable, *, resume_process=True):
        if self.cleanup_pending:
            self.detach()
        if self.tainted and self._tainted_pid == pid:
            raise failure('restart_required', 'restartRequired')
        if self.alive() and self.pid == pid:
            return
        self.detach()
        self.target = self.debugger.CreateTarget('')
        error = lldb.SBError()
        started = time.monotonic()
        self.process = self.target.AttachToProcessWithID(self.listener, pid, error)
        attach_ms = (time.monotonic() - started) * 1000
        failed = error.Fail()
        print(
            f'HadesConnectTiming phase=debugger_attach pid={pid} elapsed_ms={attach_ms:.3f} '
            f'outcome={"failed" if failed else "attached"}',
            file=sys.stderr,
            flush=True,
        )
        if failed:
            self.process = None
            raise failure('attach_denied', 'attachDenied', str(error))
        self.pid = pid
        self._real_attached_pid = pid
        try:
            image = self.target.GetModuleAtIndex(0)
            image_path = Path(str(image.GetFileSpec())).resolve()
            if (
                image.GetUUIDString() != self.supported_build['uuid']
                or not self.target.GetTriple().startswith(self.supported_build['architecture'] + '-')
                or image_path != Path(executable).resolve()
            ):
                raise failure('incompatible', 'unsupportedBuild')
            base = image.GetObjectFileHeaderAddress().GetLoadAddress(self.target)
            if base == lldb.LLDB_INVALID_ADDRESS:
                raise failure('incompatible', 'unsupportedBuild')
            for name, spec in self.manifest['symbols'].items():
                address = base + spec['rva']
                if 'prefix' in spec:
                    expected = bytes.fromhex(spec['prefix'])
                    observed = self.process.ReadMemory(address, len(expected), error)
                    if error.Fail() or observed != expected:
                        raise failure('incompatible', 'unsupportedBuild', 'Function prefix mismatch: ' + name)
                self.addresses[name] = address
            self.native_mailbox_library = (
                prepare_command_mailbox(self, lldb) if getattr(self, 'mailbox_mode', 'lldb') == 'mailbox' else None
            )
            self.tainted = False
            if resume_process:
                self._resume(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
        except Exception as exc:
            self._rollback_failed_attach(exc)

    def bootstrap_mailbox(self, pid, executable, socket_path):
        self.attach(pid, executable, resume_process=False)
        try:
            library = getattr(self, 'native_mailbox_library', None)
            if library is None:
                raise failure('incompatible', 'unsupportedBuild', 'Native Hades mailbox library is unavailable')
            bootstrap_command_mailbox(self, lldb, library, socket_path)
        except Exception as exc:
            try:
                self._rollback_failed_attach(exc)
            except Exception as report:
                if self.cleanup_pending:
                    raise failure('outcome_unknown', 'outcomeUnknown', str(report)) from report
                raise
        try:
            self.detach()
        except Exception as exc:
            raise failure('outcome_unknown', 'outcomeUnknown', str(exc)) from exc

    def _stop_or_release_late_stop(self, deadline):
        try:
            self._stop(deadline)
        except Exception as exc:
            # Stop() may physically pause the process just as its observation
            # deadline expires. Release that known pre-mutation stop rather
            # than stranding Hades frozen.
            if getattr(exc, 'code', None) != 'not_connected' and self.alive():
                try:
                    self._drain()
                    if self.process.GetState() == lldb.eStateStopped:
                        self._resume(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
                except Exception as release_exc:
                    if getattr(release_exc, 'code', None) == 'not_connected':
                        raise release_exc from exc
                    self.tainted = True
                    detail = getattr(release_exc, 'diagnostic', None) or str(release_exc)
                    original = getattr(exc, 'diagnostic', None) or str(exc)
                    merged = f'{original}; resume: {detail}' if original else detail
                    raise failure('outcome_unknown', 'outcomeUnknown', merged) from release_exc
            raise

    def stop(self, deadline):
        """Expose the transport's existing bounded stop to Core-owned helpers."""
        self._stop_or_release_late_stop(deadline)

    def _stop(self, deadline):
        if not self.alive():
            raise failure('not_connected', 'notConnected')
        self._drain()
        if self.process.GetState() == lldb.eStateStopped:
            return
        if time.monotonic() >= deadline:
            raise failure('stop_timeout', 'stopTimeout')
        # SBProcess.Stop requests and acknowledges the LLDB-owned stop as one
        # operation. SendAsyncInterrupt can lose the stop notification under
        # Rosetta debugserver after several otherwise successful boundaries.
        # Validate both the API result and the observed process state.
        error = self.process.Stop()
        if error.Fail():
            self._drain()
            if not self.alive():
                raise failure('not_connected', 'notConnected')
            if self.process.GetState() == lldb.eStateStopped:
                return
            raise failure('stop_failed', 'stopTimeout', str(error))
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0.0:
                break
            self._drain()
            if self.process.GetState() == lldb.eStateStopped:
                return
            if not self.alive():
                raise failure('not_connected', 'notConnected')
            self._wait_for_process_event(remaining)
        self._drain()
        if not self.alive():
            raise failure('not_connected', 'notConnected')
        if self.process.GetState() == lldb.eStateStopped:
            return
        raise failure('stop_timeout', 'stopTimeout')

    def _resume(self, deadline, *, breakpoint_expected=False):
        if self.vm_interrupted:
            raise failure('restart_required', 'luaTerminationFailed')
        self._drain()
        if self.process.GetState() == lldb.eStateRunning:
            return
        previous_stop = self.process.GetStopID()
        error = self.process.Continue()
        if error.Fail():
            raise failure('resume_failed', 'resumeFailed', str(error))
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0.0:
                break
            self._drain()
            state = self.process.GetState()
            if state == lldb.eStateRunning:
                return
            if breakpoint_expected and state == lldb.eStateStopped and self.process.GetStopID() > previous_stop:
                return
            if not self.alive():
                raise failure('not_connected', 'notConnected')
            self._wait_for_process_event(remaining)
        raise failure('resume_timeout', 'resumeFailed')

    def resume(self, deadline):
        """Expose the transport's existing bounded resume to Core-owned helpers."""
        self._resume(deadline)

    def read_memory(self, address, size):
        """Read an exact byte count from the stopped target process."""
        if self.process is None:
            raise failure('not_connected', 'notConnected')
        error = lldb.SBError()
        data = self.process.ReadMemory(address, size, error)
        if error.Fail() or data is None or len(data) != size:
            detail = str(error) if error.Fail() else f'short read ({len(data or b"")}/{size} bytes)'
            raise failure('memory_error', 'debuggerCall', detail)
        return bytes(data)

    def read_pointer(self, address):
        """Read a pointer-sized value from the stopped target process."""
        if self.process is None:
            raise failure('not_connected', 'notConnected')
        error = lldb.SBError()
        pointer = self.process.ReadPointerFromMemory(address, error)
        if error.Fail():
            raise failure('memory_error', 'debuggerCall', str(error))
        return int(pointer)

    def write_memory(self, address, data):
        """Write an exact byte sequence to the stopped target process."""
        if self.process is None:
            raise failure('not_connected', 'notConnected')
        error = lldb.SBError()
        written = self.process.WriteMemory(address, data, error)
        if error.Fail() or written != len(data):
            detail = str(error) if error.Fail() else f'short write ({written}/{len(data)} bytes)'
            raise failure('memory_error', 'debuggerCall', detail)

    def _restore_focus(self):
        if self.focus_original is None:
            return
        address = self.addresses['_ZN3sgg13ConfigOptions20RequireFocusToUpdateE']
        error = lldb.SBError()
        count = self.process.WriteMemory(address, self.focus_original, error)
        actual = self.process.ReadMemory(address, 1, error)
        if count != 1 or error.Fail() or actual != self.focus_original:
            raise failure('restore_failed', 'restoreFailed', str(error))
        self.focus_original = None

    def _boundary(self, *, entry_address=None, touch_focus=True, require_lua=True):
        if self.cleanup_pending:
            raise self._quarantined_error()
        # The initial stop precedes target breakpoint, focus mutation, or
        # Lua execution. Keep its failure distinct from uncertain cleanup, and
        # give the post-stop breakpoint wait its own 3s budget under Rosetta.
        self._boundary_initial_stop_pending = True
        self._stop_or_release_late_stop(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
        self._boundary_initial_stop_pending = False
        self._restore_focus()
        error = lldb.SBError()
        if touch_focus:
            focus = self.addresses['_ZN3sgg13ConfigOptions20RequireFocusToUpdateE']
            self.focus_original = self.process.ReadMemory(focus, 1, error)
            if error.Fail() or self.focus_original not in (b'\x00', b'\x01'):
                self.focus_original = None
                raise failure('incompatible', 'unsupportedBuild')
            if self.process.WriteMemory(focus, b'\x00', error) != 1 or error.Fail():
                raise failure('memory_error', 'debuggerCall', str(error))
        breakpoint = self.target.BreakpointCreateByAddress(
            entry_address if entry_address is not None else self.addresses['_ZN3sgg3App6UpdateEf']
        )
        self._diagnostic_boundary_breakpoint = breakpoint
        deadline = time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS
        self._resume(deadline, breakpoint_expected=True)
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0.0:
                break
            self._drain()
            if not self.alive():
                raise failure('not_connected', 'notConnected')
            if self.process.GetState() != lldb.eStateStopped:
                self._wait_for_process_event(remaining)
                continue
            matches = [
                thread
                for thread in self.process
                if thread.GetStopReason() == lldb.eStopReasonBreakpoint
                and thread.GetStopReasonDataAtIndex(0) == breakpoint.GetID()
            ]
            if not matches:
                none_reason = getattr(lldb, 'eStopReasonNone', 0)
                reasons = [
                    f"{thread.GetName() or 'unnamed'}#{thread.GetThreadID()}:reason={thread.GetStopReason()}"
                    for thread in self.process
                    if thread.GetStopReason() != none_reason
                ]
                raise failure('unexpected_stop', 'unexpectedStop', ', '.join(reasons) if reasons else None)
            thread = matches[0]
            if require_lua:
                state = self.process.ReadPointerFromMemory(
                    self.addresses['_ZN3sgg13ScriptManager13LUA_INTERFACEE'],
                    error,
                )
                lua_ready = bool(state and error.Success())
            else:
                state = None
                lua_ready = True
            if thread.GetName() == 'MainThread' and lua_ready:
                breakpoint.SetEnabled(False)
                return thread, state
            self._resume(deadline, breakpoint_expected=True)
        raise failure('runtime_not_ready', 'runtimeNotReady')

    def execute(self, source, *, mutating=False):
        if self.cleanup_pending:
            raise self._quarantined_error()
        if getattr(self, 'mailbox_mode', 'lldb') == 'mailbox':
            return self._execute_mailbox(source, mutating=mutating)
        return self._execute_lldb(source, mutating=mutating)

    def acknowledge_result(self):
        mailbox = getattr(self, '_mailbox', None)
        if mailbox is not None:
            try:
                mailbox.acknowledge()
            except BaseException:
                self.tainted = True
                raise

    def _execute_mailbox(self, source, *, mutating=False):
        if self.tainted:
            raise failure('restart_required', 'restartRequired')
        if not self.alive():
            raise failure('not_connected', 'notConnected')
        payload = source.encode('utf-8')
        if len(payload) > LUA_SOURCE_LIMIT_BYTES:
            raise ValueError('Hades Lua request exceeds 1 MiB')
        self.last_mailbox_profile = {}
        if getattr(self, '_mailbox', None) is None:
            library = getattr(self, 'native_mailbox_library', None)
            if library is None:
                raise failure('incompatible', 'unsupportedBuild', 'Native Hades mailbox library is unavailable')
            try:
                mailbox = HadesCommandMailbox(library.path, self.pid, alive=self.alive)
            except (OSError, ValueError) as error:
                raise failure('incompatible', 'unsupportedBuild', str(error)) from error
            self._mailbox = mailbox
            try:
                install_command_mailbox(self, lldb, mailbox, library)
            except BaseException:
                try:
                    mailbox.close()
                except Exception:
                    pass
                self._mailbox = None
                if mailbox.tainted:
                    self.tainted = True
                raise
        try:
            text = self._mailbox.execute(source, mutating=mutating)
        except AdapterError as error:
            if self._mailbox.tainted:
                self.tainted = True
            if error.code == 'resident_generation_missing':
                self._mailbox.close()
                self._mailbox = None
            raise
        finally:
            if getattr(self, '_mailbox', None) is not None:
                self.last_mailbox_profile = dict(self._mailbox.last_profile)
        try:
            parsed = json.loads(text)
        except (ValueError, TypeError) as error:
            self._mailbox.poison()
            self.tainted = True
            raise failure('outcome_unknown', 'outcomeUnknown', f'Invalid mailbox JSON receipt: {error}') from error
        if not isinstance(parsed, dict):
            self._mailbox.poison()
            self.tainted = True
            raise failure(
                'outcome_unknown',
                'outcomeUnknown',
                f'Mailbox JSON receipt must be an object, got {type(parsed).__name__}',
            )
        return parsed

    def _execute_lldb(self, source, *, mutating=False):
        if self.cleanup_pending:
            raise self._quarantined_error()
        if self.tainted:
            raise failure('restart_required', 'restartRequired')
        payload = source.encode('utf-8')
        if len(payload) > LUA_SOURCE_LIMIT_BYTES:
            raise ValueError('Hades Lua request exceeds 1 MiB')
        scratch = None
        started = time.monotonic()
        thread = None
        expression_elapsed = None
        expression_error = None
        confirmed_phase, phase_observation = None, 'not_attempted'
        self._diagnostic_boundary_breakpoint = None
        self._boundary_initial_stop_pending = False
        try:
            thread, state = self._boundary()
            error = lldb.SBError()
            capacity = 262144
            scratch = self.process.AllocateMemory(
                len(payload) + 1 + capacity + 1, lldb.ePermissionsReadable | lldb.ePermissionsWritable, error
            )
            if error.Fail() or not scratch:
                raise failure('memory_error', 'debuggerCall', str(error))
            if self.process.WriteMemory(scratch, payload + b'\0', error) != len(payload) + 1 or error.Fail():
                raise failure('memory_error', 'debuggerCall', str(error))
            output = scratch + len(payload) + 1
            phase = output + capacity
            if self.process.WriteMemory(phase, b'\x00', error) != 1 or error.Fail():
                raise failure('memory_error', 'debuggerCall', str(error))
            addresses = self.addresses
            expression = f'''({{
              void *L=(void*){state}; char *o=(char*){output};
              volatile unsigned char *phase=(volatile unsigned char*){phase}; *phase=1; o[0]=0;
              int top=((int(*)(void*)){addresses['lua_gettop']})(L);
              int rc=((int(*)(void*,const char*,unsigned long,const char*,const char*)){addresses['luaL_loadbufferx']})(L,(const char*){scratch},{len(payload)},"MacGamingTrainer.Hades",(const char*)0);
              if(rc==0) rc=((int(*)(void*,int,int,int,int,void*)){addresses['lua_pcallk']})(L,0,1,0,0,(void*)0);
              unsigned long n=0;
              const char *s=((const char*(*)(void*,int,unsigned long*)){addresses['lua_tolstring']})(L,-1,&n);
              if(n>={capacity}){{n={capacity}-1;rc=100;}}
              if(s){{for(unsigned long i=0;i<n;++i)o[i]=s[i];}} else {{n=0;rc=101;}}
              o[n]=0;
              ((void(*)(void*,int)){addresses['lua_settop']})(L,top);
              *phase=2;
              rc;
            }})'''
            options = lldb.SBExpressionOptions()
            options.SetLanguage(lldb.eLanguageTypeC_plus_plus)
            options.SetTimeoutInMicroSeconds(EXPRESSION_TIMEOUT_MICROSECONDS)
            options.SetIgnoreBreakpoints(True)
            options.SetUnwindOnError(True)
            options.SetStopOthers(True)
            options.SetTryAllThreads(False)
            expression_started = time.monotonic()
            phase_observation = 'unconfirmed'
            try:
                result = thread.GetFrameAtIndex(0).EvaluateExpression(expression, options)
            finally:
                expression_elapsed = time.monotonic() - expression_started
            if result.GetError().Fail():
                self.tainted = True
                expression_error = str(result.GetError())
                # LLDB restores the native stack, not Lua's CallInfo/errorJmp
                # bookkeeping. Running this VM again can corrupt native saves.
                observed_phase = self.process.ReadMemory(phase, 1, error)
                confirmed_phase = (
                    observed_phase[0] if not error.Fail() and observed_phase in (b'\x00', b'\x01', b'\x02') else None
                )
                phase_observation = 'unreadable' if error.Fail() else 'memory'
                if error.Fail() or observed_phase not in (b'\x00', b'\x02'):
                    self._unsafe_vm_pid = self.pid
                key = 'luaInterrupted' if self.vm_interrupted else 'outcomeUnknown'
                raise failure('outcome_unknown', key, expression_error)
            confirmed_phase, phase_observation = 2, 'expression_return'
            text = self.process.ReadCStringFromMemory(output, capacity, error)
            if error.Fail():
                self.tainted = True
                raise failure('outcome_unknown', 'outcomeUnknown', str(error))
            if result.GetValueAsSigned() != 0:
                if 'hades.error.restartRequired' in text:
                    raise failure('restart_required', 'restartRequired', text)
                if 'hades.error.outcomeUnknown' in text:
                    self.tainted = True
                    raise failure('outcome_unknown', 'outcomeUnknown', text)
                for key in KNOWN_LUA_REFUSAL_KEYS:
                    if 'hades.error.' + key in text:
                        raise failure('runtime_not_ready', key, text)
                if mutating:
                    self.tainted = True
                    raise failure('outcome_unknown', 'outcomeUnknown', text)
                raise failure('lua_error', 'debuggerCall', text)
            try:
                parsed = json.loads(text)
            except (ValueError, TypeError) as error:
                self.tainted = True
                raise failure('outcome_unknown', 'outcomeUnknown', f'Invalid LLDB JSON receipt: {error}') from error
            if not isinstance(parsed, dict):
                self.tainted = True
                raise failure(
                    'outcome_unknown',
                    'outcomeUnknown',
                    f'LLDB JSON receipt must be an object, got {type(parsed).__name__}',
                )
            return parsed
        finally:
            primary_error = sys.exc_info()[1]
            emit_boundary(
                self,
                thread=thread,
                mutating=mutating,
                elapsed=time.monotonic() - started,
                expression_elapsed=expression_elapsed,
                timeout_microseconds=EXPRESSION_TIMEOUT_MICROSECONDS,
                phase=confirmed_phase,
                phase_observation=phase_observation,
                error=primary_error,
                breakpoint_reason=getattr(lldb, 'eStopReasonBreakpoint', None),
                expression_error=expression_error,
            )
            if not self._boundary_initial_stop_pending and (self.vm_interrupted or self.alive()):
                try:
                    if self.vm_interrupted:
                        self._terminate_interrupted_process()
                    else:
                        self._stop(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
                        self.target.DeleteAllBreakpoints()
                        self._restore_focus()
                        if scratch is not None:
                            self.process.DeallocateMemory(scratch)
                        self._resume(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
                except Exception as error:
                    self.tainted = True
                    detail = getattr(error, 'diagnostic', None) or str(error)
                    if primary_error is not None:
                        original = getattr(primary_error, 'diagnostic', None) or str(primary_error)
                        detail = original + '; cleanup: ' + detail
                    key = 'luaTerminationFailed' if self.vm_interrupted else 'outcomeUnknown'
                    raise failure('outcome_unknown', key, detail) from error

    def _terminate_interrupted_process(self):
        try:
            if self.process.GetState() == lldb.eStateExited:
                return
            error = self.process.Kill()
            if error.Fail():
                raise failure('outcome_unknown', 'luaTerminationFailed', str(error))
            deadline = time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS
            while time.monotonic() < deadline:
                self._drain()
                if self.process.GetState() == lldb.eStateExited:
                    return
                time.sleep(0.005)
            raise failure('outcome_unknown', 'luaTerminationFailed', 'Kill returned without an observed process exit')
        except Exception as error:
            detail = self._record_cleanup_failure('terminate_interrupted_process', error)
            raise failure('outcome_unknown', 'luaTerminationFailed', detail) from error

    @property
    def cleanup_pending(self):
        return bool(getattr(self, '_cleanup_pending', False))

    @property
    def cleanup_failure(self):
        return getattr(self, '_cleanup_failure', None)

    def _quarantined_error(self):
        failure_info = self.cleanup_failure
        if failure_info:
            stage, detail = failure_info
            note = f'rollback {stage} failed (pid={self.pid} still attached): {detail}'
        else:
            note = f'pid={self.pid} cleanup pending'
        if self.vm_interrupted:
            return failure('outcome_unknown', 'luaTerminationFailed', note)
        return failure('detach_failed', 'detachFailed', note)

    def _clear_cleanup_state(self):
        self._cleanup_pending = False
        self._cleanup_failure = None

    def _record_cleanup_failure(self, stage, error):
        detail = getattr(error, 'diagnostic', None) or str(error)
        self._cleanup_pending = True
        self._cleanup_failure = (stage, detail)
        return detail

    def _clear_attachment(self):
        self.process = None
        self.pid = None
        self._unsafe_vm_pid = None
        self.addresses = {}
        self.focus_original = None
        self.native_mailbox_library = None
        self._real_attached_pid = None
        self._clear_cleanup_state()

    def _rollback_failed_attach(self, error):
        """Release a failed attach without masking primary failure or dropping ownership."""
        try:
            self.detach()
        except Exception as cleanup_error:
            stage, detail = self.cleanup_failure or (
                'detach',
                getattr(cleanup_error, 'diagnostic', None) or str(cleanup_error),
            )
            state_note = f'pid={self.pid} still attached' if self.process is not None else 'cleanup incomplete'
            note = f'rollback {stage} failed ({state_note}): {detail}'
            if hasattr(error, 'diagnostic'):
                error.diagnostic = f'{error.diagnostic}; {note}' if error.diagnostic else note
            raise error from cleanup_error
        raise error

    def detach(self):
        mailbox = getattr(self, '_mailbox', None)
        if mailbox is not None:
            try:
                mailbox.close()
            except Exception as exc:
                self._record_cleanup_failure('mailbox_close', exc)
                raise
            self._mailbox = None
        detached_real_pid = None
        if self.vm_interrupted:
            self._terminate_interrupted_process()
        elif self.alive():
            stage = 'stop'
            try:
                self._stop(time.monotonic() + PROCESS_CONTROL_TIMEOUT_SECONDS)
                stage = 'restore_focus'
                self._restore_focus()
                stage = 'delete_breakpoints'
                self.target.DeleteAllBreakpoints()
                stage = 'lldb_detach'
                target_pid = self.pid
                error = self.process.Detach()
                if error.Fail():
                    raise failure('detach_failed', 'detachFailed', str(error))
                if getattr(self, '_real_attached_pid', None) == target_pid:
                    detached_real_pid = target_pid
            except Exception as exc:
                self._record_cleanup_failure(stage, exc)
                raise
        self._clear_attachment()
        if detached_real_pid is not None:
            try:
                os.kill(detached_real_pid, signal.SIGCONT)
            except (ProcessLookupError, PermissionError):
                pass

    def close(self):
        # Detach failure still owns a stopped process.  Retain this debugger
        # for an explicit retry instead of destroying the only recovery handle.
        self.detach()
        lldb.SBDebugger.Destroy(self.debugger)
