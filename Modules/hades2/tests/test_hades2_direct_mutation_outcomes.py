"""Direct resident mutations close trust when synthetic native work fails."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from fixtures.reroll_base import HARNESS
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

RUNTIME_SOURCE = (ROOT / "Modules/hades2/runtime/hades.lua").read_text(encoding="utf-8")


def lua_string(value):
    return json.dumps(value, ensure_ascii=False)


def lua_value(value):
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return lua_string(value)
    if isinstance(value, list):
        return "{" + ", ".join(lua_value(item) for item in value) + "}"
    if isinstance(value, dict):
        return "{" + ", ".join(f"[{lua_string(str(k))}] = {lua_value(v)}" for k, v in value.items()) + "}"
    raise TypeError(f"Unsupported Lua value: {type(value).__name__}")


class LuaRuntimeError(RuntimeError):
    pass


class ResidentLuaProcess:
    """Isolated Lua 5.2 process loaded with the real Hades II resident script."""

    def __init__(self):
        fixture = HARNESS[: HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]
        fixture += r"""
UpdateHealthUI = function() end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
GetHeroMaxAvailableMana = function()
  return math.max(0, CurrentRun.Hero.MaxMana - (CurrentRun.Hero.ReservedMana or 0))
end
GetWeaponData = function() return {} end
GetManaSpendCost = function() return 20 end
for source in io.lines() do
  local fn, message = load(source)
  local ok, result = false, message
  if fn then ok, result = pcall(fn) end
  io.write(ok and tostring(result) or ("ERROR:" .. tostring(result)), "\n")
  io.flush()
