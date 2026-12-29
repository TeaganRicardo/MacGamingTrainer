
import subprocess
import tempfile
import textwrap
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT, terminal_case_sources
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
RUNTIME = ROOT / "Modules/hades2/runtime/hades.lua"
LUA = require_lua52("exact-boon runtime behavior tests")

HARNESS = r'''
local runtimePath = assert(arg[1], "runtime path required")
local contractPath = assert(arg[2], "dispatch contract path required")

SessionState = {}
GameState = { Resources = {}, LifetimeResourcesGained = {}, RunHistory = {}, TraitsTaken = {} }
ResourceData = {}
ResourceDisplayOrderData = {}
TraitElementData = {}
EnemyData = {}
PresetEventArgs = {
  ArachneCostumeChoices = {
    UpgradeOptions = {
      { ItemName = "AgilityCostume", Type = "Trait" },
    },
  },
}
ScreenData = {}
MapState = { RoomRequiredObjects = {}, EquippedWeapons = {} }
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

CodexOrdering = {
  OlympianGods = { "ZeusUpgrade", "HermesUpgrade" },
  Order = {},
}

TraitRarityData = {
  RarityValues = { Common = 1, Rare = 2, Epic = 3, Heroic = 4, Legendary = 5, Duo = 5, Perfect = 6 },
}

TraitData = {}
local function trait(name)
  TraitData[name] = {
    Name = name,
    RarityLevels = { Common = {}, Rare = {}, Epic = {}, Heroic = {} },
  }
end

for _, name in ipairs({
  "ZeusWeaponBoon",
  "ZeusCastBoon",
  "ZeusBlockedBoon",
  "HermesWeaponBoon",
  "CritBonusBoon",
  "AgilityCostume",
  "OldSlotBoon",
}) do
  trait(name)
end
-- Native LegendaryTrait/SynergyTrait shapes: one fixed rarity, no stacking.
TraitData.ZeusLegendaryBoon = {
  Name = "ZeusLegendaryBoon", BlockStacking = true, RarityLevels = { Legendary = {} },
}
TraitData.ZeusHermesDuoBoon = {
  Name = "ZeusHermesDuoBoon", BlockStacking = true, RarityLevels = { Duo = {} },
}

LootData = {
  ZeusUpgrade = {
    Name = "ZeusUpgrade",
    PriorityUpgrades = { "ZeusWeaponBoon" },
    WeaponUpgrades = { "ZeusWeaponBoon" },
    Traits = { "ZeusCastBoon", "ZeusBlockedBoon", "ZeusLegendaryBoon", "ZeusHermesDuoBoon" },
  },
  HermesUpgrade = {
    Name = "HermesUpgrade",
    PriorityUpgrades = {},
    WeaponUpgrades = {},
    Traits = { "HermesWeaponBoon" },
  },
}

UnitSetData = {
  SpecialNPCs = {
    NPC_Artemis_01 = { SpeakerName = "Artemis", Traits = { "CritBonusBoon" } },
    NPC_Arachne_01 = { SpeakerName = "Arachne", Traits = { "AgilityCostume" } },
  },
}

local calls = {
  setTraits = 0,
  processed = 0,
  add = 0,
  remove = 0,
  costume = 0,
}
local eligibleTarget = nil
local replacementTarget = nil
local failAddAfterMutation = false
local nextId = 100

local function hasTrait(name)
  for _, value in ipairs(CurrentRun.Hero.Traits) do
    if type(value) == "table" and value.Name == name then return true end
  end
  return false
end

HeroHasTrait = hasTrait
IsGodTrait = function(name, args)
  return string.find(name or "", "Zeus", 1, true) == 1
    or string.find(name or "", "Hermes", 1, true) == 1
end
GetAllUpgradeableGodTraits = function() return {} end

DeepCopyTable = function(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = DeepCopyTable(item) end
  return result
end
ShallowCopyTable = function(value)
  local result = {}
  for key, item in pairs(value or {}) do result[key] = item end
  return result
end

GetReplacementTraits = function(priority)
  if replacementTarget == nil then return {} end
  for _, name in ipairs(priority or {}) do
    if name == replacementTarget then
      return {
        {
          ItemName = name,
          Type = "Trait",
          TraitToReplace = "OldSlotBoon",
          OldRarity = "Rare",
          Rarity = "Epic",
        },
      }
    end
  end
  return {}
end

GetEligibleUpgrades = function(_, loot)
  local result = {}
  for _, pool in ipairs({ loot.PriorityUpgrades, loot.WeaponUpgrades, loot.Traits }) do
    for _, name in ipairs(pool or {}) do
      if name == eligibleTarget then
        result[#result + 1] = { ItemName = name, Type = "Trait" }
      end
    end
  end
  return result
end

-- The native offer roll. Exact acquisition must never reach it: this is where
-- the Boon Rarity panel acts on naturally offered boons.
local nativeOptions
SetTraitsOnLoot = function(loot)
  calls.setTraits = calls.setTraits + 1
  if nativeOptions then
    loot.UpgradeOptions = DeepCopyTable(nativeOptions)
    return loot.UpgradeOptions
  end
  loot.UpgradeOptions = {}
  local wanted = loot.Traits and loot.Traits[1] or nil
  if wanted == eligibleTarget then
    loot.UpgradeOptions = {
      { ItemName = wanted, Type = "Trait", Rarity = "Rare" },
    }
  end
  return loot.UpgradeOptions
end

GetProcessedTraitData = function(args)
  calls.processed = calls.processed + 1
  return {
    Name = args.TraitName,
    Rarity = args.Rarity,
    StackNum = args.StackNum,
    RarityMultiplier = args.RarityMultiplier or 1,
  }
end
GetTraitCount = function(hero, args)
  local count = 0
  for _, value in ipairs(hero.Traits or {}) do
    if value.Name == args.Name then count = count + 1 end
  end
  return count
end
GetTotalHeroTraitValue = function() return 0 end

RemoveWeaponTrait = function(name)
  calls.remove = calls.remove + 1
  local kept = {}
  for _, value in ipairs(CurrentRun.Hero.Traits) do
    if value.Name ~= name then kept[#kept + 1] = value end
  end
  CurrentRun.Hero.Traits = kept
end

AddTraitToHero = function(args)
  calls.add = calls.add + 1
  local data
  if type(args.TraitData) == "table" then
    data = DeepCopyTable(args.TraitData)
  else
    data = GetProcessedTraitData({ TraitName = args.TraitName, Rarity = args.Rarity, StackNum = args.StackNum })
  end
  nextId = nextId + 1
  data.Id = nextId
  data.FromLootObserved = args.FromLoot == true
  data.PreProcessedObserved = args.PreProcessedForDisplay == true
  -- AddTraitToHero/AddTraitData also record the acquisition on the save owner.
  GameState.LastPickedTraitName = data.Name
  GameState.TraitsTaken[data.Name] = true
  CurrentRun.Hero.Traits[#CurrentRun.Hero.Traits + 1] = data
  if failAddAfterMutation then
    failAddAfterMutation = false
    error("synthetic exact post-mutation acknowledgement failure")
  end
  return data
end

SetupCostume = function() calls.costume = calls.costume + 1 end

TraitData.AthenaEncounterKeepsake = { Name = "AthenaEncounterKeepsake" }
TraitData.DoraKeepsake = { Name = "DoraKeepsake" }
TraitData.TemporaryImprovedCastTrait = { Name = "TemporaryImprovedCastTrait", RemainingUses = 4 }
TraitData.StaffBaseTrait = { Name = "StaffBaseTrait", CustomTitle = "WeaponStaffSwing" }
TraitData.StaffAspectTrait = {
  Name = "StaffAspectTrait", IsWeaponEnchantment = true, RequiredWeapon = "WeaponStaffSwing",
}
TraitData.DoorHealMetaUpgrade = { Name = "DoorHealMetaUpgrade" }
TraitData.FrogHealthTrait = { Name = "FrogHealthTrait" }
TraitData.FrogGatherTrait = { Name = "FrogGatherTrait" }
TraitData.WetState = { Name = "WetState" }
TraitData.VanillaState = { Name = "VanillaState" }
MetaUpgradeCardData = { DoorHealCard = { TraitName = "DoorHealMetaUpgrade" } }
GameState.MetaUpgradeState = { DoorHealCard = { Unlocked = true, Level = 2 } }
TraitRarityData.RarityUpgradeOrder = { "Common", "Rare", "Epic" }
CurrentRun.TemporaryMetaUpgrades = {}
GetMetaUpgradeLevel = function(name) return GameState.MetaUpgradeState[name].Level end
FamiliarData = { FrogFamiliar = { TraitNames = { "FrogHealthTrait", "FrogGatherTrait" } } }
MapState.FamiliarKits = {}
EquipFamiliar = function(unit, args)
  assert(unit == MapState.FamiliarKits[101].Unit and args.EnableAI)
  GameState.EquippedFamiliar = args.FamiliarName
  MapState.FamiliarUnit = unit
  for _, name in ipairs(FamiliarData[args.FamiliarName].TraitNames) do
    AddTraitToHero({ TraitName = name })
  end
end
UnequipFamiliar = function() error("there is no previous familiar") end
UpdateFamiliarKits = function() end
local familiarReady = false
IsUseable = function(args) return args.Id == 2 and familiarReady end
BiomeStateData = { DefaultBiomeState = "VanillaState", BiomeStates = {
  Rain = { TraitName = "WetState", PreGeneratePresentationFunctionName = "RainPresentation" },
  VanillaState = { TraitName = "VanillaState" },
} }
CheckBiomeStateStart = function(room)
  assert(room == CurrentRun.CurrentRoom and room.BiomeStartRoom)
  CurrentRun.BiomeStateName = GameState.NextBiomeStateName
  AddTraitToHero({ TraitName = BiomeStateData.BiomeStates[CurrentRun.BiomeStateName].TraitName })
  GameState.NextBiomeStateName = nil
end
ScreenData.KeepsakeRack = { ItemOrder = { "DoraKeepsake", "AthenaEncounterKeepsake" } }
ScreenData.WeaponUpgradeScreen = { DisplayOrder = { WeaponStaffSwing = { "StaffAspectTrait" } } }
GameState.LastWeaponUpgradeName = {}
GameState.WeaponsUnlocked = {}
WeaponData = { WeaponStaffSwing = { DummyTraitName = "StaffBaseTrait" } }
WeaponSets = {
  HeroPrimaryWeapons = { "WeaponStaffSwing" },
  HeroWeaponSets = { WeaponStaffSwing = { "WeaponStaffSpecial" } },
}
local keepsakeUnlocked = false
GetKeepsakeData = function(name)
  return { GiftLevelData = { Gift = name, GameStateRequirements = {} } }
end
IsGameStateEligible = function() return keepsakeUnlocked end
CanFreeSwapKeepsakes = function() return false end
CurrentRun.BlockedKeepsakes, CurrentRun.KeepsakeCache = {}, {}
EquipKeepsake = function(hero, name, args)
  assert(hero == CurrentRun.Hero and args.FromLoot)
  AddTraitToHero({ TraitName = name, FromLoot = args.FromLoot, Rarity = args.ForceRarity })
  if args.AddToCache then table.insert(CurrentRun.KeepsakeCache, name) end
end
UnequipKeepsake = function(hero, name)
  assert(hero == CurrentRun.Hero and GameState.LastAwardTrait == "AthenaEncounterKeepsake")
  RemoveWeaponTrait(name)
end
UpdateFateStatus = function() end
TraitUIAdd = function() end
RecalculateStoreTraitDurations = function(trait)
  trait.RemainingUses = TraitData[trait.Name].RemainingUses + 1
end
GetEquippedWeapon = function() return "WeaponStaffSwing" end
IsCombatEncounterActive = function(run)
  local room = run.CurrentRoom
  if room.AlwaysInCombat or room.Encounter and room.Encounter.InProgress then return true end
  for _, encounter in ipairs(room.ActiveEncounters or {}) do
    if encounter.InProgress then return true end
  end
  return false
end
KeepsakeScreenClose = function(screen)
  if screen.LastTrait ~= GameState.LastAwardTrait then
    RemoveWeaponTrait(screen.LastTrait)
    EquipKeepsake(CurrentRun.Hero, GameState.LastAwardTrait, { FromLoot = true })
  end
end
EquipWeaponUpgrade = function(hero)
  assert(hero == CurrentRun.Hero)
  if GameState.LastWeaponUpgradeName[GetEquippedWeapon()] then RemoveWeaponTrait("StaffBaseTrait") end
  local name = GameState.LastWeaponUpgradeName[GetEquippedWeapon()] or "StaffBaseTrait"
  AddTraitToHero({ TraitName = name })
end
UnequipWeaponUpgrade = function()
  RemoveWeaponTrait("StaffAspectTrait")
end
UnequipWeapon = function(args)
  assert(args.DestinationId == CurrentRun.Hero.ObjectId and args.UnloadPackages == false)
  assert(args.Names[1] == "WeaponStaffSwing" and args.Names[2] == "WeaponStaffSpecial")
end
EquipWeapon = function(args)
  assert(args.DestinationId == CurrentRun.Hero.ObjectId)
  assert(args.Names[1] == "WeaponStaffSwing" and args.Names[2] == "WeaponStaffSpecial")
end
OrderAndApplyPropertyChanges = function(weapons)
  assert(weapons.WeaponStaffSwing and weapons.WeaponStaffSpecial and MapState.EquippedWeapons.WeaponStaffSpecial)
end

dofile(runtimePath)
local M = assert(__MacGamingTrainerV1, "resident runtime did not initialize")
-- Route every dispatch through the production JSON boundary.
dofile(contractPath)
M.session = SessionState
M.run = CurrentRun
M.hero = CurrentRun.Hero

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
local function resetTraits(...)
  CurrentRun.Hero.Traits = { ... }
end
local function managedCatalogState()
  local state = M.dispatch("status", { includeCatalogs = true })
  local targets = {}
  for _, row in ipairs(state.rewards or {}) do
    if row.group == "exact" then targets[row.trait] = true end
  end
  for _, row in ipairs(state.currentRunTraits or {}) do
    check(targets[row.name], "managed inventory target omitted: " .. row.name)
  end
  return state
end
local function findReward(id)
  local state = managedCatalogState()
  for _, row in ipairs(state.rewards or {}) do
    if row.id == id then return row end
  end
  fail("missing reward " .. tostring(id))
end

local function list(values) return table.concat(values or {}, ",") end

-- Native callbacks can replace persistent owners or the action's live frame.
-- Each case starts a fresh resident and checks the actual native write boundary.
local scenario = arg[3] or "normal"
if scenario == "forced-equipment" then
  TraitData.BonusMoneyKeepsake = { Name = "BonusMoneyKeepsake" }
  table.insert(ScreenData.KeepsakeRack.ItemOrder, "BonusMoneyKeepsake")
  local priorTraits = GameState.TraitsTaken
  priorTraits.Original = true
  GameState.LastPickedTraitName = "Original"
  GameState.LastAwardTrait = "DoraKeepsake"
  resetTraits({ Name = "DoraKeepsake" })
  CurrentRun.BlockedKeepsakes = { "AthenaEncounterKeepsake" }
  local keepsake = M.dispatch("spawn_reward", {
    reward = "keepsake:AthenaEncounterKeepsake", requestId = "force-keepsake", force = true,
  })
  check(keepsake.applied and hasTrait("AthenaEncounterKeepsake") and not hasTrait("DoraKeepsake"), "forced Keepsake readback")
  eq(GameState.LastAwardTrait, "DoraKeepsake", "forced Keepsake changed persistent selection")
  eq(#CurrentRun.KeepsakeCache, 0, "forced Keepsake entered native rank progression")
  eq(#CurrentRun.BlockedKeepsakes, 1, "forced Keepsake rewrote run eligibility")
  eq(keepsakeUnlocked, false, "forced Keepsake changed unlock")
  KeepsakeScreenClose({ LastTrait = "DoraKeepsake" })
  check(hasTrait("AthenaEncounterKeepsake"), "closing native menu without a choice removed the forced keepsake")

  -- The previous run's close hook must remain usable after a new run starts.
  -- A forced keepsake can remain equipped for the whole run without ever
  -- opening the native rack, so the hook must not be stranded on that run.
  local previousRun = CurrentRun
  CurrentRun = ShallowCopyTable(previousRun)
  CurrentRun.Hero = ShallowCopyTable(previousRun.Hero)
  CurrentRun.Hero.Traits = {}
  CurrentRun.Hero.TraitDictionary = {}
  CurrentRun.KeepsakeCache = {}
  CurrentRun.BlockedKeepsakes = { "AthenaEncounterKeepsake" }
  resetTraits({ Name = "DoraKeepsake" })
  GameState.LastAwardTrait = "DoraKeepsake"
  local nextRunKeepsake = M.dispatch("spawn_reward", {
    reward = "keepsake:AthenaEncounterKeepsake",
    requestId = "force-keepsake-next-run",
    force = true,
  })
  check(nextRunKeepsake.applied and hasTrait("AthenaEncounterKeepsake")
    and not hasTrait("DoraKeepsake"), "next-run forced Keepsake readback")
  eq(GameState.LastAwardTrait, "DoraKeepsake", "next-run forced Keepsake changed persistent selection")
  KeepsakeScreenClose({ LastTrait = "DoraKeepsake" })
  check(hasTrait("AthenaEncounterKeepsake"), "next-run no-choice close removed the forced keepsake")
  GameState.LastAwardTrait = "NativeSwapKeepsake"
  KeepsakeScreenClose({ LastTrait = "DoraKeepsake" })
  check(hasTrait("NativeSwapKeepsake") and not hasTrait("AthenaEncounterKeepsake"),
    "next-run native swap kept stale forced effect")
  resetTraits({ Name = "DoraKeepsake" })
  GameState.LastAwardTrait = "DoraKeepsake"
  UnequipKeepsake = function(_, name) RemoveWeaponTrait(name) end
  local baseClose = M.hooks.KeepsakeScreenClose and M.hooks.KeepsakeScreenClose.original or KeepsakeScreenClose
  KeepsakeScreenClose = function(screen)
    if screen.LastTrait == "AthenaEncounterKeepsake" then
      local passive = CurrentRun.Hero.Traits[1]
      passive.Slot = nil
      EquipKeepsake(CurrentRun.Hero, GameState.LastAwardTrait, { FromLoot = true })
    else
      baseClose(screen)
    end
  end
  local permanent = M.dispatch("spawn_reward", {
    reward = "keepsake:AthenaEncounterKeepsake", requestId = "force-permanent", force = true,
  })
  check(permanent.applied and hasTrait("AthenaEncounterKeepsake"), "permanent force fixture")
  GameState.LastAwardTrait = "NativeSwapKeepsake"
  KeepsakeScreenClose({ LastTrait = "DoraKeepsake" })
  check(hasTrait("AthenaEncounterKeepsake") and hasTrait("NativeSwapKeepsake"), "native temporary/passive keepsake fixture")
  local lastPickedAfterNativeSwap = GameState.LastPickedTraitName
  local nativeTraitsTaken = ShallowCopyTable(priorTraits)

  EquipKeepsake = function(hero, name, args)
    AddTraitToHero({ TraitName = name, Rarity = args.ForceRarity }).BonusMoney = 25
  end
  UnequipKeepsake = function(_, name) RemoveWeaponTrait(name) end
  GetHeroTrait = function(name)
    for _, trait in ipairs(CurrentRun.Hero.Traits) do
      if trait.Name == name then return trait end
    end
  end
  GetTotalHeroTraitValue = function() return 1 end
  round = function(value) return math.floor(value + 0.5) end
  AddResource = function(name, amount, _, flags)
    GameState.Resources[name] = (GameState.Resources[name] or 0) + amount
    if not flags or not flags.NoLifetimeEffect then
      GameState.LifetimeResourcesGained[name] = (GameState.LifetimeResourcesGained[name] or 0) + amount
    end
  end
  local money = M.dispatch("spawn_reward", {
    reward = "keepsake:BonusMoneyKeepsake", requestId = "force-keepsake-currency", force = true,
  })
  check(money.applied and GameState.Resources.Money == 25, "bonus obols did not reach the run")
  check(not hasTrait("NativeSwapKeepsake"), "further force must remove active native keepsake, not its passive predecessor")
  eq(GameState.LifetimeResourcesGained.Money, nil, "forced keepsake updated lifetime obols")

  resetTraits({ Name = "StaffBaseTrait" })
  CurrentRun.CurrentRoom.Encounter = { InProgress = true }
  expectError("Weapon state cannot be changed during combat", function()
    M.dispatch("spawn_reward", { reward = "weapon:StaffAspectTrait", requestId = "combat", force = true })
  end)
  check(hasTrait("StaffBaseTrait") and not hasTrait("StaffAspectTrait"), "combat refusal mutated weapon")
  CurrentRun.CurrentRoom.Encounter.InProgress = false
  CurrentRun.CurrentRoom.ActiveEncounters = { { InProgress = true } }
  expectError("Weapon state cannot be changed during combat", function()
    M.dispatch("spawn_reward", { reward = "weapon:StaffAspectTrait", requestId = "side-combat", force = true })
  end)
  check(hasTrait("StaffBaseTrait") and not hasTrait("StaffAspectTrait"), "secondary combat refusal mutated weapon")
  CurrentRun.CurrentRoom.ActiveEncounters = {}
  local aspect = M.dispatch("spawn_reward", {
    reward = "weapon:StaffAspectTrait", requestId = "force-aspect", force = true,
  })
  check(aspect.applied and hasTrait("StaffAspectTrait") and not hasTrait("StaffBaseTrait"), "forced Aspect readback")
  eq(GameState.WeaponsUnlocked.StaffAspectTrait, nil, "forced Aspect changed unlock")
  eq(GameState.LastWeaponUpgradeName.WeaponStaffSwing, nil, "forced Aspect changed persistent choice")

  GameState.MetaUpgradeState.DoorHealCard = { Unlocked = false, Level = 0 }
  GameState.FatedStatus = "Fated"
  FatedDisableMetaUpgrades = { DoorHealCard = true }
  MetaUpgradeCardData.DoorHealCard.OnGrantedFunctionName = "GrantMetaUpgradeCurrency"
  HasHeroTraitValue = function() return false end
  local originalAdd = AddTraitToHero
  AddTraitToHero = function(args)
    local row = originalAdd(args)
    row.BonusMoney = 100
    return row
  end
  local arcana = M.dispatch("spawn_reward", {
    reward = "arcana:DoorHealCard", requestId = "force-arcana", force = true,
  })
  check(arcana.applied and hasTrait("DoorHealMetaUpgrade"), "forced Arcana readback")
  eq(GameState.Resources.Money, 125, "forced Arcana grant did not add current-run obols")
  eq(GameState.LifetimeResourcesGained.Money, nil, "forced Arcana updated lifetime obols")
  eq(GameState.MetaUpgradeState.DoorHealCard.Unlocked, false, "forced Arcana changed the unlock state")
  eq(GameState.MetaUpgradeState.DoorHealCard.Level, 0, "forced Arcana changed the saved level")
  eq(GameState.MetaUpgradeState.DoorHealCard.Equipped, nil, "forced Arcana created a native loadout record")
  eq(CurrentRun.Hero.Traits[#CurrentRun.Hero.Traits].Rarity, "Common", "locked Arcana did not use its base rarity")
  eq(CurrentRun.TemporaryMetaUpgrades.DoorHealCard, nil, "forced Arcana created a native loadout mutation")
  check(GameState.TraitsTaken == priorTraits and priorTraits.Original, "forced effects replaced durable trait progression")
  for key, value in pairs(priorTraits) do eq(value, nativeTraitsTaken[key], "forced effects entered durable trait progression") end
  eq(GameState.LastPickedTraitName, lastPickedAfterNativeSwap, "forced equipment changed last-picked progression")
  local close = M.hooks.KeepsakeScreenClose.original
  M.dispatch("disable_all", {})
  check(KeepsakeScreenClose == close and not M.hooks.KeepsakeScreenClose,
    "forced keepsake callback survived Disable All")
  check(not M.forcedKeepsake and not M.forcedArcana, "forced equipment owner survived Disable All")
  eq(GameState.Resources.Money, 125, "retiring forced equipment replayed a one-time action")
  print("hades2_exact_boon_acquisition_runtime_ok")
  return
end
if scenario ~= "normal" then
  local originalState = GameState
  local originalHero = CurrentRun.Hero
  local originalArcana = GameState.MetaUpgradeState.DoorHealCard
  local originalSelections = GameState.LastWeaponUpgradeName
  local originalResources = GameState.Resources
  local originalAdd = AddTraitToHero
  local params = { requestId = scenario, includeCatalogs = false }
  local afterGrant, currencyCalls, fateCalls = 0, 0, 0
  local shrineCalls, duoCalls, extensionCalls = 0, 0, 0
  local familiarCalls = { unequip = 0, equip = 0, update = 0 }
  local function after(name, callback)
    local original = _G[name]
    _G[name] = function(...)
      local result = original(...)
      callback()
      return result
    end
  end
  local function replaceState()
    GameState = ShallowCopyTable(GameState)
    GameState.TraitsTaken = {}
    GameState.LastPickedTraitName = nil
  end
  local function replaceNativeOwner()
    if contains(scenario, "-hero-") then
      CurrentRun.Hero = ShallowCopyTable(CurrentRun.Hero)
      CurrentRun.Hero.Traits, CurrentRun.Hero.TraitDictionary = {}, {}
    elseif contains(scenario, "-run-") then
      CurrentRun = ShallowCopyTable(CurrentRun)
    elseif contains(scenario, "-room-") then
      CurrentRun.CurrentRoom = ShallowCopyTable(CurrentRun.CurrentRoom)
    elseif contains(scenario, "-map-") then
      MapState = ShallowCopyTable(MapState)
    else
      fail("unknown native owner scenario " .. scenario)
    end
  end
  local function replaceArcana()
    local replacement = { Unlocked = true, Level = 2 }
    if contains(scenario, "container") then
      GameState.MetaUpgradeState = { DoorHealCard = replacement }
    else
      GameState.MetaUpgradeState.DoorHealCard = replacement
    end
  end
  if contains(scenario, "ordinary") then
    eligibleTarget = "ZeusWeaponBoon"
    params.reward, params.rarity = "exact:ZeusUpgrade:ZeusWeaponBoon", "Rare"
    CheckNewTraitManaReserveShrineUpgrade = function()
      shrineCalls = shrineCalls + 1
      if scenario == "ordinary-hero-after-shrine" then replaceNativeOwner() end
    end
    CheckAndAddOlympianDuo = function() duoCalls = duoCalls + 1 end
    if scenario == "ordinary-owner" then after("AddTraitToHero", replaceState)
    elseif scenario == "ordinary-hero-after-remove" then
      resetTraits({ Name = "OldSlotBoon" })
      replacementTarget = "ZeusWeaponBoon"
      after("RemoveWeaponTrait", replaceNativeOwner)
    elseif scenario == "ordinary-hero-after-add" then after("AddTraitToHero", replaceNativeOwner) end
  elseif contains(scenario, "store-hero-") then
    params.reward = "temporary:TemporaryImprovedCastTrait"
    if scenario == "store-hero-after-duration" then
      after("RecalculateStoreTraitDurations", replaceNativeOwner)
    elseif scenario == "store-hero-after-extension" then
      TraitData.ExtendedShopTrait = { Name = "ExtendedShopTrait" }
      local extension = { Name = "ExtendedShopTrait", BossExtension = 2, RemainingUses = 1,
        ValidPermanentItemsLookup = { TemporaryImprovedCastTrait = true } }
      resetTraits(extension)
      GetHeroTrait = function(name) return name == extension.Name and extension or nil end
      IsTraitActive = function() return true end
      UseHeroTraitsWithValue = function()
        extensionCalls = extensionCalls + 1
        extension.RemainingUses = 0
        replaceNativeOwner()
      end
    elseif scenario == "store-hero-after-add" then
      CurrentRun.CurrentRoom.Store = { StoreOptions = { { Name = "StoreItem", Processed = true } } }
      local process = GetProcessedTraitData
      GetProcessedTraitData = function(args)
        local trait = process(args)
        trait.StoreCostMultiplier = 0.5
        return trait
      end
      after("AddTraitToHero", replaceNativeOwner)
    end
  elseif contains(scenario, "familiar") then
    familiarReady = true
    MapState.FamiliarKits[101] = { Name = "FrogFamiliar", Unit = {
      Name = "FrogFamiliar", ObjectId = 2, OnUsedFunctionName = "UseFamiliar",
    } }
    params.reward = "familiar:FrogFamiliar:FrogGatherTrait"
    local nativeEquip = EquipFamiliar
    EquipFamiliar = function(...)
      familiarCalls.equip = familiarCalls.equip + 1
      nativeEquip(...)
      if scenario == "familiar-after-equip" then
        replaceState()
        GameState.EquippedFamiliar = nil
      end
    end
    UpdateFamiliarKits = function()
      familiarCalls.update = familiarCalls.update + 1
      if scenario == "familiar-owner" then replaceState() end
    end
    if contains(scenario, "after-unequip") then
      GameState.EquippedFamiliar = "PreviousFamiliar"
      UnequipFamiliar = function()
        familiarCalls.unequip = familiarCalls.unequip + 1
        GameState.EquippedFamiliar = nil
        if scenario == "familiar-after-unequip" then replaceState()
        else replaceNativeOwner() end
      end
    end
  elseif scenario == "biome-owner" then
    CurrentRun.CurrentRoom.BiomeStartRoom = true
    params.reward = "biome:WetState"
    after("CheckBiomeStateStart", replaceState)
  elseif contains(scenario, "arcana") then
    params.reward = "arcana:DoorHealCard"
    MetaUpgradeCardData.DoorHealCard.OnGrantedFunctionName = "GrantArcana"
    CallFunctionName = function() afterGrant = afterGrant + 1 end
    thread = function(fn, ...) return fn(...) end
    if scenario == "arcana-hero-callback" then
      after("AddTraitToHero", function()
        -- The new Hero retains the mounted trait, so only identity prevents
        -- the subsequent grant callback from adopting it.
        CurrentRun.Hero = ShallowCopyTable(CurrentRun.Hero)
      end)
    elseif contains(scenario, "preflight") then
      after("GetMetaUpgradeLevel", replaceArcana)
    else
      after("AddTraitToHero", scenario == "arcana-owner" and replaceState or replaceArcana)
    end
  elseif contains(scenario, "weapon") then
    GameState.WeaponsUnlocked.StaffAspectTrait = true
    params.reward = "weapon:StaffAspectTrait"
    if scenario == "weapon-hero-after-unequip" then
      after("UnequipWeaponUpgrade", replaceNativeOwner)
    elseif scenario == "weapon-owner" then
      after("EquipWeaponUpgrade", replaceState)
    else
      after("OrderAndApplyPropertyChanges", function() GameState.LastWeaponUpgradeName = {} end)
    end
  elseif contains(scenario, "resources") then
    keepsakeUnlocked = true
    TraitData.BonusMoneyKeepsake = { Name = "BonusMoneyKeepsake" }
    table.insert(ScreenData.KeepsakeRack.ItemOrder, "BonusMoneyKeepsake")
    params.reward = "keepsake:BonusMoneyKeepsake"
    EquipKeepsake = function(hero, name, args)
      check(hero == CurrentRun.Hero and args.FromLoot, "native keepsake owner")
      originalAdd({ TraitName = name, FromLoot = true }).BonusMoney = 25
      table.insert(CurrentRun.KeepsakeCache, name)
      if scenario == "resources-before-grant" then GameState.Resources = {} end
    end
    GetHeroTrait = function() return CurrentRun.Hero.Traits[1] end
    GetTotalHeroTraitValue = function() return 1 end
    round = function(value) return math.floor(value + 0.5) end
    AddResource = function(name, amount)
      currencyCalls = currencyCalls + 1
      GameState.Resources[name] = (GameState.Resources[name] or 0) + amount
      GameState.Resources = {}
    end
    UpdateFateStatus = function() fateCalls = fateCalls + 1 end
  else
    fail("unknown owner scenario " .. scenario)
  end

  expectError(contains(scenario, "preflight") and "owner changed" or "MGT_OUTCOME_UNKNOWN", function()
    M.dispatch("spawn_reward", params)
  end)
  if contains(scenario, "preflight") then
    eq(calls.add, 0, "preflight owner replacement mounted a trait")
    eq(originalArcana.Equipped, nil, "preflight mutated detached Arcana row")
    eq(GameState.MetaUpgradeState.DoorHealCard.Equipped, nil, "preflight mutated live Arcana row")
    eq(CurrentRun.TemporaryMetaUpgrades.DoorHealCard, nil, "preflight fabricated temporary Arcana")
    check(not M.terminalActionUnknown and M.requests[params.requestId] == nil, "preflight created an unknown receipt")
  else
    check(M.terminalActionUnknown, "owner replacement did not close mutation trust")
    eq(M.lastActionReceipt.outcome, "outcome_unknown", "owner replacement reported success")
    local beforeAdd = calls.add
    expectError("do not retry", function() M.dispatch("spawn_reward", params) end)
    eq(calls.add, beforeAdd, "unknown acquisition replayed")
    local health = CurrentRun.Hero.Health
    expectError("do not retry", function()
      M.dispatch("set_vital", { vital = "health", field = "current", value = health - 1 })
    end)
    eq(CurrentRun.Hero.Health, health, "unknown acquisition allowed an unrelated mutation")
    if contains(scenario, "ordinary-hero-") then
      eq(calls.add, scenario == "ordinary-hero-after-remove" and 0 or 1, "ordinary grant continued after owner replacement")
      eq(shrineCalls, scenario == "ordinary-hero-after-shrine" and 1 or 0, "shrine callback continuation")
      eq(duoCalls, 0, "duo callback continued after owner replacement")
      check(CurrentRun.Hero ~= originalHero and #CurrentRun.Hero.Traits == 0, "ordinary replacement Hero was mutated")
      if scenario ~= "ordinary-hero-after-shrine" then
        eq(CurrentRun.PickedTraits.ZeusWeaponBoon, nil, "ordinary bookkeeping continued after owner replacement")
      end
    elseif contains(scenario, "store-hero-") then
      eq(calls.add, scenario == "store-hero-after-add" and 1 or 0, "store grant continued after owner replacement")
      eq(extensionCalls, scenario == "store-hero-after-extension" and 1 or 0, "native extension consumption count")
      check(CurrentRun.Hero ~= originalHero and #CurrentRun.Hero.Traits == 0, "store replacement Hero was mutated")
      if scenario == "store-hero-after-add" then
        eq(CurrentRun.CurrentRoom.Store.StoreOptions[1].Processed, true, "store refresh continued after owner replacement")
      end
    elseif contains(scenario, "familiar") and (contains(scenario, "after-unequip") or scenario == "familiar-after-equip") then
      local unequipped = contains(scenario, "after-unequip")
      eq(familiarCalls.unequip, unequipped and 1 or 0, "native unequip count")
      eq(familiarCalls.equip, unequipped and 0 or 1, "native equip continued after owner replacement")
      eq(familiarCalls.update, 0, "kit update continued after owner replacement")
      eq(calls.add, unequipped and 0 or 2, "familiar trait acquisition count")
      eq(originalState.EquippedFamiliar, not unequipped and "FrogFamiliar" or nil, "original familiar owner")
      eq(GameState.EquippedFamiliar, nil, "replacement familiar selection was mutated")
      check(next(GameState.TraitsTaken) == nil, "replacement trait bookkeeping was mutated")
      if scenario ~= "familiar-after-unequip" and scenario ~= "familiar-after-equip" then
        eq(GameState, originalState, "native owner scenario also replaced persistent owner")
        eq(#CurrentRun.Hero.Traits, 0, "native owner replacement acquired familiar traits")
      end
    elseif scenario == "weapon-selection" or scenario == "weapon-hero-after-unequip" then
      eq(calls.add, 0, "weapon acquisition continued after selection owner changed")
      eq(originalSelections.WeaponStaffSwing, nil, "detached selection was mutated")
      eq(GameState.LastWeaponUpgradeName.WeaponStaffSwing, nil, "replacement selection was overwritten")
      if scenario == "weapon-hero-after-unequip" then
        check(CurrentRun.Hero ~= originalHero and GameState == originalState, "weapon native owner replacement")
        eq(MapState.EquippedWeapons.WeaponStaffSwing, nil, "weapon callbacks continued after Hero replacement")
      end
    elseif contains(scenario, "resources") then
      eq(calls.add, 1, "native keepsake did not mount exactly once")
      eq(currencyCalls, scenario == "resources-after-grant" and 1 or 0, "currency continuation count")
      eq(originalResources.Money, scenario == "resources-after-grant" and 25 or nil, "original currency owner")
      eq(GameState.Resources.Money, nil, "replacement resources were mutated")
      eq(fateCalls, 0, "native callbacks continued after resources owner changed")
    elseif scenario == "arcana-hero-callback" then
      check(CurrentRun.Hero ~= originalHero and GameState == originalState, "Arcana native owner replacement")
      eq(calls.add, 1, "native Arcana acquisition count")
      eq(afterGrant, 0, "Arcana grant callback adopted replacement Hero")
    elseif contains(scenario, "arcana") and scenario ~= "arcana-owner" then
      eq(calls.add, 1, "native Arcana did not mount exactly once")
      eq(originalArcana.Equipped, true, "original Arcana mutation was hidden")
      eq(GameState.MetaUpgradeState.DoorHealCard.Equipped, nil, "replacement Arcana row was mutated")
    else
      check(GameState ~= originalState and calls.add > 0, "persistent owner was not replaced after acquisition")
      check(next(originalState.TraitsTaken) ~= nil and next(GameState.TraitsTaken) == nil,
        "native trait bookkeeping did not stay on the captured owner")
    end
  end
  eq(afterGrant, 0, "Arcana grant callback continued after owner replacement")
  print("hades2_exact_boon_acquisition_runtime_ok")
  return
end

-- These domains already appear in Boon Management after their effects
-- are mounted. Exact acquisition must invoke their source lifecycle.
do
  eq(findReward("keepsake:AthenaEncounterKeepsake").family, "keepsake", "keepsake group")
  eq(findReward("temporary:TemporaryImprovedCastTrait").family, "temporary", "temporary group")
  eq(findReward("weapon:StaffBaseTrait").displayId, "WeaponStaffSwing", "base weapon native title")
  expectError("Keepsake is not unlocked", function()
    M.dispatch("spawn_reward", { reward = "keepsake:AthenaEncounterKeepsake", requestId = "locked-keepsake" })
  end)
  keepsakeUnlocked = true
  GameState.LastAwardTrait = "DoraKeepsake"
  resetTraits({ Name = "DoraKeepsake" })
  M.dispatch("spawn_reward", { reward = "keepsake:AthenaEncounterKeepsake", requestId = "exact-keepsake" })
  eq(GameState.LastAwardTrait, "AthenaEncounterKeepsake", "keepsake owner")
  check(hasTrait("AthenaEncounterKeepsake") and not hasTrait("DoraKeepsake"), "keepsake replacement")
  eq(CurrentRun.KeepsakeCache[1], "AthenaEncounterKeepsake", "keepsake run history")
  M.dispatch("spawn_reward", { reward = "temporary:TemporaryImprovedCastTrait", requestId = "exact-temporary" })
  eq(CurrentRun.Hero.Traits[2].RemainingUses, 5, "temporary effect native duration")
  eq(findReward("trait:TemporaryImprovedCastTrait").group, "pickup", "existing Well picker preserved")

  resetTraits({ Name = "StaffAspectTrait", IsWeaponEnchantment = true })
  GameState.LastWeaponUpgradeName.WeaponStaffSwing = "StaffAspectTrait"
  M.dispatch("spawn_reward", { reward = "weapon:StaffBaseTrait", requestId = "exact-weapon-base" })
  check(hasTrait("StaffBaseTrait") and not hasTrait("StaffAspectTrait"), "base weapon replaces aspect")
  eq(GameState.LastWeaponUpgradeName.WeaponStaffSwing, nil, "base weapon owner")
  expectError("Weapon Aspect is not unlocked", function()
    M.dispatch("spawn_reward", { reward = "weapon:StaffAspectTrait", requestId = "locked-aspect" })
  end)
  GameState.WeaponsUnlocked.StaffAspectTrait = true
  M.dispatch("spawn_reward", { reward = "weapon:StaffAspectTrait", requestId = "exact-weapon-aspect" })
  check(hasTrait("StaffAspectTrait") and not hasTrait("StaffBaseTrait"), "exact weapon aspect replaces base")
  eq(GameState.LastWeaponUpgradeName.WeaponStaffSwing, "StaffAspectTrait", "weapon aspect owner")

  eq(findReward("arcana:DoorHealCard").trait, "DoorHealMetaUpgrade", "Arcana catalog owner")
  local oldMapLoads = SessionState.MapLoads
  CurrentHubRoom = { Name = "Hub_PreRun" }
  SessionState.MapLoads = 2
  CurrentRun.Hero.IsDead = true
  expectError("Arcana card is blocked for this run", function()
    M.dispatch("spawn_reward", { reward = "arcana:DoorHealCard", requestId = "hub-arcana" })
  end)
  eq(GameState.MetaUpgradeState.DoorHealCard.Equipped, nil, "retired run did not change the Arcana loadout")
  eq(CurrentRun.TemporaryMetaUpgrades.DoorHealCard, nil, "retired run has no temporary grant")
  CurrentHubRoom, SessionState.MapLoads, CurrentRun.Hero.IsDead = nil, oldMapLoads, nil
  M.dispatch("spawn_reward", { reward = "arcana:DoorHealCard", requestId = "exact-arcana" })
  eq(GameState.MetaUpgradeState.DoorHealCard.Equipped, true, "Arcana owner equipped")
  eq(CurrentRun.TemporaryMetaUpgrades.DoorHealCard, true, "Arcana addition is run-scoped")
  eq(CurrentRun.Hero.Traits[2].Rarity, "Rare", "Arcana saved rank")

  eq(findReward("familiar:FrogFamiliar:FrogGatherTrait").sourceId, "FrogFamiliar", "familiar catalog owner")
  expectError("Familiar is not available in this room", function()
    M.dispatch("spawn_reward", { reward = "familiar:FrogFamiliar:FrogGatherTrait", requestId = "missing-familiar" })
  end)
  MapState.FamiliarKits[101] = { Name = "FrogFamiliar", Unit = {
    Name = "FrogFamiliar", ObjectId = 2, OnUsedFunctionName = "UseFamiliar",
  } }
  expectError("Familiar is not available in this room", function()
    M.dispatch("spawn_reward", { reward = "familiar:FrogFamiliar:FrogGatherTrait", requestId = "blocked-familiar" })
  end)
  familiarReady = true
  M.dispatch("spawn_reward", { reward = "familiar:FrogFamiliar:FrogGatherTrait", requestId = "exact-familiar" })
  check(hasTrait("FrogGatherTrait") and hasTrait("FrogHealthTrait"), "native familiar bundle equipped")

  eq(findReward("biome:WetState").sourceId, "Rain", "biome state catalog owner")
  expectError("Biome state can only be changed at a region entrance", function()
    M.dispatch("spawn_reward", { reward = "biome:WetState", requestId = "biome-wrong-room" })
  end)
  CurrentRun.CurrentRoom.BiomeStartRoom = true
  M.dispatch("spawn_reward", { reward = "biome:WetState", requestId = "exact-biome" })
  check(hasTrait("WetState") and CurrentRun.BiomeStateName == "Rain", "native biome effect applied")
  eq(GameState.NextBiomeStateName, nil, "biome request consumed the pending state")
  expectError("Active weather must end before changing biome state", function()
    M.dispatch("spawn_reward", { reward = "biome:VanillaState", requestId = "biome-live-weather" })
  end)
  check(hasTrait("WetState") and CurrentRun.BiomeStateName == "Rain", "waiting for weather left current state intact")

  resetTraits()
  calls.processed, calls.add, calls.remove = 0, 0, 0
end

-- Catalog projection: individual NPC traits leave the character-reward group,
-- while ordinary source-owned targets join the same exact-acquisition list.
-- Every exact target states the rarities and level its acquisition accepts,
-- from its own native RarityLevels in TraitRarityData order.
do
  local ordinary = findReward("exact:ZeusUpgrade:ZeusWeaponBoon")
  eq(ordinary.group, "exact", "ordinary exact group")
  eq(ordinary.trait, "ZeusWeaponBoon", "ordinary exact trait identity")
  eq(ordinary.sourceId, "ZeusUpgrade", "ordinary exact source")
  eq(ordinary.acquisitionMode, "ordinaryNative", "ordinary acquisition mode")
  eq(list(ordinary.rarities), "Common,Rare,Epic,Heroic", "ordinary rarities")
  eq(ordinary.supportsLevel, true, "ordinary boon stacks natively")

  local legendary = findReward("exact:ZeusUpgrade:ZeusLegendaryBoon")
  eq(list(legendary.rarities), "Legendary", "Legendary rarity is fixed")
  eq(legendary.supportsLevel, false, "Legendary blocks stacking")
  local duo = findReward("exact:ZeusUpgrade:ZeusHermesDuoBoon")
  eq(list(duo.rarities), "Duo", "Duo rarity is fixed")
  eq(duo.supportsLevel, false, "Duo blocks stacking")

  local direct = findReward("trait:CritBonusBoon")
  eq(direct.group, "exact", "direct NPC exact group")
  eq(direct.acquisitionMode, "direct", "direct NPC mode")
  eq(list(direct.rarities), "Common,Rare,Epic,Heroic", "direct NPC rarities")
  eq(direct.supportsLevel, true, "direct NPC boon stacks natively")

  local costume = findReward("trait:AgilityCostume")
  eq(costume.group, "exact", "costume exact group")
  eq(costume.acquisitionMode, "costume", "costume mode")
  eq(#costume.rarities, 0, "Arachne owns the outfit rarity")
  eq(costume.supportsLevel, false, "Arachne outfit does not stack")

  -- The catalog also states the whole native rarity scale in that order, so
  -- a frontend can order one rarity choice offered across several targets.
  local catalog = M.dispatch("status", { includeCatalogs = true })
  eq(list(catalog.nativeRarityOrder), "Common,Rare,Epic,Heroic,Duo,Legendary,Perfect",
    "native rarity order")
  local observation = M.dispatch("status", { includeCatalogs = false })
  eq(observation.nativeRarityOrder, nil, "rarity order travels with the catalogs")
end

-- Ordinary add: source eligibility is resolved at operation time and the
-- selected trait is processed at the caller's rarity and level with native
-- FromLoot semantics. The Boon Rarity panel, here enabled with a different
-- minimum and forced Legendary/Duo, governs only the native offer roll.
do
  M.dispatch("set_boon_rarity", { target = "Heroic", forceLegendary = true, forceDuo = true, includeCatalogs = false })
  M.dispatch("set_feature", { feature = "boonRarityEnabled", value = true, includeCatalogs = false })
  check(M.boonRarityEnabled, "Boon Rarity panel did not engage")

  resetTraits()
  eligibleTarget = "ZeusCastBoon"
  replacementTarget = nil
  -- Exact Trait acquisition belongs to Run/Hero, not to a room-backed reward
  -- context. A distinct hub room must not invalidate the live Trait owner.
  CurrentHubRoom = {}
  local beforeAdd, beforeRoll = calls.add, calls.setTraits
  local result = M.dispatch("spawn_reward", {
    reward = "exact:ZeusUpgrade:ZeusCastBoon",
    rarity = "Epic",
    level = 3,
    requestId = "ordinary-add",
    includeCatalogs = false,
  })
  CurrentHubRoom = nil
  eq(calls.add, beforeAdd + 1, "ordinary add count")
  eq(calls.setTraits, beforeRoll, "exact acquisition consulted the native offer roll")
  local added = CurrentRun.Hero.Traits[1]
  eq(added.Name, "ZeusCastBoon", "ordinary target")
  check(added.FromLootObserved, "ordinary add did not preserve FromLoot")
  check(added.PreProcessedObserved, "ordinary add did not use processed native data")
  eq(added.Rarity, "Epic", "ordinary requested rarity")
  eq(added.StackNum, 3, "ordinary requested level")
  eq(result.actionOutcome, "completed", "ordinary action outcome")
  managedCatalogState()

  -- Only natural boon choices can be raised, and only to levels offered by
  -- that trait. Exercise the shipped hook after a native roll.
  nativeOptions = { { ItemName = "ZeusCastBoon", Type = "Trait", Rarity = "Common" } }
  for _, source in ipairs({
    { Name = "WeaponUpgrade", ForceCommon = true },
    { Name = "StackUpgrade", StackOnly = true },
    { Name = "NPCReward" },
    { GodLoot = true, StackOnly = true },
    { GodLoot = true, TransformingTraits = true },
    { GodLoot = true, ForceCommon = true },
  }) do
    eq(SetTraitsOnLoot(source)[1].Rarity, "Common", "non-boon or native common-only offer changed")
  end
  eq(SetTraitsOnLoot({ GodLoot = true }, { ForceCommon = true })[1].Rarity,
    "Common", "forced common argument lost")
  eq(SetTraitsOnLoot({ TreatAsGodLootByShops = true }, { BlockRarities = { Heroic = true } })[1].Rarity,
    "Epic", "blocked Heroic did not fall back to the best available rarity")
  local savedLevels = TraitData.ZeusCastBoon.RarityLevels
  TraitData.ZeusCastBoon.RarityLevels = { Common = {}, Epic = {} }
  eq(SetTraitsOnLoot({ GodLoot = true })[1].Rarity, "Epic", "fabricated an unsupported Heroic")
  eq(SetTraitsOnLoot({ GodLoot = true }, { BlockRarities = { Epic = true } })[1].Rarity,
    "Common", "fabricated a blocked or unsupported rarity")
  TraitData.ZeusCastBoon.RarityLevels = savedLevels
  nativeOptions = {
    { ItemName = "ZeusLegendaryBoon", Type = "Trait", Rarity = "Legendary" },
    { ItemName = "ZeusCastBoon", Type = "Consumable", Rarity = "Common" },
    { ItemName = "ZeusCastBoon", Type = "Trait", Rarity = "Perfect" },
  }
  local mixed = SetTraitsOnLoot({ GodLoot = true })
  eq(mixed[1].Rarity, "Legendary", "native fixed rarity changed")
  eq(mixed[2].Rarity, "Common", "consumable changed")
  eq(mixed[3].Rarity, "Perfect", "native higher rarity was reduced")

  eligibleTarget = "ZeusLegendaryBoon"
  nativeOptions = {
    { ItemName = "ZeusCastBoon", Type = "Trait", Rarity = "Common" },
    { ItemName = "FallbackGold", Type = "Consumable", Rarity = "Common" },
  }
  local offer = { GodLoot = true, PriorityUpgrades = { eligibleTarget } }
  eq(SetTraitsOnLoot(offer, { BlockRarities = { Legendary = true } })[1].ItemName,
    "ZeusCastBoon", "forced a blocked Legendary")
  eq(SetTraitsOnLoot(offer, { ExclusionNames = { eligibleTarget } })[1].ItemName,
    "ZeusCastBoon", "reintroduced a reroll exclusion")
  local promoted = SetTraitsOnLoot(offer)
  eq(promoted[1].ItemName, eligibleTarget, "eligible Legendary was not offered")
  eq(promoted[2].ItemName, "FallbackGold", "forced Legendary replaced a non-trait reward")
  nativeOptions, eligibleTarget = nil, "ZeusCastBoon"

  -- The same Boon Rarity configuration still raises a natural offer.
  local natural = { Name = "ZeusUpgrade", GodLoot = true, Traits = { "ZeusCastBoon" } }
  SetTraitsOnLoot(natural)
  eq(natural.UpgradeOptions[1].Rarity, "Heroic", "natural offer lost the Boon Rarity minimum")

  local duplicate = M.dispatch("spawn_reward", {
    reward = "exact:ZeusUpgrade:ZeusCastBoon",
    rarity = "Epic",
    level = 3,
    requestId = "ordinary-add",
    includeCatalogs = false,
  })
  eq(calls.add, beforeAdd + 1, "completed request replayed ordinary add")
  check(duplicate.duplicate == true, "ordinary duplicate request not identified")

  -- Rarity and level are part of the action identity.
  expectError("requestId reused for a different action", function()
    M.dispatch("spawn_reward", {
      reward = "exact:ZeusUpgrade:ZeusCastBoon", rarity = "Rare", level = 3,
      requestId = "ordinary-add", includeCatalogs = false,
    })
  end)
  expectError("requestId reused for a different action", function()
    M.dispatch("spawn_reward", {
      reward = "exact:ZeusUpgrade:ZeusCastBoon", rarity = "Epic", level = 4,
      requestId = "ordinary-add", includeCatalogs = false,
    })
  end)
  eq(calls.add, beforeAdd + 1, "reused request id mutated")

  expectError("already owned", function()
    M.dispatch("spawn_reward", {
      reward = "exact:ZeusUpgrade:ZeusCastBoon",
      rarity = "Epic",
      requestId = "ordinary-owned",
      includeCatalogs = false,
    })
  end)
  eq(calls.add, beforeAdd + 1, "already-owned target mutated")
end

-- A request outside the target's options is refused before any mutation:
-- a rarity the target lacks, no rarity for a target that has them, a rarity
-- for a target that takes none, and more than one stack of a target that
-- does not stack.
do
  resetTraits()
  eligibleTarget = "ZeusCastBoon"
  replacementTarget = nil
  local beforeAdd = calls.add
  local refusals = {
    { "does not support the requested rarity", { reward = "exact:ZeusUpgrade:ZeusCastBoon", rarity = "Legendary" } },
    { "does not support the requested rarity", { reward = "exact:ZeusUpgrade:ZeusCastBoon" } },
    { "does not support the requested rarity", { reward = "trait:AgilityCostume", rarity = "Common" } },
    { "does not support the requested level", { reward = "exact:ZeusUpgrade:ZeusLegendaryBoon", rarity = "Legendary", level = 2 } },
    { "does not support the requested level", { reward = "trait:AgilityCostume", level = 2 } },
  }
  for index, refusal in ipairs(refusals) do
    local params = refusal[2]
    params.requestId = "acquisition-refused-" .. index
    params.includeCatalogs = false
    expectError(refusal[1], function() M.dispatch("spawn_reward", params) end)
  end
  eq(calls.add, beforeAdd, "refused acquisition options mutated")
  eq(#CurrentRun.Hero.Traits, 0, "refused acquisition options mounted a trait")
end

-- A fixed-rarity target accepts its one native rarity at a single stack.
do
  resetTraits()
  eligibleTarget = "ZeusLegendaryBoon"
  replacementTarget = nil
  M.dispatch("spawn_reward", {
    reward = "exact:ZeusUpgrade:ZeusLegendaryBoon",
    rarity = "Legendary",
    level = 1,
    requestId = "fixed-legendary",
    includeCatalogs = false,
  })
  local added = CurrentRun.Hero.Traits[1]
  eq(added.Name, "ZeusLegendaryBoon", "fixed-rarity target")
  eq(added.Rarity, "Legendary", "fixed rarity")
  eq(added.StackNum, 1, "fixed-rarity single stack")
end

-- If the mutation applies and the acknowledgement path faults, the shared
-- one-shot ledger records outcome-unknown. The same request id is never replayed
-- even though live ownership has already changed.
do
  resetTraits()
  eligibleTarget = "HermesWeaponBoon"
  replacementTarget = nil
  failAddAfterMutation = true
  local beforeAdd = calls.add
  expectError("MGT_OUTCOME_UNKNOWN", function()
    M.dispatch("spawn_reward", {
      reward = "exact:HermesUpgrade:HermesWeaponBoon",
      rarity = "Rare",
      requestId = "ordinary-outcome-unknown",
      includeCatalogs = false,
    })
  end)
  eq(calls.add, beforeAdd + 1, "outcome-unknown exact mutation did not execute once")
  check(hasTrait("HermesWeaponBoon"), "outcome-unknown exact mutation did not alter live state")
  expectError("Previous action outcome is unknown; do not retry", function()
    M.dispatch("spawn_reward", {
      reward = "exact:HermesUpgrade:HermesWeaponBoon",
      rarity = "Rare",
      requestId = "ordinary-outcome-unknown",
      includeCatalogs = false,
    })
  end)
  eq(calls.add, beforeAdd + 1, "outcome-unknown exact request auto-replayed")
end

-- Slot replacement follows the native replacement descriptor and removes the
-- occupied trait before adding the replacement at the requested rarity/level.
do
  resetTraits({ Name = "OldSlotBoon", Id = 900, Rarity = "Rare", StackNum = 1 })
  eligibleTarget = nil
  replacementTarget = "ZeusWeaponBoon"
  local beforeAdd, beforeRemove = calls.add, calls.remove
  M.dispatch("spawn_reward", {
    reward = "exact:ZeusUpgrade:ZeusWeaponBoon",
    rarity = "Heroic",
    level = 2,
    requestId = "ordinary-replace",
    includeCatalogs = false,
  })
  eq(calls.remove, beforeRemove + 1, "replacement did not remove occupied trait")
  eq(calls.add, beforeAdd + 1, "replacement did not add target")
  eq(#CurrentRun.Hero.Traits, 1, "replacement left unexpected trait count")
  eq(CurrentRun.Hero.Traits[1].Name, "ZeusWeaponBoon", "replacement target")
  eq(CurrentRun.Hero.Traits[1].Rarity, "Heroic", "replacement requested rarity")
  eq(CurrentRun.Hero.Traits[1].StackNum, 2, "replacement requested level")
  eq(CurrentRun.Hero.Traits[1].OldRarity, "Rare", "replacement lost native exchange descriptor")
end

-- An ordinary target that is neither a native replacement nor currently
-- eligible fails closed without calling the mutation seam.
do
  resetTraits()
  eligibleTarget = nil
  replacementTarget = nil
  local beforeAdd = calls.add
  expectError("not currently eligible", function()
    M.dispatch("spawn_reward", {
      reward = "exact:ZeusUpgrade:ZeusBlockedBoon",
      rarity = "Common",
      requestId = "ordinary-incompatible",
      includeCatalogs = false,
    })
  end)
  eq(calls.add, beforeAdd, "incompatible ordinary target mutated")
end

-- Existing audited direct paths remain exact acquisitions, reject duplicates,
-- and preserve owner-specific initialization.
do
  resetTraits()
  local beforeAdd = calls.add
  M.dispatch("spawn_reward", {
    reward = "trait:CritBonusBoon",
    rarity = "Rare",
    level = 2,
    requestId = "direct-add",
    includeCatalogs = false,
  })
  eq(calls.add, beforeAdd + 1, "direct add count")
  check(CurrentRun.Hero.Traits[1].FromLootObserved, "direct add lost FromLoot")
  eq(CurrentRun.Hero.Traits[1].Rarity, "Rare", "direct requested rarity")
  eq(CurrentRun.Hero.Traits[1].StackNum, 2, "direct requested level")
  expectError("already owned", function()
    M.dispatch("spawn_reward", {
      reward = "trait:CritBonusBoon",
      rarity = "Rare",
      requestId = "direct-owned",
      includeCatalogs = false,
    })
  end)

  resetTraits()
  local beforeCostume = calls.costume
  M.dispatch("spawn_reward", {
    reward = "trait:AgilityCostume",
    requestId = "costume-add",
    includeCatalogs = false,
  })
  eq(calls.costume, beforeCostume + 1, "Arachne initialization did not run")
end

print("hades2_exact_boon_acquisition_runtime_ok")
'''

