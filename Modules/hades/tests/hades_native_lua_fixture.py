"""Native-shaped game stubs for disposable Lua tests; no Python game adapter."""

from hashlib import sha256
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path.insert(0, str(ROOT / "tests"))
from lua_runtime_support import require_lua52  # noqa: E402

LUA = require_lua52("Hades desired-state replay")


def resident_asset():
    manifest = json.loads((MODULE / "module.json").read_bytes())
    return MODULE / next(asset["source"] for asset in manifest["appResources"]
                         if asset["destination"] == "backend/runtime.lua")


def resident_revision_source():
    raw = resident_asset().read_bytes()
    revision = sha256(raw).hexdigest()
    return raw.decode("utf-8").replace("__MGT_RESIDENT_SOURCE_SHA256__", revision), revision


def lua_literal(value):
    """Encode known fixture values as Lua literals, never as runtime source."""
    if value is None:
        return "nil"
    if type(value) is bool:
        return str(value).lower()
    if type(value) in (int, float):
        return json.dumps(value, allow_nan=False)
    if isinstance(value, str):
        return '"' + "".join(
            chr(byte) if 32 <= byte < 127 and byte not in (34, 92) else f"\\{byte:03d}"
            for byte in value.encode("utf-8")
        ) + '"'
    if isinstance(value, dict):
        entries = (f"[{lua_literal(key)}]={lua_literal(item)}" for key, item in value.items())
        return "{" + ",".join(entries) + "}"
    raise TypeError(type(value))


def world_definitions():
    rewards = json.loads((MODULE / "data/world_catalog.json").read_bytes())["rewards"]
    presentation = {"names", "group", "section", "sectionNames"}
    return {name: {key: value for key, value in row.items() if key not in presentation}
            for name, row in rewards.items()}


NATIVE = r'''
SaveIgnores = {}
MapState = {}
GameState = { Resources = { MetaPoints = 5 } }
function UpdateHealthUI() end
function UpdateMoneyUI(value) end
function UpdateRerollUI(value) end
function UpdateResourceUI(name, value) end
function ValidateMaxHealth() end
function AddOutgoingDamageModifier(unit, modifier) table.insert(unit.OutgoingDamageModifiers, modifier) end
function AddIncomingDamageModifier(unit, modifier) table.insert(unit.IncomingDamageModifiers, modifier) end
local thingProperties = {}
function GetThingDataValue(args) return thingProperties[args.Property] or false end
function SetThingProperty(args) thingProperties[args.Property] = args.Value end
function SetPlayerInvulnerable(flag) CurrentRun.Hero.InvulnerableFlags[flag]=true; CurrentRun.InvulnerableFlags[flag]=true end
function SetPlayerVulnerable(flag) CurrentRun.Hero.InvulnerableFlags[flag]=nil; CurrentRun.InvulnerableFlags[flag]=nil end
-- Native spending refreshes the HUD, which is where the resident enforces a gold lock.
function SpendMoney(amount) CurrentRun.Money = CurrentRun.Money - amount; UpdateMoneyUI(CurrentRun.Money) end
CurrentRun = { Hero = { ObjectId = 40000, Health = 50, MaxHealth = 50, Traits = {}, InvulnerableFlags = {},
  OutgoingDamageModifiers = {}, IncomingDamageModifiers = {} }, Money = 100, NumRerolls = 3, InvulnerableFlags = {} }
'''


