"""#916: cage previews publish shared offered rewards only on door commitment."""

import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
LUA = require_lua52("Hades II cage reward index")
BASE = (
    (FIXTURES / "gathering_room_model.lua")
    .read_text(encoding="utf-8")
    .split("local nativeCreate = CreateRoom")[0]
)
MODEL = (FIXTURES / "occurrence_routing_model.lua").read_text(encoding="utf-8")

SCENARIO = r"""
RoomData.H_Combat01 = { Name = "H_Combat01", RoomSetName = "H", NoReward = true }
RoomData.H_MiniBoss01 = { Name = "H_MiniBoss01", RoomSetName = "H", MaxCageRewards = 2 }
RoomSets.H = { "H_Combat01", "H_MiniBoss01" }
local commitIndex, committedDoor
local nativeLeave = LeaveRoom
LeaveRoom = function(run, door)
  commitIndex = DeepCopyTable(MapState.OfferedRewards)
  committedDoor = door
  return nativeLeave(run, door)
end
local commitOwner = LeaveRoom
local previewOwner = CreateDoorRewardPreview
local request = 0
local function requestId()
  request = request + 1
  return "cage-index-" .. tostring(request)
end
local function row(door, slotIndex)
  for _, value in ipairs(M.dispatch("status", { includeCatalogs = true }).worldActions.exits) do
    if value.objectId == door.ObjectId and value.slotIndex == slotIndex then return value end
  end
  error("missing cage slot")
end
local function apply(door, slotIndex, reward, room)
  M.dispatch("apply_world_exit", {
    doorToken = row(door, slotIndex).doorToken, room = room or "current", reward = reward,
    requestId = requestId(), includeCatalogs = true,
  })
  return row(door, slotIndex)
end
local function cancel(value)
  M.dispatch("cancel_world_exit", {
    doorToken = value.doorToken, leaseToken = value.activeLease.leaseToken,
    requestId = requestId(), includeCatalogs = true,
  })
end
local function assertIndex(actual, expected, message)
  for key, value in pairs(expected) do assert(actual[key] == value, message .. ": " .. key) end
  for key, value in pairs(actual) do assert(expected[key] == value, message .. ": " .. key) end
end
local function setup()
  M.dispatch("disable_all", {})
  setRoomSet("H")
  CurrentRun.CurrentRoom.NumDoorCageRewards = 2
  local function door(id, rewards)
    return {
      ObjectId = id, ReadyToUse = true, ChooseRoomArgs = {},
      Room = {
        Name = "H_Combat01", RoomSetName = "H", NoReward = true,
        RewardStoreName = "RunProgress", CageRewards = rewards,
      },
    }
  end
  local a = door(10, {
    { RewardType = "MaxHealthDrop" }, { RewardType = "Boon", ForceLootName = "ZeusUpgrade" },
  })
  local b = door(20, { { RewardType = "MaxManaDrop" }, { RewardType = "MaxHealthDrop" } })
  MapState.OfferedExitDoors = { [10] = a, [20] = b }
  -- Native DoUnlockRoomExits records all scalar/cage offerings, retaining this
  -- shared index while the player can still choose or reroll an exit.
  local offered = { MaxHealthDrop = true, Boon = true, MaxManaDrop = true, NativeHistory = true }
  MapState.OfferedRewards = offered
  commitIndex, committedDoor = nil, nil
  return a, b, offered, DeepCopyTable(offered)
end

-- Apply/Cancel edits one physical slot without publishing its preview. Native
-- additions during a lease and a sibling's same reward remain authoritative.
local a, b, offered, expected = setup()
local aLease = apply(a, 1, "StackUpgrade")
local bLease = apply(b, 1, "StackUpgrade")
assert(a.Room.CageRewards[1].RewardType == "StackUpgrade"
    and b.Room.CageRewards[1].RewardType == "StackUpgrade")
assertIndex(offered, expected, "preview polluted the shared offered reward index")
cancel(aLease)
assert(a.Room.CageRewards[1].RewardType == "MaxHealthDrop"
    and b.Room.CageRewards[1].RewardType == "StackUpgrade")
offered.StackUpgrade = true
expected.StackUpgrade = true
cancel(bLease)
assert(b.Room.CageRewards[1].RewardType == "MaxManaDrop")
assert(MapState.OfferedRewards == offered, "cancel replaced the native shared index")
assertIndex(offered, expected, "cancel removed native or sibling index ownership")
assert(LeaveRoom == commitOwner and CreateDoorRewardPreview == previewOwner,
  "cancel left an unused world-exit hook installed")

-- Disable All has the same cancellation semantics across multiple owners.
a, b, offered, expected = setup()
apply(a, 1, "StackUpgrade")
apply(b, 2, "WeaponUpgrade")
offered.NativeAddedAfterPreview = true
expected.NativeAddedAfterPreview = true
M.dispatch("disable_all", {})
assert(a.Room.CageRewards[1].RewardType == "MaxHealthDrop"
    and b.Room.CageRewards[2].RewardType == "MaxHealthDrop")
assertIndex(offered, expected, "Disable All retained a trainer preview in the shared index")
assert(LeaveRoom == commitOwner and CreateDoorRewardPreview == previewOwner)

-- Native access checks run before LeaveRoom. Only the selected door's two
-- active slots become offered rewards; another door's preview is cancelled.
a, b, offered, expected = setup()
apply(a, 1, "StackUpgrade")
apply(a, 2, "RoomMoneyDrop")
apply(b, 1, "WeaponUpgrade")
assertIndex(offered, expected, "multiple previews published before commitment")
a.Blocked = true
assert(AttemptUseDoor(a) == false and committedDoor == nil)
assertIndex(offered, expected, "a blocked door committed preview rewards")
a.Blocked = nil
offered.NativeAddedAfterPreview = true
expected.NativeAddedAfterPreview = true
local leaveCount = nativeLeaveCalls
local entered = AttemptUseDoor(a)
expected.StackUpgrade, expected.RoomMoneyDrop = true, true
assert(entered == a.Room and committedDoor == a and nativeLeaveCalls == leaveCount + 1)
assertIndex(commitIndex, expected, "native LeaveRoom did not receive exactly the committed rewards")
assertIndex(offered, expected, "commit replaced native/sibling index entries")
assert(b.Room.CageRewards[1].RewardType == "MaxManaDrop"
    and b.Room.CageRewards[2].RewardType == "MaxHealthDrop",
  "committing another door retained an unused cage edit")
assert(LeaveRoom == commitOwner and CreateDoorRewardPreview == previewOwner)

-- A native reroll invalidates that slot's lease even without another status
-- poll; a still-owned slot on the same door is independently committed.
a, b, offered, expected = setup()
apply(a, 1, "StackUpgrade")
apply(a, 2, "RoomMoneyDrop")
a.Room.CageRewards[1] = { RewardType = "WeaponUpgrade" }
offered.WeaponUpgrade, expected.WeaponUpgrade = true, true
AttemptUseDoor(a)
expected.RoomMoneyDrop = true
assertIndex(commitIndex, expected, "a stale cage lease published its former preview")
assert(a.Room.CageRewards[1].RewardType == "WeaponUpgrade",
  "commit overwrote the native replacement of a stale slot")

-- Cancelling a route must retain the commit owner for another door's cage
-- lease; cancelling a cage must likewise preserve a live route reservation.
a, b, offered, expected = setup()
apply(a, 1, "StackUpgrade")
cancel(apply(b, 1, nil, "miniboss"))
AttemptUseDoor(a)
expected.StackUpgrade = true
assertIndex(commitIndex, expected, "route cancellation removed the cage commit owner")
a, b, offered, expected = setup()
apply(b, 1, nil, "miniboss")
cancel(apply(a, 1, "StackUpgrade"))
assert(AttemptUseDoor(b).Name == "H_MiniBoss01",
  "cage cancellation removed the route commit owner")
assertIndex(commitIndex, expected, "cancelled cage reward leaked through route commitment")
print("hades2_cage_reward_index_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-hades2-cage-index-") as directory:
    script = Path(directory) / "cage_index.lua"
    script.write_text(BASE + MODEL + SCENARIO, encoding="utf-8")
    result = subprocess.run(
        [
            LUA,
            str(script),
            str(ROOT / "Modules/hades2/backend/runtime/hades.lua"),
            str(RESIDENT_DISPATCH_CONTRACT),
        ],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "hades2_cage_reward_index_ok" in result.stdout

print("hades2_cage_reward_index_ok")
