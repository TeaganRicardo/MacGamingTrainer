"""Test scoped Hades I damage hitboxes, cast lifetimes and charge times in native Lua 5.2."""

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
  DemeterProjectile = { Range = 1100, DamageRadius = 0, TotalFuse = 5, Fuse = 0.2 },
  PoseidonProjectile = { DamageRadius = 500 },
  AthenaDeflectingProjectile = { DamageRadius = 250 },
  AthenaDeflectingBeowulfProjectile = { DamageRadius = 300 },
  AphroditeProjectile = { Range = 400, DamageRadius = 0 },
  AphroditeBeowulfProjectile = { DamageRadius = 400 },
  ArtemisProjectile = { Range = 1100, DamageRadius = 0 },
  ZeusShieldLoadAmmoStrike = { DamageRadius = 200 },
}
-- Weapon charge times are separate from projectile values of the same name.
local charge = { BowWeapon = 0.6, BowWeaponDash = 0.4, BowSplitShot = 0.6, ShieldWeaponRush = 0.8,
  ShieldThrow = 0.5, ShieldThrowDash = 0.5, SpearWeaponSpin = 0.26, SpearWeaponThrow = 0.3, FistWeaponSpecial = 0.4 }
local nativeCharge = copy(charge)
local function charged(factors)
  for name, native in pairs(nativeCharge) do near(charge[name], native / (factors[name] or 1)) end
end
local props = {}
for name, p in pairs(library) do props[name] = copy(p) end
local function scaled(name, k, v)
  props[name][k] = props[name][k] * v
end
function ApplyUnitPropertyChanges(unit, changes)
  assert(unit == hero)
  for _, c in ipairs(changes) do
    assert(c.ExcludeLinked and c.ChangeType == "Multiply")
    if c.WeaponProperty then
      assert(c.WeaponProperty == "ChargeTime" and not c.ProjectileName and not c.ProjectileProperty)
      charge[c.WeaponName] = charge[c.WeaponName] * c.ChangeValue
    else
      assert(c.ProjectileProperty == "DamageRadius" or c.ProjectileProperty == "TotalFuse")
      assert(c.WeaponName == c.ProjectileName or c.WeaponName == "RangedWeapon")
      scaled(c.ProjectileName, c.ProjectileProperty, c.ChangeValue)
    end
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
local chargeWait
function NotifyOnWeaponCharge(args) chargeWait = args.Timeout end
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
runtime.disable_all()

-- Cast Area follows the equipped Cast and leaves its range and lifetime alone.
props.RangedWeapon.DamageRadius, props.ArtemisProjectile.DamageRadius = 300, 330
local function cast(traits, ...)
  hero.TraitDictionary = {}
  for _, trait in ipairs(traits) do hero.TraitDictionary[trait] = true end
  local native, expected = {}, {}
  for name, p in pairs(props) do native[name] = copy(p) end
  for _, name in ipairs({ ... }) do expected[name] = true end
  local status = runtime.set_feature("castHitboxMultiplier", 2)
  assert(status.activeFeatures.castHitboxMultiplier == (next(expected) ~= nil), traits[1])
  assert(status.dormantFeatures.castHitboxMultiplier == (next(expected) == nil), traits[1])
  for name, p in pairs(native) do
    for property, value in pairs(p) do
      near(props[name][property], property == "DamageRadius" and expected[name] and value * 2 or value)
    end
  end
  runtime.set_feature("castHitboxMultiplierLocked", false)
  for name, p in pairs(native) do near(props[name].DamageRadius or 0, p.DamageRadius or 0) end
end
cast({ "AresRangedTrait" }, "AresProjectile")
cast({ "DionysusRangedTrait" }, "DionysusLobProjectile", "DionysusField")
cast({ "PoseidonRangedTrait" }, "PoseidonProjectile")
cast({ "AthenaRangedTrait" }, "AthenaDeflectingProjectile")
cast({ "ShieldLoadAmmoTrait" }, "RangedWeapon")
cast({ "ShieldLoadAmmoTrait", "ShieldLoadAmmo_AthenaRangedTrait" }, "RangedWeapon", "AthenaDeflectingBeowulfProjectile")
cast({ "ShieldLoadAmmoTrait", "ShieldLoadAmmo_AphroditeRangedTrait" }, "RangedWeapon", "AphroditeBeowulfProjectile")
cast({ "ShieldLoadAmmoTrait", "ShieldLoadAmmo_ArtemisRangedTrait" }, "RangedWeapon", "ArtemisProjectile")
cast({ "ShieldLoadAmmoTrait", "ShieldLoadAmmo_ZeusRangedTrait" }, "RangedWeapon", "ZeusShieldLoadAmmoStrike")
-- Casts without a native damage radius have nothing to resize.
cast({})
cast({ "AphroditeRangedTrait" })
cast({ "ArtemisRangedTrait" })
cast({ "AthenaRangedTrait", "ReboundingAthenaCastTrait" })

