
import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
LUA = require_lua52("Hades II exact standalone effects")
RUNTIME = ROOT / "Modules/hades2/backend/runtime/hades.lua"

SCENARIO = r"""
SessionState = {}
GameState = { Resources = {}, LifetimeResourcesGained = {}, RunHistory = {}, WorldUpgrades = {} }
ResourceData = {}
ResourceDisplayOrderData = {}
TraitElementData = {}
LootData = {}
RewardStoreData = {}
UnitSetData = {}
MapState = { RoomRequiredObjects = {} }
LootObjects = {}
UpdateTimers = function() end
CurrentRun = {
  CurrentRoom = {},
  Hero = {
    ObjectId = 1, Health = 70, MaxHealth = 100, Mana = 20, MaxMana = 50,
    HealthBuffer = 0, Elements = {}, Traits = {}, TraitDictionary = {}, Weapons = {},
  },
}
local hero = CurrentRun.Hero
local elementTraits = {
  AirEssence = { "AirBoost", "Air" }, EarthEssence = { "EarthBoost", "Earth" },
  FireEssence = { "FireBoost", "Fire" }, WaterEssence = { "WaterBoost", "Water" },
  ElementalEssence = { "ElementalBoost", "Air", "Earth", "Fire", "Water" },
}
TraitData = {}
ConsumableData = {
  MaxHealthDrop = { AddMaxHealth = 25 }, EmptyMaxHealthDrop = { AddMaxHealth = 25 },
  MaxManaDrop = { AddMaxMana = 30 }, ArmorBoost = { AddArmor = 20 },
  LimitedManaRegenDrop = { UseFunctionName = "AddLimitedManaRegen", UseFunctionArgs = { Amount = 500 } },
  LimitedSwapTraitDrop = { UseFunctionName = "AddLimitedSwapTrait", UseFunctionArgs = { Amount = 1 } },
}
local expected = {}
local function define(name, family)
  TraitData[name] = { Name = name }
  expected[name] = family or "other"
end
for name, data in pairs(elementTraits) do
  define(name)
  ConsumableData[data[1]] = {
    UseFunctionNames = { "AddTraitToHero" }, UseFunctionArgs = { { TraitName = name } },
    GameStateRequirements = { elementalUnlock = true },
  }
end
for _, name in ipairs({
  "RoomRewardMaxHealthTrait", "RoomRewardEmptyMaxHealthTrait", "RoomRewardMaxManaTrait",
  "SuitInherentSpeedBoon", "UnusedWeaponBonusTrait", "UnusedWeaponBonusTrait2",
  "DummyBloodDisplayBoon", "GodModeTrait", "InfernalContractBoon", "SurfacePenalty",
  "ManaOverTimeRefundTrait", "ErisCurseTrait", "FallbackGold",
  "PersistentDionysusSkipKeepsake", "StorePendingDeliveryItem",
}) do define(name) end
define("MinorArmorBoon", "costume")
TraitData.MinorArmorBoon.InheritFrom = { "CostumeTrait" }
define("LimitedSwapBonusTrait", "temporary")
TraitData.LimitedSwapBonusTrait.InheritFrom = { "ShopTrait" }
TraitData.SkipEncounterKeepsake = { Name = "SkipEncounterKeepsake" }
ScreenData = { KeepsakeRack = { ItemOrder = { "SkipEncounterKeepsake" } } }

local function mount(name)
  local trait = { Name = name, Id = #hero.Traits + 1, InheritFrom = TraitData[name].InheritFrom }
  hero.Traits[#hero.Traits + 1] = trait
  local matching = hero.TraitDictionary[name] or {}
  matching[#matching + 1] = trait
  hero.TraitDictionary[name] = matching
  return trait
end
function GetHeroTrait(name)
  return hero.TraitDictionary[name] and hero.TraitDictionary[name][1]
end
local aresOwner = false
function HeroHasTrait(name)
  return GetHeroTrait(name) ~= nil or (name == "AresManaBoon" and aresOwner)
end
function IsGameStateEligible(_, requirements)
  return not requirements or not requirements.elementalUnlock or GameState.WorldUpgrades.WorldUpgradeElementalBoons
end
function AddTraitToHero(args)
  assert(not args.Rarity and not args.StackNum)
  if args.TraitName == "GodModeTrait" then return mount(args.TraitName) end
  local data = assert(elementTraits[args.TraitName])
  for index = 2, #data do
    local element = data[index]
    hero.Elements[element] = (hero.Elements[element] or 0) + 1
  end
  return mount(args.TraitName)
end
function SetupBloodDropDisplay()
  assert(aresOwner)
  mount("DummyBloodDisplayBoon")
end
function AddMaxHealth(amount, _, args)
  assert(args.Silent and not args.Thread and not args.Delay)
  hero.MaxHealth = hero.MaxHealth + amount
  if not args.NoHealing then hero.Health = hero.Health + amount end
  mount(args.NoHealing and "RoomRewardEmptyMaxHealthTrait" or "RoomRewardMaxHealthTrait")
end
function AddMaxMana(amount, _, args)
  assert(args.Silent and not args.Thread and not args.Delay)
  hero.MaxMana = hero.MaxMana + amount
  mount("RoomRewardMaxManaTrait")
end
function AddArmor(amount, args)
  assert(args.Silent and not args.Thread and not args.Delay)
  local armor = GetHeroTrait("MinorArmorBoon") or mount("MinorArmorBoon")
  armor.CurrentArmor = (armor.CurrentArmor or 0) + amount
  hero.HealthBuffer = armor.CurrentArmor
end
function AddLimitedManaRegen(args)
  local trait = GetHeroTrait("ManaOverTimeRefundTrait") or mount("ManaOverTimeRefundTrait")
  trait.TotalManaRecovered = (trait.TotalManaRecovered or 0) + args.Amount
end
function AddLimitedSwapTrait(args)
  local trait = GetHeroTrait("LimitedSwapBonusTrait") or mount("LimitedSwapBonusTrait")
  trait.Uses = (trait.Uses or 0) + args.Amount
end
local equippedWeapon = "WeaponStaffSwing"
function GetEquippedWeapon() return equippedWeapon end
function ApplySprintSpeedIncrease()
  assert(equippedWeapon == "WeaponSuit")
  mount("SuitInherentSpeedBoon")
end
function AddTrait(unit, name)
  assert(unit == hero and (name == "UnusedWeaponBonusTrait" or name == "UnusedWeaponBonusTrait2"))
  mount(name)
end

dofile(arg[1])
local M = assert(__MacGamingTrainerV1)
dofile(arg[2])
M.session, M.run, M.hero = SessionState, CurrentRun, hero
local listed = {}
for _, row in ipairs(M.dispatch("status", { includeCatalogs = true }).rewards) do
  if row.acquisitionMode == "standaloneEffect" then
    assert(row.id == "effect:" .. row.trait and row.group == "exact")
    assert(expected[row.trait] == row.family and not listed[row.trait])
    assert(#row.rarities == 0 and row.supportsLevel == false)
    listed[row.trait] = true
  end
end
for name in pairs(expected) do assert(listed[name], "missing exact effect: " .. name) end
assert(not listed.RestedFamiliarResourceBonus, "retired source reference is not an active trait")

local request = 0
local function acquire(name, params)
  params = params or {}
  request = request + 1
  params.reward = "effect:" .. name
  params.requestId = params.requestId or ("effect-" .. request)
  return M.dispatch("spawn_reward", params)
end
local function blocked(name, message, params)
  local count = #hero.Traits
  local ok, result = pcall(acquire, name, params)
  assert(not ok and tostring(result):find(message, 1, true), tostring(result))
  assert(#hero.Traits == count and not M.terminalActionUnknown)
end

blocked("FireEssence", "Divination of the Elements")
GameState.WorldUpgrades.WorldUpgradeElementalBoons = true
blocked("FireEssence", "does not support the requested rarity", { rarity = "Rare" })
blocked("FireEssence", "does not support the requested level", { level = 2 })
for name in pairs(elementTraits) do acquire(name) end
local receipt = acquire("FireEssence", { requestId = "once" })
assert(receipt.applied and not receipt.duplicate)
assert(acquire("FireEssence", { requestId = "once" }).duplicate)
assert(hero.Elements.Fire == 3 and hero.Elements.Air == 2 and hero.Elements.Water == 2 and hero.Elements.Earth == 2)

acquire("RoomRewardMaxHealthTrait")
assert(hero.Health == 95 and hero.MaxHealth == 125 and HeroHasTrait("RoomRewardMaxHealthTrait"))
acquire("RoomRewardEmptyMaxHealthTrait")
assert(hero.Health == 95 and hero.MaxHealth == 150 and HeroHasTrait("RoomRewardEmptyMaxHealthTrait"))
acquire("RoomRewardMaxManaTrait")
assert(hero.MaxMana == 80 and HeroHasTrait("RoomRewardMaxManaTrait"))
acquire("MinorArmorBoon")
local armor = GetHeroTrait("MinorArmorBoon")
acquire("MinorArmorBoon")
assert(armor == GetHeroTrait("MinorArmorBoon") and armor.CurrentArmor == 40 and hero.HealthBuffer == 40)
acquire("ManaOverTimeRefundTrait")
acquire("ManaOverTimeRefundTrait")
assert(GetHeroTrait("ManaOverTimeRefundTrait").TotalManaRecovered == 1000)
acquire("LimitedSwapBonusTrait")
acquire("LimitedSwapBonusTrait")
assert(GetHeroTrait("LimitedSwapBonusTrait").Uses == 2)

blocked("SuitInherentSpeedBoon", "requires the Black Coat")
equippedWeapon = "WeaponSuit"
acquire("SuitInherentSpeedBoon")
blocked("SuitInherentSpeedBoon", "already owned")

blocked("UnusedWeaponBonusTrait", "marked weapon and matching incantation")
GameState.WorldUpgrades.WorldUpgradeUnusedWeaponBonus = true
PrevRun = { BonusUnusedWeaponName = "WeaponSuit" }
CurrentRun.BonusUnusedWeaponName = "WeaponStaffSwing"
blocked("UnusedWeaponBonusTrait", "marked weapon and matching incantation")
hero.Weapons.WeaponSuit = true
blocked("UnusedWeaponBonusTrait2", "marked weapon and matching incantation")
acquire("UnusedWeaponBonusTrait")
GameState.WorldUpgrades.WorldUpgradeUnusedWeaponBonusT2 = true
blocked("UnusedWeaponBonusTrait2", "marked weapon and matching incantation")
for index, trait in ipairs(hero.Traits) do
  if trait.Name == "UnusedWeaponBonusTrait" then
    table.remove(hero.Traits, index)
    hero.TraitDictionary[trait.Name] = nil
    break
  end
end
GameState.RunHistory[1] = PrevRun
PrevRun = nil
acquire("UnusedWeaponBonusTrait2")

blocked("InfernalContractBoon", "awarded by its native encounter")
blocked("SurfacePenalty", "applied by the opening story event")

-- These mounted effects belong to native transactions, not freestanding
-- grants. Offering their identity must preserve the owner's pending work.
local purchased = { Name = "SpellDrop", Purchased = true, RoomDelay = 3 }
CurrentRun.CurrentRoom.Store = { StoreOptions = { purchased } }
CurrentRun.PendingSpellDrop = true
CurrentRun.ErisCurseStartingDepth = 4
GameState.LastAwardTrait = "SkipEncounterKeepsake"
CurrentRun.KeepsakeCache = { "SkipEncounterKeepsake" }
local ownerCalls = 0
ApplyErisCurse = function() ownerCalls = ownerCalls + 1 end
GiveRandomConsumables = function() ownerCalls = ownerCalls + 1 end
DionysusSkipTrait = function() ownerCalls = ownerCalls + 1 end
HandleSurfaceShopAction = function() ownerCalls = ownerCalls + 1 end
for _ = 1, 2 do
  blocked("ErisCurseTrait", "requires its native story interaction", { requestId = "eris-owner" })
  blocked("FallbackGold", "requires an exhausted native boon choice", { requestId = "fallback-owner" })
  blocked("PersistentDionysusSkipKeepsake", "requires its native keepsake acquisition", { requestId = "keepsake-owner" })
  blocked("StorePendingDeliveryItem", "requires a native Surface Shop purchase", { requestId = "delivery-owner" })
end
assert(ownerCalls == 0 and CurrentRun.ErisCurseStartingDepth == 4)
assert(CurrentRun.CurrentRoom.Store.StoreOptions[1] == purchased and purchased.Purchased and purchased.RoomDelay == 3)
assert(CurrentRun.PendingSpellDrop and GameState.LastAwardTrait == "SkipEncounterKeepsake")
assert(CurrentRun.KeepsakeCache[1] == "SkipEncounterKeepsake" and #CurrentRun.KeepsakeCache == 1)
-- A subsequent native acquisition remains observable under the same target
-- identity. The delivery keeps its particular item and encounter countdown.
mount("ErisCurseTrait")
mount("FallbackGold")
local persistent = mount("PersistentDionysusSkipKeepsake")
persistent.RemainingUses, persistent.SkipEncounterChance = 2, 0.37
local delivery = mount("StorePendingDeliveryItem")
delivery.RemainingUses, delivery.UsesAsEncounters = 3, true
delivery.OnExpire = { SpawnShopItem = purchased }
blocked("StorePendingDeliveryItem", "already owned")
assert(delivery.RemainingUses == 3 and delivery.OnExpire.SpawnShopItem == purchased)
assert(persistent.RemainingUses == 2 and persistent.SkipEncounterChance == 0.37)

blocked("DummyBloodDisplayBoon", "requires an active Ares boon")
aresOwner = true
acquire("DummyBloodDisplayBoon")
blocked("GodModeTrait", "requires the native God Mode setting")
ConfigOptionCache = { EasyMode = true }
acquire("GodModeTrait")

local live = {}
for _, trait in ipairs(M.dispatch("status", { includeCatalogs = false }).currentRunTraits) do
  assert(listed[trait.name] and expected[trait.name] == trait.family, trait.name .. ": " .. trait.family)
  live[trait.name] = true
end
for name in pairs(expected) do
  if name ~= "UnusedWeaponBonusTrait" and name ~= "InfernalContractBoon" and name ~= "SurfacePenalty" then
    assert(live[name], "missing managed trait: " .. name)
  end
end

-- The coverage boundary is the actual Boon Management inventory, rather than
-- the seed list above. An owner-mounted effect outside a reward pool must join
-- the exact catalog, including after the native reward catalog was cached.
assert(M.catalogCache.rewards)
TraitData.SyntheticManagedOwnerEffect = { Name = "SyntheticManagedOwnerEffect" }
local first = mount("SyntheticManagedOwnerEffect")
first.CustomTitle, first.SourceId = "SyntheticOwnerTitle", "SyntheticOwner"
local second = mount("SyntheticManagedOwnerEffect")
second.CustomTitle, second.SourceId = first.CustomTitle, first.SourceId
local snapshot = M.dispatch("status", { includeCatalogs = true })
local exact, observedCount = {}, 0
for _, row in ipairs(snapshot.rewards) do
  if row.group == "exact" then exact[row.trait] = row end
  if row.trait == first.Name then observedCount = observedCount + 1 end
end
assert(observedCount == 1, "physical duplicates must share one acquisition target")
for _, row in ipairs(snapshot.currentRunTraits) do
  assert(exact[row.name], "managed inventory target omitted: " .. row.name)
  if row.name == first.Name then
    assert(exact[row.name].family == row.family and exact[row.name].displayId == row.displayId)
    assert(exact[row.name].sourceId == row.sourceId)
  end
end
local ok, message = pcall(M.dispatch, "spawn_reward", {
  reward = exact[first.Name].id, requestId = "observed-owner", includeCatalogs = false,
})
assert(not ok and tostring(message):find("already owned", 1, true) and not M.terminalActionUnknown)
assert(ownerCalls == 0 and hero.Traits[#hero.Traits] == second)
table.remove(hero.Traits)
table.remove(hero.Traits)
hero.TraitDictionary[first.Name] = nil
for _, row in ipairs(M.dispatch("status", { includeCatalogs = true }).rewards) do
  assert(row.trait ~= first.Name, "unmounted target survived in the cached reward catalog")
end

-- The persistent effect has a legitimate acquisition owner: equipping the
-- original Keepsake. Native processing supplies its earned rank and lifetime.
for index = #hero.Traits, 1, -1 do
  if hero.Traits[index] == persistent then table.remove(hero.Traits, index) end
end
hero.TraitDictionary.PersistentDionysusSkipKeepsake = nil
TraitData.SkipEncounterKeepsake.AcquireFunctionName = "DionysusSkipTrait"
TraitData.SkipEncounterKeepsake.AcquireFunctionArgs = { RemainingUses = { BaseValue = 1 }, SkipEncounterChance = 0.37 }
GameState.LastAwardTrait = nil
GameState.KeepsakeChambers = { SkipEncounterKeepsake = 17 }
local progress = GameState.KeepsakeChambers
CurrentRun.KeepsakeCache, CurrentRun.BlockedKeepsakes = {}, {}
local unlocked, failNative = false, false
GetKeepsakeData = function() return { GiftLevelData = { GameStateRequirements = {} } } end
IsGameStateEligible = function() return unlocked end
CanFreeSwapKeepsakes = function() return false end
UnequipKeepsake = function() error("no previous Keepsake") end
UpdateFateStatus = function() end
DionysusSkipTrait = function(args, owner)
  ownerCalls = ownerCalls + 1
  local derived = mount("PersistentDionysusSkipKeepsake")
  derived.Rarity = owner.Rarity
  derived.RemainingUses, derived.SkipEncounterChance = args.RemainingUses, args.SkipEncounterChance
  derived.ActivatedThisBiome = false
  if failNative then error("synthetic native Keepsake acknowledgement failure") end
end
EquipKeepsake = function(unit, name, args)
  assert(unit == hero and name == "SkipEncounterKeepsake" and GameState.LastAwardTrait == name)
  assert(args.FromLoot and args.AddToCache and not args.ForceRarity)
  local owner = mount(name)
  owner.Rarity = GameState.KeepsakeChambers[name] >= 10 and "Rare" or "Common"
  local nativeArgs = TraitData[name].AcquireFunctionArgs
  owner.AcquireFunctionArgs = {
    RemainingUses = nativeArgs.RemainingUses.BaseValue * (owner.Rarity == "Rare" and 2 or 1),
    SkipEncounterChance = nativeArgs.SkipEncounterChance,
  }
  DionysusSkipTrait(owner.AcquireFunctionArgs, owner)
  CurrentRun.KeepsakeCache[#CurrentRun.KeepsakeCache + 1] = name
end
blocked("PersistentDionysusSkipKeepsake", "Keepsake is not unlocked")
unlocked = true
CurrentRun.BlockedKeepsakes = { "SkipEncounterKeepsake" }
blocked("PersistentDionysusSkipKeepsake", "Keepsake is blocked for this run")
CurrentRun.BlockedKeepsakes = {}
blocked("PersistentDionysusSkipKeepsake", "does not support the requested rarity", { rarity = "Epic" })
blocked("PersistentDionysusSkipKeepsake", "does not support the requested level", { level = 2 })
assert(ownerCalls == 0)
if arg[3] == "keepsake-hero" or arg[3] == "derived-keepsake-hero" then
  local originalState, equipCalls, unequipCalls = GameState, 0, 0
  TraitData.PreviousKeepsake = { Name = "PreviousKeepsake" }
  mount("PreviousKeepsake")
  GameState.LastAwardTrait = "PreviousKeepsake"
  TraitUIAdd = function() error("tray restoration continued after owner replacement") end
  local nativeEquip = EquipKeepsake
  EquipKeepsake = function(...)
    equipCalls = equipCalls + 1
    return nativeEquip(...)
  end
  UnequipKeepsake = function(unit, name)
    assert(unit == hero and name == "PreviousKeepsake")
    unequipCalls = unequipCalls + 1
    for index = #hero.Traits, 1, -1 do
      if hero.Traits[index].Name == name then table.remove(hero.Traits, index) end
    end
    hero.TraitDictionary[name] = nil
    local replacement = {}
    for key, value in pairs(hero) do replacement[key] = value end
    replacement.Traits, replacement.TraitDictionary = {}, {}
    CurrentRun.Hero = replacement
  end
  local reward = arg[3] == "keepsake-hero" and "keepsake:SkipEncounterKeepsake"
    or "effect:PersistentDionysusSkipKeepsake"
  local params = { reward = reward, requestId = arg[3], includeCatalogs = false }
  local accepted, failure = pcall(M.dispatch, "spawn_reward", params)
  assert(not accepted and tostring(failure):find("MGT_OUTCOME_UNKNOWN", 1, true), tostring(failure))
  assert(unequipCalls == 1 and equipCalls == 0 and ownerCalls == 0, "Keepsake continued after Hero replacement")
  assert(GameState == originalState and GameState.LastAwardTrait == "SkipEncounterKeepsake")
  assert(CurrentRun.Hero ~= hero and #CurrentRun.Hero.Traits == 0 and not GetHeroTrait("SkipEncounterKeepsake"))
  assert(M.terminalActionUnknown and M.lastActionReceipt.outcome == "outcome_unknown")
  assert(not pcall(M.dispatch, "spawn_reward", params) and unequipCalls == 1 and equipCalls == 0)
  local health = CurrentRun.Hero.Health
  assert(not pcall(M.dispatch, "set_vital", { vital = "health", field = "current", value = health - 1 }))
  assert(CurrentRun.Hero.Health == health)
  print("hades2_exact_standalone_effects_ok")
  return
end
if arg[3] == "keepsake-owner" or arg[3] == "derived-keepsake-owner" then
  local originalState = GameState
  UpdateFateStatus = function()
    local replacement = {}
    for key, value in pairs(GameState) do replacement[key] = value end
    replacement.LastAwardTrait = nil
    GameState = replacement
  end
  local reward = arg[3] == "keepsake-owner" and "keepsake:SkipEncounterKeepsake"
    or "effect:PersistentDionysusSkipKeepsake"
  local params = { reward = reward, requestId = "keepsake-owner-replaced", includeCatalogs = false }
  local accepted, failure = pcall(M.dispatch, "spawn_reward", params)
  assert(not accepted and tostring(failure):find("owner changed", 1, true), tostring(failure))
  assert(GameState ~= originalState and originalState.LastAwardTrait == "SkipEncounterKeepsake")
  assert(GameState.LastAwardTrait == nil and HeroHasTrait("PersistentDionysusSkipKeepsake") and ownerCalls == 1)
  assert(M.terminalActionUnknown and M.lastActionReceipt.outcome == "outcome_unknown")
  local replayed = pcall(M.dispatch, "spawn_reward", params)
  assert(not replayed and ownerCalls == 1, "replacement owner allowed acquisition replay")
  local health = hero.Health
  local continued = pcall(M.dispatch, "set_vital", { vital = "health", field = "current", value = health + 1 })
  assert(not continued and hero.Health == health, "replacement owner allowed an unrelated mutation")
  print("hades2_exact_standalone_effects_ok")
  return
end
local acquired = acquire("PersistentDionysusSkipKeepsake", { requestId = "native-fig-leaf" })
assert(acquired.applied and ownerCalls == 1)
local derived = GetHeroTrait("PersistentDionysusSkipKeepsake")
assert(derived.Rarity == "Rare" and derived.RemainingUses == 2 and derived.SkipEncounterChance == 0.37)
assert(GetHeroTrait("SkipEncounterKeepsake") and GameState.LastAwardTrait == "SkipEncounterKeepsake")
assert(#CurrentRun.KeepsakeCache == 1 and CurrentRun.KeepsakeCache[1] == "SkipEncounterKeepsake")
assert(GameState.KeepsakeChambers == progress and progress.SkipEncounterKeepsake == 17)
derived.RemainingUses, derived.ActivatedThisBiome = 1, true
assert(acquire("PersistentDionysusSkipKeepsake", { requestId = "native-fig-leaf" }).duplicate)
assert(ownerCalls == 1 and derived.RemainingUses == 1 and derived.ActivatedThisBiome)
blocked("PersistentDionysusSkipKeepsake", "already owned")
assert(table.remove(hero.Traits) == derived)
hero.TraitDictionary.PersistentDionysusSkipKeepsake = nil
blocked("PersistentDionysusSkipKeepsake", "requires its native keepsake acquisition")
assert(ownerCalls == 1, "expired effect replayed the equipped owner's acquisition")

-- A native callback can mutate and then fail. That receipt remains terminal
-- and the original request cannot equip or replenish a second time.
assert(table.remove(hero.Traits).Name == "SkipEncounterKeepsake")
hero.TraitDictionary.SkipEncounterKeepsake = nil
GameState.LastAwardTrait = nil
CurrentRun.KeepsakeCache = {}
failNative = true
local applied, failure = pcall(acquire, "PersistentDionysusSkipKeepsake", { requestId = "fig-leaf-unknown" })
assert(not applied and tostring(failure):find("synthetic native Keepsake acknowledgement failure", 1, true))
assert(M.terminalActionUnknown and ownerCalls == 2 and HeroHasTrait("PersistentDionysusSkipKeepsake"))
local replayed, refusal = pcall(acquire, "PersistentDionysusSkipKeepsake", { requestId = "fig-leaf-unknown" })
assert(not replayed and tostring(refusal):find("Previous action outcome is unknown; do not retry", 1, true))
assert(ownerCalls == 2 and GameState.KeepsakeChambers == progress and progress.SkipEncounterKeepsake == 17)
print("hades2_exact_standalone_effects_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-exact-standalone-effects-") as temporary:
    fixture = Path(temporary) / "standalone_effects.lua"
    fixture.write_text(SCENARIO, encoding="utf-8")
    for scenario in ("normal", "keepsake-owner", "derived-keepsake-owner", "keepsake-hero", "derived-keepsake-hero"):
        result = subprocess.run(
            [LUA, str(fixture), str(RUNTIME), str(RESIDENT_DISPATCH_CONTRACT), scenario],
            cwd=ROOT,
            text=True,
            capture_output=True,
            timeout=30,
        )
        assert result.returncode == 0, scenario + ": " + result.stdout + result.stderr
        assert "hades2_exact_standalone_effects_ok" in result.stdout, result.stdout
        print(scenario + ": " + result.stdout.strip())
