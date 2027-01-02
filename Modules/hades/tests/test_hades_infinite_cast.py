"""Test Hades I Infinite Cast against the native fire, reload, load and drop routes in Lua 5.2."""

import json
import subprocess

from hades_native_lua_fixture import LUA, RUNTIME_FIXTURE, resident_asset

JOURNEY = r'''
local hero = CurrentRun.Hero
local room = CurrentRun.CurrentRoom
hero.Weapons.RangedWeapon = true
hero.StoredAmmo = {}
local ammo, capacity, packs, stygian = 3, 3, {}, false
local shown, warned, ended, added = nil, 0, 0, 0
local nextPack, waiting = 900, {}
_worldTime = 0

-- Main.lua:575 resumes a new thread at once; wait() parks it with its delay.
function thread(fn, ...)
  local co, args = coroutine.create(fn), table.pack(...)
  local ok, delay = coroutine.resume(co, table.unpack(args, 1, args.n))
  assert(ok, delay)
  if coroutine.status(co) ~= "dead" then waiting[#waiting + 1] = { co = co, delay = delay } end
end
function wait(delay, tag) if delay and delay > 0 then coroutine.yield(delay, tag) end end
local function elapse()
  local ready = waiting
  waiting = {}
  for _, entry in ipairs(ready) do
    local ok, delay = coroutine.resume(entry.co)
    assert(ok, delay)
    if coroutine.status(entry.co) ~= "dead" then waiting[#waiting + 1] = { co = entry.co, delay = delay } end
  end
  return ready
end
function GetWeaponProperty(args)
  assert(args.Id == hero.ObjectId and args.WeaponName == "RangedWeapon" and args.Property == "Ammo")
  return ammo
end
function GetWeaponMaxAmmo(args) assert(args.Id == hero.ObjectId and args.WeaponName == "RangedWeapon"); return capacity end
function IsWeaponAmmoFull(args) return ammo >= capacity end
function RunWeaponMethod(args)
  assert(args.Id == hero.ObjectId and args.Weapon == "RangedWeapon" and args.Method == "AddAmmo" and args.Parameters[1] == 1)
  ammo, added = ammo + 1, added + 1
  assert(ammo <= capacity, "a Bloodstone was added above the capacity")
end
function IsMetaUpgradeActive(name) assert(name == "ReloadAmmoMetaUpgrade"); return stygian end
function GetIdsByType(args) assert(args.Name == "AmmoPack"); return packs end
function UpdateAmmoUI(args) args = args or {}; shown = args.Ammo or GetWeaponProperty({ Id = hero.ObjectId, WeaponName = "RangedWeapon", Property = "Ammo" }) end
function RangedLastAmmoPresentation() warned = warned + 1; thread(UpdateAmmoUI) end
function AddAmmoPresentation() thread(UpdateAmmoUI) end
function ReloadAmmoPresentation() thread(UpdateAmmoUI) end
function EndAmmoReloadPresentation() ended = ended + 1 end
-- Powers.lua:1181
function ReloadRangedAmmo(delay)
  wait(delay, RoomThreadName)
  if IsMetaUpgradeActive("ReloadAmmoMetaUpgrade") then EndAmmoReloadPresentation() end
  RunWeaponMethod({ Id = CurrentRun.Hero.ObjectId, Weapon = "RangedWeapon", Method = "AddAmmo", Parameters = { 1 } })
  if IsMetaUpgradeActive("ReloadAmmoMetaUpgrade") then ReloadAmmoPresentation() else AddAmmoPresentation() end
end
-- RoomManager.lua:3017
function CheckAmmoDrop(run, targetId, data, numDrops)
  if data == nil or data.Count == nil or data.Count <= 0 or numDrops == 0 then return end
  numDrops = numDrops or data.Count
  for _ = 1, numDrops do data.Count = data.Count - 1 end
  if IsMetaUpgradeActive("ReloadAmmoMetaUpgrade") then return end
  for _ = 1, numDrops do nextPack = nextPack + 1; packs[#packs + 1] = nextPack end
end
-- Combat.lua:70, then the lodged Bloodstone that the hit later drops.
local function fire()
  assert(ammo > 0, "the Cast had no Bloodstone")
  ammo = ammo - 1
  local trigger = { Ammo = ammo, MaxAmmo = capacity }
  if IsMetaUpgradeActive("ReloadAmmoMetaUpgrade") then thread(ReloadRangedAmmo, 5) end
  if trigger.Ammo == 0 then RangedLastAmmoPresentation() end
  thread(UpdateAmmoUI, trigger)
  return { Count = 1 }
end
local function drop(stone, count) CheckAmmoDrop(CurrentRun, 1, stone, count); assert(stone.Count == 0, "a lodged Bloodstone was not settled") end
local function collect()
  while #packs > 0 and not IsWeaponAmmoFull({}) do table.remove(packs); ammo = ammo + 1 end
end

local runtime = assert(load(SOURCE))()
-- Off: the native Cast runs dry and every Bloodstone comes back.
for _ = 1, 3 do drop(fire()) end
assert(ammo == 0 and #packs == 3 and warned == 1 and shown == 0 and added == 0)
collect()
assert(ammo == 3 and #packs == 0)

local status = runtime.set_feature("infiniteCast", true)
assert(status.activeFeatures.infiniteCast and not status.dormantFeatures.infiniteCast)
assert(ammo == 3 and added == 0, "switching on must not add to a stocked Cast")
fire(); fire()
assert(ammo == 1 and added == 0, "a Bloodstone came back before the last one was fired")
local stones = { fire() }
assert(ammo == 1 and added == 1 and shown == 1 and warned == 1, "the last Bloodstone was not replaced or still warned")
for _ = 1, 20 do stones[#stones + 1] = fire() end
assert(ammo == 1 and shown == 1)
-- Fired Bloodstones still drop, but never more than the hero can pick up.
for _, stone in ipairs(stones) do drop(stone) end
assert(#packs == 2, "drops did not stop at the capacity")
collect()
assert(ammo == 3 and #packs == 0, "a dropped Bloodstone could not be collected")
-- One call that drops several keeps the ones that fit.
fire()
local volley = { Count = 3 }
drop(volley)
assert(ammo == 2 and #packs == 1)
collect()

-- An empty Cast is filled when the switch goes on, and native again when off.
runtime.set_feature("infiniteCast", false)
for _ = 1, 3 do fire() end
assert(ammo == 0 and warned == 2)
runtime.set_feature("infiniteCast", true)
assert(ammo == 1)
-- While a new room sets up the hero, the game restocks the Cast itself.
ammo = 0
SetupHeroObject(CurrentRun, "preserveCombat")
assert(ammo == 0 and runtime.status().activeFeatures.infiniteCast, "the hero setup was given a Bloodstone")
ammo = 1
runtime.set_feature("infiniteCast", false)
fire()
assert(ammo == 0 and warned == 3 and shown == 0)

-- Stygian Soul schedules one Bloodstone per Cast. Replaced ones are dropped.
stygian, capacity, ammo = true, 2, 2
runtime.set_feature("infiniteCast", true)
for _ = 1, 6 do fire() end
assert(ammo == 1 and #waiting == 6)
local endedBefore = ended
for _, entry in ipairs(elapse()) do assert(entry.delay == 5, "the native reload time changed") end
assert(ammo == 2 and #waiting == 0 and ended == endedBefore + 6, "a reload timer stayed or overfilled the Cast")
drop(fire())
assert(#packs == 0)
-- A reload still in flight when the switch goes off completes natively.
runtime.set_feature("infiniteCast", false)
elapse()
assert(ammo == 2)
-- Several of them must not overfill the Cast either.
runtime.set_feature("infiniteCast", true)
for _ = 1, 6 do fire() end
runtime.set_feature("infiniteCast", false)
elapse()
assert(ammo == 2 and #waiting == 0, "switching off left the Cast overfilled")
-- Nor may reloads that began before the switch went on, on a new map.
MapState = {}
fire(); fire()
runtime.set_feature("infiniteCast", true)
assert(ammo == 1)
elapse()
assert(ammo == 2 and #waiting == 0, "switching on left the Cast overfilled")
runtime.set_feature("infiniteCast", false)
stygian, capacity, ammo = false, 3, 3

-- Casts already lodged when the switch goes off still drop only what fits.
runtime.set_feature("infiniteCast", true)
local lodged = {}
for _ = 1, 20 do lodged[#lodged + 1] = fire() end
runtime.set_feature("infiniteCast", false)
for _, stone in ipairs(lodged) do drop(stone) end
assert(ammo == 1 and #packs == 2, "switching off left Bloodstones that cannot be collected")
collect()
assert(ammo == 3 and #packs == 0)

-- Hera and Beowulf: loaded Bloodstones are not lost, so none is added for them.
runtime.set_feature("infiniteCast", true)
room.LoadedAmmo, ammo = 3, 0
runtime.configure({ infiniteCast = true })
assert(ammo == 0, "a loaded Cast was refilled")
-- Powers.lua:1304 returns each loaded Bloodstone and fires it at once.
room.LoadedAmmo = room.LoadedAmmo - 3
for _ = 1, 3 do
  RunWeaponMethod({ Id = hero.ObjectId, Weapon = "RangedWeapon", Method = "AddAmmo", Parameters = { 1 } })
  drop(fire())
end
assert(ammo == 1 and #packs <= 2)
packs, ammo = {}, 3

-- Without a Cast, or after another script replaced a route, the switch waits.
hero.Weapons.RangedWeapon = nil
status = runtime.status()
assert(status.dormantFeatures.infiniteCast and not status.activeFeatures.infiniteCast)
hero.Weapons.RangedWeapon = true
assert(runtime.status().activeFeatures.infiniteCast)
local owned = CheckAmmoDrop
CheckAmmoDrop = function() end
assert(runtime.status().dormantFeatures.infiniteCast)
local previousAdded, previousWarned = added, warned
for _ = 1, 3 do fire() end
assert(ammo == 0 and added == previousAdded and warned == previousWarned + 1,
       "a dormant Cast still refilled after losing its drop cap")
CheckAmmoDrop = owned
assert(runtime.status().activeFeatures.infiniteCast)
runtime.configure({ infiniteCast = true })
assert(ammo == 1 and added == previousAdded + 1, "restoring hook ownership did not restore the refill")

-- A repeated or stale presentation event is not proof of a spent last stone.
previousAdded = added
RangedLastAmmoPresentation()
assert(ammo == 1 and added == previousAdded, "a nonempty Cast was refilled by its presentation")

-- A failed native refill must not suppress the native empty warning.
local nativeAdd = RunWeaponMethod
RunWeaponMethod = function() end
previousWarned = warned
fire()
assert(ammo == 0 and warned == previousWarned + 1, "a failed refill suppressed the empty warning")
RunWeaponMethod = nativeAdd

-- Already fired surplus still belongs to this map, even if another hook is lost.
runtime.configure({ infiniteCast = true })
local pending = {}
for _ = 1, 8 do pending[#pending + 1] = fire() end
local ownedUI = UpdateAmmoUI
UpdateAmmoUI = function() end
assert(runtime.status().dormantFeatures.infiniteCast)
for _, stone in ipairs(pending) do drop(stone) end
assert(ammo == 1 and #packs == 2, "losing ownership abandoned already-fired surplus settlement")
UpdateAmmoUI = ownedUI
collect()
assert(ammo == 3 and #packs == 0)
runtime.disable_all()
assert(not runtime.status().features.infiniteCast)
for _ = 1, 3 do fire() end
assert(ammo == 0)
'''

source = "local SOURCE=" + json.dumps(resident_asset().read_text()) + "\n"
subprocess.run([LUA, "-"], input=source + RUNTIME_FIXTURE + JOURNEY, text=True, check=True)
print("hades_infinite_cast_ok")
