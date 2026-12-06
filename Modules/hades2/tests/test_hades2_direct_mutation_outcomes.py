"""Direct resident mutations retain recovery when synthetic native work fails."""

import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError
from games.hades2 import resident_session
from games.hades2.adapter import Hades2Adapter
from games.hades2.recovery import Hades2RecoveryJournal
from games.hades2.resident_session import Hades2ResidentSession
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_resident_session_fakes import FakeTimeWarpController, hades2_adapter_context
from test_hades2_action_observation import MailboxTransport


class RecordedLuaTransport(LuaObservationTransport):
    def __init__(self):
        self.calls = 0
        super().__init__()

    def execute(self, source, **kwargs):
        self.calls += 1
        return super().execute(source, **kwargs)


class MailboxReplies:
    """Give the existing mailbox seam the synthetic resident's raw result."""
    def __init__(self, fixture):
        self.fixture = fixture
        self.pid = fixture.pid

    def alive(self):
        return self.fixture.alive()

    def execute(self, source, **kwargs):
        try:
            text = self.fixture.execute(source, **kwargs)
            ok = True
        except AdapterError as error:
            text = error.diagnostic or str(error)
            ok = False
        return json.dumps({'ok': ok, 'text': text})


class DirectMutationOutcomeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='mgt-direct-mutation-outcomes-')
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)
        localization = patch.object(resident_session, 'localize_catalog', side_effect=lambda payload: payload)
        localization.start()
        self.addCleanup(localization.stop)

    def connection(self, name, *, lifetime='fixture-birth-A', ready=True, mailbox=False):
        context = hades2_adapter_context(self.folder / name)
        fixture = RecordedLuaTransport()
        self.addCleanup(fixture.close)
        transport = MailboxTransport(MailboxReplies(fixture)) if mailbox else fixture
        identity = lambda _pid: lifetime
        recovery = Hades2RecoveryJournal(context.data_dir / 'runtime-recovery.json', identity=identity)
        session = Hades2ResidentSession(transport, bootstrap='', recovery=recovery)
        adapter = Hades2Adapter(context=context, resident_session=session,
                                time_warp_controller=FakeTimeWarpController(), identity=identity)
        if ready:
            adapter.execute('status', {})
        return SimpleNamespace(fixture=fixture, transport=transport, session=session,
                               recovery=recovery, adapter=adapter)

    @staticmethod
    def scalar(case, expression):
        # Read the disposable Lua process directly for evidence after its public
        # mutation boundary has correctly closed. This never opens a real game.
        return json.loads(case.fixture.execute('return tostring(' + expression + ')'))

    def assert_blocked_with_recovery(self, case):
        evidence = case.recovery.read()
        self.assertIsNotNone(evidence, 'uncertain mutation retired its recovery request')
        self.assertEqual(case.recovery.describe()['outcome'], 'unknown')
        calls = case.transport.calls
        with self.assertRaises(AdapterError) as blocked:
            case.adapter.execute('set_vital', {'vital': 'health', 'field': 'current', 'value': 60})
        self.assertIn(blocked.exception.code, ('outcome_unknown', 'restart_required'))
        self.assertEqual(case.transport.calls, calls, 'a blocked mutation crossed the resident boundary')
        self.assertEqual(case.recovery.read(), evidence, 'a blocked mutation changed the recovery evidence')

    def assert_unknown(self, case, operation):
        with self.assertRaises(AdapterError) as failed:
            operation()
        self.assertIn(failed.exception.code, ('outcome_unknown', 'restart_required'))
        self.assertTrue(case.transport.tainted)
        self.assert_blocked_with_recovery(case)

    def test_vital_refresh_failures_preserve_recovery_and_block_the_next_command(self):
        for vital, callback, value, mailbox in (
            ('mana', 'UpdateWeaponMana', 3, False),
            ('health', 'UpdateHealthUI', 40, False),
            ('mana', 'UpdateWeaponMana', 3, True),
        ):
            with self.subTest(vital=vital, mailbox=mailbox):
                case = self.connection(vital + str(mailbox), mailbox=mailbox)
                case.fixture.evaluate('''
                    fixtureRefreshCalls = 0
                    %s = function()
                      fixtureRefreshCalls = fixtureRefreshCalls + 1
                      error('fixture refresh failed after the scalar write')
                    end
                ''' % callback)
                self.assert_unknown(case, lambda: case.adapter.execute(
                    'set_vital', {'vital': vital, 'field': 'current', 'value': value}))
                self.assertEqual(self.scalar(case, 'CurrentRun.Hero.' + vital.capitalize()), value)
                self.assertEqual(self.scalar(case, 'fixtureRefreshCalls'), 1, 'native failure was replayed')

    def test_invalid_or_unsupported_vital_request_is_a_known_refusal(self):
        for refusal in ('invalid-value', 'missing-function'):
            with self.subTest(refusal=refusal):
                case = self.connection(refusal)
                if refusal == 'missing-function':
                    case.fixture.evaluate('UpdateWeaponMana = nil')
                    params = {'vital': 'mana', 'field': 'current', 'value': 3}
                else:
                    params = {'vital': 'health', 'field': 'max', 'value': 0}
                with self.assertRaises(AdapterError) as failed:
                    case.adapter.execute('set_vital', params)
                self.assertEqual(failed.exception.code, 'lua_error')
                self.assertFalse(case.transport.tainted)
                self.assertIsNone(case.recovery.read())
                self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Health'), 100)
                self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Mana'), 50)
                reply = case.adapter.execute('set_vital', {'vital': 'health', 'field': 'current', 'value': 40})
                self.assertEqual(reply['health'], 40)
                self.assertIsNone(case.recovery.read())

    def test_late_replay_failure_retains_the_effects_of_earlier_calls(self):
        case = self.connection('late-replay')
        case.fixture.evaluate('''
            fixtureHealthRefreshes, fixtureManaRefreshes = 0, 0
            UpdateHealthUI = function() fixtureHealthRefreshes = fixtureHealthRefreshes + 1 end
            UpdateWeaponMana = function()
              fixtureManaRefreshes = fixtureManaRefreshes + 1
              error('fixture second replay callback failed')
            end
        ''')
        self.assert_unknown(case, lambda: case.session.reconcile([
            ('set_vital', {'vital': 'health', 'field': 'current', 'value': 40}),
            ('set_vital', {'vital': 'mana', 'field': 'current', 'value': 3}),
        ]))
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Health'), 40)
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Mana'), 3)
        self.assertEqual(self.scalar(case, 'fixtureHealthRefreshes'), 1)
        self.assertEqual(self.scalar(case, 'fixtureManaRefreshes'), 1)

    def test_replay_refused_before_any_effect_can_be_followed_by_a_valid_batch(self):
        case = self.connection('refused-replay')
        with self.assertRaises(AdapterError) as failed:
            case.session.reconcile([
                ('set_vital', {'vital': 'health', 'field': 'max', 'value': 0}),
                ('set_vital', {'vital': 'mana', 'field': 'current', 'value': 3}),
            ])
        self.assertEqual(failed.exception.code, 'lua_error')
        self.assertFalse(case.transport.tainted)
        self.assertIsNone(case.recovery.read())
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Health'), 100)
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Mana'), 50)
        reply = case.session.reconcile([
            ('set_vital', {'vital': 'health', 'field': 'current', 'value': 40}),
            ('set_vital', {'vital': 'mana', 'field': 'current', 'value': 25}),
        ])
        self.assertEqual(reply.payload['health'], 40)
        self.assertEqual(reply.payload['mana'], 25)
        self.assertIsNone(case.recovery.read())

    def test_late_batch_validation_does_not_erase_an_earlier_mutation(self):
        case = self.connection('late-validation')
        self.assert_unknown(case, lambda: case.session.reconcile([
            ('set_vital', {'vital': 'health', 'field': 'current', 'value': 40}),
            ('set_vital', {'vital': 'mana', 'field': 'current', 'value': -1}),
        ]))
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Health'), 40)
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Mana'), 50)

    def test_counter_element_and_stat_native_failures_are_not_known_refusals(self):
        cases = (
            ('counter', 'set_counter', {'counter': 'spellCharge', 'value': 12}, '''
                UpdateSpellActiveStatus = function()
                  fixtureNativeCalls = fixtureNativeCalls + 1
                  error('fixture counter presentation failed')
                end
            ''', 'CurrentRun.SpellCharge', 12),
            ('element', 'set_element', {'element': 'Fire', 'amount': 4}, '''
                TraitElementData.Fire = {}
                CheckActivatedTraits = function()
                  fixtureNativeCalls = fixtureNativeCalls + 1
                  error('fixture element activation failed')
                end
            ''', 'CurrentRun.Hero.Elements.Fire', 4),
            ('stat', 'set_stat', {'stat': 'chargeSpeed', 'locked': True, 'value': 200}, '''
                RemovePlayerAttackSpecialChargeSpeed = function() end
                SetPlayerAttackSpecialChargeSpeed = function(_, multiplier)
                  fixtureNativeCalls = fixtureNativeCalls + 1
                  fixtureChargeSpeed = multiplier
                  error('fixture stat callback failed after native change')
                end
            ''', 'fixtureChargeSpeed', 2),
        )
        for name, command, params, setup, observed, expected in cases:
            with self.subTest(path=name):
                case = self.connection(name)
                case.fixture.evaluate('fixtureNativeCalls = 0\n' + setup)
                self.assert_unknown(case, lambda: case.adapter.execute(command, params))
                self.assertEqual(self.scalar(case, observed), expected)
                self.assertEqual(self.scalar(case, 'fixtureNativeCalls'), 1)

    def test_stat_release_failure_is_terminal_without_automatic_cleanup_retry(self):
        case = self.connection('stat-release')
        case.fixture.evaluate('''
            RemovePlayerAttackSpecialChargeSpeed = function() end
            SetPlayerAttackSpecialChargeSpeed = function() end
        ''')
        case.adapter.execute('set_stat', {'stat': 'chargeSpeed', 'locked': True, 'value': 200})
        case.fixture.evaluate('''
            fixtureReleaseCalls = 0
            RemovePlayerAttackSpecialChargeSpeed = function()
              fixtureReleaseCalls = fixtureReleaseCalls + 1
              error('fixture stat release failed')
            end
        ''')
        self.assert_unknown(case, lambda: case.adapter.execute(
            'set_stat', {'stat': 'chargeSpeed', 'locked': False}))
        self.assertEqual(self.scalar(case, 'fixtureReleaseCalls'), 1)

    def test_grasp_cache_refresh_failure_is_terminal_during_release_or_observation(self):
        for phase in ('release', 'observation'):
            with self.subTest(phase=phase):
                case = self.connection('grasp-' + phase)
                case.fixture.evaluate('''
                    fixtureGraspCalls = 0
                    GetMaxMetaUpgradeCost = function()
                      fixtureGraspCalls = fixtureGraspCalls + 1
                      GameState.MaxMetaUpgradeCostCache = 17
                      if fixtureGraspFailure then error('fixture grasp cache refresh failed') end
                      return 17
                    end
                ''')
                if phase == 'release':
                    case.adapter.execute('set_stat', {'stat': 'grasp', 'locked': True, 'value': 40})
                    self.assertEqual(self.scalar(case, 'GameState.MaxMetaUpgradeCostCache'), 40)
                case.fixture.evaluate('fixtureGraspCalls = 0; fixtureGraspFailure = true')
                if phase == 'release':
                    operation = lambda: case.adapter.execute('set_stat', {'stat': 'grasp', 'locked': False})
                else:
                    operation = lambda: case.adapter.execute('set_vital', {'vital': 'health', 'field': 'current', 'value': 40})
                self.assert_unknown(case, operation)
                self.assertEqual(self.scalar(case, 'GameState.MaxMetaUpgradeCostCache'), 17)
                self.assertEqual(self.scalar(case, 'fixtureGraspCalls'), 1)
                if phase == 'observation':
                    self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Health'), 40)
                case.fixture.evaluate('''
                    local observed = __MacGamingTrainerV1.dispatch('status', {})
                    assert(observed.runtimeOutcomeUnknown, 'terminal status lost grasp uncertainty')
                ''')
                self.assertEqual(self.scalar(case, 'fixtureGraspCalls'), 1,
                                 'terminal observation repeated the failed cache refresh')

    def test_callback_owner_replacement_cannot_confirm_the_original_mutation(self):
        case = self.connection('replacement-owner')
        case.fixture.evaluate('''
            fixtureOriginalHero = CurrentRun.Hero
            fixtureRefreshCalls = 0
            UpdateWeaponMana = function()
              fixtureRefreshCalls = fixtureRefreshCalls + 1
              local replacement = {}
              for key, value in pairs(fixtureOriginalHero) do replacement[key] = value end
              replacement.Mana = 77
              CurrentRun.Hero = replacement
            end
        ''')
        self.assert_unknown(case, lambda: case.adapter.execute(
            'set_vital', {'vital': 'mana', 'field': 'current', 'value': 3}))
        self.assertEqual(self.scalar(case, 'fixtureOriginalHero.Mana'), 3)
        self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Mana'), 77)
        self.assertEqual(self.scalar(case, 'fixtureRefreshCalls'), 1)

    def test_existing_action_receipt_checks_its_resource_owner_after_the_callback(self):
        case = self.connection('resource-owner')
        case.fixture.evaluate('''
            ResourceData.Money = {}
            GameState.Resources.Money = 10
            fixtureOriginalResources = GameState.Resources
            UpdateMoneyUI = function()
              GameState.Resources = { Money = 77 }
            end
        ''')
        self.assert_unknown(case, lambda: case.adapter.execute(
            'set_resource', {'resource': 'Money', 'amount': 50, 'requestId': 'resource-owner'}))
        self.assertEqual(self.scalar(case, 'fixtureOriginalResources.Money'), 50)
        self.assertEqual(self.scalar(case, 'GameState.Resources.Money'), 77)

    def test_observation_or_encoding_failure_keeps_a_confirmed_or_unknown_outcome(self):
        for phase in ('observation', 'encoding'):
            with self.subTest(phase=phase):
                case = self.connection(phase)
                case.fixture.evaluate('''
                    local M = __MacGamingTrainerV1
                    local fingerprint, encode = M.observationRetention.resourceFingerprint, M.json
                    M.observationRetention.resourceFingerprint = function(...)
                      if CurrentRun.Hero.Health == 40 and '%s' == 'observation' then
                        error('fixture observation failed after the scalar write')
                      end
                      return fingerprint(...)
                    end
                    M.json = function(value)
                      if type(value) == 'table' and value.__trainerObservation ~= nil
                          and value.health == 40 and '%s' == 'encoding' then
                        error('fixture encoding failed after the scalar write')
                      end
                      return encode(value)
                    end
                ''' % (phase, phase))
                with self.assertRaises(AdapterError) as failed:
                    case.adapter.execute('set_vital', {
                        'vital': 'health', 'field': 'current', 'value': 40, 'requestId': 'direct-observation',
                    })
                if failed.exception.code == 'action_observation_failed':
                    receipt = case.adapter.state_for_error()
                    self.assertEqual(receipt['actionOutcome'], 'completed')
                    self.assertEqual(receipt['lastAction']['requestId'], 'direct-observation')
                    self.assertEqual(receipt['lastAction']['command'], 'set_vital')
                    self.assertFalse(case.transport.tainted)
                    pending = case.recovery.describe()
                    self.assertTrue(pending is None or pending['outcome'] == 'confirmed')
                else:
                    self.assertIn(failed.exception.code, ('outcome_unknown', 'restart_required'))
                    self.assertTrue(case.transport.tainted)
                    self.assert_blocked_with_recovery(case)
                self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Health'), 40)

    def test_feature_install_and_status_reconciliation_preserve_partial_failure(self):
        for phase in ('feature', 'synchronize'):
            with self.subTest(phase=phase):
                case = self.connection(phase)
                case.fixture.evaluate('ManaDelta = function() end')
                if phase == 'synchronize':
                    case.adapter.execute('set_feature', {'feature': 'infiniteMana', 'value': True})
                case.fixture.evaluate('''
                    CurrentRun.Hero.Mana = 12
                    ManaDelta = function(delta, args)
                      fixtureNativeDelta = delta
                      fixtureNativeDeltaArgs = args
                      return 'native-delta', nil, 17
                    end
                    fixtureRefreshCalls = 0
                    UpdateWeaponMana = function()
                      fixtureRefreshCalls = fixtureRefreshCalls + 1
                      error('fixture feature refresh failed after refill')
                    end
                ''')
                operation = (case.adapter.observe_runtime if phase == 'synchronize' else
                             lambda: case.adapter.execute('set_feature', {'feature': 'infiniteMana', 'value': True}))
                self.assert_unknown(case, operation)
                self.assertEqual(self.scalar(case, 'CurrentRun.Hero.Mana'), 50)
                self.assertEqual(self.scalar(case, 'fixtureRefreshCalls'), 1)
                case.fixture.evaluate('''
                    fixtureDeltaArgs = { Fixture = true }
                    fixtureDeltaResult = table.pack(ManaDelta(-7, fixtureDeltaArgs))
                    assert(fixtureNativeDelta == -7, 'terminal mana hook suppressed native spending')
                    assert(fixtureNativeDeltaArgs == fixtureDeltaArgs, 'terminal mana hook rewrote native arguments')
                    assert(fixtureDeltaResult.n == 3 and fixtureDeltaResult[1] == 'native-delta'
                      and fixtureDeltaResult[2] == nil and fixtureDeltaResult[3] == 17,
                      'terminal mana hook changed the native return tuple')
                ''')
                self.assertEqual(self.scalar(case, 'fixtureRefreshCalls'), 1)

    def test_vital_lock_refresh_failure_retains_recovery(self):
        case = self.connection('vital-lock')
        case.fixture.evaluate('''
            fixtureRefreshCalls = 0
            UpdateWeaponMana = function()
              fixtureRefreshCalls = fixtureRefreshCalls + 1
              error('fixture refresh failed after lock acquisition')
            end
        ''')
        self.assert_unknown(case, lambda: case.adapter.execute('lock_vital', {'vital': 'mana', 'locked': True}))
        self.assertEqual(self.scalar(case, 'fixtureRefreshCalls'), 1)

    def test_fresh_session_requires_a_verified_new_process_lifetime(self):
        failed = self.connection('restart')
        failed.fixture.evaluate("UpdateWeaponMana = function() error('fixture refresh failure') end")
        self.assert_unknown(failed, lambda: failed.adapter.execute(
            'set_vital', {'vital': 'mana', 'field': 'current', 'value': 3}))
        evidence = failed.recovery.read()

        restarted = self.connection('restart', ready=False)
        self.assertFalse(restarted.transport.tainted)
        self.assert_blocked_with_recovery(restarted)
        self.assertEqual(restarted.transport.calls, 0, 'backend restart sent a resident request')
        self.assertEqual(restarted.recovery.read(), evidence)

        replacement = self.connection('restart', lifetime='fixture-birth-B')
        self.assertIsNone(replacement.recovery.read())
        self.assertEqual(self.scalar(replacement, 'CurrentRun.Hero.Mana'), 50,
                         'new-lifetime recovery replayed the uncertain direct edit')
        reply = replacement.adapter.execute('set_vital', {'vital': 'mana', 'field': 'current', 'value': 20})
        self.assertEqual(reply['mana'], 20)
        self.assertIsNone(replacement.recovery.read())


if __name__ == '__main__':
    unittest.main()
