"""Bundled-Python client for the Hades-owned Xcode-Python debugger worker."""

import json
import math
import os
from pathlib import Path
import struct
import sys
import threading

from core import __file__ as CORE_PACKAGE_FILE
from core.adapter import AdapterError, HostPresentationError
from core.mailbox_rendezvous import (
    MGT_RDV_OK,
    MGT_RDV_RESTART_REQUIRED,
    MGT_RDV_WAITING,
    MailboxRendezvousClient,
    RendezvousMismatchError,
    RendezvousProtocolError,
    parse_uuid_bytes,
    pid_alive,
    rendezvous_socket_path,
    slice_uuid_bytes,
)
from core.sidecar import JsonLineSidecarClient, SidecarStartError, SidecarTerminalError
from . import config
from .mailbox import HadesCommandMailbox, LUA_SOURCE_LIMIT_BYTES
from .native_mailbox import command_mailbox_library_path
from .operation_budgets import (
    SIDECAR_CONNECT_TIMEOUT_SECONDS,
    SIDECAR_DEFAULT_TIMEOUT_SECONDS,
    SIDECAR_DEFERRED_TRAIT_TIMEOUT_SECONDS,
)
from .recovery import process_identity
from .schema import DEFERRED_TRAIT_COMMANDS, DEFERRED_WORLD_COMMANDS, MUTATING_COMMANDS
from .simulation_time_warp import HadesSimulationTimeWarp

_KNOWN_PRE_MUTATION_ERROR_CODES = frozenset(
    (
        'not_connected',
        'debugger_lost',
        'attach_denied',
        'debugger_configuration',
        'incompatible',
        'invalid_value',
        'stale_target',
        'stale_room',
        'stale_door',
        'runtime_not_ready',
        'stop_timeout',
        'stop_failed',
        'unexpected_stop',
        'memory_error',
        'detach_failed',
        'lua_error',
    )
)


_MGT_H1_TS_CURRENT = 1
_MGT_H1_TS_SET = 2
_MGT_H1_TS_RESET = 3
_MGT_H1_TS_RESET_FOR_CLOSE = 4

_H1_TS_RES_OK = 0
_H1_TS_RES_INCOMPATIBLE = 1
_H1_TS_RES_RUNTIME_NOT_READY = 2
_H1_TS_RES_VERIFY_FAILED = 3
_H1_TS_RES_OUTCOME_UNKNOWN = 4
_H1_TS_RES_INVALID_VALUE = 5
_H1_TS_RES_TAINTED = 6


def _hades_failure(code, key, detail=None):
    return AdapterError(code, 'hades.error.' + key, diagnostic=detail)


