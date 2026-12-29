"""Resident behavior test for seamless Cast recast across delivery shapes.

The recast gate is a per-weapon engine property.  The target build swaps the
fired cast weapon when a cast-shape boon is owned, so overriding only the base
``WeaponCast`` leaves the fired variant's own gate in force and the recast stays
blocked for thrown/transformed casts.  This test drives the resident runtime
with a mocked weapon layer and asserts the gate follows the resolved delivery
weapon, restores native values when the modifier is removed or the feature is
disabled, and fails closed when a variant write is rejected.

Reproduction order matters: this is the RED fixture for the defect.  Before the
fix the variant assertions fail because only ``WeaponCast`` was gated.
"""

import subprocess
import tempfile
import textwrap
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
RUNTIME = ROOT / "Modules/hades2/runtime/hades.lua"
LUA = require_lua52("cast recast runtime behavior tests")

HARNESS = r'''
local runtimePath = assert(arg[1], "runtime path required")
local contractPath = assert(arg[2], "dispatch contract path required")

SessionState = {}
SessionMapState = {}
GameState = { Resources = {}, LifetimeResourcesGained = {}, RunHistory = {} }
ResourceData = {}
ResourceDisplayOrderData = {}
TraitElementData = {}
EnemyData = {}
PresetEventArgs = {}
ScreenData = {}
MapState = { RoomRequiredObjects = {} }
LootObjects = {}
ConsumableData = {}
RewardStoreData = {}
UpdateTimers = function() end

CurrentRun = {
  Hero = {
    ObjectId = 1,
    Health = 100,
    MaxHealth = 100,
    Mana = 50,
    MaxMana = 50,
    HealthBuffer = 0,
    Elements = {},
    Traits = {},
    TraitDictionary = {},
    BoonData = { GameStateRequirements = {}, ReplaceChance = 0 },
  },
  CurrentRoom = {},
  NumRerolls = 0,
  SpellCharge = 0,
  PickedTraits = {},
  BannedTraits = {},
}

CodexOrdering = { OlympianGods = {}, Order = {} }
TraitData = {}
LootData = {}
UnitSetData = {}

-- Engine weapon layer.  The gate properties are per weapon, exactly as the
-- target build's native binary consumes them.
local CAST_PROPERTIES = {
  "IgnoreOwnerAttackDisabled", "Cooldown", "AllowMultiFireRequest", "IgnoreForceCooldown", "ActiveProjectileCap",
}
local NATIVE = {
  WeaponCast = { IgnoreOwnerAttackDisabled = false, Cooldown = 0.75, AllowMultiFireRequest = false, IgnoreForceCooldown = false, ActiveProjectileCap = 1 },
  WeaponCastProjectile = { IgnoreOwnerAttackDisabled = false, Cooldown = 0.60, AllowMultiFireRequest = false, IgnoreForceCooldown = false, ActiveProjectileCap = 1 },
  WeaponCastProjectileHades = { IgnoreOwnerAttackDisabled = false, Cooldown = 0.60, AllowMultiFireRequest = false, IgnoreForceCooldown = false, ActiveProjectileCap = 1 },
  WeaponAnywhereCast = { IgnoreOwnerAttackDisabled = false, Cooldown = 0.60, AllowMultiFireRequest = false, IgnoreForceCooldown = false, ActiveProjectileCap = 1 },
  WeaponCastLob = { IgnoreOwnerAttackDisabled = false, Cooldown = 0.60, AllowMultiFireRequest = false, IgnoreForceCooldown = false, ActiveProjectileCap = 1 },
}
local live = {}
for weaponName, values in pairs(NATIVE) do
  live[weaponName] = {}
  for _, property in ipairs(CAST_PROPERTIES) do live[weaponName][property] = values[property] end
end
local failWeaponWrite = nil
local weaponWrites = 0
local lastWeaponArgs, lastEffectArgs

GetWeaponDataValue = function(args)
  local weapon = live[args.WeaponName]
  if weapon == nil then return nil end
  return weapon[args.Property]
end
GetBaseDataValue = function(args)
  if args.Type ~= "Weapon" then return nil end
  local values = NATIVE[args.Name]
  if values == nil then return nil end
  return values[args.Property]
end
SetWeaponProperty = function(args)
  lastWeaponArgs = args
  weaponWrites = weaponWrites + 1
  if failWeaponWrite ~= nil and args.WeaponName == failWeaponWrite then
    error("synthetic engine rejection for " .. args.WeaponName)
  end
  local weapon = live[args.WeaponName]
  if weapon == nil then return end
  weapon[args.Property] = args.Value
end
SetEffectProperty = function(args)
  lastEffectArgs = args
  return true
end

dofile(runtimePath)
local M = assert(__MacGamingTrainerV1, "resident runtime did not initialize")
-- Route every dispatch through the production JSON boundary.
dofile(contractPath)

-- Production LLDB calls serialize dispatch results before returning them to the
-- backend. Exercise that boundary explicitly so diagnostics cannot hide values
-- that are valid Lua tables but invalid under the resident JSON contract.
local function jsonDispatch(command, params)
  local encoded = M.json(M.dispatch(command, params))
  if type(encoded) ~= "string" or encoded == "" then
    error("ASSERTION FAILED: JSON boundary did not produce encoded output", 0)
  end
  return encoded
end

local encodedStatus = jsonDispatch("status", {})
if not string.find(encodedStatus, '"castVariantWeapons":["WeaponCastProjectile"', 1, true) then
  error("ASSERTION FAILED: castVariantWeapons was not encoded as a JSON array", 0)
end

local function fail(message) error("ASSERTION FAILED: " .. message, 0) end
local function check(value, message) if not value then fail(message) end end
local function eq(actual, expected, message)
  if actual ~= expected then
    fail(message .. ": expected=" .. tostring(expected) .. " actual=" .. tostring(actual))
  end
end
local function contains(value, needle)
  return string.find(tostring(value), needle, 1, true) ~= nil
end
local function expectError(needle, fn)
  local ok, message = pcall(fn)
  if ok then fail("expected error containing " .. needle) end
  if not contains(message, needle) then
    fail("wrong error: expected '" .. needle .. "' got '" .. tostring(message) .. "'")
  end
end

local function setTraits(...)
  CurrentRun.Hero.Traits = { ... }
  CurrentRun.Hero.TraitDictionary = {}
  for _, trait in ipairs(CurrentRun.Hero.Traits) do
    if trait.Name then CurrentRun.Hero.TraitDictionary[trait.Name] = true end
  end
end
local function modifier(name, weaponName)
  return { Name = name, PreEquipWeapons = { weaponName }, Rarity = "Common", StackNum = 1 }
end
local function gateOf(weaponName, property)
  return live[weaponName][property]
end
local function nativeOf(weaponName, property)
  return NATIVE[weaponName][property]
end
local function assertGated(weaponName, label)
  for _, property in ipairs(CAST_PROPERTIES) do
    local expected = ({ IgnoreOwnerAttackDisabled = true, Cooldown = 0, AllowMultiFireRequest = true, IgnoreForceCooldown = true, ActiveProjectileCap = 32 })[property]
    eq(gateOf(weaponName, property), expected, label .. " " .. weaponName .. "." .. property)
  end
end
local function assertNative(weaponName, label)
  for _, property in ipairs(CAST_PROPERTIES) do
    eq(gateOf(weaponName, property), nativeOf(weaponName, property), label .. " " .. weaponName .. "." .. property)
  end
end
local function castRuntime()
  local state = M.dispatch("status", {})
  return state.runtimeDiagnostics.castRuntime
end

-- A: base cast.  No cast-shape modifier is owned, so only WeaponCast is the
-- delivery weapon and only WeaponCast is gated.
do
  setTraits()
  local encodedFeature = jsonDispatch("set_feature", { feature = "instantCastCooldown", value = true })
  if not string.find(encodedFeature, '"effectiveWeapons":["WeaponCast"', 1, true) then
    fail("effectiveWeapons was not encoded as a JSON array after enabling Cast recast")
  end
  assertGated("WeaponCast", "base gate")
  assertNative("WeaponCastProjectile", "unowned variant must stay native")
end

-- B: Hestia's thrown cast (CastProjectileBoon -> WeaponCastProjectile).  This is
-- the user's first named example.  Acquiring the modifier must re-target the
-- gate onto the weapon that is now actually fired.  This is the RED assertion
-- for the defect: before the fix only WeaponCast was gated.
do
  setTraits(modifier("CastProjectileBoon", "WeaponCastProjectile"))
  local encodedThrown = jsonDispatch("status", {})
  if not string.find(encodedThrown, '"effectiveWeapons":["WeaponCast","WeaponCastProjectile"]', 1, true) then
    fail("thrown Cast effectiveWeapons JSON did not preserve the resolved delivery set")
  end
  assertGated("WeaponCast", "thrown cast base gate")
  assertGated("WeaponCastProjectile", "thrown cast delivery gate")
end

-- C: Hades' attached cast (HadesCastProjectileBoon -> WeaponCastProjectileHades).
-- This is the user's second named example.  The previous variant is no longer
-- the delivery weapon and must be restored to its native gate.
do
  setTraits(modifier("HadesCastProjectileBoon", "WeaponCastProjectileHades"))
  M.dispatch("status", {})
  assertGated("WeaponCastProjectileHades", "attached cast delivery gate")
  assertNative("WeaponCastProjectile", "replaced variant must be restored")
end

-- D: removing the modifier restores native behavior without toggling the
-- feature, and disabling restores every gated weapon.
do
  setTraits()
  M.dispatch("status", {})
  assertNative("WeaponCastProjectileHades", "modifier removal restore")

  setTraits(modifier("CastAnywhereBoon", "WeaponAnywhereCast"))
  M.dispatch("status", {})
  assertGated("WeaponAnywhereCast", "transformed cast delivery gate")

  M.dispatch("set_feature", { feature = "instantCastCooldown", value = false })
  assertNative("WeaponCast", "disable restore base")
  assertNative("WeaponAnywhereCast", "disable restore variant")
end

-- E: the runtime evidence surface must name the resolved delivery weapon so a
-- modified cast shape is observable without guessing.
do
  setTraits()
  M.dispatch("set_feature", { feature = "instantCastCooldown", value = true })
  local base = castRuntime()
  eq(#base.effectiveWeapons, 1, "base delivery weapon count")
  eq(base.effectiveWeapons[1], "WeaponCast", "base delivery weapon")
  check(base.weaponGateVerified, "base gate not verified")

  setTraits(modifier("CastProjectileBoon", "WeaponCastProjectile"))
  M.dispatch("status", {})
  local thrown = castRuntime()
  eq(#thrown.effectiveWeapons, 2, "thrown delivery weapon count")
  eq(thrown.effectiveWeapons[2], "WeaponCastProjectile", "thrown delivery weapon")
  check(thrown.weaponGateVerified, "thrown cast gate not verified")

  M.dispatch("set_feature", { feature = "instantCastCooldown", value = false })
end

-- F: a native write can fail after earlier properties changed. Preserve the
-- uncertainty, stop the remaining writes, and never replay from a later tick
-- or request. A desired-field rollback cannot confirm those native properties.
do
  setTraits(modifier("CastProjectileBoon", "WeaponCastProjectile"))
  failWeaponWrite = "WeaponCastProjectile"
  local beforeWrites = weaponWrites
  expectError("MGT_OUTCOME_UNKNOWN", function()
    M.dispatch("set_feature", { feature = "instantCastCooldown", value = true })
  end)
  check(weaponWrites > beforeWrites, "variant write was never attempted")
  check(M.terminalActionUnknown, "native partial failure remained trusted")
  local afterFailure = weaponWrites
  failWeaponWrite = nil
  UpdateTimers(0.01)
  local observed = M.dispatch("status", {})
  check(observed.runtimeOutcomeUnknown, "status lost native uncertainty")
  expectError("MGT_OUTCOME_UNKNOWN", function()
    M.dispatch("set_feature", { feature = "instantCastCooldown", value = true })
  end)
  eq(weaponWrites, afterFailure, "uncertain native properties were replayed")

  -- Retained hooks forward ordinary game calls unchanged after trust closes.
  -- Forwarding never re-arms the partial override or attempts restoration.
  local weaponArgs = { WeaponName = "WeaponCastProjectile", DestinationId = 1,
    Property = "Cooldown", Value = 0.60, ValueChangeType = "Absolute" }
  SetWeaponProperty(weaponArgs)
  eq(lastWeaponArgs, weaponArgs, "terminal weapon hook rewrote the native arguments")
  eq(live.WeaponCastProjectile.Cooldown, 0.60, "terminal hook re-applied the cast override")
  eq(weaponWrites, afterFailure + 1, "terminal native call triggered extra property writes")
  local effectArgs = { WeaponName = "WeaponCast", EffectName = "WeaponCastAttackDisable",
    DestinationId = 1, Property = "Active", Value = true }
  check(SetEffectProperty(effectArgs), "terminal effect hook lost the native return")
  eq(lastEffectArgs, effectArgs, "terminal effect hook rewrote the native arguments")
  eq(lastEffectArgs.Value, true, "terminal effect hook retained trainer control")
  local cleaned = M.dispatch("cleanup", {})
  check(cleaned.runtimeOutcomeUnknown and not M.castRuntime and not M.instantCastCooldown,
    "cleanup left the failed cast owner active")
  check(not M.hooks.SetWeaponProperty and not M.hooks.SetEffectProperty, "cast hooks leaked")
  eq(weaponWrites, afterFailure + 1, "cleanup retried a native property write")
end

print("hades2_cast_recast_variants_runtime_ok")
'''

with tempfile.TemporaryDirectory(prefix="mgt-cast-recast-runtime-") as td:
    td = Path(td)
    harness = td / "cast_recast_runtime.lua"
    harness.write_text(textwrap.dedent(HARNESS), encoding="utf-8")

    proc = subprocess.run(
        [LUA, str(harness), str(RUNTIME), str(RESIDENT_DISPATCH_CONTRACT)],
        cwd=ROOT,
        text=True,
        capture_output=True,
        timeout=30,
    )
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    assert "hades2_cast_recast_variants_runtime_ok" in proc.stdout, proc.stdout
    print(proc.stdout.strip())
