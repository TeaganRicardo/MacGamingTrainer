"""Cast base size and duration use native projectile-property and fuse paths independently."""

import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from fixtures.reroll_base import HARNESS
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

SCRIPT = r"""
UpdateHealthUI = function() end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
GetHeroMaxAvailableMana = function()
  return math.max(0, CurrentRun.Hero.MaxMana - (CurrentRun.Hero.ReservedMana or 0))
end
GetWeaponData = function() return {} end
GetManaSpendCost = function() return 20 end

MapState.EquippedWeapons = { WeaponCast = true }
SessionState.PropertyChangeList = { ProjectileChanges = {} }
local naturalDurationMultiplier = 1
local naturalRadiusMultiplier = 1
projectileFault = false
projectileFaultBeforeReset = false
local projectileProperties = { FuseStart = 3, Fuse = 3, DamageRadius = 430 }

function GetHeroTraitValues(name, args)
  local hero = args and args.Unit or CurrentRun.Hero
  local values = {}
  for _, trait in ipairs(hero.Traits) do
    if trait[name] ~= nil then values[#values + 1] = trait[name] end
  end
  return values
end

function GetTotalHeroTraitValue(name, args)
  if name == "CastDurationMultiplier" and args and args.IsMultiplier then
    return args.Hero and args.Hero ~= CurrentRun.Hero and 1 or naturalDurationMultiplier
  end
  return 0
end

function GetBaseDataValue(args)
  assert(args.Type == "Projectile")
  if args.Property == "DamageRadius" then
    assert(args.Name == "ProjectileCast" or args.Name == "HestiaSprintDefense")
    return 430
  end
  assert(args.Name == "ProjectileCast")
  return 3
end

function GetProjectileDataValue(args)
  assert(args.Id == CurrentRun.Hero.ObjectId and args.WeaponName == "WeaponCast")
  return projectileProperties[args.Property]
end

function SetProjectileProperty(args)
  assert(args.DestinationId == CurrentRun.Hero.ObjectId and args.WeaponName == "WeaponCast")
  assert(args.ValueChangeType == "Absolute")
  projectileProperties[args.Property] = args.Value
end

function ApplyProjectilePropertyChanges(weaponNames, projectileChanges)
  assert(projectileChanges == SessionState.PropertyChangeList.ProjectileChanges)
  if projectileFaultBeforeReset then error("native projectile rebuild failure before reset") end
  if not weaponNames or weaponNames.WeaponCast then
    projectileProperties.FuseStart = 3 * naturalDurationMultiplier
    projectileProperties.Fuse = 3 * naturalDurationMultiplier
    projectileProperties.DamageRadius = 430 * naturalRadiusMultiplier
  end
  if projectileFault then error("native projectile rebuild failure after reset") end
end

function GetDerivedPropertyChangeValues(args)
  assert(args.ProjectileName == "ProjectileCast" and args.WeaponName == "WeaponCast")
  local changes = {}
  if naturalDurationMultiplier ~= 1 then
    changes.FuseStart = 3 * naturalDurationMultiplier
    changes.Fuse = 3 * naturalDurationMultiplier
  end
  if naturalRadiusMultiplier ~= 1 then
    changes.DamageRadius = 430 * naturalRadiusMultiplier
  end
  return { PropertyChanges = changes, ThingPropertyChanges = { Graphic = "CastCircle" } }
end

function SetDamageRadiusMultiplier(args)
  LastRadius = args
  if LastProjectile then LastProjectile.DamageRadius = LastProjectile.DamageRadius * args.Fraction end
end

function CreateProjectileFromUnit(args)
  LastCreatedProjectileArgs = args
  return 301
end

function WeaponCastFired()
  local duration = GetBaseDataValue({ Type = "Projectile", Name = "ProjectileCast", Property = "FuseStart" })
    * GetTotalHeroTraitValue("CastDurationMultiplier", { IsMultiplier = true })
  LastRadius = nil
  LastProjectile = { DamageRadius = projectileProperties.DamageRadius }
  for _, modifier in pairs(GetHeroTraitValues("CastProjectileModifiers")) do
    SetDamageRadiusMultiplier({ Id = 201, Fraction = modifier.AreaIncrease, Duration = duration })
  end
end

function ChangeCastBoons(radius, durationMultiplier, radiusMultiplier)
  CurrentRun.Hero.Traits = { { CastProjectileModifiers = { AreaIncrease = radius }, OtherValue = 42 } }
  naturalDurationMultiplier = durationMultiplier
  naturalRadiusMultiplier = radiusMultiplier or 1
  ApplyProjectilePropertyChanges({ WeaponCast = true }, SessionState.PropertyChangeList.ProjectileChanges)
end

function CheckCastFuses(seconds)
  assert(projectileProperties.FuseStart == seconds and projectileProperties.Fuse == seconds)
end

function CheckCastRadius(radius)
  assert(math.abs(projectileProperties.DamageRadius - radius) < 0.00001,
    "expected cast base radius " .. tostring(radius) .. ", got " .. tostring(projectileProperties.DamageRadius))
end

local M = __MacGamingTrainerV1
local function emit(label, value)
  print(label .. "\t" .. M.json(value))
end
local function send(command, params)
  return M.dispatch(command, params or {})
end

local state = send("status", { includeCatalogs = false })
emit("initial", state)
WeaponCastFired()
assert(LastRadius == nil and LastProjectile.DamageRadius == 430)

-- Locking without an edit must leave an existing native radius bonus intact.
ChangeCastBoons(1, 1, 1.2)
for i = 1, 2 do
  state = send("set_stat", { stat = "castRadius", locked = true })
  CheckCastRadius(516)
  emit("lock_no_edit_" .. i, state.stats.castRadius)
end
state = send("set_stat", { stat = "castRadius", locked = false, preserveValue = true })
emit("unlock_preserve", state.stats.castRadius)
CheckCastRadius(516)
send("set_stat", { stat = "castRadius", locked = false })
CheckCastRadius(516)
ChangeCastBoons(1, 1)
CurrentRun.Hero.Traits = {}

-- The lock changes the projectile's persistent base radius. It does not
-- manufacture an Apollo modifier or invoke native expansion.
state = send("set_stat", { stat = "castRadius", locked = true, value = 200 })
emit("lock_200", state.stats.castRadius)
CheckCastRadius(860)
WeaponCastFired()
assert(LastRadius == nil and LastProjectile.DamageRadius == 860)
assert(#GetHeroTraitValues("CastProjectileModifiers") == 0)
local hestiaArgs = {
  Name = "HestiaSprintDefense", Id = 1, DestinationId = 2,
  BlastRadiusModifier = 1.4,
  DataProperties = { StartDelay = 0.1, AttachToOwner = false },
}
assert(CreateProjectileFromUnit(hestiaArgs) == 301)
assert(LastCreatedProjectileArgs.DataProperties.DamageRadius == 430 * 2)
assert(LastCreatedProjectileArgs.DataProperties.StartDelay == 0.1)
assert(LastCreatedProjectileArgs.DataProperties.AttachToOwner == false)
assert(LastCreatedProjectileArgs.BlastRadiusModifier == 1.4)
assert(hestiaArgs.DataProperties.DamageRadius == nil)

-- Updating a locked value is based on the original native radius, not the scaled value.
state = send("set_stat", { stat = "castRadius", locked = true, value = 150 })
emit("lock_150", state.stats.castRadius)
CheckCastRadius(645)

state = send("set_stat", { stat = "castRadius", locked = false })
emit("unlock_100", state.stats.castRadius)
CheckCastRadius(430)

-- Native projectile-property changes and Apollo's native expansion remain
-- independent of the trainer's base-size multiplier.
ChangeCastBoons(1.4, 0.5, 1.1)
WeaponCastFired()
state = send("status", { includeCatalogs = false })
emit("native_boons", state.stats)
assert(LastRadius.Fraction == 1.4 and LastRadius.Duration == 1.5)
assert(math.abs(LastProjectile.DamageRadius - 430 * 1.1 * 1.4) < 0.00001)

state = send("set_stat", { stat = "castRadius", locked = true, value = 75 })
emit("lock_75", state.stats.castRadius)
CheckCastRadius(430 * 1.1 * 0.75)
WeaponCastFired()
assert(LastRadius.Fraction == 1.4 and LastRadius.Duration == 1.5)
assert(math.abs(LastProjectile.DamageRadius - 430 * 1.1 * 0.75 * 1.4) < 0.00001)
hestiaArgs = {
  Name = "HestiaSprintDefense", Id = 1, DestinationId = 2,
  BlastRadiusModifier = 1.4,
  DataProperties = { StartDelay = 0.1, AttachToOwner = false },
}
assert(CreateProjectileFromUnit(hestiaArgs) == 301)
assert(math.abs(LastCreatedProjectileArgs.DataProperties.DamageRadius - 430 * 0.75) < 0.00001)
assert(LastCreatedProjectileArgs.BlastRadiusModifier == 1.4)

state = send("set_stat", { stat = "castDuration", locked = true, value = 6.5 })
projectileFault = true
local ok = pcall(function()
  ApplyProjectilePropertyChanges({ WeaponCast = true }, SessionState.PropertyChangeList.ProjectileChanges)
end)
projectileFault = false
assert(not ok, "fixture must exercise the native projectile rebuild failure path")
CheckCastFuses(6.5)
CheckCastRadius(430 * 1.1 * 0.75)

projectileFaultBeforeReset = true
ok = pcall(function()
  ApplyProjectilePropertyChanges({ WeaponCast = true }, SessionState.PropertyChangeList.ProjectileChanges)
end)
projectileFaultBeforeReset = false
assert(not ok, "fixture must exercise the pre-reset native failure path")
CheckCastFuses(6.5)
CheckCastRadius(430 * 1.1 * 0.75)
emit("duration_6_5", state.stats.castDuration)

ChangeCastBoons(1.75, 0.75, 1.2)
CheckCastFuses(6.5)
CheckCastRadius(430 * 1.2 * 0.75)
WeaponCastFired()
assert(LastRadius.Fraction == 1.75 and LastRadius.Duration == 6.5)
assert(math.abs(LastProjectile.DamageRadius - 430 * 1.2 * 0.75 * 1.75) < 0.00001)
assert(GetHeroTraitValues("CastProjectileModifiers")[1].AreaIncrease == 1.75)
assert(GetHeroTraitValues("OtherValue")[1] == 42)
local otherHero = { Traits = {} }
assert(#GetHeroTraitValues("CastProjectileModifiers", { Unit = otherHero }) == 0)
assert(GetTotalHeroTraitValue("CastDurationMultiplier", { Hero = otherHero, IsMultiplier = true }) == 1)
local familiar = GetDerivedPropertyChangeValues({
  Type = "Projectile", WeaponName = "WeaponCast", ProjectileName = "ProjectileCast",
})
assert(familiar.PropertyChanges.DamageRadius == 430 * 1.2 * 0.75)
assert(familiar.PropertyChanges.FuseStart == 6.5 and familiar.PropertyChanges.Fuse == 6.5)
assert(familiar.ThingPropertyChanges.Graphic == "CastCircle")

state = send("set_stat", { stat = "castRadius", locked = false })
emit("unlock_radius_boon", state.stats.castRadius)
CheckCastRadius(430 * 1.2)
WeaponCastFired()
assert(LastRadius.Fraction == 1.75 and LastRadius.Duration == 6.5)
assert(math.abs(LastProjectile.DamageRadius - 430 * 1.2 * 1.75) < 0.00001)
hestiaArgs = {
  Name = "HestiaSprintDefense", Id = 1, DestinationId = 2,
  DataProperties = { StartDelay = 0.1, AttachToOwner = false },
}
LastCreatedProjectileArgs = nil
CreateProjectileFromUnit(hestiaArgs)
assert(LastCreatedProjectileArgs == hestiaArgs)
assert(LastCreatedProjectileArgs.DataProperties.DamageRadius == nil)

state = send("set_stat", { stat = "castDuration", locked = false })
emit("unlock_duration_boon", state.stats.castDuration)
CheckCastFuses(2.25)
WeaponCastFired()
assert(LastRadius.Fraction == 1.75 and LastRadius.Duration == 2.25)

state = send("set_stat", { stat = "castDuration", locked = true, value = 0.3 })
assert(state.stats.castDuration.locked)
CurrentRun.Hero.ObjectId = nil
MapState = { EquippedWeapons = {} }
UpdateTimers(0)
state = send("status", { includeCatalogs = false })
emit("hero_lost", { available = state.statAvailable.castDuration, stat = state.stats.castDuration })

CurrentRun.Hero.ObjectId = 2
MapState.EquippedWeapons.WeaponCast = true
ChangeCastBoons(1.75, 1, 1.2)
UpdateTimers(0)
CheckCastFuses(0.3)
state = send("status", { includeCatalogs = false })
assert(state.stats.castDuration.locked)
state = send("disable_all", {})
emit("after_disable", state.stats.castDuration)
CheckCastFuses(3)
CheckCastRadius(430 * 1.2)

-- Deterministic preflight failures when native base values are unavailable.
local realGetBaseDataValue = GetBaseDataValue
GetBaseDataValue = function(args)
  if args.Property == "DamageRadius" then return nil end
  return realGetBaseDataValue(args)
end
local radiusOk, radiusErr = pcall(send, "set_stat", { stat = "castRadius", locked = true, value = 160 })
GetBaseDataValue = realGetBaseDataValue
assert(not radiusOk and tostring(radiusErr):find("Cast projectile base radius is unavailable", 1, true),
  tostring(radiusErr))

realGetBaseDataValue = GetBaseDataValue
GetBaseDataValue = function() return nil end
local fuseOk, fuseErr = pcall(send, "set_stat", { stat = "castDuration", locked = true, value = 5 })
GetBaseDataValue = realGetBaseDataValue
assert(not fuseOk and tostring(fuseErr):find("Cast projectile fuse is unavailable", 1, true),
  tostring(fuseErr))

state = send("status", { includeCatalogs = false })
emit("after_preflight_errors", state.stats)

-- Locked state rolls back cleanly to its previous locked target on preflight failure.
state = send("set_stat", { stat = "castDuration", locked = true, value = 4 })
emit("lock_4", state.stats.castDuration)
realGetBaseDataValue = GetBaseDataValue
GetBaseDataValue = function() return nil end
local updateOk = pcall(send, "set_stat", { stat = "castDuration", locked = true, value = 5 })
GetBaseDataValue = realGetBaseDataValue
assert(not updateOk, "locked castDuration update did not fail during preflight outage")

state = send("status", { includeCatalogs = false })
emit("after_locked_error", state.stats.castDuration)
state = send("set_stat", { stat = "castRadius", locked = true, value = 150 })
emit("final_radius", state.stats.castRadius)
"""


