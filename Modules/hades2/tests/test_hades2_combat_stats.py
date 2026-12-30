# mgt-portable: isolated
"""Independent resident observation and lock cases sharing one fixture runner."""

import json
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from fixtures.reroll_base import HARNESS
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

COMBAT_SCRIPT = r"""
UpdateHealthUI = function() end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
GetHeroMaxAvailableMana = function()
  return math.max(0, CurrentRun.Hero.MaxMana - (CurrentRun.Hero.ReservedMana or 0))
end
GetWeaponData = function() return {} end

MapState.EquippedWeapons = {
  WeaponCast = true, WeaponBlink = true, WeaponSuit = true, WeaponSuit2 = true,
  WeaponLobSpecial = true, WeaponSkullImpulse = true,
  WeaponAxe = true, WeaponAxe2 = true, WeaponAxe3 = true, WeaponDagger = true,
  WeaponAxeSpecial = true, WeaponAxeSpecialSwing = true, WeaponAxeDash = true, WeaponDagger5 = true,
  WeaponSuitDash = true, WeaponSuitCharged = true, WeaponSuitRanged = true, WeaponDaggerThrow = true,
  WeaponStaffDash = true, WeaponStaffBall = true, WeaponStaffSwing5 = true,
}
SessionState.PropertyChangeList = { ProjectileChanges = {} }
WeaponSetLookups = { HeroSpellWeapons = { WeaponSpellMeteor = true } }
WeaponSets = { LinkedWeaponUpgrades = {
  WeaponSuit = { "WeaponSuit2", "WeaponSuitDash", "WeaponSuitCharged" },
  WeaponAxe = { "WeaponAxe2", "WeaponAxe3", "WeaponAxeDash" },
  WeaponDagger = { "WeaponDagger5" },
  WeaponLobSpecial = { "WeaponSkullImpulse" },
} }
TraitData.ApolloWeaponBoon = { PropertyChanges = {
  { WeaponName = "WeaponStaffSwing5", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.4 },
  { WeaponName = "WeaponStaffDash", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.4 },
  { WeaponName = "WeaponSuit", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Add", ChangeValue = 0.75 },
  { WeaponName = "WeaponAxe", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponDagger", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.6 },
  { WeaponName = "WeaponSuit", WeaponProperty = "FireSound", ChangeType = "Absolute", ChangeValue = "Apollo" },
} }
TraitData.ApolloSpecialBoon = { PropertyChanges = {
  { WeaponName = "WeaponSuitRanged", WeaponProperty = "BlastRadiusMultiplier", ChangeType = "Multiply", ChangeValue = 1.6 },
  { WeaponName = "WeaponStaffBall", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponDaggerThrow", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.6 },
  { WeaponName = "WeaponLobSpecial", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponAxeSpecial", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponAxeSpecialSwing", WeaponProperty = "BlastRadiusMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponLobSpecial", WeaponProperty = "BlastRadiusMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponLobSpecial", ProjectileName = "ProjectileThrowBlink", ProjectileProperty = "BlastStartRadius",
    ChangeType = "Multiply", ChangeValue = 1.2, ExcludeLinked = true },
} }
local weaponDefaults = {
  WeaponCast = { Projectile = "ProjectileCast" },
  WeaponBlink = { ClipRegenInterval = 0.74 },
  WeaponSuit = { ProjectileScaleMultiplier = 0.5, FireSound = "Base", FireFx = "SuitPunchFlare_L" },
  WeaponSuit2 = { ProjectileScaleMultiplier = 1 },
  WeaponAxe = { ProjectileScaleMultiplier = 1, FireFx = "AxeSwipe1" },
  WeaponAxe2 = { ProjectileScaleMultiplier = 1, FireFx = "AxeSwipe2_Apollo" },
  WeaponAxe3 = { ProjectileScaleMultiplier = 1, FireFx = "AxeNova" },
  WeaponAxeDash = { ProjectileScaleMultiplier = 1, FireFx = "AxeSwipeUpper_Apollo" },
  WeaponDagger5 = { ProjectileScaleMultiplier = 1 },
  WeaponDaggerThrow = { ProjectileScaleMultiplier = 1 },
  WeaponStaffDash = { ProjectileScaleMultiplier = 1 },
  WeaponStaffBall = { ProjectileScaleMultiplier = 1 },
  WeaponStaffSwing5 = { ProjectileScaleMultiplier = 1 },
  WeaponSuitDash = { ProjectileScaleMultiplier = 1, BlastRadiusMultiplier = 1.2, Projectile = "ProjectileSuitDash" },
  WeaponSuitCharged = { ProjectileScaleMultiplier = 1 },
  WeaponSuitRanged = { BlastRadiusMultiplier = 1 },
  WeaponAxeSpecial = { ProjectileScaleMultiplier = 1, FireFx = "AxeSpinDouble" },
  WeaponAxeSpecialSwing = { BlastRadiusMultiplier = 1, FireFx = "AxeSwipeUpper_Apollo" },
  WeaponDagger = { ProjectileScaleMultiplier = 1, FireFx = "DaggerSwipeFast_Apollo" },
  WeaponLobSpecial = { BlastRadiusMultiplier = 1, ProjectileScaleMultiplier = 1, Projectile = "ProjectileThrowBlink" },
  WeaponSkullImpulse = { BlastRadiusMultiplier = 1, Projectile = "ProjectileSkullImpulse" },
}
local projectileDefaults = {
  ProjectileSuitDash = { BlastStartRadius = 330, BlastSpeed = 3000 },
  ProjectileCast = { FuseStart = 3, Fuse = 3 },
  ProjectileThrowBlink = { BlastStartRadius = 140 },
  ProjectileSkullImpulse = { BlastStartRadius = 140 },
  Alternate = { BlastStartRadius = 180 },
}
local weapons = DeepCopyTable(weaponDefaults)
local projectiles = DeepCopyTable(projectileDefaults)
FireFxCalls = {}
ProjectileScaleCalls = {}
TestHelAspect = false
local originalHeroHasTrait = HeroHasTrait
function HeroHasTrait(name, ...)
  if name == "LobGunAspect" then return TestHelAspect end
  if originalHeroHasTrait then return originalHeroHasTrait(name, ...) end
end
function SetProjectileScale(args) ProjectileScaleCalls[#ProjectileScaleCalls + 1] = args end
local projectileHandlers, visualJobs, liveVisualProjectiles = {}, {}, {}
local startFxReady, startFxAttempts = false, 0
function OnProjectileCreation(handler)
  projectileHandlers[#projectileHandlers + 1] = handler[1]
end
function ProjectileExists(args) return liveVisualProjectiles[args.Id] ~= nil end
local originalWait = wait
function wait(seconds, ...)
  if seconds == 1/120 then return coroutine.yield() end
  if originalWait then return originalWait(seconds, ...) end
end
function SimulateProjectileCreation(name, id, effect, owner)
  liveVisualProjectiles[id] = effect
  assert(#projectileHandlers == 1)
  local enqueue = thread
  thread = function(fn)
    local co = coroutine.create(fn)
    visualJobs[#visualJobs + 1] = co
    assert(coroutine.resume(co))
  end
  projectileHandlers[1]({ name = name, ProjectileId = id, TriggeredByTable = owner or CurrentRun.Hero })
  thread = enqueue
end
function VisualTick(ready)
  startFxReady = ready
  for _, co in ipairs(visualJobs) do
    if coroutine.status(co) ~= "dead" then assert(coroutine.resume(co)) end
  end
end
function VerifyStartFxAttempts(n) assert(startFxAttempts == n) end
function ReplaceProjectileVisuals(id, nextVisuals) liveVisualProjectiles[id] = nextVisuals end
local function nativePostFire(args) return args.name, nil, 42 end
CheckPlayerOnFirePowers = nativePostFire
__MGTHadesNativeV1 = { scaleFireFx = function(id, name, factor)
  FireFxCalls[#FireFxCalls + 1] = { id, name, factor }
end, scaleProjectileStartFx = function(id, name, factor)
  startFxAttempts = startFxAttempts + 1
  if not startFxReady then return end
  FireFxCalls[#FireFxCalls + 1] = { id, name, factor }
  return true
end, scaleProjectileBodyFx = function(id, family, factor)
  local effect = liveVisualProjectiles[id]
  if family == "StaffTerrainCircle" then
    if type(effect) ~= "table" then return end
    local circle = table.remove(effect, 1)
    if not circle then return end
    FireFxCalls[#FireFxCalls + 1] = { id, circle, factor }
    return true
  end
  if family == "SuitRocketExplosion" and effect ~= family then return end
  if effect ~= family and effect:sub(1, #family + 1) ~= family .. "_" then return end
  FireFxCalls[#FireFxCalls + 1] = { id, effect, factor }
  return true
end }
function SimulatePostFire(name, owner)
  local a, b, c = CheckPlayerOnFirePowers({ name = name, OwnerTable = owner or CurrentRun.Hero })
  assert(a == name and b == nil and c == 42)
end

function SetAxeSpecialFireFx(name)
  weapons.WeaponAxeSpecial.FireFx = name
end

function CreateProjectileFromUnit(args, tail) return args, nil, tail end
function CreateAnimation(args) return args end
function CheckStaffProjectilePull(victim, args, trigger, tail)
  local chosen = trigger.Ex and args.ExPullVfx or args.PullVfx
  local fx = CreateAnimation({ Name = chosen, DestinationId = victim.ObjectId, Scale = 1.25 })
  if trigger.Fail then error("native pull error") end
  return args, nil, fx, tail
end

function GetWeaponDataValue(args) return weapons[args.WeaponName][args.Property] end
function GetProjectileDataValue(args)
  if args.WeaponName == nil then
    assert(args.Property == "StartFx")
    return liveVisualProjectiles[args.Id]
  end
  return projectiles[weapons[args.WeaponName].Projectile][args.Property]
end
function GetBaseDataValue(args) return projectileDefaults[args.Name][args.Property] end
function GetDerivedPropertyChangeValues() return { PropertyChanges = {} } end
local function applyProperty(row, args)
  assert(args.DestinationId == CurrentRun.Hero.ObjectId)
  if args.ValueChangeType == "Multiply" then row[args.Property] = row[args.Property] * args.Value
  elseif args.ValueChangeType == "Add" then row[args.Property] = row[args.Property] + args.Value
  else row[args.Property] = args.Value end
end
function SetWeaponProperty(args)
  applyProperty(weapons[args.WeaponName], args)
end
function SetProjectileProperty(args)
  local projectile = weapons[args.WeaponName].Projectile
  if args.ProjectileName == nil or args.ProjectileName == projectile then
    applyProperty(projectiles[projectile], args)
  end
end
function ResetWeapon(args)
  weapons[args.Name] = DeepCopyTable(weaponDefaults[args.Name])
  local projectile = weapons[args.Name].Projectile
  if projectile then projectiles[projectile] = DeepCopyTable(projectileDefaults[projectile]) end
end
function UnequipWeapon(args)
  local names = args.Names or { args.Name }
  for _, name in ipairs(names) do
    ResetWeapon({ DestinationId = args.DestinationId, Name = name })
    MapState.EquippedWeapons[name] = nil
  end
end
local function nativeChange(name, property, value, changeType, projectile)
  local setter = projectile and SetProjectileProperty or SetWeaponProperty
  setter({ DestinationId = CurrentRun.Hero.ObjectId, WeaponName = name, ProjectileName = projectile,
    Property = property, Value = value, ValueChangeType = changeType })
end

local apollo, hermes = false, false
rebuildFault = false
function ApplyProjectilePropertyChanges(names)
  if apollo and (not names or names.WeaponLobSpecial) then
    nativeChange("WeaponLobSpecial", "BlastStartRadius", 1.2, "Multiply", "ProjectileThrowBlink")
  end
end
function OrderAndApplyPropertyChanges(names)
  if rebuildFault then error("native rebuild failure") end
  if hermes and (not names or names.WeaponBlink) then
    nativeChange("WeaponBlink", "ClipRegenInterval", 0.8, "Multiply")
  end
  if apollo then
    for _, name in ipairs({ "WeaponSuit", "WeaponSuit2" }) do
      if not names or names[name] then
        nativeChange(name, "ProjectileScaleMultiplier", 0.75, "Add")
      end
    end
    if not names or names.WeaponLobSpecial then
      nativeChange("WeaponLobSpecial", "BlastRadiusMultiplier", 1.2, "Multiply")
    end
  end
  ApplyProjectilePropertyChanges(names)
end
function EquipBoons()
  apollo, hermes = true, true
  for _, name in ipairs({ "WeaponBlink", "WeaponSuit", "WeaponSuit2", "WeaponLobSpecial" }) do
    ResetWeapon({ DestinationId = CurrentRun.Hero.ObjectId, Name = name })
  end
  OrderAndApplyPropertyChanges()
end
function SwapSpecialProjectile(newName)
  weapons.WeaponLobSpecial.Projectile = newName
  projectiles[newName] = DeepCopyTable(projectileDefaults[newName])
  ApplyProjectilePropertyChanges({ WeaponLobSpecial = true })
end

function GetTotalHeroTraitValue(key, args)
  if key == "EnemyProjectileSpeedMultiplier" and args.IsMultiplier then return 0.7 * 0.6 end
  return 1
end
function GetManaCost(weapon, checkRequired, args)
  local cost = args and args.ManaCostOverride or weapon.ManaCost
  return checkRequired and math.max(cost, weapon.RequiredMana or 0) or cost
end
function GetManaSpendCost() return 55 end
function GetManaReservationCost() return 20 end
ManaRefreshes = 0
function UpdateWeaponMana() ManaRefreshes = ManaRefreshes + 1 end

function CheckWeapon(name, prop, expected)
  local actual = GetWeaponDataValue({ WeaponName = name, Property = prop })
  assert(math.abs(actual - expected) < 0.0001, name .. " " .. prop .. " " .. actual .. " != " .. expected)
end
function CheckProjectile(name, prop, expected)
  local actual = GetProjectileDataValue({ WeaponName = name, Property = prop })
  assert(math.abs(actual - expected) < 0.0001, name .. " " .. prop .. " " .. actual .. " != " .. expected)
end

local M = __MacGamingTrainerV1
local function emit(label, value)
  print(label .. "\t" .. M.json(value))
end
local function send(command, params)
  return M.dispatch(command, params or {})
end
local function set_stat(stat, value)
  local params = { stat = stat, locked = value ~= nil }
  if value ~= nil then params.value = value end
  return send("set_stat", params).stats[stat]
end

local state = send("status", { includeCatalogs = false })
emit("initial", state)

-- enemyProjectileSpeed overrides the existing coefficient, unlike relative hero speeds.
local lockedProj = send("set_stat", { stat = "enemyProjectileSpeed", locked = true }).stats.enemyProjectileSpeed
emit("proj_locked", lockedProj)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
assert(set_stat("enemyProjectileSpeed", 100).target == 100)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 1)
emit("proj_unlocked", set_stat("enemyProjectileSpeed"))
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)

local lockedTargets = {
  dashInterval = 0.74,
  attackRange = 200,
  specialRange = 150,
  manaCost = 50,
  enemyProjectileSpeed = 30,
}
local lockedResults = {}
for _, stat in ipairs({ "dashInterval", "attackRange", "specialRange", "manaCost", "enemyProjectileSpeed" }) do
  lockedResults[stat] = set_stat(stat, lockedTargets[stat])
end
emit("locked_targets", lockedResults)

SimulatePostFire("WeaponSuit")
SimulatePostFire("WeaponSuit", {})
SimulatePostFire("WeaponSuit2")
SimulatePostFire("WeaponLobSpecial")
SimulatePostFire("WeaponAxe")
SimulatePostFire("WeaponAxe2")
SimulatePostFire("WeaponAxe3")
SimulatePostFire("WeaponDagger")
assert(#FireFxCalls == 4 and FireFxCalls[1][1] == CurrentRun.Hero.ObjectId)
assert(FireFxCalls[1][2] == "SuitPunchFlare_L" and FireFxCalls[1][3] == 2)
assert(FireFxCalls[2][2] == "AxeSwipe1" and FireFxCalls[2][3] == 2)
assert(FireFxCalls[3][2] == "AxeSwipe2_Apollo" and FireFxCalls[3][3] == 2)
assert(FireFxCalls[4][2] == "DaggerSwipeFast_Apollo" and FireFxCalls[4][3] == 2)

set_stat("attackRange", 100)
SimulatePostFire("WeaponAxe")
assert(#FireFxCalls == 4)

set_stat("attackRange", 200)
FireFxCalls = {}
SimulatePostFire("WeaponAxeSpecial", {})
SimulatePostFire("WeaponAxeSpecialSwing")
SimulatePostFire("WeaponAxeSpecial")
assert(#FireFxCalls == 1 and FireFxCalls[1][2] == "AxeSpinDouble" and FireFxCalls[1][3] == 1.5)

set_stat("attackRange")
SetAxeSpecialFireFx("AxeSwipeUpper_Apollo")
SimulatePostFire("WeaponAxe")
SimulatePostFire("WeaponAxeSpecial")
assert(#FireFxCalls == 2 and FireFxCalls[2][2] == "AxeSwipeUpper_Apollo" and FireFxCalls[2][3] == 1.5)
SetAxeSpecialFireFx("null")
SimulatePostFire("WeaponAxeSpecial")
assert(#FireFxCalls == 2)

set_stat("attackRange", 200)
set_stat("specialRange", 100)
SetAxeSpecialFireFx("AxeSpinDouble")
SimulatePostFire("WeaponAxeSpecial")
SimulatePostFire("WeaponAxe")
assert(#FireFxCalls == 3 and FireFxCalls[3][2] == "AxeSwipe1" and FireFxCalls[3][3] == 2)

set_stat("specialRange", 150)
FireFxCalls = {}
SimulateProjectileCreation("ProjectileAxeBlock2", 74, "AxeSwipeUpper_Apollo")
SimulateProjectileCreation("ProjectileAxeSpecial", 75, "AxeSwipeUpper", {})
SimulateProjectileCreation("ProjectileAxeSpecial", 76, "unrelated")
VerifyStartFxAttempts(0)
SimulateProjectileCreation("ProjectileAxeSpecial", 77, "AxeSwipeUpper")
VerifyStartFxAttempts(1)
VisualTick(true)
VisualTick(true)
VerifyStartFxAttempts(2)
assert(#FireFxCalls == 1 and FireFxCalls[1][1] == 77
  and FireFxCalls[1][2] == "AxeSwipeUpper" and FireFxCalls[1][3] == 1.5)
VisualTick(false)
SimulateProjectileCreation("ProjectileAxeSpecial", 78, "AxeSwipeUpper_Apollo")
VerifyStartFxAttempts(3)

set_stat("specialRange")
VisualTick(true)
VerifyStartFxAttempts(3)
assert(#FireFxCalls == 1)

set_stat("specialRange", 150)
FireFxCalls = {}
VisualTick(true)
SimulatePostFire("WeaponAxeDash")
SimulateProjectileCreation("ProjectileDaggerBackstab", 81, "DaggerSwipe_Apollo")
SimulateProjectileCreation("ProjectileSuitCharged_Stage2", 82, "SuitPunchLarge_Base")
SimulateProjectileCreation("ProjectileSuit", 83, "SuitPunch_Apollo")
SimulateProjectileCreation("ProjectileDaggerExecuteMorrigan", 84, "DaggerSwipe_Apollo")
assert(#FireFxCalls == 4 and FireFxCalls[1][2] == "AxeSwipeUpper_Apollo" and FireFxCalls[1][3] == 2)
assert(FireFxCalls[2][1] == 81 and FireFxCalls[2][3] == 2)
assert(FireFxCalls[3][1] == 82 and FireFxCalls[3][3] == 2)
assert(FireFxCalls[4][1] == 83 and FireFxCalls[4][3] == 2)

SimulateProjectileCreation("ProjectileStaffDash", 85, "StaffComboAttack1Dash")
SimulateProjectileCreation("ProjectileDaggerThrow", 86, "DaggerThrowMorrigan_Apollo")
SimulateProjectileCreation("ProjectileDaggerThrowCharged", 87, "DaggerProjectileFx_Pan_Apollo")
SimulateProjectileCreation("ProjectileThrowCharged", 88, "LobSpecialFx_Persephone")
SimulateProjectileCreation("ProjectileDaggerThrowCharged", 89, "DaggerProjectileFxTrail")
assert(#FireFxCalls == 8)
assert(FireFxCalls[5][1] == 85 and FireFxCalls[5][3] == 2)
for i = 6, 8 do assert(FireFxCalls[i][3] == 1.5) end
assert(#ProjectileScaleCalls == 0)

TestHelAspect = true
SimulateProjectileCreation("ProjectileLobGunRift", 94, "LobSpecialFx_Hel")
SimulateProjectileCreation("ProjectileThrowCharged", 95, "LobSpecialFx_Hel", { ObjectId = 909 })
assert(#ProjectileScaleCalls == 0)
SimulateProjectileCreation("ProjectileThrowCharged", 96, "LobSpecialFx_Hel")
SimulateProjectileCreation("ProjectileThrowCharged", 97, "LobSpecialFx_Hel")
VisualTick(true)
assert(#ProjectileScaleCalls == 2)
for i, args in ipairs(ProjectileScaleCalls) do
  assert(args.Id == 95 + i and args.Fraction == 1.5 and args.Duration == 0)
end
local helLua = { Name = "ProjectileThrowCharged", WeaponName = "WeaponLobSpecial",
  Id = CurrentRun.Hero.ObjectId, ScaleMultiplier = 1.2 }
assert(CreateProjectileFromUnit(helLua) == helLua)
TestHelAspect = false

FireFxCalls = {}
SimulateProjectileCreation("ProjectileStaffBall", 101, "StaffBallProjectileIn_Anubis")
SimulateProjectileCreation("ProjectileStaffBallCharged", 102, "StaffBallProjectileChargedIn")
SimulateProjectileCreation("ProjectileStaffBallCharged", 103, "StaffBallProjectileCharged_Apollo")
VisualTick(true)
assert(#FireFxCalls == 3)
for i, call in ipairs(FireFxCalls) do assert(call[1] == 100 + i and call[3] == 1.5) end

FireFxCalls = {}
SimulateProjectileCreation("ProjectileSwing5", 104, { "StaffTerrainCircleA", "StaffTerrainCircleB" })
assert(#FireFxCalls == 2)
ReplaceProjectileVisuals(104, { "StaffTerrainCircleD_Apollo" })
VisualTick(true)
VisualTick(true)
assert(#FireFxCalls == 3 and FireFxCalls[3][2] == "StaffTerrainCircleD_Apollo")
for _, call in ipairs(FireFxCalls) do assert(call[1] == 104 and call[3] == 2) end

FireFxCalls = {}
SimulateProjectileCreation("ProjectileSuitRangedChargedSplit", 105, "SuitRocketTravel")
SimulateProjectileCreation("ProjectileSuitRangedGuided", 106, "SuitRocketExplosion_Apollo")
for _ = 1, 70 do VisualTick(true) end
assert(#FireFxCalls == 0)
ReplaceProjectileVisuals(105, "SuitRocketExplosion")
VisualTick(true)
VisualTick(true)
assert(#FireFxCalls == 1 and FireFxCalls[1][1] == 105 and FireFxCalls[1][3] == 1.5)
ReplaceProjectileVisuals(106, nil)

CheckWeapon("WeaponSuitDash", "BlastRadiusMultiplier", 2.4)
CheckProjectile("WeaponSuitDash", "BlastStartRadius", 660)
CheckProjectile("WeaponSuitDash", "BlastSpeed", 3000)
ResetWeapon({ Name = "WeaponSuitDash", DestinationId = CurrentRun.Hero.ObjectId })
ApplyProjectilePropertyChanges({ WeaponSuitDash = true })
CheckProjectile("WeaponSuitDash", "BlastStartRadius", 660)
CheckProjectile("WeaponSuitDash", "BlastSpeed", 3000)

local victim = { ObjectId = 99 }
local pull = { Radius = 500, RadiusEx = 900, PlayerDistance = 400, ScaleY = 0.55,
  PullVfx = "AnubisVacuumFxFront_Base", ExPullVfx = "AnubisExVacuumFxFront_Apollo" }
local trigger = { SourceWeapon = "WeaponStaffBall" }
local pulled, gap, fx, tail = CheckStaffProjectilePull(victim, pull, trigger, 42)
assert(pulled.Radius == 750 and pulled.RadiusEx == 1350 and gap == nil and tail == 42)
assert(pull.Radius == 500 and pull.RadiusEx == 900 and pull.PlayerDistance == 400 and pull.ScaleY == 0.55)
assert(fx.Name == pull.PullVfx and fx.DestinationId == 99 and fx.Scale == 1.875)
trigger.Ex = true
pulled, gap, fx = CheckStaffProjectilePull(victim, pull, trigger)
assert(fx.Name == pull.ExPullVfx and fx.Scale == 1.875)
trigger.SourceWeapon = "WeaponStaffSwing5"
pulled, gap, fx = CheckStaffProjectilePull(victim, pull, trigger)
assert(pulled == pull and fx.Scale == 1.25)
trigger.SourceWeapon, trigger.Fail = "WeaponStaffBall", true
assert(not pcall(CheckStaffProjectilePull, victim, pull, trigger))
assert(CreateAnimation({ Name = pull.PullVfx, Scale = 1.25 }).Scale == 1.25)
CheckProjectile("WeaponSkullImpulse", "BlastStartRadius", 140)

local native = { Name = "HammerAxeNova", Id = CurrentRun.Hero.ObjectId,
  BlastRadiusModifier = 1.25, DamageMultiplier = 1.7 }
local scaled, gap, tail = CreateProjectileFromUnit(native, 55)
assert(gap == nil and tail == 55 and scaled.BlastRadiusModifier == 2.5)
assert(scaled.DamageMultiplier == 1.7 and native.BlastRadiusModifier == 1.25)
native.WeaponName = "WeaponAxeSpin"
assert(CreateProjectileFromUnit(native) == native)
native.WeaponName = nil
native.Name = "WomboStrike"
assert(CreateProjectileFromUnit(native) == native)

local wave = { Name = "ProjectileThrowCharged", WeaponName = "WeaponLobSpecial",
  Id = CurrentRun.Hero.ObjectId, ScaleMultiplier = 1.2, Angle = 90 }
local scaledWave = CreateProjectileFromUnit(wave)
assert(math.abs(scaledWave.ScaleMultiplier - 1.8) < 0.0001 and wave.ScaleMultiplier == 1.2)
assert(scaledWave.Angle == 90 and scaledWave.WeaponName == "WeaponLobSpecial")
wave.Name = "ProjectileThrowBlink"
assert(CreateProjectileFromUnit(wave) == wave)
wave.Name = "ProjectileThrowCharged"
wave.Id = 999
assert(CreateProjectileFromUnit(wave) == wave)

assert(set_stat("castDuration", 5).locked)
local attack = { Name = "WeaponSuit", ManaCost = 20, RequiredMana = 30 }
assert(GetManaCost(attack) == 10 and GetManaCost(attack, true) == 15)
assert(GetManaCost(attack, false, { ManaCostOverride = 5 }) == 3)
assert(GetManaCost({ Name = "WeaponSpellMeteor", ManaCost = 10 }) == 10)
assert(GetManaSpendCost() == 55 and GetManaReservationCost() == 20)
assert(ManaRefreshes == 1)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.3)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true, Hero = {} }) == 0.42)
CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 1)
CheckWeapon("WeaponSuit2", "ProjectileScaleMultiplier", 2)
CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.5)
CheckWeapon("WeaponSkullImpulse", "BlastRadiusMultiplier", 1.5)
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 210)
CheckProjectile("WeaponSkullImpulse", "BlastStartRadius", 140)
assert(GetWeaponDataValue({ WeaponName = "WeaponSuit", Property = "FireSound" }) == "Base")

EquipBoons()
CheckWeapon("WeaponBlink", "ClipRegenInterval", 0.74)
CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 2.5)
CheckWeapon("WeaponSuit2", "ProjectileScaleMultiplier", 3.5)
CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.8)
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 252)
rebuildFault = true
local rebuilt = pcall(OrderAndApplyPropertyChanges)
rebuildFault = false
assert(not rebuilt, "fixture must exercise the native rebuild failure path")
CheckWeapon("WeaponBlink", "ClipRegenInterval", 0.74)
CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 2.5)
CheckWeapon("WeaponSuit2", "ProjectileScaleMultiplier", 3.5)
CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.8)
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 252)
SwapSpecialProjectile("Alternate")
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 180)
SwapSpecialProjectile("ProjectileThrowBlink")
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 252)

emit("unlock_attack", set_stat("attackRange"))
emit("unlock_dash", set_stat("dashInterval"))
CheckProjectile("WeaponSuitDash", "BlastStartRadius", 330)
CheckProjectile("WeaponSuitDash", "BlastSpeed", 3000)
CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 1.25)
CheckWeapon("WeaponSuit2", "ProjectileScaleMultiplier", 1.75)
CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.8)
CheckWeapon("WeaponBlink", "ClipRegenInterval", 0.592)

assert(set_stat("manaCost", 0).locked)
assert(not set_stat("enemyProjectileSpeed").locked)
assert(GetManaCost({ Name = "WeaponSuit", ManaCost = 20 }) == 0)
assert(GetTotalHeroTraitValue("CastDurationMultiplier", { IsMultiplier = true }) == 5 / 3)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
CheckProjectile("WeaponCast", "FuseStart", 5)

assert(not set_stat("castDuration").locked)
CheckProjectile("WeaponCast", "FuseStart", 3)
SwapSpecialProjectile("Alternate")
SwapSpecialProjectile("ProjectileThrowBlink")
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 252)

send("disable_all", {})
assert(GetManaCost({ Name = "WeaponSuit", ManaCost = 20 }) == 20 and ManaRefreshes == 3)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.2)
CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 168)

-- Editing applies without a lock. Editing an existing lock updates the target.
state = send("set_stat", { stat = "attackRange", value = 200 })
emit("unlocked_attack_200", state.stats.attackRange)
CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 2.5)

send("set_stat", { stat = "manaCost", value = 80.1234 })
state = send("set_stat", { stat = "manaCost", locked = true })
emit("mana_lock_80", state.stats.manaCost)
state = send("set_stat", { stat = "manaCost", value = 40 })
emit("mana_lock_40", state.stats.manaCost)

assert(set_stat("enemyProjectileSpeed", 50).locked)
state = send("set_stat", { stat = "enemyProjectileSpeed", locked = false, preserveValue = true })
emit("proj_preserve_50", state.stats.enemyProjectileSpeed)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.5)

CurrentRun = ShallowCopyTable(CurrentRun)
MapState = { EquippedWeapons = MapState.EquippedWeapons }
EquipBoons()
UpdateTimers(0)
CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 1.25)
assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
assert(GetManaCost({ Name = "WeaponSuit", ManaCost = 20 }) == 8)
state = send("status", { includeCatalogs = false })
emit("after_reload", state.stats)

assert(set_stat("attackRange", 150).locked)
local restores, refreshes = 0, ManaRefreshes
SetWeaponProperty = function() restores = restores + 1; error("partial weapon restore") end
local ok, message = pcall(send, "cleanup", {})
assert(not ok and tostring(message):find("MGT_OUTCOME_UNKNOWN", 1, true))
assert(restores == 1 and not M.statRuntime.attackRange and not M.statRuntime.manaCost)
assert(not M.guardWrapper and not next(M.hooks), "weapon failure leaked unrelated locks")
assert(send("disable_all").runtimeOutcomeUnknown and restores == 1 and ManaRefreshes == refreshes)
"""