class _HadesDirectMailboxTransport:
    """In-process Hades I transport backed by direct mailbox rendezvous + cold LLDB bootstrap."""

    def __init__(self, bootstrap_sidecar_factory):
        self._bootstrap_sidecar_factory = bootstrap_sidecar_factory
        self._bootstrap_lock = threading.Lock()
        self._warm_bootstrap_sidecar = None
        self._prewarmed = False
        self.pid = None
        self._tainted = False
        self._tainted_pid = None
        self._direct_client = None
        self._direct_mailbox = None
        self.last_mailbox_profile = {}
        self.vm_interrupted = False
        self.cleanup_pending = False
        self._helper_uuid_bytes = None
        self._game_uuid_bytes = None

    @property
    def _mailbox(self):
        return self._direct_mailbox

    @property
    def tainted(self):
        return self._tainted or (self._direct_mailbox is not None and self._direct_mailbox.tainted)

    @tainted.setter
    def tainted(self, value):
        self._tainted = bool(value)
        if self._tainted:
            if self._tainted_pid is None and self.pid is not None:
                self._tainted_pid = self.pid
            if self._direct_mailbox is not None:
                self._direct_mailbox.poison()
        else:
            self._tainted_pid = None

    @property
    def pending_acknowledgement_sequence(self):
        if self._direct_mailbox is None:
            return None
        return getattr(self._direct_mailbox, '_pending_sequence', None)

    @property
    def has_pending_acknowledgement(self):
        return self.pending_acknowledgement_sequence is not None

    def _quarantined_error(self):
        return _hades_failure('detach_failed', 'detachFailed', f'pid={self.pid} cleanup pending')

    def _rendezvous_identities(self):
        if self._helper_uuid_bytes is None:
            self._helper_uuid_bytes = slice_uuid_bytes(command_mailbox_library_path(), architecture='x86_64')
        if self._game_uuid_bytes is None:
            self._game_uuid_bytes = parse_uuid_bytes(config.SUPPORTED_BUILD['uuid'])
        return self._helper_uuid_bytes, self._game_uuid_bytes

    def prewarm_bootstrap_async(self, pid=None):
        with self._bootstrap_lock:
            if self._prewarmed or self._warm_bootstrap_sidecar is not None or self._direct_client is not None:
                return
            if type(pid) is int and pid > 0:
                sock = rendezvous_socket_path('h1', pid)
                if sock is not None and sock.exists():
                    return
            self._prewarmed = True

        def _warm():
            sidecar = self._bootstrap_sidecar_factory()
            try:
                sidecar.request('ping', {}, allow_start=True, outcome_unknown_on_loss=False)
            except SidecarStartError:
                sidecar.close()
                return
            except (SidecarTerminalError, OSError):
                sidecar.close()
                return
            with self._bootstrap_lock:
                if self._warm_bootstrap_sidecar is None and not sidecar.terminal:
                    self._warm_bootstrap_sidecar = sidecar
                else:
                    sidecar.close()

        threading.Thread(target=_warm, name='mgt-h1-sidecar-prewarm', daemon=True).start()

    def _close_warm_bootstrap_sidecar(self):
        with self._bootstrap_lock:
            sidecar = self._warm_bootstrap_sidecar
            self._warm_bootstrap_sidecar = None
        if sidecar is not None:
            sidecar.close()

    def _take_bootstrap_sidecar(self):
        with self._bootstrap_lock:
            sidecar = self._warm_bootstrap_sidecar
            self._warm_bootstrap_sidecar = None
        if sidecar is not None and sidecar.started and not sidecar.terminal:
            return sidecar
        return self._bootstrap_sidecar_factory()

    def _bootstrap_mailbox(self, pid, executable, socket_path):
        sidecar = self._take_bootstrap_sidecar()
        try:
            sidecar.reply_timeout_seconds = SIDECAR_CONNECT_TIMEOUT_SECONDS
            response = sidecar.request(
                'bootstrap_mailbox',
                {'pid': pid, 'executable': executable, 'socketPath': socket_path},
                allow_start=True,
                outcome_unknown_on_loss=False,
            )
            error = response.get('error')
            if isinstance(error, dict):
                raise AdapterError(
                    str(error.get('code') or 'debugger_error'),
                    str(error.get('presentation') or 'hades.error.debuggerCall'),
                    diagnostic=error.get('diagnostic'),
                    arguments=error.get('arguments') if isinstance(error.get('arguments'), list) else (),
                )
        finally:
            sidecar.close()

    def _install_direct_slot(self, pid, client):
        lib_path = command_mailbox_library_path()
        mailbox = HadesCommandMailbox(lib_path, pid, alive=lambda: pid_alive(pid))
        try:
            status, diag = client.install_slot(mailbox)
        except Exception:
            mailbox.close()
            raise
        if status == MGT_RDV_OK:
            self._direct_mailbox = mailbox
            return True
        mailbox.close()
        self._direct_mailbox = None
        if status == MGT_RDV_WAITING:
            return False
        if status == MGT_RDV_RESTART_REQUIRED:
            self._tainted = True
            self._tainted_pid = pid
            raise _hades_failure('restart_required', 'restartRequired', diag)
        raise _hades_failure('incompatible', 'unsupportedBuild', diag)

    def alive(self):
        return self.pid is not None and pid_alive(self.pid)

    def attach(self, pid, executable):
        if self.tainted and self._tainted_pid == pid:
            raise _hades_failure('restart_required', 'restartRequired')
        if not self.tainted and self.alive() and self.pid == pid:
            return
        self.detach()
        sock = rendezvous_socket_path('h1', pid)
        if sock is None:
            raise _hades_failure('incompatible', 'unsupportedBuild', 'Rendezvous socket path is unavailable')
        try:
            dylib_uuid, game_uuid = self._rendezvous_identities()
        except (OSError, ValueError) as exc:
            raise _hades_failure('incompatible', 'unsupportedBuild', str(exc)) from exc
        client = MailboxRendezvousClient(
            sock,
            pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=game_uuid,
        )
        try:
            ping = client.ping()
        except (RendezvousMismatchError, RendezvousProtocolError) as exc:
            raise _hades_failure('incompatible', 'unsupportedBuild', str(exc)) from exc
        if ping is not None:
            if ping.tainted:
                self._tainted = True
                self._tainted_pid = pid
                raise _hades_failure('restart_required', 'restartRequired', 'Hades mailbox consumer is tainted')
            try:
                self._install_direct_slot(pid, client)
            except (RendezvousMismatchError, RendezvousProtocolError) as exc:
                raise _hades_failure('incompatible', 'unsupportedBuild', str(exc)) from exc
            except (FileNotFoundError, ConnectionRefusedError, ConnectionResetError, BrokenPipeError, OSError):
                ping = None
            if ping is not None:
                self._direct_client = client
                self.pid = pid
                self._tainted = False
                self._tainted_pid = None
                self._close_warm_bootstrap_sidecar()
                return
        self._bootstrap_mailbox(pid, executable, str(sock))
        try:
            self._install_direct_slot(pid, client)
        except (RendezvousMismatchError, RendezvousProtocolError) as exc:
            raise _hades_failure('incompatible', 'unsupportedBuild', str(exc)) from exc
        except (FileNotFoundError, ConnectionRefusedError, ConnectionResetError, BrokenPipeError, OSError) as exc:
            raise _hades_failure('not_connected', 'notConnected', str(exc)) from exc
        self._direct_client = client
        self.pid = pid
        self._tainted = False
        self._tainted_pid = None

    def _rollback_failed_attach(self, error):
        self.detach()
        raise error

    def execute(self, source, *, mutating=False):
        if self.tainted:
            raise _hades_failure('restart_required', 'restartRequired')
        if not self.alive() or self._direct_client is None:
            raise _hades_failure('not_connected', 'notConnected')
        payload = source.encode('utf-8')
        if len(payload) > LUA_SOURCE_LIMIT_BYTES:
            raise ValueError('Hades Lua request exceeds 1 MiB')
        self.last_mailbox_profile = {}
        if self._direct_mailbox is None or not self._direct_mailbox.installed or self._direct_mailbox._closed:
            try:
                installed = self._install_direct_slot(self.pid, self._direct_client)
            except (RendezvousMismatchError, RendezvousProtocolError) as exc:
                raise _hades_failure('incompatible', 'unsupportedBuild', str(exc)) from exc
            except (FileNotFoundError, ConnectionRefusedError, ConnectionResetError, BrokenPipeError, OSError) as exc:
                raise _hades_failure('not_connected', 'notConnected', str(exc)) from exc
            if not installed:
                raise _hades_failure('runtime_not_ready', 'runtimeNotReady', 'LuaInterface is not yet initialized')
        try:
            text = self._direct_mailbox.execute(source, mutating=mutating)
        except AdapterError as error:
            if self._direct_mailbox is not None and self._direct_mailbox.tainted:
                self.tainted = True
            if error.code == 'resident_generation_missing':
                self._direct_mailbox.close()
                self._direct_mailbox = None
            raise
        finally:
            if self._direct_mailbox is not None:
                self.last_mailbox_profile = dict(self._direct_mailbox.last_profile)
        try:
            parsed = json.loads(text)
        except (ValueError, TypeError) as error:
            self.tainted = True
            raise _hades_failure(
                'outcome_unknown', 'outcomeUnknown', f'Invalid mailbox JSON receipt: {error}'
            ) from error
        if not isinstance(parsed, dict):
            self.tainted = True
            raise _hades_failure(
                'outcome_unknown',
                'outcomeUnknown',
                f'Mailbox JSON receipt must be an object, got {type(parsed).__name__}',
            )
        return parsed

    def acknowledge_result(self):
        if self._direct_mailbox is not None:
            try:
                self._direct_mailbox.acknowledge()
            except BaseException:
                self.tainted = True
                raise

    def detach(self):
        mailbox = self._direct_mailbox
        self._direct_mailbox = None
        if mailbox is not None:
            mailbox.close()
        self._direct_client = None
        self.pid = None

    def close(self):
        self.detach()
        self._close_warm_bootstrap_sidecar()


