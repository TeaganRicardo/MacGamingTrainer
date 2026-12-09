"""Backend-owned Hades mailbox session with a short LLDB bootstrap."""

import json
import math
import struct

from core.adapter import AdapterError, HostPresentationError
from core.mailbox_rendezvous import (
    MGT_RDV_OK,
    MGT_RDV_RESTART_REQUIRED,
    MGT_RDV_UNAUTHORIZED,
    MGT_RDV_WAITING,
    MailboxRendezvousClient,
    RendezvousMismatchError,
    RendezvousProtocolError,
    parse_uuid_bytes,
    pid_alive,
    rendezvous_socket_path,
    slice_uuid_bytes,
)
from core.sidecar import SidecarStartError, SidecarTerminalError
from . import config
from .mailbox import HadesCommandMailbox
from .native_mailbox import command_mailbox_library_path
from .operation_budgets import SIDECAR_CONNECT_TIMEOUT_SECONDS
from .simulation_time_warp import HadesSimulationTimeWarp


_MGT_H1_TS_CURRENT = 1
_MGT_H1_TS_SET = 2
_MGT_H1_TS_RESET = 3

_H1_TS_RES_OK = 0
_H1_TS_RES_INCOMPATIBLE = 1
_H1_TS_RES_RUNTIME_NOT_READY = 2
_H1_TS_RES_VERIFY_FAILED = 3
_H1_TS_RES_OUTCOME_UNKNOWN = 4
_H1_TS_RES_INVALID_VALUE = 5
_H1_TS_RES_TAINTED = 6


class _RendezvousUnavailable(Exception):
    """The private mailbox route is unavailable before it can run a command."""


def _failure(code, key, diagnostic=None):
    return AdapterError(code, 'hades.error.' + key, diagnostic=diagnostic)


def _worker_error(error):
    return AdapterError(
        error['code'], error['presentation'], diagnostic=error.get('diagnostic'), arguments=error.get('arguments', [])
    )


class _DirectHadesMailbox:
    mailbox_mode = 'mailbox'
    cleanup_pending = False
    vm_interrupted = False

    def __init__(self, legacy_factory):
        self._legacy_factory = legacy_factory
        self._client = None
        self._mailbox = None
        self._tainted_pid = None
        self.pid = None
        self.executable = None
        self.last_mailbox_profile = {}

    @property
    def tainted(self):
        return self._tainted_pid is not None or (self._mailbox is not None and self._mailbox.tainted)

    @tainted.setter
    def tainted(self, value):
        self._tainted_pid = self.pid if value else None
        if value and self._mailbox is not None:
            self._mailbox.poison()

    @property
    def pending_acknowledgement_sequence(self):
        return getattr(self._mailbox, '_pending_sequence', None)

    def alive(self):
        return self.pid is not None and pid_alive(self.pid)

    def _bootstrap(self, pid, executable, path):
        child = self._legacy_factory()
        try:
            response = child.request(
                'bootstrap_mailbox',
                {'pid': pid, 'executable': executable, 'socketPath': str(path)},
                allow_start=True,
                outcome_unknown_on_loss=True,
            )
            if 'error' in response:
                error = _worker_error(response['error'])
                if error.code == 'rendezvous_unavailable':
                    raise _RendezvousUnavailable() from error
                raise error
            if response.get('result') != {'bootstrapped': True}:
                raise _failure('outcome_unknown', 'outcomeUnknown', 'Malformed mailbox bootstrap reply')
        finally:
            child.close()

    def _install(self, client, pid):
        mailbox = HadesCommandMailbox(command_mailbox_library_path(), pid, alive=lambda: pid_alive(pid))
        try:
            status, diagnostic = client.install_slot(mailbox)
        except BaseException:
            mailbox.close()
            raise
        if status == MGT_RDV_OK:
            self._mailbox = mailbox
            return
        mailbox.close()
        if status == MGT_RDV_WAITING:
            raise _failure('runtime_not_ready', 'runtimeNotReady', diagnostic)
        if status == MGT_RDV_RESTART_REQUIRED:
            self._tainted_pid = pid
            raise _failure('restart_required', 'restartRequired', diagnostic)
        raise _failure('incompatible', 'unsupportedBuild', diagnostic)

    def attach(self, pid, executable):
        if self._tainted_pid == pid:
            raise _failure('restart_required', 'restartRequired')
        if self.pid == pid and self.alive():
            return
        self.detach()
        path = rendezvous_socket_path('h1', pid)
        if path is None:
            raise _RendezvousUnavailable()
        try:
            dylib_uuid = slice_uuid_bytes(command_mailbox_library_path(), architecture='x86_64')
        except (OSError, ValueError) as error:
            raise _RendezvousUnavailable() from error
        client = MailboxRendezvousClient(
            path,
            pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=parse_uuid_bytes(config.SUPPORTED_BUILD['uuid']),
        )
        try:
            ping = client.ping()
            if ping is None:
                self._bootstrap(pid, executable, path)
            elif ping.tainted:
                self._tainted_pid = pid
                raise _failure('restart_required', 'restartRequired', 'Hades mailbox consumer is tainted')
            # A lost install reply is not a successful lease. Closing the
            # unpublished slot lets the consumer retire it without Lua replay.
            self._install(client, pid)
        except (RendezvousMismatchError, RendezvousProtocolError) as error:
            raise _failure('incompatible', 'unsupportedBuild', str(error)) from error
        except OSError as error:
            raise _failure('not_connected', 'notConnected', str(error)) from error
        self._client = client
        self._tainted_pid = None
        self.pid = pid
        self.executable = executable

    def _rollback_failed_attach(self, error):
        self.detach()
        raise error

    def execute(self, source, *, mutating=False):
        if self.tainted:
            raise _failure('restart_required', 'restartRequired')
        if not self.alive():
            raise _failure('not_connected', 'notConnected')
        if self._mailbox is None:
            try:
                self._install(self._client, self.pid)
            except (RendezvousMismatchError, RendezvousProtocolError) as error:
                raise _failure('incompatible', 'unsupportedBuild', str(error)) from error
            except OSError as error:
                raise _failure('not_connected', 'notConnected', str(error)) from error
        mailbox = self._mailbox
        try:
            text = mailbox.execute(source, mutating=mutating)
        except AdapterError as error:
            if mailbox.tainted:
                self.tainted = True
            if error.code == 'resident_generation_missing':
                mailbox.close()
                self._mailbox = None
            raise
        finally:
            self.last_mailbox_profile = dict(mailbox.last_profile)
        try:
            result = json.loads(text)
            if not isinstance(result, dict):
                raise ValueError('Hades mailbox reply must be an object')
        except (ValueError, TypeError) as error:
            self.tainted = True
            raise _failure('outcome_unknown', 'outcomeUnknown', str(error)) from error
        return result

    def acknowledge_result(self):
        if self._mailbox is not None:
            try:
                self._mailbox.acknowledge()
            except BaseException:
                self.tainted = True
                raise

    def detach(self):
        if self._mailbox is not None:
            self._mailbox.close()
            self._mailbox = None
        self._client = None
        self.pid = None
        self.executable = None

    close = detach


