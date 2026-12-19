"""Exercise observed locks through native weapon rebuilds and shared trait getters."""

# ruff: noqa: E402

import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from games.hades2 import resident_session
from games.hades2.adapter import Hades2Adapter
from games.hades2.resident_session import Hades2ResidentSession
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

NATIVE_COMBAT = """
MapState.EquippedWeapons = {
  WeaponCast = true, WeaponBlink = true, WeaponSuit = true, WeaponSuit2 = true,
  WeaponLobSpecial = true, WeaponSkullImpulse = true,
  WeaponAxe = true, WeaponAxe2 = true, WeaponAxe3 = true, WeaponDagger = true,
  WeaponAxeSpecial = true, WeaponAxeSpecialSwing = true, WeaponAxeDash = true, WeaponDagger5 = true,
  WeaponSuitDash = true, WeaponSuitCharged = true, WeaponSuitRanged = true, WeaponDaggerThrow = true, WeaponStaffDash = true, WeaponStaffBall = true, WeaponStaffSwing5 = true,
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
    -- The fixture supplies a fresh set of visual instances per tick.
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
"""


def test_combat_stats():
    with tempfile.TemporaryDirectory(prefix="mgt-combat-stats-") as temporary, patch.object(
        resident_session, "localize_catalog", side_effect=lambda payload: payload
    ):
        transport = LuaObservationTransport()
        try:
            transport.evaluate(NATIVE_COMBAT)
            adapter = Hades2Adapter(
                context=hades2_adapter_context(Path(temporary)),
                resident_session=Hades2ResidentSession(transport, bootstrap=""),
                time_warp_controller=FakeTimeWarpController(),
            )

            def set_stat(stat, value=None):
                params = {"stat": stat, "locked": value is not None}
                if value is not None:
                    params["value"] = value
                return adapter.execute("set_stat", params)["stats"][stat]

            state = adapter.execute("status", {})
            targets = {"dashInterval": 0.74, "attackRange": 100, "specialRange": 100,
                       "manaCost": 100, "enemyProjectileSpeed": 42}
            for stat, expected in targets.items():
                assert state["statAvailable"][stat] is True
                assert abs(state["stats"][stat]["value"] - expected) < 0.0001
                assert state["stats"][stat]["locked"] is False

            # This speed overrides the existing coefficient, unlike the relative hero speeds.
            projectile = "enemyProjectileSpeed"
            locked = adapter.execute("set_stat", {"stat": projectile, "locked": True})
            assert locked["stats"][projectile] == {"value": 42, "target": 42, "locked": True}
            transport.evaluate('assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)')
            assert set_stat(projectile, 100)["target"] == 100
            transport.evaluate('assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 1)')
            assert set_stat(projectile) == {"value": 42, "locked": False}
            transport.evaluate('assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)')

            targets = {"dashInterval": 0.74, "attackRange": 200, "specialRange": 150,
                       "manaCost": 50, "enemyProjectileSpeed": 30}
            for stat, target in targets.items():
                assert set_stat(stat, target) == {"value": target, "target": target, "locked": True}
            assert adapter.preferences["statLocks"] == targets
            transport.evaluate("""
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
            """)
            set_stat("attackRange", 100)
            transport.evaluate('SimulatePostFire("WeaponAxe"); assert(#FireFxCalls == 4)')
            set_stat("attackRange", 200)
            transport.evaluate("""
                FireFxCalls = {}
                SimulatePostFire("WeaponAxeSpecial", {})
                SimulatePostFire("WeaponAxeSpecialSwing")
                SimulatePostFire("WeaponAxeSpecial")
                assert(#FireFxCalls == 1 and FireFxCalls[1][2] == "AxeSpinDouble"
                  and FireFxCalls[1][3] == 1.5)
            """)
            set_stat("attackRange")
            transport.evaluate("""
                SetAxeSpecialFireFx("AxeSwipeUpper_Apollo")
                SimulatePostFire("WeaponAxe")
                SimulatePostFire("WeaponAxeSpecial")
                assert(#FireFxCalls == 2 and FireFxCalls[2][2] == "AxeSwipeUpper_Apollo"
                  and FireFxCalls[2][3] == 1.5)
                SetAxeSpecialFireFx("null")
                SimulatePostFire("WeaponAxeSpecial")
                assert(#FireFxCalls == 2)
            """)
            set_stat("attackRange", 200)
            set_stat("specialRange", 100)
            transport.evaluate("""
                SetAxeSpecialFireFx("AxeSpinDouble")
                SimulatePostFire("WeaponAxeSpecial")
                SimulatePostFire("WeaponAxe")
                assert(#FireFxCalls == 3 and FireFxCalls[3][2] == "AxeSwipe1" and FireFxCalls[3][3] == 2)
            """)
            set_stat("specialRange", 150)
            transport.evaluate("""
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
            """)
            set_stat("specialRange")
            transport.evaluate("""
                VisualTick(true)
                VerifyStartFxAttempts(3)
                assert(#FireFxCalls == 1)
            """)
            set_stat("specialRange", 150)
            transport.evaluate("""
                FireFxCalls = {}
                VisualTick(true)
                SimulatePostFire("WeaponAxeDash")
                SimulateProjectileCreation("ProjectileDaggerBackstab", 81, "DaggerSwipe_Apollo")
                SimulateProjectileCreation("ProjectileSuitCharged_Stage2", 82, "SuitPunchLarge_Base")
                SimulateProjectileCreation("ProjectileSuit", 83, "SuitPunch_Apollo")
                SimulateProjectileCreation("ProjectileDaggerExecuteMorrigan", 84, "DaggerSwipe_Apollo")
                assert(#FireFxCalls == 4 and FireFxCalls[1][2] == "AxeSwipeUpper_Apollo"
                  and FireFxCalls[1][3] == 2)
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
                assert(pull.Radius == 500 and pull.RadiusEx == 900 and pulled.PlayerDistance == 400 and pulled.ScaleY == 0.55)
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
            """)
            assert set_stat("castDuration", 5)["locked"] is True
            transport.evaluate("""
                local attack = { Name = "WeaponSuit", ManaCost = 20, RequiredMana = 30 }
                assert(GetManaCost(attack) == 10 and GetManaCost(attack, true) == 15)
                assert(GetManaCost(attack, false, { ManaCostOverride = 5 }) == 3)
                assert(GetManaCost({ Name = "WeaponSpellMeteor", ManaCost = 10 }) == 10)
                assert(GetManaSpendCost() == 55 and GetManaReservationCost() == 20)
                assert(ManaRefreshes == 1)
                assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.3)
                assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier",
                    { IsMultiplier = true, Hero = {} }) == 0.42)
                CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 1)
                CheckWeapon("WeaponSuit2", "ProjectileScaleMultiplier", 2)
                CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.5)
                CheckWeapon("WeaponSkullImpulse", "BlastRadiusMultiplier", 1.5)
                CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 210)
                CheckProjectile("WeaponSkullImpulse", "BlastStartRadius", 140)
                assert(GetWeaponDataValue({ WeaponName = "WeaponSuit", Property = "FireSound" }) == "Base")
            """)

            transport.evaluate("""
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
            """)
            assert set_stat("attackRange") == {"value": 100, "locked": False}
            assert set_stat("dashInterval") == {"value": 0.592, "locked": False}
            transport.evaluate("""
                CheckProjectile("WeaponSuitDash", "BlastStartRadius", 330)
                CheckProjectile("WeaponSuitDash", "BlastSpeed", 3000)
                CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 1.25)
                CheckWeapon("WeaponSuit2", "ProjectileScaleMultiplier", 1.75)
                CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.8)
                CheckWeapon("WeaponBlink", "ClipRegenInterval", 0.592)
            """)

            assert set_stat("manaCost", 0)["locked"] is True
            assert set_stat("enemyProjectileSpeed")["locked"] is False
            transport.evaluate("""
                assert(GetManaCost({ Name = "WeaponSuit", ManaCost = 20 }) == 0)
                assert(GetTotalHeroTraitValue("CastDurationMultiplier", { IsMultiplier = true }) == 5 / 3)
                assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
                CheckProjectile("WeaponCast", "FuseStart", 5)
            """)
            assert set_stat("castDuration")["locked"] is False
            transport.evaluate("""
                CheckProjectile("WeaponCast", "FuseStart", 3)
                SwapSpecialProjectile("Alternate")
                SwapSpecialProjectile("ProjectileThrowBlink")
                CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 252)
            """)
            adapter.execute("disable_all", {})
            transport.evaluate("""
                assert(GetManaCost({ Name = "WeaponSuit", ManaCost = 20 }) == 20 and ManaRefreshes == 3)
                assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
                CheckWeapon("WeaponLobSpecial", "BlastRadiusMultiplier", 1.2)
                CheckProjectile("WeaponLobSpecial", "BlastStartRadius", 168)
            """)
            assert not adapter.preferences["statLocks"]

            # Editing applies without a lock. Editing an existing lock
            # updates that saved target, and unlocking keeps the in-run value.
            state = adapter.execute("set_stat", {"stat": "attackRange", "value": 200})
            assert state["stats"]["attackRange"] == {"value": 200, "locked": False}
            transport.evaluate('CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 2.5)')
            assert not adapter.preferences["statLocks"]

            adapter.execute("set_stat", {"stat": "manaCost", "value": 80.1234})
            state = adapter.execute("set_stat", {"stat": "manaCost", "locked": True})
            assert state["stats"]["manaCost"] == {"value": 80.1234, "target": 80.1234, "locked": True}
            assert adapter.preferences["statLocks"] == {"manaCost": 80.1234}
            state = adapter.execute("set_stat", {"stat": "manaCost", "value": 40})
            assert state["stats"]["manaCost"] == {"value": 40, "target": 40, "locked": True}
            assert adapter.preferences["statLocks"] == {"manaCost": 40}

            assert set_stat("enemyProjectileSpeed", 50)["locked"] is True
            state = adapter.execute(
                "set_stat", {"stat": "enemyProjectileSpeed", "locked": False, "preserveValue": True}
            )
            assert state["stats"]["enemyProjectileSpeed"] == {"value": 50, "locked": False}
            assert adapter.preferences["statLocks"] == {"manaCost": 40}
            transport.evaluate("""
                assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.5)
                CurrentRun = ShallowCopyTable(CurrentRun)
                MapState = { EquippedWeapons = MapState.EquippedWeapons }
                EquipBoons()
                UpdateTimers(0)
                CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 1.25)
                assert(GetTotalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true }) == 0.42)
                assert(GetManaCost({ Name = "WeaponSuit", ManaCost = 20 }) == 8)
            """)
            state = adapter.observe_runtime()
            assert state["stats"]["attackRange"] == {"value": 100, "locked": False}
            assert state["stats"]["manaCost"] == {"value": 40, "target": 40, "locked": True}
            assert adapter.preferences["statLocks"] == {"manaCost": 40}
        finally:
            transport.close()


if __name__ == "__main__":
    test_combat_stats()
    print("hades2_combat_stats_ok")
