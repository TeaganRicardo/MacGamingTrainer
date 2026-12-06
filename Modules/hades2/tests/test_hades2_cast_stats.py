"""Cast stats use the native expansion and projectile fuse paths independently."""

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
from hades2_resident_session_fakes import FakeTimeWarpController, hades2_adapter_context

NATIVE_CAST = """
MapState.EquippedWeapons = { WeaponCast = true }
SessionState.PropertyChangeList = { ProjectileChanges = {} }
local naturalMultiplier = 1
projectileFault = false
local fuses = { FuseStart = 3, Fuse = 3 }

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
    return args.Hero and args.Hero ~= CurrentRun.Hero and 1 or naturalMultiplier
  end
  return 0
end

function GetBaseDataValue(args)
  assert(args.Name == "ProjectileCast" and args.Type == "Projectile")
  return 3
end

function GetProjectileDataValue(args)
  assert(args.Id == CurrentRun.Hero.ObjectId and args.WeaponName == "WeaponCast")
  return fuses[args.Property]
end

function SetProjectileProperty(args)
  assert(args.DestinationId == CurrentRun.Hero.ObjectId and args.WeaponName == "WeaponCast")
  assert(args.ValueChangeType == "Absolute")
  fuses[args.Property] = args.Value
end

function ApplyProjectilePropertyChanges(weaponNames, projectileChanges)
  assert(projectileChanges == SessionState.PropertyChangeList.ProjectileChanges)
  if not weaponNames or weaponNames.WeaponCast then
    fuses.FuseStart, fuses.Fuse = 3 * naturalMultiplier, 3 * naturalMultiplier
  end
  if projectileFault then error("native projectile rebuild failure") end
end

function GetDerivedPropertyChangeValues(args)
  assert(args.ProjectileName == "ProjectileCast" and args.WeaponName == "WeaponCast")
  local changes = naturalMultiplier ~= 1 and { FuseStart = 3 * naturalMultiplier, Fuse = 3 * naturalMultiplier } or {}
  return { PropertyChanges = changes, ThingPropertyChanges = { Graphic = "CastCircle" } }
end

function SetDamageRadiusMultiplier(args)
  LastRadius = args
end

function WeaponCastFired()
  local duration = GetBaseDataValue({ Type = "Projectile", Name = "ProjectileCast", Property = "FuseStart" })
    * GetTotalHeroTraitValue("CastDurationMultiplier", { IsMultiplier = true })
  LastRadius = nil
  for _, modifier in pairs(GetHeroTraitValues("CastProjectileModifiers")) do
    SetDamageRadiusMultiplier({ Id = 201, Fraction = modifier.AreaIncrease, Duration = duration })
  end
end

function ChangeCastBoons(radius, multiplier)
  CurrentRun.Hero.Traits = { { CastProjectileModifiers = { AreaIncrease = radius }, OtherValue = 42 } }
  naturalMultiplier = multiplier
  ApplyProjectilePropertyChanges({ WeaponCast = true }, SessionState.PropertyChangeList.ProjectileChanges)
end

function CheckCastFuses(seconds)
  assert(fuses.FuseStart == seconds and fuses.Fuse == seconds)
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
            assert state["stats"]["castRadius"] == {"value": 100, "locked": False}
            assert state["stats"]["castDuration"] == {"value": 3, "locked": False}

            adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 200})
            transport.evaluate("WeaponCastFired(); assert(LastRadius.Fraction == 2 and LastRadius.Duration == 3)")
            adapter.execute("set_stat", {"stat": "castRadius", "locked": False})
            transport.evaluate("WeaponCastFired(); assert(LastRadius == nil)")

            transport.evaluate("ChangeCastBoons(1.4, 0.5); WeaponCastFired()")
            state = adapter.observe_runtime()
            assert state["stats"]["castRadius"]["value"] == 140
            assert state["stats"]["castDuration"]["value"] == 1.5
            transport.evaluate("assert(LastRadius.Fraction == 1.4 and LastRadius.Duration == 1.5)")

            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": True, "value": 75})
            assert state["stats"]["castRadius"] == {"value": 75, "locked": True, "target": 75}
            transport.evaluate("WeaponCastFired(); assert(LastRadius.Fraction == 0.75 and LastRadius.Duration == 1.5)")

            state = adapter.execute("set_stat", {"stat": "castDuration", "locked": True, "value": 6.5})
            transport.evaluate("""
                projectileFault = true
                local ok = pcall(function()
                    ApplyProjectilePropertyChanges({ WeaponCast = true }, SessionState.PropertyChangeList.ProjectileChanges)
                end)
                projectileFault = false
                assert(not ok, "fixture must exercise the native projectile rebuild failure path")
                CheckCastFuses(6.5)
            """)
            assert state["stats"]["castDuration"] == {"value": 6.5, "locked": True, "target": 6.5}
            assert adapter.preferences["statLocks"] == {"castRadius": 75, "castDuration": 6.5}
            transport.evaluate("""
                ChangeCastBoons(1.75, 0.75)
                CheckCastFuses(6.5)
                WeaponCastFired()
                assert(LastRadius.Fraction == 0.75 and LastRadius.Duration == 6.5)
                assert(GetHeroTraitValues("OtherValue")[1] == 42)
                local otherHero = { Traits = {} }
                assert(#GetHeroTraitValues("CastProjectileModifiers", { Unit = otherHero }) == 0)
                assert(GetTotalHeroTraitValue("CastDurationMultiplier", { Hero = otherHero, IsMultiplier = true }) == 1)
                local familiar = GetDerivedPropertyChangeValues({
                    Type = "Projectile", WeaponName = "WeaponCast", ProjectileName = "ProjectileCast",
                })
                assert(familiar.PropertyChanges.FuseStart == 6.5 and familiar.PropertyChanges.Fuse == 6.5)
                assert(familiar.ThingPropertyChanges.Graphic == "CastCircle")
            """)

            state = adapter.execute("set_stat", {"stat": "castRadius", "locked": False})
            assert state["stats"]["castRadius"] == {"value": 175, "locked": False}
            transport.evaluate("WeaponCastFired(); assert(LastRadius.Fraction == 1.75 and LastRadius.Duration == 6.5)")

            state = adapter.execute("set_stat", {"stat": "castDuration", "locked": False})
            assert state["stats"]["castDuration"] == {"value": 2.25, "locked": False}
            assert not adapter.preferences["statLocks"]
            transport.evaluate("CheckCastFuses(2.25); WeaponCastFired(); assert(LastRadius.Duration == 2.25)")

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
                ChangeCastBoons(1.75, 1)
                UpdateTimers(0)
                CheckCastFuses(0.3)
            """)
            state = adapter.observe_runtime()
            assert state["stats"]["castDuration"]["locked"] is True
            state = adapter.execute("disable_all", {})
            assert state["stats"]["castDuration"] == {"value": 3, "locked": False}
            transport.evaluate("CheckCastFuses(3)")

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
            assert state["stats"]["castRadius"] == {"value": 150, "locked": True, "target": 150}
        finally:
            transport.close()


if __name__ == "__main__":
    test_cast_stats()
    print("hades2_cast_stats_ok")
