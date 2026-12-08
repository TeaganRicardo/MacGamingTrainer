"""Hades II adapter dispatch, resident boundary, timeout policy, logging, and read-only diagnostics contracts."""

from __future__ import annotations

import hashlib
import io
import json
import logging
from pathlib import Path
import re
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

import core.target_probe as target_probe_module  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.errors import PresentableError  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
import games.hades2.adapter as adapter_module  # noqa: E402
from games.hades2 import operation_budgets as budgets, preparation as prep  # noqa: E402
from games.hades2.adapter import Hades2Adapter  # noqa: E402
from games.hades2.command_contract import command_metadata  # noqa: E402
from games.hades2.config import LUA_TRANSPORT_RESULT_LIMIT_BYTES, LUA_TRANSPORT_SOURCE_LIMIT_BYTES  # noqa: E402
from games.hades2.preferences import Hades2PreferenceStore  # noqa: E402
from games.hades2.resident_session import (  # noqa: E402
    Hades2ResidentSession,
    ResidentGenerationInvalidated,
    ResidentMetrics,
    ResidentReply,
)
from games.hades2.schema import STAT_RULES, TOGGLES, default_boon_rarity  # noqa: E402
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context  # noqa: E402
from hades2_lua_observation_fixture import LuaObservationTransport  # noqa: E402
from hades2_resident_session_fakes import FakeResidentSession  # noqa: E402


