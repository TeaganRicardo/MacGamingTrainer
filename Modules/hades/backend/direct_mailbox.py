"""Backend-owned Hades mailbox session with a short LLDB bootstrap."""

import json

from core.adapter import AdapterError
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
from core.sidecar import SidecarStartError, SidecarTerminalError
from . import config
from .mailbox import HadesCommandMailbox
from .native_mailbox import command_mailbox_library_path
from .operation_budgets import SIDECAR_CONNECT_TIMEOUT_SECONDS, SIDECAR_DEFAULT_TIMEOUT_SECONDS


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


class _SidecarTimeWarp:
    """Keep the legacy speed controller in the LLDB sidecar."""

    def __init__(self, transport, legacy_factory):
        self.transport = transport
        self._legacy = legacy_factory()
        self._target = None
        self._pending_receipt = None
        self._sequence = 0

    def _request(self, method, params=None, *, allow_start=False):
        self._legacy.reply_timeout_seconds = SIDECAR_DEFAULT_TIMEOUT_SECONDS
        response = self._legacy.request(
            method,
            params,
            allow_start=allow_start,
            outcome_unknown_on_loss=True,
        )
        if 'error' in response:
            raise _worker_error(response['error'])
        return response.get('result')

    def _speed(self, method, params=None):
        target = (self.transport.pid, self.transport.executable)
        if self._target is not None and not self._legacy.started:
            raise SidecarTerminalError('Hades Time Warp worker exited', outcome_unknown=True)
        if self._target != target:
            pid, executable = target
            self._request('attach_time_warp', {'pid': pid, 'executable': executable}, allow_start=True)
            self._target = target
        result = self._request(method, params)
        if method == 'time_warp.set_speed':
            speed = result.get('gameSpeed') if isinstance(result, dict) else None
            receipt = result.get('speedReceipt') if isinstance(result, dict) else None
            if (
                type(speed) not in (int, float)
                or not 0.0 <= speed <= 10.0
                or not isinstance(receipt, str)
                or not receipt
                or result.get('connected') is not True
                or type(result.get('pid')) is not int
                or result['pid'] != target[0]
            ):
                raise SidecarTerminalError('Invalid Hades Time Warp receipt', outcome_unknown=True)
            self._sequence += 1
            self._pending_receipt = receipt
        return result['gameSpeed']

    def pending_ack(self, method):
        if self._pending_receipt is None:
            return None
        return {'sequence': self._sequence, 'ackId': self._pending_receipt, 'method': method}

    def acknowledge(self):
        # The caller has durably confirmed the completed mutation. Until this
        # message reaches the child, EOF must not trigger another clock write.
        acknowledged = self._request('time_warp.acknowledge_speed', {'receipt': self._pending_receipt})
        if not isinstance(acknowledged, dict) or acknowledged.get('acknowledged') is not True:
            raise SidecarTerminalError('Invalid Hades Time Warp acknowledgement', outcome_unknown=True)
        self._pending_receipt = None
        return acknowledged

    def current_speed(self):
        return self._speed('time_warp.current_speed')

    def set_speed(self, value):
        return self._speed('time_warp.set_speed', {'value': value})

    def reset(self):
        if self._target is None:
            return 1.0
        return self._speed('time_warp.set_speed', {'value': 1.0})

    reset_for_close = reset

    def close(self):
        self._legacy.close()


class DirectHadesSidecar:
    """Apply the normal worker protocol in-process for an installed direct lease."""

    def __init__(self, legacy_factory):
        from .time_warp_worker import HadesTimeWarpWorker

        self._legacy_factory = legacy_factory
        self._fallback = None
        self._transport = _DirectHadesMailbox(legacy_factory)
        self._worker = HadesTimeWarpWorker(
            transport=self._transport,
            time_warp_factory=lambda transport: _SidecarTimeWarp(transport, legacy_factory),
        )
        self.started = False
        self.terminal = False
        self.reply_timeout_seconds = SIDECAR_CONNECT_TIMEOUT_SECONDS
        self._speed_ack = None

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
            if self._speed_ack is not None:
                if method != 'acknowledge_result' or params != self._speed_ack:
                    raise _failure('restart_required', 'commandResultConnectionLost')
                result = self._worker.time_warp.acknowledge()
                self._speed_ack = None
            else:
                result = self._worker.dispatch(method, params or {})
                self._speed_ack = self._worker.time_warp.pending_ack(method)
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
        state = self._worker.state()
        if self._speed_ack is not None:
            state.update(
                ackPending=True,
                ackSequence=self._speed_ack['sequence'],
                ackId=self._speed_ack['ackId'],
                ackMethod=self._speed_ack['method'],
            )
        return {'result': result, 'state': state}

    def close(self):
        if self.terminal:
            return
        self.started = False
        self.terminal = True
        if self._fallback is not None:
            self._fallback.close()
        try:
            # EOF lets the child clean up its own confirmed clock state.
            # It must not issue another write over an unacknowledged result.
            self._worker.time_warp.close()
        finally:
            self._transport.close()
