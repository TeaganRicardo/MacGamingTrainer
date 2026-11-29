import subprocess
import tempfile
from pathlib import Path

from lua_runtime_support import RESIDENT_DISPATCH_CONTRACT, require_lua52

ROOT = Path(__file__).resolve().parents[1]
LUA = require_lua52("Hades II exact standalone effects")
RUNTIME = ROOT / "Backend/games/hades2/runtime/hades.lua"

SCENARIO = r"""
SessionState = {}
GameState = { Resources = {}, LifetimeResourcesGained = {}, RunHistory = {}, WorldUpgrades = {} }
ResourceData = {}
ResourceDisplayOrderData = {}
TraitElementData = {}
LootData = {}
RewardStoreData = {}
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
  "ManaOverTimeRefundTrait",
}) do define(name) end
define("MinorArmorBoon", "costume")
TraitData.MinorArmorBoon.InheritFrom = { "CostumeTrait" }
define("LimitedSwapBonusTrait", "temporary")
TraitData.LimitedSwapBonusTrait.InheritFrom = { "ShopTrait" }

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
print("hades2_exact_standalone_effects_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-exact-standalone-effects-") as temporary:
    fixture = Path(temporary) / "standalone_effects.lua"
    fixture.write_text(SCENARIO, encoding="utf-8")
    result = subprocess.run(
        [LUA, str(fixture), str(RUNTIME), str(RESIDENT_DISPATCH_CONTRACT)],
        cwd=ROOT,
        text=True,
        capture_output=True,
        timeout=30,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "hades2_exact_standalone_effects_ok" in result.stdout, result.stdout
    print(result.stdout.strip())
