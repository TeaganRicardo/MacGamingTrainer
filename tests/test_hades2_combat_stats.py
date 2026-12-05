"""Exercise observed locks through native weapon rebuilds and shared trait getters."""

# ruff: noqa: E402

import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import resident_session
from games.hades2.adapter import Hades2Adapter
from games.hades2.resident_session import Hades2ResidentSession
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_resident_session_fakes import FakeTimeWarpController, hades2_adapter_context

NATIVE_COMBAT = """
MapState.EquippedWeapons = {
  WeaponCast = true, WeaponBlink = true, WeaponSuit = true, WeaponSuit2 = true,
  WeaponAxe = true, WeaponAxe2 = true, WeaponAxe3 = true,
  WeaponLobSpecial = true, WeaponSkullImpulse = true,
}
SessionState.PropertyChangeList = { ProjectileChanges = {} }
WeaponSetLookups = { HeroSpellWeapons = { WeaponSpellMeteor = true } }
WeaponSets = { LinkedWeaponUpgrades = {
  WeaponSuit = { "WeaponSuit2" },
  WeaponAxe = { "WeaponAxe2", "WeaponAxe3" },
  WeaponLobSpecial = { "WeaponSkullImpulse" },
} }
TraitData.ApolloWeaponBoon = { PropertyChanges = {
  { WeaponName = "WeaponSuit", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Add", ChangeValue = 0.75 },
  { WeaponName = "WeaponAxe", WeaponProperty = "ProjectileScaleMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponSuit", WeaponProperty = "FireSound", ChangeType = "Absolute", ChangeValue = "Apollo" },
} }
TraitData.ApolloSpecialBoon = { PropertyChanges = {
  { WeaponName = "WeaponLobSpecial", WeaponProperty = "BlastRadiusMultiplier", ChangeType = "Multiply", ChangeValue = 1.2 },
  { WeaponName = "WeaponLobSpecial", ProjectileName = "ProjectileThrowBlink", ProjectileProperty = "BlastStartRadius",
    ChangeType = "Multiply", ChangeValue = 1.2, ExcludeLinked = true },
} }
local weaponDefaults = {
  WeaponCast = { Projectile = "ProjectileCast" },
  WeaponBlink = { ClipRegenInterval = 0.74 },
  WeaponSuit = { ProjectileScaleMultiplier = 0.5, FireSound = "Base" },
  WeaponSuit2 = { ProjectileScaleMultiplier = 1 },
  WeaponAxe = { ProjectileScaleMultiplier = 1 },
  WeaponAxe2 = { ProjectileScaleMultiplier = 1 },
  WeaponAxe3 = { ProjectileScaleMultiplier = 1 },
  WeaponLobSpecial = { BlastRadiusMultiplier = 1, Projectile = "ProjectileThrowBlink" },
  WeaponSkullImpulse = { BlastRadiusMultiplier = 1, Projectile = "ProjectileSkullImpulse" },
}
local projectileDefaults = {
  ProjectileCast = { FuseStart = 3, Fuse = 3 },
  ProjectileThrowBlink = { BlastStartRadius = 140 },
  ProjectileSkullImpulse = { BlastStartRadius = 140 },
  Alternate = { BlastStartRadius = 180 },
}
local animationDefaults = {
  AxeSwipe1 = { Scale = 2.0 },
  AxeSwipe2 = { Scale = 2.0 },
  AxeSwipe1_Apollo = { Scale = 2.5 },
  AxeSwipe2_Apollo = { Scale = 2.5 },
  -- Distinct sentinel baselines keep control effects outside the sweep multiplier.
  AxeNova_Apollo = { Scale = 1.6 },
  AxeSwipeUpper_Apollo = { Scale = 1.4 },
  AxeSwipe2Spin_Apollo = { Scale = 1.8 },
}
local weapons = DeepCopyTable(weaponDefaults)
local projectiles = DeepCopyTable(projectileDefaults)
local createdAnimations = {}
local nativeCreateAnimation = function(args)
  local animation = DeepCopyTable(args)
  if animation.Scale == nil and animationDefaults[animation.Name] then
    animation.Scale = animationDefaults[animation.Name].Scale
  end
  createdAnimations[#createdAnimations + 1] = animation
  return #createdAnimations
end
CreateAnimation = nativeCreateAnimation
function LastCreatedAnimation() return createdAnimations[#createdAnimations] end
function IsNativeCreateAnimation() return CreateAnimation == nativeCreateAnimation end

function GetWeaponDataValue(args) return weapons[args.WeaponName][args.Property] end
function GetProjectileDataValue(args) return projectiles[weapons[args.WeaponName].Projectile][args.Property] end
function GetBaseDataValue(args)
  if args.Type == "Animation" then
    return animationDefaults[args.Name] and animationDefaults[args.Name][args.Property]
  end
  return projectileDefaults[args.Name][args.Property]
end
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
    for _, name in ipairs({ "WeaponAxe", "WeaponAxe2", "WeaponAxe3" }) do
      if not names or names[name] then
        nativeChange(name, "ProjectileScaleMultiplier", 1.2, "Multiply")
      end
    end
  end
  ApplyProjectilePropertyChanges(names)
end
function EquipBoons()
  apollo, hermes = true, true
  for _, name in ipairs({ "WeaponBlink", "WeaponSuit", "WeaponSuit2", "WeaponAxe", "WeaponAxe2", "WeaponAxe3", "WeaponLobSpecial" }) do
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
function CheckAnimation(name, expectedScale)
  local args = { Name = name, DestinationId = CurrentRun.Hero.ObjectId, OffsetX = 23, PlaySpeed = 0.8 }
  CreateAnimation(args)
  local actual = LastCreatedAnimation()
  assert(args.Scale == nil, "sweep scaling must not mutate the caller's animation arguments")
  assert(actual.Name == name and actual.OffsetX == 23 and actual.PlaySpeed == 0.8,
    "sweep scaling must preserve native animation identity and motion arguments")
  if expectedScale == nil then
    assert(actual.Scale == nil, name .. " should retain its native scale arguments")
  else
    assert(math.abs(actual.Scale - expectedScale) < 0.0001,
      name .. " scale " .. tostring(actual.Scale) .. " != " .. expectedScale)
  end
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

            targets = {"dashInterval": 0.74, "attackRange": 200, "specialRange": 150,
                       "manaCost": 50, "enemyProjectileSpeed": 30}
            for stat, target in targets.items():
                assert set_stat(stat, target) == {"value": target, "target": target, "locked": True}
            assert adapter.preferences["statLocks"] == targets
            transport.evaluate("""
                CheckAnimation("AxeSwipe1", 4)
                CheckAnimation("AxeSwipe2", 4)
                CheckAnimation("AxeSwipe1_Apollo", 5)
                CheckAnimation("AxeSwipe2_Apollo", 5)
                CheckAnimation("AxeNova_Apollo", 1.6)
                CheckAnimation("AxeSwipeUpper_Apollo", 1.4)
                CheckAnimation("AxeSwipe2Spin_Apollo", 1.8)
                assert(GetBaseDataValue({ Type = "Animation", Name = "AxeSwipe1", Property = "Scale" }) == 2.0)
                assert(GetBaseDataValue({ Type = "Animation", Name = "AxeSwipe1_Apollo", Property = "Scale" }) == 2.5)
                CreateAnimation({ Name = "AxeSwipe1", DestinationId = 999 })
                assert(LastCreatedAnimation().Scale == 2.0, "another destination must retain the stock animation scale")
                local explicitScale = { Name = "AxeSwipe1", DestinationId = CurrentRun.Hero.ObjectId, Scale = 3.25 }
                CreateAnimation(explicitScale)
                assert(explicitScale.Scale == 3.25 and LastCreatedAnimation().Scale == 6.5,
                  "the active area multiplier must apply once to an explicit native instance scale")
                local burstScale = { Name = "AxeNova_Apollo", DestinationId = CurrentRun.Hero.ObjectId, Scale = 1.6 }
                CreateAnimation(burstScale)
                assert(LastCreatedAnimation().Scale == 1.6, "the third-hit burst must retain its own scale")
                local unrelatedScale = { Name = "AxeSwipeUpper_Apollo", DestinationId = CurrentRun.Hero.ObjectId, Scale = 1.4 }
                CreateAnimation(unrelatedScale)
                assert(LastCreatedAnimation().Scale == 1.4, "unrelated Attack/Special effects must retain their own scale")
            """)
            set_stat("attackRange", 100)
            transport.evaluate("""
                CheckAnimation("AxeSwipe1", 2)
                CheckAnimation("AxeSwipe2", 2)
                CheckAnimation("AxeSwipe1_Apollo", 2.5)
                CheckAnimation("AxeSwipe2_Apollo", 2.5)
            """)
            set_stat("attackRange", 200)
            transport.evaluate("""
                CheckAnimation("AxeSwipe1", 4)
                CheckAnimation("AxeSwipe1_Apollo", 5)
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
                CheckWeapon("WeaponAxe", "ProjectileScaleMultiplier", 2.4)
                CheckWeapon("WeaponAxe2", "ProjectileScaleMultiplier", 2.4)
                CheckWeapon("WeaponAxe3", "ProjectileScaleMultiplier", 2.4)
                CheckAnimation("AxeSwipe1", 4)
                CheckAnimation("AxeSwipe2", 4)
                CheckAnimation("AxeSwipe1_Apollo", 5)
                CheckAnimation("AxeSwipe2_Apollo", 5)
                CheckAnimation("AxeNova_Apollo", 1.6)
                CheckAnimation("AxeSwipeUpper_Apollo", 1.4)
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
            transport.evaluate("""
                local savedBaseDataValue = GetBaseDataValue
                GetBaseDataValue = nil
                __MacGamingTrainerV1.weaponStats.release("attackRange")
                CheckWeapon("WeaponAxe", "ProjectileScaleMultiplier", 1.2)
                assert(IsNativeCreateAnimation(), "release must restore the owned CreateAnimation hook without animation lookup")
                GetBaseDataValue = savedBaseDataValue
            """)
            assert set_stat("attackRange") == {"value": 100, "locked": False}
            transport.evaluate("""
                assert(IsNativeCreateAnimation(), "unlock must release the owned CreateAnimation hook")
                CheckAnimation("AxeSwipe1", 2)
            """)
            assert set_stat("dashInterval") == {"value": 0.592, "locked": False}
            transport.evaluate("""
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
                assert(IsNativeCreateAnimation(), "disable_all must release the owned CreateAnimation hook")
                CheckAnimation("AxeSwipe1", 2)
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
            transport.evaluate("""
                CheckWeapon("WeaponSuit", "ProjectileScaleMultiplier", 2.5)
                local originalRun = CurrentRun
                CurrentRun = ShallowCopyTable(CurrentRun)
                CheckAnimation("AxeSwipe1", 2)
                CurrentRun = originalRun
                CheckAnimation("AxeSwipe1", 4)
            """)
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
                CheckAnimation("AxeSwipe1", 2)
                CheckAnimation("AxeSwipe1_Apollo", 2.5)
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
