
import subprocess
import tempfile
import textwrap
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
RUNTIME = ROOT / "Modules/hades2/runtime/hades.lua"
LUA = require_lua52("scene owner availability runtime tests")

HARNESS = r'''
local runtimePath = assert(arg[1], "runtime path required")

-- Native RoomLogic.lua increments MapLoads in OnPreThingCreation and
-- RunStateInit clears the prior Hero.ObjectId on that same map-load path.
SessionState = { MapLoads = 1 }
GameState = {
  Resources = {},
  LifetimeResourcesGained = {},
  LifetimeResourcesSpent = {},
  RunHistory = {},
}
ResourceData = {}
ResourceDisplayOrderData = {}
TraitElementData = { Fire = { BaseElement = true } }
EnemyData = {}
PresetEventArgs = {}
ScreenData = {}
MapState = { RoomRequiredObjects = {} }
LootObjects = {}
ConsumableData = {}
RewardStoreData = {}
CodexOrdering = { OlympianGods = {}, Order = {} }
TraitData = {}
LootData = {}
UnitSetData = {}
ActiveEnemies = {}

local timerCalls = 0
UpdateTimers = function()
  timerCalls = timerCalls + 1
end

local unitPropertyCalls = {}
SetUnitProperty = function(args)
  unitPropertyCalls[#unitPropertyCalls + 1] = {
    DestinationId = args.DestinationId,
    Property = args.Property,
    Value = args.Value,
    ValueChangeType = args.ValueChangeType,
  }
end

local ammoCalls = 0
local lastAmmoDelta
UpdateWeaponAmmo = function(_, delta)
  ammoCalls = ammoCalls + 1
  lastAmmoDelta = delta
end
GetMaxAmmo = function() return 5 end

Damage = function() return "damage" end
SacrificeHealth = function() return "sacrifice" end
CalculateDamageMultipliers = function() return 1 end
UpdateHealthUI = function() end
UpdateRerollUI = function() end
ShowRerollUI = function() end
CheckActivatedTraits = function() end

CurrentHubRoom = {}
CurrentRun = nil

dofile(runtimePath)
local M = assert(__MacGamingTrainerV1, "resident runtime did not initialize")

local function fail(message)
  error("ASSERTION FAILED: " .. message, 0)
end

local function check(condition, message)
  if not condition then fail(message) end
end

local function eq(actual, expected, message)
  if actual ~= expected then
    fail(message .. ": expected=" .. tostring(expected) .. " actual=" .. tostring(actual))
  end
end

local function status()
  return M.dispatch("status", { includeCatalogs = false })
end

local function setFeature(name, value)
  return M.dispatch("set_feature", {
    feature = name,
    value = value,
    includeCatalogs = false,
  })
end

local function newTrainingRun(objectId, health, maxHealth, rerolls, fire)
  return {
    Hero = {
      ObjectId = objectId,
      Health = health,
      MaxHealth = maxHealth,
      -- Deliberately no Mana field. Health, elements, rerolls and movement
      -- have their own owners and must not depend on unrelated mana state.
      Ammo = { WeaponSkull = 0 },
      Elements = { Fire = fire },
      Traits = {},
      TraitDictionary = {},
    },
    CurrentRoom = {},
    NumRerolls = rerolls,
    ResourcesGained = {},
    ResourcesSpent = {},
  }
end

-- World Actions are live owner-bound state. A Hero-less hub does not publish
-- editable exits and cannot expose the retired global next-room mutation.
CurrentRun = nil
CurrentHubRoom = {}
local detachedWorld = status()
check(detachedWorld.capabilities.worldActions == false,
  "Hero-less hub incorrectly advertised World Actions")
check(type(detachedWorld.worldActions) == "table"
    and type(detachedWorld.worldActions.exits) == "table"
    and #detachedWorld.worldActions.exits == 0,
  "detached World Actions observation was not an explicit empty exit list")
check(detachedWorld.nextRoomReward == nil and detachedWorld.nextOccurrenceTarget == nil,
  "retired top-level world intents leaked into status")

-- A retained stale run room beside a distinct live Hub room likewise cannot
-- acquire exact-exit ownership merely because CurrentRun still exists.
CurrentRun = newTrainingRun(90, 30, 50, 0, 0)
CurrentHubRoom = { Name = "CrossroadsHub" }
local hubWorld = status()
check(hubWorld.capabilities.worldActions == false,
  "stale CurrentRun room incorrectly granted World Actions in the Hub")
check(type(hubWorld.worldActions.exits) == "table" and #hubWorld.worldActions.exits == 0,
  "Hub status exposed exits from a stale run room")

-- Restore the harness baseline before unrelated owner-family checks.
CurrentRun = nil
CurrentHubRoom = {}

-- GameState inventory editing in a Hero-less hub does not require native
-- resource transaction functions. A lock records durable intent and uses the
-- existing UpdateTimers owner until the AddResource/SpendResource hooks arrive.
do
  ResourceData.Money = {}
  GameState.Resources.Money = 12
  UpdateMoneyUI = function() end
  local before = status()
  check(before.capabilities.setResource, "Crossroads direct resource editing hidden")
  M.dispatch("set_resource", { resource = "Money", amount = 18,
    requestId = "crossroads-direct-resource", includeCatalogs = false })
  eq(GameState.Resources.Money, 18, "Crossroads direct inventory editing")
  local locked = M.dispatch("lock_resource", {
    resource = "Money", locked = true, includeCatalogs = false,
  })
  check(locked.moneyLocked and M.resourceLocks.Money == 18,
    "Crossroads resource lock could not be staged without native transaction hooks")
  check(M.hooks.AddResource == nil and M.hooks.SpendResource == nil,
    "missing transaction owner installed invalid resource hooks")
  GameState.Resources.Money = 1
  UpdateTimers(0)
  eq(GameState.Resources.Money, 18, "ownerless resource lock guard failed")
  AddResource = function(id, value)
    GameState.Resources[id] = (GameState.Resources[id] or 0) + value
  end
  SpendResource = function(id, value)
    GameState.Resources[id] = (GameState.Resources[id] or 0) - value
  end
  UpdateTimers(0)
  check(M.hooks.AddResource ~= nil and M.hooks.SpendResource ~= nil,
    "resource lock did not attach native hooks after function owner appeared")
  M.dispatch("lock_resource", { resource = "Money", locked = false, includeCatalogs = false })
  check(M.resourceLocks.Money == nil, "resource lock was not released")
  -- Native Money UI is a view observer, not the lock owner. Its temporary
  -- absence must not prevent exact inventory intent from being recorded.
  local moneyDisplay = UpdateMoneyUI
  UpdateMoneyUI = nil
  local relocked = M.dispatch("lock_resource", {
    resource = "Money", locked = true, includeCatalogs = false,
  })
  check(relocked.moneyLocked, "missing Money UI prevented resource lock ownership")
  M.dispatch("set_resource", {
    resource = "Money", amount = 19, requestId = "resource-without-ui",
    includeCatalogs = false,
  })
  eq(GameState.Resources.Money, 19,
    "Money inventory mutation was incorrectly owned by its optional UI observer")
  M.dispatch("lock_resource", { resource = "Money", locked = false, includeCatalogs = false })
  UpdateMoneyUI = moneyDisplay
end

-- GameState tables alone do not prove that a save/profile owner is loaded.
-- Main-menu presentation may retain containers, but without a Run or Hub scope
-- there is no current resource inventory owner and mutation must fail closed.
CurrentHubRoom = nil
local menuResource = status()
eq(menuResource.scene, "main_menu", "ownerless resource scene identity")
check(not menuResource.capabilities.setResource,
  "main menu fabricated a resource inventory owner from container tables alone")
M.resourceLocks.Money = 19
GameState.Resources.Money = 1
UpdateTimers(0)
eq(GameState.Resources.Money, 1,
  "staged resource lock bypassed the missing inventory owner in main menu")
M.resourceLocks.Money = nil
CurrentHubRoom = {}

-- Crossroads can expose global game functions while no run Hero exists.
-- Durable global hooks should arm immediately instead of waiting for the
-- combat-ready aggregate predicate.
do
  local state = setFeature("damageMultiplier", 2)
  eq(state.damageMultiplier, 2, "damage desired multiplier was not retained")
  check(state.desiredFeatures.damageEnabled == nil, "retired damage toggle leaked into desiredFeatures")
  check(state.activeFeatures.damageMultiplier, "global damage hook did not arm in Crossroads")
  local retiredOk = pcall(function() setFeature("damageEnabled", true) end)
  check(not retiredOk, "retired damageEnabled toggle was accepted by set_feature")

  state = setFeature("infiniteHealth", true)
  check(state.desiredFeatures.infiniteHealth, "health desired state was not retained")
  check(state.activeFeatures.infiniteHealth, "global health hooks did not arm in Crossroads")

  state = setFeature("infiniteAmmo", true)
  check(state.desiredFeatures.infiniteAmmo, "ammo desired state was not retained")
  check(state.activeFeatures.infiniteAmmo, "global ammo hook did not arm in Crossroads")
  eq(ammoCalls, 0, "ammo install fabricated a Hero refill without a Hero owner")
end

-- Missing native functions must leave session intent dormant until the
-- actual global entry point appears. The next lifecycle reconciliation arms it.
do
  local state = setFeature("autoMiniGames", true)
  check(state.desiredFeatures.autoMiniGames, "missing fishing function discarded desired state")
  check(state.dormantFeatures.autoMiniGames, "missing native function was not shown as dormant")
  check(not state.activeFeatures.autoMiniGames, "missing native function reported active")
  WaitForFishingInput = function() end
  UpdateTimers(0)
  state = status()
  check(state.activeFeatures.autoMiniGames, "late native fishing entry point did not arm")
end

-- Room generation probabilities are durable future-room intent. Missing
-- early native functions do not turn initial hub replay into a failed batch.
do
  local state = M.dispatch("set_gathering_probabilities", {
    probabilities = { flora = 45 }, includeCatalogs = false,
  })
  eq(state.gatheringProbabilities.flora, 45, "gathering pending intent")
  check(M.hooks["CreateRoom"] == nil, "room generation installed without native owner")
  CreateRoom = function(data) return data end
  DeepCopyTable = function(value) return value end
  ShallowCopyTable = function(value) return value end
  HasFamiliarTool = function() return false end
  GetTotalHeroTraitValue = function() return 0 end
  IsGameStateEligible = function() return true end
  UpdateTimers(0)
  check(M.hooks["CreateRoom"] ~= nil, "room generation did not remount when functions appeared")
  state = M.dispatch("set_chaos_gate_probability", {
    probability = 0, includeCatalogs = false,
  })
  eq(state.chaosGateProbability, 0, "Chaos probability lost without native door owner")
  check(M.hooks["CreateRoom"] ~= nil,
    "missing Chaos owner incorrectly removed the independently ready Gathering owner")
  check(M.hooks["IsSecretDoorEligible"] == nil,
    "missing Chaos native functions installed its invalid eligibility hook")
end

-- A training Hero can own health/elements/rerolls/movement even while an
-- unrelated mana field is absent. Each durable family must follow its actual
-- owner rather than any aggregate scene-readiness predicate.
-- Replay-safe lock targets can be staged before any Hero exists. They must
-- automatically remount on the future Hero without another Host round trip.
local deferredLocks = M.dispatchBatch({
  { command = "stage_desired_locks", params = {
    statLocks = { moveSpeed = 150 },
    vitalLocks = { health = { current = 40, max = 100 } },
    resourceLocks = {}, elementLocks = { Fire = 7 }, rerollsLock = 1,
  } },
})
check(deferredLocks.healthLocked and deferredLocks.stats.moveSpeed.locked,
  "ownerless lock staging was lost")
eq(deferredLocks.residentDesiredLocks.statLocks.moveSpeed, 150, "staged stat intent")

CurrentHubRoom = nil
CurrentRun = newTrainingRun(101, 40, 100, 1, 2)
status()

-- A genuine Crossroads training owner must be recognized as such, even
-- when its active Hero has no Mana and a run-shaped CurrentRoom is present.
CurrentHubRoom = {}
local training = status()
eq(training.scene, "crossroads", "training scene identity")
eq(training.status, "ready", "training owner must be operational")
check(training.capabilities.setHealth, "health editor unavailable with valid Hero health")
local healthDisplay = UpdateHealthUI
UpdateHealthUI = nil
local healthWithoutUI = status()
check(healthWithoutUI.capabilities.setHealth,
  "health owner was incorrectly coupled to its optional UI observer")
M.dispatch("set_vital", {
  vital = "health", field = "current", value = 39, includeCatalogs = false,
})
eq(CurrentRun.Hero.Health, 39, "health mutation failed without optional UI observer")
M.dispatch("set_vital", {
  vital = "health", field = "current", value = 40, includeCatalogs = false,
})
UpdateHealthUI = healthDisplay
check(not training.capabilities.setMana, "missing Mana exposed a writable Mana control")
check(training.capabilities.setRerolls, "run counter owner unavailable in training")
check(training.capabilities.setSpellCharge, "Hero spell charge unavailable in training")
check(training.capabilities.traitInventory,
  "Hero trait inventory owner was hidden by the Crossroads label")
check(training.capabilities.traitMutation,
  "Hero trait mutation owner was hidden by the Crossroads label")
check(training.capabilities.acquireExactReward,
  "exact Trait acquisition was incorrectly coupled to Room/Reward Context")
check(not training.capabilities.spawnReward,
  "room-backed reward spawning escaped without a current Room owner")
check(training.capabilities.activeRun == nil,
  "aggregate activeRun capability survived owner decomposition")
check(training.currentRunTraitsReason ~= "noActiveRun",
  "trait inventory still depends on an adventure-run partition")
local trainingMenuOk, trainingMenuError = pcall(M.dispatch, "open_sell_traits", { includeCatalogs = false })
check(not trainingMenuOk and tostring(trainingMenuError):find("missing OpenSellTraitMenu", 1, true) ~= nil,
  "native sell menu was refused by scene partition instead of its own native prerequisites")

-- A room is current by object identity, not by a Crossroads-vs-run label.
-- If the hub pointer and CurrentRun.CurrentRoom identify the same room owner,
-- room/reward operations can expose their own capability.
CurrentHubRoom = CurrentRun.CurrentRoom
local sharedRoomOwner = status()
check(sharedRoomOwner.capabilities.roomContext,
  "current room owner was hidden because CurrentHubRoom exists")
check(sharedRoomOwner.capabilities.spawnReward,
  "reward context was hidden despite a resolvable room/Hero/map owner")
CurrentHubRoom = nil
-- The resident applies targets on the lifecycle tick, before any UI edit.
UpdateTimers(0)
eq(CurrentRun.Hero.Health, 40, "staged health not restored without Host event")
eq(CurrentRun.Hero.Elements.Fire, 7, "staged elements not restored without Host event")
eq(CurrentRun.NumRerolls, 1, "staged rerolls not restored without Host event")

local statState = M.dispatch("set_stat", {
  stat = "moveSpeed",
  locked = true,
  value = 150,
  includeCatalogs = false,
})
check(statState.stats.moveSpeed.locked, "movement target was not retained")
eq(statState.stats.moveSpeed.target, 150, "movement target")
check(statState.statAvailable.moveSpeed, "movement owner was hidden by unrelated mana state")
check(#unitPropertyCalls > 0, "movement target was not applied")
eq(unitPropertyCalls[#unitPropertyCalls].DestinationId, 101, "movement applied to wrong Hero")
eq(unitPropertyCalls[#unitPropertyCalls].Value, 1.5, "movement multiplier")

local vitalState = M.dispatch("lock_vital", {
  vital = "health",
  locked = true,
  includeCatalogs = false,
})
check(vitalState.healthLocked, "health lock was rejected by unrelated mana state")

local elementState = M.dispatch("set_element", {
  element = "Fire",
  amount = 7,
  includeCatalogs = false,
})
eq(CurrentRun.Hero.Elements.Fire, 7, "element edit")
elementState = M.dispatch("lock_element", {
  element = "Fire",
  locked = true,
  includeCatalogs = false,
})
check(elementState.elements[1].locked, "element lock was rejected by unrelated mana state")

local rerollState = M.dispatch("lock_rerolls", {
  locked = true,
  includeCatalogs = false,
})
check(rerollState.rerollsLocked, "reroll lock was rejected by unrelated mana state")

-- A live adventure Run/Room/Hero is one owner even if an unrelated vital
-- is momentarily absent. A native menu can then independently reject missing
-- *native menu APIs*, not the entire live run because Mana is unavailable.
local runWithoutMana = status()
eq(runWithoutMana.scene, "run", "adventure owner scene identity")
check(runWithoutMana.capabilities.traitInventory,
  "trait inventory owner was incorrectly gated on missing Mana")
check(runWithoutMana.capabilities.traitMutation,
  "trait mutation owner was incorrectly gated on missing Mana")
check(runWithoutMana.capabilities.roomContext,
  "room owner was incorrectly gated on missing Mana")
check(runWithoutMana.capabilities.activeRun == nil,
  "aggregate activeRun capability survived owner decomposition")
check(runWithoutMana.currentRunTraitsReason ~= "noActiveRun",
  "trait inventory was incorrectly gated on missing Mana")
local menuOk, menuError = pcall(M.dispatch, "open_sell_traits", { includeCatalogs = false })
check(not menuOk and tostring(menuError):find("missing OpenSellTraitMenu", 1, true) ~= nil,
  "native sell menu was refused by an unrelated vital rather than its own missing native API")

-- Filling in Mana changes only Mana capability, not the already-live run owner.
CurrentRun.Hero.Mana, CurrentRun.Hero.MaxMana = 20, 50
local afterMana = status()
check(afterMana.capabilities.traitInventory and afterMana.capabilities.roomContext,
  "unrelated Mana owner changed existing trait/room owners")

-- Native KillHero leaves CurrentRun.Hero.IsDead=true after the next Hub map
-- reattaches that SAME Hero table to its live _PlayerUnit in SetupHeroObject.
-- The original tests used fresh training Heroes without a death record, which
-- hid both resident owner rejection and run-scoped hooks silently bypassing
-- their body even when reported active.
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
GetHeroTrait = GetHeroTrait or function() end
CallFunctionName = CallFunctionName or function(name, ...) return _G[name](...) end
thread = thread or function(fn, ...) return fn(...) end
CheckOnManaSpendPowers = function() end
killTaggedThreads = function() end
ManaRegen = function() end
HeroHasTrait = HeroHasTrait or function() return false end
ReserveMana = function() end
ChaosManaDrainPresentation = function() end
ManaDelta = function(delta)
  CurrentRun.Hero.Mana = CurrentRun.Hero.Mana + delta
end
GetHeroMaxAvailableMana = function() return CurrentRun.Hero.MaxMana end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
local runMana = setFeature("infiniteMana", true)
check(runMana.activeFeatures.infiniteMana, "in-run infinite mana setup failed")
setFeature("infiniteAmmo", false)
local runAmmo = setFeature("infiniteAmmo", true)
check(runAmmo.activeFeatures.infiniteAmmo, "run-owned infinite ammo setup failed")
check(M.hooks.UpdateWeaponAmmo ~= nil and M.hooks.UpdateWeaponAmmo.scope == "run",
  "fixture did not arm a run-captured hook")

CurrentRun.Hero.IsDead = true
SessionMapState = { HandlingDeath = true }
local deadRun = status()
check(not deadRun.capabilities.setHealth and not deadRun.capabilities.setMana,
  "dead adventure Hero was incorrectly resolved while death was being handled")

-- Native map loading clears ObjectId before publishing the Hub and rebinding
-- the playable unit. A stale pre-load Hero remains unavailable even if a Hub
-- object is already visible; no MapLoads generation bookkeeping is needed.
-- KillHero clears HandlingDeath before the map transition. OnPreThingCreation
-- then runs RunStateInit (clearing ObjectId) before the Hub is published.
SessionMapState.HandlingDeath = false
local afterDeathHandling = status()
check(not afterDeathHandling.capabilities.setHealth and not afterDeathHandling.capabilities.setMana,
  "dead Hero became available after HandlingDeath cleared but before Hub publication")

CurrentRun.Hero.ObjectId = nil
SessionMapState = {} -- SessionMapStateInit replaces the map-local state table.
local beforeHubAttach = status()
check(not beforeHubAttach.capabilities.setHealth and not beforeHubAttach.capabilities.setMana,
  "map loading exposed a dead Hero after ObjectId was cleared but before Hub attachment")
CurrentHubRoom = { Name = "Hub_Main" }
local awaitingHubAttach = status()
check(not awaitingHubAttach.capabilities.setHealth and not awaitingHubAttach.capabilities.setMana,
  "Hub pointer was treated as a bound Hero before SetupHeroObject")

-- SetupHeroObject attaches the new Hub player; IDs may be recycled (101).
-- Historical IsDead persists, while the native death-handling flag is already clear.
CurrentRun.Hero.ObjectId = 101
CurrentRun.Hero.InvulnerableFlags = {}
CurrentRun.Hero.ImmuneToForceFlags = {}
local resumedHub = status()
check(resumedHub.capabilities.setHealth and resumedHub.capabilities.setMana,
  "post-death reattached Hub Hero lost Health/Mana owners")
check(resumedHub.capabilities.traitMutation and resumedHub.capabilities.setElements,
  "post-death reattached Hub Hero lost independent Trait/Element owners")
check(resumedHub.activeFeatures.infiniteMana,
  "post-death Hub Hero kept infinite mana dormant despite native reattachment")
eq(CurrentRun.Hero.Mana, 20, "reattached infinite mana must retain the live value")
ManaDelta(-8)
eq(CurrentRun.Hero.Mana, 20,
  "post-death Hub infinite-mana hook must prevent debit")
lastAmmoDelta = nil
UpdateWeaponAmmo("WeaponSkull", -2)
eq(lastAmmoDelta, 0,
  "run-captured global ammo hook reported active but bypassed in playable Hub")

CurrentRun.Hero.IsDead = nil
CurrentHubRoom = nil

-- Losing the Hero must release Hero-owned runtime state without erasing durable
-- intent. Global session hooks remain usable in the Crossroads.
CurrentRun = nil
CurrentHubRoom = {}
local hub = status()
check(hub.damageMultiplier == 2 and hub.activeFeatures.damageMultiplier,
  "global damage hook did not survive the Hero-less Crossroads")
check(hub.desiredFeatures.infiniteAmmo and hub.activeFeatures.infiniteAmmo,
  "global ammo hook did not survive the Hero-less Crossroads")
check(hub.stats.moveSpeed.locked, "movement target was erased when Hero disappeared")
check(not hub.statAvailable.moveSpeed, "movement reported available without a Hero owner")
check(hub.healthLocked, "health lock was erased when Hero disappeared")
check(hub.rerollsLocked, "reroll lock was erased when Hero disappeared")

-- A replacement Hero automatically receives the retained Hero-owned state.
CurrentHubRoom = nil
CurrentRun = newTrainingRun(202, 15, 80, 0, 1)
status()
UpdateTimers(0)
local restored = status()

eq(CurrentRun.Hero.Health, 40, "health lock did not migrate to replacement Hero")
eq(CurrentRun.Hero.MaxHealth, 100, "maximum health lock did not migrate to replacement Hero")
eq(CurrentRun.Hero.Elements.Fire, 7, "element lock did not migrate to replacement Hero")
eq(CurrentRun.NumRerolls, 1, "reroll lock did not migrate to replacement run")
check(restored.stats.moveSpeed.locked and restored.statAvailable.moveSpeed,
  "movement target did not become available on replacement Hero")

local reapplied = false
for _, call in ipairs(unitPropertyCalls) do
  if call.DestinationId == 202 and call.Property == "Speed" and call.Value == 1.5 then
    reapplied = true
    break
  end
end
check(reapplied, "movement target was not reapplied to replacement Hero")
check(timerCalls > 0, "scene guard did not run")

-- The configured coefficient survives unlock, even across a timer reconcile.
local function gateDamage(value, locked)
  return M.dispatch("set_feature", {feature = "damageMultiplier", value = value, locked = locked, includeCatalogs = false})
end
local released = gateDamage(1.5, false)
eq(released.damageMultiplier, 1.5, "unlocked damage coefficient was lost")
check(not released.damageMultiplierLocked and not released.activeFeatures.damageMultiplier, "unlocked damage was reported active")
UpdateTimers(0.016)
eq(CalculateDamageMultipliers(CurrentRun.Hero), 1, "unlocked factor was remounted")
check(gateDamage(1.5, true).activeFeatures.damageMultiplier, "damage lock did not rearm")
eq(CalculateDamageMultipliers(CurrentRun.Hero), 1.5, "damage lock used the wrong factor")
check(not pcall(gateDamage, 2, 1), "non-boolean lock was accepted")
eq(CalculateDamageMultipliers(CurrentRun.Hero), 1.5, "invalid request changed damage")
check(gateDamage(1, true).activeFeatures.damageMultiplier, "explicit neutral lock did not own its hook")
-- Disabling damageMultiplier (1x) must release the native hook cleanly.
local offDamage = setFeature("damageMultiplier", 1)
eq(offDamage.damageMultiplier, 1, "damageMultiplier failed to reset to 1x")
check(not offDamage.activeFeatures.damageMultiplier, "damageMultiplier stayed active at 1x")
eq(CalculateDamageMultipliers(CurrentRun.Hero), 1, "damageMultiplier hook remained wrapped after reset")

-- Missing CalculateDamageMultipliers keeps damageMultiplier dormant until loaded.
local originalDamageFn = CalculateDamageMultipliers
CalculateDamageMultipliers = nil
local dormantDamage = setFeature("damageMultiplier", 3)
eq(dormantDamage.damageMultiplier, 3, "missing damage fn discarded desired multiplier")
check(not dormantDamage.featureSupport.damageMultiplier, "missing damage fn reported supported")
check(not dormantDamage.activeFeatures.damageMultiplier, "missing damage fn reported active")
check(dormantDamage.dormantFeatures.damageMultiplier, "missing damage fn was not marked dormant")
CalculateDamageMultipliers = originalDamageFn
UpdateTimers(0)
local armedDamage = status()
check(armedDamage.featureSupport.damageMultiplier, "restored damage fn remained unsupported")
check(armedDamage.activeFeatures.damageMultiplier, "restored damage fn did not arm on UpdateTimers")
eq(CalculateDamageMultipliers(CurrentRun.Hero), 3, "armed damageMultiplier hook did not multiply damage")

-- Failed reconciliation on damageMultiplier rolls back both the multiplier and hook.
M.dispatch("disable_all", { includeCatalogs = false })
local originalUpdateTimers = UpdateTimers
UpdateTimers = nil
local rollbackOk = pcall(function() setFeature("damageMultiplier", 4) end)
check(not rollbackOk, "damageMultiplier succeeded when guard install failed")
eq(M.damageMultiplier, 1, "damageMultiplier failed to roll back after guard error")
UpdateTimers = originalUpdateTimers
eq(CalculateDamageMultipliers(CurrentRun.Hero), 1, "failed damageMultiplier install left hook wrapped")

-- Drive the shipped damage arithmetic on plain Lua fixture objects. Keep the
-- separate frontend test as the witness for how typed percentages reach the wire.
do
  local hero, enemy = CurrentRun.Hero, { ObjectId = 99 }
  local hits = 0
  Damage = function(_, args) hits = hits + 1; return args.DamageAmount end
  for _, row in ipairs({
    -- Historical raw 100 used in both units, then the three corrected UI pairs.
    { 100, 100, 8000, 80 }, { 1, 100, 80, 80 },
    { 1.5, 150, 120, 120 }, { 2, 200, 160, 160 },
  }) do
    local outgoing = setFeature("damageMultiplier", row[1])
    local incoming = M.dispatch("set_stat", {stat="enemyDamage", value=row[2], includeCatalogs=false})
    eq(outgoing.damageMultiplier, row[1], "outgoing factor readback")
    eq(incoming.stats.enemyDamage.value, row[2], "incoming percent readback")
    eq(80 * CalculateDamageMultipliers(hero, enemy), row[3], "eligible outgoing damage on base 80")
    eq(80 * CalculateDamageMultipliers(enemy, hero), 80, "outgoing factor applied to another attacker")
    local source = { AttackerId = enemy.ObjectId, DamageAmount = 80 }
    local before = hits
    eq(Damage(hero, source), row[4], "eligible incoming damage on base 80")
    eq(source.DamageAmount, 80, "incoming scaling mutated the source hit")
    eq(Damage(hero, { AttackerId = hero.ObjectId, DamageAmount = 80 }), 80, "incoming scaled self damage")
    eq(Damage(hero, { DamageAmount = 80 }), 80, "incoming scaled unattributed damage")
    eq(hits - before, 3, "one original hit per damage request")
  end
  M.dispatch("disable_all", {includeCatalogs=false})
  eq(80 * CalculateDamageMultipliers(hero, enemy), 80, "outgoing scale did not reset")
  eq(Damage(hero, { AttackerId = enemy.ObjectId, DamageAmount = 80 }), 80, "incoming scale did not reset")
end
print("hades2_damage_percent_effects_ok")

-- The trainer must pass fractional eligible gains through exactly once: the
-- original game callback, not the percent editor, owns the rounding policy.
do
  ResourceData = { Money={}, PlantFMoly={} }
  ResourceDisplayOrderData = { "Money", "PlantFMoly" }
  local calls = 0
  AddResource = function(id, amount, source, args)
    calls = calls + 1
    return {id=id, amount=amount, source=source, args=args}
  end
  local function gain(id, amount, source, expected)
    local before, context = calls, {}
    local result = AddResource(id, amount, source, context)
    eq(calls, before + 1, "single original gain callback")
    eq(result.id, id, "gain resource identity")
    eq(result.amount, expected, "unrounded gain passed to original callback")
    eq(result.source, source, "gain source")
    eq(result.args, context, "unchanged gain context")
  end
  -- Resident range rejection must leave the previous factor intact.
  for _, key in ipairs({"moneyMultiplier", "resourceMultiplier"}) do
    for _, value in ipairs({1, 100}) do
      setFeature(key, value)
      eq(M[key], value, "inclusive multiplier boundary")
    end
    for _, value in ipairs({0.99, 100.01, 0/0, math.huge, true}) do
      local ok, message = pcall(setFeature, key, value)
      check(not ok and tostring(message):find("Multiplier must be 1..100", 1, true), "multiplier range refusal")
      eq(M[key], 100, "refusal preserved factor")
    end
  end
  local speedOK = pcall(setFeature, "gameSpeed", 2)
  check(not speedOK, "Core-owned gameSpeed must not become a resident feature")
  setFeature("moneyMultiplier", 1.5)
  setFeature("resourceMultiplier", 1.5)
  for _, id in ipairs({"Money", "PlantFMoly"}) do gain(id, 3, "Reward", 3) end
  setFeature("moneyMultiplierEnabled", true)
  gain("Money", 3, "Reward", 4.5)
  gain("PlantFMoly", 3, "Reward", 3)
  setFeature("resourceMultiplierEnabled", true)
  for _, id in ipairs({"Money", "PlantFMoly"}) do
    gain(id, 3, "Reward", 4.5)
    gain(id, 0, "Reward", 0)
    gain(id, -3, "Reward", -3)
    gain(id, 3, "MacGamingTrainer", 3)
  end
  gain("UnknownResource", 3, "Reward", 3)
  setFeature("moneyMultiplierEnabled", false)
  gain("Money", 3, "Reward", 3)
  gain("PlantFMoly", 3, "Reward", 4.5)
  setFeature("resourceMultiplierEnabled", false)
  gain("PlantFMoly", 3, "Reward", 3)
end
print("hades2_gain_percent_dispatch_ok")
-- Metric scopes name real native owners, not just the catalog generation.
do
  M.dispatch("disable_all", {includeCatalogs=false})
  CurrentRun, CurrentHubRoom = nil, nil
  CalculateCritChance = function() return 0.15 end
  GetTotalHeroTraitValue = function(_, args) return args and args.IsMultiplier and 1 or 0 end
  local nonce = "metric-owner-fixture"
  local function observe()
    return M.observe("status", {includeCatalogs=false}, nonce, nil)
  end
  local menu = observe()
  check(menu.metricOwnerScope.hero == nil and menu.metricOwnerScope.money == nil and menu.metricOwnerScope.run == nil,
        "absent native owner acquired a scope")
  local session = menu.metricOwnerScope.session.token
  check(menu.stats.crit.value == nil, "unset crit was fabricated as a reading")
  local crit = M.dispatch("set_stat", {stat="crit", value=40, expectedMetricOwner=session, includeCatalogs=false})
  eq(crit.stats.crit.value, 40, "configured crit on the actual session")
  local critLock = M.dispatch("set_stat", {stat="crit", locked=true, expectedMetricOwner=session, includeCatalogs=false})
  check(critLock.stats.crit.locked and critLock.stats.crit.value == 40, "crit lock lacked configured readback")
  M.dispatch("set_stat", {stat="crit", locked=false, expectedMetricOwner=session, includeCatalogs=false})

  CurrentHubRoom = {}
  local hub = observe().metricOwnerScope
  check(hub.money ~= nil and hub.profile ~= nil and hub.hero == nil, "money/profile evidence invented a Hero")
  CurrentRun = newTrainingRun(303, 30, 80, 1, 2)
  CurrentRun.CurrentRoom = CurrentHubRoom
  CurrentRun.Hero.Mana, CurrentRun.Hero.MaxMana = 20, 60
  local nativePrimed = 10
  GetHeroMaxAvailableMana = function() return CurrentRun.Hero.MaxMana - nativePrimed end
  local ready = observe().metricOwnerScope
  local owner = ready.hero.token
  CurrentRun.Hero.Health = nil
  local missing = observe()
  check(M.json(missing):find('"health":null', 1, true) ~= nil and not missing.capabilities.setHealth and missing.metricOwnerScope.hero.token == owner,
        "temporary missing reading fabricated value or changed a real owner")
  CurrentRun.Hero.Health = 30
  eq(observe().metricOwnerScope.hero.token, owner, "same owner did not retain evidence")
  local function vital(kind, field, value, witness)
    return M.dispatch("set_vital", {vital=kind, field=field, value=value, expectedMetricOwner=witness, includeCatalogs=false})
  end
  eq(vital("health", "max", 150, owner).maxHealth, 150, "maximum receipt")
  eq(vital("health", "current", 120, owner).health, 120, "postmaximum current receipt")
  check(not pcall(function() vital("health", "current", 151, owner) end) and CurrentRun.Hero.Health == 120,
        "scoped invalid current was silently clamped")
  local lock = M.dispatch("lock_vital", {vital="health",locked=true,expectedMetricOwner=owner,includeCatalogs=false})
  check(lock.healthLocked and lock.health == 120 and lock.maxHealth == 150, "exact current/maximum lock")
  M.dispatch("lock_vital", {vital="health",locked=false,expectedMetricOwner=owner,includeCatalogs=false})
  eq(vital("mana", "max", 90, owner).availableMana, 80, "real reserved mana capacity")
  eq(vital("mana", "current", 80, owner).mana, 80, "current respects reserved mana")
  check(not pcall(function() vital("mana", "current", 81, owner) end) and CurrentRun.Hero.Mana == 80,
        "scoped reserved mana silently clamped")
  eq(observe().primedMana, 10, "native priming")
  eq(vital("primedMana", "current", 30, owner).mana, 60, "priming caps current Magick")
  eq(vital("primedMana", "current", 90, owner).availableMana, 0, "fully primed")
  eq(vital("primedMana", "current", 0, owner).availableMana, 90, "clear priming")
  check(not pcall(function() vital("primedMana", "current", 91, owner) end), "accepted excess priming")
  check(not pcall(function() vital("primedMana", "max", 10, owner) end), "accepted priming maximum")
  local function lockPrime(enabled)
    return M.dispatch("lock_vital", {vital="primedMana",locked=enabled,expectedMetricOwner=owner,includeCatalogs=false})
  end
  check(lockPrime(true).primedManaLocked, "lock priming")
  nativePrimed = 20
  eq(GetHeroMaxAvailableMana(), 90, "native reservation cannot override lock")
  nativePrimed = 10
  eq(vital("primedMana", "current", 10, owner).primedMana, 10, "edit priming lock")
  check(not lockPrime(false).primedManaLocked, "unlock priming")
  nativePrimed = 20
  eq(GetHeroMaxAvailableMana(), 70, "native reservation follows unlock")
  nativePrimed = 10
  eq(vital("mana", "current", 80, owner).mana, 80, "restore current Magick")
  vital("primedMana", "current", 0, owner)
  vital("mana", "current", 90, owner)
  local disabled = M.dispatch("disable_all", {includeCatalogs=false})
  eq(disabled.primedMana, 10, "disable restores native reservations")
  eq(disabled.mana, 80, "disable restores native capacity")
  owner = observe().metricOwnerScope.hero.token
  GetHeroMaxAvailableMana = function() error("capacity temporarily unavailable") end
  check(M.json(observe()):find('"availableMana":null', 1, true) ~= nil, "unavailable reserved mana was inferred from total")
  check(not pcall(function() vital("mana", "current", 70, owner) end) and CurrentRun.Hero.Mana == 80,
        "scoped mana wrote without actual capacity")
  GetHeroMaxAvailableMana = function() return CurrentRun.Hero.MaxMana - 10 end
  CurrentRun.Hero.Elements = {Fire=4}
  local replacementElements = observe().metricOwnerScope
  check(replacementElements.elements.token ~= ready.elements.token and replacementElements.hero.token == owner,
        "element container replacement invalidated unrelated Hero or reused stale element scope")
  CurrentRun = newTrainingRun(303, 25, 60, 2, 1)
  CurrentRun.CurrentRoom = CurrentHubRoom
  check(not pcall(function() vital("health", "current", 50, owner) end), "old scope wrote replacement Hero with the same ObjectId")
  eq(CurrentRun.Hero.Health, 25, "stale write mutated replacement")
  local nextOwner = observe().metricOwnerScope.hero.token
  check(nextOwner ~= owner, "owner identity reused")
  eq(vital("health", "current", 50, nextOwner).health, 50, "new explicit owner did not admit edit")
  M.dispatch("disable_all", {includeCatalogs=false})
  check(observe().metricOwnerScope.hero.token ~= nextOwner, "Disable All reused scope")
end
-- A profile can replace the inventory in the same native process and Lua
-- generation, keeping the entire material catalog. The old Host draft must
-- never target the new save, even before another status has reached the Worker.
do
  M.dispatch("disable_all", {includeCatalogs=false})
  CurrentRun, CurrentHubRoom = nil, {}
  ResourceData = {Money={}, PlantFMoly={}}
  ResourceDisplayOrderData = {"Money", "PlantFMoly"}
  GameState = { Resources={Money=12, PlantFMoly=7}, LifetimeResourcesGained={}, LifetimeResourcesSpent={}, RunHistory={} }
  local oldInventory = GameState.Resources
  local first = M.observe("status", {includeCatalogs=false}, "metric-owner-fixture", nil)
  local owner = first.metricOwnerScope.profile.token
  GameState = { Resources={Money=12, PlantFMoly=50}, LifetimeResourcesGained={}, LifetimeResourcesSpent={}, RunHistory={} }
  local function edit(witness, requestId)
    return M.dispatch("set_resource", {resource="PlantFMoly", amount=9, requestId=requestId,
      expectedMetricOwner=witness, includeCatalogs=false})
  end
  check(not pcall(function() edit(owner, "stale-material-draft") end), "old profile draft entered replacement inventory")
  check(not pcall(function() M.dispatch("lock_resource", {resource="PlantFMoly",locked=true,
      expectedMetricOwner=owner,includeCatalogs=false}) end), "old profile scope armed replacement lock")
  eq(oldInventory.PlantFMoly, 7, "previous profile changed")
  eq(GameState.Resources.PlantFMoly, 50, "stale edit overwrote new material count")
  check(M.resourceLocks.PlantFMoly == nil, "stale lock changed native intent")
  local next = M.observe("status", {includeCatalogs=false}, "metric-owner-fixture", nil)
  local nextOwner = next.metricOwnerScope.profile.token
  check(nextOwner ~= owner and next.__trainerObservation.generation == first.__trainerObservation.generation,
      "replacement profile was not a separate native owner in the same resident")
  edit(nextOwner, "fresh-material-draft")
  eq(GameState.Resources.PlantFMoly, 9, "fresh explicit material owner refused")
  M.dispatch("lock_resource", {resource="PlantFMoly",locked=true,expectedMetricOwner=nextOwner,includeCatalogs=false})
  eq(M.resourceLocks.PlantFMoly, 9, "fresh exact profile lock")
  M.dispatch("lock_resource", {resource="PlantFMoly",locked=false,expectedMetricOwner=nextOwner,includeCatalogs=false})
end
print("hades2_material_profile_scope_ok")
print("hades2_metric_owner_binding_ok")
print("hades2_scene_owner_availability_ok")
'''

with tempfile.TemporaryDirectory(prefix="mgt-scene-owner-availability-") as td:
    harness = Path(td) / "scene_owner_availability.lua"
    harness.write_text(textwrap.dedent(HARNESS), encoding="utf-8")

    proc = subprocess.run(
        [LUA, str(harness), str(RUNTIME)],
        cwd=ROOT,
        text=True,
        capture_output=True,
        timeout=30,
    )
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    assert "hades2_scene_owner_availability_ok" in proc.stdout, proc.stdout
    print(proc.stdout.strip())
