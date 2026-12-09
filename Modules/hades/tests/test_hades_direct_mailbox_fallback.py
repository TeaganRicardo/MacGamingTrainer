"""Hades I retains its legacy sidecar when direct mailbox setup is unavailable."""

from pathlib import Path
import sys
import tempfile
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.adapter import AdapterError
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


    # A native request can mutate before its rendezvous reply is lost.
    # Its owning Backend refuses another mutation, including on EOF, and
    # another Backend cannot reopen the lifetime from the journal.
    calls = []
    journal = HadesRecoveryJournal(Path(temp) / 'lost-native-speed.json')
    client = client_for(calls, journal)
    client.pid = 42
    client.process_identity = '42'
    client.connected = True
    sidecar = client.sidecar
    sidecar.started = True
    transport = sidecar._transport
    transport.pid = 42
    transport._mailbox = Mock(installed=True, generation_hi=1, generation_lo=2, tainted=False, _pending_sequence=None)
    transport._client = Mock()
    native_control = transport._client.control
    native_control.side_effect = OSError('native reply lost')
    with patch.object(direct_mailbox, 'pid_alive', return_value=True):
        assert_error('outcome_unknown', client.set_game_speed, 2.0)
        assert_error('restart_required', client.set_game_speed, 2.0)
        assert_error('restart_required', client_for(calls, journal).connect, 42, '/fixture/Hades')
        sidecar.close()
        native_control.assert_called_once()
        assert calls == [], calls


print('hades_direct_mailbox_fallback_ok')
