"""Locking a relative speed preserves the native effect, including existing debuffs."""

from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from fixtures.reroll_base import HARNESS
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

SPEEDS = r"""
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


class RelativeLockTests(unittest.TestCase):
    def test_speed_layers(self):
        fixture = HARNESS[:HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]
        for stat, initial in (("moveSpeed", 130), ("sprintSpeed", 120), ("dashSpeed", 120),
                              ("attackSpeed", 125), ("moveSpeed", 65)):
            with self.subTest(stat=stat, initial=initial):
                source = fixture + f'\nlocal stat, initial = "{stat}", {initial}\n' + SPEEDS
                subprocess.run([require_lua52("relative stat locks"), "-", ROOT / "Modules/hades2/runtime/hades.lua",
                                RESIDENT_DISPATCH_CONTRACT], input=source, text=True, check=True, timeout=10)


if __name__ == "__main__":
    unittest.main()
