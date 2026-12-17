
import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
LUA = require_lua52("native occurrence routing")
BASE = (
    (FIXTURES / "gathering_room_model.lua")
    .read_text(encoding="utf-8")
    .split("local nativeCreate = CreateRoom")[0]
)
MODEL = (FIXTURES / "occurrence_routing_model.lua").read_text(encoding="utf-8")
PREFIX = BASE + MODEL


def run(code):
    with tempfile.TemporaryDirectory(prefix="mgt-occurrence-routing-") as directory:
        harness = Path(directory) / "routing.lua"
        harness.write_text(PREFIX + code, encoding="utf-8")
        result = subprocess.run(
            [
                LUA,
                str(harness),
                str(ROOT / "Modules/hades2/backend/runtime/hades.lua"),
                str(RESIDENT_DISPATCH_CONTRACT),
            ],
            capture_output=True,
            text=True,
            timeout=30,
        )
        if result.returncode:
            print(result.stdout, result.stderr)
            raise SystemExit(result.returncode)
        assert "occurrence_routing_ok" in result.stdout


CASES = {
    "artemis_ephyra_defers_for_reward_but_not_ambient_cooldown": r"""
setRoomSet("N")
local room = CurrentRun.CurrentRoom
room.LegalEncounters = { "CombatNormal", "ArtemisCombatN" }
local requirements = { NamedRequirements = { "NoRecentFieldNPCEncounter" } }
EncounterData.ArtemisCombatN.GameStateRequirements = requirements
EncounterData.ArtemisCombatN.RequireNotRoomReward = { "Boon" }
fieldNPCCooldown = true
room.ChosenRewardType = "Boon"
setOccurrence("npc:Artemis", "ephyra-artemis")
assert(ChooseEncounter(CurrentRun, room).Name == "CombatNormal")
room.ChosenRewardType = "RoomMoneyDrop"
local selected = ChooseEncounter(CurrentRun, room)
assert(selected.Name == "ArtemisCombatN", "ambient cooldown prevented explicitly requested Artemis")
assert(requirements.NamedRequirements[1] == "NoRecentFieldNPCEncounter", "trainer mutated shared encounter data")
room.Encounter = selected
RecordEncounter(CurrentRun, selected)
assert(M.nextOccurrenceToken == "ephyra-artemis", "recording a room did not spawn Artemis")
HandleArtemisSpawn(selected)
assert(M.lastConsumedNextOccurrenceToken == "ephyra-artemis")
print("occurrence_routing_ok")
""",
    "athena_native_and_requested_appearances_share_fulfillment": r"""
setRoomSet("N")
local room = CurrentRun.CurrentRoom
room.Encounter = { Name = "CombatNormal", EncounterType = "Default" }
setOccurrence("npc:Athena", "athena-cross-biome")
room.Encounter.BlockAthenaEncounterKeepsake = true
HandleEnemySpawns(room.Encounter)
assert(athenaAppearances == 0 and M.nextOccurrenceToken == "athena-cross-biome")
room.Encounter.BlockAthenaEncounterKeepsake = nil
room.Encounter.SpawnsSkipped = true
HandleEnemySpawns(room.Encounter)
assert(athenaAppearances == 0 and M.nextOccurrenceToken == "athena-cross-biome")
room.Encounter.SpawnsSkipped = false
afterAthenaSpawn = function() coroutine.yield("native Athena object created") end
local presentation = coroutine.create(function() HandleEnemySpawns(room.Encounter) end)
local ok, progress = coroutine.resume(presentation)
assert(ok and progress == "native Athena object created")
assert(M.lastConsumedNextOccurrenceToken == "athena-cross-biome",
  "native Athena object existed before the occurrence was fulfilled")
M.dispatch("cancel_world_occurrence", {
  leaseToken = "athena-cross-biome", requestId = "cancel-during-presentation", includeCatalogs = false,
})
assert(coroutine.resume(presentation))
afterAthenaSpawn = nil
assert(athenaAppearances == 1 and consumedAthenaKeepsake == 0)
assert(M.lastConsumedNextOccurrenceToken == "athena-cross-biome")
setRoomSet("N")
room = CurrentRun.CurrentRoom
room.Encounter = { Name = "CombatNormal", EncounterType = "Default" }
athenaKeepsake = { Active = true, UniqueEncounterArgs = { GameStateRequirements = {} } }
setOccurrence("npc:Athena", "athena-keepsake")
StartEncounterEffects(room.Encounter)
HandleEnemySpawns(room.Encounter)
assert(athenaAppearances == 2 and consumedAthenaKeepsake == 1)
assert(M.lastConsumedNextOccurrenceToken == "athena-keepsake")
print("occurrence_routing_ok")
""",
    "athena_olympus_uses_native_encounter_and_cancel_stops_pending_intervention": r"""
setRoomSet("P")
local room = CurrentRun.CurrentRoom
room.LegalEncounters = { "AthenaCombatP", "CombatNormal" }
setOccurrence("npc:Athena", "athena-olympus")
local selected = ChooseEncounter(CurrentRun, room)
assert(selected.Name == "AthenaCombatP")
room.Encounter = selected
selected.EncounterType = "Default"
HandleEnemySpawns(selected)
assert(athenaAppearances == 0 and M.nextOccurrenceToken == "athena-olympus")
HandleAthenaSpawn(selected, { Force = true })
assert(athenaAppearances == 1 and M.lastConsumedNextOccurrenceToken == "athena-olympus")

setRoomSet("H")
room = CurrentRun.CurrentRoom
room.Encounter = { Name = "CombatNormal", EncounterType = "Default" }
setOccurrence("npc:Athena", "athena-cancelled")
beforeEnemySpawnsComplete = function()
  M.dispatch("cancel_world_occurrence", {
    leaseToken = "athena-cancelled", requestId = "cancel-during-native-delay", includeCatalogs = false,
  })
end
HandleEnemySpawns(room.Encounter)
assert(athenaAppearances == 1, "cancelled explicit intervention presented Athena")
assert(M.nextOccurrenceToken == nil and M.lastConsumedNextOccurrenceToken == "athena-olympus")
print("occurrence_routing_ok")
""",
    "bridge_preserves_native_reward_gates_and_prefers_requested_native_variant": r"""
setRoomSet("H")
local room = DeepCopyTable(RoomData.H_Bridge01)
room.LegalEncounters = { "Story_Echo_01", "BridgeShop", "BridgeNemesisRandomEvent" }
setOccurrence("shop:Charon", "bridge-shop")
room.ChosenRewardType = ChooseRoomReward(CurrentRun, room, "RunProgress", {})
assert(room.ChosenRewardType == "Shop" and room.Reward.Name == "Shop")
assert(M.nextOccurrenceToken == "bridge-shop", "bridge preview consumed request")
room.Encounter = ChooseEncounter(CurrentRun, room)
assert(room.Encounter.Name == "BridgeShop")
enterRoom(CurrentRun, room)
assert(M.lastConsumedNextOccurrenceToken == "bridge-shop")

setRoomSet("H")
local story = RoomData.H_Bridge01.ForcedRewards[1]
story.GameStateRequirements = { HardBlock = true }
room = DeepCopyTable(RoomData.H_Bridge01)
room.LegalEncounters = { "Story_Echo_01", "BridgeShop", "BridgeNemesisRandomEvent" }
setOccurrence("npc:Echo", "bridge-echo")
room.ChosenRewardType = ChooseRoomReward(CurrentRun, room, "RunProgress", {})
assert(room.ChosenRewardType == "Shop", "request skipped native bridge story requirements")
assert(M.nextOccurrenceToken == "bridge-echo")
story.GameStateRequirements = nil
room.ChosenRewardType = ChooseRoomReward(CurrentRun, room, "RunProgress", {})
assert(room.ChosenRewardType == "Story")
room.Encounter = ChooseEncounter(CurrentRun, room)
assert(room.Encounter.Name == "Story_Echo_01")
enterRoom(CurrentRun, room)
assert(M.lastConsumedNextOccurrenceToken == "bridge-echo")

setOccurrence("npc:Nemesis", "bridge-nemesis")
room.Encounter = ChooseEncounter(CurrentRun, room)
assert(room.Encounter.Name == "BridgeNemesisRandomEvent")
enterRoom(CurrentRun, room)
assert(M.nextOccurrenceToken == "bridge-nemesis")
SpawnNemesisForRandomEvents(room.Encounter)
assert(M.lastConsumedNextOccurrenceToken == "bridge-nemesis")
print("occurrence_routing_ok")
""",
    "native_field_and_story_variants_fulfill_when_realized": r"""
local cases = {
  { "F", "npc:Arachne", "F_Story01" }, { "G", "npc:Narcissus", "G_Story01" },
  { "I", "npc:Hades", "I_Story01" }, { "N", "npc:Medea", "N_Story01" },
  { "O", "npc:Circe", "O_Story01" }, { "P", "npc:Dionysus", "P_Story01" },
  { "I", "shop:Charon", "I_Shop01" }, { "H", "shop:Charon", "H_PreBoss01" },
  { "I", "shop:Charon", "I_PreBoss01" }, { "Q", "shop:Charon", "Q_PreBoss01" },
}
for index, row in ipairs(cases) do
  setRoomSet(row[1])
  local token = "native-room-" .. index
  setOccurrence(row[2], token)
  enterRoom(CurrentRun, { Name = row[3] })
  assert(M.lastConsumedNextOccurrenceToken == token, "native admission not recognized: " .. row[3])
end
local fields = {
  { "O", "npc:Icarus", "IcarusCombatO" },
  { "N", "npc:Heracles", "HeraclesCombatN" },
}
for index, row in ipairs(fields) do
  setRoomSet(row[1])
  local room = CurrentRun.CurrentRoom
  room.LegalEncounters = { row[3], "CombatNormal" }
  local token = "native-field-" .. index
  setOccurrence(row[2], token)
  room.Encounter = ChooseEncounter(CurrentRun, room)
  assert(room.Encounter.Name == row[3])
  RecordEncounter(CurrentRun, room.Encounter)
  assert(M.nextOccurrenceToken == token)
  -- Resolve the global after the trainer has installed its observer.
  if row[2] == "npc:Icarus" then HandleIcarusSpawn(room.Encounter)
  else HandleHeraclesSpawn(room.Encounter) end
  assert(M.lastConsumedNextOccurrenceToken == token)
end
print("occurrence_routing_ok")
""",
    "explicit_room_priority_yields_to_required_progression": r"""
setRoomSet("F")
local competitor = RoomData.F_Forced01
competitor.ForceIfUnseenForRuns = 3
nativeRoomForced[competitor.Name] = true
setOccurrence("npc:Arachne", "ordinary-competition")
assert(ChooseNextRoomData(CurrentRun, {}).Name == "F_Story01")
M.dispatch("cancel_world_occurrence", {
  leaseToken = "ordinary-competition", requestId = "ordinary-cancel", includeCatalogs = false,
})
competitor.AlwaysForce = true
setOccurrence("npc:Arachne", "required-competition")
assert(ChooseNextRoomData(CurrentRun, {}).Name == competitor.Name)
assert(M.dispatch("status", { includeCatalogs = false }).worldActions.occurrence.reason == "required_progression")
print("occurrence_routing_ok")
""",
    "catalog_exposes_stable_identity_without_native_route_ids": r"""
local status = M.dispatch("status", { includeCatalogs = true })
assert(type(status.occurrenceTargets) == "table" and #status.occurrenceTargets == 13)
local seen = {}
for _, row in ipairs(status.occurrenceTargets) do
  assert(type(row.id) == "string" and type(row.kind) == "string" and type(row.sourceId) == "string")
  assert(row.rooms == nil and row.encounters == nil and row.room == nil and row.encounter == nil,
    "catalog leaked native routing internals")
  seen[row.id] = row
end
assert(seen["npc:Nemesis"].sourceId == "Nemesis" and seen["npc:Nemesis"].kind == "character")
assert(seen["shop:Charon"].sourceId == "Charon" and seen["shop:Charon"].kind == "shop")
print("occurrence_routing_ok")
""",
    "named_room_request_cannot_steer_multiple_ready_exits": r"""
setRoomSet("F")
-- Model a repeatable native room candidate. One Trainer occurrence lease
-- must select only one exit even if native MaxCreationsThisRun does not bail us out.
RoomData.F_Story01.MaxCreationsThisRun = nil
setOccurrence("npc:Arachne", "one-room-on-two-exits")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local selected, claimed
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.ReadyToUse and door.Room.Name == "F_Story01" then
    selected = (selected or 0) + 1
    claimed = door
  end
end
assert(selected == 1,
  "one named occurrence request forced multiple generated native exits")
assert(M.nextOccurrenceToken == "one-room-on-two-exits"
    and M.lastConsumedNextOccurrenceToken == nil,
  "offering one requested exit consumed the run-scoped request")
AttemptUseDoor(claimed)
assert(M.nextOccurrenceTarget == nil
    and M.lastConsumedNextOccurrenceToken == "one-room-on-two-exits",
  "named room one-shot did not consume on selected native admission")
print("occurrence_routing_ok")
""",
    "replaced_named_room_exit_releases_its_selection_claim": r"""
setRoomSet("F")
RoomData.F_Story01.MaxCreationsThisRun = nil
setOccurrence("npc:Arachne", "replace-before-entry")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local first
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Story01" then first = door end
end
assert(first, "named story room was not offered")
AssignRoomToExitDoor(first, CreateRoom(RoomData.F_Combat01, {}))
assert(M.nextOccurrenceTarget == "npc:Arachne",
  "native replacement consumed an unentered room request")
MapState.OfferedExitDoors[3] = { ObjectId = 3, ChooseRoomArgs = {} }
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[3].Room.Name == "F_Story01",
  "replaced native room kept the named occurrence trapped in its old door")
print("occurrence_routing_ok")
""",
    "room_target_waits_for_native_eligibility_and_commits_on_start": r"""
setRoomSet("F")
roomEligible.F_Story01 = false
setOccurrence("npc:Arachne", "room-token")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.nextOccurrenceTarget == "npc:Arachne", "ineligible Story target was consumed")
for _, door in pairs(MapState.OfferedExitDoors) do
  assert(door.Room.Name ~= "F_Story01", "ineligible Story target was routed")
end

roomEligible.F_Story01 = true
MapState.OfferedExitDoors = {}
CurrentRun.RoomCreations = {}
CurrentRun.CurrentRoom.RoomCreations = {}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local offered = 0
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Story01" then offered = offered + 1 end
end
assert(offered == 1, "Story target was not offered exactly once")
assert(M.nextOccurrenceTarget == "npc:Arachne" and M.nextOccurrenceToken == "room-token"
    and M.lastConsumedNextOccurrenceToken == nil,
  "offered but unentered room consumed the one-shot")
assert(CurrentRun.CurrentRoom.Name == "F_Start", "fixture unexpectedly entered the offered room")
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Story01" then AttemptUseDoor(door) end
end
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil
    and M.lastConsumedNextOccurrenceToken == "room-token",
  "matching room's native StartRoom did not consume the one-shot")
print("occurrence_routing_ok")
""",
    "native_forced_room_competitor_is_preserved": r"""
setRoomSet("F")
nativeRoomForced.F_Forced01 = true
setOccurrence("npc:Arachne", "forced-competitor")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.nextOccurrenceTarget == "npc:Arachne",
  "Trainer suppressed a native forced room and consumed early")
assert(MapState.OfferedExitDoors[1].Room.Name == "F_Forced01",
  "native forced room lost priority in fixture")
nativeRoomForced.F_Forced01 = nil
MapState.OfferedExitDoors = {}
CurrentRun.RoomCreations = {}
CurrentRun.CurrentRoom.RoomCreations = {}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.nextOccurrenceTarget == "npc:Arachne" and M.lastConsumedNextOccurrenceToken == nil,
  "later offering consumed without entering")
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Story01" then AttemptUseDoor(door) end
end
assert(M.nextOccurrenceTarget == nil and M.lastConsumedNextOccurrenceToken == "forced-competitor")
print("occurrence_routing_ok")
""",
    "room_target_does_not_cross_native_room_set": r"""
setRoomSet("G")
setOccurrence("npc:Arachne", "wrong-biome")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.nextOccurrenceTarget == "npc:Arachne", "cross-biome request was consumed")
for _, door in pairs(MapState.OfferedExitDoors) do
  assert(door.Room.RoomSetName == "G" and door.Room.Name ~= "F_Story01")
end
print("occurrence_routing_ok")
""",
    "arachne_combat_variants_are_supported_native_strategies": r"""
local variants = {
  { biome = "F", name = "ArachneCombatF" },
  { biome = "G", name = "ArachneCombatG" },
}
for index, variant in ipairs(variants) do
  setRoomSet(variant.biome)
  CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", variant.name }
  setOccurrence("npc:Arachne", "arachne-combat-" .. tostring(index))
  local selected = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
  assert(selected.Name == variant.name,
    "Arachne combat variant was omitted from its native occurrence strategy: " .. variant.name)
  assert(M.nextOccurrenceTarget == "npc:Arachne"
      and M.lastConsumedNextOccurrenceToken ~= "arachne-combat-" .. tostring(index),
    "Arachne combat selection consumed before native cocoons appeared")
  RecordEncounter(CurrentRun, selected)
  SetupArachneCombatEncounter(selected)
  assert(M.nextOccurrenceTarget == nil
      and M.lastConsumedNextOccurrenceToken == "arachne-combat-" .. tostring(index),
    "Arachne combat variant did not consume when its reward cocoon spawned: " .. variant.name)
end
print("occurrence_routing_ok")
""",
    "one_arachne_request_claims_only_one_native_strategy": r"""
setRoomSet("F")
RoomData.F_Story01.MaxCreationsThisRun = nil
CurrentRun.CurrentRoom.LegalEncounters = { "ArachneCombatF", "CombatNormal" }
setOccurrence("npc:Arachne", "arachne-story-first")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local storyDoor
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Story01" then storyDoor = door end
end
assert(storyDoor and M.occurrenceRouting.roomClaim,
  "Arachne story strategy did not claim one native opportunity")
local nativeEncounter = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(nativeEncounter.Name == "CombatNormal",
  "a claimed Arachne story path also forced its combat strategy")
assert(M.nextOccurrenceTarget == "npc:Arachne"
    and M.lastConsumedNextOccurrenceToken == nil,
  "alternate Arachne strategy consumed the story claim")
AttemptUseDoor(storyDoor)
assert(M.nextOccurrenceTarget == nil
    and M.lastConsumedNextOccurrenceToken == "arachne-story-first",
  "claimed Arachne story path did not consume exactly once")

setRoomSet("F")
RoomData.F_Story01.MaxCreationsThisRun = nil
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "ArachneCombatF" }
setOccurrence("npc:Arachne", "arachne-combat-first")
local combat = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(combat.Name == "ArachneCombatF" and M.occurrenceRouting.encounterClaim,
  "Arachne combat strategy did not claim its native opportunity")
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, ChooseRoomArgs = {} },
}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[1].Room.Name == "F_Shop01",
  "a claimed Arachne combat path altered the native room choice")
RecordEncounter(CurrentRun, combat)
SetupArachneCombatEncounter(combat)
assert(M.nextOccurrenceTarget == nil
    and M.lastConsumedNextOccurrenceToken == "arachne-combat-first",
  "claimed Arachne combat path did not consume exactly once")
print("occurrence_routing_ok")
""",
    "natural_matching_room_consumes_pending_multi_strategy_target": r"""
setRoomSet("F")
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "ArachneCombatF" }
setOccurrence("npc:Arachne", "arachne-natural-story")
local selectedCombat = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(selectedCombat.Name == "ArachneCombatF"
    and M.occurrenceRouting.encounterClaim,
  "fixture did not establish the competing Arachne combat claim")
local naturalStory = CreateRoom(RoomData.F_Story01, {})
enterRoom(CurrentRun, naturalStory)
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil
    and M.lastConsumedNextOccurrenceToken == "arachne-natural-story",
  "naturally admitted matching story room did not fulfill the named request")
RecordEncounter(CurrentRun, selectedCombat)
assert(M.lastConsumedNextOccurrenceToken == "arachne-natural-story",
  "later recording of the abandoned strategy duplicated the consumed request")
print("occurrence_routing_ok")
""",
    "field_encounter_waits_for_eligibility_and_commits_on_spawn": r"""
setRoomSet("F")
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "NemesisCombatF" }
encounterEligible.NemesisCombatF = false
setOccurrence("npc:Nemesis", "encounter-token")
local first = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(first.Name == "CombatNormal" and M.nextOccurrenceTarget == "npc:Nemesis",
  "ineligible field NPC was selected or consumed")
encounterEligible.NemesisCombatF = true
local second = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(second.Name == "NemesisCombatF", "eligible field NPC was not selected")
assert(M.nextOccurrenceTarget == "npc:Nemesis" and M.nextOccurrenceToken == "encounter-token"
    and M.lastConsumedNextOccurrenceToken == nil,
  "encounter selection consumed before native occurrence bookkeeping")
RecordEncounter(CurrentRun, second)
HandleNemesisCombatSpawn(second)
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil)
assert(M.lastConsumedNextOccurrenceToken == "encounter-token")
print("occurrence_routing_ok")
""",
    "departed_source_releases_encounter_claim_even_with_stale_exit_map": r"""
setRoomSet("F")
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "NemesisCombatF" }
setOccurrence("npc:Nemesis", "source-departure")
local selected = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(selected.Name == "NemesisCombatF" and M.occurrenceRouting.encounterClaim,
  "fixture did not establish the original encounter claim")
local oldSource = CurrentRun.CurrentRoom
CurrentRun.CurrentRoom = DeepCopyTable(RoomData.G_Combat01)
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "NemesisCombatG" }
MapState.OfferedExitDoors = {
  [99] = { ObjectId = 99, ReadyToUse = true, Room = oldSource },
}
local nextSelected = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(nextSelected.Name == "NemesisCombatG",
  "stale OfferedExitDoors kept a departed source encounter claim authoritative")
assert(M.occurrenceRouting.encounterClaim
    and M.occurrenceRouting.encounterClaim.room == CurrentRun.CurrentRoom,
  "new native opportunity did not replace the abandoned encounter claim")
RecordEncounter(CurrentRun, nextSelected)
HandleNemesisCombatSpawn(nextSelected)
assert(M.lastConsumedNextOccurrenceToken == "source-departure",
  "replacement native encounter did not consume the original run-scoped request")
print("occurrence_routing_ok")
""",
    "native_forced_encounter_competitor_is_preserved": r"""
setRoomSet("F")
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "NemesisCombatF" }
nativeEncounterForced.CombatNormal = true
setOccurrence("npc:Nemesis", "encounter-forced")
local first = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(first.Name == "CombatNormal" and M.nextOccurrenceTarget == "npc:Nemesis",
  "Trainer displaced a native forced encounter")
nativeEncounterForced.CombatNormal = nil
local second = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(second.Name == "NemesisCombatF")
assert(M.nextOccurrenceTarget == "npc:Nemesis" and M.lastConsumedNextOccurrenceToken == nil)
RecordEncounter(CurrentRun, second)
HandleNemesisCombatSpawn(second)
assert(M.lastConsumedNextOccurrenceToken == "encounter-forced")
print("occurrence_routing_ok")
""",
    "bridge_echo_and_charon_are_distinct_targets": r"""
setRoomSet("H")
CurrentRun.CurrentRoom = DeepCopyTable(RoomData.H_Bridge01)
CurrentRun.CurrentRoom.ChosenRewardType = "Story"
CurrentRun.CurrentRoom.LegalEncounters = {
  "Story_Echo_01", "Story_Echo_01", "BridgeShop", "BridgeNemesisRandomEvent",
}
setOccurrence("npc:Echo", "echo-token")
local echo = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(echo.Name == "Story_Echo_01")
assert(M.nextOccurrenceTarget == "npc:Echo" and M.lastConsumedNextOccurrenceToken == nil)
RecordEncounter(CurrentRun, echo)
CurrentRun.CurrentRoom.Encounter = echo
enterRoom(CurrentRun, CurrentRun.CurrentRoom)
assert(M.lastConsumedNextOccurrenceToken == "echo-token")

setOccurrence("shop:Charon", "shop-token")
CurrentRun.CurrentRoom.ChosenRewardType = "Shop"
local shop = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(shop.Name == "BridgeShop", "Charon bridge target selected a different Story encounter")
assert(M.nextOccurrenceTarget == "shop:Charon" and M.lastConsumedNextOccurrenceToken == "echo-token")
RecordEncounter(CurrentRun, shop)
CurrentRun.CurrentRoom.Encounter = shop
enterRoom(CurrentRun, CurrentRun.CurrentRoom)
assert(M.lastConsumedNextOccurrenceToken == "shop-token")
print("occurrence_routing_ok")
""",
    "dedicated_charon_room_and_native_force_are_separate": r"""
setRoomSet("F")
setOccurrence("shop:Charon", "charon-room")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local selected
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Shop01" then selected = door end
end
assert(selected and M.nextOccurrenceTarget == "shop:Charon" and M.lastConsumedNextOccurrenceToken == nil)
AttemptUseDoor(selected)
assert(M.lastConsumedNextOccurrenceToken == "charon-room")

setOccurrence("npc:Nemesis", "native-force")
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "NemesisCombatF" }
ForceNextEncounter = "CombatNormal"
local forced = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(forced.Name == "CombatNormal" and M.nextOccurrenceTarget == "npc:Nemesis",
  "explicit native ForceNextEncounter was overridden or consumed")
print("occurrence_routing_ok")
""",
    "linked_room_native_force_precedes_trainer_target": r"""
setRoomSet("F")
CurrentRun.CurrentRoom.LinkedRooms = { "F_Story01", "F_Forced01" }
nativeRoomForced.F_Forced01 = true
setOccurrence("npc:Arachne", "linked-room-token")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[1].Room.Name == "F_Forced01")
assert(M.nextOccurrenceTarget == "npc:Arachne" and M.lastConsumedNextOccurrenceToken == nil,
  "Trainer displaced native forced linked-room routing")
nativeRoomForced.F_Forced01 = nil
MapState.OfferedExitDoors = {}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[1].Room.Name == "F_Story01")
assert(M.lastConsumedNextOccurrenceToken == nil)
AttemptUseDoor(MapState.OfferedExitDoors[1])
assert(M.lastConsumedNextOccurrenceToken == "linked-room-token")
print("occurrence_routing_ok")
""",
    "explicit_native_room_force_precedes_trainer_target": r"""
setRoomSet("F")
ForceNextRoom = "F_Forced01"
setOccurrence("npc:Arachne", "explicit-force-token")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[1].Room.Name == "F_Forced01")
assert(M.nextOccurrenceTarget == "npc:Arachne",
  "Trainer displaced explicit ForceNextRoom")
ForceNextRoom = nil
MapState.OfferedExitDoors = {}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.lastConsumedNextOccurrenceToken == nil)
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.Room.Name == "F_Story01" then AttemptUseDoor(door) end
end
assert(M.lastConsumedNextOccurrenceToken == "explicit-force-token")
print("occurrence_routing_ok")
""",
    "unavailable_preexisting_target_door_does_not_consume": r"""
setRoomSet("F")
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, Room = { Name = "F_Story01", RoomSetName = "F" } },
  [2] = { ObjectId = 2, Room = { Name = "F_Combat01", RoomSetName = "F" } },
}
CurrentRun.CurrentRoom.UnavailableDoorIds = { 1 }
setOccurrence("npc:Arachne", "unavailable-door-token")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.nextOccurrenceTarget == "npc:Arachne"
  and M.lastConsumedNextOccurrenceToken == nil,
  "unavailable persistent target-shaped door consumed pending request")
assert(not MapState.OfferedExitDoors[1].PreviewCreated and not MapState.OfferedExitDoors[1].ReadyToUse)
CurrentRun.CurrentRoom.UnavailableDoorIds = nil
MapState.OfferedExitDoors = {}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(M.lastConsumedNextOccurrenceToken == nil,
  "subsequently offered target room consumed before use")
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.ReadyToUse and door.Room.Name == "F_Story01" then AttemptUseDoor(door) end
end
assert(M.lastConsumedNextOccurrenceToken == "unavailable-door-token",
  "subsequent native StartRoom did not consume")
print("occurrence_routing_ok")
""",
    "skip_unlock_target_door_waits_until_actually_offered": r"""
setRoomSet("F")
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, SkipUnlock = true, ChooseRoomArgs = {} },
}
setOccurrence("npc:Arachne", "skip-unlock-token")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[1].Room.Name == "F_Story01",
  "fixture did not reserve target room on skipped door")
assert(M.nextOccurrenceTarget == "npc:Arachne"
  and M.lastConsumedNextOccurrenceToken == nil,
  "skipped/unusable exit falsely consumed the one-shot")
assert(not MapState.OfferedExitDoors[1].PreviewCreated
  and not MapState.OfferedExitDoors[1].ReadyToUse)
MapState.OfferedExitDoors[1].SkipUnlock = false
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
assert(MapState.OfferedExitDoors[1].PreviewCreated
  and MapState.OfferedExitDoors[1].ReadyToUse)
assert(M.lastConsumedNextOccurrenceToken == nil,
  "genuinely unlocked but unentered door consumed the request")
AttemptUseDoor(MapState.OfferedExitDoors[1])
assert(M.lastConsumedNextOccurrenceToken == "skip-unlock-token",
  "native StartRoom did not generate the consumption receipt")
print("occurrence_routing_ok")
""",
    "run_and_hero_identity_replacement_revokes_pending_occurrence": r"""
setRoomSet("F")
setOccurrence("npc:Arachne", "hero-owner")
local originalHero = CurrentRun.Hero
CurrentRun.Hero = { ObjectId = 998, Traits = {} }
-- A second explicit Apply must not be blocked by a stale lease from another
-- Hero identity; preflight retires the previous resident owner first.
setOccurrence("npc:Arachne", "replacement-hero-owner")
assert(M.nextOccurrenceToken == "replacement-hero-owner"
    and M.occurrenceRouting.ownerHero == CurrentRun.Hero,
  "Hero replacement retained or mis-owned the previous occurrence lease")

local sameHero = CurrentRun.Hero
local replacementRun = {}
for key, value in pairs(CurrentRun) do replacementRun[key] = value end
replacementRun.Hero = sameHero
CurrentRun = replacementRun
local observed = M.dispatch("status", { includeCatalogs = false })
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil,
  "run replacement retained a resident occurrence lease")
assert(observed.worldActions.occurrence == nil,
  "status projected a stale occurrence after run replacement")
assert(ChooseNextRoomData == nativeChooseNextRoomData
    and StartRoom == nativeStartRoom and GetRandomValue == nativeGetRandomValue,
  "run replacement left occurrence routing hooks installed")
print("occurrence_routing_ok")
""",
    "active_target_is_locked_until_cancel_then_owner_can_change": r"""
setRoomSet("F")
setOccurrence("npc:Arachne", "room-first")
assert(StartRoom ~= nativeStartRoom and ChooseNextRoomData ~= nativeChooseNextRoomData)

local switched = pcall(function()
  setOccurrence("npc:Nemesis", "encounter-while-armed")
end)
assert(not switched and M.nextOccurrenceTarget == "npc:Arachne"
    and M.nextOccurrenceToken == "room-first",
  "a second Apply replaced an active occurrence lease")

M.dispatch("cancel_world_occurrence", {
  leaseToken = M.nextOccurrenceToken,
  requestId = "cancel-room-first",
  includeCatalogs = false,
})
assert(StartRoom == nativeStartRoom and ChooseNextRoomData == nativeChooseNextRoomData)

setOccurrence("npc:Nemesis", "encounter-next")
assert(StartRoom ~= nativeStartRoom and ChooseNextRoomData == nativeChooseNextRoomData
    and ChooseEncounter ~= nativeChooseEncounter and RecordEncounter == nativeRecordEncounter,
  "cancel then Apply did not move ownership to the encounter seam")

M.dispatch("cancel_world_occurrence", {
  leaseToken = M.nextOccurrenceToken,
  requestId = "cancel-encounter-next",
  includeCatalogs = false,
})
assert(StartRoom == nativeStartRoom and ChooseNextRoomData == nativeChooseNextRoomData
    and ChooseEncounter == nativeChooseEncounter and RecordEncounter == nativeRecordEncounter
    and GetRandomValue == nativeGetRandomValue,
  "cancellation retained native selection or commit owners")
print("occurrence_routing_ok")
""",
    "cleanup_restores_native_routing_owners": r"""
setRoomSet("F")
setOccurrence("npc:Arachne", "cleanup-token")
assert(IsRoomForced ~= nativeIsRoomForced and DoUnlockRoomExits == nativeDoUnlockRoomExits)
assert(ChooseNextRoomData ~= nativeChooseNextRoomData and GetRandomValue ~= nativeGetRandomValue)
assert(CreateDoorRewardPreview == nativeCreateDoorRewardPreview and StartRoom ~= nativeStartRoom)
M.dispatch("cleanup", { includeCatalogs = false })
assert(IsRoomForced == nativeIsRoomForced and DoUnlockRoomExits == nativeDoUnlockRoomExits)
assert(ChooseNextRoomData == nativeChooseNextRoomData and GetRandomValue == nativeGetRandomValue)
assert(CreateDoorRewardPreview == nativeCreateDoorRewardPreview and StartRoom == nativeStartRoom)
assert(IsEncounterForced == nativeIsEncounterForced and ChooseEncounter == nativeChooseEncounter
    and RecordEncounter == nativeRecordEncounter)
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil)
print("occurrence_routing_ok")
""",
}