def check_combat_stats(observe):
    snapshots = observe(COMBAT_SCRIPT)

    initial = snapshots["initial"]
    targets = {
        "dashInterval": 0.74,
        "attackRange": 100,
        "specialRange": 100,
        "manaCost": 100,
        "enemyProjectileSpeed": 42,
    }
    for stat, expected in targets.items():
        assert initial["statAvailable"][stat] is True
        assert abs(initial["stats"][stat]["value"] - expected) < 0.0001
        assert initial["stats"][stat]["locked"] is False

    assert snapshots["proj_locked"] == {"value": 42, "target": 42, "locked": True}
    assert snapshots["proj_unlocked"] == {"value": 42, "locked": False}
    assert snapshots["locked_targets"] == {
        stat: {"value": target, "target": target, "locked": True}
        for stat, target in {
            "dashInterval": 0.74,
            "attackRange": 200,
            "specialRange": 150,
            "manaCost": 50,
            "enemyProjectileSpeed": 30,
        }.items()
    }
    assert snapshots["unlock_attack"] == {"value": 100, "locked": False}
    assert snapshots["unlock_dash"] == {"value": 0.592, "locked": False}
    assert snapshots["unlocked_attack_200"] == {"value": 200, "locked": False}
    assert snapshots["mana_lock_80"] == {"value": 80.1234, "target": 80.1234, "locked": True}
    assert snapshots["mana_lock_40"] == {"value": 40, "target": 40, "locked": True}
    assert snapshots["proj_preserve_50"] == {"value": 50, "locked": False}
    assert snapshots["after_reload"]["attackRange"] == {"value": 100, "locked": False}
    assert snapshots["after_reload"]["manaCost"] == {"value": 40, "target": 40, "locked": True}


