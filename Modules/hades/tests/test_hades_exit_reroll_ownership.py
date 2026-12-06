"""Modify Exit cancellation preserves current native and forced reroll ownership."""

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
local nativeSelected = false
function IsMetaUpgradeSelected(name)
  return name == "RerollMetaUpgrade" and nativeSelected
end
local assignNative = AssignRoomToExitDoor
function AssignRoomToExitDoor(door, room)
  assignNative(door, room)
  if door.AllowReroll and not room.NoReroll and not room.Special
      and room.ChosenRewardType ~= "Shop" and IsMetaUpgradeSelected("RerollMetaUpgrade") then
    door.CanBeRerolled = true
  end
end
local runtime = assert(loadfile(RUNTIME))()
runtime.worldDefinitions = DEFINITIONS
for _, case in ipairs({
  { name = "force-off-before-cancel", force = false, expected = false },
  { name = "force-remains-on", force = true, expected = true },
  { name = "native-permission-already-present", nativeBefore = true, nativeAfter = true,
    force = false, expected = true },
  { name = "native-permission-acquired", nativeAfter = true, force = false, expected = true },
  { name = "disable-all", disableAll = true, expected = false },
}) do
  runtime.disable_all()
  nativeSelected = case.nativeBefore == true
  firstDoor.AllowReroll, firstDoor.CanBeRerolled = true, nil
  runtime.set_feature("forceRerolls", true)
  AssignRoomToExitDoor(firstDoor, firstRoom)
  assert(firstDoor.CanBeRerolled == true)
  local observed = runtime.status().world
  runtime.apply_world_exit({ roomId = observed.roomId, doorToken = observed.doors[1].doorToken,
    room = "current", reward = "AthenaUpgrade", requestId = case.name })
  local applied = runtime.status().world
  assert(applied.doors[1].activeLease ~= nil)
  nativeSelected = case.nativeAfter == true
  if case.disableAll then
    runtime.disable_all()
  else
    runtime.set_feature("forceRerolls", case.force)
    runtime.cancel_world_exit({ roomId = applied.roomId, doorToken = applied.doors[1].doorToken,
      leaseToken = applied.doors[1].activeLease.leaseToken, requestId = case.name .. "-cancel" })
  end
  assert((firstDoor.CanBeRerolled == true) == case.expected,
    case.name .. " restored obsolete reroll permission")
  assert(firstDoor.Room == firstRoom and firstRoom.ForceLootName == nil
      and firstRoom.ChosenRewardType == "RoomRewardMoneyDrop")
  assert(runtime.status().world.doors[1].activeLease == nil)
  runtime.disable_all()
  assert((firstDoor.CanBeRerolled == true) == nativeSelected,
    case.name .. " lost the current reroll permission owner")
end
print("hades_exit_reroll_ownership_ok")
'''
harness = (fixture + journey).replace("RUNTIME", lua_literal(str(ROOT / "Modules/hades/backend/runtime.lua")))
harness = harness.replace("DEFINITIONS", lua_literal(runtime_definitions()))
result = subprocess.run([require_lua52("Hades exit reroll ownership"), "-"],
                        input=harness, text=True, capture_output=True)
assert result.returncode == 0, result.stdout + result.stderr
assert "hades_exit_reroll_ownership_ok" in result.stdout
print("hades_exit_reroll_ownership_ok")