def test_cast_stats():
    fixture = HARNESS[: HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]
    proc = subprocess.run(
        [require_lua52("cast stats"), "-", ROOT / "Modules/hades2/runtime/hades.lua", RESIDENT_DISPATCH_CONTRACT],
        input=fixture + "\n" + SCRIPT,
        text=True,
        capture_output=True,
        check=True,
        timeout=10,
    )
    snapshots = {}
    for line in proc.stdout.splitlines():
        if "\t" in line:
            label, payload = line.split("\t", 1)
            snapshots[label] = json.loads(payload)

    initial = snapshots["initial"]
    assert initial["statAvailable"]["castRadius"] is True
    assert initial["statAvailable"]["castDuration"] is True
    assert initial["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 100}
    assert initial["stats"]["castDuration"] == {"value": 3, "locked": False}

    for i in (1, 2):
        assert snapshots[f"lock_no_edit_{i}"] == {
            "value": 100,
            "target": 100,
            "locked": True,
            "observedPercent": 120,
        }
    assert snapshots["unlock_preserve"] == {"value": 100, "locked": False, "observedPercent": 120}
    assert snapshots["lock_200"] == {"value": 200, "locked": True, "target": 200, "observedPercent": 200}
    assert snapshots["lock_150"] == {"value": 150, "locked": True, "target": 150, "observedPercent": 150}
    assert snapshots["unlock_100"] == {"value": 100, "locked": False, "observedPercent": 100}
    assert snapshots["native_boons"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 110}
    assert snapshots["native_boons"]["castDuration"] == {"value": 1.5, "locked": False}
    assert snapshots["lock_75"] == {"value": 75, "locked": True, "target": 75, "observedPercent": 82.5}
    assert snapshots["duration_6_5"] == {"value": 6.5, "locked": True, "target": 6.5}
    assert snapshots["unlock_radius_boon"] == {"value": 100, "locked": False, "observedPercent": 120}
    assert snapshots["unlock_duration_boon"] == {"value": 2.25, "locked": False}
    assert snapshots["hero_lost"] == {"available": False, "stat": {"locked": False}}
    assert snapshots["after_disable"] == {"value": 3, "locked": False}
    assert snapshots["after_preflight_errors"]["castRadius"] == {
        "value": 100,
        "locked": False,
        "observedPercent": 120,
    }
    assert snapshots["after_preflight_errors"]["castDuration"] == {"value": 3, "locked": False}
    assert snapshots["lock_4"] == {"value": 4, "locked": True, "target": 4}
    assert snapshots["after_locked_error"] == {"value": 4, "locked": True, "target": 4}
    assert snapshots["final_radius"] == {"value": 150, "locked": True, "target": 150, "observedPercent": 180}


if __name__ == "__main__":
    test_cast_stats()
    print("hades2_cast_stats_ok")
