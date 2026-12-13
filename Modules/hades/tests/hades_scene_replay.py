"""Ordered Hades I transitions through the shipping router, adapter, worker and resident."""

from itertools import count
from pathlib import Path
import sys
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).resolve().parent)]

from replay_trace import Replay, run_isolated  # noqa: E402


def run(home, *, observe=None):
    from hades_lua_fixture import PersistentGameLua, WorkerRuntime
    from core.adapter import GameAdapterContext
    from core.protocol import JsonlRequestRouter
    from games.hades import config, lldb_worker
    from games.hades.adapter import HadesAdapter
    from games.hades.schema import default_preferences

    # Only the test Lua interpreter receives resident calls. No process discovery,
    # native transport, game executable or user preference path is available.
    game = PersistentGameLua()
    runtime = WorkerRuntime(lldb_worker.HadesLLDBWorker(game))
    context = GameAdapterContext.from_manifest(config.MODULE_MANIFEST, home=home)
    adapter = HadesAdapter(context, runtime=runtime, locate_process=lambda: (game.pid, str(home / "fixture")))
    router = JsonlRequestRouter(adapter, target_running_probe=lambda: False)
    adapter.preferences.save(dict(default_preferences(), infiniteMoney=True))
    trace = Replay("hades-journey", dict(pid=game.pid, objectId=40000, money=100, metaPoints=5, infiniteMoney=True))
    game.native("""
        RoomSetData = {}
        CurrentRun.Hero.IsDead = true
        CurrentRun.CurrentRoom = { Name = 'B_Boss01' }
        CurrentDeathAreaRoom = { Name = 'DeathArea' }
        effects = {}
        function UpdateMoneyUI(v) table.insert(effects, tick .. ':money:' .. v) end
        function UpdateResourceUI(k, v) table.insert(effects, tick .. ':' .. k .. ':' .. v) end
    """)
    owners = {}
    nonces = count(1)

    def step(tick, label, scene, room, owner, money, points, effects, *, source="", command="status",
             params=None, request_id=None, error=None):
        key = request_id or label
        reply = None

        def perform():
            nonlocal reply
            game.native(f"tick = {tick}; " + source)
            reply = router.handle(dict(id=key, command=command, params=params or {}))
            row = reply["result" if reply["ok"] else "state"]
            hero = row["target"]["heroId"]
            if not isinstance(hero, str) or hero != row["heroId"]:
                raise ValueError(f"invalid Hero target: {row['target']!r}")
            # Treat tokens as opaque. A reused object number must not restore
            # an older owner's identity, even if the old receipt is replayed.
            actual_owner = owners.setdefault(hero, label) if hero else None
            return dict(
                id=reply["id"], ok=reply["ok"], error=reply.get("error"), scope=reply["targetScope"],
                sends=[call.args[1].get("requestId") for call in commands.call_args_list],
                scene=row["scene"], room=row.get("roomName"), status=row["status"], owner=actual_owner,
                hero=row["heroReady"], resources=row["resourcesReady"], world="world" in row,
                money=row["money"], points=row["resources"]["MetaPoints"],
                desired=row["features"]["infiniteMoney"], active=row["activeFeatures"]["infiniteMoney"],
                dormant=row["dormantFeatures"]["infiniteMoney"], effects=game.value("table.concat(effects, '|')"),
            )

        trace.check(label, tick, perform, dict(
            id=key, ok=error is None, error=error, scope=dict(kind="process", pid=game.pid),
            sends=[name for when, name in [(10, "edit"), (40, "permanent")] if tick >= when],
            scene=scene, room=room, status="waiting" if scene == "loading" else "ready", owner=owner,
            hero=owner is not None, resources=True, world=room == "RoomOpening",
            money=money, points=points, desired=True, active=scene == "run", dormant=scene != "run", effects=effects,
        ))
        if observe is not None:
            observe(label, adapter, game, commands, reply)
        return reply

    with (
        patch.object(lldb_worker, "uuid", SimpleNamespace(uuid4=lambda: SimpleNamespace(hex=f"{next(nonces):032x}"))),
        patch.object(runtime, "command", wraps=runtime.command) as commands,
    ):
        try:
            house = step(0, "house", "house", "DeathArea", "house", 100, 5, "", command="connect")
            edit = dict(field="money", value=71, target=house["result"]["target"])
            gold = "10:money:71"
            step(10, "edit", "house", "DeathArea", "house", 71, 5, gold, command="set_value", params=edit)
            step(20, "court", "courtyard", "RoomPreRun", "court", 71, 5, gold,
                 source="CurrentDeathAreaRoom.Name = 'RoomPreRun'; CurrentRun.Hero.ObjectId = 40001")
            step(30, "start", "loading", None, None, 0, 5, gold, source="""
                CurrentDeathAreaRoom = nil
                CurrentRun = { Hero = { Health = 50, MaxHealth = 50, Traits = {} }, Money = 0, NumRerolls = 0 }
            """)
            both = gold + "|40:MetaPoints:23"
            step(40, "permanent", "loading", None, None, 0, 23, both,
                 command="set_resource", params=dict(resource="MetaPoints", value=23))
            step(50, "unowned", "loading", None, None, 0, 23, both,
                 command="set_value", params=dict(field="money", value=11),
                 error=dict(code="stale_target", presentation="hades.error.staleTarget"))
            step(60, "run", "run", "RoomOpening", "run", 0, 23, both,
                 source="CurrentRun.CurrentRoom = { Name = 'RoomOpening' }; CurrentRun.Hero.ObjectId = 40000")
            # The identical request returns the frozen House receipt, not a
            # second edit or a fresh snapshot from the new run.
            step(70, "duplicate", "house", "DeathArea", "house", 71, 5, both,
                 request_id="edit", command="set_value", params=edit)
            step(80, "readback", "run", "RoomOpening", "run", 0, 23, both)
            step(90, "death", "loading", "RoomOpening", "run", 0, 23, both,
                 source="CurrentRun.Hero.IsDead = true; CurrentRun.Hero.HandlingDeath = true")
            step(100, "return", "house", "DeathArea", "return", 0, 23, both, source="""
                CurrentDeathAreaRoom = { Name = 'DeathArea' }
                CurrentRun.Hero.HandlingDeath = nil; CurrentRun.Hero.ObjectId = 40002
            """)
            return trace.report()
        finally:
            adapter.close()


if __name__ == "__main__":
    run_isolated(run)