def test_adapter_generation_recovery_and_dispatch() -> None:
    class FakeTransport:
        def __init__(self):
            self.pid = None
            self.last_duration = 0
            self.live = False

        def alive(self):
            return self.live

        def detach(self):
            self.pid = None
            self.live = False

        def close(self):
            self.live = False

        def attach(self, pid):
            self.pid = pid
            self.live = True

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    class LoggingTransport(FakeTransport):
        def __init__(self):
            super().__init__()
            self.pid = 4242
            self.live = True

        def execute(self, source):
            self.last_duration = 0.001
            return json.dumps(
                {
                    "status": "ready",
                    "scene": "run",
                    "capabilities": {},
                    "desiredFeatures": {},
                    "activeFeatures": {},
                    "dormantFeatures": {},
                    "featureErrors": {},
                }
            )

    def reset_payload(god_mode=False):
        desired = {key: (key == "invincibility" and god_mode) for key in TOGGLES}
        active = dict(desired)
        return {
            "status": "ready",
            "scene": "run",
            "capabilities": {"setFeature": True},
            "desiredFeatures": desired,
            "activeFeatures": active,
            "dormantFeatures": {},
            "featureErrors": {},
            "damageMultiplier": 1.0,
            "moneyMultiplier": 2.0,
            "resourceMultiplier": 2.0,
            "gameSpeed": 1.0,
            "boonRarity": default_boon_rarity(),
            "nextRoomReward": None,
            "stats": {},
            "resources": [],
            "elements": [],
            "boons": [],
            "rewards": [],
        }

    class ResetSession(FakeResidentSession):
        def __init__(self, generation_reset=False):
            super().__init__(reset_payload(False))
            self.generation_reset = generation_reset
            self.god_mode = False

        def status(self, params=None):
            self.process_time_warp_allowed = True
            self.calls.append(
                {
                    "kind": "status",
                    "command": "status",
                    "params": dict(params or {}),
                    "batch": None,
                }
            )
            reply = ResidentReply(
                payload=reset_payload(self.god_mode),
                metrics=ResidentMetrics(boundary_duration=0.001),
                generation_reset=self.generation_reset,
            )
            self.generation_reset = False
            return reply

        def reconcile(self, calls):
            calls = list(calls)
            self.calls.append(
                {
                    "kind": "reconcile",
                    "command": "replay_preferences",
                    "params": {},
                    "batch": calls,
                }
            )
            for command, params in calls:
                if command == "set_feature" and params.get("feature") == "invincibility":
                    self.god_mode = bool(params.get("value"))
            return ResidentReply(
                payload=reset_payload(self.god_mode),
                metrics=ResidentMetrics(boundary_duration=0.001),
            )

    old_game, old_saves, old_names = prep.GAME, prep.SAVES, prep.official_display_names
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-adapter-") as directory:
        base = Path(directory)
        context = hades2_adapter_context(base)
        prep.GAME = base / "Hades II.app"
        prep.SAVES = base / "Saves"
        prep.official_display_names = lambda ids, language="zh-CN": {}
        try:
            transport = FakeTransport()
            a = Hades2Adapter(context=context, transport=transport)

            log_stream = io.StringIO()
            log_handler = logging.StreamHandler(log_stream)
            root_logger = logging.getLogger()
            old_level = root_logger.level
            root_logger.addHandler(log_handler)
            root_logger.setLevel(logging.INFO)
            try:
                logging_adapter = Hades2Adapter(context=context, transport=LoggingTransport())
                logging_adapter.preference_initialized = True
                logging_adapter.execute(
                    "spawn_reward",
                    {
                        "reward": "EmptyMaxHealthDrop",
                        "requestId": "log-reward-1",
                    },
                )
            finally:
                root_logger.removeHandler(log_handler)
                root_logger.setLevel(old_level)
            log_output = log_stream.getvalue()
            assert "Lua spawn_reward" in log_output
            assert "reward=EmptyMaxHealthDrop" in log_output

            reset_session = ResetSession(generation_reset=True)
            reset_adapter = Hades2Adapter(
                context=context,
                resident_session=reset_session,
                time_warp_controller=FakeTimeWarpController(),
            )
            reset_adapter.preferences = reset_adapter._default_preferences()
            reset_adapter.preferences["invincibility"] = True
            reset_adapter.preference_initialized = True
            reset_adapter.preference_dirty = False
            recovered = reset_adapter.execute("status", {})
            assert [call["kind"] for call in reset_session.calls] == ["status", "reconcile"]
            assert any(
                command == "set_feature" and params.get("feature") == "invincibility" and params.get("value") is True
                for command, params in reset_session.calls[1]["batch"]
            )
            assert recovered["activeFeatures"]["invincibility"] is True
            assert reset_adapter.preference_dirty is False

            proactive_session = ResetSession()
            proactive_adapter = Hades2Adapter(
                context=context,
                resident_session=proactive_session,
                time_warp_controller=FakeTimeWarpController(),
            )
            proactive_adapter.state.update(connected=True, pid=4242, status="ready", scene="run")
            proactive_adapter.preferences = proactive_adapter._default_preferences()
            proactive_adapter.preferences["invincibility"] = True
            proactive_adapter.preference_initialized = True
            proactive_adapter.preference_dirty = False
            before_invalidations = proactive_session.invalidations
            invalidated = proactive_adapter.dispatch("runtime_reset", {}, "runtime-reset-signal")
            assert proactive_session.calls == []
            assert proactive_session.invalidations == before_invalidations + 1
            assert invalidated["connected"] is True
            assert invalidated["status"] == "waiting"
            assert proactive_adapter.preference_dirty is True
            proactive_recovered = proactive_adapter.execute("status", {})
            assert [call["kind"] for call in proactive_session.calls] == ["status", "reconcile"]
            assert proactive_recovered["activeFeatures"]["invincibility"] is True
            assert proactive_adapter.preference_dirty is False

            missing_error = AdapterError(
                "lua_error",
                "[string \"MacGamingTrainer\"]:1: attempt to index global '__MacGamingTrainerV1' (a nil value)",
            )

            def mutation_reset_handler(session, record):
                if record["kind"] == "mutate":
                    return ResidentGenerationInvalidated(missing_error)
                return reset_payload(False)

            mutation_session = FakeResidentSession(reset_payload(False), handler=mutation_reset_handler)
            mutation_adapter = Hades2Adapter(
                context=context,
                resident_session=mutation_session,
                time_warp_controller=FakeTimeWarpController(),
            )
            try:
                mutation_adapter.execute(
                    "spawn_reward", {"reward": "EmptyMaxHealthDrop", "requestId": "generation-reset-mutation"}
                )
            except AdapterError as error:
                assert error.code == "lua_error"
            else:
                raise AssertionError("lost Lua generation unexpectedly replayed spawn_reward")
            assert len(mutation_session.calls) == 1
            assert mutation_adapter.preference_dirty is True
            assert mutation_adapter.state["status"] == "waiting"

            module_protocol = json.loads((ROOT / "Modules/hades2/module.json").read_text())["protocolVersion"]
            assert a.game_id == "hades2" and a.display_name == "Hades II" and a.module_protocol_version == module_protocol
            assert a.state["version"] == "1.143476"
            assert "infiniteMoney" in TOGGLES and "gardenQoL" not in TOGGLES and "enemyHealth" in STAT_RULES
            router = JsonlRequestRouter(a, target_running_probe=lambda: False)
            hello = router.handle({"id": "hello", "command": "hello"})
            assert hello["result"]["game"]["protocolVersion"] == module_protocol
            assert set(hello["result"]["game"]) == {
                "id",
                "displayName",
                "protocolVersion",
                "targetApplication",
                "saveManagement",
            }
            assert router.save_service.provider.context.game_path == prep.GAME
            assert router.save_service.provider.context.module_dir == a.context.module_dir
            game_data = base / "Library/Application Support/MacGamingTrainer/hades2"
            assert a.preference_store.path == game_data / "desired-state.json"
            assert a.profile_service.root == game_data / "profiles"

            # Process-query failure preserves existing debugger/session state.
            scan_transport = FakeTransport()
            scan_transport.pid = 4242
            scan_transport.live = True
            scan_adapter = Hades2Adapter(context=context, transport=scan_transport)
            scan_adapter.state.update(pid=4242, connected=True, status="ready", scene="run")
            old_compatibility = adapter_module.preparation.compatibility
            old_run = target_probe_module.subprocess.run

            class FailedProcessQuery:
                returncode = 2
                stdout = ""
                stderr = "ps permission denied"

            try:
                adapter_module.preparation.compatibility = lambda strict=False: {
                    "version": "139672",
                    "steam_build": "24556151",
                    "warnings": [],
                }
                target_probe_module.subprocess.run = lambda *args, **kwargs: FailedProcessQuery()
                try:
                    scan_adapter.scan()
                except RuntimeError as error:
                    assert "查询 Hades II 进程失败" in str(error)
                else:
                    raise AssertionError("target process query failure was misreported as game-not-running")
                assert scan_transport.pid == 4242 and scan_transport.live is True
                assert scan_adapter.state["pid"] == 4242
                assert scan_adapter.state["connected"] is True
            finally:
                adapter_module.preparation.compatibility = old_compatibility
                target_probe_module.subprocess.run = old_run

            state = a.set_desired("infiniteMoney", True)
            assert state["infiniteMoney"] is True and a.preferences["infiniteMoney"] is True
            try:
                a.dispatch(
                    "apply_world_exit",
                    {"doorToken": "exit:test:1", "room": "combat", "reward": "WeaponUpgrade"},
                    "offline-attempt",
                )
            except PresentableError as error:
                assert error.presentation.startswith("hades2.error."), error.presentation
            else:
                raise AssertionError("disconnected exact-exit command was accepted")
            assert "nextRoomReward" not in a.preferences

            saved = a.save_profile(
                "模块化测试",
                {
                    "invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"},
                    "disableAll": {"keyCode": 29, "modifiers": 6144, "keyLabel": "0"},
                },
            )
            assert saved["saved"] and saved["profiles"][0]["name"] == "模块化测试"
            a.preferences["infiniteMoney"] = False
            a._save_preferences()
            loaded = a.load_profile("模块化测试")
            assert loaded["loadedProfile"] == "模块化测试" and a.preferences["infiniteMoney"] is True
            assert loaded["shortcuts"]["invincibility"] == {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}
            assert a.delete_profile("模块化测试")["deleted"]

            calls = []

            def fake_execute(command, params):
                calls.append((command, dict(params)))
                return {"connected": True, "status": "ready"}

            a.execute = fake_execute
            assert a.dispatch("set_stat", {"stat": "enemyHealth", "locked": True, "value": 175}, "r1")["status"] == "ready"
            assert calls[-1][0] == "set_stat"
            for bad in (
                ("set_boon_choice_desired", {"count": 2}),
                ("add_resource", {"resource": "Money", "amount": 1}),
                ("spawn_boon", {"loot": "ZeusUpgrade"}),
                ("set_feature", {"feature": "invincibility", "value": True}),
                ("set_boon_rarity", {"target": "Epic", "multiplier": 100, "forceLegendary": False, "forceDuo": False}),
                ("set_next_room_reward", {"reward": "WeaponUpgrade"}),
                ("set_stat", {"stat": "enemyHealth", "locked": True, "value": 9}),
                ("set_desired", {"feature": "gameSpeed", "value": 20.1}),
                ("set_element", {"element": "Void", "amount": 1}),
            ):
                try:
                    a.dispatch(bad[0], bad[1], "bad")
                except PresentableError as error:
                    assert error.presentation.startswith("hades2.error."), error.presentation
                else:
                    raise AssertionError("invalid Hades command accepted: " + repr(bad))

            a.dispatch("set_resource", {"resource": "Money", "amount": 10}, "resource-id")
            assert calls[-1][1]["requestId"] == "resource-id"

            try:
                a.execute("status", {}, replay=True)
            except TypeError:
                pass
            else:
                raise AssertionError("Adapter.execute still exposes replay implementation controls")
        finally:
            prep.GAME, prep.SAVES, prep.official_display_names = old_game, old_saves, old_names


