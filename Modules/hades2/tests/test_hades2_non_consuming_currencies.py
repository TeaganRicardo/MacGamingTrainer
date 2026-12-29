"""Non-consuming currencies retain gains through the public resident seam.

Native resource/UI entry points are in-memory fixtures of the supported build.
This does not launch Hades II or access a real save.
"""

import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
LUA = require_lua52("non-consuming Hades currencies")

HARNESS = r'''
SessionState = {}
GameState = { Resources = { Money = 20, Ore = 8 }, LifetimeResourcesGained = {},
  LifetimeResourcesSpent = {}, RunHistory = {} }
ResourceData = { Money = { OnSpentFunctionName = "FixtureSpend" }, Ore = { OnSpentFunctionName = "FixtureSpend" } }
ScreenState = {}; SessionMapState = {}; RerollCosts = { ReuseIncrement = 1 }
ResourceDisplayOrderData = { { "Ore" } }
TraitElementData = {}; TraitData = {}; EnemyData = {}; PresetEventArgs = {}
ScreenData = {}; MapState = { RoomRequiredObjects = {} }; LootObjects = {}
ConsumableData = {}; RewardStoreData = {}; LootData = {}
CodexOrdering = { OlympianGods = {}, Order = {} }
CurrentRun = { Hero = { ObjectId = 1, Health = 100, MaxHealth = 100,
  Traits = {}, TraitDictionary = {}, Elements = {} }, CurrentRoom = {},
  ResourcesGained = {}, ResourcesSpent = {}, NumRerolls = 5 }
UpdateTimers = function() end
UpdateMoneyUI = function() end
UpdateRerollUI = function() end
ShowRerollUI = function() end
round = function(value) return math.floor(value + 0.5) end
local questChecks, spentCallback, spendPresentation = 0, nil, 0
thread = function(fn, ...) return fn(...) end
CheckQuestStatus = function() questChecks = questChecks + 1 end
CallFunctionName = function(name, ...) return _G[name](...) end
ResourceSpendPresentation = function() spendPresentation = spendPresentation + 1 end
FixtureSpend = function(id, amount, source, args)
  spentCallback = { resource = id, amount = amount, source = source, args = args }
  if source == "BonusPurchase" then AddResource("Money", 2, "PurchaseBonus") end
end
local panelAccept, doorAccept, checkpoint, rng, blocks = 0, 0, 0, 0, 0
local rerollPresentations = 0
AddInputBlock = function(args)
  blocks = blocks + 1
  if args.Name == "AttemptPanelReroll" then panelAccept = panelAccept + 1
  else doorAccept = doorAccept + 1 end
end
RemoveInputBlock = function() blocks = blocks - 1 end
HideTopMenuScreenTooltips = function() end
IncrementTableValue = function(t, k, v) t[k] = (t[k] or 0) + v end
RandomSynchronize = function(value) rng = value end
InvalidateCheckpoint = function() checkpoint = checkpoint + 1 end
PreRerollPanelPresentation = function() end
PostRerollPanelPresentation = function() end
RerollSpendPresentation = function() rerollPresentations = rerollPresentations + 1 end
RandomInt = function(minimum) return minimum end
PreRerollPresentation = function() coroutine.yield("native presentation") end
PostRerollPresentation = function() end
wait = function() coroutine.yield("native presentation") end
FixtureReroll = function() end

-- ResourceLogic.lua: zero spends return false; ordinary positive spends
-- report success and update native accounting. A zero-amount call cannot
-- stand in for a successful non-consuming purchase.
SpendResource = function(id, amount, source, args)
  if GameState.Resources[id] == nil or GameState.Resources[id] < amount
      or amount == 0 then return false end
  local rounded = round(amount)
  GameState.Resources[id] = GameState.Resources[id] - rounded
  args = args or {}
  if not args.NoLifetimeEffect then
    GameState.LifetimeResourcesSpent[id] = (GameState.LifetimeResourcesSpent[id] or 0) + rounded
  end
  CurrentRun.ResourcesSpent[id] = (CurrentRun.ResourcesSpent[id] or 0) + rounded
  if not args.SkipQuestStatusCheck then thread(CheckQuestStatus) end
  CallFunctionName(ResourceData[id].OnSpentFunctionName, id, amount, source, args)
  if not args.SkipResourceSpendPresentation then thread(ResourceSpendPresentation, id, amount, args) end
  return true
end
AttemptPanelReroll = function(screen, button)
  local cost = button.Cost
  if not cost or ScreenState.InTransition or CurrentRun.NumRerolls < cost or cost < 0 then return end
  AddInputBlock({ Name = "AttemptPanelReroll" })
  HideTopMenuScreenTooltips({})
  CurrentRun.NumRerolls = CurrentRun.NumRerolls - cost
  CurrentRun.CurrentRoom.SpentRerolls = CurrentRun.CurrentRoom.SpentRerolls or {}
  if button.RerollId then IncrementTableValue(CurrentRun.CurrentRoom.SpentRerolls, button.RerollId, RerollCosts.ReuseIncrement) end
  UpdateRerollUI(CurrentRun.NumRerolls)
  RandomSynchronize(CurrentRun.NumRerolls)
  InvalidateCheckpoint()
  if button.RerollFunctionName then
    ScreenState.InTransition = true
    PreRerollPanelPresentation(screen, button)
    CallFunctionName(button.RerollFunctionName, screen, button)
    PostRerollPanelPresentation(screen, button)
  end
  wait(0.1)
  RemoveInputBlock({ Name = "AttemptPanelReroll" })
  wait(0.95)
  ScreenState.InTransition = false
end
AttemptReroll = function(run, target)
  if run.NumRerolls <= 0 or not target or not target.CanBeRerolled or not target.RerollFunctionName then return end
  run.NumRerolls = run.NumRerolls - 1
  UpdateRerollUI(run.NumRerolls)
  thread(RerollSpendPresentation, 1)
  RandomSynchronize(run.NumRerolls)
  AddInputBlock({ Name = "AttemptReroll" })
  PreRerollPresentation(run,target)
  CallFunctionName(target.RerollFunctionName, run, target)
  PostRerollPresentation(run,target)
  InvalidateCheckpoint()
  RemoveInputBlock({ Name = "AttemptReroll" })
end
AddResource = function(id, amount, source, args)
  GameState.Resources[id] = (GameState.Resources[id] or 0) + amount
  GameState.LifetimeResourcesGained[id] = (GameState.LifetimeResourcesGained[id] or 0) + amount
  CurrentRun.ResourcesGained[id] = (CurrentRun.ResourcesGained[id] or 0) + amount
end
dofile(assert(arg[1])); dofile(assert(arg[2]))
local M = __MacGamingTrainerV1
local function status() return M.dispatch("status", { includeCatalogs = false }) end
local function feature(key, value)
  return M.dispatch("set_feature", { feature = key, value = value, includeCatalogs = false })
end
local function eq(actual, expected, message)
  assert(actual == expected, message .. ": expected=" .. tostring(expected) .. " actual=" .. tostring(actual))
end

-- Protect the existing successful game path before selecting the new mode.
assert(SpendResource("Money", 5, "Shop"))
eq(status().money, 15, "ordinary purchase must spend gold")
AddResource("Money", 10, "Reward")
eq(status().money, 25, "ordinary reward must add gold")

M.dispatch("lock_resource", { resource = "Money", locked = true, includeCatalogs = false })
local enabled = feature("infiniteMoney", true)
assert(enabled.activeFeatures.infiniteMoney, "non-consuming gold must be observed active")
assert(not enabled.moneyLocked, "new mode must release the fixed-value gold lock")
local writes, balance = 0, GameState.Resources.Money
GameState.Resources.Money = nil
setmetatable(GameState.Resources, { __index=function(_, key) if key=="Money" then return balance end end,
  __newindex=function(t,key,value) if key=="Money" then writes=writes+1; balance=value else rawset(t,key,value) end end })
assert(SpendResource("Money", 5, "Shop"), "free consumption must still report a successful purchase")
eq(writes, 0, "purchase must never pre-fund/refund/write the protected balance")
setmetatable(GameState.Resources,nil); GameState.Resources.Money=balance
eq(status().money, 25, "purchase must not reduce gold")
eq(GameState.LifetimeResourcesSpent.Money, 10, "non-consuming purchase retains native lifetime accounting")
eq(CurrentRun.ResourcesSpent.Money, 10, "non-consuming purchase retains native run accounting")
eq(questChecks, 2, "non-consuming purchase retains the native quest check")
eq(spendPresentation, 2, "ordinary native spend presentation retained")
AddResource("Money", 7, "Reward")
eq(status().money, 32, "new income must survive the non-consuming mode")
eq(GameState.LifetimeResourcesGained.Money, 17, "native gain accounting must survive")
-- BankGold transfers principal, not a consumptive purchase; returning it
-- later must not duplicate principal that was never actually deposited.
assert(SpendResource("Money",7,"DionysusBank",{NoLifetimeEffect=true,SkipQuestStatusCheck=true,SkipResourceSpendPresentation=true}))
eq(status().money,25,"bank principal transfer remains native")
AddResource("Money",7,"BankReturn")
eq(status().money,32,"returned principal cannot inflate gold")
local purchaseArgs = { SkipResourceSpendPresentation = true }
assert(SpendResource("Money", 5.6, "BonusPurchase", purchaseArgs))
eq(status().money, 34, "purchase callback gains must not be overwritten by balance restoration")
eq(GameState.LifetimeResourcesSpent.Money, 16, "native rounded spend must be recorded")
assert(spentCallback.resource == "Money" and spentCallback.amount == 5.6
  and spentCallback.source == "BonusPurchase" and spentCallback.args == purchaseArgs,
  "native purchase callback must keep its actual amount, source and args")
assert(SpendResource("Ore", 3, "Craft"))
eq(GameState.Resources.Ore, 5, "gold mode must not affect other resources")
assert(not SpendResource("Money", 100, "Shop"), "native affordability remains applicable")
assert(not SpendResource("Money", 0, "Shop"), "zero spend keeps native result")

-- Explicit Trainer numeric edits remain deliberate absolute edits.
M.dispatch("set_resource", { resource = "Money", amount = 4,
  requestId = "edit-gold", includeCatalogs = false })
eq(status().money, 4, "explicit numeric edit must be able to lower gold")
assert(not feature("infiniteMoney", false).moneyLocked, "disabling Infinite restored the old gold lock")
assert(SpendResource("Money", 2, "Shop"))
eq(status().money, 2, "disabling must restore ordinary spending")

-- InteractLogic's panel/door paths subtract before UpdateRerollUI; the
-- panel then continues in its native yielding coroutine. Gains also publish
-- through UpdateRerollUI (ResourceLogic.AddRerolls).
local shownRerolls
UpdateRerollUI = function(value) shownRerolls = value end
local function addRerolls(amount)
  CurrentRun.NumRerolls = CurrentRun.NumRerolls + amount
  UpdateRerollUI(CurrentRun.NumRerolls)
end
local function nativeReroll(cost)
  return AttemptPanelReroll({}, { Cost = cost, RerollId = "fixture", RerollFunctionName = "FixtureReroll" })
end
local function reroll(cost)
  local before = panelAccept
  local worker = coroutine.create(nativeReroll)
  local ok, result = coroutine.resume(worker, cost)
  assert(ok, result)
  while coroutine.status(worker) ~= "dead" do
    eq(result, "native presentation", "native reroll must retain its yield")
    assert(rawget(CurrentRun,"NumRerolls") == CurrentRun.NumRerolls and getmetatable(CurrentRun) == nil,
      "native counter must stay stored while presentation yields")
    ok, result = coroutine.resume(worker)
    assert(ok, result)
  end
  return panelAccept > before
end
assert(reroll(1))
eq(status().rerolls, 4, "ordinary reroll must consume")
addRerolls(3)
eq(status().rerolls, 7, "ordinary reroll gain must increase the balance")
M.dispatch("lock_rerolls", { locked = true, includeCatalogs = false })
enabled = feature("infiniteRerolls", true)
assert(enabled.activeFeatures.infiniteRerolls, "non-consuming rerolls must be observed active")
assert(not enabled.rerollsLocked, "new mode must release the fixed reroll lock")
assert(reroll(2))
eq(status().rerolls, 7, "reroll must not reduce currency")
eq(rng, 5, "RNG receives native logical post-cost balance, not retained display balance")
eq(CurrentRun.CurrentRoom.SpentRerolls.fixture, 2, "reuse history remains native")
eq(checkpoint, 2, "checkpoint invalidated per accepted reroll")
eq(blocks, 0, "native input block cleanup completed")
addRerolls(5)
eq(status().rerolls, 12, "gained rerolls must remain available")
assert(reroll(3))
eq(status().rerolls, 12, "later spends must preserve the increased balance")
eq(shownRerolls, 12, "native UI must show the retained balance")
-- Native Arcana/pre-run owners can reset this same Run's counter directly.
CurrentRun.NumRerolls = 3
UpdateRerollUI(CurrentRun.NumRerolls)
eq(status().rerolls, 3, "a native reset must replace the old non-consuming balance")
assert(reroll(1))
eq(status().rerolls, 3, "reroll after a native reset must retain the new balance")
assert(not reroll(5), "unaffordable native attempts must remain failures")
CurrentRun.NumRerolls = 2
UpdateRerollUI(2)
eq(status().rerolls, 2, "an early return must not leave a pending spend behind")
local door = coroutine.create(function() return AttemptReroll(CurrentRun, { CanBeRerolled = true, RerollFunctionName = "FixtureReroll", Room = {} }) end)
local ok, value = coroutine.resume(door)
assert(ok and value == "native presentation" and coroutine.status(door) == "suspended")
eq(status().rerolls, 2, "door reroll must retain currency before native presentation yields")
eq(doorAccept, 1, "door input owner called")
eq(rng, 1, "door RNG receives native logical post-cost balance")
eq(rerollPresentations, 1, "door cost presentation called")
eq(rawget(CurrentRun,"NumRerolls"), 2, "native door coroutine cannot hide the counter")
assert(coroutine.resume(door))
local invalidDoor = coroutine.create(function() return AttemptReroll(CurrentRun, { CanBeRerolled = false }) end)
assert(coroutine.resume(invalidDoor))
CurrentRun.NumRerolls = 1
UpdateRerollUI(1)
eq(status().rerolls, 1, "invalid native target must clear its unspent frame")
local foreignRun = { NumRerolls = 9 }
local foreign = coroutine.create(function() return AttemptReroll(foreignRun, { CanBeRerolled = true, RerollFunctionName = "FixtureReroll", Room = {} }) end)
assert(coroutine.resume(foreign))
eq(CurrentRun.NumRerolls, 1, "a foreign native run publication must not mutate the current run")
eq(shownRerolls, 8, "a foreign native run publication must retain its native UI value")
assert(coroutine.resume(foreign))
M.dispatch("set_rerolls", { amount = 1, requestId = "edit-rerolls", includeCatalogs = false })
eq(status().rerolls, 1, "explicit reroll edit must replace the observed balance")
assert(reroll(1))
eq(status().rerolls, 1, "edited balance must become the new non-consuming baseline")
assert(not feature("infiniteRerolls", false).rerollsLocked, "disabling Infinite restored the old reroll lock")
assert(reroll(1))
eq(status().rerolls, 0, "disabling restores native consumption")
feature("infiniteRerolls", true)
CurrentRun = nil; CurrentHubRoom = {}
enabled = status()
assert(enabled.desiredFeatures.infiniteRerolls and not enabled.activeFeatures.infiniteRerolls,
  "missing run must retain desired mode without an active currency owner")
CurrentHubRoom = nil
CurrentRun = { Hero = { ObjectId = 2, Traits = {}, TraitDictionary = {}, Elements = {} },
  CurrentRoom = {}, NumRerolls = 3, ResourcesGained = {}, ResourcesSpent = {} }
eq(status().rerolls, 3, "a replacement run must not inherit the old balance")
assert(reroll(1))
eq(status().rerolls, 3, "non-consuming mode must remount on the new run")
-- ManaLogic: negative deltas normally enter spend/regen powers and reservations.
local manaSpent, regenCalls, reserves, manaUI, fired, notified, readyUI, cooldown = 0,0,0,0,0,0,0,0
local eligibilityChecks = 0
local hero = CurrentRun.Hero
hero.Mana, hero.MaxMana = 18, 60
GetHeroMaxAvailableMana = function() return hero.MaxMana end
HeraManaRestoreEligible = function() return false end
ClearCastRestoreEligible = function() return false end
GetHeroTrait = function() end
local refundAnimations, clearRefunds, keepsakeRefunds = 0, 0, 0
MapState.ClearCastWeapons = { fixture=true }
FrameState = {}; SessionMapState.PendingStageManaRefund = {}
IsEmpty = function(t) return next(t) == nil end
CreateAnimation = function() refundAnimations=refundAnimations+1 end
CheckClearCastManaRefund = function(_,delta) clearRefunds=clearRefunds+1; ManaDelta(-delta) end
CheckOverTimeManaRefund = function(_,delta) keepsakeRefunds=keepsakeRefunds+1; ManaDelta(-delta) end
GetManaCost = function(_,_,args) return args.ManaCostOverride end
EmptyWeaponCharge = function(data,stage,stageData)
  if stage < 1 or stageData.SkipManaSpendOnFire then return end
  ManaDelta(-stageData.ManaCost)
  local refund=SessionMapState.PendingStageManaRefund[data.Name]
  if refund then ManaDelta(refund); SessionMapState.PendingStageManaRefund[data.Name]=nil end
end
local deferSpend, refundEnabled = false, false
FixtureSpendPower = function(_,delta) manaSpent = manaSpent - delta end
FixtureYieldPower = function() coroutine.yield("native Athena-style callback") end
GetHeroTraitValues = function()
  local actions = { {FunctionName="FixtureSpendPower",FunctionArgs={}} }
  if deferSpend then table.insert(actions,{FunctionName="FixtureYieldPower",FunctionArgs={}}) end
  if refundEnabled then
    table.insert(actions,{FunctionName="CheckClearCastManaRefund",FunctionArgs={AnimationName="Fixture"}})
    table.insert(actions,{FunctionName="CheckOverTimeManaRefund",FunctionArgs={}})
  end
  return actions
end
ShallowCopyTable = function(t) local r={}; for k,v in pairs(t or {}) do r[k]=v end; return r end
MergeTables = function(a,b) return a end
ApplyEffect = function() end
ChargeSpell = function() end
CheckOnManaSpendPowers = function(delta,args)
  for _,action in ipairs(GetHeroTraitValues()) do
    CallFunctionName(action.FunctionName,action.FunctionArgs,delta,args)
  end
end
killTaggedThreads = function() end
ManaRegen = function() regenCalls = regenCalls + 1 end
HeroHasTrait = function(name) return name == "ChaosManaFocusCurse" end
ReserveMana = function(amount) reserves = reserves + amount end
ChaosManaDrainPresentation = function() end
UpdateWeaponMana = function() eligibilityChecks=eligibilityChecks+1 end
UpdateManaMeterUI = function() manaUI = manaUI + 1 end
ManaDelta = function(delta, args)
  if delta == 0 then return end
  hero.Mana = math.min(hero.MaxMana, math.max(0, hero.Mana + delta))
  if delta < 0 then thread(CheckOnManaSpendPowers, delta, args); thread(ManaRegen); ReserveMana(-delta) end
  UpdateManaMeterUI()
end
assert(feature("infiniteMana",true).activeFeatures.infiniteMana)
eq(hero.Mana,18,"activation must preserve non-full mana")
refundEnabled=true
ManaDelta(-8,{})
refundEnabled=false
eq(hero.Mana,18,"negative debit prevented without minting same-cost refunds")
eq(clearRefunds,0,"same-cost ClearCast refund not minted")
eq(keepsakeRefunds,0,"same-cost keepsake refund not minted")
eq(refundAnimations,1,"native ClearCast animation preserved")
SessionMapState.PendingStageManaRefund.FixtureWeapon=4
EmptyWeaponCharge({Name="FixtureWeapon"},1,{ManaCost=4})
eq(hero.Mana,18,"staged cost cannot refund an omitted debit")
eq(SessionMapState.PendingStageManaRefund.FixtureWeapon,nil,"accepted staged refund consumed without minting")
-- StaffPowershot grants 20 on a 10 cost; retain only its real extra 10.
SessionMapState.PendingStageManaRefund.FixtureWeapon=20
EmptyWeaponCharge({Name="FixtureWeapon"},1,{ManaCost=10})
eq(hero.Mana,28,"fixed refund excess remains a genuine native reward")
eq(manaSpent,22,"native spend powers receive real negative deltas")
eq(regenCalls,3,"native spend regen restarted")
eq(reserves,22,"native reservation retained")
eq(manaUI,4,"native HUD updated including excess reward")
eq(eligibilityChecks,0,"protected debit must not force redundant weapon eligibility reactions")
ManaDelta(7); eq(hero.Mana,35,"ordinary regeneration kept")
ManaDelta(-5,{ReserveMana=true,IgnoreSpend=true}); eq(hero.Mana,30,"intentional reservation capacity clamp preserved")
-- Athena's actual spend callback can yield before a later refund callback.
-- The already protected action must keep ownership across toggle disable.
local held, ordinaryThread = nil, thread
thread=function(fn,...)
  if fn==M.protectedManaSpendPowers then
    held=coroutine.create(fn)
    local ok,reason=coroutine.resume(held,...); assert(ok and reason=="native Athena-style callback")
  else return ordinaryThread(fn,...) end
end
deferSpend,refundEnabled=true,true
ManaDelta(-4,{}); eq(hero.Mana,30,"held protected spend never debits")
feature("infiniteMana",false)
assert(coroutine.resume(held)); assert(coroutine.status(held)=="dead")
eq(hero.Mana,30,"disabling during callback cannot resurrect a refund")
eq(clearRefunds,0,"protected ClearCast refund still omitted after disable")
eq(keepsakeRefunds,0,"protected keepsake refund still omitted after disable")
deferSpend,refundEnabled=false,false; thread=ordinaryThread
ManaDelta(-5); eq(hero.Mana,25,"native debit restored")
SessionMapState.PendingStageManaRefund.FixtureWeapon=4
EmptyWeaponCharge({Name="FixtureWeapon"},1,{ManaCost=4})
eq(hero.Mana,25,"native refund restored when actual debit paid")
local spell = { Slot="Spell", Name="SpellMeteorTrait", PreEquipWeapons={"WeaponSpellMeteor"} }
hero.Traits = { spell }; CurrentRun.SpellCharge = 15
GetWeaponData = function(_,name) return {Name=name} end
GetManaSpendCost = function() return 50 end
OnSpellFired = function() fired = fired + 1 end
notifyExistingWaiters = function() notified = notified + 1 end
UpdateSpellActiveStatus = function() readyUI = readyUI + 1 end
SpellFire = function(owner, data)
  CurrentRun.SpellCharge = 0; OnSpellFired(); notifyExistingWaiters(data.Name.."Fire")
  UpdateSpellActiveStatus(); cooldown = cooldown + 1
end
assert(feature("hexAlwaysReady",true).activeFeatures.hexAlwaysReady)
eq(CurrentRun.SpellCharge,15,"Hex activation is not a refill")
UpdateTimers(0); eq(CurrentRun.SpellCharge,15,"no timer charge")
CurrentRun.SpellCharge = 50
SpellFire(hero,{Name="WeaponSpellMeteor"}); SpellFire(hero,{Name="WeaponSpellMeteor"})
eq(CurrentRun.SpellCharge,50,"Hex debit prevented")
eq(fired,2,"native successful fire reactions"); eq(notified,2,"native fire waiters")
eq(readyUI,2,"native active state UI"); eq(cooldown,0,"no fake cooldown buff/UI")
-- Intentional native expiry and mixed laser cleanup are unchanged.
SpellMultiuseExpire = function() CurrentRun.SpellCharge=0 end
SpellMultiuseExpire(); eq(CurrentRun.SpellCharge,0,"native timed reset remains")
spell.PreEquipWeapons[1] = "WeaponSpellLaser"; CurrentRun.SpellCharge=50
assert(not status().activeFeatures.hexAlwaysReady and status().dormantFeatures.hexAlwaysReady,
  "unproven laser debit must not be advertised active")
LaserHoldClear=function() CurrentRun.SpellCharge=0 end
LaserHoldClear(); eq(CurrentRun.SpellCharge,0,"mixed cleanup remains native")
-- Potion direct use owns an additional room-limited debit and native heal.
local healed, potionPresented, potionReloaded, clearEffects, beamEnded = 0,0,0,0,0
ClearEffect=function() clearEffects=clearEffects+1 end
GetHeroTrait=function(name) if name=="SpellPotionTrait" then return spell end end
UpdateTraitNumber=function() end
local potionWeapon = {Name="WeaponSpellPotion"}
SpellReloadStarted=function(owner, weapon)
  assert(owner == hero and weapon == potionWeapon, "potion reload lost its Hero or weapon")
  potionReloaded=potionReloaded+1
end
GetTotalHeroTraitValue=function(name) if name=="MoneyMultiplier" then return 1 end return 0 end
HasHeroTraitValue=function() return false end
PotionExCast=function() end; PotionRetaliate=function() end
SpellPotionUsedPresentation=function() potionPresented=potionPresented+1 end
CalculateHealingMultiplier=function() return 1 end
Heal=function(_,args) healed=healed+args.HealAmount end
GushMoney=function() end; EndMoonBeam=function() beamEnded=beamEnded+1 end
SpellPotion=function(owner, data, args)
  if spell.RemainingUses > 0 then spell.RemainingUses=spell.RemainingUses-1; CurrentRun.SpellCharge=0; Heal(owner,{HealAmount=args.Amount}) end
end
MoonBeamSpellFire=function(unit,data,args)
  CurrentRun.SpellCharge=0; OnSpellFired(); thread(EndMoonBeam,data,args)
end
spell.Name="SpellPotionTrait"; spell.PreEquipWeapons[1]="WeaponSpellPotion"; spell.RemainingUses=1
CurrentRun.SpellCharge=50; SessionMapState.SpellHealWindow=0
assert(status().activeFeatures.hexAlwaysReady, "potion owner must become active")
SpellPotion(hero,potionWeapon,{Amount=15})
SpellFire(hero,{Name="WeaponSpellPotion"})
eq(spell.RemainingUses,1,"last potion charge not consumed")
eq(CurrentRun.SpellCharge,50,"potion casting charge not consumed")
eq(healed,15,"native heal invoked once"); eq(potionPresented,1,"native potion presentation")
eq(potionReloaded,1,"native potion remains usable"); eq(clearEffects,1,"native effect cleanup preserved")
spell.RemainingUses=0
SpellPotion(hero,potionWeapon,{Amount=15})
eq(healed,15,"zero uses must not bypass eligibility")
eq(potionReloaded,1,"empty potion started another reload")
eq(spell.RemainingUses,0,"native empty potion remains empty")
spell.Name="SpellMoonBeamTrait"; spell.PreEquipWeapons[1]="WeaponSpellMoonBeam"; spell.RemainingUses=nil
CurrentRun.SpellCharge=50
assert(not status().activeFeatures.hexAlwaysReady and status().dormantFeatures.hexAlwaysReady,
  "mixed Moon Beam cleanup must not be advertised active")
MoonBeamSpellFire(hero,{Name="WeaponSpellMoonBeam"},{})
eq(CurrentRun.SpellCharge,0,"Moon Beam mixed cleanup retains native debit")
eq(beamEnded,1,"native Moon Beam cleanup scheduled")
spell.PreEquipWeapons[1] = "WeaponSpellMeteor"; CurrentRun.SpellCharge=50
feature("hexAlwaysReady",false); SpellFire(hero,{Name="WeaponSpellMeteor"})
eq(CurrentRun.SpellCharge,0,"Hex native debit restored")
hero.Ammo={WeaponLob=1}; UpdateWeaponAmmo=function(name,delta) hero.Ammo[name]=hero.Ammo[name]+delta end
assert(feature("infiniteAmmo",true).activeFeatures.infiniteAmmo)
eq(hero.Ammo.WeaponLob,1,"ammo activation does not refill")
UpdateWeaponAmmo("WeaponLob",-1); eq(hero.Ammo.WeaponLob,1,"ammo debit prevented")
UpdateWeaponAmmo("WeaponLob",1); eq(hero.Ammo.WeaponLob,2,"ordinary ammo gain")
feature("infiniteAmmo",false); UpdateWeaponAmmo("WeaponLob",-1); eq(hero.Ammo.WeaponLob,1,"ammo debit restored")
print("non_consuming_currencies_ok")
'''

with tempfile.TemporaryDirectory(prefix="mgt-non-consuming-") as temporary:
    harness = Path(temporary) / "currencies.lua"
    harness.write_text(HARNESS)
    result = subprocess.run(
        [LUA, str(harness), str(ROOT / "Modules/hades2/runtime/hades.lua"),
         str(RESIDENT_DISPATCH_CONTRACT)],
        text=True, capture_output=True, timeout=30,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "non_consuming_currencies_ok" in result.stdout
print("hades2_non_consuming_currencies_ok")