end
"""
        self.temporary = tempfile.TemporaryDirectory(prefix="mgt-direct-mutation-")
        harness = Path(self.temporary.name) / "resident.lua"
        harness.write_text(fixture, encoding="utf-8")
        runtime = Path(self.temporary.name) / "runtime.lua"
        runtime.write_text(RUNTIME_SOURCE, encoding="utf-8")
        self.process = subprocess.Popen(
            [
                require_lua52("direct mutation outcomes"),
                str(harness),
                str(runtime),
                str(RESIDENT_DISPATCH_CONTRACT),
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

    def execute(self, source):
        self.process.stdin.write(f"return assert(load({lua_string(source)}))()\n")
        self.process.stdin.flush()
        result = self.process.stdout.readline().rstrip("\n")
        if result.startswith("ERROR:"):
            raise LuaRuntimeError(result[6:])
        if not result:
            raise AssertionError(self.process.stderr.read())
        return result

    def evaluate(self, source):
        self.execute(source + '\nreturn "ok"')

    def dispatch(self, command, params=None):
        raw = self.execute(
            f"return __MacGamingTrainerV1.json(__MacGamingTrainerV1.dispatch({lua_string(command)}, {lua_value(params or {})}))"
        )
        return json.loads(raw)

    def dispatch_observed(self, command, params=None):
        raw = self.execute(
            f"return __MacGamingTrainerV1.json(__MacGamingTrainerV1.observationRetention.run({lua_string(command)}, {lua_value(params or {})}, 'nonce-1', 0))"
        )
        return json.loads(raw)

    def scalar(self, expression):
        return json.loads(self.execute(f"return tostring({expression})"))

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=5)
        self.process.stdout.close()
        self.process.stderr.close()
        self.temporary.cleanup()


class DirectMutationOutcomeTests(unittest.TestCase):
    def spawn(self):
        lua = ResidentLuaProcess()
        self.addCleanup(lua.close)
        lua.dispatch("status", {"includeCatalogs": False})
        return lua

    def assert_terminal_unknown(self, lua, operation):
        with self.assertRaises(LuaRuntimeError) as failed:
            operation()
        self.assertIn("MGT_OUTCOME_UNKNOWN", str(failed.exception))
        self.assertTrue(lua.scalar("__MacGamingTrainerV1.terminalActionUnknown"))
        with self.assertRaises(LuaRuntimeError) as blocked:
            lua.dispatch("set_vital", {"vital": "health", "field": "current", "value": 60})
        self.assertIn("MGT_OUTCOME_UNKNOWN", str(blocked.exception))

    def test_vital_refresh_failures_close_trust_and_block_follow_up(self):
        for vital, callback, value in (
            ("mana", "UpdateWeaponMana", 3),
            ("health", "UpdateHealthUI", 40),
        ):
            with self.subTest(vital=vital):
                lua = self.spawn()
                lua.evaluate(
                    f"""
                    fixtureRefreshCalls = 0
                    {callback} = function()
                      fixtureRefreshCalls = fixtureRefreshCalls + 1
                      error('fixture refresh failed after the scalar write')
                    end
                    """
                )
                self.assert_terminal_unknown(
                    lua,
                    lambda: lua.dispatch("set_vital", {"vital": vital, "field": "current", "value": value}),
                )
                self.assertEqual(lua.scalar(f"CurrentRun.Hero.{vital.capitalize()}"), value)
                self.assertEqual(lua.scalar("fixtureRefreshCalls"), 1)

    def test_invalid_or_unsupported_vital_request_is_a_known_refusal(self):
        for refusal in ("invalid-value", "missing-function"):
            with self.subTest(refusal=refusal):
                lua = self.spawn()
                if refusal == "missing-function":
                    lua.evaluate("UpdateWeaponMana = nil")
                    params = {"vital": "mana", "field": "current", "value": 3}
                else:
                    params = {"vital": "health", "field": "max", "value": 0}
                with self.assertRaises(LuaRuntimeError) as failed:
                    lua.dispatch("set_vital", params)
                self.assertNotIn("MGT_OUTCOME_UNKNOWN", str(failed.exception))
                self.assertFalse(lua.scalar("__MacGamingTrainerV1.terminalActionUnknown"))
                self.assertEqual(lua.scalar("CurrentRun.Hero.Health"), 100)
                self.assertEqual(lua.scalar("CurrentRun.Hero.Mana"), 50)
                reply = lua.dispatch("set_vital", {"vital": "health", "field": "current", "value": 40})
                self.assertEqual(reply["health"], 40)

    def test_counter_element_and_stat_native_failures_close_trust(self):
        cases = (
            (
                "counter",
                "set_counter",
                {"counter": "spellCharge", "value": 12},
                """
                UpdateSpellActiveStatus = function()
                  fixtureNativeCalls = fixtureNativeCalls + 1
                  error('fixture counter presentation failed')
                end
                """,
                "CurrentRun.SpellCharge",
                12,
            ),
            (
                "element",
                "set_element",
                {"element": "Fire", "amount": 4},
                """
                TraitElementData.Fire = {}
                CheckActivatedTraits = function()
                  fixtureNativeCalls = fixtureNativeCalls + 1
                  error('fixture element activation failed')
                end
                """,
                "CurrentRun.Hero.Elements.Fire",
                4,
            ),
            (
                "stat",
                "set_stat",
                {"stat": "chargeSpeed", "locked": True, "value": 200},
                """
                RemovePlayerAttackSpecialChargeSpeed = function() end
                SetPlayerAttackSpecialChargeSpeed = function(_, multiplier)
                  fixtureNativeCalls = fixtureNativeCalls + 1
                  fixtureChargeSpeed = multiplier
                  error('fixture stat callback failed after native change')
                end
                """,
                "fixtureChargeSpeed",
                2,
            ),
        )
        for name, command, params, setup, observed, expected in cases:
            with self.subTest(path=name):
                lua = self.spawn()
                lua.evaluate("fixtureNativeCalls = 0\n" + setup)
                self.assert_terminal_unknown(lua, lambda: lua.dispatch(command, params))
                self.assertEqual(lua.scalar(observed), expected)
                self.assertEqual(lua.scalar("fixtureNativeCalls"), 1)

    def test_stat_release_failure_is_terminal_without_retry(self):
        lua = self.spawn()
        lua.evaluate(
            """
            RemovePlayerAttackSpecialChargeSpeed = function() end
            SetPlayerAttackSpecialChargeSpeed = function() end
            """
        )
        lua.dispatch("set_stat", {"stat": "chargeSpeed", "locked": True, "value": 200})
        lua.evaluate(
            """
            fixtureReleaseCalls = 0
            RemovePlayerAttackSpecialChargeSpeed = function()
              fixtureReleaseCalls = fixtureReleaseCalls + 1
              error('fixture stat release failed')
            end
            """
        )
        self.assert_terminal_unknown(lua, lambda: lua.dispatch("set_stat", {"stat": "chargeSpeed", "locked": False}))
        self.assertEqual(lua.scalar("fixtureReleaseCalls"), 1)

    def test_grasp_cache_refresh_failure_is_terminal_during_release_or_observation(self):
        for phase in ("release", "observation"):
            with self.subTest(phase=phase):
                lua = self.spawn()
                lua.evaluate(
                    """
                    fixtureGraspCalls = 0
                    GetMaxMetaUpgradeCost = function()
                      fixtureGraspCalls = fixtureGraspCalls + 1
                      GameState.MaxMetaUpgradeCostCache = 17
                      if fixtureGraspFailure then error('fixture grasp cache refresh failed') end
                      return 17
                    end
                    """
                )
                if phase == "release":
                    lua.dispatch("set_stat", {"stat": "grasp", "locked": True, "value": 40})
                    self.assertEqual(lua.scalar("GameState.MaxMetaUpgradeCostCache"), 40)
                lua.evaluate("fixtureGraspCalls = 0; fixtureGraspFailure = true")
                if phase == "release":
                    self.assert_terminal_unknown(
                        lua, lambda: lua.dispatch_observed("set_stat", {"stat": "grasp", "locked": False})
                    )
                else:
                    lua.dispatch_observed("set_vital", {"vital": "health", "field": "current", "value": 40})
                    self.assertTrue(lua.scalar("__MacGamingTrainerV1.terminalActionUnknown"))
                    with self.assertRaises(LuaRuntimeError) as blocked:
                        lua.dispatch("set_vital", {"vital": "health", "field": "current", "value": 60})
                    self.assertIn("MGT_OUTCOME_UNKNOWN", str(blocked.exception))
                self.assertEqual(lua.scalar("GameState.MaxMetaUpgradeCostCache"), 17)
                self.assertEqual(lua.scalar("fixtureGraspCalls"), 1)
                if phase == "observation":
                    self.assertEqual(lua.scalar("CurrentRun.Hero.Health"), 40)
                observed = lua.dispatch("status", {"includeCatalogs": False})
                self.assertTrue(observed["runtimeOutcomeUnknown"])
                self.assertEqual(lua.scalar("fixtureGraspCalls"), 1)

    def test_callback_owner_replacement_cannot_confirm_the_original_mutation(self):
        lua = self.spawn()
        lua.evaluate(
            """
            fixtureOriginalHero = CurrentRun.Hero
            fixtureRefreshCalls = 0
            UpdateWeaponMana = function()
              fixtureRefreshCalls = fixtureRefreshCalls + 1
              local replacement = {}
              for key, value in pairs(fixtureOriginalHero) do replacement[key] = value end
              replacement.Mana = 77
              CurrentRun.Hero = replacement
            end
            """
        )
        self.assert_terminal_unknown(
            lua, lambda: lua.dispatch("set_vital", {"vital": "mana", "field": "current", "value": 3})
        )
        self.assertEqual(lua.scalar("fixtureOriginalHero.Mana"), 3)
        self.assertEqual(lua.scalar("CurrentRun.Hero.Mana"), 77)
        self.assertEqual(lua.scalar("fixtureRefreshCalls"), 1)

    def test_existing_action_receipt_checks_its_resource_owner_after_the_callback(self):
        lua = self.spawn()
        lua.evaluate(
            """
            ResourceData.Money = {}
            GameState.Resources.Money = 10
            fixtureOriginalResources = GameState.Resources
            UpdateMoneyUI = function()
              GameState.Resources = { Money = 77 }
            end
            """
        )
        self.assert_terminal_unknown(
            lua,
            lambda: lua.dispatch("set_resource", {"resource": "Money", "amount": 50, "requestId": "resource-owner"}),
        )
        self.assertEqual(lua.scalar("fixtureOriginalResources.Money"), 50)
        self.assertEqual(lua.scalar("GameState.Resources.Money"), 77)

    def test_observation_or_encoding_failure_keeps_a_confirmed_or_unknown_outcome(self):
        for phase in ("observation", "encoding"):
            with self.subTest(phase=phase):
                lua = self.spawn()
                lua.evaluate(
                    f"""
                    local M = __MacGamingTrainerV1
                    local fingerprint, encode = M.observationRetention.resourceFingerprint, M.json
                    M.observationRetention.resourceFingerprint = function(...)
                      if CurrentRun.Hero.Health == 40 and '{phase}' == 'observation' then
                        error('fixture observation failed after the scalar write')
                      end
                      return fingerprint(...)
                    end
                    M.json = function(value)
                      if type(value) == 'table' and value.__trainerObservation ~= nil
                          and value.health == 40 and '{phase}' == 'encoding' then
                        error('fixture encoding failed after the scalar write')
                      end
                      return encode(value)
                    end
                    """
                )
                with self.assertRaises(LuaRuntimeError):
                    lua.dispatch_observed(
                        "set_vital",
                        {
                            "vital": "health",
                            "field": "current",
                            "value": 40,
                            "requestId": "direct-observation",
                        },
                    )
                self.assertEqual(lua.scalar("CurrentRun.Hero.Health"), 40)
                if phase == "observation":
                    self.assertTrue(lua.scalar("__MacGamingTrainerV1.terminalActionUnknown"))
                    with self.assertRaises(LuaRuntimeError) as blocked:
                        lua.dispatch("set_vital", {"vital": "health", "field": "current", "value": 60})
                    self.assertIn("MGT_OUTCOME_UNKNOWN", str(blocked.exception))

    def test_feature_install_and_status_reconciliation_preserve_partial_failure(self):
        for phase in ("feature", "synchronize"):
            with self.subTest(phase=phase):
                lua = self.spawn()
                lua.evaluate("ManaDelta = function() end")
                if phase == "synchronize":
                    lua.dispatch("set_feature", {"feature": "infiniteMana", "value": True})
                lua.evaluate(
                    """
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
                    """
                )
                operation = (
                    (lambda: lua.dispatch("status", {"includeCatalogs": False}))
                    if phase == "synchronize"
                    else (lambda: lua.dispatch("set_feature", {"feature": "infiniteMana", "value": True}))
                )
                self.assert_terminal_unknown(lua, operation)
                self.assertEqual(lua.scalar("CurrentRun.Hero.Mana"), 50)
                self.assertEqual(lua.scalar("fixtureRefreshCalls"), 1)
                lua.evaluate(
                    """
                    fixtureDeltaArgs = { Fixture = true }
                    fixtureDeltaResult = table.pack(ManaDelta(-7, fixtureDeltaArgs))
                    assert(fixtureNativeDelta == -7, 'terminal mana hook suppressed native spending')
                    assert(fixtureNativeDeltaArgs == fixtureDeltaArgs, 'terminal mana hook rewrote native arguments')
                    assert(fixtureDeltaResult.n == 3 and fixtureDeltaResult[1] == 'native-delta'
                      and fixtureDeltaResult[2] == nil and fixtureDeltaResult[3] == 17,
                      'terminal mana hook changed the native return tuple')
                    """
                )
                self.assertEqual(lua.scalar("fixtureRefreshCalls"), 1)

    def test_vital_lock_refresh_failure_retains_terminal_unknown(self):
        lua = self.spawn()
        lua.evaluate(
            """
            fixtureRefreshCalls = 0
            UpdateWeaponMana = function()
              fixtureRefreshCalls = fixtureRefreshCalls + 1
              error('fixture refresh failed after lock acquisition')
            end
            """
        )
        self.assert_terminal_unknown(lua, lambda: lua.dispatch("lock_vital", {"vital": "mana", "locked": True}))
        self.assertEqual(lua.scalar("fixtureRefreshCalls"), 1)


if __name__ == "__main__":
    unittest.main()
