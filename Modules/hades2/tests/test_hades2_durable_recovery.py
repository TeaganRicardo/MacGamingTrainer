"""Recovery survives a backend restart without repeating a game operation."""

import copy
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError
from core.mailbox_rendezvous import MGT_RDV_OK
from core.process_time_warp import ProcessTimeWarpController
from core.protocol import JsonlRequestRouter
from core.sidecar import SidecarTerminalError
from core.target_probe import AmbiguousTargetError, LocatedTarget
from games.hades2.adapter import Hades2Adapter, ProcessLifetime
from games.hades2 import transport_client
from games.hades2.resident_session import ResidentConnectionError
from games.hades2.preferences import Hades2PreferenceStore
from games.hades2.schema import TOGGLES
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
from hades2_resident_session_fakes import FakeResidentSession


def observation(**changes):
    result = {
        'status': 'ready', 'scene': 'run', 'capabilities': {'setFeature': True},
        'desiredFeatures': {}, 'activeFeatures': {}, 'dormantFeatures': {},
        'featureSupport': {}, 'featureErrors': {}, 'resources': [], 'elements': [],
        'stats': {}, 'boonRarity': {}, 'gatheringProbabilities': {},
        'chaosGateProbability': None,
    }
    result.update(changes)
    return result


class FixtureTransport:
    """Only records calls and returns disposable resident observations."""
    def __init__(self, result=None, acknowledge=None):
        self.pid = os.getpid()
        self.live = True
        self.tainted = False
        self.last_duration = 0.001
        self.last_attach_profile = {}
        self.calls = []
        self.result = observation() if result is None else result
        self.acknowledge = acknowledge
        self.speed = FakeTimeWarpController()

    def alive(self):
        return self.live

    def attach(self, pid):
        self.pid = pid
        self.live = True

    def detach(self):
        self.pid = None
        self.live = False

    def close(self):
        self.detach()

    def execute(self, source, **kwargs):
        self.calls.append(source)
        if isinstance(self.result, BaseException):
            raise self.result
        result = self.result() if callable(self.result) else self.result
        return result if isinstance(result, str) else json.dumps(copy.deepcopy(result))

    def acknowledge_result(self):
        if self.acknowledge is not None:
            self.acknowledge()

    def create_time_warp_controller(self, *args):
        return self.speed


class DurableRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='mgt-hades2-recovery-')
        self.addCleanup(self.temporary.cleanup)
        self.context = hades2_adapter_context(self.temporary.name)

    def adapter(self, transport, identity=None):
        kwargs = {'identity': identity} if identity is not None else {}
        return Hades2Adapter(context=self.context, transport=transport, **kwargs)

    def test_owner_handoff_reads_latest_desired_without_resetting_worker(self):
        store = Hades2PreferenceStore(self.context.data_dir / 'desired-state.json')
        store.save({'invincibility': True})
        transport = FixtureTransport()
        contender = self.adapter(transport)
        self.assertTrue(contender.preferences['invincibility'])
        store.save({'invincibility': False, 'infiniteMana': True})

        state = contender.dispatch('reload_preferences', {}, 'acquired')

        self.assertFalse(state['desiredFeatures']['invincibility'])
        self.assertTrue(state['desiredFeatures']['infiniteMana'])
        self.assertTrue(contender.preference_dirty)
        self.assertEqual(transport.calls, [])

    def test_unknown_reply_survives_backend_restart(self):
        failed = FixtureTransport(AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric'))
        with self.assertRaises(AdapterError):
            self.adapter(failed).execute('spawn_reward', {'reward': 'Money', 'requestId': 'once'})
        restarted = FixtureTransport()
        adapter = self.adapter(restarted)
        with self.assertRaises(AdapterError) as raised:
            adapter.execute('set_rerolls', {'amount': 99, 'requestId': 'later'})
        self.assertEqual(raised.exception.code, 'outcome_unknown')
        self.assertEqual(restarted.calls, [], 'backend restart submitted a mutation after unknown outcome')
        self.assertEqual(adapter.state['status'], 'restart_required')
        self.assertEqual(adapter.state['recovery']['method'], 'spawn_reward')

    def test_mailbox_bootstrap_listener_failure_falls_back_after_release(self):
        pid = os.getpid()
        target = LocatedTarget(pid, Path('/synthetic/game'), Path('/synthetic'))
        identity = Mock(return_value='birth-A')
        journal = self.context.data_dir / 'runtime-recovery.json'
        rendezvous = Mock()
        rendezvous.ping.return_value = None
        rendezvous.socket_path = self.context.data_dir / 'rendezvous.sock'
        released = {'pid': None, 'cleanupPending': False, 'pendingResumePid': None, 'tainted': False}

        def request(method, params, **options):
            if method == 'hello':
                return {'result': {'protocolVersion': 1}}
            if method == 'transport.bootstrap_mailbox':
                self.assertTrue(journal.exists(), 'bootstrap was not journaled')
                self.assertTrue(options['outcome_unknown_on_loss'])
                return {
                    'error': {'code': 'rendezvous_unavailable', 'diagnostic': 'could not bind socket'},
                    'state': released,
                }
            self.assertEqual(method, 'transport.attach')
            self.assertEqual(params, {'pid': pid})
            self.assertFalse(journal.exists(), 'legacy attach preceded retirement of the known error')
            return {'result': True, 'state': {**released, 'pid': pid}}

        sidecar = Mock(started=True, terminal=False, request=Mock(side_effect=request))
        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch('games.hades2.adapter.preparation.compatibility',
                  return_value={'version': 'test', 'steam_build': 'fixture'}),
            patch.object(transport_client, 'process_identity', identity),
            patch.object(transport_client.Hades2LuaTransport, '_rendezvous_client', return_value=rendezvous),
            patch.object(transport_client._LLDBWorkerClient, '_make_sidecar', return_value=sidecar),
        ):
            transport = transport_client.Hades2LuaTransport()
            adapter = self.adapter(transport, identity=identity)
            reply = adapter.dispatch('connect', {'probeRuntime': False}, 'connect-legacy')
        self.assertTrue(reply['connected'])
        self.assertEqual(transport.pid, pid)
        self.assertFalse(transport.tainted)
        self.assertFalse(journal.exists())
        self.assertEqual([call.args[0] for call in sidecar.request.call_args_list], [
            'hello', 'transport.bootstrap_mailbox', 'transport.attach',
        ])
        rendezvous.install_slot.assert_not_called()

    def test_mailbox_bootstrap_receipt_loss_blocks_connect_until_new_process_identity(self):
        pid = os.getpid()
        target = LocatedTarget(pid, Path('/synthetic/game'), Path('/synthetic'))
        identity = Mock(return_value='birth-A')
        journal = self.context.data_dir / 'runtime-recovery.json'
        rendezvous = Mock(socket_path=self.context.data_dir / 'rendezvous.sock')
        rendezvous.ping.return_value = None
        rendezvous.install_slot.return_value = (MGT_RDV_OK, '')
        attempts = []

        def make_sidecar(lose_reply):
            def request(method, params, **options):
                if method == 'hello':
                    return {'result': {'protocolVersion': 1}}
                self.assertEqual(method, 'transport.bootstrap_mailbox')
                self.assertEqual(params['pid'], pid)
                self.assertEqual(params['processIdentity'], identity.return_value)
                self.assertTrue(options['outcome_unknown_on_loss'])
                pending = json.loads(journal.read_text())
                self.assertEqual(pending['identity'], identity.return_value)
                self.assertEqual([(row['method'], row['outcome']) for row in pending['requests']],
                                 [(method, 'unknown')])
                attempts.append(identity.return_value)
                if lose_reply:
                    raise SidecarTerminalError('bootstrap reply lost', outcome_unknown=True)
                return {'result': True, 'state': {'pid': None, 'cleanupPending': False, 'pendingResumePid': None, 'tainted': False}}

            return Mock(started=True, terminal=False, request=Mock(side_effect=request))

        failed, fresh = make_sidecar(lose_reply=True), make_sidecar(lose_reply=False)
        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch('games.hades2.adapter.preparation.compatibility',
                  return_value={'version': 'test', 'steam_build': 'fixture'}),
            patch.object(transport_client, 'process_identity', identity),
            patch.object(transport_client.Hades2LuaTransport, '_rendezvous_client', return_value=rendezvous),
            patch.object(transport_client._LLDBWorkerClient, '_make_sidecar', side_effect=[failed, fresh]),
            patch.object(transport_client, 'Hades2CommandMailbox') as mailbox,
        ):
            adapter = self.adapter(transport_client.Hades2LuaTransport(), identity=identity)
            connect = {'probeRuntime': False, 'recoverLostAttach': True}
            # The target can change between adapter admission and the direct
            # transport's birth-token probe. No request may cross that gap.
            with patch.object(transport_client, 'process_identity', return_value='raced-birth'):
                with self.assertRaises(AdapterError) as raced:
                    adapter.dispatch('connect', connect, 'changed-before-bootstrap')
            self.assertEqual(raced.exception.code, 'disconnected')
            self.assertFalse(journal.exists())
            failed.request.assert_not_called()

            with self.assertRaises(AdapterError) as lost:
                adapter.dispatch('connect', connect, 'lost')
            self.assertEqual(lost.exception.code, 'outcome_unknown')
            self.assertEqual(adapter.state['status'], 'restart_required')
            stored = journal.read_bytes()

            restarted = self.adapter(transport_client.Hades2LuaTransport(), identity=identity)
            with self.assertRaises(AdapterError) as blocked:
                restarted.dispatch('connect', connect, 'same-process')
            self.assertEqual(blocked.exception.code, 'restart_required')
            self.assertEqual(attempts, ['birth-A'])
            self.assertEqual(journal.read_bytes(), stored)
            fresh.request.assert_not_called()
            rendezvous.install_slot.assert_not_called()

            # Reuse the numeric PID to demonstrate that the birth token is
            # what retires uncertainty from the previous game lifetime.
            identity.return_value = 'birth-B'
            reply = restarted.dispatch('connect', connect, 'new-process')
            self.assertTrue(reply['connected'])
            self.assertEqual(attempts, ['birth-A', 'birth-B'])
            self.assertFalse(journal.exists())
            rendezvous.install_slot.assert_called_once_with(mailbox.return_value)

    def test_host_observation_keeps_unknown_receipt_without_runtime_work(self):
        transport = FixtureTransport(observation(health=37))
        adapter = self.adapter(transport, identity=lambda pid: 'original')
        adapter.observe_runtime()
        transport.result = AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric')
        with self.assertRaises(AdapterError):
            adapter.execute('spawn_reward', {'reward': 'Money', 'requestId': 'uncertain'})
        journal = self.context.data_dir / 'runtime-recovery.json'
        stored = journal.read_bytes()
        transport.calls.clear()
        target = LocatedTarget(transport.pid, Path('/synthetic/game'), Path('/synthetic'))

        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch('games.hades2.adapter.preparation.compatibility', side_effect=AssertionError('prepared runtime')),
        ):
            state = adapter.dispatch('observe_status', {}, 'observe')
            self.assertEqual(state['pid'], target.pid)
            self.assertEqual(state['health'], 37)
            self.assertEqual(state['status'], 'restart_required')
            self.assertEqual(state['recovery']['outcome'], 'unknown')
            self.assertEqual(state['recovery']['requestId'], 'uncertain')
            self.assertNotIn('receipt', state['recovery'])
            self.assertFalse({'lastAction', 'applied', 'actionOutcome'} & state.keys())
            with self.assertRaises(AdapterError):
                adapter.execute('set_rerolls', {'amount': 2, 'requestId': 'blocked'})
            self.assertEqual(transport.calls, [])
            self.assertEqual(journal.read_bytes(), stored)
            restarted_transport = FixtureTransport()
            restarted = self.adapter(restarted_transport, identity=lambda pid: 'original')
            snapshot = restarted.dispatch('observe_status', {}, 'after-worker-restart')
            self.assertEqual(snapshot['recovery']['outcome'], 'unknown')
            self.assertFalse(snapshot['connected'])
            self.assertEqual(restarted_transport.calls, [])

        replacement = target._replace(pid=target.pid + 1)
        with patch('games.hades2.adapter.locate_target', return_value=replacement):
            fresh = adapter.dispatch('observe_status', {}, 'replacement')
        self.assertEqual(fresh['pid'], replacement.pid)
        self.assertEqual(fresh['status'], 'disconnected')
        self.assertNotIn('health', fresh)
        self.assertIsNone(fresh['recovery'])
        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch.object(adapter.recovery, 'identity_provider', return_value='replacement-with-reused-pid'),
        ):
            reused_pid = adapter.dispatch('observe_status', {}, 'reused-pid')
        self.assertEqual(reused_pid['pid'], target.pid)
        self.assertEqual(reused_pid['status'], 'disconnected')
        self.assertNotIn('health', reused_pid)
        self.assertIsNone(reused_pid['recovery'])
        self.assertFalse(reused_pid['hasCurrentRuntimeObservations'])
        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch.object(adapter.recovery, 'identity_provider', return_value=None),
        ):
            unverified = adapter.dispatch('observe_status', {}, 'unverified')
        self.assertEqual(unverified['recovery']['outcome'], 'unknown')
        self.assertNotIn('health', unverified)
        self.assertFalse(unverified['hasCurrentRuntimeObservations'])
        self.assertEqual(journal.read_bytes(), stored)

    def test_failed_host_observation_does_not_return_an_earlier_action_receipt(self):
        receipt = {'requestId': 'earlier', 'command': 'open_sell_traits', 'outcome': 'completed', 'duplicate': False}
        transport = FixtureTransport(observation(lastAction=receipt))
        adapter = self.adapter(transport, identity=lambda pid: 'original')
        adapter.execute('open_sell_traits', {'requestId': 'earlier'})
        transport.result = AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric')
        with self.assertRaises(AdapterError):
            adapter.execute('spawn_reward', {'reward': 'Money', 'requestId': 'uncertain'})
        self.assertEqual(adapter.state['lastAction'], receipt)
        transport.calls.clear()
        router = JsonlRequestRouter(adapter)

        with (
            patch('games.hades2.adapter.locate_target', side_effect=AmbiguousTargetError('fixture')),
            self.assertLogs(level='ERROR'),
        ):
            reply = router.handle({'id': 'failed-observation', 'command': 'observe_status'})

        self.assertFalse(reply['ok'])
        self.assertEqual(reply['error']['presentation'], 'hades2.error.multipleProcesses')
        self.assertNotIn('state', reply)
        self.assertEqual(adapter.state_for_error()['recovery']['outcome'], 'unknown')
        self.assertEqual(transport.calls, [])

    def test_host_observation_reconciles_runtime_image_refusal_lifetime(self):
        transport = FixtureTransport()
        adapter = self.adapter(transport, identity=lambda pid: 'birth-A')
        target = LocatedTarget(4242, Path('/synthetic/game'), Path('/synthetic'))
        adapter._runtime_image_refusal = ProcessLifetime(target.pid, 'birth-A')

        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch.object(adapter.recovery, 'identity_provider', return_value='birth-A'),
        ):
            same = adapter.dispatch('observe_status', {}, 'same-image-lifetime')
        self.assertTrue(same['runtimeImageRequired'])

        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch.object(adapter.recovery, 'identity_provider', return_value=None),
        ):
            unknown = adapter.dispatch('observe_status', {}, 'unknown-image-lifetime')
        self.assertTrue(unknown['runtimeImageRequired'])
        self.assertIsNotNone(adapter._runtime_image_refusal)

        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch.object(adapter.recovery, 'identity_provider', return_value='birth-B'),
        ):
            replacement = adapter.dispatch('observe_status', {}, 'replacement-image-lifetime')
        self.assertFalse(replacement['runtimeImageRequired'])
        self.assertEqual(adapter._runtime_image_refusal, ProcessLifetime(target.pid, 'birth-A'))
        self.assertEqual(transport.calls, [])

    def test_post_execution_journal_read_failure_survives_backend_restart(self):
        recovery_path = self.context.data_dir / 'runtime-recovery.json'
        returned = False
        read_failures = 0

        def complete_action():
            nonlocal returned
            returned = True
            return observation(requestId='once', actionOutcome='completed', applied=True)

        transport = FixtureTransport(complete_action)
        adapter = self.adapter(transport, identity=lambda pid: 'birth-A')
        original_read = Path.read_text

        def fail_first_post_execution_read(path, *args, **kwargs):
            nonlocal read_failures
            if path == recovery_path and returned and read_failures == 0:
                read_failures += 1
                raise OSError('fixture transient journal read after game execution')
            return original_read(path, *args, **kwargs)

        with patch.object(Path, 'read_text', fail_first_post_execution_read):
            with self.assertRaises(AdapterError) as failed:
                adapter.execute('spawn_reward', {'reward': 'Money', 'requestId': 'once'})
        self.assertEqual(read_failures, 1)
        self.assertEqual(len(transport.calls), 1)
        with self.subTest('durable record retained'):
            self.assertTrue(recovery_path.exists(), 'post-execution read failure discarded the pending action')

        restarted_transport = FixtureTransport()
        restarted = self.adapter(restarted_transport, identity=lambda pid: 'birth-A')
        with self.assertRaises(AdapterError) as blocked:
            restarted.execute('set_rerolls', {'amount': 99, 'requestId': 'must-not-run'})
        self.assertEqual(blocked.exception.code, 'outcome_unknown')
        self.assertEqual(restarted_transport.calls, [], 'backend restart submitted a mutation after the read failure')
        self.assertEqual(failed.exception.code, 'outcome_unknown')
        self.assertTrue(transport.tainted)
        self.assertEqual(restarted.state['recovery']['outcome'], 'unknown')
        self.assertEqual(restarted.state['recovery']['method'], 'spawn_reward')
        self.assertEqual(restarted.state['recovery']['requestId'], 'once')
        self.assertIsNone(restarted.state['recovery']['receipt'])

    def test_confirmed_action_is_distinct_after_backend_restart(self):
        def lose_acknowledgement():
            raise OSError('connection failed after the action receipt was decoded')

        transport = FixtureTransport(observation(
            requestId='once', applied=True, actionOutcome='completed',
        ), acknowledge=lose_acknowledgement)
        with self.assertRaises(ResidentConnectionError):
            self.adapter(transport).execute('spawn_reward', {'reward': 'Money', 'requestId': 'once'})
        restarted = self.adapter(FixtureTransport())
        self.assertEqual(restarted.state.get('recovery', {}).get('outcome'), 'confirmed')
        self.assertEqual(restarted.state['recovery']['method'], 'spawn_reward')
        self.assertEqual(restarted.state['recovery']['requestId'], 'once')

    def test_crash_during_request_is_already_durable(self):
        class BackendExit(BaseException):
            pass

        def crash():
            raise BackendExit()

        transport = FixtureTransport(crash)
        with self.assertRaises(BackendExit):
            self.adapter(transport).execute('spawn_reward', {'requestId': 'once'})
        restarted = FixtureTransport()
        with self.assertRaises(AdapterError) as raised:
            self.adapter(restarted).observe_runtime()
        self.assertEqual(raised.exception.code, 'outcome_unknown')
        self.assertEqual(restarted.calls, [])

    def test_crash_during_ack_retains_confirmed_receipt(self):
        class BackendExit(BaseException):
            pass

        def crash():
            raise BackendExit()

        transport = FixtureTransport(observation(actionOutcome='completed'), acknowledge=crash)
        with self.assertRaises(BackendExit):
            self.adapter(transport).execute('spawn_reward', {'requestId': 'once'})
        restarted = self.adapter(FixtureTransport())
        self.assertEqual(restarted.state['recovery']['outcome'], 'confirmed')
        self.assertEqual(restarted.state['recovery']['receipt']['actionOutcome'], 'completed')

    def test_only_positive_new_lifetime_retires_unknown(self):
        failed = FixtureTransport(AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric'))
        with self.assertRaises(AdapterError):
            self.adapter(failed, identity=lambda pid: 'birth-A').execute('spawn_reward', {})
        original = (self.context.data_dir / 'runtime-recovery.json').read_bytes()
        for identity in ('birth-A', None, '', '  ', 'birth-A\nbirth-B'):
            restarted = FixtureTransport()
            with self.assertRaises(AdapterError):
                self.adapter(restarted, identity=lambda pid: identity).observe_runtime()
            self.assertEqual(restarted.calls, [])
            self.assertEqual((self.context.data_dir / 'runtime-recovery.json').read_bytes(), original)
        replacement = FixtureTransport()
        self.adapter(replacement, identity=lambda pid: 'birth-B').observe_runtime()
        self.assertEqual(len(replacement.calls), 1)
        self.assertFalse((self.context.data_dir / 'runtime-recovery.json').exists())

    def test_backend_timezone_change_cannot_release_the_same_process(self):
        with patch.dict(os.environ, {'TZ': 'UTC', 'LC_ALL': 'C'}):
            transport = FixtureTransport(AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric'))
            with self.assertRaises(AdapterError):
                self.adapter(transport).execute('spawn_reward', {'requestId': 'once'})
        path = self.context.data_dir / 'runtime-recovery.json'
        before = path.read_bytes()
        with patch.dict(os.environ, {'TZ': 'America/Los_Angeles', 'LC_ALL': 'C'}):
            restarted = FixtureTransport()
            with self.assertRaises(AdapterError):
                self.adapter(restarted).execute('spawn_reward', {'requestId': 'must-not-run'})
        self.assertEqual(restarted.calls, [])
        self.assertEqual(path.read_bytes(), before)

    def test_late_old_reply_cannot_clear_new_lifetime(self):
        new_transport = FixtureTransport(AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric'))

        def reply_after_replacement():
            with self.assertRaises(AdapterError):
                self.adapter(new_transport, identity=lambda pid: 'birth-B').execute('spawn_reward', {'requestId': 'new'})
            return observation(actionOutcome='completed')

        old_transport = FixtureTransport(reply_after_replacement)
        with self.assertRaises(AdapterError):
            self.adapter(old_transport, identity=lambda pid: 'birth-A').execute('spawn_reward', {'requestId': 'old'})
        restored = self.adapter(FixtureTransport(), identity=lambda pid: 'birth-B')
        self.assertEqual(restored.state['recovery']['requestId'], 'new')
        self.assertEqual(restored.state['recovery']['outcome'], 'unknown')
        with self.assertRaises(AdapterError):
            restored.observe_runtime()

    def test_late_reply_terminalizes_superseded_session(self):
        def reply_after_replacement():
            self.adapter(FixtureTransport(), identity=lambda pid: 'birth-B').observe_runtime()
            return observation(actionOutcome='completed')

        transport = FixtureTransport(reply_after_replacement)
        adapter = self.adapter(transport, identity=lambda pid: 'birth-A')
        with self.assertRaises(AdapterError):
            adapter.execute('spawn_reward', {'requestId': 'old'})
        transport.result = observation()
        with self.assertRaises(AdapterError):
            adapter.execute('spawn_reward', {'requestId': 'stale-again'})
        self.assertEqual(len(transport.calls), 1, 'superseded session crossed a new game boundary')

    def test_confirmed_recovery_reapplies_only_durable_settings_after_ready(self):
        def lost_ack():
            raise OSError('receipt release lost')

        with self.assertRaises(ResidentConnectionError):
            self.adapter(FixtureTransport(observation(actionOutcome='completed'), lost_ack)).execute(
                'spawn_reward', {'reward': 'Money', 'requestId': 'never-replay'})
        desired = Hades2PreferenceStore.defaults()
        desired.update(invincibility=True, gameSpeed=2.0)
        Hades2PreferenceStore(self.context.data_dir / 'desired-state.json').save(desired)
        transport = FixtureTransport(AdapterError('waiting', 'hades2.error.notConnected'))
        adapter = self.adapter(transport)
        with self.assertRaises(AdapterError) as waiting:
            adapter.execute('status', {})
        self.assertEqual(waiting.exception.code, 'waiting')
        self.assertEqual(len(transport.calls), 1)
        self.assertEqual(transport.speed.calls, [])
        self.assertEqual(adapter.state['recovery']['outcome'], 'confirmed')
        transport.result = observation()
        recovered = adapter.dispatch('status', {}, 'ready-status')
        self.assertTrue(any('observeBatch' in source for source in transport.calls))
        self.assertTrue(any('invincibility' in source for source in transport.calls))
        self.assertEqual(transport.speed.calls, [('set', 2.0)])
        self.assertFalse(any('never-replay' in source or '__MacGamingTrainerV1.observe("spawn_reward",' in source
                             for source in transport.calls))
        self.assertIn('recovery', recovered, 'full status snapshot did not clear the previous recovery notice')
        self.assertIsNone(recovered['recovery'])

    def test_resident_cleanup_restart_stop_survives_backend_restart(self):
        transport = FixtureTransport(AdapterError(
            'lua_error', 'MGT_RESIDENT_RESTART_REQUIRED: previous resident cleanup failed'))
        with self.assertRaises(AdapterError) as raised:
            self.adapter(transport).observe_runtime()
        self.assertEqual(raised.exception.code, 'restart_required')
        restarted = FixtureTransport()
        with self.assertRaises(AdapterError):
            self.adapter(restarted).execute('spawn_reward', {})
        self.assertEqual(restarted.calls, [])

    def test_status_decode_failure_blocks_after_restart(self):
        with self.assertRaises(AdapterError):
            self.adapter(FixtureTransport('{broken')).observe_runtime()
        transport = FixtureTransport()
        with self.assertRaises(AdapterError):
            self.adapter(transport).observe_runtime()
        self.assertEqual(transport.calls, [])

    def test_unbound_speed_keeps_connected_status_and_cold_restore_usable(self):
        target = LocatedTarget(4242, Path('/synthetic/game'), Path('/synthetic'))
        toggle = ('set_feature', {'feature': 'invincibility', 'value': True})

        def resident_reply(resident, call):
            if call['kind'] == 'reconcile':
                self.assertEqual(call['batch'], [toggle])
                resident.payload['desiredFeatures']['invincibility'] = True
                resident.payload['activeFeatures']['invincibility'] = True

        def backend():
            defaults = Hades2PreferenceStore.defaults()
            payload = observation(
                runtimeDiagnostics={}, desiredFeatures={key: defaults[key] for key in TOGGLES},
                damageMultiplier=defaults['damageMultiplier'], moneyMultiplier=defaults['moneyMultiplier'],
                resourceMultiplier=defaults['resourceMultiplier'], boonRarity=defaults['boonRarity'],
            )
            resident = FakeResidentSession(payload=payload, handler=resident_reply, pid=None)
            speed = FakeTimeWarpController()
            speed.set_speed = Mock(side_effect=ProcessTimeWarpController._install_error(-3))
            adapter = Hades2Adapter(
                context=self.context, resident_session=resident, time_warp_controller=speed,
                identity=lambda pid: 'birth-A',
            )
            return adapter, resident, speed

        def assert_pending(state):
            self.assertTrue(state['connected'])
            self.assertEqual(state['status'], 'ready')
            self.assertIsNone(state['recovery'])
            self.assertEqual(state['gameSpeed'], 2.5)
            self.assertFalse(state['activeFeatures']['gameSpeed'])
            self.assertEqual(state['runtimeDiagnostics']['gameSpeedAppliedValue'], 1.0)
            self.assertEqual(state['featureErrorPresentations']['gameSpeed'], {
                'presentation': 'host.timeWarp.error.unsupportedImports', 'arguments': [],
            })

        with (
            patch('games.hades2.adapter.locate_target', return_value=target),
            patch('games.hades2.adapter.preparation.compatibility',
                  return_value={'version': 'test', 'steam_build': 'fixture'}),
        ):
            adapter, resident, speed = backend()
            resident.payload['capabilities']['setFeature'] = False
            state = dict(adapter.dispatch('connect', {}, 'connect'))
            state.update(adapter.dispatch('set_desired', {'feature': 'gameSpeed', 'value': 2.5}, 'speed'))
            assert_pending(state)
            speed.set_speed.assert_called_once_with(2.5)
            adapter.dispatch('set_desired', {'feature': 'invincibility', 'value': True}, 'toggle')
            resident.payload['capabilities']['setFeature'] = True
            refreshed = adapter.dispatch('status', {}, 'refresh')
            assert_pending(refreshed)
            self.assertTrue(refreshed['activeFeatures']['invincibility'])
            self.assertTrue(adapter.preference_dirty)

            # A fresh backend restores both settings from disk, not the prior
            # session's optimistic public state or its cached speed error.
            restored, resident, speed = backend()
            connected = dict(restored.dispatch('connect', {}, 'cold'))
            assert_pending(connected)
            speed.set_speed.assert_called_once_with(2.5)
            self.assertTrue(connected['activeFeatures']['invincibility'])
            self.assertTrue(restored.preference_dirty)
            connected.update(restored.dispatch('set_desired', {'feature': 'gameSpeed', 'value': 1.0}, 'reset'))
            self.assertNotIn('gameSpeed', connected['featureErrorPresentations'])
            self.assertEqual(connected['gameSpeed'], 1.0)
            self.assertTrue(connected['activeFeatures']['invincibility'])
            self.assertTrue(restored.preferences['invincibility'])
            self.assertEqual(speed.calls, [('reset', 1.0)])
            restored.dispatch('status', {}, 'after-reset')
            self.assertFalse(restored.preference_dirty)
            speed.set_speed.assert_called_once_with(2.5)

    def test_uncertain_speed_restore_never_crosses_the_lua_mutation_boundary(self):
        for failure in ('partial', 'unknown', 'tainted', 'lost'):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as temporary:
                context = hades2_adapter_context(temporary)
                Hades2PreferenceStore(context.data_dir / 'desired-state.json').save(
                    {'gameSpeed': 2.5, 'invincibility': True},
                )
                transport = FixtureTransport()
                adapter = Hades2Adapter(context=context, transport=transport, identity=lambda pid: 'birth-A')

                def fail_install(value):
                    if failure == 'partial':
                        raise ProcessTimeWarpController._install_error(-7)
                    if failure == 'unknown':
                        raise AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric')
                    if failure == 'tainted':
                        transport.tainted = True
                    else:
                        transport.pid = None
                    raise ProcessTimeWarpController._install_error(-3)

                transport.speed.set_speed = Mock(side_effect=fail_install)
                with self.assertRaises(AdapterError) as raised:
                    adapter.dispatch('status', {}, 'refresh')
                self.assertEqual(len(transport.calls), 1, 'Lua replay ran after losing native target trust')
                transport.speed.set_speed.assert_called_once_with(2.5)
                if failure == 'lost':
                    self.assertEqual(raised.exception.code, 'disconnected')
                    self.assertFalse(adapter.state['connected'])
                    continue
                self.assertIsNotNone(adapter.state['recovery'])
                restarted = FixtureTransport()
                restored = Hades2Adapter(context=context, transport=restarted, identity=lambda pid: 'birth-A')
                with self.assertRaises(AdapterError):
                    restored.dispatch('status', {}, 'retry')
                self.assertEqual(restarted.calls, [])
                self.assertEqual(restarted.speed.calls, [])

    def test_time_warp_unknown_survives_backend_restart(self):
        transport = FixtureTransport()
        adapter = self.adapter(transport)
        adapter.observe_runtime()
        transport.speed.error = AdapterError('outcome_unknown', 'hades2.error.outcomeUnknownGeneric')
        adapter.set_desired('gameSpeed', 2.0)
        restarted = FixtureTransport()
        with self.assertRaises(AdapterError):
            self.adapter(restarted).execute('status', {})
        self.assertEqual(restarted.calls, [])

    def test_native_speed_query_unknown_survives_backend_restart(self):
        for code in ('outcome_unknown', 'resume_failed'):
            with self.subTest(code=code), tempfile.TemporaryDirectory() as temporary:
                context = hades2_adapter_context(temporary)
                transport = FixtureTransport()
                query_calls = []

                def lose_query():
                    query_calls.append('query')
                    transport.tainted = True
                    raise AdapterError(code, 'host.timeWarp.error.outcomeUnknown')

                transport.speed.current_speed = lose_query
                adapter = Hades2Adapter(context=context, transport=transport, identity=lambda pid: 'birth-A')
                with self.assertRaises(AdapterError):
                    adapter.observe_runtime()
                restarted = FixtureTransport()
                restored = Hades2Adapter(context=context, transport=restarted, identity=lambda pid: 'birth-A')
                with self.assertRaises(AdapterError):
                    restored.observe_runtime()
                self.assertEqual(restarted.calls, [], 'backend restart repeated an unknown native speed query')
                self.assertEqual(query_calls, ['query'])
                self.assertEqual(restored.state['recovery']['method'], 'time_warp.current_speed')
                self.assertEqual(restored.state['recovery']['outcome'], 'unknown')

    def test_native_speed_query_crash_is_already_durable(self):
        class BackendExit(BaseException):
            pass

        transport = FixtureTransport()

        def crash_query():
            raise BackendExit()

        transport.speed.current_speed = crash_query
        with self.assertRaises(BackendExit):
            self.adapter(transport).observe_runtime()
        restarted = FixtureTransport()
        with self.assertRaises(AdapterError):
            self.adapter(restarted).observe_runtime()
        self.assertEqual(restarted.calls, [])

    def test_native_speed_query_confirmation_survives_retirement_failure(self):
        transport = FixtureTransport()
        adapter = self.adapter(transport)
        original_complete = adapter.recovery.complete
        queried = False

        def current_speed():
            nonlocal queried
            queried = True
            return 1.0

        def fail_query_retirement(pending):
            if queried:
                raise AdapterError('recovery_failed', 'hades2.error.recoveryFailed')
            original_complete(pending)

        transport.speed.current_speed = current_speed
        with patch.object(adapter.recovery, 'complete', fail_query_retirement):
            with self.assertRaises(AdapterError):
                adapter.observe_runtime()
        restored = self.adapter(FixtureTransport())
        self.assertEqual(restored.state['recovery']['method'], 'time_warp.current_speed')
        self.assertEqual(restored.state['recovery']['outcome'], 'confirmed')
        self.assertEqual(restored.state['recovery']['receipt']['gameSpeed'], 1.0)

    def test_post_execution_cleanup_failure_keeps_uncertainty(self):
        for code in ('resume_failed', 'process_timeout', 'stop_failed'):
            with self.subTest(code=code), tempfile.TemporaryDirectory() as temporary:
                context = hades2_adapter_context(temporary)
                transport = FixtureTransport()

                def cleanup_failure():
                    transport.tainted = True
                    raise AdapterError(code, 'hades2.error.resumeUnverified')

                transport.result = cleanup_failure
                adapter = Hades2Adapter(context=context, transport=transport)
                with self.assertRaises(AdapterError):
                    adapter.execute('spawn_reward', {'requestId': 'ran-before-cleanup'})
                restarted = FixtureTransport()
                with self.assertRaises(AdapterError) as raised:
                    Hades2Adapter(context=context, transport=restarted).execute('spawn_reward', {})
                self.assertEqual(raised.exception.code, 'outcome_unknown')
                self.assertEqual(restarted.calls, [])

    def test_time_warp_cleanup_failure_keeps_uncertainty(self):
        transport = FixtureTransport()
        adapter = self.adapter(transport)
        adapter.observe_runtime()

        def cleanup_failure(value):
            transport.tainted = True
            raise AdapterError('resume_failed', 'hades2.error.resumeUnverified')

        transport.speed.set_speed = cleanup_failure
        adapter.set_desired('gameSpeed', 2.0)
        restarted = FixtureTransport()
        with self.assertRaises(AdapterError):
            self.adapter(restarted).execute('status', {})
        self.assertEqual(restarted.calls, [])

    def test_time_warp_confirmed_result_survives_journal_retirement_failure(self):
        transport = FixtureTransport()
        adapter = self.adapter(transport)
        adapter.observe_runtime()
        original_unlink = Path.unlink
        recovery_path = self.context.data_dir / 'runtime-recovery.json'

        def fail_recovery_retirement(path, *args, **kwargs):
            if path == recovery_path:
                raise OSError('fixture retirement failure')
            return original_unlink(path, *args, **kwargs)

        with patch.object(Path, 'unlink', fail_recovery_retirement):
            result = adapter.set_desired('gameSpeed', 2.0)
        self.assertEqual(transport.speed.speed, 2.0)
        self.assertEqual(result['status'], 'restart_required')
        self.assertEqual(result['recovery']['outcome'], 'confirmed')
        self.assertEqual(self.adapter(FixtureTransport()).state['recovery']['outcome'], 'confirmed')

    def test_late_time_warp_error_closes_the_superseded_session(self):
        transport = FixtureTransport()
        adapter = self.adapter(transport, identity=lambda pid: 'birth-A')
        adapter.observe_runtime()

        def stale_failure(value):
            self.adapter(FixtureTransport(), identity=lambda pid: 'birth-B').observe_runtime()
            raise AdapterError('time_warp_set_failed', 'hades2.error.notConnected')

        transport.speed.set_speed = stale_failure
        adapter.set_desired('gameSpeed', 2.0)
        calls = []
        transport.speed.set_speed = lambda value: calls.append(value) or value
        adapter.set_desired('gameSpeed', 3.0)
        self.assertEqual(calls, [], 'superseded Time Warp session crossed another mutation boundary')

    def test_future_schema_and_corruption_are_preserved(self):
        path = self.context.data_dir / 'runtime-recovery.json'
        path.parent.mkdir(parents=True, exist_ok=True)
        for content in ('{"schemaVersion": 999}', '{broken'):
            path.write_text(content)
            transport = FixtureTransport()
            adapter = self.adapter(transport)
            with self.assertRaises(AdapterError) as raised:
                adapter.execute('status', {})
            self.assertEqual(raised.exception.code, 'recovery_failed')
            self.assertEqual(path.read_text(), content)
            self.assertEqual(transport.calls, [])


if __name__ == '__main__':
    unittest.main()
