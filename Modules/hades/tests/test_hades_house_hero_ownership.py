"""Hero-owned controls follow the playable Hero through death, the House and a new run.

The supported build keeps ``CurrentRun.Hero.IsDead`` true for the whole House
stay (DeathLoop.lua HandleDeath, RoomManager.lua DeathArea load), so the
marker alone cannot decide whether the Hero is playable.
"""

import ast
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tests'))
sys.path.insert(0, str(ROOT / 'Backend'))
from core.resident_source import resident_source  # noqa: E402
from lua_runtime_support import require_lua52  # noqa: E402

# Reuse the native-shaped engine fixture without importing/executing its tests.
module = ast.parse((ROOT / 'Modules/hades/tests/test_hades_runtime.py').read_text())
fixture = next(ast.literal_eval(node.value) for node in module.body
               if isinstance(node, ast.Assign) and any(
                   isinstance(target, ast.Name) and target.id == 'harness' for target in node.targets))
fixture = fixture.split('\nlocal runtime = assert(load(SOURCE))()', 1)[0]

journey = r'''
local trainerFlag = "MacGamingTrainer.Hades"
RoomSetData = { Tartarus = {} }
local nativeMetaSelected = false
function IsMetaUpgradeSelected() return nativeMetaSelected end
function CreateBoonLootButtons()
  local allowed = IsMetaUpgradeSelected("RerollPanelMetaUpgrade")
  return allowed
end
function AssignRoomToExitDoor(door, room) door.Room = room; return door end
function AddMoney(amount, source)
  CurrentRun.Money = (CurrentRun.Money or 0) + amount
  UpdateMoneyUI(CurrentRun.Money)
end
local refills = {}
function RunWeaponMethod(args)
  assert(args.Method == "RefillAmmo")
  refills[#refills + 1] = tostring(args.Id) .. ":" .. args.Weapon
end
function UpdateAmmoUI(args) updates.castAmmo = args and args.Ammo end
function AddIncomingDamageModifier(unit, modifier) table.insert(unit.IncomingDamageModifiers, modifier) end
function AddResource(name, amount)
  GameState.Resources[name] = (GameState.Resources[name] or 0) + amount
  if type(UpdateResourceUI) == "function" then UpdateResourceUI(name, GameState.Resources[name]) end
end
local nextObjectId = 40000
local function baseProperties() return { Speed = 540, ClipSize = 2, ChargeTime = 2, Duration = 0.4 } end
-- RoomManager.lua SetupHeroObject: bind this map's _PlayerUnit, then clear
-- per-room protection. It never clears IsDead.
function SetupHeroObject(run)
  nextObjectId = nextObjectId + 1
  run.Hero.ObjectId = nextObjectId
  run.Hero.InvulnerableFlags = {}
  run.InvulnerableFlags = {}
  run.Hero.properties = baseProperties()
end
-- DeathLoop.lua DeathAreaRoomTransition: publish the House room, then bind
-- the playable unit in the same call.
local function deathAreaRoomTransition(name)
  CurrentDeathAreaRoom = { Name = name }
  SetupHeroObject(CurrentRun)
end

local runtime = assert(load(SOURCE))()
local heroOwned = {
  "invincibility", "fullHealth", "infiniteAmmo", "damageMultiplier", "incomingDamageMultiplier",
  "moveSpeedMultiplier", "attackSpeedMultiplier", "dashBonus",
}
local function assertActive(label, unit, names)
  local state = runtime.status()
  for _, name in ipairs(names) do
    assert(state.activeFeatures[name] == true, label .. ": " .. name .. " is not active")
    assert(state.dormantFeatures[name] == false, label .. ": " .. name .. " is waiting")
  end
  assert(unit.InvulnerableFlags[trainerFlag] == true, label .. ": invincibility not mounted")
  near(unit.properties.Speed, 540 * 1.5)
  near(unit.properties.ChargeTime, 1)
  assert(unit.properties.ClipSize == 4, label .. ": dash bonus not mounted")
  return state
end
local function assertWaiting(label)
  local state = runtime.status()
  for _, name in ipairs(heroOwned) do
    assert(state.activeFeatures[name] == false, label .. ": " .. name .. " reported active")
    assert(state.dormantFeatures[name] == true, label .. ": " .. name .. " is not waiting")
  end
  return state
end
local function castRefills(unit)
  refills = {}
  UpdateAmmoUI({ Ammo = 0 })
  return #refills == 1 and refills[1] == tostring(unit.ObjectId) .. ":RangedWeapon"
end
local function hasTrait(unit, name)
  for _, trait in pairs(unit.Traits or {}) do
    if trait.Name == name then return true, trait end
  end
  return false
end

-- In a run: every Hero-owned control is mounted and observed.
local unit = CurrentRun.Hero
unit.Weapons.RangedWeapon = true
unit.IncomingDamageModifiers = {}
CurrentRun.CurrentRoom = { Name = "A_Combat01" }
SetupHeroObject(CurrentRun)
runtime.configure({
  invincibility = true, fullHealth = true, infiniteAmmo = true, damageMultiplier = 2,
  incomingDamageMultiplier = 0.5, moveSpeedMultiplier = 1.5, attackSpeedMultiplier = 2, dashBonus = 2,
  resourceMultiplierEnabled = true,
  moneyNoDecrease = true, rerollsNoDecrease = true, forceRerolls = true,
  boonRarityEnabled = true, moneyMultiplierEnabled = true,
})
local runState = assertActive("run", unit, heroOwned)
assert(runState.scene == "run" and castRefills(unit), "run Cast was not refilled")
local runOnly = {
  "moneyNoDecrease", "rerollsNoDecrease", "forceRerolls",
  "boonRarityEnabled", "moneyMultiplierEnabled",
}
for _, name in ipairs(runOnly) do
  assert(runState.activeFeatures[name] == true and runState.dormantFeatures[name] == false,
    "run-only feature was not active in a run room: " .. name)
end
-- Partial native hook installation still has a real forced-reroll path.
local assignRoomHook = runtime.hooks.AssignRoomToExitDoor
runtime.hooks.AssignRoomToExitDoor = nil
assert(runtime.status().activeFeatures.forceRerolls == true,
  "force rerolls was reported dormant while the native menu permission hook remained available")
runtime.hooks.AssignRoomToExitDoor = assignRoomHook
local metaSelectionHook = runtime.hooks.IsMetaUpgradeSelected
runtime.hooks.IsMetaUpgradeSelected = nil
assert(runtime.status().activeFeatures.forceRerolls == true,
  "force rerolls was reported dormant while the native door assignment hook remained available")
runtime.hooks.IsMetaUpgradeSelected = metaSelectionHook
assert(CreateBoonLootButtons() == true, "force rerolls did not reach the native run menu owner")

-- The same Legendary/Duo candidates must be forced in a run and dormant in a hub.
GetEligibleUpgrades = function()
  return {
    { ItemName = "LegendaryTrait", Type = "Trait" },
    { ItemName = "DuoTrait", Type = "Trait" },
  }
end
runtime.set_boon_rarity("Heroic", true, true)
local runForcedBoon = {
  Name = "ZeusUpgrade",
  RarityChances = { Common = 0, Rare = 0, Epic = 0, Heroic = 0, Legendary = 0 },
  allowed = { Rare = true, Epic = true },
  seedOptions = {
    { ItemName = "ZeusTrait", Rarity = "Heroic" },
    { ItemName = "AthenaTrait", Rarity = "Heroic" },
    { ItemName = "PoseidonTrait", Rarity = "Heroic" },
  },
}
SetTraitsOnLoot(runForcedBoon)
assert(runForcedBoon.UpgradeOptions[1].ItemName == "ZeusTrait"
    and runForcedBoon.UpgradeOptions[2].ItemName == "DuoTrait"
    and runForcedBoon.UpgradeOptions[3].ItemName == "LegendaryTrait",
  "Legendary/Duo sub-options did not produce their native run-room offer")
CurrentRun.Money = 100
AddMoney(10, "RoomReward")
assert(CurrentRun.Money == 120, "money multiplier did not affect a run reward")
CurrentRun.Money = 100
SpendMoney(10)
assert(CurrentRun.Money == 100, "money no-decrease did not preserve a run purchase")
CurrentRun.NumRerolls = 3
AttemptBoonLootReroll()
assert(CurrentRun.NumRerolls == 3, "rerolls no-decrease did not preserve a run reroll")
local _, _, runRarity = SetTraitsOnLoot({
  Name = "ZeusUpgrade",
  RarityChances = { Common = 1, Rare = 0, Epic = 0, Heroic = 0, Legendary = 0 },
  allowed = { Rare = true, Epic = true },
}, {})
assert(runRarity == "Heroic", "boon rarity hook did not affect a run offer")

-- DeathLoop.lua HandleDeath, still on the run map: the dying Hero is not a
-- playable owner, even while a House room is already published.
unit.HandlingDeath = true
unit.IsDead = true
assert(assertWaiting("dying").scene == "loading")
assert(not castRefills(unit) and #refills == 0, "a dying Hero's Cast was refilled")
Damage(unit, { DamageAmount = 1000 })
assert(unit.Health == 0, "Full Health held a dying Hero above zero")
CurrentDeathAreaRoom = { Name = "DeathArea" }
assertWaiting("dying with a House room")
CurrentDeathAreaRoom = nil
unit.HandlingDeath = false
unit.Health = unit.MaxHealth
assert(assertWaiting("dead before the House loads").scene == "loading")

-- The House: the same run Hero is re-attached and keeps IsDead.
deathAreaRoomTransition("DeathArea")
assert(unit.IsDead == true and CurrentRun.Hero == unit)
local houseState = assertActive("house", unit, heroOwned)
assert(houseState.scene == "house" and houseState.status == "ready")
assert(houseState.world == nil and houseState.roomName == "DeathArea",
  "the House exposed the ended run's room as its current room")
assert(houseState.heroId ~= runState.heroId, "House kept the run's Hero object identity")
for _, name in ipairs(runOnly) do
  assert(houseState.activeFeatures[name] == false and houseState.dormantFeatures[name] == true,
    "run-only feature was reported active in the House: " .. name)
end
assert(CreateBoonLootButtons() == false, "force rerolls leaked into the House native menu")
CurrentRun.Money = 100
AddMoney(10, "RoomReward")
assert(CurrentRun.Money == 110, "money multiplier leaked into the House")
CurrentRun.Money = 100
SpendMoney(10)
assert(CurrentRun.Money == 90, "money no-decrease leaked into the House")
nativeMetaSelected = true
CurrentRun.NumRerolls = 3
AttemptBoonLootReroll()
assert(CurrentRun.NumRerolls == 2, "House native rerolls were changed by the Trainer no-decrease hook")
nativeMetaSelected = false
local _, _, houseRarity = SetTraitsOnLoot({
  Name = "ZeusUpgrade",
  RarityChances = { Common = 1, Rare = 0, Epic = 0, Heroic = 0, Legendary = 0 },
  allowed = { Rare = true, Epic = true },
}, {})
assert(houseRarity == "Common", "boon rarity hook leaked into the House")

-- The same forced-boon candidates stay dormant in the House.
local houseForcedBoon = {
  Name = "ZeusUpgrade",
  RarityChances = { Common = 0, Rare = 0, Epic = 0, Heroic = 0, Legendary = 0 },
  allowed = { Rare = true, Epic = true },
  seedOptions = {
    { ItemName = "ZeusTrait", Rarity = "Heroic" },
    { ItemName = "AthenaTrait", Rarity = "Heroic" },
    { ItemName = "PoseidonTrait", Rarity = "Heroic" },
  },
}
SetTraitsOnLoot(houseForcedBoon)
assert(houseForcedBoon.UpgradeOptions[1].ItemName == "ZeusTrait"
    and houseForcedBoon.UpgradeOptions[2].ItemName == "AthenaTrait"
    and houseForcedBoon.UpgradeOptions[3].ItemName == "PoseidonTrait",
  "forced Legendary/Duo sub-options leaked into a House reward")
assertActive("house", unit, { "resourceMultiplierEnabled" })
local gems = GameState.Resources.Gems
AddResource("Gems", 3, "NativeReward")
assert(GameState.Resources.Gems == gems + 6, "House resource gain was not multiplied")
assert(castRefills(unit), "House Cast was not refilled")

-- Hero- and run-owned one-shots remain available while their native owners
-- exist. Their values/ordinary traits are replaced by StartNewRun.
runtime.set_value("health", 37)
runtime.set_value("money", 77)
runtime.set_value("rerolls", 4)
assert(unit.Health == 37 and CurrentRun.Money == 77 and CurrentRun.NumRerolls == 4,
  "House one-shot edits were blocked despite live native owners")
runtime.set_resource("Gems", 40)
runtime.lock_resource("Gems", true)
runtime.gain_resource({ resource = "Gems", amount = 5 })
local permanentGems = GameState.Resources.Gems
assert(permanentGems == 45 and runtime.status().resourceLocks.Gems == 45,
  "an explicit permanent-resource grant must advance its active lock")
AddResource("Gems", 10, "NativeReward")
assert(GameState.Resources.Gems == 45, "native resource gains must remain blocked by the advanced lock")
runtime.set_feature("moneyNoDecrease", false)
runtime.lock_resource("Money", true)
runtime.gain_resource({ resource = "Money", amount = 5 })
assert(CurrentRun.Money == 82 and runtime.status().moneyLock == 82,
  "an explicit House money grant must advance its active lock")
AddMoney(10, "NativeReward")
assert(CurrentRun.Money == 82, "native money gains must remain blocked by the advanced lock")
runtime.lock_resource("Money", false)
runtime.lock_resource("Gems", false)
runtime.set_feature("moneyNoDecrease", true)

runtime.add_trait("ChaosTrait", "Rare", 1)
runtime.add_trait("KeepsakeTrait", "Rare", 1)
runtime.add_trait("FuryAssistTrait", "Legendary", 1)
assert(hasTrait(unit, "ChaosTrait"), "ordinary run traits remain editable in the House")
assert(GameState.LastAwardTrait == "KeepsakeTrait"
  and GameState.KeepsakeChambers.KeepsakeTrait == 25,
  "Keepsake acquisition must update the native selection and chamber-progress owners")
assert(GameState.LastAssistTrait == "FuryAssistTrait"
  and GameState.AssistUnlocks.FuryAssistTrait == 4,
  "Companion acquisition must update the native selection and unlock owners")
assert(unit.Weapons.FuryAssistWeapon == true and #unit.AssistWeapons == 1,
  "Companion acquisition must use the native referenced-weapon and assist owners")

local chaosID
for _, trait in ipairs(runtime.status().traits) do
  if trait.name == "ChaosTrait" then chaosID = trait.instanceId end
end
assert(chaosID ~= nil, "House trait observation omitted the ordinary trait")
_threads = {}
local pendingTrait = runtime.submit_trait_command(
  "house-room-change", "remove_trait", { [1] = chaosID, n = 1 })
assert(pendingTrait.state == "pending", "House trait commands should queue with a live Hero owner")
CurrentDeathAreaRoom.Name = "DeathAreaBedroom"
coroutine.resume(_threads[1].thread)
local staleTrait = runtime.trait_command_result("house-room-change")
assert(staleTrait.state == "error" and staleTrait.error == "hades.error.staleTarget",
  "a deferred trait command must reject an in-place House room change")
assert(hasTrait(unit, "ChaosTrait"), "a stale House trait command mutated the Hero")
CurrentDeathAreaRoom.Name = "DeathArea"

-- The Courtyard: a new map binds a new unit; combat controls follow it.
unit.Health = 30
deathAreaRoomTransition("RoomPreRun")
assert(unit.Health == unit.MaxHealth, "Full Health was not reapplied in the Courtyard")
local courtyardState = assertActive("courtyard", unit, heroOwned)
assert(courtyardState.scene == "courtyard" and courtyardState.heroId ~= houseState.heroId)
assert(courtyardState.world == nil and courtyardState.roomName == "RoomPreRun",
  "the Courtyard exposed the ended run's room as current")
for _, name in ipairs(runOnly) do
  assert(courtyardState.activeFeatures[name] == false and courtyardState.dormantFeatures[name] == true,
    "run-only feature was reported active in the Courtyard: " .. name)
end
assert(castRefills(unit), "Courtyard Cast was not refilled")
Damage(unit, { DamageAmount = 40 })
assert(unit.Health == unit.MaxHealth, "Full Health let Courtyard damage through")
runtime.set_feature("fullHealth", false)
unit.Health = 60
runtime.lock_vital("health", true)
unit.Health = 90
deathAreaRoomTransition("DeathArea")
assert(unit.Health == 60, "the Health lock was not reapplied in the House")
runtime.lock_vital("health", false)
runtime.set_feature("fullHealth", true)
local houseSpeed = unit.properties.Speed
unit.Health = 40
assert(unit.Health == 40 and CurrentRun.Money == 82 and CurrentRun.NumRerolls == 4
    and hasTrait(unit, "ChaosTrait"),
  "House-owned one-shot values were not still present immediately before StartNewRun")

-- DeathLoop.lua StartOver clears the House room before RunManager.lua
-- StartNewRun; CreateNewHero leaves ObjectId unset until the first room.
local houseHero = unit
CurrentDeathAreaRoom = nil
CurrentRun = {
  Hero = { Traits = {}, Weapons = { SwordWeapon = true, RangedWeapon = true }, Health = 50, MaxHealth = 50,
    InvulnerableFlags = {}, OutgoingDamageModifiers = {}, IncomingDamageModifiers = {},
    SuperMeter = 0, SuperMeterLimit = 100, properties = baseProperties() },
  Money = 0, NumRerolls = 0, InvulnerableFlags = {},
}
local between = assertWaiting("between House and run")
assert(between.heroReady == false and between.status == "waiting" and between.scene == "loading")
assert(not castRefills(houseHero) and #refills == 0, "the House Hero was refilled after StartOver")
CurrentRun.CurrentRoom = { Name = "RoomOpening" }
SetupHeroObject(CurrentRun)
local newHero = CurrentRun.Hero
assert(newHero.IsDead == nil)
local newState = assertActive("new run", newHero, heroOwned)
assert(newState.scene == "run" and newState.heroId ~= courtyardState.heroId)
assert(castRefills(newHero), "the new run's Cast was not refilled")
assert(houseHero.properties.Speed == houseSpeed, "the new run's mount changed the House Hero")
assert(CurrentRun.Money == 0 and CurrentRun.NumRerolls == 0,
  "run-owned balances must reset with StartNewRun")
assert(newHero.Health == 50 and not hasTrait(newHero, "ChaosTrait"),
  "Hero health and ordinary run traits must not transfer into the new run")
assert(GameState.Resources.Gems == permanentGems,
  "permanent resource edits must survive StartNewRun")
assert(GameState.LastAwardTrait == "KeepsakeTrait" and GameState.LastAssistTrait == "FuryAssistTrait",
  "native Keepsake and Companion selections must survive StartNewRun")
EquipKeepsake(newHero)
EquipReferencedWeapons(TraitData.FuryAssistTrait)
EquipAssist(newHero)
local equippedKeepsake, keepsakeTrait = hasTrait(newHero, "KeepsakeTrait")
local equippedCompanion, companionTrait = hasTrait(newHero, "FuryAssistTrait")
assert(equippedKeepsake and keepsakeTrait.Rarity == "Rare",
  "native EquipKeepsake must re-equip the persistent selection at its stored rank")
assert(equippedCompanion and companionTrait.Rarity == "Legendary",
  "native EquipAssist must re-equip the persistent selection at its stored rank")
AddAssistWeapons(newHero, companionTrait)
assert(newHero.Weapons.FuryAssistWeapon == true and #newHero.AssistWeapons == 1,
  "the native Companion equipment path must restore its referenced weapon")

print("hades_house_hero_ownership_ok")
'''

source = resident_source((ROOT / 'Modules/hades/backend/runtime.lua').read_text())
result = subprocess.run([require_lua52('Hades House Hero ownership'), '-'],
                        input='local SOURCE=' + json.dumps(source) + '\n' + fixture + journey,
                        capture_output=True, text=True)
assert result.returncode == 0, result.stdout + '\n' + result.stderr
assert result.stdout.strip().endswith('hades_house_hero_ownership_ok'), result.stdout
print(result.stdout.strip())
