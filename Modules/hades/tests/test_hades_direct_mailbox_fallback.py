"""Hades I falls back before dispatch and preserves unknown native outcomes."""

from pathlib import Path
import sys
import tempfile
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.adapter import AdapterError
from core.mailbox_rendezvous import MGT_RDV_WAITING, MailboxRendezvousClient, RendezvousControlReply
from core.sidecar import SidecarTerminalError
from games.hades import direct_mailbox
from games.hades.client import HadesRuntimeClient
from games.hades.recovery import HadesRecoveryJournal


class LegacyWorker:
    def __init__(self, calls):
        self.calls = calls
        self.started = False
        self.terminal = False

    def request(self, method, params, *, allow_start, outcome_unknown_on_loss):
        self.calls.append(method)
        if method == 'connect':
            assert allow_start
            self.started = True
            return {'result': {'connected': True, 'pid': params['pid']}}
        assert outcome_unknown_on_loss
        self.terminal = True
        self.started = False
        raise SidecarTerminalError('fixture lost reply after dispatch', outcome_unknown=True)

    def close(self):
        self.started = False


def client_for(calls, journal):
    def legacy_worker():
        return LegacyWorker(calls)

    return HadesRuntimeClient(
        direct_mailbox.DirectHadesSidecar(legacy_worker), recovery=journal, identity=lambda pid: str(pid),
    )


def assert_error(code, operation, *args):
    try:
        operation(*args)
    except AdapterError as error:
        assert error.code == code, error
    else:
        raise AssertionError(f'Expected {code}')


with tempfile.TemporaryDirectory(prefix='hades-direct-fallback-') as temp:
    for unavailable in ('socket_path', 'helper_uuid'):
        calls = []
        path = None if unavailable == 'socket_path' else Path(temp) / 'hades.sock'
        with patch.object(direct_mailbox, 'rendezvous_socket_path', return_value=path), patch.object(
            direct_mailbox, 'slice_uuid_bytes', side_effect=ValueError('missing LC_UUID'),
        ) as uuid:
            journal = HadesRecoveryJournal(Path(temp) / f'{unavailable}.json')
            client = client_for(calls, journal)
            assert client.connect(42, '/fixture/Hades') == {'connected': True, 'pid': 42}
            assert uuid.called == (unavailable == 'helper_uuid')
            assert_error('outcome_unknown', client.set_game_speed, 2.0)
            assert_error('restart_required', client.set_game_speed, 2.0)
            assert_error('restart_required', client_for(calls, journal).connect, 42, '/fixture/Hades')
            assert calls == ['connect', 'time_warp.set_speed'], calls

    # Losing the bootstrap reply is outside pre-dispatch availability. Even a
    # second Backend that reads the journal must never start the legacy worker.
    calls = []
    with patch.object(direct_mailbox, 'rendezvous_socket_path', return_value=Path(temp) / 'hades.sock'), patch.object(
        direct_mailbox, 'slice_uuid_bytes', return_value=bytes(16),
    ), patch.object(direct_mailbox.MailboxRendezvousClient, 'ping', return_value=None):
        journal = HadesRecoveryJournal(Path(temp) / 'bootstrap.json')
        client = client_for(calls, journal)
        assert_error('outcome_unknown', client.connect, 42, '/fixture/Hades')
        assert_error('restart_required', client_for(calls, journal).connect, 42, '/fixture/Hades')
        assert calls == ['bootstrap_mailbox'], calls

def test_native_control_socket_timeout_and_shutdown_never_replay(directory):
    timeout = TimeoutError('native control reply timed out')
    for method, arguments, loss in (
        ('set_game_speed', (2.0,), timeout),
        ('disconnect', (), timeout),
        ('disconnect', (), KeyboardInterrupt()),
    ):
        calls = []
        journal = HadesRecoveryJournal(directory / f'lost-{method}-{type(loss).__name__}.json')
        client = client_for(calls, journal)
        client.pid = 42
        client.process_identity = '42'
        client.connected = True
        sidecar = client.sidecar
        sidecar.started = True
        transport = sidecar._transport
        transport.pid = 42
        lease = Mock(installed=True, generation_hi=1, generation_lo=2, tainted=False, _pending_sequence=None)
        transport._mailbox = lease
        transport._client = MailboxRendezvousClient(
            directory / 'hades.sock', 42, dylib_uuid_bytes=bytes(16), game_uuid_bytes=bytes(16),
        )
        # The real rendezvous client sent the full request before it reached
        # the read deadline. The consumer may already own RUNNING work.
        sock = Mock()
        sock.getsockopt.return_value = 42
        sock.recv.side_effect = loss
        with (
            patch.object(direct_mailbox, 'pid_alive', return_value=True),
            patch('core.mailbox_rendezvous.socket.socket', return_value=sock),
        ):
            if isinstance(loss, KeyboardInterrupt):
                try:
                    client.disconnect()
                except KeyboardInterrupt:
                    pass
                else:
                    raise AssertionError('disconnect swallowed the server shutdown interrupt')
            else:
                assert_error('outcome_unknown', getattr(client, method), *arguments)
            assert transport.tainted
            lease.poison.assert_called_once_with()
            assert_error('restart_required', client.set_game_speed, 2.0)
            assert_error('restart_required', client.disconnect)
            assert_error('restart_required', client_for(calls, journal).connect, 42, '/fixture/Hades')
            assert_error('restart_required', client.close)
            sock.sendall.assert_called_once()
            sock.recv.assert_called_once()
            sock.close.assert_called_once_with()
            assert calls == [], calls


with tempfile.TemporaryDirectory(prefix='hades-direct-timeout-') as temp:
    test_native_control_socket_timeout_and_shutdown_never_replay(Path(temp))


def test_close_does_not_retry_a_reset_refused_before_execution(directory):
    calls = []
    journal = HadesRecoveryJournal(directory / 'refused-reset.json')
    client = client_for(calls, journal)
    client.pid = 42
    client.process_identity = '42'
    client.connected = True
    client.sidecar.started = True
    transport = client.sidecar._transport
    transport.pid = 42
    transport._mailbox = Mock(installed=True, generation_hi=1, generation_lo=2, tainted=False, _pending_sequence=None)
    native = transport._client = Mock()
    native.control.side_effect = [
        RendezvousControlReply(MGT_RDV_WAITING, 0, 0.0, True, False, 'not started'),
        AssertionError('shutdown retried reset outside the recovery journal'),
    ]

    with patch.object(direct_mailbox, 'pid_alive', return_value=True):
        assert_error('runtime_not_ready', client.close)
    native.control.assert_called_once()
    assert transport.pid is None
    assert not journal.path.exists()
    assert calls == [], calls


with tempfile.TemporaryDirectory(prefix='hades-direct-reset-refused-') as temp:
    test_close_does_not_retry_a_reset_refused_before_execution(Path(temp))


print('hades_direct_mailbox_fallback_ok')
