"""Cast base size and duration use native projectile-property and fuse paths independently."""

# ruff: noqa: E402

import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError
from games.hades2 import resident_session
from games.hades2.adapter import Hades2Adapter
from games.hades2.resident_session import Hades2ResidentSession
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

NATIVE_CAST = """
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
"""


def test_cast_stats():
    with tempfile.TemporaryDirectory(prefix="mgt-cast-stats-") as temporary, patch.object(
        resident_session, "localize_catalog", side_effect=lambda payload: payload
    ):
        context = hades2_adapter_context(Path(temporary))
        transport = LuaObservationTransport()
        try:
            transport.evaluate(NATIVE_CAST)
            adapter = Hades2Adapter(
                context=context,
                resident_session=Hades2ResidentSession(transport, bootstrap=""),
                time_warp_controller=FakeTimeWarpController(),
            )

            state = adapter.execute("status", {})
            assert state["statAvailable"]["castRadius"] is True
            assert state["statAvailable"]["castDuration"] is True
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 100}
            assert state["stats"]["castDuration"] == {"value": 3, "locked": False}
            transport.evaluate("WeaponCastFired(); assert(LastRadius == nil and LastProjectile.DamageRadius == 430)")

            # Locking without an edit must leave an existing native radius bonus intact.
            transport.evaluate("ChangeCastBoons(1, 1, 1.2)")
            for _ in range(2):
                state = adapter.execute("set_stat", {"stat": "castRadius", "locked": True})
                transport.evaluate("CheckCastRadius(516)")
                assert state["stats"]["castRadius"] == {
                    "value": 100, "target": 100, "locked": True, "observedPercent": 120,
                }
                assert adapter.preferences["statLocks"] == {"castRadius": 100}
            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": False, "preserveValue": True})
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 120}
            transport.evaluate("CheckCastRadius(516)")
            adapter.execute("set_stat", {"stat": "castRadius", "locked": False})
            transport.evaluate("CheckCastRadius(516); ChangeCastBoons(1, 1); CurrentRun.Hero.Traits = {}")

            # The lock changes the projectile's persistent base radius. It does
            # not manufacture an Apollo modifier or invoke native expansion.
            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 200})
            assert state["stats"]["castRadius"] == {"value": 200, "locked": True, "target": 200, "observedPercent": 200}
            transport.evaluate("""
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
            """)

            # Updating a locked value is based on the original native radius,
            # not the previously scaled value.
            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 150})
            assert state["stats"]["castRadius"] == {"value": 150, "locked": True, "target": 150, "observedPercent": 150}
            transport.evaluate("CheckCastRadius(645)")

            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": False})
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 100}
            transport.evaluate("CheckCastRadius(430)")

            # Native projectile-property changes and Apollo's native expansion
            # remain independent of the trainer's base-size multiplier.
            transport.evaluate("ChangeCastBoons(1.4, 0.5, 1.1); WeaponCastFired()")
            state = adapter.observe_runtime()
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 110}
            assert state["stats"]["castDuration"] == {"value": 1.5, "locked": False}
            transport.evaluate("""
                assert(LastRadius.Fraction == 1.4 and LastRadius.Duration == 1.5)
                assert(math.abs(LastProjectile.DamageRadius - 430 * 1.1 * 1.4) < 0.00001)
            """)

            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 75})
            assert state["stats"]["castRadius"] == {"value": 75, "locked": True, "target": 75, "observedPercent": 82.5}
            transport.evaluate("""
                CheckCastRadius(430 * 1.1 * 0.75)
                WeaponCastFired()
                assert(LastRadius.Fraction == 1.4 and LastRadius.Duration == 1.5)
                assert(math.abs(LastProjectile.DamageRadius - 430 * 1.1 * 0.75 * 1.4) < 0.00001)
                local hestiaArgs = {
                    Name = "HestiaSprintDefense", Id = 1, DestinationId = 2,
                    BlastRadiusModifier = 1.4,
                    DataProperties = { StartDelay = 0.1, AttachToOwner = false },
                }
                assert(CreateProjectileFromUnit(hestiaArgs) == 301)
                assert(math.abs(LastCreatedProjectileArgs.DataProperties.DamageRadius - 430 * 0.75) < 0.00001)
                assert(LastCreatedProjectileArgs.BlastRadiusModifier == 1.4)
            """)

            state = adapter.execute("set_stat", {"stat": "castDuration", "locked": True, "value": 6.5})
            transport.evaluate("""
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
            """)
            assert state["stats"]["castDuration"] == {"value": 6.5, "locked": True, "target": 6.5}
            assert adapter.preferences["statLocks"] == {"castRadius": 75, "castDuration": 6.5}

            transport.evaluate("""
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
            """)

            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": False})
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 120}
            transport.evaluate("""
                CheckCastRadius(430 * 1.2)
                WeaponCastFired()
                assert(LastRadius.Fraction == 1.75 and LastRadius.Duration == 6.5)
                assert(math.abs(LastProjectile.DamageRadius - 430 * 1.2 * 1.75) < 0.00001)
                local hestiaArgs = {
                    Name = "HestiaSprintDefense", Id = 1, DestinationId = 2,
                    DataProperties = { StartDelay = 0.1, AttachToOwner = false },
                }
                LastCreatedProjectileArgs = nil
                CreateProjectileFromUnit(hestiaArgs)
                assert(LastCreatedProjectileArgs == hestiaArgs)
                assert(LastCreatedProjectileArgs.DataProperties.DamageRadius == nil)
            """)

            state = adapter.execute("set_stat", {"stat": "castDuration", "locked": False})
            assert state["stats"]["castDuration"] == {"value": 2.25, "locked": False}
            assert not adapter.preferences["statLocks"]
            transport.evaluate("""
                CheckCastFuses(2.25)
                WeaponCastFired()
                assert(LastRadius.Fraction == 1.75 and LastRadius.Duration == 2.25)
            """)

            state = adapter.execute("set_stat", {"stat": "castDuration", "locked": True, "value": 0.3})
            assert state["stats"]["castDuration"]["locked"] is True
            transport.evaluate("""
                CurrentRun.Hero.ObjectId = nil
                MapState = { EquippedWeapons = {} }
                UpdateTimers(0)
            """)
            state = adapter.observe_runtime()
            assert state["statAvailable"]["castDuration"] is False
            assert state["stats"]["castDuration"] == {"locked": False}
            assert adapter.preferences["statLocks"] == {"castDuration": 0.3}
            transport.evaluate("""
                CurrentRun.Hero.ObjectId = 2
                MapState.EquippedWeapons.WeaponCast = true
                ChangeCastBoons(1.75, 1, 1.2)
                UpdateTimers(0)
                CheckCastFuses(0.3)
            """)
            state = adapter.observe_runtime()
            assert state["stats"]["castDuration"]["locked"] is True
            state = adapter.execute("disable_all", {})
            assert state["stats"]["castDuration"] == {"value": 3, "locked": False}
            transport.evaluate("CheckCastFuses(3); CheckCastRadius(430 * 1.2)")

            # A missing native base radius is a deterministic preflight failure.
            transport.evaluate("""
                realGetBaseDataValue = GetBaseDataValue
                GetBaseDataValue = function(args)
                    if args.Property == "DamageRadius" then return nil end
                    return realGetBaseDataValue(args)
                end
            """)
            try:
                adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 160})
            except AdapterError as error:
                assert error.code != "outcome_unknown", error
                assert "Cast projectile base radius is unavailable" in str(error), error
            else:
                raise AssertionError("set_stat did not fail when the cast base radius was unavailable")
            finally:
                transport.evaluate("GetBaseDataValue = realGetBaseDataValue")

            # Deterministic preflight errors in set_stat must not trigger
            # runtimeOutcomeUnknown or leak the rejected lock/error state.
            transport.evaluate("realGetBaseDataValue = GetBaseDataValue; GetBaseDataValue = function() return nil end")
            try:
                adapter.execute("set_stat", {"stat": "castDuration", "locked": True, "value": 5})
            except AdapterError as error:
                assert error.code != "outcome_unknown", error
                assert "Cast projectile fuse is unavailable" in str(error), error
            else:
                raise AssertionError("set_stat did not fail when Cast projectile fuse was unavailable")
            finally:
                transport.evaluate("GetBaseDataValue = realGetBaseDataValue")

            state = adapter.observe_runtime()
            assert not state.get("runtimeOutcomeUnknown")
            assert not state.get("featureErrors")
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False, "observedPercent": 120}
            assert state["stats"]["castDuration"] == {"value": 3, "locked": False}
            assert not adapter.preferences["statLocks"]

            # Locked state also rolls back cleanly to its previous locked target on preflight failure.
            state = adapter.execute("set_stat", {"stat": "castDuration", "locked": True, "value": 4})
            assert state["stats"]["castDuration"] == {"value": 4, "locked": True, "target": 4}
            transport.evaluate("realGetBaseDataValue = GetBaseDataValue; GetBaseDataValue = function() return nil end")
            try:
                adapter.execute("set_stat", {"stat": "castDuration", "locked": True, "value": 5})
            except AdapterError as error:
                assert error.code != "outcome_unknown", error
            else:
                raise AssertionError("locked castDuration update did not fail during preflight outage")
            finally:
                transport.evaluate("GetBaseDataValue = realGetBaseDataValue")

            state = adapter.observe_runtime()
            assert not state.get("runtimeOutcomeUnknown")
            assert not state.get("featureErrors")
            assert state["stats"]["castDuration"] == {"value": 4, "locked": True, "target": 4}
            assert adapter.preferences["statLocks"] == {"castDuration": 4}
            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 150})
            assert state["stats"]["castRadius"] == {"value": 150, "locked": True, "target": 150, "observedPercent": 180}
        finally:
            transport.close()


if __name__ == "__main__":
    test_cast_stats()
    print("hades2_cast_stats_ok")
