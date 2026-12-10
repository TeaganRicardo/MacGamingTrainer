"""Supergiant/Hades II LLDB+Lua transport. This is a game-specific transport, not framework core."""

import json
import logging
import os
import signal
import threading
import time
from pathlib import Path

from core.adapter import AdapterError as TransportError
from core.operation_profile import profiled
from core.runtime_recovery import identified_start
from core.target_probe import BoundedCommandTimeoutError
from debugger.lldb_python import import_sidecar_lldb

from .config import DISPLAY_NAME, GAME_ARCHITECTURE, LUA_TRANSPORT_RESULT_LIMIT_BYTES, LUA_TRANSPORT_SOURCE_LIMIT_BYTES
from .native_effect_query import prepare_native_query
from .mailbox import Hades2CommandMailbox
from .native_mailbox import bootstrap_command_mailbox, prepare_command_mailbox, install_command_mailbox
from .operation_budgets import (
    LLDB_MODULE_PATH_TIMEOUT_SECONDS,
    LLDB_PREWARM_WAIT_SECONDS,
    LUA_BOUNDARY_TIMEOUT_SECONDS,
    LUA_CLEANUP_TIMEOUT_SECONDS,
    LUA_EXPRESSION_TIMEOUT_SECONDS,
)

from .recovery import process_identity

lldb = import_sidecar_lldb(LLDB_MODULE_PATH_TIMEOUT_SECONDS)