class _HadesRendezvousTimeWarp:
    """Direct MainThread Hades I TimeScale controller over AF_UNIX rendezvous."""

    def __init__(self, transport):
        self.transport = transport

    def _control(self, subop, payload=b'', *, allow_tainted=False, mutating=False):
        if getattr(self.transport, 'cleanup_pending', False):
            raise self.transport._quarantined_error()
        if getattr(self.transport, 'tainted', False) and not allow_tainted:
            raise _hades_failure('restart_required', 'restartRequired')
        client = getattr(self.transport, '_direct_client', None)
        if not self.transport.alive() or client is None:
            raise _hades_failure('not_connected', 'notConnected')
        try:
            reply = client.control(subop, payload, main_thread=True)
        except (RendezvousMismatchError, RendezvousProtocolError) as exc:
            if mutating:
                self.transport.tainted = True
                raise _hades_failure('outcome_unknown', 'outcomeUnknown', str(exc)) from exc
            raise _hades_failure('incompatible', 'unsupportedBuild', str(exc)) from exc
        except OSError as exc:
            if not allow_tainted and not mutating and not pid_alive(self.transport.pid):
                raise _hades_failure('not_connected', 'notConnected', str(exc)) from exc
            self.transport.tainted = True
            raise _hades_failure('outcome_unknown', 'outcomeUnknown', str(exc)) from exc

        code = reply.u32_value
        if code == _H1_TS_RES_OK and reply.status == MGT_RDV_OK:
            value = float(reply.f64_value)
            return 0.0 if value == 0.0 else value
        if code == _H1_TS_RES_TAINTED:
            self.transport.tainted = True
            raise _hades_failure('restart_required', 'restartRequired', reply.diagnostic)
        if code == _H1_TS_RES_OUTCOME_UNKNOWN or reply.status == MGT_RDV_RESTART_REQUIRED:
            self.transport.tainted = True
            raise _hades_failure('outcome_unknown', 'outcomeUnknown', reply.diagnostic)
        if code == _H1_TS_RES_INVALID_VALUE:
            raise _hades_failure('invalid_value', 'invalidValue', reply.diagnostic)
        if code == _H1_TS_RES_RUNTIME_NOT_READY or reply.status == MGT_RDV_WAITING:
            raise _hades_failure('runtime_not_ready', 'runtimeNotReady', reply.diagnostic)
        if code == _H1_TS_RES_VERIFY_FAILED:
            raise HostPresentationError(
                'time_warp_verify_failed',
                'host.timeWarp.error.verifyFailed',
                diagnostic=reply.diagnostic or 'Hades App::TimeScale verification failed',
            )
        raise _hades_failure('incompatible', 'unsupportedBuild', reply.diagnostic)

    def current_speed(self):
        return self._control(_MGT_H1_TS_CURRENT, mutating=False)

    def set_speed(self, value):
        speed = HadesSimulationTimeWarp._validate_speed(value)
        packed = struct.pack('<f', speed)
        expected = struct.unpack('<f', packed)[0]
        actual = self._control(_MGT_H1_TS_SET, packed, mutating=True)
        if not math.isfinite(actual) or abs(actual - expected) > 1e-6:
            self.transport.tainted = True
            raise _hades_failure(
                'outcome_unknown',
                'outcomeUnknown',
                f'Hades App clock readback mismatch (expected {expected:g}, observed {actual:g})',
            )
        return actual

    def reset(self):
        return self._control(_MGT_H1_TS_RESET, mutating=True)

    def reset_for_close(self):
        return self._control(_MGT_H1_TS_RESET_FOR_CLOSE, allow_tainted=True, mutating=True)


