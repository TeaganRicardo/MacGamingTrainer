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
            function restoreEquipment()
                CurrentRun.Hero.Traits = {}
                CurrentRun.Hero.AssistWeapons = {}
                EquipKeepsake(CurrentRun.Hero, GameState.LastAwardTrait)
                equip(CurrentRun.Hero, GameState.LastAssistTrait)
            end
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


def capture(home, *, switching=False):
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

    def invalid_inputs(*overrides):
        row = rows[-1]
        sent = row["request"]
        samples = []
        for index, changed in enumerate(overrides):
            game.frames.clear()
            request = dict(id=f"invalid-{sent['id']}-{index}", command=sent["command"],
                           params={**sent["params"], **changed})
            reply = router.handle(request)
            assert reply["error"]["code"] == "invalid_value" and game.frames == []
            samples.append(dict(request=request, error=reply["error"]))
        row["invalid"] = samples

    def refusal_case(command, presentation, **params):
        game.frames.clear()
        refusal = dict(id=f"refused-{len(rows)}", command=command, params=params)
        rejected = router.handle(refusal)
        assert rejected["error"]["code"] == "runtime_not_ready"
        assert rejected["error"]["presentation"] == presentation
        assert [row["state"] for row in game.frames] == ["pending", "error"]
        assert game.frames[-1]["mutationStarted"] is False
        assert router.handle(refusal) == rejected and len(game.frames) == 2
        rows[-1]["refusal"] = dict(request=refusal, frames=list(game.frames), error=rejected["error"])

    try:
        house = step("connect")
        game.native("TraitData.ReincarnationTrait.ChamberThresholds = nil")
        refusal_case("add_trait", "hades.error.unsupportedTrait", trait="ReincarnationTrait",
                     level=1, rarity="Rare", target=house["target"])
        game.native("TraitData.ReincarnationTrait.ChamberThresholds = { 25, 50 }")
        for name, rarity in (("ReincarnationTrait", "Rare"), ("FuryAssistTrait", "Legendary")):
            state = step("add_trait", trait=name, level=1, rarity=rarity, target=house["target"])
            states = ["pending", "running", "complete"] if name == "FuryAssistTrait" else ["pending", "complete"]
            assert [row["state"] for row in game.frames] == states
            if "running" in states:
                assert game.frames[1]["mutationStarted"] is True and game.frames[2]["mutationStarted"] is True
            assert state["traits"][-1]["name"] == name, state
        assert game.value("GameState.LastAwardTrait, GameState.LastAssistTrait") == "ReincarnationTrait\tFuryAssistTrait"
        if switching:
            switch_equipment(game, step, refusal_case, house["target"], state["traits"])
            return rows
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
        keep = next(row for row in again["traits"] if row["name"] == "ReincarnationTrait")
        same = step("update_trait", instanceId=keep["instanceId"], rarity="Rare", level=1, target=back["target"])
        assert same["traits"] == again["traits"] and game.frames[-1]["mutationStarted"] is False
        game.native("""
            CurrentDeathAreaRoom = nil
            CurrentRun.Hero.ObjectId = 44
            TraitData.CooldownTrait = { Name = "CooldownTrait", RoomCooldown = 3 }
            function IncrementTraitCooldown(t, n) t.CurrentCooldown = math.min(t.CurrentCooldown + n, t.RoomCooldown) end
            CurrentRun.Hero.Traits = {
                { Name = "PoseidonTrait", Rarity = "Common" },
                { Name = "TemporaryTrait", Id = "a", RemainingUses = 3 },
                { Name = "TemporaryTrait", Id = "b", RemainingUses = 6 },
                { Name = "CooldownTrait", CurrentCooldown = 1, RoomCooldown = 3 },
            }
        """)
        owner = step("status")
        original, first, second, timer = owner["traits"]
        target = owner["target"]
        assert original["name"] == "PoseidonTrait" and first["instanceId"] != second["instanceId"]
        updated = step("update_trait", instanceId=original["instanceId"], rarity="Rare", level=3, target=target)
        replacement = next(row for row in updated["traits"] if row["name"] == original["name"])
        assert replacement["instanceId"] != original["instanceId"] and replacement["level"] == 3
        removed = step("remove_trait", instanceId=replacement["instanceId"], target=target)
        assert removed["traits"] == [first, second, timer]
        changed = step("set_trait_uses", instanceId=first["instanceId"], uses=4, target=target)
        assert changed["traits"][0]["remainingUses"] == 4 and changed["traits"][1] == second
        exhausted = step("set_trait_uses", instanceId=first["instanceId"], uses=0, target=target)
        assert exhausted["traits"] == [second, timer]
        refreshed = step("refresh_trait", instanceId=timer["instanceId"], target=target)
        assert refreshed["traits"][1]["cooldown"] == 3
        expired = step("expire_trait", instanceId=second["instanceId"], target=target)
        assert expired["traits"] == [refreshed["traits"][1]]
        game.native("""
            TraitData.ChaosCurseTrapDamageTrait = { Name = "ChaosCurseTrapDamageTrait" }
            TraitData.ChaosBlessingTrapDamageTrait = { Name = "ChaosBlessingTrapDamageTrait" }
            local curse, blessing = "ChaosCurseTrapDamageTrait", "ChaosBlessingTrapDamageTrait"
            function fixtureCurse(id)
                table.insert(CurrentRun.Hero.Traits, {
                    Name = curse, Id = id, RemainingUses = 1, LastCurseName = curse, LastBlessingName = blessing,
                    OnExpire = { TraitData = { Name = blessing, Id = id, Rarity = "Epic", LastCurseName = curse,
                                               LastBlessingName = blessing } },
                })
            end
            fixtureCurse("first")
        """)
        curse = step("status")["traits"][-1]
        blessed = step("expire_trait", instanceId=curse["instanceId"], target=target)["traits"][-1]
        assert blessed["name"] == curse["blessing"] and blessed["curse"] == curse["name"]
        assert blessed["rarity"] == "Epic"
        game.native('fixtureCurse("cancel")')
        cancel = step("status")["traits"][-1]
        cancelled = step("remove_trait", instanceId=cancel["instanceId"], target=target)
        assert cancelled["traits"] == [refreshed["traits"][1], blessed]
        game.native('fixtureCurse("zero")')
        zero = step("status")["traits"][-1]
        granted = step("set_trait_uses", instanceId=zero["instanceId"], uses=0, target=target)["traits"]
        assert granted[:-1] == cancelled["traits"] and granted[-1]["instanceId"] != blessed["instanceId"]
        assert granted[-1]["blessing"] == blessed["name"] and granted[-1]["curse"] == curse["name"]
        game.native("""
            TraitData.TrapDamageTrait = { Name = "TrapDamageTrait", Slot = "Melee", RarityLevels = { Common = {}, Rare = {} } }
            TraitData.ZeusWeaponTrait = { Name = "ZeusWeaponTrait", RequiredWeapon = "Missing", Slot = "Melee",
                                          RarityLevels = { Common = {} } }
            local curse, blessing = "ChaosCurseTrapDamageTrait", "ChaosBlessingAlphaStrikeTrait"
            TraitData[blessing] = { Name = blessing, RarityLevels = { Epic = {} } }
            LootData = { TrialUpgrade = { PermanentTraits = { blessing }, TemporaryTraits = { curse } } }
            local process = GetProcessedTraitData
            local nextID = 0
            function GetProcessedTraitData(args)
                local row = process(args)
                if args.TraitName == curse or args.TraitName == blessing then
                    nextID = nextID + 1
                    row.Id = "generated-" .. nextID
                end
                return row
            end
        """)
        refusal_case("add_trait", "hades.error.traitWeaponRequired", trait="ZeusWeaponTrait",
                     rarity="Common", level=1, target=target)
        boon = dict(trait="TrapDamageTrait", rarity="Rare", target=target)
        first_grant = step("add_trait", level=2, **boon)["traits"][-1]
        assert first_grant["level"] == 2 and first_grant["rarity"] == "Rare"
        invalid_inputs(dict(trait="ChaosCurseTrapDamageTrait", rarity="Common", level=1),
                       dict(trait="ChaosBlessingAlphaStrikeTrait"), dict(level=0), dict(level=101), dict(level=True))
        game.native("TraitData.ZeusWeaponTrait.RequiredWeapon = nil")
        refusal_case("add_trait", "hades.error.traitSlotOccupied", trait="ZeusWeaponTrait",
                     rarity="Common", level=1, target=target)
        second_grant = step("add_trait", level=1, **boon)["traits"][-1]
        assert second_grant["level"] == 3 and first_grant["instanceId"] != second_grant["instanceId"]
        pair = dict(blessing="ChaosBlessingAlphaStrikeTrait", curse="ChaosCurseTrapDamageTrait",
                    rarity="Epic", encounters=4, target=target)
        first_pair = step("add_chaos_pair", **pair)["traits"][-1]
        assert first_pair["name"] == first_pair["curse"] == pair["curse"]
        assert first_pair["blessing"] == pair["blessing"] and first_pair["remainingUses"] == 4
        invalid_inputs(dict(blessing=boon["trait"]), dict(curse=boon["trait"]), dict(rarity="Heroic"),
                       dict(encounters=0), dict(encounters=101), dict(encounters=False), dict(encounters=2.5))
        second_pair = step("add_chaos_pair", **pair)["traits"]
        assert second_pair[-2] == first_pair and second_pair[-1]["instanceId"] != first_pair["instanceId"]
        # The curse itself is Common. Only expiry reveals the paired blessing's rarity.
        assert first_pair["rarity"] == "Common"
        revealed = step("expire_trait", instanceId=first_pair["instanceId"], target=target)["traits"]
        assert revealed[-2] == second_pair[-1]
        assert revealed[-1]["name"] == pair["blessing"] and revealed[-1]["rarity"] == pair["rarity"]
        assert revealed[-1]["curse"] == pair["curse"]
        game.native('TraitData.ChaosBlessingAmmoTrait = { Name = "ChaosBlessingAmmoTrait", RarityLevels = { Epic = {} } }')
        direct = step("add_trait", trait="ChaosBlessingAmmoTrait", rarity="Epic", level=1, target=target)["traits"]
        assert direct[:-1] == revealed and direct[-1]["name"] == "ChaosBlessingAmmoTrait"
        assert "curse" not in direct[-1] and "blessing" not in direct[-1]
        edited = step("update_trait", instanceId=revealed[-1]["instanceId"], rarity="Epic", level=1, target=target)
        restored = edited["traits"][-1]
        assert restored["instanceId"] != revealed[-1]["instanceId"]
        assert restored["curse"] == pair["curse"] and restored["blessing"] == pair["blessing"]
        # Visit a level-only copy before the second Rare grant. The resident
        # representative must follow that traversal, not the sorted token list.
        game.native("""
            local traits, keys = CurrentRun.Hero.Traits, {}
            for key, item in ipairs(traits) do
                if item.Name == "TrapDamageTrait" then keys[#keys + 1] = key end
            end
            local a, b, c = table.unpack(keys)
            traits[a], traits[b], traits[c] = traits[b], traits[c], traits[a]
        """)
        mixed = step("add_trait", trait=boon["trait"], level=2, rarity="Common", target=target)["traits"]
        grown = next(row for row in mixed if row["name"] == boon["trait"])
        assert grown["level"] == 5 and grown["rarity"] == "Rare"
        assert grown["limitation"] == "duplicateName" and not grown["canEdit"] and not grown["canRemove"]
        previous = second_grant["memberRarities"]
        ranks = grown["memberRarities"]
        assert {grown["rarityOwner"]} == previous.keys() - first_grant["memberRarities"].keys()
        assert ranks[grown["rarityOwner"]] == "Rare"
        assert {key: ranks[key] for key in previous} == previous
        assert sorted(ranks[key] for key in ranks.keys() - previous.keys()) == ["", "Common"]
        # The displayed Rare cannot prove a new Rare grant on an already mixed group.
        continued = step("add_trait", level=1, **boon)["traits"]
        stacked = next(row for row in continued if row["name"] == boon["trait"])
        assert stacked["level"] == 6 and stacked["limitation"] == "duplicateName"
        assert not stacked["canEdit"] and not stacked["canRemove"]
        # A Common-only trait has no explicit rank even on its first physical member.
        game.native('TraitData.BouldyBlessing_Armor = { Name = "BouldyBlessing_Armor" }')
        for level in (1, 2):
            plain = step("add_trait", trait="BouldyBlessing_Armor", level=1, rarity="Common", target=target)
            assert plain["traits"][-1]["level"] == level and plain["traits"][-1]["rarity"] == "Common"
        # The last valid snapshot still advertises the cooldown, but the
        # physical owner has since expired in the resident.
        game.native("CurrentRun.Hero.Traits = {}")
        refusal_case("refresh_trait", "hades.error.staleTrait", instanceId=timer["instanceId"], target=target)
        return rows
    finally:
        adapter.close()