CAST_SCRIPT = r"""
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

local restores = 0
SetProjectileProperty = function() restores = restores + 1; error("partial radius restore") end
local ok, message = pcall(send, "disable_all", {})
assert(not ok and tostring(message):find("MGT_OUTCOME_UNKNOWN", 1, true))
assert(restores == 1 and not M.statRuntime.castRadius and not M.statRuntime.castDuration)
assert(not M.guardWrapper and not next(M.hooks), "radius failure leaked unrelated locks")
assert(send("cleanup").runtimeOutcomeUnknown and restores == 1)
"""


def check_cast_stats(observe):
    snapshots = observe(CAST_SCRIPT)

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


NULLABLE_SCRIPT = r"""
UpdateHealthUI = function() end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
GetHeroMaxAvailableMana = function()
  return math.max(0, CurrentRun.Hero.MaxMana - (CurrentRun.Hero.ReservedMana or 0))
end
GetWeaponData = function() return {} end
GetManaSpendCost = function() return 20 end

local M = __MacGamingTrainerV1
local function emit(label)
  print(label .. "\t" .. M.json(M.dispatch("status", { includeCatalogs = false })))
end

CurrentRun.Hero.Traits = { { Slot = "Spell", PreEquipWeapons = { "HexWeapon" } } }
emit("first")

CurrentRun.Hero.Traits = {}
emit("raw")

local observedRun = CurrentRun
CurrentRun.Hero.Health = 77
CurrentRun.Hero.HealthBuffer = 12
CurrentRun.SpellCharge = 19
GameState.Resources.Money = 21
emit("live")

CurrentRun.Hero.ObjectId = nil
emit("unbound")

CurrentRun = nil
CurrentHubRoom = {}
emit("hub")

CurrentHubRoom = nil
emit("menu")

CurrentRun = observedRun
CurrentRun.Hero.ObjectId = 2
CurrentRun.Hero.Health = 0
CurrentRun.Hero.Mana = 0
CurrentRun.Hero.HealthBuffer = nil
CurrentRun.SpellCharge = 0
CurrentRun.NumRerolls = 0
GameState.Resources.Money = nil
emit("zero")

CurrentRun.Hero.Mana = nil
CurrentRun.Hero.MaxMana = nil
CurrentRun.SpellCharge = nil
emit("sparse")
"""

