"""Hero-owned controls follow the playable Hero through death, the House and a new run.

The supported build keeps ``CurrentRun.Hero.IsDead`` true for the whole House
stay (DeathLoop.lua HandleDeath, RoomManager.lua DeathArea load), so the
marker alone cannot decide whether the Hero is playable.
"""

import ast
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tests'))
sys.path.insert(0, str(ROOT / 'Backend'))
from core.resident_source import resident_source  # noqa: E402
from lua_runtime_support import require_lua52  # noqa: E402

# Reuse the native-shaped engine fixture without importing/executing its tests.
module = ast.parse((ROOT / 'Modules/hades/tests/test_hades_runtime.py').read_text())
fixture = next(ast.literal_eval(node.value) for node in module.body
               if isinstance(node, ast.Assign) and any(
                   isinstance(target, ast.Name) and target.id == 'harness' for target in node.targets))
fixture = fixture.split('\nlocal runtime = assert(load(SOURCE))()', 1)[0]

journey = r'''
local trainerFlag = "MacGamingTrainer.Hades"
local refills = {}
function RunWeaponMethod(args)
  assert(args.Method == "RefillAmmo")
  refills[#refills + 1] = tostring(args.Id) .. ":" .. args.Weapon
end
function UpdateAmmoUI(args) updates.castAmmo = args and args.Ammo end
function AddIncomingDamageModifier(unit, modifier) table.insert(unit.IncomingDamageModifiers, modifier) end
function AddResource(name, amount) GameState.Resources[name] = (GameState.Resources[name] or 0) + amount end
local nextObjectId = 40000
local function baseProperties() return { Speed = 540, ClipSize = 2, ChargeTime = 2, Duration = 0.4 } end
-- RoomManager.lua SetupHeroObject: bind this map's _PlayerUnit, then clear
-- per-room protection. It never clears IsDead.
function SetupHeroObject(run)
  nextObjectId = nextObjectId + 1
  run.Hero.ObjectId = nextObjectId
  run.Hero.InvulnerableFlags = {}
  run.InvulnerableFlags = {}
  run.Hero.properties = baseProperties()
end
-- DeathLoop.lua DeathAreaRoomTransition: publish the House room, then bind
-- the playable unit in the same call.
local function deathAreaRoomTransition(name)
  CurrentDeathAreaRoom = { Name = name }
  SetupHeroObject(CurrentRun)
end

local runtime = assert(load(SOURCE))()
local heroOwned = {
  "invincibility", "fullHealth", "infiniteAmmo", "damageMultiplier", "incomingDamageMultiplier",
  "moveSpeedMultiplier", "attackSpeedMultiplier", "dashBonus",
}
local function assertActive(label, unit, names)
  local state = runtime.status()
  for _, name in ipairs(names) do
    assert(state.activeFeatures[name] == true, label .. ": " .. name .. " is not active")
    assert(state.dormantFeatures[name] == false, label .. ": " .. name .. " is waiting")
  end
  assert(unit.InvulnerableFlags[trainerFlag] == true, label .. ": invincibility not mounted")
  near(unit.properties.Speed, 540 * 1.5)
  near(unit.properties.ChargeTime, 1)
  assert(unit.properties.ClipSize == 4, label .. ": dash bonus not mounted")
  return state
end
local function assertWaiting(label)
  local state = runtime.status()
  for _, name in ipairs(heroOwned) do
    assert(state.activeFeatures[name] == false, label .. ": " .. name .. " reported active")
    assert(state.dormantFeatures[name] == true, label .. ": " .. name .. " is not waiting")
  end
  return state
end
local function castRefills(unit)
  refills = {}
  UpdateAmmoUI({ Ammo = 0 })
  return #refills == 1 and refills[1] == tostring(unit.ObjectId) .. ":RangedWeapon"
end

-- In a run: every Hero-owned control is mounted and observed.
local unit = CurrentRun.Hero
unit.Weapons.RangedWeapon = true
unit.IncomingDamageModifiers = {}
CurrentRun.CurrentRoom = { Name = "A_Combat01" }
SetupHeroObject(CurrentRun)
runtime.configure({
  invincibility = true, fullHealth = true, infiniteAmmo = true, damageMultiplier = 2,
  incomingDamageMultiplier = 0.5, moveSpeedMultiplier = 1.5, attackSpeedMultiplier = 2, dashBonus = 2,
  resourceMultiplierEnabled = true,
})
local runState = assertActive("run", unit, heroOwned)
assert(runState.scene == "run" and castRefills(unit), "run Cast was not refilled")

-- DeathLoop.lua HandleDeath, still on the run map: the dying Hero is not a
-- playable owner, even while a House room is already published.
unit.HandlingDeath = true
unit.IsDead = true
assert(assertWaiting("dying").scene == "loading")
assert(not castRefills(unit) and #refills == 0, "a dying Hero's Cast was refilled")
Damage(unit, { DamageAmount = 1000 })
assert(unit.Health == 0, "Full Health held a dying Hero above zero")
CurrentDeathAreaRoom = { Name = "DeathArea" }
assertWaiting("dying with a House room")
CurrentDeathAreaRoom = nil
unit.HandlingDeath = false
unit.Health = unit.MaxHealth
assert(assertWaiting("dead before the House loads").scene == "loading")

-- The House: the same run Hero is re-attached and keeps IsDead.
deathAreaRoomTransition("DeathArea")
assert(unit.IsDead == true and CurrentRun.Hero == unit)
local houseState = assertActive("house", unit, heroOwned)
assert(houseState.scene == "house" and houseState.status == "ready")
assert(houseState.heroId ~= runState.heroId, "House kept the run's Hero object identity")
assertActive("house", unit, { "resourceMultiplierEnabled" })
local gems = GameState.Resources.Gems
AddResource("Gems", 3, "NativeReward")
assert(GameState.Resources.Gems == gems + 6, "House resource gain was not multiplied")
assert(castRefills(unit), "House Cast was not refilled")

-- The Courtyard: a new map binds a new unit; combat controls follow it.
unit.Health = 30
deathAreaRoomTransition("RoomPreRun")
assert(unit.Health == unit.MaxHealth, "Full Health was not reapplied in the Courtyard")
local courtyardState = assertActive("courtyard", unit, heroOwned)
assert(courtyardState.scene == "courtyard" and courtyardState.heroId ~= houseState.heroId)
assert(castRefills(unit), "Courtyard Cast was not refilled")
Damage(unit, { DamageAmount = 40 })
assert(unit.Health == unit.MaxHealth, "Full Health let Courtyard damage through")
runtime.set_feature("fullHealth", false)
unit.Health = 60
runtime.lock_vital("health", true)
unit.Health = 90
deathAreaRoomTransition("DeathArea")
assert(unit.Health == 60, "the Health lock was not reapplied in the House")
runtime.lock_vital("health", false)
runtime.set_feature("fullHealth", true)
local houseSpeed = unit.properties.Speed

-- DeathLoop.lua StartOver clears the House room before RunManager.lua
-- StartNewRun; CreateNewHero leaves ObjectId unset until the first room.
local houseHero = unit
CurrentDeathAreaRoom = nil
CurrentRun = {
  Hero = { Traits = {}, Weapons = { SwordWeapon = true, RangedWeapon = true }, Health = 50, MaxHealth = 50,
    InvulnerableFlags = {}, OutgoingDamageModifiers = {}, IncomingDamageModifiers = {},
    SuperMeter = 0, SuperMeterLimit = 100, properties = baseProperties() },
  Money = 0, NumRerolls = 0, InvulnerableFlags = {},
}
local between = assertWaiting("between House and run")
assert(between.heroReady == false and between.status == "waiting" and between.scene == "loading")
assert(not castRefills(houseHero) and #refills == 0, "the House Hero was refilled after StartOver")
CurrentRun.CurrentRoom = { Name = "RoomOpening" }
SetupHeroObject(CurrentRun)
local newHero = CurrentRun.Hero
assert(newHero.IsDead == nil)
local newState = assertActive("new run", newHero, heroOwned)
assert(newState.scene == "run" and newState.heroId ~= courtyardState.heroId)
assert(castRefills(newHero), "the new run's Cast was not refilled")
assert(houseHero.properties.Speed == houseSpeed, "the new run's mount changed the House Hero")

print("hades_house_hero_ownership_ok")
'''

source = resident_source((ROOT / 'Modules/hades/backend/runtime.lua').read_text())
result = subprocess.run([require_lua52('Hades House Hero ownership'), '-'],
                        input='local SOURCE=' + json.dumps(source) + '\n' + fixture + journey,
                        capture_output=True, text=True)
assert result.returncode == 0, result.stdout + '\n' + result.stderr
assert result.stdout.strip().endswith('hades_house_hero_ownership_ok'), result.stdout
print(result.stdout.strip())
