"""Replay real resident receipts from generated Hades equipment and sell-menu journeys."""

import ast
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

from hades_lua_fixture import PersistentGameLua, adapter_for
from core.protocol import JsonlRequestRouter
from games.hades.command_contract import COMMAND_SPECS
from games.hades.recovery import HadesRecoveryJournal
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs  # noqa: E402

MGT_PLATFORM = "both"
MODULE = ROOT / "Modules/hades"


class Captured(PersistentGameLua):
    def __init__(self):
        super().__init__()
        self.frames = []
        # Same native-shaped engine as the House ownership test, without executing that suite.
        module = ast.parse((MODULE / "tests/test_hades_runtime.py").read_text())
        harness = next(ast.literal_eval(node.value) for node in module.body
                       if isinstance(node, ast.Assign) and any(
                           isinstance(t, ast.Name) and t.id == "harness" for t in node.targets))
        self.native(harness.split("\nlocal runtime = assert(load(SOURCE))()", 1)[0])
        self.native("""
            RoomSetData = {}; _threads = {}; ActiveScreens = {}; opens = 0
            CurrentDeathAreaRoom = { Name = 'DeathArea' }
            CurrentRun.CurrentRoom = { Name = 'A_Combat01' }
            local equip = EquipAssist
            function EquipAssist(...) coroutine.yield(); return equip(...) end
            function IsScreenOpen(name) return ActiveScreens[name] ~= nil end
            function thread(callback) callback() end
            function OpenSellTraitMenu() opens = opens + 1; ActiveScreens.SellTraitMenu = {} end
        """)

    def execute(self, source, *, mutating=False):
        reply = super().execute(source, mutating=mutating)
        self.frames.append(json.loads(json.dumps(reply)))
        if reply.get("state") == "pending":
            self.native("scheduled = table.remove(_threads, 1).thread; assert(coroutine.resume(scheduled))")
        elif reply.get("state") == "running":
            self.native("assert(coroutine.resume(scheduled))")
        return reply


def capture(home):
    adapter, _, game, _ = adapter_for(home, Captured())
    router = JsonlRequestRouter(adapter, target_running_probe=lambda: False)
    rows = []

    def step(command, **params):
        request = dict(id=f"s{len(rows)}", command=command, params=params)
        game.frames.clear()
        reply = router.handle(request)
        assert reply["ok"], reply
        result = reply["result"]
        frames = list(game.frames)
        assert router.handle(request) == reply and game.frames == frames
        rows.append(dict(request=request, expected=result, frames=frames, timeout=COMMAND_SPECS[command].timeout_seconds))
        return result

    try:
        house = step("connect")
        game.native("TraitData.ReincarnationTrait.ChamberThresholds = nil")
        game.frames.clear()
        refusal = dict(id="refused", command="add_trait",
                       params=dict(trait="ReincarnationTrait", level=1, rarity="Rare", target=house["target"]))
        rejected = router.handle(refusal)
        assert rejected["error"]["code"] == "runtime_not_ready"
        assert rejected["error"]["presentation"] == "hades.error.unsupportedTrait"
        assert [row["state"] for row in game.frames] == ["pending", "error"]
        assert game.frames[-1]["mutationStarted"] is False
        assert router.handle(refusal) == rejected and len(game.frames) == 2
        rows[0]["refusal"] = dict(request=refusal, frames=list(game.frames), error=rejected["error"])
        game.native("TraitData.ReincarnationTrait.ChamberThresholds = { 25, 50 }")
        for name, rarity in (("ReincarnationTrait", "Rare"), ("FuryAssistTrait", "Legendary")):
            state = step("add_trait", trait=name, level=1, rarity=rarity, target=house["target"])
            states = ["pending", "running", "complete"] if name == "FuryAssistTrait" else ["pending", "complete"]
            assert [row["state"] for row in game.frames] == states
            if "running" in states:
                assert game.frames[1]["mutationStarted"] is True and game.frames[2]["mutationStarted"] is True
            assert state["traits"][-1]["name"] == name, state
        assert game.value("GameState.LastAwardTrait, GameState.LastAssistTrait") == "ReincarnationTrait\tFuryAssistTrait"
        game.native("CurrentDeathAreaRoom = nil; CurrentRun.Hero.ObjectId = 22")
        run = step("status")
        assert run["canOpenSellTraits"] and run["target"] != house["target"]
        sold = step("open_sell_traits", target=run["target"])
        assert not sold["canOpenSellTraits"] and game.value("opens") == "1"
        game.native("CurrentDeathAreaRoom = { Name = 'DeathArea' }; CurrentRun.Hero.ObjectId = 33")
        back = step("status")
        assert back["scene"] == "house" and back["traits"] == state["traits"]
        # A fresh request for the owner already in the slot may be a true no-op.
        again = step("add_trait", trait="ReincarnationTrait", level=1, rarity="Rare", target=back["target"])
        assert again["traits"] == back["traits"]
        assert [(row["state"], row["mutationStarted"]) for row in game.frames] == [
            ("pending", False), ("complete", False)]
        return rows
    finally:
        adapter.close()


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    rows = capture(root)
    (root / "rows.json").write_text(json.dumps(rows))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "Equipment"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, MODULE / "worker/HadesPreferences.swift", MODULE / "worker/HadesCatalog.swift",
        MODULE / "worker/HadesColdConnect.swift", MODULE / "worker/HadesResidentScene.swift",
        MODULE / "worker/HadesEquipment.swift", MODULE / "tests/fixtures/Equipment.swift", "-o", binary,
    ], check=True, timeout=90)
    process = launch_worker_fixture([str(binary), str(root), str(MODULE / "backend")], journey="hades.equipment",
                                    budgets={"hades.equipment": 15}, capture_output=True, text=True, check=True)
    counts = process.stdout.splitlines()
    assert counts == ["normal 5 13", "badPending-1 1 1", "dropped-1 1 2", "stale-1 1 2", "wrongEquipment-1 1 2", "duplicate-1 1 2",
                      "cancelled-1 1 3", "started-1 1 2", "wrongHero-1 1 2",
                      "lostAck-1 1 2", "regressed-2 2 5", "unchanged-4 3 7", "lostAck-4 3 7"], counts
    for line in counts[1:]:
        label = line.split()[0]
        pending = HadesRecoveryJournal(root / label).describe()
        if label == "cancelled-1":
            assert pending is None
            continue
        assert pending["method"] == ("open_sell_traits" if label.endswith("-4") else "add_trait")
        if label.startswith("lostAck"):
            assert pending["outcome"] == "confirmed" and pending["receipt"]["requestId"] == "s" + label[-1]
        else:
            assert pending["outcome"] == "unknown" and pending["receipt"] is None
    print("hades_connected_equipment_ok")
