"""Drive synthetic engine transitions through the resident and public command router."""

from itertools import count
import json
import os
from pathlib import Path
import sys
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests"), str(Path(__file__).resolve().parent)]

from replay_trace import Replay, run_isolated  # noqa: E402


def run(home):
    from core.protocol import JsonlRequestRouter
    from games.hades2 import preparation, resident_session
    from games.hades2.adapter import Hades2Adapter
    from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
    from offline_lua_transport import OfflineLuaTransport

    os.environ.update(
        MGT_PROFILE_EVENTS=str(home / "events"),
        MGT_PROFILE_OPERATIONS="0",
        MGT_PROFILE_TRAITS="2",
        MGT_PROFILE_CATALOG="4",
        MGT_PROFILE_RESOURCES="4",
    )
    game = home / "synthetic.app"
    target = SimpleNamespace(pid=4242, bundle_path=game, executable_path=game / "fixture")
    trace = Replay("hades2-journey", dict(pid=target.pid, lifetime="fixture-a", slot=1, health=100, traits=2))
    transport = OfflineLuaTransport()
    adapter = Hades2Adapter(
        transport=transport,
        context=hades2_adapter_context(home),
        game_path=game,
        time_warp_controller=FakeTimeWarpController(),
        identity=lambda _pid: "fixture-a",
    )
    router = JsonlRequestRouter(adapter, target_running_probe=lambda: False)

    def advance(seconds):
        nonlocal clock
        clock += seconds

    clock = 0.0
    timeline = SimpleNamespace(monotonic=lambda: clock, sleep=advance)

    def step(tick, name, source, command, expected, effects=(), params=None):
        nonlocal clock
        clock = tick / 1000

        def perform():
            transport.execute(f"fixtureTick={tick}; {source}; return '{{}}'")
            reply = router.handle(dict(id=name, command=command, params=params or {}))
            if not reply["ok"] or reply["id"] != name:
                raise ValueError(reply.get("error", reply["id"]))
            result = reply["result"]
            observed = {key: result[key] for key in expected if key in result}
            if "traits" in expected:
                observed["traits"] = len(result["currentRunTraits"])
            emitted = transport.execute("return __MacGamingTrainerV1.json(table.concat(fixtureEvents, ','))")
            return dict(state=observed, scope=reply["targetScope"], effects=json.loads(emitted))

        scope = {"kind": "process", "pid": 4242} if target else {"kind": "observation"}
        trace.check(name, tick, perform, dict(state=expected, scope=scope, effects=",".join(effects)))

    nonces = count(1)
    # Only the local Lua pipe is attached. Neither process discovery nor an
    # installed game's resources can be reached, including during scan/cleanup.
    with (
        patch.object(resident_session, "time", timeline),
        patch.object(adapter, "_locate_target", side_effect=lambda: target),
        patch.object(preparation, "resolve_paths", return_value=(game, None, None)),
        patch.object(
            preparation,
            "compatibility",
            return_value=dict(version=preparation.VERSION, steam_build=preparation.STEAM_BUILD, game=str(game)),
        ),
        patch.object(
            resident_session, "uuid", SimpleNamespace(uuid4=lambda: SimpleNamespace(hex=f"{next(nonces):032x}"))
        ),
    ):
        try:
            step(
                0,
                "crossroads",
                """
                fixtureEvents = {}
                GetTime = function() return fixtureTick / 1000 end
                CurrentHubRoom = {}; CurrentRun.CurrentRoom = CurrentHubRoom
            """,
                "connect",
                dict(scene="crossroads", status="ready", health=100, traits=2, catalogGeneration="1".zfill(32)),
            )
            step(
                10,
                "first-room",
                """
                CurrentHubRoom = nil; CurrentRun.CurrentRoom = { Name = 'F_Intro', ExitsUnlocked = true }
                MapState.ActiveObstacles = {}; CheckRoomExitsReady = function() return true end
                CurrentRun.Hero.Health = 75
                local dispatch = __MacGamingTrainerV1.dispatch
                __MacGamingTrainerV1.dispatch = function(command, ...)
                    if command ~= "status" then table.insert(fixtureEvents, command) end
                    return dispatch(command, ...)
                end
            """,
                "status",
                dict(scene="run", health=75, traits=2, facilityReason="hades2.facility.unavailable.native"),
            )
            step(
                20,
                "boon-picker",
                """
                ScreenAnchors.ChoiceScreen = { Name = "UpgradeChoice", Source = { Name = "ZeusUpgrade" } }
                ActiveScreens.UpgradeChoice = ScreenAnchors.ChoiceScreen
            """,
                "status",
                dict(scene="run", health=75, facilityReason="hades2.facility.unavailable.scene"),
            )
            step(
                30,
                "trait-tray",
                """
                ScreenAnchors.ChoiceScreen = nil; ActiveScreens.UpgradeChoice = nil
                ActiveScreens.TraitTrayScreen = {}
                thread = function(f, screen) f(screen) end
                TraitTrayScreenClose = function(screen)
                    table.insert(fixtureEvents, "close"); ActiveScreens.TraitTrayScreen = nil
                end
            """,
                "set_vital",
                dict(health=57),
                ["close", "set_vital"],
                dict(vital="health", field="current", value=57),
            )
            effects = ["close", "set_vital"]
            step(
                100,
                "death",
                """
                CurrentRun.Hero.IsDead = true; SessionMapState.HandlingDeath = true
            """,
                "status",
                dict(scene="main_menu", status="waiting", health=None, traits=0),
                effects,
            )
            step(
                110,
                "slot-change",
                """
                GameState = { Resources = { Money = 17, MetaCurrency = 3 },
                    LifetimeResourcesGained = {}, RunHistory = {}, LootPickups = {} }
                CurrentRun = { Hero = { ObjectId = 2, Health = 42, MaxHealth = 42, Mana = 4, MaxMana = 4,
                    Traits = {}, TraitDictionary = {}, Elements = {}, Ammo = {} },
                    CurrentRoom = {}, NumRerolls = 0 }
                CurrentHubRoom = CurrentRun.CurrentRoom; SessionMapState = {}
            """,
                "status",
                dict(scene="crossroads", status="ready", health=42, money=17, traits=0),
                effects,
            )
            target = None
            step(
                120,
                "exit",
                "",
                "scan",
                dict(
                    connected=False,
                    pid=None,
                    status="not_running",
                    scene="unknown",
                    health=None,
                    money=None,
                    catalogGeneration=None,
                ),
                effects,
            )
            return trace.report()
        finally:
            adapter.close()


if __name__ == "__main__":
    run_isolated(run)
