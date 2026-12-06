"""#832: Modify Exit allows every target the code can build and warns instead.

The fixture is modeled on the owner's 2026-11-23 Summit run: Q combat rooms
inherit NoReward, so every reward was disabled (`room_no_reward`), and a
deterministic forced room disabled every route (`native_forced_room_present`).
"""

import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
LUA = require_lua52("Hades II Modify Exit allow-and-warn")
BASE = (
    FIXTURES / "gathering_room_model.lua"
).read_text(encoding="utf-8").split("local nativeCreate = CreateRoom")[0]
MODEL = (
    FIXTURES / "occurrence_routing_model.lua"
).read_text(encoding="utf-8")

scenario = r"""
-- Summit-shaped region: a DebugOnly template, NoReward combat rooms, one
-- deterministic forced combat room and natively ineligible minibosses.
RoomData.Q_CombatData = { Name = "Q_CombatData", RoomSetName = "Q", DebugOnly = true, NoReward = true }
RoomData.Q_Combat03 = { Name = "Q_Combat03", RoomSetName = "Q", NoReward = true }
RoomData.Q_Combat11 = { Name = "Q_Combat11", RoomSetName = "Q", NoReward = true }
RoomData.Q_Combat12 = { Name = "Q_Combat12", RoomSetName = "Q", NoReward = true }
RoomData.Q_MiniBoss02 = { Name = "Q_MiniBoss02", RoomSetName = "Q" }
RoomData.Q_MiniBoss05 = { Name = "Q_MiniBoss05", RoomSetName = "Q" }
RoomSets.Q = { "Q_CombatData", "Q_Combat03", "Q_Combat11", "Q_Combat12", "Q_MiniBoss02", "Q_MiniBoss05" }
roomEligible.Q_MiniBoss02 = false
roomEligible.Q_MiniBoss05 = false
nativeRoomForced.Q_Combat03 = true

LootData.ZeusUpgrade = { Name = "ZeusUpgrade", GodLoot = true }
LootData.ApolloUpgrade = { Name = "ApolloUpgrade", GodLoot = true }
GetEligibleLootNames = function() return { "ZeusUpgrade", "ApolloUpgrade" } end
ReachedMaxGods = function() return false end
local runProgress = CurrentRun.RewardStores.RunProgress
runProgress[#runProgress + 1] = { Name = "Boon", AllowDuplicates = true }
RewardStoreData.RunProgress = runProgress
RewardStoreData.MetaProgress = { { Name = "MetaCardPointsCommonDrop", AllowDuplicates = true } }

-- Native ChooseRoomReward returns nothing for a NoReward room.
local fixtureChooseRoomReward = ChooseRoomReward
ChooseRoomReward = function(run, room, storeName, previously, args)
  if room.NoReward then return nil end
  return fixtureChooseRoomReward(run, room, storeName, previously, args)
end

setRoomSet("Q")
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "Q_Combat11" },
}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local door = MapState.OfferedExitDoors[1]
door.ForceRoomName = nil -- only used to build the owner's room; not a fixed route
assert(door.Room.Name == "Q_Combat11" and door.Room.NoReward == true
    and door.Room.ChosenRewardType == nil,
  "fixture must model the owner's no-reward Summit combat exit")

local function exitRow()
  local status = M.dispatch("status", { includeCatalogs = true })
  local row = status.worldActions.exits[1]
  assert(row ~= nil and row.objectId == 1, "Summit exit was not observed")
  return row
end

local function target(row, kind, id)
  for _, candidate in ipairs(row.targets or {}) do
    if candidate.kind == kind and candidate.id == id then return candidate end
  end
  return nil
end

-- 1. Catalog: the game's own rules warn, they never disable.
local row = exitRow()
for _, id in ipairs({ "ZeusUpgrade", "ApolloUpgrade", "MaxHealthDrop", "RoomMoneyDrop" }) do
  local reward = target(row, "reward", id)
  assert(reward ~= nil and reward.enabled == true,
    "reward " .. id .. " was refused on a NoReward room: "
      .. tostring(reward and reward.reason))
end
assert(row.roomKind == "combat" and row.reward == "",
  "exit row must report the door's current room type and (absent) reward")
assert(row.rewardWarning == "room_no_reward",
  "in-place reward edits on a NoReward room must carry a room-level warning")
local meta = target(row, "reward", "MetaCardPointsCommonDrop")
assert(meta ~= nil and meta.enabled == true and meta.warning == "reward_not_in_current_store",
  "another reward pool must be offered with a warning")
local combat = target(row, "roomCategory", "combat")
assert(combat ~= nil and combat.enabled == true and combat.acceptsReward == true
    and combat.warning == nil,
  "the forced room's own category must stay available without a warning")
local miniboss = target(row, "roomCategory", "miniboss")
assert(miniboss ~= nil and miniboss.enabled == true and miniboss.acceptsReward == true
    and miniboss.warning == "native_ineligible",
  "a natively ineligible miniboss must warn, not disable: "
    .. tostring(miniboss and (miniboss.reason or miniboss.warning)))
local named = target(row, "roomCategory", "Q_MiniBoss02")
assert(named ~= nil and named.enabled == true and named.acceptsReward == true,
  "a named miniboss must stay selectable")
assert(target(row, "roomCategory", "Q_CombatData") == nil,
  "a DebugOnly template is not a buildable room")
assert(row.targetDiagnostics.reason == "available",
  "an exit with buildable targets reported no_legal_target")

-- 2. Apply Combat > Zeus on a combat door edits the reward in place.
local originalRoom = door.Room
local applied = M.dispatch("apply_world_exit", {
  doorToken = row.doorToken, room = "combat", reward = "ZeusUpgrade",
  requestId = "combat-zeus", includeCatalogs = true,
})
local lease = applied.worldActions.exits[1].activeLease
assert(lease ~= nil and lease.room == "combat" and lease.reward == "ZeusUpgrade"
    and type(lease.leaseToken) == "string",
  "Apply must report the game's lease with both room type and reward")
assert(door.Room == originalRoom and door.Room.ChosenRewardType == "Boon"
    and door.Room.ForceLootName == "ZeusUpgrade",
  "Combat > Zeus did not force Zeus on the existing combat room")
local observed = applied.worldActions.exits[1]
assert(observed.roomKind == "combat" and observed.reward == "ZeusUpgrade",
  "the exit row must report what the door now holds")
assert(door.PreviewReward == "ZeusUpgrade", "door preview did not show the new reward")

M.dispatch("cancel_world_exit", {
  doorToken = observed.doorToken, leaseToken = lease.leaseToken,
  requestId = "cancel-combat-zeus", includeCatalogs = true,
})
assert(door.Room == originalRoom and door.Room.ChosenRewardType == nil
    and door.Room.ForceLootName == nil,
  "Cancel did not restore the original no-reward room")

-- 3. Apply Miniboss > Max Health builds a natively ineligible miniboss with
-- that exact reward when the player walks through the door.
row = exitRow()
local routed = M.dispatch("apply_world_exit", {
  doorToken = row.doorToken, room = "miniboss", reward = "MaxHealthDrop",
  requestId = "miniboss-health", includeCatalogs = true,
})
local routeLease = routed.worldActions.exits[1].activeLease
assert(routeLease ~= nil and routeLease.room == "miniboss"
    and routeLease.reward == "MaxHealthDrop",
  "route lease must carry the chosen reward")
assert(door.Room == originalRoom, "a room-type change must not rebuild the room before departure")
assert(door.PreviewReward == "MaxHealthDrop",
  "a room-type reservation with a reward must preview that reward")
local entered = AttemptUseDoor(door)
assert(type(entered) == "table" and (entered.Name == "Q_MiniBoss02" or entered.Name == "Q_MiniBoss05"),
  "the door did not lead to a miniboss room")
assert(entered.ChosenRewardType == "MaxHealthDrop",
  "the built miniboss room lost the chosen reward")

-- 4. Story, Shop and Fountain are leaves without a reward submenu.
RoomData.F_Reprieve01 = { Name = "F_Reprieve01", RoomSetName = "F" }
RoomSets.F[#RoomSets.F + 1] = "F_Reprieve01"
setRoomSet("F")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
row = exitRow()
for _, id in ipairs({ "story", "shop", "reprieve" }) do
  local leaf = target(row, "roomCategory", id)
  assert(leaf ~= nil and leaf.enabled == true and leaf.acceptsReward == false,
    id .. " must be a selectable leaf without rewards")
end
local storyReply = M.dispatch("apply_world_exit", {
  doorToken = row.doorToken, room = "story",
  requestId = "story-leaf", includeCatalogs = true,
})
assert(storyReply.worldActions.exits[1].activeLease.room == "story"
    and storyReply.worldActions.exits[1].activeLease.reward == nil)

-- A room-only category never replaces the existing room's reward menu.
for _, roomName in ipairs({ "F_Story01", "F_Shop01", "F_Reprieve01" }) do
  setRoomSet("F")
  MapState.OfferedExitDoors = {
    [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = roomName },
  }
  DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
  local currentDoor = MapState.OfferedExitDoors[1]
  currentDoor.ForceRoomName = nil
  local currentRoom = currentDoor.Room
  row = exitRow()
  local currentTarget = target(row, "roomCategory", "current")
  assert(currentTarget ~= nil and currentTarget.enabled == true
      and currentTarget.acceptsReward == true,
    roomName .. " lost its in-place reward menu")
  assert(target(row, "reward", "ZeusUpgrade").enabled == true,
    roomName .. " refused its in-place reward")
  local reply = M.dispatch("apply_world_exit", {
    doorToken = row.doorToken, room = "current", reward = "ZeusUpgrade",
    requestId = roomName .. "-zeus", includeCatalogs = true,
  })
  local currentLease = reply.worldActions.exits[1].activeLease
  assert(currentLease.room == "current" and currentLease.reward == "ZeusUpgrade"
      and currentDoor.Room == currentRoom and currentDoor.Room.Name == roomName
      and currentDoor.Room.ForceLootName == "ZeusUpgrade",
    roomName .. " did not retain its room during the reward edit")
  M.dispatch("cancel_world_exit", {
    doorToken = reply.worldActions.exits[1].doorToken, leaseToken = currentLease.leaseToken,
    requestId = roomName .. "-cancel", includeCatalogs = true,
  })
  assert(currentDoor.Room == currentRoom and currentDoor.Room.ForceLootName == nil,
    roomName .. " did not restore its original reward")
end

-- 5. A door whose room type the region does not build (an intro, a region
-- transition) keeps an in-place reward edit under "current".
RoomData.Q_Intro = { Name = "Q_Intro", RoomSetName = "Q" }
setRoomSet("N")
CurrentRun.CurrentRoom.NextRoomSet = { "Q" }
MapState.OfferedExitDoors = { [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "Q_Intro" } }
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
MapState.OfferedExitDoors[1].ForceRoomName = nil
row = exitRow()
local current = target(row, "roomCategory", "current")
assert(row.roomKind == "" and current ~= nil and current.enabled == true
    and current.acceptsReward == true,
  "an intro door lost its in-place reward edit")
local transition = target(row, "roomCategory", "combat")
assert(transition ~= nil and transition.enabled == true
    and transition.warning == "source_next_room_set"
    and row.targetDiagnostics.routes.roomSetName == "Q",
  "a region transition must offer the next region's room types with a warning")
local introReply = M.dispatch("apply_world_exit", {
  doorToken = row.doorToken, room = "current", reward = "ZeusUpgrade",
  requestId = "intro-zeus", includeCatalogs = true,
})
assert(introReply.worldActions.exits[1].reward == "ZeusUpgrade"
    and MapState.OfferedExitDoors[1].Room.Name == "Q_Intro",
  "an in-place edit on an intro door changed its room")

-- A door the game swapped to an anomaly room keeps its source region's types.
RoomData.B_Combat01 = { Name = "B_Combat01", RoomSetName = "Anomaly" }
RoomSets.Anomaly = { "B_Combat01" }
setRoomSet("F")
CurrentRun.CurrentRoom.DoAnomalies = true
MapState.OfferedExitDoors = { [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "B_Combat01" } }
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
MapState.OfferedExitDoors[1].ForceRoomName = nil
row = exitRow()
assert(row.targetDiagnostics.routes.roomSetName == "F"
    and target(row, "roomCategory", "story") ~= nil
    and target(row, "roomCategory", "shop") ~= nil,
  "an anomaly-swapped door lost its region's room types")

-- 6. Only what cannot be built is refused: a native probe that throws.
setRoomSet("F")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local nativeRewardEligible = IsRoomRewardEligible
IsRoomRewardEligible = function(run, room, reward, previously, args)
  if reward.Name == "MaxManaDrop" then error("native reward probe fault") end
  return nativeRewardEligible(run, room, reward, previously, args)
end
row = exitRow()
local faulted = target(row, "reward", "MaxManaDrop")
assert(faulted ~= nil and faulted.enabled == false
    and faulted.reason == "reward_eligibility_probe_error",
  "a reward whose native probe threw must be refused")
assert(target(row, "reward", "MaxHealthDrop").enabled == true,
  "one reward probe fault refused an unrelated reward")
assert(not pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = row.doorToken, room = "combat", reward = "MaxManaDrop",
    requestId = "faulted-reward", includeCatalogs = true,
  })
end), "a refused reward was applied")
IsRoomRewardEligible = nativeRewardEligible

local nativeEligible = IsRoomEligible
IsRoomEligible = function() error("native room probe fault") end
row = exitRow()
local broken = target(row, "roomCategory", "combat")
assert(broken ~= nil and broken.enabled == false
    and broken.reason == "room_eligibility_probe_error",
  "a room type whose every probe threw must be refused")
local stillCurrent = target(row, "roomCategory", "current")
assert(stillCurrent ~= nil and stillCurrent.enabled == true and stillCurrent.acceptsReward == true,
  "a refused own room type removed the in-place reward edit")
assert(not pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = row.doorToken, room = "combat",
    requestId = "faulted-route", includeCatalogs = true,
  })
end), "a refused room type was applied")
IsRoomEligible = nativeEligible

assert(not pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = "exit:stale", room = "combat", reward = "MaxHealthDrop",
    requestId = "missing-door", includeCatalogs = true,
  })
end), "a missing door was applied")

-- 7. Biome H (Fields of Mourning): NoReward doors carrying CageRewards expose
-- each cage slot with its own reward and no room_no_reward warning.
RoomData.H_Combat01 = {
  Name = "H_Combat01", RoomSetName = "H", NoReward = true, MaxCageRewards = 3,
}
RoomData.H_MiniBoss01 = { Name = "H_MiniBoss01", RoomSetName = "H", MaxCageRewards = 2 }
RoomData.H_Shop01 = { Name = "H_Shop01", RoomSetName = "H" }
RoomSets.H = { "H_Combat01", "H_MiniBoss01", "H_Shop01" }
setRoomSet("H")
CurrentRun.CurrentRoom.NumDoorCageRewards = 2
local hDoor = {
  ObjectId = 10,
  ChooseRoomArgs = {},
  ReadyToUse = true,
  RewardPreviewIconIds = {},
  RewardPreviewBackingIds = {},
  Room = {
    Name = "H_Combat01",
    RoomSetName = "H",
    NoReward = true,
    RewardStoreName = "RunProgress",
    CageRewards = {
      { RewardType = "MaxHealthDrop", ForceLootName = nil },
      { RewardType = "Boon", ForceLootName = "ZeusUpgrade" },
    },
  },
}
MapState.OfferedExitDoors = { [10] = hDoor }
local prevPreviewFn = CreateDoorRewardPreview
local previewCalls = {}
CreateDoorRewardPreview = function(door, chosenRewardType, chosenLootName, index, args)
  previewCalls[#previewCalls + 1] = {
    door = door, rewardType = chosenRewardType, lootName = chosenLootName, index = index,
  }
  if type(door.RewardPreviewIconIds) == "table" and index ~= nil then
    door.RewardPreviewIconIds[index] = 900 + index
    door.RewardPreviewBackingIds[index] = 800 + index
  end
  return prevPreviewFn(door, chosenRewardType, chosenLootName, index, args)
end
local hStatus = M.dispatch("status", { includeCatalogs = true })
assert(#hStatus.worldActions.exits == 2, "Fields door with 2 cages must emit 2 slot rows")
local slot1, slot2 = hStatus.worldActions.exits[1], hStatus.worldActions.exits[2]
assert(slot1.exitKind == "cageReward" and slot1.doorOrdinal == 1 and slot1.slotIndex == 1
    and slot1.reward == "MaxHealthDrop" and slot1.rewardWarning == nil,
  "cage slot 1 lost its native reward or kept room_no_reward")
assert(slot2.exitKind == "cageReward" and slot2.doorOrdinal == 1 and slot2.slotIndex == 2
    and slot2.reward == "ZeusUpgrade" and slot2.rewardWarning == nil,
  "cage slot 2 lost its native reward or kept room_no_reward")

-- Apply reward edits on slot 1 and slot 2 simultaneously and independently.
local hApplied1 = M.dispatch("apply_world_exit", {
  doorToken = slot1.doorToken, room = "combat", reward = "ApolloUpgrade",
  requestId = "h-slot1-apollo", includeCatalogs = true,
})
local hRow1 = hApplied1.worldActions.exits[1]
assert(hRow1.reward == "ApolloUpgrade" and hRow1.activeLease ~= nil
    and hDoor.Room.CageRewards[1].RewardType == "Boon"
    and hDoor.Room.CageRewards[1].ForceLootName == "ApolloUpgrade"
    and hDoor.Room.CageRewards[2].ForceLootName == "ZeusUpgrade",
  "cage slot 1 edit did not update only slot 1")
assert(previewCalls[#previewCalls].index == 1 and previewCalls[#previewCalls].lootName == "ApolloUpgrade",
  "cage slot 1 preview was not refreshed in place")

local hApplied2 = M.dispatch("apply_world_exit", {
  doorToken = hApplied1.worldActions.exits[2].doorToken, room = "combat", reward = "MaxManaDrop",
  requestId = "h-slot2-mana", includeCatalogs = true,
})
local hRow2 = hApplied2.worldActions.exits[2]
assert(hApplied2.worldActions.exits[1].activeLease ~= nil and hRow2.activeLease ~= nil
    and hDoor.Room.CageRewards[2].RewardType == "MaxManaDrop",
  "editing slot 2 invalidated slot 1 or did not update slot 2")
M.dispatch("cancel_world_exit", {
  doorToken = hRow2.doorToken, leaseToken = hRow2.activeLease.leaseToken,
  requestId = "h-slot2-cancel", includeCatalogs = true,
})
assert(hDoor.Room.CageRewards[2].ForceLootName == "ZeusUpgrade"
    and hDoor.Room.CageRewards[1].ForceLootName == "ApolloUpgrade",
  "cancelling slot 2 did not preserve slot 1")

-- Reroll externally on slot 2 invalidates slot 2's stale token while slot 1 stays leased.
hDoor.Room.CageRewards[2] = { RewardType = "RoomMoneyDrop", ForceLootName = nil }
assert(not pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = slot2.doorToken, room = "combat", reward = "MaxHealthDrop",
    requestId = "h-slot2-stale", includeCatalogs = true,
  })
end), "rerolled cage slot accepted a stale token")
local hAfterReroll = M.dispatch("status", { includeCatalogs = true })
assert(hAfterReroll.worldActions.exits[1].activeLease ~= nil,
  "external reroll on slot 2 dropped slot 1's active lease")

-- Cancel slot 1 restores original slot 1 reward.
local hRow1After = hAfterReroll.worldActions.exits[1]
M.dispatch("cancel_world_exit", {
  doorToken = hRow1After.doorToken, leaseToken = hRow1After.activeLease.leaseToken,
  requestId = "h-slot1-cancel", includeCatalogs = true,
})
assert(hDoor.Room.CageRewards[1].RewardType == "MaxHealthDrop"
    and hDoor.Room.CageRewards[1].ForceLootName == nil,
  "cancel did not restore cage slot 1")

-- Room category reservation on a Fields door previews the reserved reward and
-- materializes CageRewards with chosen reward at slot 1.
local hFresh = M.dispatch("status", { includeCatalogs = true }).worldActions.exits[1]
local hRouteReply = M.dispatch("apply_world_exit", {
  doorToken = hFresh.doorToken, room = "miniboss", reward = "ApolloUpgrade",
  requestId = "h-miniboss-apollo", includeCatalogs = true,
})
assert(hRouteReply.worldActions.exits[1].activeLease.room == "miniboss"
    and hRouteReply.worldActions.exits[1].activeLease.reward == "ApolloUpgrade")
assert(hDoor.PreviewReward == "ApolloUpgrade",
  "room-type reservation on a Fields door did not preview the reserved reward")
local hEntered = AttemptUseDoor(hDoor)
assert(hEntered.Name == "H_MiniBoss01" and type(hEntered.CageRewards) == "table"
    and #hEntered.CageRewards == 2
    and hEntered.CageRewards[1].RewardType == "Boon"
    and hEntered.CageRewards[1].ForceLootName == "ApolloUpgrade",
  "materialized Fields miniboss did not preserve CageRewards with chosen reward")

-- 8. Biome O (Rift of Thessaly): MapState.ShipWheels observed even when
-- MapState.OfferedExitDoors is empty, editable in place and cleaned up on use.
setRoomSet("O")
CurrentRun.CurrentRoom.NoReward = true
MapState.OfferedExitDoors = {}
local wheelLeft = {
  ObjectId = 501, Name = "ShipsSteeringWheelLeft", ReadyToUse = true,
  Room = CurrentRun.CurrentRoom, RewardStoreName = "RunProgress",
  ChosenRewardType = "MaxHealthDrop", ForceLootName = nil,
}
local wheelRight = {
  ObjectId = 502, Name = "ShipsSteeringWheelRight", ReadyToUse = true,
  Room = CurrentRun.CurrentRoom, RewardStoreName = "RunProgress",
  ChosenRewardType = "Boon", ForceLootName = "ZeusUpgrade",
}
MapState.ShipWheels = { [501] = wheelLeft, [502] = wheelRight }
local prevIsUseable, prevIsAlive = IsUseable, IsAlive
IsUseable = function(args)
  local w = MapState.ShipWheels and MapState.ShipWheels[args.Id]
  return w ~= nil and w.ReadyToUse == true
end
IsAlive = function(args)
  return MapState.ShipWheels and MapState.ShipWheels[args.Id] ~= nil
end

local oStatus = M.dispatch("status", { includeCatalogs = true })
assert(#oStatus.worldActions.exits == 2, "ShipWheels were not observed when OfferedExitDoors is empty")
local leftRow, rightRow = oStatus.worldActions.exits[1], oStatus.worldActions.exits[2]
assert(leftRow.exitKind == "shipWheel" and leftRow.wheelSide == "left"
    and leftRow.reward == "MaxHealthDrop" and leftRow.rewardWarning == nil)
assert(rightRow.exitKind == "shipWheel" and rightRow.wheelSide == "right"
    and rightRow.reward == "ZeusUpgrade" and rightRow.rewardWarning == nil)

local oApplied = M.dispatch("apply_world_exit", {
  doorToken = leftRow.doorToken, room = "current", reward = "ApolloUpgrade",
  requestId = "o-left-apollo", includeCatalogs = true,
})
local oLeftAfter = oApplied.worldActions.exits[1]
assert(oLeftAfter.reward == "ApolloUpgrade" and oLeftAfter.activeLease ~= nil
    and wheelLeft.ChosenRewardType == "Boon" and wheelLeft.ForceLootName == "ApolloUpgrade",
  "left ship wheel reward was not updated")
assert(previewCalls[#previewCalls].door == wheelLeft and previewCalls[#previewCalls].lootName == "ApolloUpgrade",
  "left ship wheel preview was not updated")

M.dispatch("cancel_world_exit", {
  doorToken = oLeftAfter.doorToken, leaseToken = oLeftAfter.activeLease.leaseToken,
  requestId = "o-left-cancel", includeCatalogs = true,
})
assert(wheelLeft.ChosenRewardType == "MaxHealthDrop" and wheelLeft.ForceLootName == nil,
  "cancel did not restore left ship wheel")

-- Once wheels are used (ReadyToUse = false), they vanish and stale tokens are refused.
wheelLeft.ReadyToUse = false
wheelRight.ReadyToUse = false
local oAfterUse = M.dispatch("status", { includeCatalogs = true })
assert(#oAfterUse.worldActions.exits == 0, "consumed ShipWheels remained editable")
assert(not pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = leftRow.doorToken, room = "current", reward = "ApolloUpgrade",
    requestId = "o-left-stale", includeCatalogs = true,
  })
end), "consumed ShipWheel accepted a stale token")
MapState.ShipWheels = {}
IsUseable, IsAlive = prevIsUseable, prevIsAlive
CreateDoorRewardPreview = prevPreviewFn

-- Yielding RefreshUseButton calls must run inside `thread(...)` so apply/cancel
-- on Fields CageRewards and Thessaly ShipWheels do not yield across dispatch.
local prevRefreshUseButton, prevThread = RefreshUseButton, thread
local refreshedTargets = {}
RefreshUseButton = function(id, target)
  coroutine.yield(0)
  refreshedTargets[#refreshedTargets + 1] = { id = id, target = target }
end
thread = function(fn, ...)
  local co = coroutine.create(fn)
  local ok, err = coroutine.resume(co, ...)
  assert(ok, err)
  if coroutine.status(co) == "suspended" then
    local ok2, err2 = coroutine.resume(co)
    assert(ok2, err2)
  end
end

setRoomSet("H")
local yieldDoor = {
  ObjectId = 11,
  ChooseRoomArgs = {},
  ReadyToUse = true,
  RewardPreviewIconIds = {},
  RewardPreviewBackingIds = {},
  Room = {
    Name = "H_Combat01",
    RoomSetName = "H",
    NoReward = true,
    RewardStoreName = "RunProgress",
    CageRewards = {
      { RewardType = "MaxHealthDrop", ForceLootName = nil },
    },
  },
}
MapState.OfferedExitDoors = { [11] = yieldDoor }
local yieldCageRow = M.dispatch("status", { includeCatalogs = true }).worldActions.exits[1]
local yieldApplied = M.dispatch("apply_world_exit", {
  doorToken = yieldCageRow.doorToken, room = "current", reward = "ZeusUpgrade",
  requestId = "h-yield-apply", includeCatalogs = true,
})
assert(#refreshedTargets >= 1 and refreshedTargets[#refreshedTargets].id == yieldDoor.ObjectId,
  "yielding RefreshUseButton did not refresh cage door via thread")
M.dispatch("cancel_world_exit", {
  doorToken = yieldApplied.worldActions.exits[1].doorToken,
  leaseToken = yieldApplied.worldActions.exits[1].activeLease.leaseToken,
  requestId = "h-yield-cancel", includeCatalogs = true,
})

setRoomSet("O")
CurrentRun.CurrentRoom.NoReward = true
MapState.OfferedExitDoors = {}
local yieldWheel = {
  ObjectId = 503, Name = "ShipsSteeringWheelForward", ReadyToUse = true,
  Room = CurrentRun.CurrentRoom, RewardStoreName = "RunProgress",
  ChosenRewardType = "MaxHealthDrop", ForceLootName = nil,
}
MapState.ShipWheels = { [503] = yieldWheel }
local prevYieldUseable, prevYieldAlive = IsUseable, IsAlive
IsUseable = function(args) return MapState.ShipWheels and MapState.ShipWheels[args.Id] and MapState.ShipWheels[args.Id].ReadyToUse == true end
IsAlive = function(args) return MapState.ShipWheels and MapState.ShipWheels[args.Id] ~= nil end
local yieldWheelRow = M.dispatch("status", { includeCatalogs = true }).worldActions.exits[1]
assert(yieldWheelRow.wheelSide == "forward")
local yieldWheelApplied = M.dispatch("apply_world_exit", {
  doorToken = yieldWheelRow.doorToken, room = "current", reward = "ApolloUpgrade",
  requestId = "o-yield-apply", includeCatalogs = true,
})
assert(refreshedTargets[#refreshedTargets].id == yieldWheel.ObjectId,
  "yielding RefreshUseButton did not refresh ship wheel via thread")
M.dispatch("cancel_world_exit", {
  doorToken = yieldWheelApplied.worldActions.exits[1].doorToken,
  leaseToken = yieldWheelApplied.worldActions.exits[1].activeLease.leaseToken,
  requestId = "o-yield-cancel", includeCatalogs = true,
})
MapState.ShipWheels = {}
IsUseable, IsAlive = prevYieldUseable, prevYieldAlive
RefreshUseButton, thread = prevRefreshUseButton, prevThread

-- 9. Ephyra (Biome N) CloseDoorsOnUse revisit: LeaveRoom clears stale
-- CurrentRun.ClosedDoors for the materialized destination only after
-- AssignRoomToExitDoor succeeds, leaving N_Hub door closures untouched.
local prevRoomNHub, prevRoomNMiniBoss01, prevRoomNCombat01 =
  RoomData.N_Hub, RoomData.N_MiniBoss01, RoomData.N_Combat01
local prevRoomSetN = RoomSets.N
local prevClosedDoors = CurrentRun.ClosedDoors
local prevNMiniBoss01Eligible = roomEligible.N_MiniBoss01

RoomData.N_Hub = { Name = "N_Hub", RoomSetName = "N", CloseDoorsOnUse = true }
RoomData.N_MiniBoss01 = {
  Name = "N_MiniBoss01", RoomSetName = "N", CloseDoorsOnUse = true,
  MaxCreationsThisRun = 1, MaxAppearancesThisBiome = 1,
}
RoomData.N_Combat01 = { Name = "N_Combat01", RoomSetName = "N", CloseDoorsOnUse = true }
RoomSets.N = { "N_MiniBoss01", "N_Combat01", "N_Story01", "N_Shop01" }
roomEligible.N_MiniBoss01 = false
CurrentRun.ClosedDoors = {
  N_Hub = { [560705] = true },
  N_MiniBoss01 = { [560908] = true },
}

setRoomSet("N")
CurrentRun.CurrentRoom.Name = "N_Hub"
CurrentRun.CurrentRoom.CloseDoorsOnUse = true
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "N_Combat01" },
}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local nDoor = MapState.OfferedExitDoors[1]

local nRowFail = exitRow()
local nFailApplied = M.dispatch("apply_world_exit", {
  doorToken = nRowFail.doorToken, room = "N_MiniBoss01",
  requestId = "n-miniboss-rollback", includeCatalogs = true,
})
assert(nFailApplied.worldActions.exits[1].activeLease.room == "N_MiniBoss01")
local prevAssignN = AssignRoomToExitDoor
AssignRoomToExitDoor = function(...) error("native assign fault") end
local nFallbackRoom = AttemptUseDoor(nDoor)
AssignRoomToExitDoor = prevAssignN
assert(nFallbackRoom.Name == "N_Combat01",
  "failed route materialization did not fall back to original N room")
assert(CurrentRun.ClosedDoors.N_MiniBoss01[560908] == true
    and CurrentRun.ClosedDoors.N_Hub[560705] == true,
  "failed route materialization mutated CurrentRun.ClosedDoors")

setRoomSet("N")
CurrentRun.CurrentRoom.Name = "N_Hub"
CurrentRun.CurrentRoom.CloseDoorsOnUse = true
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "N_Combat01" },
}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
nDoor = MapState.OfferedExitDoors[1]
local nRowOk = exitRow()
M.dispatch("apply_world_exit", {
  doorToken = nRowOk.doorToken, room = "N_MiniBoss01",
  requestId = "n-miniboss-revisit", includeCatalogs = true,
})
local nEntered = AttemptUseDoor(nDoor)
assert(nEntered.Name == "N_MiniBoss01", "revisited Ephyra door did not build N_MiniBoss01")
assert(CurrentRun.ClosedDoors.N_MiniBoss01 == nil,
  "revisited CloseDoorsOnUse room retained stale CurrentRun.ClosedDoors entry")
assert(CurrentRun.ClosedDoors.N_Hub[560705] == true,
  "clearing revisited destination doors touched N_Hub ClosedDoors")

-- Model native SetupDefaultDoor + UnlockRoomExits in the revisited room.
local returnDoor = { ObjectId = 560908, ReadyToUse = false }
local closedForRoom = CurrentRun.ClosedDoors[CurrentRun.CurrentRoom.Name]
MapState.OfferedExitDoors = {}
if not (type(closedForRoom) == "table" and closedForRoom[returnDoor.ObjectId]) then
  MapState.OfferedExitDoors[returnDoor.ObjectId] = returnDoor
end
assert(MapState.OfferedExitDoors[560908] == returnDoor,
  "native SetupDefaultDoor excluded the return door after revisit")
if next(MapState.OfferedExitDoors) ~= nil then
  returnDoor.ReadyToUse = true
end
assert(returnDoor.ReadyToUse == true,
  "native UnlockRoomExits left the revisited room return door locked")

-- On a return to N_Hub, native SetupRoomReward restores the previous offer
-- for the same physical door. An explicit boon must survive that lookup.
do
  local setupRoomReward = SetupRoomReward
  local previousHistory = CurrentRun.RoomHistory
  local previousHera = LootData.HeraUpgrade
  LootData.HeraUpgrade = { Name = "HeraUpgrade", GodLoot = true }
  RoomData.N_Combat01.ChosenRewardType = "Boon"
  RoomData.N_MiniBoss01.ChosenRewardType = "Boon"

  SetupRoomReward = function(run, room, previously, args)
    local source = run.CurrentRoom
    if source.PersistentExitDoorRewards and args and args.Door then
      local previousHub = run.RoomHistory[1]
      local previous = previousHub.OfferedRewards[args.Door.ObjectId]
      if previous then room.ForceLootName = previous.ForceLootName end
    end
    return setupRoomReward(run, room, previously, args)
  end

  local givenLoot
  local function giveLoot(args)
    givenLoot = args.ForceLootName
  end

  local function spawnRoomReward()
    -- Model the supported build's ordinary post-combat Boon branch. The
    -- observable result is the concrete god passed to GiveLoot.
    givenLoot = nil
    local room = CurrentRun.CurrentRoom
    if room.ChosenRewardType == "Boon" and not room.DeferReward then
      giveLoot({ ForceLootName = room.ForceLootName })
    end
  end

  local function returnToHub()
    setRoomSet("N")
    local hub = CurrentRun.CurrentRoom
    hub.Name = "N_Hub"
    hub.PersistentExitDoorRewards = true
    hub.TimesVisited = 2
    CurrentRun.RoomHistory = { {
      Name = "N_Hub",
      OfferedRewards = {
        [1] = { Type = "Boon", ForceLootName = "PoseidonUpgrade" },
        [2] = { Type = "Boon", ForceLootName = "ZeusUpgrade" },
      },
    } }
    for id = 1, 2 do
      MapState.OfferedExitDoors[id] = {
        ObjectId = id, ChooseRoomArgs = {}, ForceRoomName = "N_Combat01",
      }
    end
    DoUnlockRoomExits(CurrentRun, hub)
    return hub, MapState.OfferedExitDoors[1]
  end

  local hub, chosenDoor = returnToHub()
  M.dispatch("apply_world_exit", {
    doorToken = exitRow().doorToken, room = "N_MiniBoss01", reward = "HeraUpgrade",
    requestId = "n-miniboss-hera", includeCatalogs = true,
  })
  assert(chosenDoor.PreviewReward == "HeraUpgrade", "Ephyra door did not preview Hera")
  local enteredWithHera = AttemptUseDoor(chosenDoor)
  assert(enteredWithHera.Name == "N_MiniBoss01", "Ephyra door did not lead to Satyr Champion")
  spawnRoomReward()
  assert(givenLoot == "HeraUpgrade", "Ephyra history replaced the miniboss's Hera drop")
  assert(hub.OfferedRewards[1].ForceLootName == "HeraUpgrade"
    and hub.OfferedRewards[2].ForceLootName == "ZeusUpgrade",
    "Ephyra route commit must update only the selected door's offer")

  hub, chosenDoor = returnToHub()
  local edited = M.dispatch("apply_world_exit", {
    doorToken = exitRow().doorToken, room = "combat", reward = "HeraUpgrade",
    requestId = "n-current-hera-cancel", includeCatalogs = true,
  }).worldActions.exits[1]
  assert(chosenDoor.PreviewReward == "HeraUpgrade" and edited.reward == "HeraUpgrade",
    "Ephyra history replaced Hera on the existing combat room")
  M.dispatch("cancel_world_exit", {
    doorToken = edited.doorToken, leaseToken = edited.activeLease.leaseToken,
    requestId = "n-cancel-current-hera", includeCatalogs = true,
  })
  assert(chosenDoor.Room.ForceLootName == "PoseidonUpgrade"
    and hub.OfferedRewards[1].ForceLootName == "PoseidonUpgrade"
    and hub.OfferedRewards[2].ForceLootName == "ZeusUpgrade",
    "Cancel did not restore the selected Ephyra offer and preserve its sibling")
  M.dispatch("apply_world_exit", {
    doorToken = exitRow().doorToken, room = "combat", reward = "HeraUpgrade",
    requestId = "n-current-hera-enter", includeCatalogs = true,
  })
  local enteredInPlace = AttemptUseDoor(chosenDoor)
  spawnRoomReward()
  assert(enteredInPlace.Name == "N_Combat01" and givenLoot == "HeraUpgrade",
    "Ephyra room did not drop Hera after the in-place boon edit")

  hub, chosenDoor = returnToHub()
  M.dispatch("apply_world_exit", {
    doorToken = exitRow().doorToken, room = "N_MiniBoss01",
    requestId = "n-miniboss-any-reward", includeCatalogs = true,
  })
  local enteredWithDefault = AttemptUseDoor(chosenDoor)
  spawnRoomReward()
  assert(enteredWithDefault.Name == "N_MiniBoss01" and givenLoot == "PoseidonUpgrade",
    "Any Reward did not keep the native persistent-offer behavior")
  SetupRoomReward = setupRoomReward
  CurrentRun.RoomHistory = previousHistory
  LootData.HeraUpgrade = previousHera
end

RoomData.N_Hub, RoomData.N_MiniBoss01, RoomData.N_Combat01 =
  prevRoomNHub, prevRoomNMiniBoss01, prevRoomNCombat01
RoomSets.N = prevRoomSetN
CurrentRun.ClosedDoors = prevClosedDoors
roomEligible.N_MiniBoss01 = prevNMiniBoss01Eligible

-- 10. Deterministically-ineligible LegalEncounters fallback: when every native
-- encounter in LegalEncounters fails IsEncounterEligible, prepare a fallback
-- encounter and RecordEncounter after Assign succeeds, while leaving normal
-- eligible rooms to native ChooseEncounter.
local prevLeaveRoomB = LeaveRoom
local prevChooseEncounterB = ChooseEncounter
local prevRecordEncounterB = RecordEncounter
local prevFStoryLegal = RoomData.F_Story01.LegalEncounters
local prevFCombatLegal = RoomData.F_Combat01.LegalEncounters
local prevStoryArachne = EncounterData.Story_Arachne_01
local prevStoryArachneEligible = encounterEligible.Story_Arachne_01

local chooseEncounterCalls, recordEncounterCalls = 0, 0
ChooseEncounter = function(run, room, args)
  chooseEncounterCalls = chooseEncounterCalls + 1
  return prevChooseEncounterB(run, room, args)
end
RecordEncounter = function(run, encounter)
  recordEncounterCalls = recordEncounterCalls + 1
  return prevRecordEncounterB(run, encounter)
end
LeaveRoom = function(run, door)
  if door.Room.Encounter == nil then
    door.Room.Encounter = ChooseEncounter(run, door.Room)
    RecordEncounter(run, door.Room.Encounter)
  end
  return prevLeaveRoomB(run, door)
end

RoomData.F_Story01.LegalEncounters = { "Story_Arachne_01" }
EncounterData.Story_Arachne_01 = { Name = "Story_Arachne_01", MaxAppearancesThisBiome = 1 }
encounterEligible.Story_Arachne_01 = false
CurrentRun.EncountersOccurredBiomeCache.Story_Arachne_01 = nil

setRoomSet("F")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local bDoor = MapState.OfferedExitDoors[1]
local bRow = exitRow()
M.dispatch("apply_world_exit", {
  doorToken = bRow.doorToken, room = "story",
  requestId = "f-story-revisit", includeCatalogs = true,
})
local chooseBeforeStory = chooseEncounterCalls
local bEntered = AttemptUseDoor(bDoor)
assert(bEntered.Name == "F_Story01"
    and type(bEntered.Encounter) == "table"
    and bEntered.Encounter.Name == "Story_Arachne_01",
  "revisited story room did not receive fallback encounter")
assert(chooseEncounterCalls == chooseBeforeStory,
  "revisited story room still invoked native ChooseEncounter")
assert(CurrentRun.EncountersOccurredBiomeCache.Story_Arachne_01 == 1,
  "RecordEncounter did not record fallback encounter after route commit")

-- If AssignRoomToExitDoor fails after prepareFallbackEncounter, RecordEncounter
-- must not be called for the aborted F_Story01 route.
CurrentRun.EncountersOccurredBiomeCache.Story_Arachne_01 = nil
RoomData.F_Combat01.LegalEncounters = { "CombatNormal" }
setRoomSet("F")
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "F_Combat01" },
}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local bFailDoor = MapState.OfferedExitDoors[1]
bFailDoor.ForceRoomName = nil
local bFailRow = exitRow()
M.dispatch("apply_world_exit", {
  doorToken = bFailRow.doorToken, room = "story",
  requestId = "f-story-rollback", includeCatalogs = true,
})
local recordBeforeFail = recordEncounterCalls
local prevAssignB = AssignRoomToExitDoor
AssignRoomToExitDoor = function(...) error("assign failed") end
local bFallback = AttemptUseDoor(bFailDoor)
AssignRoomToExitDoor = prevAssignB
assert(bFallback.Name == "F_Combat01")
assert(recordEncounterCalls == recordBeforeFail + 1
    and CurrentRun.EncountersOccurredBiomeCache.Story_Arachne_01 == nil,
  "RecordEncounter ran for a rolled-back fallback encounter")

-- Normal eligible rooms must still leave target.Encounter nil for native ChooseEncounter.
RoomData.F_Combat01.LegalEncounters = { "CombatNormal" }
setRoomSet("F")
MapState.OfferedExitDoors = {
  [1] = { ObjectId = 1, ChooseRoomArgs = {}, ForceRoomName = "F_Story01" },
}
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local bNormalDoor = MapState.OfferedExitDoors[1]
bNormalDoor.ForceRoomName = nil
local bNormalRow = exitRow()
M.dispatch("apply_world_exit", {
  doorToken = bNormalRow.doorToken, room = "combat",
  requestId = "f-combat-normal", includeCatalogs = true,
})
local chooseBeforeCombat = chooseEncounterCalls
local bNormalEntered = AttemptUseDoor(bNormalDoor)
assert(bNormalEntered.Name == "F_Combat01"
    and type(bNormalEntered.Encounter) == "table"
    and bNormalEntered.Encounter.Name == "CombatNormal",
  "normal combat room failed to resolve native encounter")
assert(chooseEncounterCalls == chooseBeforeCombat + 1,
  "eligible combat room bypassed native ChooseEncounter")

LeaveRoom = prevLeaveRoomB
ChooseEncounter = prevChooseEncounterB
RecordEncounter = prevRecordEncounterB
RoomData.F_Story01.LegalEncounters = prevFStoryLegal
RoomData.F_Combat01.LegalEncounters = prevFCombatLegal
EncounterData.Story_Arachne_01 = prevStoryArachne
encounterEligible.Story_Arachne_01 = prevStoryArachneEligible

-- 11. Unknown outcome: a native failure after the edit began is never
-- replayed, and the same request cannot run again.
setRoomSet("F")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
row = exitRow()
local nativeAssign = AssignRoomToExitDoor
local assignCalls = 0
AssignRoomToExitDoor = function(...)
  assignCalls = assignCalls + 1
  error("native assign lost its reply")
end
local firstOk, firstError = pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = row.doorToken, room = "current", reward = "MaxHealthDrop",
    requestId = "unknown-outcome", includeCatalogs = true,
  })
end)
assert(not firstOk and tostring(firstError):find("MGT_OUTCOME_UNKNOWN", 1, true),
  "a failed in-flight edit was not reported as an unknown outcome")
local againOk, againError = pcall(function()
  M.dispatch("apply_world_exit", {
    doorToken = row.doorToken, room = "current", reward = "MaxHealthDrop",
    requestId = "unknown-outcome", includeCatalogs = true,
  })
end)
assert(not againOk and tostring(againError):find("do not retry", 1, true)
    and assignCalls == 1,
  "an unknown outcome was replayed")
AssignRoomToExitDoor = nativeAssign

print("hades2_modify_exit_allow_and_warn_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-hades2-modify-exit-") as directory:
    script = Path(directory) / "modify_exit.lua"
    script.write_text(BASE + MODEL + scenario, encoding="utf-8")
    result = subprocess.run(
        [
            LUA, str(script),
            str(ROOT / "Modules/hades2/backend/runtime/hades.lua"),
            str(RESIDENT_DISPATCH_CONTRACT),
        ],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "hades2_modify_exit_allow_and_warn_ok" in result.stdout

print("hades2_modify_exit_allow_and_warn_ok")
