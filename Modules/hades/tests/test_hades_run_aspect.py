"""Test the Hades I run Aspect switch against a native room load in Lua 5.2.

The trait names, values and orders come from the installed game's
TraitData.lua, WeaponUpgradeData.lua and MetaUpgradeData.lua. The functions
follow the cited native ones; the engine keeps one property table per weapon.
"""

import json
import subprocess

from hades_native_lua_fixture import LUA, RUNTIME_FIXTURE, resident_asset

JOURNEY = r'''
-- The engine: a weapon holds its properties until it is unequipped.
local BASE = { ChargeTime = 1, Cooldown = 1, DamageLow = 20, MaxAmmo = 3, Duration = 1, FireFx = "Plain", BlinkMaxRange = 400 }
local equipped, swaps, packs, ammo, unequips = {}, {}, {}, 0, 0
local function changed(previous, args)
  if args.ValueChangeType == "Multiply" then return previous * args.Value end
  if args.ValueChangeType == "Add" then return previous + args.Value end
  return args.Value
end
function EquipWeapon(args)
  for _, name in pairs(args.Names or { args.Name }) do equipped[name] = equipped[name] or {} end
end
function UnequipWeapon(args)
  for _, name in pairs(args.Names or { args.Name }) do equipped[name], swaps[name] = nil, nil end
  unequips = unequips + 1
end
function SwapWeapon(args) assert(equipped[args.Name], args.Name); swaps[args.Name] = args.SwapWeaponName end
function SetWeaponProperty(args)
  local weapon = equipped[args.WeaponName]
  if not weapon then return end
  local key = args.EffectName and args.EffectName .. "." .. args.Property or args.Property
  local previous = weapon[key]
  if previous == nil then previous = BASE[args.Property] end
  weapon[key] = changed(previous, args)
end
SetProjectileProperty, SetEffectProperty = SetWeaponProperty, SetWeaponProperty
local function capacity() return equipped.RangedWeapon and equipped.RangedWeapon.MaxAmmo or BASE.MaxAmmo end
function GetWeaponProperty(args) assert(args.WeaponName == "RangedWeapon" and args.Property == "Ammo"); return ammo end
function GetWeaponMaxAmmo() return capacity() end
function IsWeaponAmmoFull() return ammo >= capacity() end
function RunWeaponMethod(args)
  if args.Method == "RefillAmmo" then ammo = capacity()
  elseif args.Method == "AddAmmo" then ammo = ammo + args.Parameters[1]
  else assert(args.Method == "cancelCharge" or args.Method == "forceReload", args.Method) end
end
function GetIdsByType(args) return args.Name == "AmmoPack" and packs or {} end
function Destroy(args) if args.Ids == packs then packs = {} end end
function PreLoadBinks() end
function StopAnimation() end
function thread(fn, ...) local co = coroutine.create(fn); assert(coroutine.resume(co, ...)) end
ScreenAnchors, _threads, MetaUpgradeData, GameState.TraitsTaken = {}, {}, {}, {}

-- UtilityScripts.lua
function Contains(list, value) for _, item in pairs(list or {}) do if item == value then return true end end return false end
function CombineTables(a, b) local all = {} for _, list in ipairs({ a, b }) do for _, v in ipairs(list) do all[#all + 1] = v end end return all end
local function removeValue(list, value) for key, item in pairs(list) do if item == value then list[key] = nil; return end end end

WeaponData = { SwordWeapon = {}, BowWeapon = {}, ShieldWeapon = {} }
function GetWeaponData(_, name) return WeaponData[name] end
WeaponSets = {
  HeroMeleeWeapons = { "SwordWeapon", "BowWeapon", "ShieldWeapon" },
  HeroRushWeapons = { "RushWeapon" },
  HeroWeaponSets = {
    SwordWeapon = { "SwordWeapon2", "SwordWeapon3", "SwordParry", "SwordWeaponDash" },
    BowWeapon = { "BowSplitShot", "BowWeaponDash" },
    ShieldWeapon = { "ShieldWeaponRush", "ShieldThrow", "ShieldWeaponDash" },
  },
  LinkedWeaponUpgrades = {
    SwordWeapon = { "SwordWeapon2", "SwordWeapon3", "SwordWeaponDash" },
    BowWeapon = { "BowWeaponDash" }, ShieldWeapon = { "ShieldWeaponRush", "ShieldWeaponDash" },
  },
}
function GetEquippedWeapon()
  for _, name in ipairs(WeaponSets.HeroMeleeWeapons) do if CurrentRun.Hero.Weapons[name] then return name end end
end
WeaponUpgradeData = {
  SwordWeapon = { { RequiredInvestmentTraitName = "SwordBaseUpgradeTrait" }, { TraitName = "SwordConsecrationTrait" } },
  BowWeapon = { { RequiredInvestmentTraitName = "BowBaseUpgradeTrait" },
    { TraitName = "BowLoadAmmoTrait", UnequipFunctionName = "RemoveAmmoLoad" } },
  ShieldWeapon = { { RequiredInvestmentTraitName = "ShieldBaseUpgradeTrait" }, { TraitName = "ShieldTwoShieldTrait" } },
}
local ranks = { Common = {}, Rare = {}, Epic = {}, Heroic = {}, Legendary = {} }
local function weaponChange(names, property, kind, value, more)
  local change = { WeaponNames = names, WeaponProperty = property, ChangeType = kind, ChangeValue = value, ExcludeLinked = true }
  for key, item in pairs(more or {}) do change[key] = item end
  return change
end
TraitData = {
  SwordBaseUpgradeTrait = { RarityLevels = ranks, PropertyChanges = {
    weaponChange({ "SwordWeapon", "SwordWeapon2", "SwordWeapon3" }, "ChargeTime", "Multiply", { Common = 0.97, Legendary = 0.85 }),
    { UnitProperty = "Speed", ChangeType = "Multiply", ChangeValue = { Common = 1.03, Legendary = 1.15 } } } },
  SwordConsecrationTrait = { RarityLevels = ranks, RequiredWeapon = "SwordWeapon",
    AddOnFireWeapons = { "ConsecrationField" }, LegalOnFireWeapons = { "SwordParry" }, PropertyChanges = {
    weaponChange({ "SwordWeapon" }, "ChargeTime", "Absolute", 0.25), weaponChange({ "SwordWeapon2" }, "ChargeTime", "Absolute", 0.35),
    weaponChange({ "SwordWeapon" }, "FireFx", "Absolute", "SwordSwipeC-Arthur"),
    { LuaProperty = "MaxHealth", ChangeType = "Add", ChangeValue = 50 } } },
  BowBaseUpgradeTrait = { RarityLevels = ranks },
  BowLoadAmmoTrait = { RarityLevels = ranks, PreEquipWeapons = { "LoadAmmoApplicator" },
    SetupFunction = { Name = "SetupAmmoLoad", Args = { MaxCount = 99 }, RunOnce = true }, PropertyChanges = {
    weaponChange({ "RangedWeapon" }, "Cooldown", "Absolute", 0), weaponChange({ "RangedWeapon" }, "ChargeTime", "Absolute", 0) } },
  ShieldBaseUpgradeTrait = { RarityLevels = ranks },
  ShieldTwoShieldTrait = { RarityLevels = ranks, RequiredWeapon = "ShieldWeapon", PropertyChanges = {
    weaponChange({ "ShieldThrow" }, "DamageLow", "Multiply", 0.5) } },
  HermesWeaponTrait = { PropertyChanges = {
    weaponChange({ "SwordWeapon", "SwordWeapon2", "SwordWeapon3" }, "ChargeTime", "Multiply", 0.9) } },
  AthenaWeaponTrait = { Slot = "Melee", PropertyChanges = {
    weaponChange({ "SwordWeapon" }, "FireFx", "Absolute", "SwordSwipeAFlipped-Athena"),
    weaponChange({ "SwordWeapon" }, "FireFx", "Absolute", "SwordSwipeC-Athena-Arthur", { TraitName = "SwordConsecrationTrait" }) } },
  SwordSecondaryWaveTrait = { RequiredWeapon = "SwordWeapon", AddOnFireWeapons = { "SwordNovaWave" }, LegalOnFireWeapons = { "SwordParry" } },
  SwordHeavySecondStrikeTrait = { RequiredWeapon = "SwordWeapon",
    SetupFunction = { Name = "PermanentSwitchWeapon", Args = "SwordWeapon2", RunOnce = true }, PropertyChanges = {
    weaponChange({ "SwordWeapon2" }, "ChargeTime", "Multiply", 1.56) } },
  WrathDamageBuffTrait = { SetupFunction = { Name = "SetupSuperDamageBonus" } },
}
for name, trait in pairs(TraitData) do trait.Name = name end
local function mirror(unit) -- MetaUpgradeData.lua: Infernal Soul
  ApplyUnitPropertyChange(unit, { WeaponName = "RangedWeapon", WeaponProperty = "MaxAmmo", ChangeType = "Add", ChangeValue = 1 }, false)
end

-- TraitScripts.lua:150
function GetProcessedTraitData(args)
  local trait = copy(TraitData[args.TraitName])
  trait.Rarity = args.Rarity
  for _, change in ipairs(trait.PropertyChanges or {}) do
    if type(change.ChangeValue) == "table" then change.ChangeValue = change.ChangeValue[args.Rarity] end
  end
  return trait
end
function HeroHasTrait(name) return GetTraitNameCount(CurrentRun.Hero, name) > 0 end
-- UpgradeManager.lua:30
local function applyWeaponChange(unit, name, change, value)
  SetWeaponProperty({ WeaponName = name, EffectName = change.EffectName, Property = change.WeaponProperty or change.ProjectileProperty
    or change.EffectProperty, Value = value, ValueChangeType = change.ChangeType })
  for _, linked in pairs(not change.ExcludeLinked and WeaponSets.LinkedWeaponUpgrades[name] or {}) do applyWeaponChange(unit, linked, change, value) end
end
-- UpgradeManager.lua:111
function ApplyUnitPropertyChange(unit, change, lua, reverse)
  if change.TraitName and not HeroHasTrait(change.TraitName) then return end
  local value = change.ChangeValue
  if reverse then
    if type(value) ~= "number" then return end
    if change.ChangeType == "Multiply" then value = 1 / value elseif change.ChangeType == "Add" then value = -value end
  end
  local args = { Value = value, ValueChangeType = change.ChangeType }
  if change.UnitProperty then unit.properties[change.UnitProperty] = changed(unit.properties[change.UnitProperty] or 0, args) end
  if change.LifeProperty then unit.properties[change.LifeProperty] = changed(unit.properties[change.LifeProperty], args) end
  if lua and change.LuaProperty then unit[change.LuaProperty] = changed(unit[change.LuaProperty], args) end
  if change.WeaponProperty or change.ProjectileProperty or change.EffectProperty then
    if change.WeaponName then applyWeaponChange(unit, change.WeaponName, change, value) end
    for _, name in pairs(change.WeaponNames or {}) do applyWeaponChange(unit, name, change, value) end
  end
end
function ApplyUnitPropertyChanges(unit, changes, lua, reverse)
  for _, change in ipairs(changes or {}) do ApplyUnitPropertyChange(unit, change, lua, reverse) end
end
-- UpgradeManager.lua:501 and TraitScripts.lua:1393
function ApplyTraitUpgrade(unit, lua)
  for _, trait in pairs(unit.Traits) do
    for _, key in ipairs({ "PreEquipWeapons", "AddOnFireWeapons" }) do
      for _, name in pairs(trait[key] or {}) do EquipWeapon({ Name = name }) end
    end
    ApplyUnitPropertyChanges(unit, trait.PropertyChanges, lua)
  end
end
function ApplyMetaUpgrades(unit) mirror(unit) end
function ApplyMetaModifierHeroUpgrades() end
-- UpgradeManager.lua:240, 328, 361
function ApplyAllTraitWeapons(unit)
  for _, trait in pairs(unit.Traits) do
    for _, name in pairs(trait.LegalOnFireWeapons or {}) do
      unit.OnFireWeapons[name] = unit.OnFireWeapons[name] or {}
      for _, fired in pairs(trait.AddOnFireWeapons) do unit.OnFireWeapons[name][fired] = true end
    end
  end
end
-- TraitScripts.lua:832
function AddTraitToHero(args)
  local unit = CurrentRun.Hero
  local trait = args.TraitData or GetProcessedTraitData({ TraitName = args.TraitName, Rarity = args.Rarity })
  GameState.TraitsTaken[trait.Name] = true
  table.insert(unit.Traits, trait)
  ApplyUnitPropertyChanges(unit, trait.PropertyChanges, true)
  local setup = trait.SetupFunction
  if setup then _G[setup.Name](unit, setup.Args) end
end
-- TraitScripts.lua:1180
function RemoveTraitData(unit, trait)
  removeValue(unit.Traits, trait)
  ApplyUnitPropertyChanges(unit, trait.PropertyChanges, true, true)
  for _, name in pairs(trait.LegalOnFireWeapons or {}) do unit.OnFireWeapons[name] = nil end
end
-- UpgradeManager.lua:622
function PermanentSwitchWeapon(_, name) SwapWeapon({ Name = GetEquippedWeapon(), SwapWeaponName = name, StompOriginalWeapon = true }) end
local damageBonusSetups = 0
function SetupSuperDamageBonus() damageBonusSetups = damageBonusSetups + 1 end
-- Powers.lua:1062, 1112
function SetupAmmoLoad(unit)
  CurrentRun.CurrentRoom.LoadedAmmo, unit.StoredAmmo = 0, {}
  SwapWeapon({ Name = "RangedWeapon", SwapWeaponName = "LoadAmmoApplicator" })
end
function RemoveAmmoLoad()
  UnequipWeapon({ Names = { "LoadAmmoApplicator", "RangedWeapon" } })
  EquipWeapon({ Name = "RangedWeapon" })
  Destroy({ Ids = packs })
  RunWeaponMethod({ Method = "RefillAmmo" })
end
-- Combat.lua:3716
function CheckDashOverride()
  SetWeaponProperty({ WeaponName = "RushWeapon", Property = "BlinkMaxRange", Value = 400 })
end
function UpdateAmmoUI() end
function UpdateGunUI() end
function RangedLastAmmoPresentation() end
function ReloadRangedAmmo() end
function CheckAmmoDrop(_, _, data, count) -- RoomManager.lua:3017
  for _ = 1, count or data.Count do data.Count = data.Count - 1; packs[#packs + 1] = 900 + #packs end
end
-- RoomManager.lua:2240: equip, Mirror, traits, setup functions, trait weapons.
function SetupHeroObject(run)
  local unit = run.Hero
  MapState, equipped, swaps, packs = {}, {}, {}, {}
  unit.properties = { Speed = 540, DodgeChance = 0 }
  for _, name in ipairs({ "RushWeapon", "RangedWeapon", GetEquippedWeapon() }) do EquipWeapon({ Name = name }) end
  EquipWeapon({ Names = WeaponSets.HeroWeaponSets[GetEquippedWeapon()] })
  ApplyMetaUpgrades(unit)
  ApplyTraitUpgrade(unit, false)
  for _, trait in pairs(unit.Traits) do
    if trait.SetupFunction then _G[trait.SetupFunction.Name](unit, trait.SetupFunction.Args) end
  end
  ApplyAllTraitWeapons(unit)
  ammo = capacity()
end

local stockDrop, stockReload = CheckAmmoDrop, ReloadRangedAmmo
local runtime = assert(load(SOURCE))()
local function begin(weapon, names)
  CurrentRun.Hero = newHero(10)
  local unit = CurrentRun.Hero
  unit.Weapons = { [weapon] = true, RangedWeapon = true, RushWeapon = true }
  unit.Traits, unit.OnFireWeapons, CurrentRun.CurrentRoom = {}, {}, {}
  SetupHeroObject(CurrentRun)
  for _, name in ipairs(names) do AddTraitToHero({ TraitName = name, Rarity = "Common" }) end
  GameState.TraitsTaken = { SwordBaseUpgradeTrait = true }
  GameState.LastWeaponUpgradeData = { [weapon] = { Index = 1 } }
  GameState.WeaponUnlocks = { [weapon] = { 3 } }
  SetupHeroObject(CurrentRun)
  CheckDashOverride()
  return unit
end
local function saved() return copy({ GameState.LastWeaponUpgradeData, GameState.WeaponUnlocks, GameState.TraitsTaken }) end
local function state()
  return { weapons = equipped, swaps = swaps, unit = CurrentRun.Hero.properties, fire = CurrentRun.Hero.OnFireWeapons }
end
local function same(actual, expected, path)
  if type(actual) == "table" and type(expected) == "table" then
    for key in pairs(actual) do same(actual[key], expected[key], path .. "." .. tostring(key)) end
    for key in pairs(expected) do if actual[key] == nil then same(nil, expected[key], path .. "." .. tostring(key)) end end
  elseif type(actual) == "number" and type(expected) == "number" then
    assert(math.abs(actual - expected) < 0.00001, path .. ": " .. actual .. " ~= " .. expected)
  else assert(actual == expected, path .. ": " .. tostring(actual) .. " ~= " .. tostring(expected)) end
end
-- The next chamber rebuilds the hero from Hero.Traits. Nothing may change there.
local function matchesNextRoom()
  local live = copy(state())
  SetupHeroObject(CurrentRun)
  CheckDashOverride()
  local loaded = copy(state())
  -- The Shield's own charge events write this value; a fresh dash has none.
  for _, rush in ipairs(WeaponSets.HeroRushWeapons) do if live.weapons[rush].Enabled == true then live.weapons[rush].Enabled = nil end end
  same(live, loaded, "next room")
end

-- Stygius with a full build: Hermes, Athena, two Hammers and a Call bonus.
local hero = begin("SwordWeapon", { "SwordBaseUpgradeTrait", "HermesWeaponTrait", "AthenaWeaponTrait",
  "SwordSecondaryWaveTrait", "SwordHeavySecondStrikeTrait", "WrathDamageBuffTrait" })
near(equipped.SwordWeapon.ChargeTime, 0.97 * 0.9)
near(hero.properties.Speed, 540 * 1.03)
local before, setups = saved(), damageBonusSetups
runtime.apply_aspect("SwordConsecrationTrait", "Epic")
local first = hero.Traits[1] or {}
assert(first.Name == "SwordConsecrationTrait" and first.Rarity == "Epic" and #hero.Traits == 6,
  "the Aspect lost its place among the traits")
assert(equipped.SwordWeapon.ChargeTime, "the build was not applied to the new weapon")
near(equipped.SwordWeapon.ChargeTime, 0.25 * 0.9)
near(equipped.SwordWeapon2.ChargeTime, 0.35 * 0.9 * 1.56)
near(equipped.SwordWeapon3.ChargeTime, 0.9)
assert(equipped.SwordWeapon.FireFx == "SwordSwipeC-Athena-Arthur", "a boon ignored the new Aspect")
near(hero.properties.Speed, 540)
assert(hero.MaxHealth == 150, "the health of Excalibur was not given")
assert(hero.OnFireWeapons.SwordParry.ConsecrationField and hero.OnFireWeapons.SwordParry.SwordNovaWave,
  "a Hammer lost its Special")
assert(swaps.SwordWeapon == "SwordWeapon2", "World Splitter lost its strike")
assert(damageBonusSetups == setups, "another trait was set up twice")
same(saved(), before, "save")
matchesNextRoom()
-- Back to the first Aspect at another rank. Absolute values leave with theirs.
runtime.apply_aspect("SwordBaseUpgradeTrait", "Legendary")
near(equipped.SwordWeapon.ChargeTime, 0.85 * 0.9)
assert(equipped.SwordWeapon.FireFx == "SwordSwipeAFlipped-Athena", "a boon kept the old Aspect's look")
near(hero.properties.Speed, 540 * 1.15)
assert(hero.MaxHealth == 100 and not hero.OnFireWeapons.SwordParry.ConsecrationField)
same(saved(), before, "save")
matchesNextRoom()
-- The same Aspect at the same rank does nothing; repeated switches do not drift.
local count = unequips
runtime.apply_aspect("SwordBaseUpgradeTrait", "Legendary")
assert(unequips == count, "an Aspect that is already applied was applied again")
for _ = 1, 5 do
  runtime.apply_aspect("SwordConsecrationTrait", "Common")
  runtime.apply_aspect("SwordBaseUpgradeTrait", "Legendary")
end
near(equipped.SwordWeapon.ChargeTime, 0.85 * 0.9)
near(hero.properties.Speed, 540 * 1.15)

-- Trainer multipliers are applied once, on top of the new Aspect.
runtime.configure({ attackSpeedMultiplier = 2, attackSpeedMultiplierLocked = true, moveSpeedMultiplier = 1.5, moveSpeedMultiplierLocked = true })
near(equipped.SwordWeapon.ChargeTime, 0.85 * 0.9 / 2)
runtime.apply_aspect("SwordConsecrationTrait", "Common")
near(equipped.SwordWeapon.ChargeTime, 0.25 * 0.9 / 2)
near(hero.properties.Speed, 540 * 1.5)
matchesNextRoom()
runtime.disable_all()
near(equipped.SwordWeapon.ChargeTime, 0.25 * 0.9)
near(hero.properties.Speed, 540)

-- The worker reaches the switch through the game's own thread list.
runtime.submit_trait_command("aspect-1", "apply_aspect", table.pack("SwordBaseUpgradeTrait", "Common"))
assert(hero.Traits[1].Name == "SwordConsecrationTrait", "the switch ran inside the debugger call")
assert(coroutine.resume(_threads[#_threads].thread))
assert(hero.Traits[1].Name == "SwordBaseUpgradeTrait" and runtime.traitCommand.state == "complete", runtime.traitCommand.error)

-- Only what cannot be done is refused, and a refusal changes nothing.
local live = copy(state())
expectError("hades.error.traitWeaponRequired", function() runtime.apply_aspect("BowLoadAmmoTrait", "Common") end)
expectError("hades.error.traitWeaponRequired", function() runtime.apply_aspect("HermesWeaponTrait", "Common") end)
expectError("hades.error.invalidValue", function() runtime.apply_aspect("SwordConsecrationTrait", "Mythic") end)
CurrentDeathAreaRoom = {}
expectError("hades.error.forceEquipmentUnavailable", function() runtime.apply_aspect("SwordConsecrationTrait", "Common") end)
CurrentDeathAreaRoom = nil
same(state(), live, "refusal")

-- The Aspect of Hera loads the Cast into the bow. Four Bloodstones are lodged.
hero = begin("BowWeapon", { "BowBaseUpgradeTrait" })
assert(ammo == 4, "Infernal Soul is missing")
local lodged = {}
for index = 1, 4 do ammo = ammo - 1; lodged[index] = { Count = 1 } end
CheckAmmoDrop(CurrentRun, 1, { Count = 1 })
local ownsDrop, ownsReload = CheckAmmoDrop, ReloadRangedAmmo
local prior, priorUnequips = copy(state()), unequips
-- Both settlement paths must still be ours before replacing the Cast.
-- A failed capability check does not consume the dropped or lodged stones.
CheckAmmoDrop = stockDrop
expectError("hades.error.unsupportedTrait", function() runtime.apply_aspect("BowLoadAmmoTrait", "Common") end)
CheckAmmoDrop = ownsDrop
ReloadRangedAmmo = stockReload
expectError("hades.error.unsupportedTrait", function() runtime.apply_aspect("BowLoadAmmoTrait", "Common") end)
ReloadRangedAmmo = ownsReload
same(state(), prior, "lost settlement owner")
assert(ammo == 0 and #packs == 1 and unequips == priorUnequips and hero.Traits[1].Name == "BowBaseUpgradeTrait",
  "a refused Aspect changed the Cast")
runtime.apply_aspect("BowLoadAmmoTrait", "Common")
assert(swaps.RangedWeapon == "LoadAmmoApplicator" and equipped.RangedWeapon.Cooldown == 0, "the Cast is not loaded into the bow")
assert(ammo == 4 and equipped.RangedWeapon.MaxAmmo == 4 and #packs == 0, "the Cast was not refilled once")
for _, stone in ipairs(lodged) do CheckAmmoDrop(CurrentRun, 1, stone); assert(stone.Count == 0) end
assert(#packs == 0, "lodged Bloodstones came back on top of a full Cast")
matchesNextRoom()
CurrentRun.CurrentRoom.LoadedAmmo, ammo = 2, 2
ReloadRangedAmmo = stockReload
-- Selecting the already held Aspect is not a refill, but removing it is.
runtime.apply_aspect("BowLoadAmmoTrait", "Common")
expectError("hades.error.unsupportedTrait", function() runtime.apply_aspect("BowBaseUpgradeTrait", "Common") end)
assert(CurrentRun.CurrentRoom.LoadedAmmo == 2 and ammo == 2 and hero.Traits[1].Name == "BowLoadAmmoTrait")
ReloadRangedAmmo = ownsReload
runtime.apply_aspect("BowBaseUpgradeTrait", "Common")
assert(swaps.RangedWeapon == nil and equipped.RangedWeapon.Cooldown == nil and ammo == 4, "the Cast stayed in the bow")
assert(CurrentRun.CurrentRoom.LoadedAmmo == 0, "the bow kept loaded Bloodstones")
matchesNextRoom()

-- Combat.lua:2206 disables the dash while a Bull Rush charges.
hero = begin("ShieldWeapon", { "ShieldBaseUpgradeTrait" })
SetWeaponProperty({ WeaponName = "RushWeapon", Property = "Enabled", Value = false })
runtime.apply_aspect("ShieldTwoShieldTrait", "Common")
assert(equipped.RushWeapon.Enabled ~= false, "the dash stayed disabled")
near(equipped.ShieldThrow.DamageLow, 10)
matchesNextRoom()

-- The native grant counts the Aspect before its setup. A failed setup must
-- leave that permanent count exactly as it was, without claiming the run
-- itself is unchanged or replaying the partially executed command.
hero = begin("BowWeapon", { "BowBaseUpgradeTrait" })
local progress = GameState.TraitsTaken
assert(progress.BowLoadAmmoTrait == nil)
SetupAmmoLoad = function() error("native setup failed") end
runtime.submit_trait_command("aspect-failed", "apply_aspect", table.pack("BowLoadAmmoTrait", "Common"))
assert(coroutine.resume(_threads[#_threads].thread))
assert(runtime.traitCommand.state == "error" and runtime.traitCommand.mutationStarted,
  "the native setup failure was reported as an unstarted action")
assert(progress.BowLoadAmmoTrait == nil, "native error left permanent quest progress")
'''

