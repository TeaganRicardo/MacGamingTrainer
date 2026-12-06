"""A named occurrence reserves only the current physical native door owner."""

import ast
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))
from games.hades.lldb_worker import lua_literal
from games.hades.world import runtime_definitions
from lua_runtime_support import require_lua52

module = ast.parse((ROOT / "Modules/hades/tests/test_hades_world_workflows.py").read_text())
fixture = next(ast.literal_eval(node.value) for node in module.body
               if isinstance(node, ast.Assign) and any(
                   isinstance(target, ast.Name) and target.id == "harness" for target in node.targets))
fixture = fixture.split("\nlocal runtime = assert(loadfile(RUNTIME))()", 1)[0]
journey = r'''
local runtime = assert(loadfile(RUNTIME))()
runtime.worldDefinitions = DEFINITIONS
for _, retirement in ipairs({ "reassigned", "removed", "same-id" }) do
  runtime.disable_all()
  firstDoor.Room = clone(firstRoom)
  OfferedExitDoors = { [100] = firstDoor, [101] = secondDoor }
  runtime.apply_world_occurrence({ roomId = runtime.status().world.roomId,
    targetID = "npc:Sisyphus", requestId = "door-owner-" .. retirement })
  local chosen = ChooseNextRoomData(CurrentRun, {})
  assert(chosen == RoomSetData.Tartarus.A_Story01)
  local story = CreateRoom(chosen, { SkipChooseEncounter = true })
  AssignRoomToExitDoor(firstDoor, story)
  assert(ChooseNextRoomData(CurrentRun, {}) ~= chosen,
    "live story door failed to reserve its named occurrence")
  AssignRoomToExitDoor(firstDoor, story)
  assert(ChooseNextRoomData(CurrentRun, {}) ~= chosen,
    "refreshing the same live story door released its occurrence")

  if retirement == "reassigned" then
    AssignRoomToExitDoor(firstDoor, clone(firstRoom))
  elseif retirement == "removed" then
    OfferedExitDoors[100] = nil
  else
    local replacement = { Name = "ExitDoor", ObjectId = 100, ReadyToUse = true }
    AssignRoomToExitDoor(replacement, clone(firstRoom))
    assert(OfferedExitDoors[100] == replacement)
  end
  local nextChosen = ChooseNextRoomData(CurrentRun, {})
  assert(nextChosen == chosen, retirement .. " door kept an obsolete occurrence reservation")
  local nextStory = CreateRoom(nextChosen, { SkipChooseEncounter = true })
  AssignRoomToExitDoor(secondDoor, nextStory)
  assert(ChooseNextRoomData(CurrentRun, {}) ~= chosen,
    "new live story door failed to deduplicate the same request")
  assert(runtime.status().world.occurrence.target == "npc:Sisyphus")
  assert(AttemptUseDoor(secondDoor) == nextStory)
  assert(runtime.status().world.occurrence == nil,
    "native story admission did not consume its request")
  CurrentRun.CurrentRoom = originalRoom
  secondDoor.Room = secondRoom
end
print("hades_occurrence_door_ownership_ok")
'''
harness = (fixture + journey).replace("RUNTIME", lua_literal(str(ROOT / "Modules/hades/backend/runtime.lua")))
harness = harness.replace("DEFINITIONS", lua_literal(runtime_definitions()))
result = subprocess.run([require_lua52("Hades occurrence door ownership"), "-"],
                        input=harness, text=True, capture_output=True)
assert result.returncode == 0, result.stdout + result.stderr
assert "hades_occurrence_door_ownership_ok" in result.stdout
print("hades_occurrence_door_ownership_ok")