TERMINAL_CASES = [
    ('-- If the mutation applies and the acknowledgement path faults', '-- Slot replacement follows the native replacement descriptor'),
]

OWNER_CASES = (
    "forced-equipment",
    "ordinary-owner", "familiar-owner", "biome-owner", "weapon-owner", "arcana-owner",
    "familiar-after-unequip", "familiar-after-equip",
    "familiar-hero-after-unequip", "familiar-run-after-unequip", "familiar-room-after-unequip",
    "familiar-map-after-unequip", "weapon-hero-after-unequip", "arcana-hero-callback",
    "ordinary-hero-after-remove", "ordinary-hero-after-add", "ordinary-hero-after-shrine",
    "store-hero-after-duration", "store-hero-after-extension", "store-hero-after-add",
    "arcana-row-preflight", "arcana-container-preflight", "arcana-row-callback", "arcana-container-callback",
    "weapon-selection", "resources-before-grant", "resources-after-grant",
)

with tempfile.TemporaryDirectory(prefix="mgt-exact-boon-runtime-") as td:
    td = Path(td)
    cases = [(source, "normal") for source in terminal_case_sources(
        HARNESS, TERMINAL_CASES, 'hades2_exact_boon_acquisition_runtime_ok')]
    cases.extend((HARNESS, scenario) for scenario in OWNER_CASES)
    for source, scenario in cases:
        harness = td / "exact_boon_runtime.lua"
        harness.write_text(textwrap.dedent(source), encoding="utf-8")

        proc = subprocess.run(
            [LUA, str(harness), str(RUNTIME), str(RESIDENT_DISPATCH_CONTRACT), scenario],
            cwd=ROOT,
            text=True,
            capture_output=True,
            timeout=30,
        )
        if proc.returncode != 0:
            print(scenario)
            print(proc.stdout)
            print(proc.stderr)
            raise SystemExit(proc.returncode)
        assert "hades2_exact_boon_acquisition_runtime_ok" in proc.stdout, proc.stdout
        print(scenario + ": " + proc.stdout.strip())