RUNTIME_FIXTURE = r'''
local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = copy(item) end
  return result
end
local function near(actual, expected)
  assert(math.abs(actual - expected) < 0.00001, tostring(actual) .. " ~= " .. tostring(expected))
end
local function expectError(key, fn)
  local ok, message = pcall(fn)
  assert(not ok and tostring(message):find(key, 1, true), tostring(message))
end
local updates = {}
PresetEventArgs = { PatroclusBenefitChoices = {} }
SaveIgnores = {}
local savedState, saveFailure
function Save()
  assert(SaveIgnores.MacGamingTrainerHades, "resident closures entered the native save")
  savedState = { run = copy(CurrentRun), history = copy(GameState.RunHistory), gameState = copy(GameState) }
  if saveFailure then error("native serializer failed") end
  return "saved", nil, 8
end
function UpdateHealthUI() updates.health = CurrentRun.Hero.Health end
function UpdateMoneyUI(value) updates.money = value end
function UpdateResourceUI(name, value) updates[name] = value end
function UpdateRerollUI(value) updates.rerolls = value end
function UpdateSuperMeterUI() updates.gauge = CurrentRun.Hero.SuperMeter end
GameState = { Resources = { MetaPoints = 17, Gems = 9 }, LifetimeResourcesGained = { MetaPoints = 200 }, LifetimeResourcesSpent = {}, RunHistory = {},
  KeepsakeChambers = {}, AssistUnlocks = {} }
WeaponSets = { HeroRushWeapons = { "RushWeapon", "RamWeapon" } }
TraitData = {
  HermesWeaponTrait = { PropertyChanges = {
    { WeaponNames = { "SwordWeapon" }, WeaponProperty = "ChargeTime", ChangeType = "Multiply", BaseValue = 0.7, ExcludeLinked = true },
    { WeaponNames = { "SwordWeapon" }, EffectName = "SwordDisableHeavy", EffectProperty = "Duration", ChangeType = "Multiply", BaseValue = 0.7 },
    { WeaponNames = { "SwordWeapon" }, ProjectileProperty = "StartFx2", ChangeType = "Absolute", ChangeValue = "HermesSwipe" },
  } },
  ZeusTrait = { Name = "ZeusTrait", Slot = "Melee", RarityLevels = { Common = {}, Rare = {}, Epic = {}, Heroic = {} } },
  AthenaTrait = { Name = "AthenaTrait", Slot = "Melee", RarityLevels = { Common = {}, Rare = {} } },
  PoseidonTrait = { Name = "PoseidonTrait", RarityLevels = { Common = {}, Rare = {}, Heroic = {} } },
  TemporaryTrait = { Name = "TemporaryTrait", RemainingUses = 3, RarityLevels = { Common = {} } },
  HammerTrait = { Name = "HammerTrait", Frame = "Hammer", RequiredWeapon = "SwordWeapon" },
  ChaosTrait = { Name = "ChaosTrait", RarityLevels = { Common = {}, Rare = {}, Epic = {} } },
  SetupTrait = { Name = "SetupTrait", SetupFunction = "NativeSetup", RarityLevels = { Common = {} } },
  LegendaryTrait = { Name = "LegendaryTrait", RarityLevels = { Legendary = {} } },
  DuoTrait = { Name = "DuoTrait", IsDuoBoon = true, Frame = "Duo", RarityLevels = { Legendary = {} } },
  KeepsakeTrait = { Name = "KeepsakeTrait", Slot = "Keepsake", ChamberThresholds = { 25, 50 },
    RarityLevels = { Common = {}, Rare = {}, Epic = {} } },
  ReincarnationTrait = { Name = "ReincarnationTrait", Slot = "Keepsake", ChamberThresholds = { 25, 50 },
    KeepsakeLastStandHealAmount = 50, RarityLevels = { Common = {}, Rare = {}, Epic = {} } },
  FuryAssistTrait = { Name = "FuryAssistTrait", Slot = "Assist", AddAssist = { WeaponName = "FuryAssistWeapon" },
    RarityLevels = { Common = {}, Rare = {}, Epic = {}, Heroic = {}, Legendary = {} },
    KeepsakeRarityGameStateRequirements = {
      { AssistUpgradeLevel = { Name = "FuryAssistTrait", Level = 0 } },
      { AssistUpgradeLevel = { Name = "FuryAssistTrait", Level = 1 } },
      { AssistUpgradeLevel = { Name = "FuryAssistTrait", Level = 2 } },
      { AssistUpgradeLevel = { Name = "FuryAssistTrait", Level = 3 } },
      { AssistUpgradeLevel = { Name = "FuryAssistTrait", Level = 4 } },
    } },
  OtherAssistTrait = { Name = "OtherAssistTrait", Slot = "Assist", AddAssist = { WeaponName = "OtherAssistWeapon" },
    RarityLevels = { Common = {} },
    KeepsakeRarityGameStateRequirements = { { AssistUpgradeLevel = { Name = "OtherAssistTrait", Level = 0 } } } },
  StoryKeepsakeTrait = { Name = "StoryKeepsakeTrait", Slot = "Keepsake", RarityLevels = { Common = {}, Rare = {} },
    KeepsakeRarityGameStateRequirements = { {}, { RequiredTextLines = { "StoryFlag" } } } },
}
local nativeModifier = { Name = "NativeDamage", GlobalMultiplier = 1.3 }
local function newHero(id)
  return {
    ObjectId = id, Health = 30, MaxHealth = 100, InvulnerableFlags = { NativeMenu = true },
    Traits = {}, Weapons = { SwordWeapon = true }, OutgoingDamageModifiers = { copy(nativeModifier) },
    SuperMeter = 20, SuperMeterLimit = 100,
    LastStands = { { Name = "NativeDeathDefiance" } }, MaxLastStands = 1,
    properties = { Speed = 540, ClipSize = 2, ChargeTime = 2, Duration = 0.4,
      DodgeChance = 0.15, ClipRegenInterval = 0.74, BlinkDuration = 0.21, MaxAmmo = 12 },
  }
end
CurrentRun = { Hero = newHero(10), Money = 100, MoneySpent = 0, MoneyRecord = {}, NumRerolls = 3, InvulnerableFlags = { NativeMenu = true }, CurrentRoom = {} }
-- Thing properties belong to the engine object, independent of damage flags.
MapState = {}
local things = {}
function GetThingDataValue(args)
  return things[args.Id] and things[args.Id][args.Property] or false
end
function GetWeaponDataValue(args)
  local hero = CurrentRun and CurrentRun.Hero
  if hero and hero.ObjectId == args.Id and hero.properties then
    return hero.properties[args.Property]
  end
end
function SetThingProperty(args)
  local id = args.DestinationId
  things[id] = things[id] or {}
  things[id][args.Property] = args.Value
end
function SetPlayerInvulnerable(flag)
  CurrentRun.Hero.InvulnerableFlags[flag] = true
  CurrentRun.InvulnerableFlags[flag] = true
end
function SetPlayerVulnerable(flag)
  CurrentRun.Hero.InvulnerableFlags[flag] = nil
  CurrentRun.InvulnerableFlags[flag] = nil
end
function AddOutgoingDamageModifier(unit, data) table.insert(unit.OutgoingDamageModifiers, data) end
function ApplyUnitPropertyChanges(unit, changes)
  for _, change in ipairs(changes) do
    local property = change.UnitProperty or change.WeaponProperty or change.EffectProperty or change.LifeProperty
    local previous = unit.properties[property]
    assert(previous ~= nil, property)
    if change.ChangeType == "Multiply" then unit.properties[property] = previous * change.ChangeValue
    elseif change.ChangeType == "Add" then unit.properties[property] = previous + change.ChangeValue
    elseif change.ChangeType == "Absolute" and property == "MaxAmmo" then unit.properties[property] = change.ChangeValue
    else error("unexpected property replacement") end
  end
end
-- Native SetupHeroObject clears protection each room and rebinds the native object.
function SetupHeroObject(run, binding)
  if binding ~= "rebind" and binding ~= "preserveCombat" then
    MapState = {}
    run.Hero.ObjectId = run.Hero.ObjectId + 1
    things[run.Hero.ObjectId] = {}
  end
  run.Hero.InvulnerableFlags = {}
  run.InvulnerableFlags = {}
  local oldProperties = run.Hero.properties
  run.Hero.properties = {
    Speed = 540 * (run.Hero.nativeMove or 1), ClipSize = 2 + (run.Hero.nativeDash or 0),
    ChargeTime = 2 * (run.Hero.nativeAttack or 1), Duration = 0.4 * (run.Hero.nativeAttack or 1),
    DodgeChance = binding == "preserveCombat" and oldProperties.DodgeChance or 0.15,
    ClipRegenInterval = binding == "preserveCombat" and oldProperties.ClipRegenInterval or 0.74,
    BlinkDuration = binding == "preserveCombat" and oldProperties.BlinkDuration or 0.21,
    MaxAmmo = binding == "preserveCombat" and oldProperties.MaxAmmo or 12,
  }
  return "room", nil, 7
end
-- Native-shaped accounting and menu witnesses follow the source-backed paths.
local moneyAnimations, checkpoints, randomSync = 0, 0, {}
function CreateAnimation(args)
  assert(args.Name == "SpendMoneyFx" and args.DestinationId == CurrentRun.Hero.ObjectId)
  moneyAnimations = moneyAnimations + 1
end
function SpendMoney(amount, source)
  if not amount or amount <= 0 then return end
  local run = CurrentRun
  run.Money = run.Money - amount
  run.MoneySpent = run.MoneySpent + amount
  run.MoneyRecord[source] = (run.MoneyRecord[source] or 0) - amount
  GameState.LifetimeResourcesSpent.Money = (GameState.LifetimeResourcesSpent.Money or 0) + amount
  CreateAnimation({Name = "SpendMoneyFx", DestinationId = run.Hero.ObjectId})
  thread(UpdateMoneyUI, run.Money)
end
function IsMetaUpgradeSelected() return true end
local rerollsSeenInMenu = {}
function RandomSynchronize(value) randomSync[#randomSync + 1] = value end
function InvalidateCheckpoint() checkpoints = checkpoints + 1 end
function RerollBoonLoot()
  rerollsSeenInMenu[#rerollsSeenInMenu + 1] = CurrentRun.NumRerolls
  if CurrentLootData then SetTraitsOnLoot(CurrentLootData, {ExclusionNames = {"AlreadyOfferedTrait"}}) end
end
function AttemptBoonLootReroll()
  if CurrentRun.NumRerolls <= 0 then return end
  CurrentRun.NumRerolls = CurrentRun.NumRerolls - 1
  UpdateRerollUI(CurrentRun.NumRerolls)
  RandomSynchronize(CurrentRun.NumRerolls)
  InvalidateCheckpoint()
  RerollBoonLoot()
end
local blocks, panelRefusals, doorActions = {}, 0, 0
RerollCosts = { ReuseIncrement = 1 }
function IncrementTableValue(t, key, value) t[key] = (t[key] or 0) + value end
function AddInputBlock(args) assert(not blocks[args.Name]); blocks[args.Name] = true end
function RemoveInputBlock(args) assert(blocks[args.Name]); blocks[args.Name] = nil end
function HideTopMenuScreenTooltips(args) assert(args.Id == 1) end
function CannotRerollPanelPresentation(button) panelRefusals = panelRefusals + 1 end
function RerollPanelPresentation(screen, button) coroutine.yield("native-menu") end
function NativePanelReward() CurrentRun.NumRerolls = CurrentRun.NumRerolls + 2 end
function PreRerollPresentation(run, target) assert(blocks.AttemptReroll and run == CurrentRun) end
function NativeDoorReroll(run, target) assert(run == CurrentRun); doorActions = doorActions + 1 end
function PostRerollPresentation(run, target) assert(blocks.AttemptReroll and run == CurrentRun) end
function AttemptPanelReroll(screen, button)
  if CurrentRun.NumRerolls < button.Cost or button.Cost < 0 then CannotRerollPanelPresentation(button); return end
  local block = {Name = "AttemptPanelReroll"}
  AddInputBlock(block)
  HideTopMenuScreenTooltips({Id = button.Id})
  CurrentRun.NumRerolls = CurrentRun.NumRerolls - button.Cost
  local room = CurrentRun.CurrentRoom
  room.SpentRerolls = room.SpentRerolls or {}
  IncrementTableValue(room.SpentRerolls, button.RerollId, RerollCosts.ReuseIncrement)
  UpdateRerollUI(CurrentRun.NumRerolls)
  RandomSynchronize(CurrentRun.NumRerolls)
  InvalidateCheckpoint()
  if button.RerollFunctionName and _G[button.RerollFunctionName] then
    RerollPanelPresentation(screen, button)
    _G[button.RerollFunctionName]()
  end
  RemoveInputBlock(block)
end
function AttemptReroll(run, target)
  if run.NumRerolls <= 0 or not target or not target.CanBeRerolled then return end
  local callback = _G[target.RerollFunctionName]
  if not callback then return end
  run.NumRerolls = run.NumRerolls - 1
  UpdateRerollUI(run.NumRerolls)
  RandomSynchronize(run.NumRerolls)
  local block = {Name = "AttemptReroll"}
  AddInputBlock(block)
  PreRerollPresentation(run, target)
  callback(run, target)
  PostRerollPresentation(run, target)
  InvalidateCheckpoint()
  RemoveInputBlock(block)
end
function IsSuperValid() return CurrentRun.Hero.hasCall == true end
function BuildSuperMeter(run, amount)
  if not IsSuperValid() or run.Hero.SuperActive then return end
  run.Hero.SuperMeter = math.min(run.Hero.SuperMeter + amount, run.Hero.SuperMeterLimit, run.Hero.superCap or math.huge)
  UpdateSuperMeterUI()
end
function DecrementSuperMeter(run, decrement, duration, isFullSuper)
  run.Hero.CurrentSuperMeterDecrement = 0
  run.Hero.SuperMeterDecrement = decrement
  while run.Hero.CurrentSuperMeterDecrement < run.Hero.SuperMeterDecrement do
    run.Hero.CurrentSuperMeterDecrement = run.Hero.CurrentSuperMeterDecrement + 1
    run.Hero.SuperMeter = math.max(0, run.Hero.SuperMeter - 1)
    UpdateSuperMeterUI()
    if duration and duration > 0 then wait(duration / decrement) end
  end
end
function StopSuper() CurrentRun.Hero.SuperActive = false end
function thread(fn, ...) if fn == UpdateMoneyUI then fn(...) end end
function wait(delay, tag) coroutine.yield(delay, tag) end
function IsSuperAvailable(unit) return unit.SuperMeter > 0 end
function PostEncounterDrainSuperPresentation() end
local warnings = 0
function SuperWarnPresentation(unit, full) assert(unit == CurrentRun.Hero); warnings = warnings + 1 end
SuperUI = { ExpiringSoundInterval = 0.25, ExpiringSoundCount = 2, ExpiringShortCount = 1,
  PostEncounterDrainRates = { { Threshold = 0, Rate = 1 } } }
RoomThreadName = "RoomThread"
-- ShoutScripts.lua:274-301: a coroutine started before enabling the feature still calls global UI updates.
function PostEncounterDrainSuper()
  local elapsed = 0
  thread(PostEncounterDrainSuperPresentation, IsSuperAvailable(CurrentRun.Hero))
  while CurrentRun.Hero.SuperMeter > 0 and (CurrentRun.CurrentRoom.ChallengeEncounter == nil
      or not CurrentRun.CurrentRoom.ChallengeEncounter.InProgress) do
    local drainRate = 1
    for i, thresholdData in ipairs(SuperUI.PostEncounterDrainRates) do
      if elapsed >= thresholdData.Threshold and (SuperUI.PostEncounterDrainRates[i + 1] == nil
          or elapsed < SuperUI.PostEncounterDrainRates[i + 1].Threshold) then
        drainRate = 1 / thresholdData.Rate
        break
      end
    end
    CurrentRun.Hero.SuperMeter = CurrentRun.Hero.SuperMeter - 1
    UpdateSuperMeterUI()
    elapsed = elapsed + drainRate
    wait(drainRate, RoomThreadName)
  end
  if CurrentRun.Hero.SuperMeter < 0 then
    CurrentRun.Hero.SuperMeter = 0
    UpdateSuperMeterUI()
  end
end
function IsGodTrait(name) return name == "ZeusTrait" or name == "AthenaTrait" or name == "PoseidonTrait" end
function AreTraitsIdentical(a, b)
  if a.ForBoonInfo or b.ForBoonInfo then return false end
  if a == b then return true end
  if (a.LastCurseName and b.LastCurseName) or (a.LastBlessingName and b.LastBlessingName)
      or a.RemainingUses or b.RemainingUses then return a.Name == b.Name and a.Id == b.Id end
  return a.Name == b.Name
end
local setupCalls = 0
function NativeSetup() setupCalls = setupCalls + 1 end
function Heal(unit, args)
  assert(args.Silent and args.HealAmount >= 0)
  unit.Health = math.min(unit.MaxHealth, unit.Health + args.HealAmount)
end
function ValidateMaxHealth() end
local damageCalls = 0
function Damage(unit, args)
  damageCalls = damageCalls + 1
  local floor = args.MinHealth or 0
  unit.Health = math.max(floor, unit.Health - (args.DamageAmount or 0))
  return "damaged", floor
end
function GetProcessedTraitData(args)
  local result = copy(TraitData[args.TraitName])
  -- Native ProcessTraitData only gives the first level an explicit rarity.
  if result.RarityLevels and result.RarityLevels[args.Rarity] then result.Rarity = args.Rarity end
  if result.KeepsakeLastStandHealAmount then
    result.KeepsakeLastStandHealAmount = result.KeepsakeLastStandHealAmount * ({ Common = 1, Rare = 1.5, Epic = 2 })[args.Rarity]
  end
  return result
end
function AddTraitToHero(args)
  local trait = args.TraitData or GetProcessedTraitData({ TraitName = args.TraitName, Rarity = args.Rarity })
  CurrentRun.Hero.Traits[#CurrentRun.Hero.Traits + 1] = copy(trait)
  if trait.SetupFunction then _G[trait.SetupFunction]() end
end
function EquipPlayerWeapon()
  CurrentRun.Hero.properties.ChargeTime = 3
  return "equipped"
end
function GetTraitNameCount(unit, name)
  local count = 0
  for _, trait in pairs(unit.Traits) do if trait.Name == name then count = count + 1 end end
  return count
end
function TraitUIUpdateText(trait) updates.trait = trait.RemainingUses end
function UpdateTraitNumber(trait) updates.traitNumber = trait.Name end
function RecreateLifePips() updates.lifePips = true end
function RemoveTraitData(unit, selected)
  for index, trait in ipairs(unit.Traits) do
    if trait == selected then table.remove(unit.Traits, index); break end
  end
  if selected.OnExpire and selected.OnExpire.TraitData then
    AddTraitToHero({ TraitData = selected.OnExpire.TraitData })
  end
end
function RemoveWeaponTrait(name)
  local unit = CurrentRun.Hero
  for index = #unit.Traits, 1, -1 do
    if unit.Traits[index].Name == name then table.remove(unit.Traits, index) end
  end
end

function GetRarityValue(rarity)
  for index, name in ipairs({ "Common", "Rare", "Epic", "Heroic", "Legendary" }) do
    if name == rarity then return index end
  end
  return 1
end
function GetRarityKey(index) return ({ "Common", "Rare", "Epic", "Heroic", "Legendary" })[index] end
function IsGameStateEligible(run, requirements)
  if requirements.AssistUpgradeLevel then
    local required = requirements.AssistUpgradeLevel
    return GameState.AssistUnlocks[required.Name] ~= nil and GameState.AssistUnlocks[required.Name] >= required.Level
  end
  return not requirements.RequiredTextLines
end
-- KeepsakeScripts.lua:1-29, 80-130: these owners also maintain permanent selection and revival state.
function GetKeepsakeLevel(traitName)
  local level = 1
  if TraitData[traitName].KeepsakeRarityGameStateRequirements then
    for i, requirements in ipairs(TraitData[traitName].KeepsakeRarityGameStateRequirements) do
      if IsGameStateEligible(CurrentRun, requirements) then level = i end
    end
    return level
  end
  if not GameState.KeepsakeChambers[traitName] or TraitData[traitName].ChamberThresholds == nil then return level end
  local threshold = 0
  for _, value in pairs(TraitData[traitName].ChamberThresholds) do
    threshold = threshold + value
    if threshold > GameState.KeepsakeChambers[traitName] then break end
    level = level + 1
  end
  return level
end
function AddTrait(unit, name, rarity)
  unit.Traits[#unit.Traits + 1] = GetProcessedTraitData({ Unit = unit, TraitName = name, Rarity = rarity })
end
function RemoveTrait(unit, name)
  for index, trait in ipairs(unit.Traits) do
    if trait.Name == name then
      table.remove(unit.Traits, index)
      for key, assist in ipairs(unit.AssistWeapons or {}) do
        if assist.TraitName == name then table.remove(unit.AssistWeapons, key); break end
      end
      return
    end
  end
end
function GetTotalHeroTraitValue(key)
  local value = 0
  for _, trait in pairs(CurrentRun.Hero.Traits) do value = value + (trait[key] or 0) end
  return value
end
function AddLastStand(args)
  local unit = args.Unit or CurrentRun.Hero
  if args.IncreaseMax then unit.MaxLastStands = (unit.MaxLastStands or 0) + 1 end
  table.insert(unit.LastStands, 1, args)
end
function RemoveLastStand(unit, name)
  for index, lastStand in pairs(unit.LastStands) do
    if lastStand.Name == name then table.remove(unit.LastStands, index); return end
  end
end
function EquipKeepsake(heroUnit, traitName, args)
  local unit = heroUnit or CurrentRun.Hero
  traitName = traitName or GameState.LastAwardTrait
  if traitName == nil then return end
  AddTrait(unit, traitName, GetRarityKey(GetKeepsakeLevel(traitName)), args)
  if not CurrentRun.Hero.IsDead then
    CurrentRun.TraitCache = CurrentRun.TraitCache or {}
    CurrentRun.TraitCache[traitName] = CurrentRun.TraitCache[traitName] or 1
  end
  if traitName == "ReincarnationTrait" then
    AddLastStand({ Name = "ReincarnationTrait", InsertAtEnd = true, IncreaseMax = true,
      Icon = "ExtraLifeSkelly", WeaponName = "LastStandReincarnateShield",
      HealAmount = GetTotalHeroTraitValue("KeepsakeLastStandHealAmount") })
  end
end
function UnequipKeepsake(heroUnit, traitName)
  local unit = heroUnit or CurrentRun.Hero
  RemoveTrait(unit, traitName)
  if traitName == "ReincarnationTrait" then
    RemoveLastStand(unit, "ReincarnationTrait")
    unit.MaxLastStands = unit.MaxLastStands - 1
  end
  if traitName == "HadesShoutKeepsake" then RemoveTrait(CurrentRun.Hero, "HadesShoutTrait") end
end
function EquipAssist(heroUnit, traitName, args)
  local unit = heroUnit or CurrentRun.Hero
  traitName = traitName or GameState.LastAssistTrait
  if traitName == nil then return end
  AddTrait(unit, traitName, GetRarityKey(GetKeepsakeLevel(traitName)), args)
end
function UnequipAssist(heroUnit, traitName) RemoveTrait(heroUnit or CurrentRun.Hero, traitName) end
function EquipReferencedWeapons(trait)
  if trait.AddAssist then CurrentRun.Hero.Weapons[trait.AddAssist.WeaponName] = true end
end
function AddAssistWeapons(unit, trait)
  if not trait.AddAssist then return end
  unit.AssistWeapons = unit.AssistWeapons or {}
  for _, data in pairs(unit.AssistWeapons) do if data.TraitName == trait.Name then return end end
  local assist = copy(trait.AddAssist)
  assist.TraitName = trait.Name
  table.insert(unit.AssistWeapons, assist)
end

-- Native TraitScripts.lua:1547/1649/1680 (supported build). The fixture
-- preserves legal rarity gates and verifies that the wrapper restores the
-- loot's actual chance table without changing its native offer ownership.
LootData = {
  ZeusUpgrade = { GodLoot = true },
  HermesUpgrade = { TreatAsGodLootByShops = true },
  TrialUpgrade = { TransformingTraits = true },
  WeaponUpgrade = { GodLoot = false },
}
function SetTraitsOnLoot(loot, args)
  if loot.fail then error("native loot failed") end
  local chances, allowed = loot.RarityChances or {}, loot.allowed or {}
  local rarity = "Common"
  if allowed.Legendary and (chances.Legendary or 0) >= 1 then rarity = "Legendary"
  elseif allowed.Epic and (chances.Heroic or 0) >= 1 then rarity = "Heroic"
  elseif allowed.Epic and (chances.Epic or 0) >= 1 then rarity = "Epic"
  elseif allowed.Rare and (chances.Rare or 0) >= 1 then rarity = "Rare" end
  if type(loot.seedOptions) == "table" then
    loot.UpgradeOptions = {}
    for index, item in ipairs(loot.seedOptions) do
      loot.UpgradeOptions[index] = {
        ItemName = item.ItemName,
        Type = item.Type or "Trait",
        Rarity = item.Rarity or rarity,
      }
    end
  else
    loot.UpgradeOptions = { { ItemName = "ZeusTrait", Rarity = rarity } }
  end
  loot.nativeArgs = args
  return "native", nil, rarity
end
'''