def test_timeout_policy_and_boundary_ledger() -> None:
    timeouts = {row["name"]: float(row["timeoutSeconds"]) for row in command_metadata()}
    assert timeouts["connect"] == 90.0
    assert timeouts["scan"] > budgets.POST_PREPARATION_SCAN_BUDGET_SECONDS
    assert timeouts["launch"] > budgets.LAUNCH_OPERATION_BUDGET_SECONDS
    assert timeouts["status"] > budgets.STATUS_COMMAND_BUDGET_SECONDS
    assert timeouts["disconnect"] == 12.0
    assert timeouts["connect"] != timeouts["disconnect"]

    class FakeTransport:
        def __init__(self):
            self.pid = 4242
            self.last_duration = 0.125
            self.fail = None
            self.raw_result = None
            self.is_alive = True
            self.calls = 0

        def alive(self):
            return self.is_alive

        def execute(self, source):
            self.calls += 1
            if self.fail is not None:
                raise self.fail
            if self.raw_result is not None:
                return self.raw_result
            return json.dumps(
                {
                    "status": "ready",
                    "scene": "run",
                    "capabilities": {},
                    "desiredFeatures": {},
                    "activeFeatures": {},
                }
            )

        def detach(self):
            self.is_alive = False
            self.pid = None

        def close(self):
            self.detach()

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    with tempfile.TemporaryDirectory(prefix="mgt-boundary-ledger-") as directory:
        context = hades2_adapter_context(Path(directory))
        transport = FakeTransport()
        adapter = Hades2Adapter(context=context, transport=transport)
        adapter.preference_initialized = True
        adapter.preference_dirty = False

        stream = io.StringIO()
        handler = logging.StreamHandler(stream)
        root_logger = logging.getLogger()
        old_level = root_logger.level
        root_logger.setLevel(logging.INFO)
        root_logger.addHandler(handler)
        try:
            adapter.execute("status", {})
            log = stream.getvalue()
            assert "LuaBoundary command=status" in log
            assert "duration=0.125s" in log
            assert "outcome=ok" in log
            assert "crossed_transport=yes" in log
            assert "replay=False" in log

            stream.seek(0)
            stream.truncate(0)
            transport.fail = AdapterError("waiting", "simulated wait")
            try:
                adapter.execute("status", {})
            except AdapterError as error:
                assert error.code == "waiting"
            else:
                raise AssertionError("transport failure was unexpectedly swallowed")
            log = stream.getvalue()
            assert "LuaBoundary command=status" in log
            assert "duration=0.125s" in log
            assert "outcome=waiting" in log
            assert "crossed_transport=no" in log
            assert "replay=False" in log

            stream.seek(0)
            stream.truncate(0)
            transport.fail = None
            transport.raw_result = "{broken"
            try:
                adapter.execute("status", {})
            except AdapterError as error:
                assert error.code == "outcome_unknown"
            else:
                raise AssertionError("malformed Lua JSON unexpectedly decoded")
            log = stream.getvalue()
            assert "LuaBoundary command=status" in log
            assert "outcome=outcome_unknown" in log
            assert "crossed_transport=yes" in log

            stream.seek(0)
            stream.truncate(0)
            transport.fail = None
            transport.raw_result = None
            transport.detach()
            before = transport.calls
            try:
                adapter.execute("status", {})
            except AdapterError as error:
                assert error.code == "disconnected"
            else:
                raise AssertionError("disconnected execute unexpectedly succeeded")
            assert transport.calls == before
            assert "LuaBoundary" not in stream.getvalue()
        finally:
            root_logger.removeHandler(handler)
            root_logger.setLevel(old_level)


