"""Test scoped Hades I damage hitboxes and cast lifetimes in native Lua 5.2."""

import subprocess

from hades_native_lua_fixture import LUA, NATIVE, resident_asset

JOURNEY = r'''
local run, hero = CurrentRun, CurrentRun.Hero
MapState = {}
run.CurrentRoom = {}
hero.TraitDictionary = {}
hero.Weapons = { SpearWeapon = true, RangedWeapon = true }
local function near(actual, expected)
  assert(math.abs(actual - expected) < 0.00001, tostring(actual) .. " ~= " .. tostring(expected))
end
local function copy(t)
  local result = {}
  for k, v in pairs(t) do result[k] = v end
  return result
end
local library = {
  SpearWeaponSpin = { DamageRadius = 210, Range = 1 },
  SpearWeaponSpin2 = { DamageRadius = 350 },
  SpearWeaponSpin3 = { DamageRadius = 500 },
  SpearWeapon = { DamageRadius = 0, Range = 430 },
  ShieldWeapon = { DamageRadius = 160, ProjectileDefenseRadius = 180 },
  ShieldWeaponDash = { DamageRadius = 190 },
  ShieldThrow = { DamageRadius = 350 },
  ChaosShieldThrow = { DamageRadius = 350 },
  ShieldThrowDash = { DamageRadius = 350 },
  SwordParry = { DamageRadius = 380 },
  GunGrenadeToss = { DamageRadius = 400, Range = 600 },
  GunGrenadeSelfDamage = { DamageRadius = 300 },
  GunBombWeapon = { DamageRadius = 490 },
  GunBombImmolation = { DamageRadius = 225 },
  FistWeaponLandAreaAttack = { DamageRadius = 380 },
  FistWeaponSpecial = { Range = 175, Fuse = 0.25 },
  RangedWeapon = { Range = 1100, DamageRadius = 0 },
  AresProjectile = { DamageRadius = 150, TotalFuse = 4, Fuse = 0.2 },
  DionysusLobProjectile = { DamageRadius = 400, Range = 600 },
  DionysusField = { DamageRadius = 400, TotalFuse = 5, Fuse = 0.25 },
  DemeterProjectile = { Range = 1100, TotalFuse = 5, Fuse = 0.2 },
}
local props = {}
for name, p in pairs(library) do props[name] = copy(p) end
local function scaled(name, k, v)
  props[name][k] = props[name][k] * v
end
function ApplyUnitPropertyChanges(unit, changes)
  assert(unit == hero)
  for _, c in ipairs(changes) do
    assert(c.ExcludeLinked and c.ChangeType == "Multiply")
    assert(c.ProjectileProperty == "DamageRadius" or c.ProjectileProperty == "TotalFuse")
    local expectedWeapon = c.ProjectileProperty == "TotalFuse" and "RangedWeapon" or c.ProjectileName
    assert(expectedWeapon == c.WeaponName)
    scaled(c.ProjectileName, c.ProjectileProperty, c.ChangeValue)
  end
end
function EquipPlayerWeapon(name)
  for k in pairs(hero.Weapons) do
    if k ~= "RangedWeapon" then hero.Weapons[k] = nil end
  end
  hero.Weapons[name] = true
  return name, nil, 7
end
function SetupHeroObject() end
local function setCast(trait)
  for _, id in ipairs({"AresRangedTrait", "ShieldLoadAmmo_AresRangedTrait", "DionysusRangedTrait",
    "ShieldLoadAmmo_DionysusRangedTrait", "DemeterRangedTrait", "ShieldLoadAmmo_DemeterRangedTrait"}) do
    hero.TraitDictionary[id] = nil
  end
  hero.TraitDictionary[trait] = true
end
function AddTraitToHero(args)
  setCast(args.Name)
  -- A native boon lengthens Crystal Beam before Trainer re-applies its factor.
  if args.Name == "DemeterRangedTrait" then props.DemeterProjectile.TotalFuse = 7 end
end
function RemoveTraitData(target, trait)
  if target == hero then target.TraitDictionary[trait.Name] = nil end
  return "removed"
end

local runtime = assert(loadfile(arg[1]))()
local status = runtime.configure({ attackHitboxMultiplier = 2, specialHitboxMultiplier = 1.5, castDurationMultiplier = 2 })
assert(status.activeFeatures.attackHitboxMultiplier and status.dormantFeatures.specialHitboxMultiplier)
assert(status.activeFeatures.attackHitboxMultiplierLocked and status.dormantFeatures.specialHitboxMultiplierLocked)
assert(not status.activeFeatures.specialHitboxMultiplierLocked)
runtime.set_feature("attackHitboxMultiplierLocked", false)
near(props.SpearWeaponSpin.DamageRadius, 210)
assert(runtime.set_feature("attackHitboxMultiplierLocked", true).activeFeatures.attackHitboxMultiplierLocked)
assert(status.dormantFeatures.castDurationMultiplier)
near(props.SpearWeaponSpin.DamageRadius, 420)
near(props.SpearWeaponSpin2.DamageRadius, 700)
near(props.SpearWeaponSpin3.DamageRadius, 1000)
near(props.SpearWeapon.Range, 430)
local first, empty, last = EquipPlayerWeapon("ShieldWeapon")
assert(first == "ShieldWeapon" and empty == nil and last == 7)
near(props.SpearWeaponSpin.DamageRadius, 210)
near(props.ShieldWeapon.DamageRadius, 320)
near(props.ShieldWeaponDash.DamageRadius, 380)
near(props.ShieldWeapon.ProjectileDefenseRadius, 180)
near(props.ShieldThrow.DamageRadius, 350)
hero.TraitDictionary.ShieldThrowExplode = true
runtime.set_feature("specialHitboxMultiplier", 1.5)
near(props.ShieldThrow.DamageRadius, 525)
near(props.ChaosShieldThrow.DamageRadius, 525)
near(props.ShieldThrowDash.DamageRadius, 525)
assert(RemoveTraitData(hero, { Name = "ShieldThrowExplode" }) == "removed")
near(props.ShieldThrow.DamageRadius, 350)
assert(runtime.status().dormantFeatures.specialHitboxMultiplier)

EquipPlayerWeapon("SwordWeapon")
assert(runtime.status().dormantFeatures.attackHitboxMultiplier)
-- Native Nova Hammer remains part of the baseline.
scaled("SwordParry", "DamageRadius", 1.2)
near(props.SwordParry.DamageRadius, 684)
EquipPlayerWeapon("GunWeapon")
near(props.SwordParry.DamageRadius, 456)
near(props.GunGrenadeToss.DamageRadius, 600)
near(props.GunGrenadeSelfDamage.DamageRadius, 300)
near(props.GunGrenadeToss.Range, 600)
hero.TraitDictionary.GunLoadedGrenadeTrait = true
runtime.set_feature("specialHitboxMultiplier", 1.5)
near(props.GunGrenadeToss.DamageRadius, 400)
near(props.GunBombWeapon.DamageRadius, 735)
near(props.GunBombImmolation.DamageRadius, 337.5)
EquipPlayerWeapon("FistWeapon")
near(props.GunBombWeapon.DamageRadius, 490)
assert(runtime.status().dormantFeatures.specialHitboxMultiplier)
hero.TraitDictionary.FistSpecialLandTrait = true
runtime.set_feature("specialHitboxMultiplier", 1.5)
near(props.FistWeaponLandAreaAttack.DamageRadius, 570)
near(props.FistWeaponSpecial.Range, 175)

AddTraitToHero({ Name = "AresRangedTrait" })
near(props.AresProjectile.TotalFuse, 8)
near(props.AresProjectile.Fuse, 0.2)
near(props.AresProjectile.DamageRadius, 150)
AddTraitToHero({ Name = "ShieldLoadAmmo_DionysusRangedTrait" })
near(props.AresProjectile.TotalFuse, 4)
near(props.DionysusField.TotalFuse, 10)
near(props.DionysusField.Fuse, 0.25)
near(props.DionysusLobProjectile.Range, 600)
AddTraitToHero({ Name = "DemeterRangedTrait" })
near(props.DionysusField.TotalFuse, 5)
near(props.DemeterProjectile.TotalFuse, 14)
local beforeMap = hero.ObjectId
SetupHeroObject()
near(props.DemeterProjectile.TotalFuse, 14)
MapState = {}
props.DemeterProjectile.TotalFuse = 6
props.FistWeaponLandAreaAttack.DamageRadius = 440
assert(not runtime.status().activeFeatures.castDurationMultiplier)
SetupHeroObject()
assert(hero.ObjectId == beforeMap)
near(props.DemeterProjectile.TotalFuse, 12)
near(props.FistWeaponLandAreaAttack.DamageRadius, 660)
runtime.disable_all()
near(props.DemeterProjectile.TotalFuse, 6)
near(props.FistWeaponLandAreaAttack.DamageRadius, 440)
AddTraitToHero({ Name = "ShieldLoadAmmo_DemeterRangedTrait" })
assert(runtime.set_feature("castDurationMultiplier", 2).dormantFeatures.castDurationMultiplier)
near(props.DemeterProjectile.TotalFuse, 6)
'''

subprocess.run([LUA, "-", resident_asset()], input=NATIVE + JOURNEY, text=True, check=True)
print("hades_scoped_projectile_hitboxes_and_cast_duration_ok")