class _DirectHadesSidecar:
    """In-process HadesTimeWarpWorker facade matching JsonLineSidecarClient for HadesRuntimeClient."""

    def __init__(self, bootstrap_sidecar_factory):
        self._bootstrap_sidecar_factory = bootstrap_sidecar_factory
        self._transport = _HadesDirectMailboxTransport(bootstrap_sidecar_factory)
        self._worker = None
        self.started = False
        self.terminal = False
        self.reply_timeout_seconds = SIDECAR_CONNECT_TIMEOUT_SECONDS

    def prewarm_bootstrap_async(self, pid=None):
        if not self.terminal:
            self._transport.prewarm_bootstrap_async(pid)

    def request(self, method, params=None, *, allow_start=False, outcome_unknown_on_loss=True):
        if self.terminal:
            raise SidecarTerminalError('Direct Hades transport is closed', outcome_unknown=outcome_unknown_on_loss)
        if not self.started:
            if not allow_start:
                raise SidecarTerminalError(
                    'Direct Hades transport is not started',
                    outcome_unknown=outcome_unknown_on_loss,
                )
            from .time_warp_worker import HadesTimeWarpWorker

            self._worker = HadesTimeWarpWorker(
                transport=self._transport,
                time_warp_factory=_HadesRendezvousTimeWarp,
            )
            self.started = True
        try:
            result = self._worker.dispatch(method, params or {})
            return {'result': result, 'state': self._worker.state()}
        except SidecarStartError:
            raise
        except Exception as exc:
            from .lldb_worker import error_payload

            return {'error': error_payload(exc), 'state': self._worker.state()}

    def close(self):
        if self._worker is not None:
            from .lldb_worker import close_worker

            try:
                close_worker(self._worker)
            finally:
                self._worker = None
        else:
            self._transport.close()
        self.started = False
        self.terminal = True