def check_nullable_runtime_observation(observe):
    snapshots = observe(NULLABLE_SCRIPT)

    hero_metrics = ("health", "maxHealth", "mana", "maxMana", "availableMana", "totalMaxMana",
                    "armor", "spellCharge", "spellChargeCost")

    first = snapshots["first"]
    assert first["spellChargeCost"] == 20
    assert "boons" not in first and "rewards" not in first

    raw = snapshots["raw"]
    assert "spellChargeCost" in raw and raw["spellChargeCost"] is None, "absent Hex omitted its nullable cost"
    assert "boons" not in raw and "rewards" not in raw
    assert "nextRoomReward" not in raw and "nextOccurrenceTarget" not in raw
    assert isinstance(raw["worldActions"], dict) and isinstance(raw["worldActions"].get("exits"), list)
    assert "lastAction" in raw and raw["lastAction"] is None
    assert "currentRunTraitsReason" in raw

    live = snapshots["live"]
    assert live["health"] == 77 and live["armor"] == 12 and live["spellCharge"] == 19

    unbound = snapshots["unbound"]
    assert {key: unbound[key] for key in hero_metrics} == dict.fromkeys(hero_metrics)
    assert not unbound["capabilities"]["setHealth"] and not unbound["capabilities"]["setSpellCharge"]
    assert unbound["rerolls"] == live["rerolls"] and unbound["money"] == 21, (
        "retiring Hero must not invalidate independently owned run/inventory values"
    )

    hub = snapshots["hub"]
    assert all(hub[key] is None for key in (*hero_metrics, "rerolls"))
    assert hub["money"] == 21 and hub["capabilities"]["setResource"]

    menu = snapshots["menu"]
    assert menu["money"] is None and not menu["capabilities"]["setResource"]

    zero = snapshots["zero"]
    assert all(zero[key] == 0 for key in ("health", "mana", "armor", "spellCharge", "rerolls", "money"))
    assert zero["maxHealth"] == 100 and zero["availableMana"] == 50

    sparse = snapshots["sparse"]
    assert all(sparse[key] is None for key in ("mana", "maxMana", "availableMana", "totalMaxMana", "spellCharge"))
    assert sparse["health"] == 0 and sparse["armor"] == 0 and sparse["rerolls"] == 0


