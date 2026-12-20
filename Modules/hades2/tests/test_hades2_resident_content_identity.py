"""Loaded resident content changes cannot silently reuse a stale game module."""

import hashlib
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

RUNTIME_TEMPLATE = (ROOT / "Modules/hades2/runtime/hades.lua").read_text(encoding="utf-8")


def stamped_source(source):
    digest = hashlib.sha256(source.encode("utf-8")).hexdigest()
    return source.replace("__MGT_RESIDENT_SOURCE_SHA256__", digest), digest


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

    def __init__(self, initial_source=RUNTIME_TEMPLATE):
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
        stamped, self.initial_digest = stamped_source(initial_source)
        self.temporary = tempfile.TemporaryDirectory(prefix="mgt-content-identity-")
        harness = Path(self.temporary.name) / "resident.lua"
        harness.write_text(fixture, encoding="utf-8")
        runtime = Path(self.temporary.name) / "runtime.lua"
        runtime.write_text(stamped, encoding="utf-8")
        self.process = subprocess.Popen(
            [
                require_lua52("resident content identity"),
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

    def load_resident(self, source):
        stamped, digest = stamped_source(source)
        # Load via temp file so large Lua chunks stay single-line over stdin.
        chunk_path = Path(self.temporary.name) / f"reload-{digest[:12]}.lua"
        chunk_path.write_text(stamped, encoding="utf-8")
        self.execute(f"assert(loadfile({lua_string(str(chunk_path))}))()\nreturn 'ok'")
        return digest

    def dispatch(self, command, params=None):
        raw = self.execute(
            f"return __MacGamingTrainerV1.json(__MacGamingTrainerV1.dispatch({lua_string(command)}, {lua_value(params or {})}))"
        )
        return json.loads(raw)

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=5)
        self.process.stdout.close()
        self.process.stderr.close()
        self.temporary.cleanup()


class ResidentContentIdentity(unittest.TestCase):
    def spawn(self, source=RUNTIME_TEMPLATE):
        lua = ResidentLuaProcess(source)
        self.addCleanup(lua.close)
        lua.dispatch("status", {"includeCatalogs": False})
        return lua

    def assert_pending_refusal(self, error):
        self.assertRegex(
            str(error).strip(),
            r'\A(?:(?:\[string "[^"]*"\]|[^:\n]+):\d+:\s*)?Resident update is waiting for an accepted action to finish\Z',
        )

    @staticmethod
    def configure_async_sell(lua, *, fails):
        lua.evaluate(
            "SessionState.fixturePending={}; SessionState.fixtureSellCalls=0; "
            "thread=function(fn) table.insert(SessionState.fixturePending,fn) end; "
            "AreScreensActive=function() return false end; ShowRerollUI=function() end; "
            "HandleScreenInput=function() end; "
            'for _, name in ipairs({"AltAspectRatioFramesHide","OnScreenCloseStarted","SetAnimation",'
            '"UseableOff","CloseScreen","GetAllIds","OnScreenCloseFinished","ShowCombatUI",'
            '"SetPlayerVulnerable","SetupCostume"}) do _G[name]=function() end end; '
            "ScreenData.SellTraits={ComponentData={ActionBar={Children={CloseButton={Data={}}}}}}; "
            "OpenSellTraitMenu=function() SessionState.fixtureSellCalls=SessionState.fixtureSellCalls+1; "
            "CurrentRun.Hero.Health=25; "
            + (
                'error("native fault after commit"); '
                if fails
                else "local screen=DeepCopyTable(ScreenData.SellTraits); "
                'screen.Name="SellTraits"; screen.KeepOpen=true; ActiveScreens={SellTraits=screen}; '
                "HandleScreenInput(screen); ActiveScreens.SellTraits=nil; "
            )
            + "end"
        )

    def test_hades2_same_content_retains_resident_and_changed_content_replaces_once(self):
        lua = self.spawn()
        lua.evaluate(
            "SessionState.fixtureResident=__MacGamingTrainerV1; "
            "SessionState.fixtureCleanupCount=0; "
            "local dispatch=__MacGamingTrainerV1.dispatch; "
            "__MacGamingTrainerV1.dispatch=function(command, ...) "
            'if command=="cleanup" then SessionState.fixtureCleanupCount=SessionState.fixtureCleanupCount+1 end; '
            "return dispatch(command, ...) end"
        )
        lua.load_resident(RUNTIME_TEMPLATE)
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "true",
        )
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureCleanupCount)"), "0")

        changed_source = RUNTIME_TEMPLATE + "\n-- updated local build\n"
        expected_digest = lua.load_resident(changed_source)
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "false",
        )
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureCleanupCount)"), "1")
        self.assertEqual(lua.execute("return __MacGamingTrainerV1.revision"), expected_digest)

        lua.evaluate("SessionState.fixtureResident=__MacGamingTrainerV1")
        lua.load_resident(changed_source)
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "true",
        )
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureCleanupCount)"), "1")

    def test_hades2_legacy_revision_upgrades_without_discarding_receipts(self):
        lua = self.spawn()
        lua.evaluate(
            "__MacGamingTrainerV1.revision=143; __MacGamingTrainerV1.retainsPendingActions=nil; "
            '__MacGamingTrainerV1.requests.fixture={state="complete",command="spawn_reward"}; '
            "SessionState.fixtureReceipts=__MacGamingTrainerV1.requests; "
            "SessionState.fixtureResident=__MacGamingTrainerV1"
        )
        lua.load_resident(RUNTIME_TEMPLATE)
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "false",
        )
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1.requests==SessionState.fixtureReceipts)"),
            "true",
        )
        self.assertEqual(
            lua.execute("return __MacGamingTrainerV1.requests.fixture.state"),
            "complete",
        )

    def test_hades2_failed_cleanup_preserves_old_ownership(self):
        lua = self.spawn()
        lua.evaluate(
            "SessionState.fixtureResident=__MacGamingTrainerV1; "
            "local dispatch=__MacGamingTrainerV1.dispatch; "
            "__MacGamingTrainerV1.dispatch=function(command, ...) "
            'if command=="cleanup" then error("fixture cleanup failure") end; '
            "return dispatch(command, ...) end"
        )
        with self.assertRaises(LuaRuntimeError) as raised:
            lua.load_resident(RUNTIME_TEMPLATE + "\n-- update\n")
        self.assertIn("MGT_RESIDENT_RESTART_REQUIRED", str(raised.exception))
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "true",
        )

    def test_hades2_unknown_async_action_refuses_replacement_before_native_cleanup(self):
        lua = self.spawn()
        lua.evaluate(
            "SessionState.fixtureSpeed=100; SessionState.fixtureNativeCalls=0; "
            'SetUnitProperty=function(args) if args.Property=="Speed" then '
            "SessionState.fixtureNativeCalls=SessionState.fixtureNativeCalls+1; "
            "SessionState.fixtureSpeed=SessionState.fixtureSpeed*args.Value end end"
        )
        lua.dispatch("set_stat", {"stat": "moveSpeed", "locked": True, "value": 200})
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureSpeed)"), "200")
        self.configure_async_sell(lua, fails=True)
        accepted = lua.dispatch("open_sell_traits", {"requestId": "async"})
        self.assertEqual(accepted["actionOutcome"], "accepted")

        lua.evaluate(
            "SessionState.fixtureResident=__MacGamingTrainerV1; SessionState.fixtureNativeCalls=0; "
            "SessionState.fixturePending[1]()"
        )
        with self.assertRaises(LuaRuntimeError) as raised:
            lua.load_resident(RUNTIME_TEMPLATE + "\n-- updated local build\n")
        self.assertIn("MGT_OUTCOME_UNKNOWN", str(raised.exception))
        state = json.loads(
            lua.execute(
                "return __MacGamingTrainerV1.json({"
                "sameOwner=__MacGamingTrainerV1==SessionState.fixtureResident,"
                "unknown=__MacGamingTrainerV1.terminalActionUnknown,"
                "nativeCalls=SessionState.fixtureNativeCalls,speed=SessionState.fixtureSpeed,"
                "receipt=__MacGamingTrainerV1.lastActionReceipt})"
            )
        )
        self.assertTrue(state["sameOwner"])
        self.assertTrue(state["unknown"])
        self.assertEqual(state["nativeCalls"], 0)
        self.assertEqual(state["speed"], 200)
        self.assertEqual(state["receipt"]["requestId"], "async")
        self.assertEqual(state["receipt"]["outcome"], "outcome_unknown")

    def test_hades2_pending_action_keeps_its_resident_until_the_callback_finishes(self):
        for fails, completed_count in ((True, 1), (False, 1), (True, 128), (False, 128)):
            with self.subTest(fails=fails, completed_count=completed_count):
                lua = self.spawn()
                self.configure_async_sell(lua, fails=fails)
                accepted = lua.dispatch("open_sell_traits", {"requestId": "modal"})
                self.assertEqual(accepted["actionOutcome"], "accepted")
                completed = lua.dispatch("set_rerolls", {"amount": 77, "requestId": "later"})
                self.assertEqual(completed["actionOutcome"], "completed")
                lua.evaluate(
                    f"for i=2,{completed_count} do "
                    '__MacGamingTrainerV1.dispatch("set_rerolls",{amount=77,requestId="later-"..i}) end'
                )
                lua.evaluate(
                    "SessionState.fixtureResident=__MacGamingTrainerV1; SessionState.fixtureCleanupCalls=0; "
                    "local dispatch=__MacGamingTrainerV1.dispatch; "
                    "__MacGamingTrainerV1.dispatch=function(command, ...) "
                    'if command=="cleanup" then SessionState.fixtureCleanupCalls=SessionState.fixtureCleanupCalls+1 end; '
                    "return dispatch(command, ...) end"
                )
                changed_source = RUNTIME_TEMPLATE + "\n-- pending-action update\n"
                with self.assertRaises(LuaRuntimeError) as refused:
                    lua.load_resident(changed_source)
                self.assert_pending_refusal(refused.exception)
                state = json.loads(
                    lua.execute(
                        "return __MacGamingTrainerV1.json({"
                        "sameOwner=__MacGamingTrainerV1==SessionState.fixtureResident,"
                        "unknown=__MacGamingTrainerV1.terminalActionUnknown,"
                        "cleanupCalls=SessionState.fixtureCleanupCalls,sellCalls=SessionState.fixtureSellCalls})"
                    )
                )
                self.assertTrue(state["sameOwner"])
                self.assertFalse(state["unknown"])
                self.assertEqual(state["cleanupCalls"], 0)
                self.assertEqual(state["sellCalls"], 0)
                self.assertEqual(
                    lua.execute("return tostring(#__MacGamingTrainerV1.requestOrder)"),
                    str(completed_count + 1),
                )

                lua.evaluate("SessionState.fixturePending[1]()")
                observed = lua.dispatch("status", {"includeCatalogs": False})
                self.assertEqual(observed["runtimeOutcomeUnknown"], fails)
                self.assertEqual(observed["lastAction"]["requestId"], "modal")
                self.assertEqual(observed["lastAction"]["outcome"], "outcome_unknown" if fails else "opened")
                self.assertEqual(lua.execute("return tostring(SessionState.fixtureSellCalls)"), "1")
                self.assertEqual(lua.execute("return tostring(CurrentRun.Hero.Health)"), "25")
                self.assertEqual(
                    lua.execute("return tostring(#__MacGamingTrainerV1.requestOrder)"),
                    str(min(completed_count + 1, 128)),
                )
                if not fails:
                    lua.load_resident(changed_source)
                    self.assertEqual(
                        lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
                        "false",
                    )
                    self.assertEqual(lua.execute("return tostring(SessionState.fixtureCleanupCalls)"), "1")
                    duplicate = lua.dispatch("open_sell_traits", {"requestId": "modal"})
                    self.assertTrue(duplicate["duplicate"])
                    self.assertEqual(duplicate["actionOutcome"], "opened")
                    self.assertEqual(lua.execute("return tostring(SessionState.fixtureSellCalls)"), "1")

    def test_hades2_opened_modal_keeps_live_native_callback_until_close(self):
        lua = self.spawn()
        self.configure_async_sell(lua, fails=False)
        lua.evaluate("HandleScreenInput=function() coroutine.yield() end")
        accepted = lua.dispatch("open_sell_traits", {"requestId": "open-modal"})
        self.assertEqual(accepted["actionOutcome"], "accepted")
        lua.evaluate(
            "SessionState.fixtureNativeTask=coroutine.create(SessionState.fixturePending[1]); "
            "assert(coroutine.resume(SessionState.fixtureNativeTask))"
        )
        opened = lua.dispatch("status", {"includeCatalogs": False})
        self.assertEqual(opened["lastAction"]["outcome"], "opened")
        changed_source = RUNTIME_TEMPLATE + "\n-- update during input\n"
        with self.assertRaises(LuaRuntimeError) as refused:
            lua.load_resident(changed_source)
        self.assert_pending_refusal(refused.exception)
        lua.evaluate("assert(coroutine.resume(SessionState.fixtureNativeTask))")
        lua.load_resident(changed_source)
        previous = lua.dispatch("open_sell_traits", {"requestId": "open-modal"})
        self.assertTrue(previous["duplicate"])
        self.assertEqual(previous["actionOutcome"], "opened")
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureSellCalls)"), "1")

    def test_hades2_full_legacy_ledger_requires_restart_before_replacement(self):
        lua = self.spawn()
        lua.evaluate(
            "SessionState.fixtureSpeed=100; SessionState.fixtureNativeCalls=0; "
            'SetUnitProperty=function(args) if args.Property=="Speed" then '
            "SessionState.fixtureNativeCalls=SessionState.fixtureNativeCalls+1; "
            "SessionState.fixtureSpeed=SessionState.fixtureSpeed*args.Value end end"
        )
        lua.dispatch("set_stat", {"stat": "moveSpeed", "locked": True, "value": 200})
        lua.evaluate(
            "ShowRerollUI=function() end; "
            'for i=1,128 do __MacGamingTrainerV1.dispatch("set_rerolls",'
            '{amount=77,requestId="legacy-"..i}) end; '
            "__MacGamingTrainerV1.revision=143; __MacGamingTrainerV1.retainsPendingActions=nil; "
            "SessionState.fixtureResident=__MacGamingTrainerV1; SessionState.fixtureNativeCalls=0"
        )
        with self.assertRaises(LuaRuntimeError) as refused:
            lua.load_resident(RUNTIME_TEMPLATE)
        self.assertIn("MGT_RESIDENT_RESTART_REQUIRED", str(refused.exception))
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "true",
        )
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureNativeCalls)"), "0")
        self.assertEqual(lua.execute("return tostring(SessionState.fixtureSpeed)"), "200")

    def test_hades2_legacy_unknown_receipt_survives_a_missing_terminal_flag(self):
        lua = self.spawn()
        self.configure_async_sell(lua, fails=True)
        accepted = lua.dispatch("open_sell_traits", {"requestId": "modal"})
        self.assertEqual(accepted["actionOutcome"], "accepted")
        lua.evaluate("SessionState.fixturePending[1]()")
        lua.evaluate(
            "__MacGamingTrainerV1.terminalActionUnknown=false; __MacGamingTrainerV1.lastActionReceipt=nil; "
            "__MacGamingTrainerV1.revision=143; __MacGamingTrainerV1.retainsPendingActions=nil; "
            "SessionState.fixtureResident=__MacGamingTrainerV1"
        )
        self.assertEqual(
            lua.execute("return __MacGamingTrainerV1.requests.modal.status"),
            "outcome_unknown",
        )
        with self.assertRaises(LuaRuntimeError) as refused:
            lua.load_resident(RUNTIME_TEMPLATE)
        self.assertIn("MGT_OUTCOME_UNKNOWN", str(refused.exception))
        self.assertEqual(
            lua.execute("return tostring(__MacGamingTrainerV1==SessionState.fixtureResident)"),
            "true",
        )


if __name__ == "__main__":
    unittest.main()