class _HadesRendezvousTimeWarp:
    """Direct MainThread Hades I TimeScale controller over AF_UNIX rendezvous."""

    def __init__(self, transport):
        self.transport = transport

    def _control(self, subop, payload=b'', *, mutating=False, allow_inactive_lease=False):
        if self.transport.tainted:
            raise _failure('restart_required', 'restartRequired')
        client = self.transport._client
        if not self.transport.alive() or client is None:
            raise _failure('not_connected', 'notConnected')
        mailbox = self.transport._mailbox
        if mailbox is None or not mailbox.installed:
            if allow_inactive_lease:
                return None
            raise _failure('runtime_not_ready', 'runtimeNotReady')
        try:
            reply = client.control(subop, payload, hi=mailbox.generation_hi, lo=mailbox.generation_lo)
        except (KeyboardInterrupt, SystemExit):
            if mutating:
                # Shutdown can interrupt the wait after the native write.
                # Poison before the normal EOF cleanup can attempt a reset.
                self.transport.tainted = True
            raise
        except (RendezvousMismatchError, RendezvousProtocolError) as exc:
            if mutating:
                self.transport.tainted = True
                raise _failure('outcome_unknown', 'outcomeUnknown', str(exc)) from exc
            raise _failure('incompatible', 'unsupportedBuild', str(exc)) from exc
        except OSError as exc:
            if not mutating:
                raise _failure('not_connected', 'notConnected', str(exc)) from exc
            self.transport.tainted = True
            raise _failure('outcome_unknown', 'outcomeUnknown', str(exc)) from exc

        code = reply.u32_value
        if code == _H1_TS_RES_OUTCOME_UNKNOWN:
            self.transport.tainted = True
            raise _failure('outcome_unknown', 'outcomeUnknown', reply.diagnostic)
        if reply.tainted or code == _H1_TS_RES_TAINTED or reply.status == MGT_RDV_RESTART_REQUIRED:
            self.transport.tainted = True
            raise _failure('restart_required', 'restartRequired', reply.diagnostic)
        if code == _H1_TS_RES_OK and reply.status == MGT_RDV_OK:
            value = float(reply.f64_value)
            return 0.0 if value == 0.0 else value
        if allow_inactive_lease and reply.status == MGT_RDV_UNAUTHORIZED:
            # Native authorization refused before the speed handler ran.
            return None
        if code == _H1_TS_RES_INVALID_VALUE:
            raise _failure('invalid_value', 'invalidValue', reply.diagnostic)
        if code == _H1_TS_RES_RUNTIME_NOT_READY or reply.status == MGT_RDV_WAITING:
            raise _failure('runtime_not_ready', 'runtimeNotReady', reply.diagnostic)
        if code == _H1_TS_RES_VERIFY_FAILED:
            raise HostPresentationError(
                'time_warp_verify_failed',
                'host.timeWarp.error.verifyFailed',
                diagnostic=reply.diagnostic or 'Hades App::TimeScale verification failed',
            )
        raise _failure('incompatible', 'unsupportedBuild', reply.diagnostic)

    def current_speed(self):
        return self._control(_MGT_H1_TS_CURRENT, mutating=False)

    def set_speed(self, value):
        speed = HadesSimulationTimeWarp._validate_speed(value)
        packed = struct.pack('<f', speed)
        expected = struct.unpack('<f', packed)[0]
        actual = self._control(_MGT_H1_TS_SET, packed, mutating=True)
        if not math.isfinite(actual) or abs(actual - expected) > 1e-6:
            self.transport.tainted = True
            raise _failure(
                'outcome_unknown',
                'outcomeUnknown',
                f'Hades App clock readback mismatch (expected {expected:g}, observed {actual:g})',
            )
        return actual

    def reset(self):
        return self._control(_MGT_H1_TS_RESET, mutating=True)

    def reset_for_disconnect(self):
        # A lost generation does not authorize reacquiring a lease or opening
        # an LLDB connection just to reset speed during detach.
        return self._control(_MGT_H1_TS_RESET, mutating=True, allow_inactive_lease=True)

    def close(self):
        # A dropped receipt poisons the lease. EOF cannot dispatch another write.
        transport = self.transport
        if (
            transport.alive()
            and not transport.tainted
            and transport._mailbox is not None
            and transport.pending_acknowledgement_sequence is None
        ):
            self.reset_for_disconnect()