VITAL_SCRIPT = r"""
UpdateHealthUI = function() end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
GetHeroMaxAvailableMana = function()
  return math.max(0, CurrentRun.Hero.MaxMana - (CurrentRun.Hero.ReservedMana or 0))
end
GetWeaponData = function() return {} end
GetManaSpendCost = function() return 20 end
Damage = function(hero, args)
  hero.Health = math.max(args.MinHealth or 0, hero.Health - args.DamageAmount)
end
SacrificeHealth = function() end
GetHeroTraitValues = GetHeroTraitValues or function() return {} end
ShallowCopyTable = ShallowCopyTable or function(t) return t end
MergeTables = MergeTables or function(a) return a end
ApplyEffect = ApplyEffect or function() end
ChargeSpell = ChargeSpell or function() end
EmptyWeaponCharge = function() end
GetManaCost = GetManaCost or function() return 1 end
CheckClearCastManaRefund = function() end
CheckOverTimeManaRefund = function() end
IsEmpty = IsEmpty or function(value) return next(value) == nil end
CreateAnimation = CreateAnimation or function() end
HeraManaRestoreEligible = function() return false end
ClearCastRestoreEligible = function() return false end
GetHeroTrait = GetHeroTrait or function() end
CallFunctionName = CallFunctionName or function(name, ...) return _G[name](...) end
thread = thread or function(fn, ...) return fn(...) end
CheckOnManaSpendPowers = function() end
killTaggedThreads = function() end
ManaRegen = function() end
HeroHasTrait = HeroHasTrait or function() return false end
ReserveMana = function() end
ChaosManaDrainPresentation = function() end
ManaDelta = function(delta) CurrentRun.Hero.Mana = CurrentRun.Hero.Mana + delta end

local M = __MacGamingTrainerV1
local function send(command, params)
  return M.dispatch(command, params or {})
end
local function observe()
  return send("status", { includeCatalogs = false })
end

observe()
for _, pair in ipairs({ { "health", "infiniteHealth" }, { "mana", "infiniteMana" } }) do
  local vital, feature = pair[1], pair[2]
  for _, lock_first in ipairs({ true, false }) do
    send("set_vital", { vital = vital, field = "current", value = 31 })
    local state
    if lock_first then
      send("lock_vital", { vital = vital, locked = true })
      state = send("set_feature", { feature = feature, value = true })
    else
      send("set_feature", { feature = feature, value = true })
      state = send("lock_vital", { vital = vital, locked = true })
    end
    assert(state[vital .. "Locked"] and state.activeFeatures[feature])
    UpdateTimers(0)
    local captured = observe()[vital]
    local expected = 31
    assert(captured == expected, vital .. " lock_first=" .. tostring(lock_first) .. " got " .. tostring(captured))

    state = send("set_vital", { vital = vital, field = "current", value = 19 })
    assert(state[vital] == 19)
    if vital == "health" then
      Damage(CurrentRun.Hero, { DamageAmount = 8 })
      assert(CurrentRun.Hero.Health == 19)
    else
      ManaDelta(-8)
      assert(CurrentRun.Hero.Mana == 19)
    end
    UpdateTimers(0)
    assert(observe()[vital] == 19, "timer did not reapply the fixed target")

    if lock_first then
      state = send("set_feature", { feature = feature, value = false })
      assert(state[vital .. "Locked"] and not state.activeFeatures[feature] and state[vital] == 19)
      send("lock_vital", { vital = vital, locked = false })
    else
      state = send("lock_vital", { vital = vital, locked = false })
      assert(not state[vital .. "Locked"] and state.activeFeatures[feature])
      send("set_feature", { feature = feature, value = false })
    end
  end
end

-- Clamping against native maxHealth and updating maxHealth clamps the target.
send("lock_vital", { vital = "health", locked = true })
local clamped = send("set_vital", { vital = "health", field = "current", value = 200 })
assert(clamped.health == 100, "requested 200 overwrote native clamped health 100")
clamped = send("set_vital", { vital = "health", field = "max", value = 40 })
assert(clamped.health == 40 and clamped.maxHealth == 40)
UpdateTimers(0)
assert(observe().health == 40)

-- Clamping against available mana when ReservedMana is active, including dynamic changes.
CurrentRun.Hero.Mana = 30
CurrentRun.Hero.ReservedMana = 20
send("lock_vital", { vital = "mana", locked = true })
local mana = send("set_vital", { vital = "mana", field = "current", value = 100 })
assert(mana.mana == 30 and mana.availableMana == 30)
mana = send("set_vital", { vital = "mana", field = "max", value = 25 })
assert(mana.mana == 5 and mana.availableMana == 5)

CurrentRun.Hero.ReservedMana = 24
UpdateTimers(0)
assert(observe().mana == 1, "increasing ReservedMana did not lower attainable mana lock")
"""