def test_runtime_boundary_and_preference_commit_efficiency() -> None:
    runtime_source = (ROOT / "Modules/hades2/backend/runtime/hades.lua").read_text(encoding="utf-8")

    class FakeTransport:
        def __init__(self):
            self.pid = 4242
            self.last_duration = 0.001
            self.last_expression_duration = 0.0
            self.tainted = False
            self.sources = []

        def alive(self):
            return True

        def attach(self, pid):
            self.pid = pid

        def detach(self):
            pass

        def close(self):
            pass

        def execute(self, source):
            self.sources.append(source)
            payload = {
                "status": "ready",
                "scene": "run",
                "capabilities": {},
                "desiredFeatures": {},
                "activeFeatures": {},
                "dormantFeatures": {},
                "featureSupport": {},
                "featureErrors": {},
                "boonRarity": {
                    "target": "Epic",
                    "multiplier": 100.0,
                    "forceLegendary": False,
                    "forceDuo": False,
                },
                "resources": [],
                "elements": [],
                "stats": {},
            }
            return json.dumps(payload)

    with tempfile.TemporaryDirectory(prefix="mgt-runtime-boundary-") as directory:
        base = Path(directory)
        context = hades2_adapter_context(base)
        transport = FakeTransport()
        session = Hades2ResidentSession(transport, bootstrap=runtime_source)

        first_reply = session.status()
        assert session.allows_process_time_warp() is True
        assert "rewards" not in first_reply.payload and "boons" not in first_reply.payload
        assert len(transport.sources) == 1
        first_source_bytes = len(transport.sources[0].encode("utf-8"))
        assert first_source_bytes <= LUA_TRANSPORT_SOURCE_LIMIT_BYTES, (
            f"fresh resident bootstrap exceeds transport source cap: {first_source_bytes}"
        )
        mailbox_capacity = re.search(
            r"#define MGT_MAILBOX_RESULT_CAPACITY UINT32_C\((\d+)\)",
            (ROOT / "Native/CommandMailbox/MailboxProtocol.h").read_text(encoding="utf-8"),
        )
        assert mailbox_capacity, "native mailbox result capacity is not declared"
        assert LUA_TRANSPORT_RESULT_LIMIT_BYTES == int(mailbox_capacity.group(1))
        revision = hashlib.sha256(runtime_source.encode("utf-8")).hexdigest()
        assert revision in transport.sources[0]
        assert '["includeCatalogs"]=false' in transport.sources[0]

        second_reply = session.status()
        assert len(transport.sources) == 2
        assert len(transport.sources[1].encode("utf-8")) < 2_000
        assert revision not in transport.sources[1]
        assert '["includeCatalogs"]=false' in transport.sources[1]
        assert "rewards" not in second_reply.payload and "boons" not in second_reply.payload

        status_payloads = [
            {
                "status": "ready",
                "scene": "run",
                "capabilities": {},
                "desiredFeatures": {},
                "activeFeatures": {},
                "dormantFeatures": {},
                "featureSupport": {},
                "featureErrors": {},
                "boonRarity": {},
                "gatheringProbabilities": {},
                "chaosGateProbability": None,
                "resources": [],
                "elements": [],
                "stats": {},
            },
            {
                "status": "ready",
                "scene": "run",
                "capabilities": {},
                "desiredFeatures": {},
                "activeFeatures": {},
                "dormantFeatures": {},
                "featureSupport": {},
                "featureErrors": {},
                "boonRarity": {},
                "gatheringProbabilities": {},
                "chaosGateProbability": None,
                "resources": [],
                "elements": [],
                "stats": {},
            },
        ]

        def status_handler(fake, record):
            assert record["kind"] == "status"
            return status_payloads.pop(0)

        adapter_session = FakeResidentSession(handler=status_handler, pid=4242)
        adapter = Hades2Adapter(
            context=context,
            resident_session=adapter_session,
            time_warp_controller=FakeTimeWarpController(),
        )
        adapter_session.catalog_payload = {
            "boons": [{"id": "ZeusUpgrade", "name": "Zeus"}],
            "rewards": [{"id": "RoomMoneyDrop", "name": "Gold"}],
            "catalogGeneration": adapter_session.catalog_generation,
        }
        adapter.preference_initialized = True
        adapter.preference_dirty = False
        first = adapter.execute("status", {})
        catalog = adapter.catalog(first["catalogGeneration"])
        assert catalog["rewards"][0]["id"] == "RoomMoneyDrop"
        second = adapter.execute("status", {})
        assert "rewards" not in first and "rewards" not in second
        assert adapter.catalog(second["catalogGeneration"])["boons"][0]["id"] == "ZeusUpgrade"

        # Preference commit efficiency: durable mutations fsync once before crossing Lua.
        pref_context = hades2_adapter_context(base / "pref-commit")
        pref_session = FakeResidentSession(
            {
                "status": "ready",
                "scene": "run",
                "capabilities": {"setFeature": True},
                "desiredFeatures": {},
                "activeFeatures": {},
                "dormantFeatures": {},
                "featureErrors": {},
                "resources": [],
                "elements": [],
                "stats": {},
                "boonRarity": {},
                "gatheringProbabilities": {},
                "chaosGateProbability": None,
            },
            pid=123,
        )
        pref_adapter = Hades2Adapter(
            context=pref_context,
            resident_session=pref_session,
            time_warp_controller=FakeTimeWarpController(),
        )
        pref_adapter.state.update(status="ready", connected=True, capabilities={"setFeature": True})
        save_count = 0
        original_save = pref_adapter.preference_store.save

        def counted_save(preferences):
            nonlocal save_count
            save_count += 1
            return original_save(preferences)

        pref_adapter.preference_store.save = counted_save
        pref_adapter.set_desired("invincibility", True)
        assert save_count == 1, save_count
        assert json.loads((pref_context.data_dir / "desired-state.json").read_text())["invincibility"] is True

        save_count = 0
        pref_adapter.set_boon_rarity_desired(
            {"target": "Epic", "multiplier": 100, "forceLegendary": True, "forceDuo": False}
        )
        assert save_count == 1, save_count
        assert json.loads((pref_context.data_dir / "desired-state.json").read_text())["boonRarity"]["forceLegendary"] is True

        save_count = 0
        pref_adapter.dispatch(
            "apply_world_exit",
            {"doorToken": "exit:test:1", "room": "combat", "reward": "WeaponUpgrade"},
            "world-exit-once",
        )
        assert save_count == 0, save_count
        persisted = json.loads((pref_context.data_dir / "desired-state.json").read_text())
        assert "nextRoomReward" not in persisted and "nextRoomRewardToken" not in persisted

        original_execute = pref_adapter.execute

        def broken_execute(*args, **kwargs):
            raise ValueError("decode bug")

        pref_adapter.execute = broken_execute
        save_count = 0
        try:
            pref_adapter.set_desired("infiniteHealth", True)
        except ValueError as error:
            assert str(error) == "decode bug"
        else:
            raise AssertionError("non-transport desired apply error was hidden")
        assert save_count == 1
        pref_adapter.execute = original_execute