class Hades2LuaTransport:
    def __init__(self):
        self.mailbox_mode = os.environ.get('MGT_HADES2_TRANSPORT', 'mailbox')
        if self.mailbox_mode not in ('mailbox', 'lldb'):
            raise ValueError('MGT_HADES2_TRANSPORT must be mailbox or lldb')
        self._mailbox = None
        self.native_mailbox_library = None
        self.last_mailbox_profile = {}
        lldb.SBDebugger.Initialize()
        self.debugger = lldb.SBDebugger.Create()
        self.debugger.SetAsync(True)
        for setting, value in (
            ('symbols.enable-external-lookup', 'false'),
            ('target.preload-symbols', 'true'),
            # This worker calls the Python API directly and needs no target scripts.
            ('script-lang', 'none'),
            ('target.load-script-from-symbol-file', 'false'),
            ('symbols.load-on-demand', 'true'),
        ):
            result = lldb.SBCommandReturnObject()
            self.debugger.GetCommandInterpreter().HandleCommand('settings set ' + setting + ' ' + value, result)
            if not result.Succeeded():
                raise TransportError('debugger_configuration', result.GetError())
        self.listener = self.debugger.GetListener()
        self._prewarm = None
        self.last_prewarm_profile = {}
        self.target = None
        self.process = None
        self.pid = None
        self.addresses = {}
        self.native_runtime_installer = None
        self.native_mailbox_library = None
        self.last_duration = 0
        self.last_expression_duration = 0
        self.last_attach_profile = {}
        self.focus_original = None
        self.tainted = False
        self._boundary_initial_stop_pending = False
        self._boundary_cleanup_depth = 0
        self._cleanup_pending = False
        self._cleanup_failure = None
        self._pending_resume_pid = None
        manifest = json.loads(Path(__file__).with_name('symbols.json').read_text())
        from .config import SUPPORTED_BUILD

        self.symbols = manifest['symbols']
        self.known_uuid = SUPPORTED_BUILD['uuid']
        self.runtime_uuid = None

    @property
    def tainted(self):
        mailbox = getattr(self, '_mailbox', None)
        return getattr(self, '_tainted', False) or (mailbox is not None and mailbox.tainted)

    @tainted.setter
    def tainted(self, value):
        self._tainted = bool(value)
        if value and getattr(self, '_mailbox', None) is not None:
            self._mailbox.poison()

    def prewarm(self, executable):
        """Parse the game's linked images while it runs, so a later attach stops it briefly.

        LLDB keeps parsed modules in its process-wide module cache and reuses
        them by UUID when an attach reports the same images. This target is
        never attached; the debugger keeps it, and its modules, until close.
        Images that the game loads at runtime are still parsed during attach.
        """
        if self._prewarm is not None or self.process is not None:
            return False
        path = str(executable)
        profile = {}
        self.last_prewarm_profile = profile

        def parse():
            started = time.monotonic()
            error = lldb.SBError()
            # With target.preload-symbols, LLDB loads and parses the dependents on its thread pool.
            target = self.debugger.CreateTarget(path, GAME_ARCHITECTURE + '-apple-macosx', None, True, error)
            profile['modules'] = target.GetNumModules() if target.IsValid() else 0
            profile['seconds'] = time.monotonic() - started
            if error.Fail():
                profile['error'] = str(error)

        self._prewarm = threading.Thread(target=parse, name='hades2-lldb-prewarm', daemon=True)
        self._prewarm.start()
        return True

    def wait_for_prewarm(self):
        prewarm = getattr(self, '_prewarm', None)
        if prewarm is None:
            return True
        started = time.monotonic()
        prewarm.join(LLDB_PREWARM_WAIT_SECONDS)
        self.last_prewarm_profile['wait'] = time.monotonic() - started
        return not prewarm.is_alive()

    def attach(self, pid, *, resume_process=True, expected_identity=None):
        if self.cleanup_pending:
            self.detach()
        if self.process:
            if expected_identity is None and self.pid == pid and self.alive():
                self.last_attach_profile = {'reused': True, 'total': 0.0}
                return
            self.detach()
        started = time.monotonic()
        profile = {}
        self.last_attach_profile = profile

        prewarm = getattr(self, '_prewarm', None)
        if prewarm is not None:
            if prewarm.is_alive() and not self.wait_for_prewarm():
                raise TransportError(
                    'debugger_unavailable',
                    'hades2.error.debuggerUnavailable',
                    diagnostic='LLDB is still prewarming debug symbols',
                )
            profile['prewarmWait'] = self.last_prewarm_profile.get('wait', 0.0)
            profile['prewarmModules'] = self.last_prewarm_profile.get('modules', 0)
            profile['prewarmSeconds'] = self.last_prewarm_profile.get('seconds', 0.0)

        phase = time.monotonic()
        self.target = self.debugger.CreateTarget(
            ''
        )  # Attach discovers the runtime image once; avoid a duplicate file target.
        profile['createTarget'] = time.monotonic() - phase

        error = lldb.SBError()
        phase = time.monotonic()
        try:
            self.process = self.target.AttachToProcessWithID(self.listener, pid, error)
        finally:
            profile['attachProcess'] = time.monotonic() - phase
        if error.Fail():
            self.process = None
            profile['total'] = time.monotonic() - started
            logging.info(
                'LLDBAttachProfile outcome=attach_denied total=%.3fs createTarget=%.3fs attachProcess=%.3fs',
                profile['total'],
                profile.get('createTarget', 0.0),
                profile.get('attachProcess', 0.0),
            )
            raise TransportError(
                'attach_denied',
                'hades2.error.attachDenied',
                arguments=(str(error),),
                diagnostic='连接被拒绝：' + str(error) + '。退出游戏后使用“准备调试”，再重新启动。',
            )

        self.pid = pid
        self.addresses = {}
        self.tainted = False
        self._boundary_initial_stop_pending = False
        self._boundary_cleanup_depth = 0
        self.focus_original = None
        self.native_runtime_installer = None
        self.native_mailbox_library = None
        self._clear_cleanup_state()
        try:
            phase = time.monotonic()
            try:
                if expected_identity is not None:
                    try:
                        observed_identity = identified_start(process_identity(pid))
                    except BoundedCommandTimeoutError:
                        observed_identity = None
                    if observed_identity != expected_identity:
                        raise TransportError(
                            'disconnected',
                            'hades2.error.notAttached',
                            diagnostic='Target process changed before the debugger operation',
                        )
                self.runtime_uuid = self.target.GetModuleAtIndex(0).GetUUIDString()
                triple = self.target.GetTriple() or ''
                required_arch = GAME_ARCHITECTURE
                arch_ok = True
                if required_arch == 'arm64':
                    arch_ok = triple.startswith(('arm64-', 'aarch64-'))
                elif required_arch:
                    arch_ok = triple.startswith(required_arch + '-')
                if not self.runtime_uuid or not arch_ok:
                    requirement = required_arch or '受支持架构'
                    raise TransportError(
                        'incompatible',
                        'hades2.error.architectureRequired',
                        arguments=(DISPLAY_NAME, requirement),
                        diagnostic=f'{DISPLAY_NAME} 适配器需要 {requirement} 原生游戏。',
                    )
                if self.runtime_uuid != self.known_uuid:
                    raise TransportError(
                        'incompatible',
                        'hades2.error.unsupportedBuild',
                        arguments=(DISPLAY_NAME,),
                        diagnostic=(
                            f'{DISPLAY_NAME} runtime image UUID {self.runtime_uuid} '
                            f'does not match supported image UUID {self.known_uuid}.'
                        ),
                    )
            finally:
                profile['identity'] = time.monotonic() - phase

            phase = time.monotonic()
            try:
                for name in self.symbols:
                    self.address(name)
            finally:
                profile['symbols'] = time.monotonic() - phase
            phase = time.monotonic()
            try:
                self.native_runtime_installer = prepare_native_query(self, lldb)
            finally:
                profile['nativeQuery'] = time.monotonic() - phase
            if self.mailbox_mode == 'mailbox':
                phase = time.monotonic()
                try:
                    self.native_mailbox_library = prepare_command_mailbox(self, lldb)
                finally:
                    profile['nativeMailbox'] = time.monotonic() - phase
        except Exception as exc:
            profile['total'] = time.monotonic() - started
            logging.info(
                'LLDBAttachProfile outcome=%s total=%.3fs createTarget=%.3fs attachProcess=%.3fs identity=%.3fs symbols=%.3fs',
                getattr(exc, 'code', type(exc).__name__),
                profile['total'],
                profile.get('createTarget', 0.0),
                profile.get('attachProcess', 0.0),
                profile.get('identity', 0.0),
                profile.get('symbols', 0.0),
            )
            self._rollback_failed_attach(exc)

        if resume_process:
            phase = time.monotonic()
            try:
                self.resume(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS)
            except Exception as exc:
                profile['resume'] = time.monotonic() - phase
                profile['total'] = time.monotonic() - started
                logging.info(
                    'LLDBAttachProfile outcome=%s total=%.3fs createTarget=%.3fs attachProcess=%.3fs identity=%.3fs symbols=%.3fs resume=%.3fs',
                    getattr(exc, 'code', type(exc).__name__),
                    profile['total'],
                    profile.get('createTarget', 0.0),
                    profile.get('attachProcess', 0.0),
                    profile.get('identity', 0.0),
                    profile.get('symbols', 0.0),
                    profile.get('resume', 0.0),
                )
                self._rollback_failed_attach(exc)
            profile['resume'] = time.monotonic() - phase
        else:
            profile['resume'] = 0.0
        profile['total'] = time.monotonic() - started
        logging.info(
            'LLDBAttachProfile outcome=ok total=%.3fs prewarmWait=%.3fs prewarmModules=%d createTarget=%.3fs '
            'attachProcess=%.3fs identity=%.3fs symbols=%.3fs resume=%.3fs',
            profile['total'],
            profile.get('prewarmWait', 0.0),
            profile.get('prewarmModules', 0),
            profile.get('createTarget', 0.0),
            profile.get('attachProcess', 0.0),
            profile.get('identity', 0.0),
            profile.get('symbols', 0.0),
            profile.get('resume', 0.0),
        )

    def bootstrap_mailbox(self, pid, socket_path, identity):
        self.attach(pid, resume_process=False, expected_identity=identity)
        try:
            library = self.native_mailbox_library
            if library is None:
                raise TransportError('incompatible', 'hades2.error.commandConnectionUnavailable')
            bootstrap_command_mailbox(self, lldb, library, socket_path)
        except Exception as exc:
            self._rollback_failed_attach(exc)
        self.detach()
        return True

    def address(self, name):
        if name in self.addresses:
            return self.addresses[name]
        if name not in self.symbols:
            raise TransportError(
                'incompatible',
                'hades2.error.missingSymbol',
                arguments=(name,),
                diagnostic='缺少符号：' + name,
            )
        if self.runtime_uuid != self.known_uuid:
            # A new build may move every address. Resolve only symbols owned by
            # its live main image; never reuse the old build's RVAs or prefixes.
            module = self.target.GetModuleAtIndex(0)
            matches = module.FindSymbols(name, lldb.eSymbolTypeAny)
            addresses = set()
            for i in range(matches.GetSize()):
                symbol = matches.GetContextAtIndex(i).GetSymbol()
                address = symbol.GetStartAddress().GetLoadAddress(self.target)
                if symbol.IsValid() and address not in (0, lldb.LLDB_INVALID_ADDRESS):
                    addresses.add(address)
            if len(addresses) != 1:
                raise TransportError(
                    'incompatible',
                    'hades2.error.symbolNotUnique',
                    arguments=(name,),
                    diagnostic='新版本关键符号无法唯一定位：' + name,
                )
            address = addresses.pop()
            error = lldb.SBError()
            if len(self.process.ReadMemory(address, 1, error) or b'') != 1 or error.Fail():
                raise TransportError(
                    'incompatible',
                    'hades2.error.symbolUnreadable',
                    arguments=(name,),
                    diagnostic='新版本关键符号不可读：' + name,
                )
            self.addresses[name] = address
            return address
        base = self.target.GetModuleAtIndex(0).GetObjectFileHeaderAddress().GetLoadAddress(self.target)
        if base == lldb.LLDB_INVALID_ADDRESS:
            raise TransportError('incompatible', 'hades2.error.imageNotFound', diagnostic='无法定位游戏镜像。')
        entry = self.symbols[name]
        address = base + entry['rva']
        if 'prefix' in entry:
            error = lldb.SBError()
            expected = bytes.fromhex(entry['prefix'])
            actual = self.process.ReadMemory(address, len(expected), error)
            if error.Fail() or actual != expected:
                raise TransportError(
                    'incompatible',
                    'hades2.error.runtimeVerificationFailed',
                    arguments=(name,),
                    diagnostic='运行中的游戏函数校验失败：' + name,
                )
        self.addresses[name] = address
        return address

    @profiled("debugger.drain")
    def drain(self):
        event = lldb.SBEvent()
        while self.listener.GetNextEvent(event):
            pass

    @staticmethod
    def _is_terminal_state(state):
        return state in (lldb.eStateInvalid, lldb.eStateExited, lldb.eStateDetached)

    def _observe_live_state(self):
        """Drain pending LLDB events and return the current non-terminal process state."""
        self.drain()
        state = self.process.GetState()
        if self._is_terminal_state(state):
            raise TransportError('disconnected', 'hades2.error.processExited', diagnostic='游戏进程已结束。')
        return state

    def alive(self):
        self.drain()
        return self.process is not None and not self._is_terminal_state(self.process.GetState())

    def _wait_for_event(self, remaining):
        # SBListener takes whole seconds. Preserve the deadline with a bounded
        # poll for any subsecond remainder.
        if remaining >= 1.0 and hasattr(getattr(self, 'listener', None), 'WaitForEvent'):
            self.listener.WaitForEvent(1, lldb.SBEvent())
        else:
            time.sleep(min(0.001, remaining))

    def wait_state(self, states, deadline, *, phase='transport.stop', primary_error_code=None):
        if self.process is None:
            raise TransportError('disconnected', 'hades2.error.processExited', diagnostic='游戏进程已结束。')
        last_observed_state = None
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0.0:
                break
            if self.process is None:
                raise TransportError('disconnected', 'hades2.error.processExited', diagnostic='游戏进程已结束。')
            self.drain()
            state = self.process.GetState()
            last_observed_state = state
            if state in states:
                return state
            if self._is_terminal_state(state):
                raise TransportError('disconnected', 'hades2.error.processExited', diagnostic='游戏进程已结束。')
            self._wait_for_event(remaining)
        observation = {'phase': phase, 'expectedStates': list(states), 'lastObservedState': last_observed_state}
        if primary_error_code is not None:
            observation['primary_error_code'] = primary_error_code
        raise TransportError(
            'process_timeout', 'hades2.error.processTimeout', diagnostic=json.dumps(observation, separators=(',', ':'))
        )

    def _stop_failed_error(self, phase, last_state, *, lldb_error=None, primary_error_code=None):
        observation = {'phase': phase, 'expectedStates': [lldb.eStateStopped], 'lastObservedState': last_state}
        if lldb_error is not None:
            observation['lldbError'] = str(lldb_error)
        if primary_error_code is not None:
            observation['primary_error_code'] = primary_error_code
        return TransportError(
            'stop_failed', 'hades2.error.pauseFailed', diagnostic=json.dumps(observation, separators=(',', ':'))
        )

    @profiled("debugger.stop")
    def stop(self, deadline, *, phase='transport.stop', primary_error_code=None):
        if self.process is None:
            raise TransportError('disconnected', 'hades2.error.processExited', diagnostic='游戏进程已结束。')
        state = self._observe_live_state()
        if state == lldb.eStateStopped:
            return
        if time.monotonic() >= deadline:
            raise self._stop_failed_error(phase, state, primary_error_code=primary_error_code)
        # SBProcess.Stop requests and acknowledges the LLDB-owned stop as one
        # operation; SendAsyncInterrupt returns void and can lose its stop event.
        error = self.process.Stop()
        if error.Fail():
            state = self._observe_live_state()
            if state == lldb.eStateStopped:
                return
            raise self._stop_failed_error(phase, state, lldb_error=error, primary_error_code=primary_error_code)
        self.wait_state((lldb.eStateStopped,), deadline, phase=phase, primary_error_code=primary_error_code)

    @profiled("debugger.resume")
    def resume(self, deadline, breakpoint_expected=False):
        if self.process is None:
            raise TransportError('disconnected', 'hades2.error.processExited', diagnostic='游戏进程已结束。')
        if self._observe_live_state() == lldb.eStateRunning:
            return
        previous_stop = self.process.GetStopID()
        error = self.process.Continue()
        if error.Fail():
            if self._observe_live_state() == lldb.eStateRunning:
                return
            raise TransportError(
                'resume_failed',
                'hades2.error.resumeFailed',
                arguments=(str(error),),
                diagnostic='无法恢复游戏运行：' + str(error),
            )
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0.0:
                break
            state = self._observe_live_state()
            if state == lldb.eStateRunning:
                return
            if breakpoint_expected and state == lldb.eStateStopped and self.process.GetStopID() > previous_stop:
                return
            self._wait_for_event(remaining)
        raise TransportError('resume_failed', 'hades2.error.resumeUnverified', diagnostic='游戏未能恢复运行。')

    def restore_focus(self):
        if self.focus_original is None:
            return
        if self.process.GetState() != lldb.eStateStopped:
            raise TransportError(
                'restore_failed',
                'hades2.error.focusNotRestored',
                diagnostic='后台暂停标志尚未恢复，请保持连接重试断开。',
            )
        address = self.address('_ZN3sgg13ConfigOptions20RequireFocusToUpdateE')
        error = lldb.SBError()
        count = self.process.WriteMemory(address, self.focus_original, error)
        if error.Fail() or count != 1:
            raise TransportError(
                'restore_failed',
                'hades2.error.focusRestoreFailed',
                arguments=(str(error),),
                diagnostic='后台暂停标志恢复失败：' + str(error),
            )
        actual = self.process.ReadMemory(address, 1, error)
        if error.Fail() or actual != self.focus_original:
            raise TransportError(
                'restore_failed',
                'hades2.error.focusRestoreMismatch',
                diagnostic='后台暂停标志恢复校验失败。',
            )
        self.focus_original = None

    @profiled("debugger.boundary")
    def boundary(self, timeout=LUA_BOUNDARY_TIMEOUT_SECONDS, *, entry_address=None, require_lua=True):
        self._boundary_initial_stop_pending = False
        if getattr(self, 'cleanup_pending', False):
            raise self._quarantined_error()
        if self.tainted:
            raise TransportError(
                'restart_required',
                'hades2.error.restartRequired',
                diagnostic='上次调用结果不明，请重启游戏后重新连接。',
            )
        if not self.alive():
            raise TransportError(
                'disconnected',
                'hades2.error.notAttached',
                diagnostic='游戏已退出或连接已断开。',
            )
        deadline = time.monotonic() + timeout
        # Initial stop happens before breakpoint/focus/scratch/Lua mutations;
        # keep its failure distinct from uncertain post-mutation cleanup.
        track_initial_stop = getattr(self, '_boundary_cleanup_depth', 0) > 0
        self._boundary_initial_stop_pending = track_initial_stop
        try:
            self.stop(deadline, phase='boundary.initial_stop')
        except BaseException as exc:
            # Stop() may physically pause the process just as its observation
            # deadline expires. Release that known pre-mutation stop rather than
            # leaving the game frozen when the caller skips mutation cleanup.
            if getattr(exc, 'code', None) != 'disconnected' and self.process is not None:
                try:
                    self.drain()
                    if self.process.GetState() == lldb.eStateStopped:
                        self.resume(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS)
                except BaseException as release_exc:
                    # Failure to release a debugger-owned stop ends trust in
                    # this attachment, even though no Lua call was submitted.
                    if getattr(release_exc, 'code', None) != 'disconnected':
                        self.tainted = True
                    raise
            raise
        finally:
            if not track_initial_stop:
                self._boundary_initial_stop_pending = False
        self._boundary_initial_stop_pending = False
        self.restore_focus()  # Never overwrite an outstanding recovery value.
        error = lldb.SBError()
        focus = self.address('_ZN3sgg13ConfigOptions20RequireFocusToUpdateE')
        original = self.process.ReadMemory(focus, 1, error)
        if error.Fail() or original not in (b'\x00', b'\x01'):
            raise TransportError(
                'incompatible', 'hades2.error.runFlagUnverifiable', diagnostic='后台运行标志无法验证。'
            )
        self.focus_original = original
        if self.process.WriteMemory(focus, b'\x00', error) != 1 or error.Fail():
            raise TransportError('memory_error', str(error))
        bp = self.target.BreakpointCreateByAddress(
            entry_address if entry_address is not None else self.address('_ZN3sgg5World6UpdateEf')
        )
        leased = False
        try:
            self.resume(deadline, breakpoint_expected=True)
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0.0:
                    break
                self.drain()
                state = self.process.GetState()
                if state in (lldb.eStateInvalid, lldb.eStateExited, lldb.eStateDetached):
                    raise TransportError(
                        'disconnected', 'hades2.error.processExitedSecond', diagnostic='游戏进程已退出。'
                    )
                if state != lldb.eStateStopped:
                    self._wait_for_event(remaining)
                    continue
                matching = [
                    th
                    for th in self.process
                    if th.GetStopReason() == lldb.eStopReasonBreakpoint and th.GetStopReasonDataAtIndex(0) == bp.GetID()
                ]
                if not matching:
                    raise TransportError(
                        'unexpected_stop',
                        'hades2.error.unexpectedStop',
                        diagnostic='游戏发生非预期停顿，已停止当前操作。',
                    )
                th = matching[0]
                if require_lua:
                    err = lldb.SBError()
                    L = self.process.ReadPointerFromMemory(self.address('_ZN3sgg13ScriptManager12LuaInterfaceE'), err)
                    lua_ready = bool(L and err.Success())
                else:
                    L = None
                    lua_ready = True
                if th.GetName() == 'MainThread' and lua_ready:
                    # Preserve the stop-reason breakpoint identity through LLDB
                    # expression evaluation. Disable it so the expression cannot
                    # hit the synchronization point; execute() deletes it after
                    # evaluation/unwind has finished.
                    bp.SetEnabled(False)
                    leased = True
                    return th, L, bp
                self.resume(deadline, breakpoint_expected=True)
            raise TransportError(
                'waiting',
                'hades2.error.commandNotExecuted' if entry_address is not None else 'hades2.error.worldUpdateTimeout',
            )
        finally:
            if not leased:
                self.target.BreakpointDelete(bp.GetID())

    def execute(self, source, *, expression_timeout_seconds=LUA_EXPRESSION_TIMEOUT_SECONDS):
        if getattr(self, 'cleanup_pending', False):
            raise self._quarantined_error()
        if getattr(self, 'mailbox_mode', 'lldb') == 'mailbox':
            return self._execute_mailbox(source, expression_timeout_seconds=expression_timeout_seconds)
        return self._execute_lldb(source, expression_timeout_seconds=expression_timeout_seconds)

    def _execute_mailbox(self, source, *, expression_timeout_seconds=LUA_EXPRESSION_TIMEOUT_SECONDS):
        started = time.monotonic()
        self.last_expression_duration = 0
        self.last_mailbox_profile = {}
        try:
            if getattr(self, 'cleanup_pending', False):
                raise self._quarantined_error()
            if self.tainted:
                raise TransportError('restart_required', 'hades2.error.restartRequired')
            if not self.alive():
                raise TransportError('disconnected', 'hades2.error.notAttached')
            if self._mailbox is None:
                library = self.native_mailbox_library
                if library is None:
                    raise TransportError('incompatible', 'hades2.error.commandConnectionUnavailable')
                try:
                    mailbox = Hades2CommandMailbox(library.path, self.pid, alive=self.alive)
                except (OSError, ValueError) as error:
                    raise TransportError(
                        'incompatible', 'hades2.error.commandConnectionUnavailable', diagnostic=str(error)
                    ) from error
                self._mailbox = mailbox
                try:
                    install_command_mailbox(self, lldb, mailbox, library)
                except BaseException:
                    mailbox.close()
                    self._mailbox = None
                    raise
            try:
                return self._mailbox.execute(source, timeout_seconds=expression_timeout_seconds)
            except TransportError as error:
                if self._mailbox.tainted:
                    self.tainted = True
                if error.code == 'resident_generation_missing':
                    # The native consumer proved this source never executed.
                    # The resident owner decides whether a later status may
                    # bootstrap; this request is never replayed here.
                    self._mailbox.close()
                    self._mailbox = None
                raise
        finally:
            self.last_duration = time.monotonic() - started
            if self._mailbox is not None:
                self.last_mailbox_profile = dict(self._mailbox.last_profile)

    def acknowledge_result(self):
        if self._mailbox is not None:
            try:
                self._mailbox.acknowledge()
            except BaseException:
                self.tainted = True
                raise

    @profiled("debugger.execute")
    def _execute_lldb(self, source, *, expression_timeout_seconds=LUA_EXPRESSION_TIMEOUT_SECONDS):
        if getattr(self, 'cleanup_pending', False):
            raise self._quarantined_error()
        if self.tainted:
            raise TransportError(
                'restart_required',
                'hades2.error.restartRequired',
                diagnostic='上次调用结果不明，请重启游戏后重新连接。',
            )
        started = time.monotonic()
        scratch = None
        bp = None
        self.last_expression_duration = 0
        primary_error_code = None
        self._boundary_initial_stop_pending = False
        cleanup_depth = getattr(self, '_boundary_cleanup_depth', 0)
        self._boundary_cleanup_depth = cleanup_depth + 1
        try:
            th, L, bp = self.boundary()
            payload = source.encode('utf-8')
            if len(payload) > LUA_TRANSPORT_SOURCE_LIMIT_BYTES:
                raise TransportError('invalid_request', 'hades2.error.featureCodeTooLong', diagnostic='功能代码过长。')
            library = getattr(self, 'native_runtime_installer', None)
            cap = LUA_TRANSPORT_RESULT_LIMIT_BYTES
            size = len(payload) + 1 + cap
            err = lldb.SBError()
            scratch = self.process.AllocateMemory(size, lldb.ePermissionsReadable | lldb.ePermissionsWritable, err)
            if err.Fail():
                raise TransportError('memory_error', str(err))
            if self.process.WriteMemory(scratch, payload + b'\0', err) != len(payload) + 1 or err.Fail():
                raise TransportError('memory_error', str(err))
            out = scratch + len(payload) + 1
            a = self.address
            install = (
                f'((int(*)(void*,unsigned long,char*,unsigned long)){library.installer})(L,{library.target_header_base},o,{cap})'
                if library is not None
                else '0'
            )
            # One expression; preserve the stack even on a Lua error. Copy result
            # before popping it, so host-side reading cannot race the Lua GC.
            expression = f'''({{
                void *L=(void*){L};
                char *o=(char*){out};
                o[0]=0;
                int top=((int(*)(void*)){a('lua_gettop')})(L);
                int rc={install};
                if(rc==0) rc=((int(*)(void*,const char*,unsigned long,const char*,const char*)){a('luaL_loadbufferx')})(L,(const char*){scratch},{len(payload)},"MacGamingTrainer",(const char*)0);
                if(rc==0) rc=((int(*)(void*,int,int,int,int,void*)){a('lua_pcallk')})(L,0,1,0,0,(void*)0);
                if(rc>=0){{
                    unsigned long n=0;
                    const char *s=((const char*(*)(void*,int,unsigned long*)){a('lua_tolstring')})(L,-1,&n);
                    if(n>={cap}){{n={cap}-1;rc=100;}}
                    if(s){{for(unsigned long i=0;i<n;++i)o[i]=s[i];}} else {{n=0;rc=101;}}
                    o[n]=0;
                }}
                ((void(*)(void*,int)){a('lua_settop')})(L,top);
                rc;
            }})'''
            if type(expression_timeout_seconds) not in (int, float) or not 0 < expression_timeout_seconds <= 30:
                raise ValueError('expression_timeout_seconds must be within (0, 30].')
            opts = lldb.SBExpressionOptions()
            opts.SetLanguage(lldb.eLanguageTypeC_plus_plus)
            opts.SetTimeoutInMicroSeconds(int(expression_timeout_seconds * 1000000))
            opts.SetIgnoreBreakpoints(True)
            opts.SetUnwindOnError(True)
            opts.SetStopOthers(True)
            opts.SetTryAllThreads(False)
            expression_started = time.monotonic()
            result = th.GetFrameAtIndex(0).EvaluateExpression(expression, opts)
            self.last_expression_duration = time.monotonic() - expression_started
            if result.GetError().Fail():
                self.tainted = True
                detail = str(result.GetError())
                if self.last_expression_duration >= expression_timeout_seconds:
                    detail = (
                        f'LLDB expression exceeded {expression_timeout_seconds:g}s budget '
                        f'after {self.last_expression_duration:.3f}s; ' + detail
                    )
                raise TransportError(
                    'outcome_unknown',
                    'hades2.error.outcomeUnknownTransport',
                    arguments=(detail,),
                    diagnostic='游戏调用结果不明，未自动重试：' + detail,
                )
            text = self.process.ReadCStringFromMemory(out, cap, err)
            if err.Fail():
                self.tainted = True
                raise TransportError(
                    'outcome_unknown',
                    'hades2.error.outcomeUnknownUnreadable',
                    diagnostic='无法读取操作结果；请检查游戏，不要重复资源操作。',
                )
            status = result.GetValueAsSigned()
            if status < 0:
                raise TransportError(
                    'incompatible',
                    'hades2.error.nativeQueryUnavailable',
                    diagnostic=f'Native query registration status={status}: ' + text,
                )
            if status in (100, 101):
                self.tainted = True
                raise TransportError('outcome_unknown', 'hades2.error.outcomeUnknownUnreadable')
            if status != 0:
                marker = 'MGT_OUTCOME_UNKNOWN:'
                if marker in text:
                    self.tainted = True
                    message = text.split(marker, 1)[1].strip()
                    raise TransportError(
                        'outcome_unknown',
                        'hades2.error.outcomeUnknownRuntime' if message else 'hades2.error.outcomeUnknownEmpty',
                        diagnostic=text or '游戏调用结果不明，未自动重试。',
                    )
                if text:
                    raise TransportError('lua_error', text)
                raise TransportError('lua_error', 'hades2.error.luaFailed', diagnostic='Lua 执行失败')
            return text
        except BaseException as exc:
            primary_error_code = getattr(exc, 'code', None)
            raise
        finally:
            initial_stop_failed = getattr(self, '_boundary_initial_stop_pending', False)
            self._boundary_initial_stop_pending = False
            self._boundary_cleanup_depth = cleanup_depth
            if bp is not None and self.target:
                self.target.BreakpointDelete(bp.GetID())
            if not initial_stop_failed and self.process and self.alive():
                try:
                    self.stop(
                        time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS,
                        phase='execute.cleanup_stop',
                        primary_error_code=primary_error_code,
                    )
                    self.restore_focus()
                    if scratch is not None:
                        self.process.DeallocateMemory(scratch)
                    self.resume(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS)
                except BaseException:
                    self.tainted = True
                    raise
            self.last_duration = time.monotonic() - started

    @property
    def cleanup_pending(self):
        return bool(getattr(self, '_cleanup_pending', False))

    @property
    def pending_resume_pid(self):
        return getattr(self, '_pending_resume_pid', None)

    @property
    def cleanup_failure(self):
        return getattr(self, '_cleanup_failure', None)

    def _clear_cleanup_state(self):
        self._cleanup_pending = False
        self._cleanup_failure = None
        self._pending_resume_pid = None

    def _record_cleanup_failure(self, stage, error):
        detail = getattr(error, 'diagnostic', None) or str(error)
        self._cleanup_pending = True
        self._cleanup_failure = (stage, detail)

    def _quarantined_error(self):
        failure = self.cleanup_failure
        if failure is not None:
            stage, detail = failure
            if stage == 'os_resume' and self.pending_resume_pid is not None:
                diagnostic = f'post-detach OS resume failed (pid={self.pending_resume_pid}): {detail}'
                return TransportError(
                    'resume_failed',
                    'hades2.error.resumeFailed',
                    diagnostic=diagnostic,
                    arguments=[diagnostic],
                )
            if self.pid is not None:
                diagnostic = f'cleanup {stage} failed (pid={self.pid} still attached): {detail}'
            else:
                diagnostic = f'cleanup {stage} failed: {detail}'
        else:
            diagnostic = 'debugger cleanup pending'
        return TransportError('detach_failed', diagnostic, diagnostic=diagnostic)

    def _clear_debugger_attachment(self):
        self.process = None
        self.pid = None
        self.addresses = {}
        self.tainted = False
        self._boundary_initial_stop_pending = False
        self._boundary_cleanup_depth = 0
        self.native_runtime_installer = None
        self.native_mailbox_library = None

    def _clear_attachment(self):
        self._clear_debugger_attachment()
        self._clear_cleanup_state()

    def _rollback_failed_attach(self, error):
        """Release a failed attach while preserving quarantine ownership if cleanup fails."""
        try:
            self.detach()
        except Exception as cleanup_error:
            failure = self.cleanup_failure
            if failure is not None:
                stage, detail = failure
            else:
                stage = 'detach'
                detail = getattr(cleanup_error, 'diagnostic', None) or str(cleanup_error)
            if stage == 'os_resume':
                resume_pid = self.pending_resume_pid
                target = f' (pid={resume_pid})' if resume_pid is not None else ''
                note = f'post-detach OS resume failed{target}: {detail}'
            elif self.process is not None:
                note = f'rollback {stage} failed (pid={self.pid} still attached): {detail}'
            else:
                note = f'rollback {stage} failed: {detail}'
            if hasattr(error, 'diagnostic'):
                error.diagnostic = f'{error.diagnostic}; {note}' if error.diagnostic else note
        raise error

    def detach(self):
        detached_pid = None
        mailbox = getattr(self, '_mailbox', None)
        if mailbox is not None:
            try:
                mailbox.close()
            except Exception as exc:
                self._record_cleanup_failure('mailbox_close', exc)
                raise
            self._mailbox = None
        if self.process and self.alive():
            try:
                self.stop(time.monotonic() + LUA_CLEANUP_TIMEOUT_SECONDS, phase='detach.stop')
            except Exception as exc:
                self._record_cleanup_failure('stop', exc)
                raise
            try:
                self.restore_focus()
            except Exception as exc:
                self._record_cleanup_failure('restore_focus', exc)
                raise
            try:
                self.target.DeleteAllBreakpoints()
            except Exception as exc:
                self._record_cleanup_failure('delete_breakpoints', exc)
                raise
            try:
                error = self.process.Detach()
            except Exception as exc:
                self._record_cleanup_failure('lldb_detach', exc)
                raise
            if error.Fail():
                detail = str(error)
                self._record_cleanup_failure('lldb_detach', detail)
                raise TransportError('detach_failed', detail)
            detached_pid = self.pid
            # The debugger has released ownership; nothing may interrupt the
            # mandatory OS resume handoff after successful LLDB Detach.
        self._clear_debugger_attachment()
        resume_pid = detached_pid if detached_pid is not None else self.pending_resume_pid
        if resume_pid is not None:
            # LLDB has released the target, but macOS may retain its BSD stop
            # signal. Complete the process handoff after debugger ownership ends.
            # The released attachment stays cleared while pending_resume_pid tracks retry.
            try:
                os.kill(resume_pid, signal.SIGCONT)
            except ProcessLookupError:
                pass  # The target exited after release; no attachment remains.
            except OSError as exc:
                self._pending_resume_pid = resume_pid
                self._record_cleanup_failure('os_resume', exc)
                raise TransportError(
                    'resume_failed', 'hades2.error.resumeFailed', diagnostic=str(exc), arguments=[str(exc)]
                ) from exc
        self._clear_cleanup_state()

    def close(self):
        prewarm = getattr(self, '_prewarm', None)
        if prewarm is not None:
            # The host can terminate a worker that has only received prewarm requests.
            # If EOF comes first, wait before destroying the debugger used by CreateTarget.
            prewarm.join()
        # A failed detach or SIGCONT handoff is still owned by this worker;
        # only destroy the debugger once all release stages have succeeded.
        self.detach()
        if self.debugger:
            lldb.SBDebugger.Destroy(self.debugger)
            self.debugger = None
