"""Hades II named occurrence one-shot commits at native room admission."""

import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
LUA = require_lua52("Hades II named occurrence native room commit")
BASE = (
    FIXTURES / "gathering_room_model.lua"
).read_text(encoding="utf-8").split("local nativeCreate = CreateRoom")[0]
MODEL = (
    FIXTURES / "occurrence_routing_model.lua"
).read_text(encoding="utf-8")

scenario = r"""
setRoomSet("F")
setOccurrence("npc:Arachne", "offered-unselected")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local chosen, other
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.ReadyToUse and door.Room.Name == "F_Story01" then chosen = door
  elseif door.ReadyToUse then other = door end
end
assert(chosen and other, "native offered exits did not include both destinations")
assert(M.nextOccurrenceTarget == "npc:Arachne"
    and M.nextOccurrenceToken == "offered-unselected"
    and M.lastConsumedNextOccurrenceToken == nil,
  "mere offer consumed the run-scoped one-shot before player selection")
assert(CurrentRun.CurrentRoom.Name == "F_Start", "offering changed active room")

-- The player takes the other legal exit: this must not count as fulfilling
-- the named occurrence even though it was genuinely offered and previewed.
assert(AttemptUseDoor(other).Name == other.Room.Name)
assert(M.nextOccurrenceTarget == "npc:Arachne"
    and M.lastConsumedNextOccurrenceToken == nil,
  "unselected target consumed on a competing exit's StartRoom")

-- Re-enter an eligible owner fixture with a fresh room creation window;
-- same resident/run and pending one-shot survives the former room.
setRoomSet("F")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local matching
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.ReadyToUse and door.Room.Name == "F_Story01" then matching = door end
end
assert(matching, "matching room was not native-eligible at the new opportunity")
assert(M.lastConsumedNextOccurrenceToken == nil, "offering was treated as commitment")
matching.Room.pausePresentation = true
local entering = coroutine.create(function() return AttemptUseDoor(matching) end)
local ok, state = coroutine.resume(entering)
assert(ok and state == "presenting" and CurrentRun.CurrentRoom == matching.Room)
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil
    and M.lastConsumedNextOccurrenceToken == "offered-unselected",
  "entered the matching room but the request remained active during presentation")
setOccurrence("shop:Charon", "rearmed")
local resumed, result = coroutine.resume(entering)
assert(resumed and result.Name == "F_Story01" and M.nextOccurrenceToken == "rearmed",
  "returning from an old admission modified the new request")
M.dispatch("cancel_world_occurrence", {
  leaseToken = "rearmed", requestId = "cancel-rearmed", includeCatalogs = false,
})

-- Explicit cancellation preserves native exits; a later entry cannot
-- accidentally consume a cancelled request or synthesize a receipt.
setRoomSet("F")
setOccurrence("shop:Charon", "cancel-before-entry")
DoUnlockRoomExits(CurrentRun, CurrentRun.CurrentRoom)
local shop
for _, door in pairs(MapState.OfferedExitDoors) do
  if door.ReadyToUse and door.Room.Name == "F_Shop01" then shop = door end
end
assert(shop)
M.dispatch("cancel_world_occurrence", {
  leaseToken = M.nextOccurrenceToken,
  requestId = "cancel-before-entry-action",
  includeCatalogs = false,
})
local receipt = M.lastConsumedNextOccurrenceToken
assert(AttemptUseDoor(shop).Name == "F_Shop01")
assert(M.nextOccurrenceTarget == nil and M.lastConsumedNextOccurrenceToken == receipt,
  "cancelled next occurrence request was rearmed or consumed on entry")

print("hades2_occurrence_commit_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-occurrence-commit-") as directory:
    script = Path(directory) / "occurrence_commit.lua"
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
    assert "hades2_occurrence_commit_ok" in result.stdout

print("hades2_occurrence_commit_ok")