class HadesRuntimeClient:
    @staticmethod
    def _reply_timeout(method):
        if method == 'connect':
            return SIDECAR_CONNECT_TIMEOUT_SECONDS
        if method in DEFERRED_TRAIT_COMMANDS or method in DEFERRED_WORLD_COMMANDS:
            return SIDECAR_DEFERRED_TRAIT_TIMEOUT_SECONDS
        return SIDECAR_DEFAULT_TIMEOUT_SECONDS

    def __init__(self, sidecar=None, *, recovery, identity=process_identity):
        self.sidecar = sidecar if sidecar is not None else self._create_sidecar()
        self.connected = False
        self.pid = None
        self.uncertain_pid = None
        self.recovery = recovery
        self.identity = identity
        self.process_identity = None
        self.game_speed_actual = None

    @staticmethod
    def _new_sidecar():
        backend = Path(CORE_PACKAGE_FILE).resolve().parents[1]
        environment = dict(os.environ)
        environment['PYTHONPATH'] = str(backend)
        environment['PYTHONDONTWRITEBYTECODE'] = '1'
        return JsonLineSidecarClient(
            ['/usr/bin/xcrun', 'python3', '-u', '-m', 'games.hades.time_warp_worker'],
            cwd=backend,
            env=environment,
            reply_timeout_seconds=SIDECAR_CONNECT_TIMEOUT_SECONDS,
            child_owns_cleanup=True,
        )

    def _create_sidecar(self):
        if (
            sys.platform == 'darwin'
            and self._new_sidecar is _DEFAULT_NEW_SIDECAR
            and os.environ.get('MGT_HADES_TRANSPORT', config.DEFAULT_TRANSPORT_MODE) == 'mailbox'
            and os.environ.get('MGT_MAILBOX_RENDEZVOUS', '1') != '0'
            and command_mailbox_library_path().is_file()
        ):
            return _DirectHadesSidecar(self._new_sidecar)
        return self._new_sidecar()

    def prewarm_bootstrap_async(self, pid=None):
        prewarm = getattr(self.sidecar, 'prewarm_bootstrap_async', None)
        if callable(prewarm):
            prewarm(pid)

    def _require_current_lifetime(self, lifetime):
        if lifetime != (self.pid, self.process_identity, self.sidecar):
            raise AdapterError('debugger_lost', 'hades.error.debuggerLost')

    def _call(self, method, params=None):
        lifetime = (self.pid, self.process_identity, self.sidecar)
        sidecar = self.sidecar
        sidecar.reply_timeout_seconds = self._reply_timeout(method)
        # Status installs hooks, disconnect resets native time, and even a
        # speed query can stop/resume the process. Protect every boundary.
        if self.uncertain_pid is not None and self.uncertain_pid == self.pid:
            raise AdapterError('restart_required', 'hades.error.restartRequired')
        pending = self.recovery.begin(self.pid, self.process_identity, method)
        try:
            response = sidecar.request(
                method,
                params or {},
                allow_start=method == 'connect',
                outcome_unknown_on_loss=True,
            )
        except SidecarStartError as error:
            self._require_current_lifetime(lifetime)
            self.recovery.complete(pending)
            raise AdapterError('debugger_start', 'hades.error.debuggerStart', diagnostic=str(error)) from error
        except SidecarTerminalError as error:
            self._require_current_lifetime(lifetime)
            self.connected = False
            if error.outcome_unknown:
                self.uncertain_pid = self.pid
            else:
                self.recovery.complete(pending)
            key = 'outcomeUnknown' if error.outcome_unknown else 'debuggerLost'
            raise AdapterError(
                'outcome_unknown' if error.outcome_unknown else 'debugger_lost',
                'hades.error.' + key,
                diagnostic=str(error),
            ) from error
        self._require_current_lifetime(lifetime)
        worker_state = response.get('state')
        if worker_state is not None and not isinstance(worker_state, dict):
            self.sidecar.close()
            self.connected = False
            self.uncertain_pid = self.pid
            raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
        error = response.get('error')
        if error is not None:
            if (
                not isinstance(error, dict)
                or not isinstance(error.get('code'), str)
                or not isinstance(error.get('presentation'), str)
            ):
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
            state_dict = worker_state or {}
            code = error['code']
            known_safe = (
                code in _KNOWN_PRE_MUTATION_ERROR_CODES
                and state_dict.get('tainted') is not True
                and state_dict.get('ackPending') is not True
            )
            if not known_safe:
                self.uncertain_pid = self.pid
                self.connected = False
                if code == 'debugger_internal':
                    self.sidecar.close()
                    raise AdapterError(
                        'outcome_unknown',
                        'hades.error.outcomeUnknown',
                        diagnostic=error.get('diagnostic'),
                    )
            else:
                if code in ('not_connected', 'debugger_lost', 'detach_failed'):
                    self.connected = False
                self.recovery.complete(pending)
            raise AdapterError(
                code,
                error['presentation'],
                diagnostic=error.get('diagnostic'),
                arguments=error.get('arguments', []),
            )
        result = response.get('result')
        if not isinstance(result, dict) or type(result.get('connected')) is not bool:
            self.sidecar.close()
            self.connected = False
            self.uncertain_pid = self.pid
            raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
        ack_pending = isinstance(worker_state, dict) and worker_state.get('ackPending') is True
        if ack_pending:
            ack_seq = worker_state.get('ackSequence')
            ack_id = worker_state.get('ackId')
            ack_method = worker_state.get('ackMethod')
            if (
                type(ack_seq) is not int
                or ack_seq <= 0
                or not isinstance(ack_id, str)
                or not ack_id
                or ack_method != method
            ):
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
        if method in ('time_warp.current_speed', 'time_warp.set_speed'):
            speed = result.get('gameSpeed')
            if type(speed) not in (int, float) or not 0 <= speed <= 10:
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
        if ack_pending:
            receipt = {
                'method': method,
                'ackId': worker_state['ackId'],
                'ackSequence': worker_state['ackSequence'],
                'connected': result['connected'],
            }
            target = result.get('target')
            if isinstance(target, dict) and isinstance(target.get('heroId'), str):
                receipt['heroId'] = target['heroId']
            if isinstance(params, dict) and isinstance(params.get('requestId'), str):
                receipt['requestId'] = params['requestId']
            try:
                self.recovery.require_current(pending, self.pid, self.process_identity)
                self.recovery.confirm(pending, receipt)
            except AdapterError as error:
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                if error.code == 'debugger_lost':
                    raise
                raise AdapterError(
                    'outcome_unknown',
                    'hades.error.outcomeUnknown',
                    diagnostic=error.diagnostic or str(error),
                ) from error
            except Exception as error:
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                raise AdapterError(
                    'outcome_unknown',
                    'hades.error.outcomeUnknown',
                    diagnostic=str(error),
                ) from error
            ack_params = {
                'sequence': worker_state['ackSequence'],
                'ackId': worker_state['ackId'],
                'method': method,
            }
            try:
                ack_response = sidecar.request(
                    'acknowledge_result',
                    ack_params,
                    allow_start=False,
                    outcome_unknown_on_loss=False,
                )
            except Exception as error:
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                raise AdapterError(
                    'restart_required',
                    'hades.error.commandResultConnectionLost',
                    diagnostic=getattr(error, 'detail', None) or str(error),
                ) from error
            if not isinstance(ack_response, dict) or ack_response.get('error') is not None:
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                err = ack_response.get('error') if isinstance(ack_response, dict) else None
                detail = err.get('diagnostic') if isinstance(err, dict) else repr(ack_response)
                raise AdapterError(
                    'restart_required',
                    'hades.error.commandResultConnectionLost',
                    diagnostic=detail,
                )
            ack_result = ack_response.get('result')
            if not isinstance(ack_result, dict) or ack_result.get('acknowledged') is not True:
                self.sidecar.close()
                self.connected = False
                self.uncertain_pid = self.pid
                raise AdapterError(
                    'restart_required',
                    'hades.error.commandResultConnectionLost',
                    diagnostic=f'Malformed mailbox acknowledgement reply: {ack_result!r}',
                )
            self.recovery.require_current(pending, self.pid, self.process_identity)
            self.recovery.complete(pending)
        else:
            self.recovery.complete(pending)
        self.connected = result['connected']
        return result

    def connect(self, pid, executable, features=None):
        identity = self.identity(pid)
        self.recovery.guard(pid, identity)
        if self.sidecar.terminal:
            self.sidecar.close()
            self.sidecar = self._create_sidecar()
        if self.pid != pid:
            self.game_speed_actual = None
        self.pid = pid
        self.uncertain_pid = None
        self.process_identity = identity
        params = {'pid': pid, 'executable': executable}
        if features is not None:
            params['features'] = {name: value for name, value in features.items() if name != 'gameSpeed'}
        return self._call('connect', params)

    def status(self):
        if not self.connected:
            from .adapter import HadesAdapter

            return HadesAdapter._offline()
        return self._call('status')

    def current_game_speed(self):
        result = self._call('time_warp.current_speed')
        value = result.get('gameSpeed')
        if type(value) not in (int, float) or not 0 <= value <= 10:
            raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
        self.game_speed_actual = float(value)
        return self.game_speed_actual

    def set_game_speed(self, value):
        result = self._call('time_warp.set_speed', {'value': value})
        actual = result.get('gameSpeed')
        if type(actual) not in (int, float) or not 0 <= actual <= 10:
            self.connected = False
            self.uncertain_pid = self.pid
            self.game_speed_actual = None
            raise AdapterError('debugger_protocol', 'hades.error.debuggerProtocol')
        self.game_speed_actual = float(actual)
        return self.game_speed_actual

    def command(self, method, params):
        if method not in MUTATING_COMMANDS:
            raise ValueError('Unsupported Hades runtime command: ' + method)
        return self._call(method, params)

    def disconnect(self):
        if self.sidecar.started:
            result = self._call('disconnect')
            self.game_speed_actual = 1.0
            self.sidecar.close()
            return result
        self.connected = False
        self.game_speed_actual = None
        from .adapter import HadesAdapter

        return HadesAdapter._offline()

    def close(self):
        try:
            self.disconnect()
        finally:
            self.sidecar.close()


_DEFAULT_NEW_SIDECAR = HadesRuntimeClient._new_sidecar
