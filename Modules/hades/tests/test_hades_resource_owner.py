"""Permanent resources follow the loaded save, not the Hero (#1174).

``GameState.Resources`` belongs to the save. RunManager.lua ``CreateNewHero``
leaves the new Hero's ObjectId unset until the first room's ``SetupHeroObject``,
so no Hero is bound between ``StartNewRun`` and that room, or during map loads.
A run or a death-area room proves that GameState is a loaded save.
"""

import ast
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tests'))
from hades_native_lua_fixture import resident_revision_source  # noqa: E402
from lua_runtime_support import require_lua52  # noqa: E402

# Reuse the native-shaped engine fixture without importing/executing its tests.
module = ast.parse((ROOT / 'Modules/hades/tests/test_hades_runtime.py').read_text())
fixture = next(ast.literal_eval(node.value) for node in module.body
               if isinstance(node, ast.Assign) and any(
                   isinstance(target, ast.Name) and target.id == 'harness' for target in node.targets))
fixture = fixture.split('\nlocal runtime = assert(load(SOURCE))()', 1)[0]

journey = r'''
function AddResource(name, amount, source)
  GameState.Resources[name] = (GameState.Resources[name] or 0) + amount
  UpdateResourceUI(name, GameState.Resources[name])
end
function SpendResource(name, amount, source)
  GameState.Resources[name] = (GameState.Resources[name] or 0) - amount
  UpdateResourceUI(name, GameState.Resources[name])
end
local runtime = assert(load(SOURCE))()

-- StartNewRun has replaced the run, but the first room has not bound its Hero.
CurrentDeathAreaRoom = nil
CurrentRun.Hero.ObjectId = nil
local state = runtime.status()
assert(state.heroReady == false and state.resourcesReady == true,
  "a loaded save without a bound Hero did not expose its resources")
assert(state.resources.Gems == 9, "resource values were not observed without a Hero")

runtime.set_resource("Gems", 40)
assert(GameState.Resources.Gems == 40 and updates.Gems == 40, "a Hero-less resource edit was not applied")
runtime.lock_resource("Gems", true)
assert(runtime.status().resourceLocks.Gems == 40, "a Hero-less resource lock was not observed")
SpendResource("Gems", 5, "Shop")
assert(GameState.Resources.Gems == 40, "a Hero-less resource lock did not hold")
runtime.set_resource("Gems", 55)
assert(runtime.status().resourceLocks.Gems == 55, "an edit while locked did not move the lock")
runtime.lock_resource("Gems", false)
SpendResource("Gems", 5, "Shop")
assert(GameState.Resources.Gems == 50, "an unlocked resource stayed locked")

runtime.configure({ resourceMultiplierEnabled = true, invincibility = true })
state = runtime.status()
assert(state.activeFeatures.resourceMultiplierEnabled == true
    and state.dormantFeatures.resourceMultiplierEnabled == false,
  "the resource multiplier waited for a Hero")
assert(state.activeFeatures.invincibility == false and state.dormantFeatures.invincibility == true,
  "a Hero-owned toggle was reported active without a Hero")
AddResource("Gems", 3, "NativeReward")
assert(GameState.Resources.Gems == 56, "the resource multiplier did not act without a Hero")

-- Durable resource locks replay through GameState even when no Hero is bound.
runtime.set_resource("Gems", 18)
runtime.configure_locks(nil, nil, nil, { Gems = 18 })
runtime.set_resource("Gems", 40)
assert(GameState.Resources.Gems == 40 and runtime.status().resourceLocks.Gems == 40,
  "editing a locked resource did not update its durable target")
runtime.configure_locks(nil, nil, nil, { Gems = 18 })
assert(GameState.Resources.Gems == 18 and runtime.status().resourceLocks.Gems == 18,
  "no-Hero lock replay restored the lock target but not the save balance")
runtime.configure_locks(nil, nil, nil, {})
runtime.set_resource("Gems", 56)

-- Money and Hero values keep their Hero owner.
expectError("hades.error.heroNotReady", function() runtime.lock_resource("Money", true) end)
expectError("hades.error.heroNotReady", function() runtime.set_value("money", 10) end)
expectError("hades.error.invalidValue", function() runtime.set_resource("Money", 10) end)

-- A death-area room alone proves a loaded save, even with no CurrentRun or Hero.
local loadedRun = CurrentRun
local originalOwner = runtime.status().resourceOwnerToken
CurrentRun = nil
CurrentDeathAreaRoom = { Name = "DeathArea" }
state = runtime.status()
assert(originalOwner ~= nil and state.resourceOwnerToken == originalOwner,
  "the same loaded save lost permanent owner identity when the run retired")
local originalSave = GameState
GameState = { Resources = { Gems = 56, MetaPoints = 5 } }
assert(runtime.status().resourceOwnerToken ~= originalOwner, "replacement save reused its owner identity")
GameState = originalSave
assert(runtime.status().resourceOwnerToken == originalOwner)
assert(state.heroReady == false and state.resourcesReady == true,
  "the House did not expose the loaded save's resources without a Hero")
assert(state.activeFeatures.resourceMultiplierEnabled == true
    and state.dormantFeatures.resourceMultiplierEnabled == false,
  "the resource multiplier waited for a Hero in the House")
runtime.set_resource("MetaPoints", 99)
assert(GameState.Resources.MetaPoints == 99, "a House resource edit without a run was refused")
runtime.lock_resource("MetaPoints", true)
assert(runtime.status().resourceLocks.MetaPoints == 99, "a House resource lock without a Hero was refused")
SpendResource("MetaPoints", 10, "HouseShop")
assert(GameState.Resources.MetaPoints == 99, "a House resource lock did not hold without a Hero")
runtime.set_resource("MetaPoints", 110)
runtime.configure_locks(nil, nil, nil, { MetaPoints = 99 })
assert(GameState.Resources.MetaPoints == 99 and runtime.status().resourceLocks.MetaPoints == 99,
  "House lock replay did not restore the permanent resource balance")
runtime.configure_locks(nil, nil, nil, {})
AddResource("MetaPoints", 3, "HouseReward")
assert(GameState.Resources.MetaPoints == 105, "the House resource multiplier did not act without a Hero")

-- No save is loaded: resource tables can exist, but nothing owns them.
CurrentDeathAreaRoom = nil
state = runtime.status()
assert(state.resourcesReady == false, "resources were reported editable with no save loaded")
assert(state.activeFeatures.resourceMultiplierEnabled == false
    and state.dormantFeatures.resourceMultiplierEnabled == true,
  "the resource multiplier was reported active with no save loaded")
expectError("hades.error.resourcesNotReady", function() runtime.set_resource("Gems", 1) end)
expectError("hades.error.resourcesNotReady", function() runtime.lock_resource("Gems", true) end)
assert(GameState.Resources.Gems == 56 and runtime.status().resourceLocks.Gems == nil,
  "a refused resource command changed the save")

-- Durable intent can be restored before a save is loaded, but it must remain
-- dormant until the resource owner exists. Vanilla resource calls stay vanilla.
runtime.configure_locks(nil, nil, nil, { Gems = 18 })
assert(GameState.Resources.Gems == 56, "a no-save lock replay changed the profile resource table")
AddResource("Gems", 2, "NoSave")
assert(GameState.Resources.Gems == 58, "the resource multiplier acted without a loaded save")
SpendResource("Gems", 1, "NoSave")
assert(GameState.Resources.Gems == 57, "the resource lock intercepted spending without a loaded save")
runtime.configure_locks(nil, nil, nil, {})

CurrentRun = loadedRun

print("hades_resource_owner_ok")
'''

source, _ = resident_revision_source()
result = subprocess.run([require_lua52('Hades resource owner'), '-'],
                        input='local SOURCE=' + json.dumps(source) + '\n' + fixture + journey,
                        capture_output=True, text=True)
assert result.returncode == 0, result.stdout + '\n' + result.stderr
assert result.stdout.strip().endswith('hades_resource_owner_ok'), result.stdout
print(result.stdout.strip())