class DirectHadesSidecar:
    """Apply the normal worker protocol in-process for an installed direct lease."""

    def __init__(self, legacy_factory):
        from .time_warp_worker import HadesTimeWarpWorker

        self._legacy_factory = legacy_factory
        self._fallback = None
        self._transport = _DirectHadesMailbox(legacy_factory)
        self._worker = HadesTimeWarpWorker(
            transport=self._transport,
            time_warp_factory=_HadesRendezvousTimeWarp,
        )
        self.started = False
        self.terminal = False
        self.reply_timeout_seconds = SIDECAR_CONNECT_TIMEOUT_SECONDS

    def _request_fallback(self, method, params, *, allow_start, outcome_unknown_on_loss):
        self._fallback.reply_timeout_seconds = self.reply_timeout_seconds
        try:
            return self._fallback.request(
                method,
                params,
                allow_start=allow_start,
                outcome_unknown_on_loss=outcome_unknown_on_loss,
            )
        finally:
            self.started = self._fallback.started
            self.terminal = self._fallback.terminal

    def request(self, method, params=None, *, allow_start=False, outcome_unknown_on_loss=True):
        from .lldb_worker import error_payload

        if self.terminal or (not self.started and not allow_start):
            raise SidecarTerminalError('Direct Hades transport is closed', outcome_unknown=False)
        if self._fallback is not None:
            return self._request_fallback(
                method,
                params,
                allow_start=allow_start,
                outcome_unknown_on_loss=outcome_unknown_on_loss,
            )
        self.started = True
        try:
            result = self._worker.dispatch(method, params or {})
        except _RendezvousUnavailable:
            if method != 'connect':
                raise
            self._worker.time_warp.close()
            self._fallback = self._legacy_factory()
            return self._request_fallback(
                method,
                params,
                allow_start=allow_start,
                outcome_unknown_on_loss=outcome_unknown_on_loss,
            )
        except SidecarStartError:
            raise
        except SidecarTerminalError as error:
            if error.outcome_unknown:
                self._transport.tainted = True
            raise
        except Exception as error:
            return {'error': error_payload(error), 'state': self._worker.state()}
        return {'result': result, 'state': self._worker.state()}

    def close(self):
        if self.terminal:
            return
        self.started = False
        self.terminal = True
        if self._fallback is not None:
            self._fallback.close()
        try:
            # The normal disconnect verified the reset. Closing the speed
            # sidecar must not issue another command after a lost reply.
            self._worker.time_warp.close()
        finally:
            self._transport.close()
