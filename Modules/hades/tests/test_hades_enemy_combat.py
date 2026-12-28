"""Offline Hades I replay of Hero critical bonus and enemy tuning ownership."""

import subprocess

from hades_native_lua_fixture import LUA, NATIVE, resident_asset

JOURNEY = r'''
local function near(actual, expected)
  assert(math.abs(actual - expected) < 0.00001, tostring(actual) .. " ~= " .. tostring(expected))
end
local function bad(feature, value)
  local ok, message = pcall(MacGamingTrainerHades.set_feature, feature, value)
  assert(not ok and message:find("invalidValue", 1, true))
end
local run, hero = CurrentRun, CurrentRun.Hero
MapState, ActiveEnemies = {}, {}
run.CurrentRoom = {}
hero.crit, hero.Weapons = 0.05, {}
HeroData = { DefaultHero = { HeroAlliedUnits = { DusaSummon = true } } }
function ApplyUnitPropertyChanges(unit, changes)
  for _, change in ipairs(changes) do
    if change.UnitProperty == "CritAddition" then
      assert(unit == hero and change.ChangeType == "Add")
      unit.crit = unit.crit + change.ChangeValue
    else
      assert(unit ~= hero and change.UnitProperty == "ProjectileSpeedMultiplier" and change.ChangeType == "Multiply")
      unit.speed = unit.speed * change.ChangeValue
    end
  end
end
function SetupHeroObject()
  -- Rebind the same native object; no base property replacement.
end
function SetupEnemyObject(enemy, runArg, nativeMarker)
  assert(runArg == run and nativeMarker == "untouched")
  enemy.healthSeenBeforeSetup, enemy.speedSeenBeforeSetup = enemy.MaxHealth, enemy.speed
  enemy.MaxHealth, enemy.Health, enemy.speed = enemy.spawnMax, enemy.spawnMax / 4, enemy.spawnSpeed
  ActiveEnemies[enemy.ObjectId] = enemy
  return "spawned", nil, 29
end
local function enemy(id, name, max, speed)
  local unit = { ObjectId = id, Name = name, RequiredKill = true, MaxHealth = max, Health = max / 2,
    speed = speed, HealthBuffer = 15, HitShields = 2, spawnMax = max, spawnSpeed = speed }
  ActiveEnemies[id] = unit
  return unit
end
local regular = enemy(41, "Regular", 160, 0.75)
local dusa = enemy(42, "DusaSummon", 120, 2)
local clone = enemy(43, "Clone", 1, 0.5)
clone.IsClone = true
local hazard = enemy(44, "Hazard", 100, 3)
hazard.RequiredKill = false
local protected = enemy(45, "Protected", 20, 1)
protected.SkipModifiers = true
local runtime = assert(loadfile(arg[1]))()
local status = runtime.configure({ criticalBonus = 12.5, enemyProjectileSpeedMultiplier = 0.5, enemyHealthMultiplier = 2 })
assert(status.activeFeatures.criticalBonus and status.activeFeatures.enemyProjectileSpeedMultiplier and status.activeFeatures.enemyHealthMultiplier)
near(hero.crit, 0.175)
near(regular.speed, 0.375)
near(regular.MaxHealth, 320)
near(regular.Health, 160)
local released = runtime.set_feature("enemyHealthMultiplierLocked", false)
near(regular.MaxHealth, 160)
near(regular.Health, 80)
assert(released.features.enemyHealthMultiplier == 2 and not released.activeFeatures.enemyHealthMultiplierLocked)
assert(runtime.set_feature("enemyHealthMultiplierLocked", true).activeFeatures.enemyHealthMultiplierLocked)
near(regular.MaxHealth, 320)
assert(regular.HealthBuffer == 15 and regular.HitShields == 2)
for _, excluded in ipairs({dusa, clone, hazard, protected}) do
  near(excluded.MaxHealth, excluded.spawnMax)
  near(excluded.speed, excluded.spawnSpeed)
end
SetupHeroObject()
near(hero.crit, 0.175)
local nativeHeroCritGain = 0.05
ApplyUnitPropertyChanges(hero, {{ UnitProperty = "CritAddition", ChangeType = "Add", ChangeValue = nativeHeroCritGain }})
near(hero.crit, 0.225)

-- Native damage and a projectile-speed boon happen while our settings are active.
regular.Health = 80
ApplyUnitPropertyChanges(regular, {{ UnitProperty = "ProjectileSpeedMultiplier", ChangeType = "Multiply", ChangeValue = 0.8 }})
runtime.set_feature("enemyHealthMultiplier", 0.5)
near(regular.Health, 20)
near(regular.MaxHealth, 80)
runtime.set_feature("enemyProjectileSpeedMultiplier", 2)
near(regular.speed, 1.2)

-- New native setup and same-object repeat setup both compose once.
local spawned = { Name = "Miniboss", ObjectId = 46, IsBoss = true, spawnMax = 200, spawnSpeed = 1.5 }
local first, empty, last = SetupEnemyObject(spawned, run, "untouched")
assert(first == "spawned" and empty == nil and last == 29)
near(spawned.MaxHealth, 100)
near(spawned.Health, 25)
near(spawned.speed, 3)
SetupEnemyObject(spawned, run, "untouched")
near(spawned.healthSeenBeforeSetup, 200)
near(spawned.speedSeenBeforeSetup, 1.5)
near(spawned.MaxHealth, 100)
near(spawned.speed, 3)

-- Make the engine replace native health without disturbing our separate speed ratio.
spawned.MaxHealth, spawned.Health = 120, 60
runtime.set_feature("enemyHealthMultiplier", 2)
near(spawned.Health, 120)
near(spawned.MaxHealth, 240)
near(spawned.speed, 3)
runtime.disable_all()
near(hero.crit, 0.10)
near(regular.speed, 0.6)
near(regular.Health, 40)
near(regular.MaxHealth, 160)
near(spawned.Health, 60)
near(spawned.MaxHealth, 120)
near(spawned.speed, 1.5)

-- The engine is allowed to reuse both the Lua table and numeric ID in a fresh map.
runtime.configure({criticalBonus = 10, enemyProjectileSpeedMultiplier = 0.5, enemyHealthMultiplier = 2})
local reusedId, reusedHeroId = regular.ObjectId, hero.ObjectId
MapState = {}
regular.Health, regular.MaxHealth, regular.speed = 40, 100, 1.25
hero.crit = 0.30
assert(not runtime.status().activeFeatures.criticalBonus)
SetupHeroObject()
SetupEnemyObject(regular, run, "untouched")
assert(regular.ObjectId == reusedId and hero.ObjectId == reusedHeroId)
near(regular.healthSeenBeforeSetup, 100)
near(regular.speedSeenBeforeSetup, 1.25)
near(regular.MaxHealth, 320)
near(regular.speed, 0.375)
near(hero.crit, 0.40)
runtime.disable_all()
near(regular.MaxHealth, 160)
near(regular.speed, 0.75)
near(hero.crit, 0.30)

CurrentDeathAreaRoom = {}
local p = runtime.configure({enemyProjectileSpeedMultiplier = 0.5, enemyHealthMultiplier = 2})
assert(p.dormantFeatures.enemyProjectileSpeedMultiplier and p.dormantFeatures.enemyHealthMultiplier)
near(regular.MaxHealth, 160)
near(regular.speed, 0.75)
bad("criticalBonus", -1)
bad("criticalBonus", 101)
bad("enemyProjectileSpeedMultiplier", 0)
bad("enemyHealthMultiplier", false)
'''

subprocess.run([LUA, "-", resident_asset()], input=NATIVE + JOURNEY, text=True, check=True)
print("hades_enemy_combat_ownership_ok")