def check_vital_lock_observation(run):
    run(VITAL_SCRIPT)


RELATIVE_SPEEDS = r"""
local speed = initial
local velocity = {SelfVelocity = initial, SelfVelocityCap = initial * 2}
local period = 100 / initial
local weapon = stat == "dashSpeed" and "WeaponBlink" or "WeaponSprint"
local readable, writes = true, 0
CurrentRun.Hero.Weapons = { TestWeapon = true }
WeaponSets = {HeroPrimarySecondaryWeapons = {"TestWeapon"}}
WeaponData = {DefaultWeaponValues = {DefaultSpeedPropertyChanges = {{WeaponProperty = "Cooldown"}}}}
function GetEquippedWeapon() return "TestWeapon" end
function GetLuaWeaponSpeedMultiplier(name)
  assert(name == "TestWeapon")
  if readable then return period end
end
function ApplyUnitPropertyChanges(unit, changes, _, undo)
  assert(unit == CurrentRun.Hero and #changes == 1 and changes[1].ChangeType == "Multiply")
  local factor = changes[1].ChangeValue
  writes = writes + 1
  period = period * (undo and 1 / factor or factor)
end
function GetBaseDataValue(args)
  if readable then return 100 end
end
function GetUnitDataValue(args)
  assert(args.Property == "Speed")
  return speed
end
function SetUnitProperty(args)
  assert(args.Property == "Speed" and args.ValueChangeType == "Multiply")
  writes = writes + 1
  speed = speed * args.Value
end
function GetWeaponDataValue(args)
  if args.WeaponName == weapon then return velocity[args.Property] end
end
function SetWeaponProperty(args)
  assert(args.WeaponName == weapon and args.ValueChangeType == "Multiply")
  writes = writes + 1
  velocity[args.Property] = velocity[args.Property] * args.Value
end
local function near(actual, expected)
  assert(type(actual) == "number" and math.abs(actual - expected) < 0.00001,
    stat .. ": expected " .. expected .. ", got " .. tostring(actual))
end
local function edit(params)
  params.stat, params.includeCatalogs = stat, false
  return M.dispatch("set_stat", params).stats[stat]
end
local function status()
  return M.dispatch("status", {includeCatalogs=false}).stats[stat]
end
local function check(row, effective, value, locked)
  if stat == "moveSpeed" then
    near(speed, effective)
  elseif stat == "attackSpeed" then
    near(period, 100 / effective)
  else
    near(velocity.SelfVelocity, effective)
    near(velocity.SelfVelocityCap, effective * 2)
  end
  assert(row.locked == locked)
  assert(row.target == (locked and value or nil))
  near(row.value, value)
  near(row.observedPercent, effective)
end
local before = status()
check(edit({locked=true}), initial, 100, true)
check(before, initial, 100, false)
check(edit({locked=true}), initial, 100, true)
check(edit({locked=false, preserveValue=true}), initial, 100, false)
check(edit({locked=false}), initial, 100, false)
check(edit({value=150}), initial * 1.5, 150, false)
check(edit({locked=true}), initial * 1.5, 150, true)
check(edit({locked=false, preserveValue=true}), initial * 1.5, 150, false)
check(edit({locked=true}), initial * 1.5, 150, true)
check(edit({locked=false}), initial, 100, false)
if stat == "moveSpeed" and initial == 130 then
  check(edit({value=130}), 169, 130, false)
  check(edit({locked=false}), 130, 100, false)
end
local oldWrites = writes
readable = false
assert(status().observedPercent == nil and status().value == nil)
assert(not pcall(edit, {locked=true}))
assert(writes == oldWrites and not status().locked)
readable = true
check(edit({locked=true, value=150}), initial * 1.5, 150, true)
readable = false
assert(status().observedPercent == nil and status().target == 150)
assert(not pcall(edit, {locked=true}))
readable = true
check(status(), initial * 1.5, 150, true)
if stat == "moveSpeed" and initial == 130 then
  CurrentRun.CurrentRoom = {}
  CurrentRun.Hero = copy(CurrentRun.Hero)
  CurrentRun.Hero.ObjectId, speed = 2, 80
  UpdateTimers(0)
  check(status(), 120, 150, true)
  UpdateTimers(0)
  check(edit({locked=true}), 120, 150, true)
  check(edit({locked=false}), 80, 100, false)

  -- A failed native return after changing the speed must not trigger replay.
  local apply = SetUnitProperty
  SetUnitProperty = function(args) apply(args); error("lost native reply") end
  local count = writes
  assert(not pcall(edit, {locked=true, value=150}))
  assert(M.dispatch("status", {includeCatalogs=false}).runtimeOutcomeUnknown)
  UpdateTimers(0)
  assert(not pcall(edit, {locked=true}) and writes == count + 1)
  near(speed, 120)
end
"""