def test_diagnostics_read_only_observation() -> None:
    resident = LuaObservationTransport()
    try:
        resident.evaluate(
            """
            local M = __MacGamingTrainerV1
            ManaDelta = function() end
            M.desiredFeatures.infiniteMana = true
            CurrentRun.Hero.Mana = 12
            local ready = M.dispatch('status', { includeCatalogs = false })
            assert(ready.activeFeatures.infiniteMana and CurrentRun.Hero.Mana == 50,
              'normal status skipped resident reconciliation')

            local replacement = function() end
            ManaDelta = replacement
            CurrentRun.Hero.Mana = 12
            M.terminalActionUnknown = true
            local observed = M.dispatch('status', { includeCatalogs = false })
            assert(observed.runtimeOutcomeUnknown, 'terminal status hid uncertainty')
            assert(ManaDelta == replacement and CurrentRun.Hero.Mana == 12,
              'terminal status restored desired hooks or changed game state')
        """
        )
    finally:
        resident.close()

    class FakeTransport:
        def __init__(self):
            self.pid = 7331
            self.last_duration = 0.02
            self.calls = 0

        def alive(self):
            return True

        def execute(self, source):
            self.calls += 1
            return json.dumps(
                {
                    "status": "ready",
                    "scene": "run",
                    "capabilities": {},
                    "desiredFeatures": {"invincibility": False},
                    "activeFeatures": {"invincibility": False},
                    "nextRoomReward": "WeaponUpgrade",
                }
            )

        def detach(self):
            pass

        def close(self):
            pass

    with tempfile.TemporaryDirectory(prefix="mgt-diagnostics-readonly-") as directory:
        base = Path(directory)
        context = hades2_adapter_context(base / "initialized")
        context.data_dir.mkdir(parents=True)
        pref_path = context.data_dir / "desired-state.json"
        store = Hades2PreferenceStore(pref_path)
        prefs = store.defaults()
        prefs["invincibility"] = True
        store.save(prefs)
        file_before = pref_path.read_bytes()

        transport = FakeTransport()
        adapter = Hades2Adapter(context=context, transport=transport, time_warp_controller=FakeTimeWarpController())
        assert adapter.preference_dirty is True
        preferences_before = json.loads(json.dumps(adapter.preferences))

        adapter.observe_runtime()
        assert transport.calls == 1
        assert adapter.state["desiredFeatures"]["invincibility"] is False
        assert adapter.preference_dirty is True
        assert adapter.preferences == preferences_before
        assert pref_path.read_bytes() == file_before

        adapter.preference_dirty = False
        adapter.observe_runtime()
        assert transport.calls == 2
        assert adapter.state["nextRoomReward"] == "WeaponUpgrade"
        assert "nextRoomReward" not in adapter.preferences
        assert "nextRoomRewardToken" not in adapter.preferences
        assert pref_path.read_bytes() == file_before

        context2 = hades2_adapter_context(base / "uninitialized")
        context2.data_dir.mkdir(parents=True)
        transport2 = FakeTransport()
        adapter2 = Hades2Adapter(context=context2, transport=transport2, time_warp_controller=FakeTimeWarpController())
        assert adapter2.preference_initialized is False
        adapter2.observe_runtime()
        assert adapter2.preference_initialized is False
        assert not (context2.data_dir / "desired-state.json").exists()

        try:
            adapter2.execute("set_feature", {"feature": "invincibility", "value": True}, read_only=True)
        except TypeError:
            pass
        else:
            raise AssertionError("execute still exposes the ambiguous read_only flag")
        assert transport2.calls == 1


if __name__ == "__main__":
    test_adapter_generation_recovery_and_dispatch()
    test_timeout_policy_and_boundary_ledger()
    test_runtime_boundary_and_preference_commit_efficiency()
    test_diagnostics_read_only_observation()
    print("hades2_adapter_runtime_contracts_ok")