WORLD_FIXTURE = r'''
local function clone(value)
  if type(value) ~= "table" then return value end
  local result = {}; for k, v in pairs(value) do result[k] = clone(v) end
  return result
end
DeepCopyTable = clone
SaveIgnores = {}
GameState = { Resources = { MetaPoints = 10 }, LifetimeResourcesGained = { MetaPoints = 20 } }
CurrentRun = { Hero = { ObjectId = 10, Health = 50, MaxHealth = 50, Traits = {} }, Money = 5,
  BiomeDepthCache = 8, RoomCreations = {}, CurrentRoom = { Name = "A_Combat01", RoomSetName = "Tartarus" } }
local originalRoom = CurrentRun.CurrentRoom
originalRoom.ChallengeEncounterName = "NativeDefault"
RoomSetData = { Tartarus = {
  A_Combat02 = { Name = "A_Combat02", ChosenRewardType = "RoomRewardMoneyDrop" },
  A_Story01 = { Name = "A_Story01", ForcedReward = "Story", LegalEncounters = { "Story_Sisyphus_01" }, eligible = true },
  A_Shop01 = { Name = "A_Shop01", ForcedReward = "Shop", eligible = false },
}, Alternate = {
  B_Combat01 = { Name = "B_Combat01", ChosenRewardType = "RoomRewardMoneyDrop" },
  B_Shop01 = { Name = "B_Shop01", ForcedReward = "Shop", eligible = false },
}, Asphodel = {
  B_Combat01 = { Name = "B_Combat01", ChosenRewardType = "RoomRewardMoneyDrop" },
  B_Story01 = { Name = "B_Story01", ForcedReward = "Story", LegalEncounters = { "Story_Eurydice_01" }, eligible = true },
}, Elysium = {
  C_Combat01 = { Name = "C_Combat01", ChosenRewardType = "RoomRewardMoneyDrop" },
  C_Story01 = { Name = "C_Story01", ForcedReward = "Story", LegalEncounters = { "Story_Patroclus_01" }, eligible = true },
}, Secrets = { { Name = "RoomSecret01" } } }
EncounterSets = { ThanatosEncounters = { "ThanatosTartarus" }, ChallengeOptions = { "MoneyChallengeSwitch" } }
EncounterData = {
  NativeDefault = { Name = "NativeDefault" },
  ThanatosTartarus = { Name = "ThanatosTartarus" },
  Story_Sisyphus_01 = { Name = "Story_Sisyphus_01" },
  Story_Eurydice_01 = { Name = "Story_Eurydice_01" },
  Story_Patroclus_01 = { Name = "Story_Patroclus_01" },
}
function ChooseChallengeEncounter(room) return clone(EncounterData[room.ChallengeEncounterName]) end
local encounterCalls, recordedEncounter = 0, nil
function SetupEncounter(data, room) return clone(data) end
function IsEncounterEligible(run, room, data)
  if data.Name:find("Story_", 1, true) == 1 then
    if data.blocked then return false end
    for _, legal in ipairs(room.LegalEncounters or {}) do
      if legal == data.Name then return true end
    end
    return false
  end
  return data.Name == "NativeDefault" or room.blockThanatos ~= true
end
function IsEncounterForced(run, room, data) return data.forced == true end
function ChooseEncounter(run, room)
  encounterCalls = encounterCalls + 1
  local eligible, forced = {}, {}
  for _, data in pairs(EncounterData) do
    if IsEncounterEligible(run, room, data) then
      eligible[#eligible + 1] = data
      if IsEncounterForced(run, room, data) then forced[#forced + 1] = data end
    end
  end
  table.sort(eligible, function(a, b) return a.Name < b.Name end)
  table.sort(forced, function(a, b) return a.Name < b.Name end)
  return SetupEncounter(GetRandomValue(#forced > 0 and forced or eligible), room)
end
function RecordEncounter(run, encounter)
  assert(run == CurrentRun)
  recordedEncounter = encounter.Name
end
local eligibilityUsesRandom = false
function IsRoomEligible(run, room, data, args)
  assert(type(args) == "table")
  if eligibilityUsesRandom then GetRandomValue({ true, false }) end
  return data.eligible ~= false and data.Name ~= room.Name
    and (not data.ForceAtBiomeDepthMin or run.BiomeDepthCache >= data.ForceAtBiomeDepthMin)
end
local randomDraws, forceError, forcedUsesRandom = 0, false, false
function RandomChance(chance) randomDraws = randomDraws + 1; return false end
local nativeRandomChance = RandomChance
function IsRoomForced(run, room, data, args)
  assert(run == CurrentRun and room == run.CurrentRoom and type(args) == "table")
  if forceError then RandomChance(0.5); error("injected native force failure") end
  if forcedUsesRandom and data.RandomForced then return GetRandomValue({ false, true }) end
  if data.AlwaysForce then return true end
  local depth = run.BiomeDepthCache + (args.RoomsSkipped or 0)
  if data.ForceAtBiomeDepthMin and depth >= data.ForceAtBiomeDepthMin then
    if depth >= data.ForceAtBiomeDepthMax then return true end
    return RandomChance(1 / (data.ForceAtBiomeDepthMax - depth))
  end
  return false
end
local roomGenerationCalls, randomValueCalls = 0, 0
local lastCreateArgs
function CreateRoom(data, args)
  lastCreateArgs = clone(args)
  roomGenerationCalls = roomGenerationCalls + 1
  CurrentRun.RoomCreations[data.Name] = (CurrentRun.RoomCreations[data.Name] or 0) + 1
  local result = clone(data); result.RoomSetName = CurrentRun.CurrentRoom.RoomSetName or "Tartarus"
  if args and args.ChooseEncounterForTest then
    result.Encounter = ChooseEncounter(CurrentRun, result)
  end
  return result
end
function SetupRoomReward(run, room) if room.ChosenRewardType == "Boon" then assert(room.ForceLootName) end end
function IsRoomRewardEligible(run, room, reward) return reward.Name ~= room.blockReward and not reward.locked end
function IsGameStateEligible(run, source) return source ~= nil and not source.locked end
LootData = { ZeusUpgrade = {}, AthenaUpgrade = {}, WeaponUpgrade = {}, StackUpgrade = {}, HermesUpgrade = { locked = true } }
RewardStoreData = { RunProgress = { { Name = "Boon" }, { Name = "StackUpgrade", locked = true } } }
local firstRoom = { Name = "A_Combat02", ChosenRewardType = "RoomRewardMoneyDrop" }
local firstDoor = {
  Name = "ExitDoor", ObjectId = 100, ReadyToUse = true, CanBeRerolled = true, Room = firstRoom,
}
local secondRoom = { Name = "B_Combat02", ChosenRewardType = "RoomRewardMoneyDrop" }
local secondDoor = {
  Name = "ExitDoor", ObjectId = 101, ReadyToUse = true, Room = secondRoom,
  ChooseRoomArgs = { RoomSetName = "Alternate" },
}
OfferedExitDoors = { [100] = firstDoor, [101] = secondDoor }
local assigned, previews, destroyed = 0, 0, 0
function AssignRoomToExitDoor(door, room)
  assigned = assigned + 1; door.Room = room; OfferedExitDoors[door.ObjectId] = door
  CurrentRun.CurrentRoom.OfferedRewards = CurrentRun.CurrentRoom.OfferedRewards or {}
  CurrentRun.CurrentRoom.OfferedRewards[door.ObjectId] = { Type = room.ChosenRewardType, ForceLootName = room.ForceLootName }
end
function CreateDoorRewardPreview(door)
  previews = previews + 1
  door.PreviewReward = door.Room and (door.Room.ForceLootName or door.Room.ChosenRewardType or "") or ""
  door.PreviewRoomName = door.Room and door.Room.Name or ""
  door.PreviewAnimation = door.Room and (
    door.Room.NextRoomSet and "ExitPreview"
    or door.Room.ChosenRewardType == nil and "StoryPreview"
    or (door.Room.ChosenRewardType .. "Preview")
  ) or ""
  door.PreviewIcon = door.Room and door.Room.RewardPreviewIcon or nil
  door.PreviewFx = door.Room and door.Room.RewardPreviewFx or nil
end
local leaveCalls = 0
function LeaveRoom(run, door)
  assert(run == CurrentRun and (door == firstDoor or door == secondDoor) and door.Room)
  leaveCalls = leaveCalls + 1
  if run.CurrentRoom.SkipLoadNextMap then return end
  if door.chooseOnDeparture then
    -- RoomManager.LeaveRoom clears the offered exits before choosing the
    -- encounter, while CurrentRoom still points to the room being left.
    OfferedExitDoors = {}
    if door.chooseOnDeparture == "fault" then error("departure failed") end
    assert(ChooseEncounter(run, clone(door.Room)).Name == "NativeDefault",
      "a retained same-name room inherited the departure")
    door.Room.Encounter = ChooseEncounter(run, door.Room)
    RecordEncounter(run, door.Room.Encounter)
  end
  run.CurrentRoom = door.Room
  return door.Room
end
function AttemptUseDoor(door)
  if not door.ReadyToUse or door.Room == nil or OfferedExitDoors[door.ObjectId] ~= door then return false end
  return LeaveRoom(CurrentRun, door)
end
function Destroy(args) destroyed = destroyed + #args.Ids end
local inactivePoints = { 501 }
local pedestalIds = { 801, 802, 803 }
local secretPoints = { 601 }
local positions = { [601] = { X = 100, Y = 50 }, [602] = { X = 400, Y = 50 }, [850] = { X = 100, Y = 50 } }
local closestError = false
function GetClosest(args)
  if closestError then error("injected native footprint failure") end
  local nearest, distance
  local origin = assert(positions[args.Id])
  for _, id in ipairs(args.DestinationIds) do
    local point = positions[id]
    local value = (point.X - origin.X)^2 + (point.Y - origin.Y)^2
    if not distance or value < distance then nearest, distance = id, value end
  end
  return nearest
end
function IsWellShopEligible() return false end
function IsSellTraitShopEligible() return false end
function IsChallengeSwitchEligible() return false end
function IsShrinePointDoorEligible() return true end
function RefreshUseButton() end
function SetAnimation() end
local injectedSpawnError = false
function HandleSecretSpawns(run)
  assert(not IsSecretDoorEligible(run, run.CurrentRoom), "unrelated Chaos generation escaped scope")
  assert(not IsFishingEligible(run, run.CurrentRoom), "unrelated fishing escaped scope")
  assert(not IsShrinePointDoorEligible(run, run.CurrentRoom), "unrelated Erebus generation escaped scope")
  if injectedSpawnError then error("injected native spawn failure") end
  local points = GetIdsByType({ Name = "ChallengeSwitchBase" })
  if IsWellShopEligible(run, run.CurrentRoom) then
    run.CurrentRoom.WellShop = { ObjectId = points[1], AvailableUseText = "UseWell" }
  elseif IsSellTraitShopEligible(run, run.CurrentRoom) then
    run.CurrentRoom.SellTraitShop = { ObjectId = points[1], AvailableUseText = "UsePurge" }
  elseif IsChallengeSwitchEligible(run, #points) then
    run.CurrentRoom.ChallengeSwitch = { ObjectId = points[1], ChallengeAvailableUseText = "UseTrove", UnlockedAnimationName = "TroveReady" }
  end
end
function GetInactiveIdsByType(args) assert(args.Name == "FishingPoint"); return inactivePoints end
function GetIdsByType(args)
  if args.Name == "ChallengeSwitchBase" then return pedestalIds end
  assert(args.Name == "SecretPoint"); return secretPoints
end
function GetRandomValue(values)
  randomValueCalls = randomValueCalls + 1
  return values[1]
end
function GetRunDepth(run) return 8 end
local activated = 0
function Activate(args) activated = args.Id; inactivePoints = {} end
local traitUses = 0
function UseHeroTraitsWithValue() traitUses = traitUses + 1 end
function CheckRoomExitsReady(room) return true end
function thread(fn, ...) return fn(...) end
function FishingPointAvailablePresentation(room) assert(room.FishingPointId == 501) end
function IsFishingEligible(run, room)
  if room.PersistentFishing and room.oldCompleted then return false end
  return room.FishingPointChanceSuccess and room.rodUnlocked ~= false
end
function IsSecretDoorEligible(run, room) return room.SecretChanceSuccess and room.chaosUnlocked ~= false end
function ChooseNextRoomData(run, args)
  if args.RoomDataSet == RoomSetData.Secrets then return args.RoomDataSet[1] end
  local eligible, forced = {}, {}
  for _, data in pairs(RoomSetData[run.CurrentRoom.RoomSetName or "Tartarus"] or {}) do
    if IsRoomEligible(run, run.CurrentRoom, data, args) then
      eligible[#eligible + 1] = data
      if IsRoomForced(run, run.CurrentRoom, data, args) then forced[#forced + 1] = data end
    end
  end
  table.sort(eligible, function(a, b) return a.Name < b.Name end)
  return GetRandomValue(#forced > 0 and forced or eligible)
end
ObstacleData = { SecretDoor = { Name = "SecretDoor" }, WellShop = {}, SellTraitShop = {}, MoneyChallengeSwitch = {} }
function GetSecretDoorCost() return 12 end
local spawned = 0
function SpawnObstacle(args)
  spawned = spawned + 1
  if positions[args.DestinationId] then positions[700 + spawned] = clone(positions[args.DestinationId]) end
  return 700 + spawned
end
function SetupObstacle(door) assert(door.Name == "SecretDoor") end
function ExitDoorUnlockedPresentation(door) assert(door.HealthCost == 12) end
function AddResource(name, amount, source)
  assert(source == "MacGamingTrainer.Hades")
  GameState.Resources[name] = (GameState.Resources[name] or 0) + amount
  GameState.LifetimeResourcesGained[name] = (GameState.LifetimeResourcesGained[name] or 0) + amount
end
function AddMoney(amount, source) CurrentRun.Money = CurrentRun.Money + amount end
local loot, consumable = {}, nil
function GiveLoot(args) loot[#loot + 1] = args end
function CreateWeaponLoot(args) loot[#loot + 1] = { ForceLootName = "WeaponUpgrade", SpawnPoint = args.SpawnPoint } end
function CreateStackLoot(args) loot[#loot + 1] = { ForceLootName = "StackUpgrade", SpawnPoint = args.SpawnPoint } end
ConsumableData = { GemDrop = {} }
ActivatedObjects = {}
function CreateConsumableItem(id, name, cost) consumable = { ObjectId = id, Name = name, Cost = cost }; return consumable end
function ApplyConsumableItemResourceMultiplier(room, reward) reward.multiplied = true end
function ExtractValues(hero, reward) reward.extracted = hero.ObjectId end'''