-- Charge Speed shortens only moves that fire on release.
hero.TraitDictionary = {}
EquipPlayerWeapon("BowWeapon")
assert(runtime.set_feature("chargeSpeedMultiplier", 2).activeFeatures.chargeSpeedMultiplier)
charged({ BowWeapon = 2, BowWeaponDash = 2 })
hero.TraitDictionary = { BowDashFanTrait = true, BowSecondaryFocusedFireTrait = true }
runtime.set_feature("chargeSpeedMultiplier", 2)
charged({ BowWeapon = 2, BowSplitShot = 2 })
hero.TraitDictionary = {}
EquipPlayerWeapon("ShieldWeapon")
charged({ ShieldWeaponRush = 2 })
hero.TraitDictionary.ShieldThrowElectiveCharge = true
runtime.set_feature("chargeSpeedMultiplier", 4)
charged({ ShieldWeaponRush = 4, ShieldThrow = 4, ShieldThrowDash = 4 })
hero.TraitDictionary = {}
EquipPlayerWeapon("FistWeapon")
assert(runtime.status().dormantFeatures.chargeSpeedMultiplier)
charged({})
hero.TraitDictionary.FistChargeSpecialTrait = true
runtime.set_feature("chargeSpeedMultiplier", 2)
charged({ FistWeaponSpecial = 2 })
for _, name in ipairs({ "SwordWeapon", "GunWeapon" }) do
  EquipPlayerWeapon(name)
  assert(runtime.status().dormantFeatures.chargeSpeedMultiplier, name)
  charged({})
end
EquipPlayerWeapon("SpearWeapon")
charged({ SpearWeaponSpin = 2 })
-- The later Spin Attack stages are native Lua timeouts, kept in step without
-- changing the caller's table or another weapon's or unit's wait.
local function timeout(args)
  local native = args.Timeout
  NotifyOnWeaponCharge(args)
  assert(args.Timeout == native, "the caller's table was changed")
  return chargeWait
end
near(timeout({ Id = hero.ObjectId, WeaponName = "SpearWeaponSpin", Timeout = 0.5 }), 0.25)
near(timeout({ Id = hero.ObjectId, WeaponName = "BowWeapon", Timeout = 0.5 }), 0.5)
near(timeout({ Id = hero.ObjectId + 1, WeaponName = "SpearWeaponSpin", Timeout = 0.5 }), 0.5)
-- Once another script takes over that timing, the Spin is no longer fully
-- changed and must not be reported as such. Other weapons do not depend on it.
local ownedCharge = NotifyOnWeaponCharge
assert(runtime.status().activeFeatures.chargeSpeedMultiplier)
NotifyOnWeaponCharge = function(args) chargeWait = args.Timeout end
near(timeout({ Id = hero.ObjectId, WeaponName = "SpearWeaponSpin", Timeout = 0.5 }), 0.5)
local lost = runtime.status()
assert(not lost.activeFeatures.chargeSpeedMultiplier and lost.dormantFeatures.chargeSpeedMultiplier)
EquipPlayerWeapon("BowWeapon")
assert(runtime.status().activeFeatures.chargeSpeedMultiplier)
EquipPlayerWeapon("SpearWeapon")
hero.TraitDictionary.SpearAutoAttack, hero.TraitDictionary.SpearTeleportTrait = true, true
runtime.set_feature("chargeSpeedMultiplier", 2)
charged({ SpearWeaponThrow = 2 })
assert(runtime.status().activeFeatures.chargeSpeedMultiplier)
hero.TraitDictionary = {}
NotifyOnWeaponCharge = ownedCharge
runtime.set_feature("chargeSpeedMultiplier", 2)
assert(runtime.status().activeFeatures.chargeSpeedMultiplier)
hero.TraitDictionary.SpearAutoAttack, hero.TraitDictionary.SpearTeleportTrait = true, true
runtime.set_feature("chargeSpeedMultiplier", 2)
charged({ SpearWeaponThrow = 2 })
hero.TraitDictionary = {}
-- A rebuilt map starts from the native charge times again.
MapState, charge = {}, copy(nativeCharge)
assert(not runtime.status().activeFeatures.chargeSpeedMultiplier)
SetupHeroObject()
charged({ SpearWeaponSpin = 2 })
runtime.disable_all()
charged({})
near(timeout({ Id = hero.ObjectId, WeaponName = "SpearWeaponSpin", Timeout = 0.5 }), 0.5)
'''

subprocess.run([LUA, "-", resident_asset()], input=NATIVE + JOURNEY, text=True, check=True)
print("hades_scoped_projectile_hitboxes_and_cast_duration_ok")