for kind in ("room", "encounter"):
    for phase in ("before", "during"):
        setup = r'''
setRoomSet("F")
CurrentRun.CurrentRoom.LegalEncounters = { "NemesisCombatF", "CombatNormal" }
local nativeRoom = nativeChooseNextRoomData(CurrentRun, {})
local nativeEncounter = nativeChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
local tainted = false
local function taintOtherAction()
  tainted = true
  ShowRerollUI = function() error("native presentation failed after counter mutation") end
  UpdateRerollUI = function() end
  local ok, message = pcall(M.dispatch, "set_rerolls", {
    amount = 7, requestId = "failed-counter", includeCatalogs = false,
  })
  assert(not ok and tostring(message):find("MGT_OUTCOME_UNKNOWN", 1, true)
    and CurrentRun.NumRerolls == 7 and M.terminalActionUnknown,
    "routing fixture did not cross a real action's mutation boundary")
end
'''
        target = "npc:Arachne" if kind == "room" else "npc:Nemesis"
        setup += f'setOccurrence("{target}", "armed-before-failure")\n'
        if phase == "before":
            setup += "taintOtherAction()\n"
        else:
            eligible = "IsRoomEligible" if kind == "room" else "IsEncounterEligible"
            setup += f'''
local nativeEligible = {eligible}
{eligible} = function(...)
  local result = nativeEligible(...)
  if not tainted then taintOtherAction() end
  return result
end
'''
        if kind == "room":
            settlement = r'''
local selected = ChooseNextRoomData(CurrentRun, {})
assert(selected.Name == nativeRoom.Name,
  "unfulfilled room reservation rewrote native routing after terminal unknown")
assert(M.occurrenceRouting.roomClaim == nil,
  "terminal routing created a fresh room reservation claim")
enterRoom(CurrentRun, selected)
assert(CurrentRun.CurrentRoom == selected,
  "terminal trainer state prevented native room admission")
'''
        else:
            settlement = r'''
local selected = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(selected.Name == nativeEncounter.Name,
  "unfulfilled encounter reservation rewrote native routing after terminal unknown")
assert(M.occurrenceRouting.encounterClaim == nil,
  "terminal routing created a fresh encounter reservation claim")
RecordEncounter(CurrentRun, selected)
assert(CurrentRun.EncountersOccurredCache.CombatNormal == 1,
  "terminal trainer state prevented native encounter bookkeeping")
'''
        CASES[f"terminal_{kind}_routing_{phase}_selection"] = (
            setup
            + settlement
            + r'''
assert(tainted and M.nextOccurrenceToken == "armed-before-failure"
  and M.lastConsumedNextOccurrenceToken == nil,
  "native progression falsely fulfilled the unselected trainer reservation")
local observed = M.dispatch("status", { includeCatalogs = false })
assert(observed.runtimeOutcomeUnknown and observed.lastAction.requestId == "failed-counter",
  "native progression cleared or replaced the terminal action receipt")
print("occurrence_routing_ok")
'''
        )

for code in CASES.values():
    run(code)

print("hades2_occurrence_routing_ok")
