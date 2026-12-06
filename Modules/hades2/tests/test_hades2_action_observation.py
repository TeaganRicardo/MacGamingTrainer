"""The native action ledger and the mailbox preserve outcomes without optional state."""

import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests/fixtures/hades2")]

from core.adapter import AdapterError
from games.hades2.adapter import Hades2Adapter
from games.hades2.mailbox import ERROR, OK, SUCCESS, Hades2CommandMailbox
from hades2_resident_session_fakes import FakeTimeWarpController, hades2_adapter_context
from offline_lua_transport import OfflineLuaTransport


class MailboxTransport:
    def __init__(self, resident):
        self.resident = resident
        self.pid = resident.pid
        self.tainted = False
        self.calls = 0
        self.mailbox = Hades2CommandMailbox.__new__(Hades2CommandMailbox)
        self.mailbox._clock = lambda: 0.0
        self.mailbox._mapping = None
        self.mailbox._pending_sequence = None
        self.mailbox._call = lambda *_args: OK
        self.mailbox.tainted = False

    def alive(self):
        return self.resident.alive()

    def attach(self, pid):
        self.resident.attach(pid)

    def detach(self):
        self.resident.detach()
        self.pid = None

    def execute(self, source, **kwargs):
        assert self.mailbox._pending_sequence is None, "previous mailbox reply is still pending"
        self.calls += 1
        reply = json.loads(self.resident.execute(source, **kwargs))
        result = reply["text"]
        receipt = SimpleNamespace(outcome=SUCCESS if reply["ok"] else ERROR,
                                  status=0 if reply["ok"] else 2,
                                  execution_ns=0, queue_ns=0, length=len(result.encode()))
        try:
            if receipt.length > self.mailbox.result_limit:
                raise self.mailbox._unknown("Lua receipt exceeds mailbox capacity")
            return self.mailbox._finish(self.calls, (receipt, result), 0.0, len(source.encode()))
        finally:
            self.tainted |= self.mailbox.tainted

    def acknowledge_result(self):
        self.mailbox.acknowledge()


