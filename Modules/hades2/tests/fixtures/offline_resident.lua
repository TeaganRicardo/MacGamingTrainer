-- Loads the shipped resident with explicit, inexpensive native stubs. No
-- game/save data is loaded. Native presentations, engine callbacks, optional
-- reroll families are not represented. Trait rows/catalogs are synthetic
-- ordinary God boons; counts select an explicit inventory scale.
local runtimePath = assert(arg[1])
local traitCount = assert(tonumber(arg[2]))
local catalogTraitCount = assert(tonumber(arg[3]))
local resourceCount = assert(tonumber(arg[4]))
local mode = arg[5]
assert(_VERSION == "Lua 5.2", "the resident requires the supported Lua 5.2 ABI")

SessionState = {}; SessionMapState = {}
GameState = { Resources = { MetaCurrency = 100, Money = 100 },
  LifetimeResourcesGained = {}, RunHistory = {}, LootPickups = {} }
ResourceData = { MetaCurrency = {}, Money = {} }
ResourceDisplayOrderData = { "MetaCurrency" }
for index = 1, resourceCount - 1 do
  local id = string.format("ProfileResource%04d", index)
  ResourceData[id] = {}
  GameState.Resources[id] = index * 10
  ResourceDisplayOrderData[#ResourceDisplayOrderData + 1] = id
end
ScreenData = { InventoryScreen = { ItemCategories = {} } }
TraitElementData = { Fire = {}, Water = {} }; EnemyData = {}; PresetEventArgs = {}
MapState = { RoomRequiredObjects = {}, EquippedWeapons = {} }
LootObjects = {}; ConsumableData = { MetaCurrencyDrop = {} }; RewardStoreData = {}
TraitData = {}; LootData = {}; UnitSetData = {}
CodexOrdering = { OlympianGods = {}, Order = {} }
CurrentRun = {
  Hero = { ObjectId = 1, Health = 100, MaxHealth = 100, Mana = 50, MaxMana = 50,
    HealthBuffer = 25, Speed = 500, DamageMultiplier = 1.5,
    CritChance = 0.1, DodgeChance = 0.2, Elements = { Fire = 3, Water = 2 }, Traits = {}, TraitDictionary = {},
    BoonData = {}, Ammo = {} },
  CurrentRoom = {}, NumRerolls = 10, SpellCharge = 0,
  PickedTraits = {}, BannedTraits = {}, ResourcesGained = {}, ResourcesSpent = {},
}
ActiveScreens = {}; ScreenState = {}; ScreenAnchors = {}
local noop = function() end
UpdateTimers = noop; Damage = noop; SacrificeHealth = noop; ManaDelta = noop
UpdateHealthUI = noop; UpdateWeaponMana = noop; UpdateManaMeterUI = noop
UpdateRerollUI = noop; UpdateMoneyUI = noop
CalculateDamageMultipliers = function() return 1 end
GetMaxMetaUpgradeCost = function() return 30 end
GetTotalHeroTraitValue = function(key) return key == "DodgeChance" and 0.2 or 1 end
CalculateCritChance = function() return 0.1 end
SetLifeProperty = noop; SetUnitProperty = noop
GetHeroMaxAvailableMana = function() return CurrentRun.Hero.MaxMana end
AddResource = function(id, amount)
  GameState.Resources[id] = (GameState.Resources[id] or 0) + amount
end
SpendResource = function(id, amount)
  GameState.Resources[id] = (GameState.Resources[id] or 0) - amount
end
round = function(value) return math.floor(value + 0.5) end
CheckQuestStatus = noop; ResourceSpendPresentation = noop
CallFunctionName = function(name, ...) return _G[name](...) end
thread = function(fn, ...) return fn(...) end
GetHeroTraitValues = GetHeroTraitValues or function() return {} end
ShallowCopyTable = ShallowCopyTable or function(t) return t end
MergeTables = MergeTables or function(a) return a end
ApplyEffect = ApplyEffect or function() end
ChargeSpell = ChargeSpell or function() end
EmptyWeaponCharge = function() end
GetManaCost = GetManaCost or function() return 1 end
CheckClearCastManaRefund = function() end
CheckOverTimeManaRefund = function() end
IsEmpty = IsEmpty or function(value) return next(value) == nil end
CreateAnimation = CreateAnimation or function() end
HeraManaRestoreEligible = function() return false end
ClearCastRestoreEligible = function() return false end
GetHeroTrait = noop; CheckOnManaSpendPowers = noop; killTaggedThreads = noop
ManaRegen = noop; ReserveMana = noop; ChaosManaDrainPresentation = noop
HeroHasTrait = function() return false end
local spawnedObject = 1000
SpawnObstacle = function() spawnedObject = spawnedObject + 1; return spawnedObject end
CreateConsumableItem = function(id) return { ObjectId = id } end
OpenUpgradeChoiceMenu = noop; CreateBoonLootButtons = noop
AttemptPanelReroll = noop; RerollBoonLoot = noop; DestroyBoonLootButtons = noop
AttemptReroll = noop; AddInputBlock = noop; RemoveInputBlock = noop
HideTopMenuScreenTooltips = noop; IncrementTableValue = noop; RandomSynchronize = noop
InvalidateCheckpoint = noop; wait = noop; PreRerollPanelPresentation = noop; PostRerollPanelPresentation = noop
RerollSpendPresentation = noop; RandomInt = noop; PreRerollPresentation = noop; PostRerollPresentation = noop

if traitCount > 0 or catalogTraitCount > 0 then
  local pool = {}
  LootData.ZeusUpgrade = { GodLoot = true, Traits = pool }
  for index = 1, math.max(traitCount, catalogTraitCount) do
    local name = string.format("ProfileBoon%04d", index)
    TraitData[name] = { RarityLevels = { Common = 1, Rare = 1.5, Epic = 2, Heroic = 2.5 } }
    if index <= catalogTraitCount then pool[index] = name end
    if index <= traitCount then
      local trait = { Name = name, Id = index, StackNum = 2, Rarity = "Common", SourceId = "ZeusUpgrade" }
      CurrentRun.Hero.Traits[index] = trait
      CurrentRun.Hero.TraitDictionary[name] = { trait }
    end
  end
  IsGodTrait = function(name) return TraitData[name] ~= nil end
  GetAllUpgradeableGodTraits = function()
    local eligible = {}
    for _, trait in ipairs(CurrentRun.Hero.Traits) do eligible[trait.Name] = true end
    return eligible
  end
  IncreaseTraitLevel = function(trait, amount)
    trait.StackNum = trait.StackNum + amount
    return trait
  end
  AddRarityToTraits = noop
  GetTraitTooltipTitle = function(trait) return trait.Name end
end

dofile(runtimePath)
assert(__MacGamingTrainerV1)
if mode == "load" then return end -- The caller drives the loaded resident itself.
assert(mode == "serve-mailbox", "unknown fixture mode")

-- Only synthetic operation sources generated by the offline backend enter
-- this private pipe.
for line in io.lines() do
  local literal = assert(line:match("^[^\t]+\t[^\t]+\t(.*)$"))
  local source = assert(load("return " .. literal, "fixture source literal", "t", _G))()
  local chunk = assert(load(source, "offline resident operation", "t", _G))
  local ok, value = pcall(chunk)
  -- A cold bootstrap can replace the resident table, so look it up per reply.
  io.write(__MacGamingTrainerV1.json({ ok = ok, text = ok and value or tostring(value) }) .. "\n"); io.flush()
end