# Plausible wrong versions of the switch, each with the check that catches it.
WRONG = {
    "keep the old weapon": ("  for _, name in ipairs(order) do UnequipWeapon({ DestinationId = unit.ObjectId, Name = name }) end\n", "", "~="),
    "append the Aspect": ("  aspects.place(unit, current, position)\n", "", "lost its place"),
    "apply unit changes again": ("  _G.ApplyUnitPropertyChange = function(target, change, _, reverse)\n",
                                 "  _G.ApplyUnitPropertyChange = function(target, change, lua, reverse)\n"
                                 "    if #(change.WeaponNames or {}) == 0 and not change.WeaponName then return original(target, change, lua, reverse) end\n", "~="),
    "skip the boons": ("    ApplyTraitUpgrade(unit, false)\n", "", "the build was not applied"),
    "skip the Mirror": ("    ApplyMetaUpgrades(unit, false)\n", "", "was not refilled once"),
    "skip trait weapons": ("  ApplyAllTraitWeapons(unit)\n  return affected\n", "  return affected\n", "a Hammer lost its Special"),
    "forget World Splitter": (' or setup.Name == "PermanentSwitchWeapon"', "", "World Splitter lost its strike"),
    "set up every trait": ('if setup and (trait == current or setup.Name == "PermanentSwitchWeapon") then', "if setup then", "set up twice"),
    "earn the Aspect": ("  progress[name] = taken\n", "", "save"),
    "equip it for later runs": ("  progress[name] = taken\n",
                                "  progress[name] = taken\n  GameState.LastWeaponUpgradeData[weapon] = { Index = 2 }\n", "save"),
    "refill without settlement": ('  assert(not refills or infiniteCast.settlementOwned(), "hades.error.unsupportedTrait")\n', "", "hades.error.outcomeUnknown"),
    "let Bloodstones pile up": ("  if refills then infiniteCast.map = MapState end\n", "", "on top of a full Cast"),
    "leave permanent quest progress on failure": ("  progress[name] = taken\n  -- Do not report",
                                                "  if ok then progress[name] = taken end\n  -- Do not report", "native error left permanent quest progress"),
    "leave the dash disabled": ('Property = "Enabled", Value = true })', 'Property = "Enabled", Value = false })', "the dash stayed disabled"),
    "keep multipliers mounted": ("  suspendProperties(unit)\n  runtime.propertyDepth = runtime.propertyDepth + 1\n  -- Native unequip",
                                 "  runtime.propertyDepth = runtime.propertyDepth + 1\n  -- Native unequip", "~="),
}


def run(source):
    script = "local SOURCE=" + json.dumps(source) + "\n" + RUNTIME_FIXTURE + JOURNEY
    return subprocess.run([LUA, "-"], input=script, text=True, capture_output=True)


SOURCE = resident_asset().read_text(encoding="utf-8")
result = run(SOURCE)
assert result.returncode == 0, result.stderr
for name, (old, new, caught) in WRONG.items():
    assert SOURCE.count(old) == 1, f"{name}: the runtime no longer contains the changed line once"
    result = run(SOURCE.replace(old, new))
    message = result.stderr.splitlines()[0] if result.stderr else ""
    assert result.returncode != 0 and caught in message, f"{name}: {message or 'not caught'}"
print("hades_run_aspect_ok")