class ActionObservationTests(unittest.TestCase):
    def setUp(self):
        temporary = self.enterContext(tempfile.TemporaryDirectory(prefix="mgt-action-observation-"))
        self.context = hades2_adapter_context(temporary)
        self.enterContext(patch.dict(os.environ, {
            "MGT_PROFILE_EVENTS": str(Path(temporary) / "resident.log"),
            "MGT_PROFILE_TRAITS": "1", "MGT_PROFILE_CATALOG": "2", "MGT_PROFILE_RESOURCES": "2",
            "MGT_PROFILE_OPERATIONS": "0",
        }))

    def resident(self):
        fixture = OfflineLuaTransport(mailbox_receipts=True)
        self.addCleanup(fixture.close)
        self.lua(fixture, """
            local spawn = SpawnObstacle
            fixtureEffects = 0
            SpawnObstacle = function(...)
              fixtureEffects = fixtureEffects + 1
              CurrentRun.Hero.Health = CurrentRun.Hero.Health - 10
              return spawn(...)
            end
            return '{}'
        """)
        return fixture

    @staticmethod
    def lua(fixture, source):
        reply = json.loads(fixture.execute(source))
        assert reply["ok"], reply["text"]
        return json.loads(reply["text"])

    def adapter(self, transport, identity="fixture-game"):
        return Hades2Adapter(context=self.context, transport=transport,
                             time_warp_controller=FakeTimeWarpController(), identity=lambda _pid: identity)

    @staticmethod
    def reward(adapter, request_id="first", reward="MetaCurrencyDrop"):
        return adapter.execute("spawn_reward", {"reward": reward, "requestId": request_id})

    def test_catalog_projection_has_no_live_state_or_receipt(self):
        fixture = self.resident()
        projection = self.lua(
            fixture, "return __MacGamingTrainerV1.json(__MacGamingTrainerV1.catalogProjection.snapshot())"
        )
        self.assertEqual(set(projection), {"boons", "rewards", "nativeRarityOrder", "occurrenceTargets"})
        self.assertTrue(projection["rewards"])
        self.assertEqual(self.lua(fixture, "return tostring(fixtureEffects)"), 0)

        transport = MailboxTransport(fixture)
        adapter = self.adapter(transport)
        with patch.object(adapter, "scan", side_effect=lambda: adapter.state.update(pid=fixture.pid)):
            status = adapter.connect()
        self.assertTrue(status["connected"])
        self.assertIn("worldActions", status)
        self.assertNotIn("rewards", status)
        catalog = adapter.catalog(status["catalogGeneration"])
        self.assertEqual({item["id"] for item in catalog["rewards"]},
                         {item["id"] for item in projection["rewards"]})
        self.assertIsNone(adapter.recovery.read())

    def test_separate_catalog_read_discards_bad_page_without_tainting_runtime(self):
        fixture = self.resident()
        transport = MailboxTransport(fixture)
        adapter = self.adapter(transport)
        with patch.object(adapter, "scan", side_effect=lambda: adapter.state.update(pid=fixture.pid)):
            self.assertTrue(adapter.connect()["connected"])
        generation = adapter.runtime.catalog_generation
        self.assertIsInstance(generation, str)
        self.lua(fixture, r"""
            local M = __MacGamingTrainerV1
            local snapshot = M.catalogProjection.snapshot
            M.catalogProjection.snapshot = function()
              local result = snapshot()
              result.fixtureText = string.rep('祝福🌙"\n', 25000)
              return result
            end
            return '{}'
        """)
        before = transport.calls
        self.assertIsNone(adapter.runtime.catalog("old-generation"))
        self.assertEqual(transport.calls, before)
        result = adapter.runtime.catalog(generation)
        self.assertEqual(result["fixtureText"], '祝福🌙"\n' * 25_000)
        self.assertEqual(result["catalogGeneration"], generation)
        self.assertGreater(transport.calls, before + 1)

        execute = transport.execute

        def malformed_page(source, **kwargs):
            raw = execute(source, **kwargs)
            if not source.startswith("return __MacGamingTrainerV1.readCatalogPage("):
                return raw
            page = json.loads(raw)
            page["offset"] = 0
            return json.dumps(page)

        with patch.object(transport, "execute", side_effect=malformed_page):
            self.assertIsNone(adapter.runtime.catalog(generation))
        self.assertIsNone(transport.mailbox._pending_sequence)
        self.assertIsNone(adapter.recovery.read())
        self.assertFalse(transport.tainted)
        self.assertEqual(self.reward(adapter)["lastAction"]["outcome"], "completed")

    def test_large_catalog_loads_separately_and_refresh_replaces_generation(self):
        with patch.dict(os.environ, {"MGT_PROFILE_CATALOG": "768"}):
            fixture = self.resident()
        transport = MailboxTransport(fixture)
        adapter = self.adapter(transport)
        with patch.object(adapter, "scan", side_effect=lambda: adapter.state.update(pid=fixture.pid)):
            state = adapter.connect()

        self.assertTrue(state["connected"])
        self.assertNotIn("rewards", state)
        self.assertEqual(transport.calls, 1)
        generation = state["catalogGeneration"]
        catalog = adapter.catalog(generation)
        native_rewards = [row for row in catalog["rewards"] if row.get("acquisitionMode") == "ordinaryNative"]
        self.assertEqual(len(native_rewards), 768)
        self.assertGreater(transport.calls, 2)
        self.assertIsNone(transport.mailbox._pending_sequence)
        self.assertIsNone(adapter.recovery.read())
        self.assertFalse(transport.tainted)

        calls = transport.calls
        refreshed = adapter.execute("status", {})
        self.assertEqual(transport.calls, calls + 1)
        self.assertNotIn("rewards", refreshed)
        self.assertEqual(refreshed["catalogGeneration"], generation)

        adapter.runtime_reset()
        self.assertEqual(adapter.catalog(generation), {})
        self.lua(fixture, "__MacGamingTrainerV1 = nil\n" + adapter.runtime._bootstrap + "\nreturn '{}'")
        refreshed = adapter.execute("status", {})
        self.assertNotEqual(refreshed["catalogGeneration"], generation)
        self.assertNotIn("rewards", refreshed)
        self.assertEqual(adapter.catalog(generation), {})
        self.assertEqual(len(adapter.catalog(refreshed["catalogGeneration"])["rewards"]),
                         len(catalog["rewards"]))

    def test_invalid_status_page_leaves_the_observation_unconfirmed(self):
        fixture = self.resident()
        self.lua(fixture, r"""
            local M = __MacGamingTrainerV1
            local observe = M.observe
            M.observe = function(command, ...)
              local snapshot = observe(command, ...)
              if command == "status" then
                snapshot.runtimeDiagnostics.fixtureText = string.rep('祝福🌙"\n', 25000)
              end
              return snapshot
            end
            return '{}'
        """)
        transport = MailboxTransport(fixture)
        adapter = self.adapter(transport)
        execute = transport.execute

        def duplicate_offset(source):
            raw = execute(source)
            if not source.startswith("return __MacGamingTrainerV1.readStatusPage("):
                return raw
            page = json.loads(raw)
            page["offset"] = 0
            return json.dumps(page)

        with patch.object(transport, "execute", side_effect=duplicate_offset):
            with patch.object(adapter, "scan", side_effect=lambda: adapter.state.update(pid=fixture.pid)):
                with self.assertRaises(AdapterError) as raised:
                    adapter.connect()

        self.assertEqual(raised.exception.code, "outcome_unknown")
        self.assertFalse(adapter.state["connected"])
        self.assertNotIn("rewards", adapter.state)
        self.assertEqual(transport.calls, 2, "the original status request was repeated")
        self.assertEqual(transport.mailbox._pending_sequence, 2)
        self.assertTrue(transport.tainted)
        self.assertEqual(adapter.recovery.read()["requests"][0]["outcome"], "unknown")

    def test_preflight_refusal_and_normal_action(self):
        fixture = self.resident()
        transport = MailboxTransport(fixture)
        adapter = self.adapter(transport)
        with self.assertRaises(AdapterError) as raised:
            self.reward(adapter, reward="not-a-reward")
        self.assertEqual(raised.exception.code, "lua_error")
        self.assertIsNone(adapter.recovery.read())
        self.assertIsNone(transport.mailbox._pending_sequence)
        self.assertEqual(self.lua(fixture, "return tostring(fixtureEffects)"), 0)

        reply = self.reward(adapter)
        self.assertEqual(reply["lastAction"]["outcome"], "completed")
        self.assertEqual(reply["health"], 90)
        self.assertEqual(self.lua(fixture, "return tostring(fixtureEffects)"), 1)

    def test_receipt_survives_state_build_and_serialization_errors(self):
        for fault in ("state", "json"):
            with self.subTest(fault=fault):
                fixture = self.resident()
                transport = MailboxTransport(fixture)
                adapter = self.adapter(transport)
                self.assertEqual(adapter.observe_runtime()["health"], 100)
                self.lua(fixture, """
                    local M = __MacGamingTrainerV1
                    local fingerprint, json = M.observationRetention.resourceFingerprint, M.json
                    M.observationRetention.resourceFingerprint = function(...)
                      if fixtureEffects > 0 and "%s" == "state" then
                        M.observationRetention.resourceFingerprint = fingerprint
                        error("instrumented post-action state failure")
                      end
                      return fingerprint(...)
                    end
                    M.json = function(value)
                      if value.requestId and value.__trainerObservation and "%s" == "json" then
                        error("instrumented action observation encode failure")
                      end
                      return json(value)
                    end
                    return '{}'
                """ % (fault, fault))
                with self.assertRaises(AdapterError) as raised:
                    self.reward(adapter)
                self.assertEqual(raised.exception.code, "action_observation_failed")
                self.assertIn("instrumented", raised.exception.diagnostic)
                state = adapter.state_for_error()
                self.assertEqual(state["lastAction"]["outcome"], "completed")
                self.assertEqual(state["lastAction"]["requestId"], "first")
                self.assertEqual(state["health"], 100, "partial reply was treated as a full observation")
                self.assertFalse(transport.tainted)
                self.assertIsNone(transport.mailbox._pending_sequence)
                self.assertIsNone(adapter.recovery.read())

                restarted = self.adapter(MailboxTransport(fixture))
                self.assertEqual(restarted.observe_runtime()["health"], 90)
                try:
                    duplicate = self.reward(restarted)
                except AdapterError as error:
                    self.assertEqual(error.code, "action_observation_failed")
                    duplicate = restarted.state_for_error()
                self.assertTrue(duplicate["duplicate"])
                self.assertEqual(duplicate["actionOutcome"], "completed")
                self.assertEqual(self.lua(fixture, "return tostring(fixtureEffects)"), 1)

    def test_unencodable_receipt_blocks_same_lifetime_after_backend_restart(self):
        fixture = self.resident()
        transport = MailboxTransport(fixture)
        adapter = self.adapter(transport)
        adapter.observe_runtime()
        self.lua(fixture, """
            local M = __MacGamingTrainerV1
            local json = M.json
            M.json = function(value)
              if value.requestId then error("instrumented action receipt encode failure") end
              return json(value)
            end
            return '{}'
        """)
        with self.assertRaises(AdapterError) as raised:
            self.reward(adapter)
        self.assertEqual(raised.exception.code, "outcome_unknown")
        self.assertTrue(transport.tainted)
        self.assertIsNotNone(transport.mailbox._pending_sequence)
        self.assertEqual(self.lua(fixture, "return tostring(fixtureEffects)"), 1)
        self.assertTrue(self.lua(fixture, "return tostring(__MacGamingTrainerV1.terminalActionUnknown)"))
        pending = adapter.recovery.read()["requests"][0]
        self.assertEqual((pending["requestId"], pending["outcome"]), ("first", "unknown"))

        same_lifetime = MailboxTransport(fixture)
        with self.assertRaises(AdapterError) as restarted:
            self.reward(self.adapter(same_lifetime), request_id="second")
        self.assertEqual(restarted.exception.code, "outcome_unknown")
        self.assertEqual(same_lifetime.calls, 0)
        self.assertEqual(self.lua(fixture, "return tostring(fixtureEffects)"), 1)

        new_resident = self.resident()
        fresh = self.adapter(MailboxTransport(new_resident), identity="new-game-with-same-pid")
        self.assertEqual(self.reward(fresh, request_id="fresh")["actionOutcome"], "completed")
        self.assertEqual(self.lua(new_resident, "return tostring(fixtureEffects)"), 1)
        self.assertIsNone(fresh.recovery.read())


if __name__ == "__main__":
    unittest.main()