def switch_equipment(game, step, refusal_case, target, original):
    game.native("""
        ownerSave = GameState
        TraitData.BonusMoneyTrait = { Name = "BonusMoneyTrait", Slot = "Keepsake", ChamberThresholds = { 25, 50 },
            RarityLevels = { Common = {}, Rare = {}, Epic = {} } }
        TraitData.DusaAssistTrait = { Name = "DusaAssistTrait", Slot = "Assist",
            AddAssist = { WeaponName = "DusaAssistWeapon" }, RarityLevels = { Common = {}, Rare = {} },
            KeepsakeRarityGameStateRequirements = {
                { AssistUpgradeLevel = { Name = "DusaAssistTrait", Level = 0 } },
                { AssistUpgradeLevel = { Name = "DusaAssistTrait", Level = 1 } },
            } }
    """)
    keep, assist = "BonusMoneyTrait", "DusaAssistTrait"
    prior_assist, new_keep = step("add_trait", trait=keep, rarity="Rare", level=1, target=target)["traits"]
    assert prior_assist == original[1] and new_keep["name"] == keep and new_keep["rarity"] == "Rare"
    preserved, new_assist = step("add_trait", trait=assist, rarity="Rare", level=1, target=target)["traits"]
    assert preserved == new_keep and new_assist["name"] == assist and new_assist["rarity"] == "Rare"
    unchanged, upgraded = step("update_trait", instanceId=new_keep["instanceId"], rarity="Epic",
                               level=1, target=target)["traits"]
    assert unchanged == new_assist and upgraded["instanceId"] != new_keep["instanceId"]
    assert upgraded["name"] == keep and upgraded["rarity"] == "Epic"
    game.native("""
        assert(GameState == ownerSave and GameState.LastAwardTrait == "BonusMoneyTrait")
        assert(GameState.LastAssistTrait == "DusaAssistTrait" and GameState.AssistUnlocks.DusaAssistTrait == 1)
        assert(GameState.KeepsakeChambers.BonusMoneyTrait == 75)
        assert(#CurrentRun.Hero.AssistWeapons == 1 and CurrentRun.Hero.AssistWeapons[1].TraitName == "DusaAssistTrait")
        assert(GameState.KeepsakeChambers.ReincarnationTrait == 25 and GameState.AssistUnlocks.FuryAssistTrait == 4)
        CurrentDeathAreaRoom = nil; CurrentRun.Hero.ObjectId = 80
    """)
    run = step("status")
    game.native('CurrentDeathAreaRoom = { Name = "DeathArea" }; CurrentRun.Hero.ObjectId = 81; restoreEquipment()')
    back = step("status")
    assert run["scene"] == "run" and back["scene"] == "house" and run["target"] != back["target"]
    assert [(row["name"], row["rarity"]) for row in back["traits"]] == [(keep, "Epic"), (assist, "Rare")]
    assert {t["instanceId"] for t in run["traits"]}.isdisjoint(t["instanceId"] for t in back["traits"])
    same = step("add_trait", trait=assist, rarity="Rare", level=1, target=back["target"])
    assert same["traits"] == back["traits"] and game.frames[-1]["mutationStarted"] is False

    # Same Hero and same visible selection, but the native ledger's owner
    # changes while the tray is being closed, before a mutation starts.
    game.native("""
        ScreenAnchors = { TraitTrayScreen = { CanClose = true } }
        function CloseAdvancedTooltipScreen()
            ScreenAnchors.TraitTrayScreen = nil
            local replacement = {}
            for k, v in pairs(GameState) do replacement[k] = v end
            GameState = replacement
        end
    """)
    refusal_case("add_trait", "hades.error.staleTrait", trait="ReincarnationTrait", rarity="Epic",
                 level=1, target=back["target"])
    assert game.value("GameState ~= ownerSave, GameState.LastAwardTrait, GameState.KeepsakeChambers.ReincarnationTrait") == \
        "true\tBonusMoneyTrait\t25"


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
        MODULE / "worker/HadesTraitEdit.swift", MODULE / "worker/HadesEquipment.swift",
        MODULE / "tests/fixtures/Equipment.swift", "-o", binary,
    ], check=True, timeout=90)
    # The fault matrix replays durable writes repeatedly. Bound each process's
    # workload separately without weakening the watchdog or dropping any cases.
    counts = []
    shard_count = 3
    phase_file = root / "native-phase.txt"
    for shard in range(shard_count):
        phase_file.unlink(missing_ok=True)
        process = launch_worker_fixture(
            [str(binary), str(root), str(MODULE / "backend"), "normal", str(shard), str(shard_count)],
            journey="hades.equipment", wrapper_step=f"normal-{shard + 1}/{shard_count}",
            budgets={"hades.equipment": 15}, phase_file=phase_file, capture_output=True, text=True,
        )
        assert process.returncode == 0, process.stderr
        assert phase_file.read_text() == "complete"
        counts.extend(process.stdout.splitlines())
    def is_mutation(row):
        return row["request"]["command"] not in ("connect", "status")

    # A duplicate request never consumes a second submit or ACK.
    journey = rows + [row["refusal"] for row in rows if "refusal" in row]
    assert counts[0] == f"normal {sum(map(is_mutation, journey))} {sum(len(row['frames']) for row in journey)}"
    labels = [line.split()[0] for line in counts[1:]]
    assert len(labels) == len(set(labels)), labels
    assert set(labels) == {
        "badPending-1", "dropped-1", "stale-1", "wrongEquipment-1", "duplicate-1", "cancelled-1", "started-1",
        "wrongHero-1", "lostAck-1", "regressed-2", "unchanged-4", "lostAck-4", "regressed-1", "oldRows-9",
        "oldRows-10", "oldRows-11", "lostSibling-12", "oldRows-13", "oldRows-14", "lostAck-14",
        "lostBlessing-16", "wrongPair-16", "missingPair-16", "extra-16", "extra-11", "extra-13",
        "extra-7", "startedNoOp-7", "staleStarted-13", "staleMissing-13", "extra-18", "lostBlessing-20",
        "extra-20", "lostExisting-20",
        "doubleGrant-16", "pairedOnly-9", "missingPair-27",
        "reuseOwner-9", "borrowTimer-9", "retiredTimer-9", "moveOld-9", "malformedMembers-9",
        "reuseOwner-16", "borrowTimer-16", "retiredTimer-16", "moveOld-16", "reuseOwner-20", "reuseOwner-25",
        "oldRows-21", "regressed-21", "wrongLevel-22", "wrongRarity-22",
        "wrongHero-23", "wrongPair-23", "wrongDuration-23", "earlyBlessing-23",
        "overlap-22", "borrowed-22", "departed-22", "pairedOnly-26",
        "foreignStack-22", "inertCurse-23", "oldRows-24", "extra-24", "lostPriorPair-24", "lostAck-24",
        "noRanks-28", "foreignRank-28", "changedOldRank-28", "editableMixed-28", "wrongNewRank-29",
        "implicitNewRank-29", "lostAck-28",
        "extraExplicit-28", "flippedDisplay-28", "missingOwner-28", "singletonMap-30",
    }, counts
    for line in counts[1:]:
        label, sends, acks = line.split()
        index = int(label.split("-")[-1])
        assert int(sends) == sum(map(is_mutation, rows[:index + 1])), line
        # No uncertain terminal is ACKed. A contradictory first pending
        # is rejected immediately, and a clean cancellation is ACKed.
        missing = {"badPending-1": 2, "cancelled-1": 0}.get(label, 1)
        assert int(acks) == sum(len(row["frames"]) for row in rows[:index + 1]) - missing, line
        pending = HadesRecoveryJournal(root / label).describe()
        if label == "cancelled-1":
            assert pending is None
            continue
        request = rows[index]["request"]
        assert pending["method"] == request["command"]
        if label.startswith("lostAck"):
            assert pending["outcome"] == "confirmed" and pending["receipt"]["requestId"] == request["id"]
        else:
            assert pending["outcome"] == "unknown" and pending["receipt"] is None
    switching = root / "switching"
    switching.mkdir()
    journey = capture(switching, switching=True)
    (switching / "rows.json").write_text(json.dumps(journey))
    phase_file = switching / "native-phase.txt"
    result = launch_worker_fixture([str(binary), str(switching), str(MODULE / "backend"), "switching"],
                                   journey="hades.equipment", wrapper_step="switching", budgets={"hades.equipment": 15},
                                   phase_file=phase_file, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    assert phase_file.read_text() == "complete"
    lines = result.stdout.splitlines()
    assert lines[0] == "normal 8 21", lines
    assert {line.split()[0] for line in lines[1:]} == {
        "retiredOwner-3", "borrowSibling-4", "dropSibling-3", "dropSibling-4", "duplicate-4",
        "changedRank-4", "retiredElsewhere-3", "retiredOwner-5", "dropSibling-5", "oldRows-4", "wrongHero-3", "lostAck-4",
    }
    for line in lines[1:]:
        label, sends, acks = line.split()
        index = int(label.split("-")[-1])
        assert int(sends) == index and int(acks) == sum(len(r["frames"]) for r in journey[:index + 1]) - 1
        marker = HadesRecoveryJournal(switching / label).describe()
        assert marker["outcome"] == ("confirmed" if label.startswith("lostAck") else "unknown")
    print("hades_connected_equipment_ok")