def check_relative_locks(run, subtest):
    for stat, initial in (("moveSpeed", 130), ("sprintSpeed", 120), ("dashSpeed", 120),
                          ("attackSpeed", 125), ("moveSpeed", 65)):
        with subtest(stat=stat, initial=initial):
            run(f'local stat, initial = "{stat}", {initial}\n' + RELATIVE_SPEEDS)

class ResidentObservationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.command = [require_lua52("resident observation and lock contracts"), "-",
                       ROOT / "Modules/hades2/runtime/hades.lua", RESIDENT_DISPATCH_CONTRACT]
        cls.fixture = HARNESS[:HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]

    def run_case(self, source, *, capture_output=False):
        # A separate Lua VM per case (including each relative-lock variant)
        # keeps native state, fault evidence and timeout behavior independent.
        return subprocess.run(self.command, input=self.fixture + "\n" + source, text=True,
                              capture_output=capture_output, check=True, timeout=10)

    def observe(self, source):
        snapshots = {}
        for line in self.run_case(source, capture_output=True).stdout.splitlines():
            if "\t" in line:
                label, payload = line.split("\t", 1)
                snapshots[label] = json.loads(payload)
        return snapshots

    def test_combat_stats(self):
        check_combat_stats(self.observe)
        print("hades2_combat_stats_ok")

    def test_cast_stats(self):
        check_cast_stats(self.observe)
        print("hades2_cast_stats_ok")

    def test_nullable_runtime_observation(self):
        check_nullable_runtime_observation(self.observe)
        print("hades2_nullable_runtime_observation_ok")

    def test_vital_lock_observation(self):
        check_vital_lock_observation(self.run_case)
        print("hades2_vital_lock_observation_ok")

    def test_relative_locks(self):
        check_relative_locks(self.run_case, self.subTest)


if __name__ == "__main__":
    unittest.main()
