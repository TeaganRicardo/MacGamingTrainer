
import subprocess
import tempfile
import textwrap
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
RUNTIME = ROOT / "Modules/hades2/backend/runtime/hades.lua"
LUA = require_lua52("Chaos exact-acquisition runtime behavior tests")

HARNESS = r'''
local runtimePath = assert(arg[1], "runtime path required")
local contractPath = assert(arg[2], "dispatch contract path required")

SessionState = {}
SessionMapState = {}
GameState = { Resources = {}, LifetimeResourcesGained = {}, RunHistory = {}, TraitsTaken = {} }
ResourceData = {}
ResourceDisplayOrderData = {}
TraitElementData = {}
EnemyData = {}
PresetEventArgs = {}
ScreenData = {}
MapState = { RoomRequiredObjects = {} }
LootObjects = {}
ConsumableData = {}
RewardStoreData = {}
UpdateTimers = function() end
CodexOrdering = { OlympianGods = {}, Order = {} }

CurrentRun = {
  Hero = {
    ObjectId = 1, Health = 100, MaxHealth = 100, Mana = 50, MaxMana = 50,
    HealthBuffer = 0, Elements = {}, Traits = {}, TraitDictionary = {},
    BoonData = { GameStateRequirements = {}, ReplaceChance = 0 },
  },
  CurrentRoom = {},
  NumRerolls = 0, SpellCharge = 0, PickedTraits = {}, BannedTraits = {},
}

TraitRarityData = {
  RarityValues = { Common = 1, Rare = 2, Epic = 3, Heroic = 4, Legendary = 5, Duo = 5, Perfect = 6 },
}

TraitData = {
  -- A blessing with fewer native rarities that does not stack.
  ChaosFixedBlessing = {
    Name = "ChaosFixedBlessing",
    BlockStacking = true,
    RarityLevels = { Common = {}, Rare = {} },
  },
  ChaosWeaponBlessing = {
    Name = "ChaosWeaponBlessing",
    RarityLevels = { Common = {}, Rare = {}, Epic = {}, Heroic = {} },
  },
  ChaosHealthBlessing = {
    Name = "ChaosHealthBlessing",
    RarityLevels = { Common = {}, Rare = {}, Epic = {}, Heroic = {} },
  },
  ChaosNoMoneyCurse = { Name = "ChaosNoMoneyCurse", RemainingUses = 3 },
  ChaosDamageCurse = { Name = "ChaosDamageCurse", RemainingUses = 4 },
}

LootData = {
  TrialUpgrade = {
    Name = "TrialUpgrade",
    TransformingTraits = true,
    PermanentTraits = { "ChaosFixedBlessing", "ChaosWeaponBlessing", "ChaosHealthBlessing" },
    TemporaryTraits = { "ChaosNoMoneyCurse", "ChaosDamageCurse" },
  },
}
UnitSetData = {}

local calls = { setTraits = 0, add = 0 }
local nextId = 100
local ineligibleTrait = nil
local failAddAfterMutation = false

local function clone(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = clone(item) end
  return result
end
DeepCopyTable = clone
ShallowCopyTable = clone

IsTraitEligible = function(_) return true end
GetEligibleTransformingTrait = function(names)
  local result = {}
  for _, name in ipairs(names or {}) do
    if name ~= ineligibleTrait then result[#result + 1] = name end
  end
  return result
end
HeroHasTrait = function(name)
  for _, trait in ipairs(CurrentRun.Hero.Traits) do
    if trait.Name == name then return true end
  end
  return false
end
IsGodTrait = function() return false end
GetAllUpgradeableGodTraits = function() return {} end
GetEligibleUpgrades = function() return {} end
-- Native draw of an unselected side of the pair.
GetRandomValue = function(values) return values[1] end

-- The native offer roll. Exact Chaos acquisition must never reach it.
SetTraitsOnLoot = function(loot)
  calls.setTraits = calls.setTraits + 1
  local blessing = assert(loot.PermanentTraits and loot.PermanentTraits[1], "missing blessing pool")
  local curse = assert(loot.TemporaryTraits and loot.TemporaryTraits[1], "missing curse pool")
  loot.UpgradeOptions = {
    {
      ItemName = blessing,
      SecondaryItemName = curse,
      Type = "TransformingTrait",
      Rarity = "Rare",
    },
  }
  return loot.UpgradeOptions
end

GetProcessedTraitData = function(args)
  local base = assert(TraitData[args.TraitName], "unknown processed trait")
  local value = clone(base)
  value.Name = args.TraitName
  value.Rarity = args.Rarity or "Common"
  value.StackNum = args.StackNum
  return value
end

GetExtractData = function() return {} end
SetTraitTextData = function() end

AddTraitToHero = function(args)
  calls.add = calls.add + 1
  local value = args.TraitData and clone(args.TraitData)
    or GetProcessedTraitData({ TraitName = args.TraitName, Rarity = "Common" })
  nextId = nextId + 1
  value.Id = value.Id or nextId
  value.FromLootObserved = args.FromLoot == true
  GameState.TraitsTaken[value.Name] = true
  CurrentRun.Hero.Traits[#CurrentRun.Hero.Traits + 1] = value
  if failAddAfterMutation then
    failAddAfterMutation = false
    error("synthetic Chaos pair post-mutation acknowledgement failure")
  end
  return value
end

dofile(runtimePath)
local M = assert(__MacGamingTrainerV1, "resident runtime did not initialize")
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
local function findReward(id)
  local state = M.dispatch("status", { includeCatalogs = true })
  for _, row in ipairs(state.rewards or {}) do
    if row.id == id then return row end
  end
  fail("missing reward " .. tostring(id))
end
local function resetTraits()
  CurrentRun.Hero.Traits = {}
  CurrentRun.Hero.TraitDictionary = {}
end

local function list(values) return table.concat(values or {}, ",") end
local function expectError(needle, fn)
  local ok, message = pcall(fn)
  check(not ok, "expected error containing " .. needle)
  check(string.find(tostring(message), needle, 1, true),
    "wrong error: expected '" .. needle .. "' got '" .. tostring(message) .. "'")
end

if arg[3] == "pair-run-after-add" or arg[3] == "pair-session-map-after-add" or arg[3] == "pair-hero-after-processing" then
  local originalHero, processCalls = CurrentRun.Hero, 0
  local postAdd = arg[3] ~= "pair-hero-after-processing"
  if postAdd then
    local originalAdd = AddTraitToHero
    AddTraitToHero = function(args)
      local value = originalAdd(args)
      if arg[3] == "pair-session-map-after-add" then
        SessionMapState = {}
      else
        local replacement = {}
        for key, item in pairs(CurrentRun) do replacement[key] = item end
        replacement.PickedTraits = {}
        CurrentRun = replacement
      end
      return value
    end
  else
    local originalProcess = GetProcessedTraitData
    GetProcessedTraitData = function(args)
      processCalls = processCalls + 1
      local value = originalProcess(args)
      local replacement = {}
      for key, item in pairs(CurrentRun.Hero) do replacement[key] = item end
      replacement.Traits, replacement.TraitDictionary = {}, {}
      CurrentRun.Hero = replacement
      return value
    end
  end
  local params = { blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Rare",
    requestId = arg[3], includeCatalogs = false }
  expectError("MGT_OUTCOME_UNKNOWN", function() M.dispatch("acquire_chaos_pair", params) end)
  eq(calls.add, postAdd and 1 or 0, "Chaos grant continued after owner replacement")
  eq(processCalls, arg[3] == "pair-hero-after-processing" and 1 or 0, "Chaos processing continued after owner replacement")
  eq(CurrentRun.PickedTraits.ChaosDamageCurse, nil, "Chaos bookkeeping adopted replacement owner")
  eq(SessionMapState.LastUpgradeChoice, nil, "Chaos choice publication continued after owner replacement")
  if arg[3] == "pair-hero-after-processing" then
    check(CurrentRun.Hero ~= originalHero and #CurrentRun.Hero.Traits == 0, "replacement Hero acquired Chaos trait")
  end
  check(M.terminalActionUnknown and M.lastActionReceipt.outcome == "outcome_unknown", "Chaos trust remained open")
  local addCount = calls.add
  expectError("do not retry", function() M.dispatch("acquire_chaos_pair", params) end)
  eq(calls.add, addCount, "Chaos replayed after owner replacement")
  local health = CurrentRun.Hero.Health
  expectError("do not retry", function()
    M.dispatch("set_vital", { vital = "health", field = "current", value = health - 1 })
  end)
  eq(CurrentRun.Hero.Health, health, "Chaos uncertainty allowed a later mutation")
  print("hades2_chaos_exact_acquisition_runtime_ok")
  return
end

if arg[3] == "pair-owner" then
  local originalState, originalAdd = GameState, AddTraitToHero
  AddTraitToHero = function(args)
    local value = originalAdd(args)
    local replacement = {}
    for key, item in pairs(GameState) do replacement[key] = item end
    replacement.TraitsTaken = {}
    GameState = replacement
    return value
  end
  local params = {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Rare",
    requestId = "chaos-pair-owner-replaced", includeCatalogs = false,
  }
  expectError("owner changed", function() M.dispatch("acquire_chaos_pair", params) end)
  eq(calls.add, 1, "native Chaos pair did not mount exactly once")
  check(originalState.TraitsTaken.ChaosDamageCurse and not GameState.TraitsTaken.ChaosDamageCurse,
    "Chaos bookkeeping did not stay on the original persistent owner")
  eq(CurrentRun.Hero.Traits[1].OnExpire.TraitData.Name, "ChaosHealthBlessing", "Chaos blessing was lost")
  check(M.terminalActionUnknown, "Chaos owner replacement left mutation trust open")
  eq(M.lastActionReceipt.outcome, "outcome_unknown", "Chaos owner replacement reported success")
  expectError("do not retry", function() M.dispatch("acquire_chaos_pair", params) end)
  eq(calls.add, 1, "Chaos pair replayed after owner replacement")
  local health = CurrentRun.Hero.Health
  expectError("do not retry", function()
    M.dispatch("set_vital", { vital = "health", field = "current", value = health - 1 })
  end)
  eq(CurrentRun.Hero.Health, health, "Chaos owner replacement allowed an unrelated mutation")
  print("hades2_chaos_exact_acquisition_runtime_ok")
  return
end

-- The target-build TrialUpgrade pools are projected as recognizable exact
-- targets, but acquisitionMode remains backend-only routing metadata. A
-- blessing states its own native rarities/stacking; a curse row is paired
-- with a blessing drawn at operation time, so it states what the pool accepts.
local blessingRow = findReward("chaos:blessing:ChaosHealthBlessing")
eq(blessingRow.group, "exact", "Chaos blessing group")
eq(blessingRow.trait, "ChaosHealthBlessing", "Chaos blessing target")
eq(blessingRow.sourceId, "Chaos", "Chaos blessing source")
eq(blessingRow.acquisitionMode, "chaosBlessing", "Chaos blessing route")
eq(list(blessingRow.rarities), "Common,Rare,Epic,Heroic", "Chaos blessing rarities")
eq(blessingRow.supportsLevel, true, "Chaos blessing stacks")

local fixedRow = findReward("chaos:blessing:ChaosFixedBlessing")
eq(list(fixedRow.rarities), "Common,Rare", "Chaos blessing keeps its own native rarities")
eq(fixedRow.supportsLevel, false, "non-stacking Chaos blessing offered a level")

local curseRow = findReward("chaos:curse:ChaosDamageCurse")
eq(curseRow.group, "exact", "Chaos curse group")
eq(curseRow.trait, "ChaosDamageCurse", "Chaos curse target")
eq(curseRow.acquisitionMode, "chaosCurse", "Chaos curse route")
eq(list(curseRow.rarities), "Common,Rare,Epic,Heroic", "Chaos curse takes the blessing pool rarities")
eq(curseRow.supportsLevel, true, "Chaos curse pool level support")

-- The Boon Rarity panel governs natural offers only; it must not reach any
-- exact Chaos acquisition below.
M.dispatch("set_boon_rarity", { target = "Heroic", forceLegendary = true, forceDuo = true, includeCatalogs = false })
M.dispatch("set_feature", { feature = "boonRarityEnabled", value = true, includeCatalogs = false })
check(M.boonRarityEnabled, "Boon Rarity panel did not engage")
local beforeRoll = calls.setTraits

-- Selecting an exact blessing still acquires through one native-shaped
-- TransformingTrait pair. The selected blessing is queued on the curse rather
-- than directly mounted. The pair takes the requested rarity; the level is
-- the blessing's.
resetTraits()
local beforeAdd = calls.add
M.dispatch("spawn_reward", {
  reward = blessingRow.id,
  rarity = "Epic",
  level = 2,
  requestId = "chaos-exact-blessing",
  includeCatalogs = false,
})
eq(calls.add, beforeAdd + 1, "Chaos blessing acquisition added wrong number of runtime traits")
eq(#CurrentRun.Hero.Traits, 1, "Chaos exact acquisition mounted more than the curse")
local mounted = CurrentRun.Hero.Traits[1]
eq(mounted.Name, "ChaosNoMoneyCurse", "Chaos blessing target bypassed paired curse")
check(type(mounted.OnExpire) == "table" and type(mounted.OnExpire.TraitData) == "table",
  "Chaos curse lost queued blessing")
eq(mounted.OnExpire.TraitData.Name, "ChaosHealthBlessing", "wrong queued exact blessing")
eq(mounted.Rarity, "Epic", "Chaos curse did not take the requested rarity")
eq(mounted.OnExpire.TraitData.Rarity, "Epic", "queued Chaos blessing did not take the requested rarity")
eq(mounted.OnExpire.TraitData.StackNum, 2, "queued Chaos blessing did not take the requested level")
eq(mounted.StackNum, nil, "Chaos curse took the blessing's level")
check(mounted.FromLootObserved, "Chaos pair did not preserve FromLoot acquisition")

-- Selecting an exact curse mirrors the same native pair shape with an eligible
-- blessing counterpart that accepts the requested rarity and level; the
-- requested curse itself is the mounted phase.
resetTraits()
M.dispatch("spawn_reward", {
  reward = curseRow.id,
  rarity = "Heroic",
  level = 2,
  requestId = "chaos-exact-curse",
  includeCatalogs = false,
})
mounted = CurrentRun.Hero.Traits[1]
eq(mounted.Name, "ChaosDamageCurse", "wrong exact Chaos curse mounted")
check(type(mounted.OnExpire) == "table" and type(mounted.OnExpire.TraitData) == "table",
  "exact Chaos curse has no queued blessing")
eq(mounted.OnExpire.TraitData.Name, "ChaosWeaponBlessing",
  "Chaos curse counterpart ignored the requested rarity and level")
eq(mounted.OnExpire.TraitData.Rarity, "Heroic", "Chaos curse counterpart rarity")

-- #347: the primary product route carries both identities in one one-shot
-- request. Runtime must mount exactly the selected curse and queue exactly the
-- selected blessing, with the same native-shaped metadata as TrialUpgrade.
resetTraits()
local beforePairAdd = calls.add
local pair = M.dispatch("acquire_chaos_pair", {
  blessing = "ChaosHealthBlessing",
  curse = "ChaosDamageCurse",
  rarity = "Rare",
  level = 3,
  encounters = 5,
  requestId = "chaos-pair-exact",
  includeCatalogs = false,
})
eq(calls.add, beforePairAdd + 1, "Chaos pair added wrong number of runtime traits")
eq(#CurrentRun.Hero.Traits, 1, "Chaos pair mounted more than one phase")
mounted = CurrentRun.Hero.Traits[1]
eq(mounted.Name, "ChaosDamageCurse", "Chaos pair mounted the wrong curse")
eq(mounted.OnExpire.TraitData.Name, "ChaosHealthBlessing", "Chaos pair queued the wrong blessing")
eq(mounted.TraitTitle, "ChaosCombo_ChaosDamageCurse_ChaosHealthBlessing", "Chaos pair title drifted")
eq(mounted.Rarity, "Rare", "Chaos pair curse rarity")
eq(mounted.RemainingUses, 5, "Chaos pair did not apply requested encounter count")
eq(mounted.OnExpire.TraitData.Rarity, "Rare", "Chaos pair blessing rarity")
eq(mounted.OnExpire.TraitData.StackNum, 3, "Chaos pair blessing level")
check(mounted.FromLootObserved, "Chaos pair did not preserve FromLoot")
eq(pair.actionOutcome, "completed", "Chaos pair did not complete")

local duplicate = M.dispatch("acquire_chaos_pair", {
  blessing = "ChaosHealthBlessing",
  curse = "ChaosDamageCurse",
  rarity = "Rare",
  level = 3,
  encounters = 5,
  requestId = "chaos-pair-exact",
  includeCatalogs = false,
})
check(duplicate.duplicate == true, "Chaos pair duplicate request was not deduplicated")
eq(calls.add, beforePairAdd + 1, "Chaos pair duplicate request mutated twice")
expectError("requestId reused for a different action", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Epic", level = 3,
    requestId = "chaos-pair-exact", includeCatalogs = false,
  })
end)
expectError("requestId reused for a different action", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Rare", level = 1,
    requestId = "chaos-pair-exact", includeCatalogs = false,
  })
end)
expectError("requestId reused for a different action", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Rare", level = 3, encounters = 4,
    requestId = "chaos-pair-exact", includeCatalogs = false,
  })
end)
expectError("Chaos encounter count must be a whole number", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Rare", encounters = 0,
    requestId = "chaos-pair-encounters-zero", includeCatalogs = false,
  })
end)
eq(calls.add, beforePairAdd + 1, "Chaos pair reused request id mutated")

-- The frontend omits duration, so the selected curse keeps its native count.
resetTraits()
M.dispatch("acquire_chaos_pair", {
  blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Rare",
  requestId = "chaos-pair-native-duration", includeCatalogs = false,
})
eq(CurrentRun.Hero.Traits[1].RemainingUses, 4, "Chaos pair overrode native duration")

-- A pair outside its blessing's options is refused before any mutation.
resetTraits()
local beforeRefused = calls.add
expectError("does not support the requested rarity", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse", rarity = "Legendary",
    requestId = "chaos-pair-rarity-refused", includeCatalogs = false,
  })
end)
expectError("does not support the requested rarity", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosHealthBlessing", curse = "ChaosDamageCurse",
    requestId = "chaos-pair-rarity-missing", includeCatalogs = false,
  })
end)
expectError("does not support the requested level", function()
  M.dispatch("acquire_chaos_pair", {
    blessing = "ChaosFixedBlessing", curse = "ChaosDamageCurse", rarity = "Common", level = 2,
    requestId = "chaos-pair-level-refused", includeCatalogs = false,
  })
end)
eq(calls.add, beforeRefused, "refused Chaos pair mutated")
eq(calls.setTraits, beforeRoll, "exact Chaos acquisition consulted the native offer roll")

-- Native Chaos eligibility can permit another instance with the same name.
-- Owning either phase must not replace the native eligibility decision.
resetTraits()
local existingBlessing = AddTraitToHero({ TraitName = "ChaosHealthBlessing" })
local existingCurse = AddTraitToHero({ TraitName = "ChaosDamageCurse" })
local beforeOwnedPair = calls.add
M.dispatch("acquire_chaos_pair", {
  blessing = "ChaosHealthBlessing",
  curse = "ChaosDamageCurse",
  rarity = "Common",
  requestId = "chaos-pair-native-eligible-owned",
  includeCatalogs = false,
})
eq(calls.add, beforeOwnedPair + 1, "native-eligible owned Chaos pair was not acquired")
eq(#CurrentRun.Hero.Traits, 3, "owned Chaos instances were replaced")
eq(CurrentRun.Hero.Traits[1].Id, existingBlessing.Id, "existing blessing identity changed")
eq(CurrentRun.Hero.Traits[2].Id, existingCurse.Id, "existing curse identity changed")
local additionalCurse = CurrentRun.Hero.Traits[3]
check(additionalCurse.Id ~= existingCurse.Id, "additional curse reused the existing instance")
eq(additionalCurse.OnExpire.TraitData.Name, "ChaosHealthBlessing", "additional curse lost its chosen blessing")

-- Current-pool and eligibility checks are both immediate fail-closed gates.
resetTraits()
ineligibleTrait = "ChaosHealthBlessing"
local beforeIneligible = calls.add
local okIneligible = pcall(M.dispatch, "acquire_chaos_pair", {
  blessing = "ChaosHealthBlessing",
  curse = "ChaosDamageCurse",
  rarity = "Common",
  requestId = "chaos-pair-ineligible",
  includeCatalogs = false,
})
check(not okIneligible, "ineligible Chaos pair unexpectedly succeeded")
eq(calls.add, beforeIneligible, "ineligible Chaos pair mutated")
ineligibleTrait = nil

local originalTemporary = LootData.TrialUpgrade.TemporaryTraits
LootData.TrialUpgrade.TemporaryTraits = { "ChaosNoMoneyCurse" }
local beforeRemoved = calls.add
local okRemoved = pcall(M.dispatch, "acquire_chaos_pair", {
  blessing = "ChaosHealthBlessing",
  curse = "ChaosDamageCurse",
  rarity = "Common",
  requestId = "chaos-pair-removed",
  includeCatalogs = false,
})
check(not okRemoved, "removed Chaos curse unexpectedly succeeded")
eq(calls.add, beforeRemoved, "removed Chaos curse mutated")
LootData.TrialUpgrade.TemporaryTraits = originalTemporary

-- If mutation happened but acknowledgement became unknown, the same request id
-- must never replay.
resetTraits()
failAddAfterMutation = true
local beforeUnknown = calls.add
local okUnknown, unknownMessage = pcall(M.dispatch, "acquire_chaos_pair", {
  blessing = "ChaosWeaponBlessing",
  curse = "ChaosNoMoneyCurse",
  rarity = "Common",
  requestId = "chaos-pair-unknown",
  includeCatalogs = false,
})
check(not okUnknown and string.find(tostring(unknownMessage), "MGT_OUTCOME_UNKNOWN", 1, true),
  "Chaos pair did not surface outcome-unknown")
eq(calls.add, beforeUnknown + 1, "Chaos outcome-unknown mutation did not execute exactly once")
local okReplay, replayMessage = pcall(M.dispatch, "acquire_chaos_pair", {
  blessing = "ChaosWeaponBlessing",
  curse = "ChaosNoMoneyCurse",
  rarity = "Common",
  requestId = "chaos-pair-unknown",
  includeCatalogs = false,
})
check(not okReplay and string.find(tostring(replayMessage), "do not retry", 1, true),
  "Chaos outcome-unknown request was replayable")
eq(calls.add, beforeUnknown + 1, "Chaos outcome-unknown request replayed")

print("hades2_chaos_exact_acquisition_runtime_ok")
'''

with tempfile.TemporaryDirectory(prefix="mgt-chaos-exact-") as td:
    td = Path(td)
    harness = td / "chaos_exact.lua"
    harness.write_text(textwrap.dedent(HARNESS), encoding="utf-8")
    for scenario in ("normal", "pair-owner", "pair-run-after-add", "pair-session-map-after-add", "pair-hero-after-processing"):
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
        if "hades2_chaos_exact_acquisition_runtime_ok" not in proc.stdout:
            raise SystemExit(proc.stdout)

print("hades2_chaos_exact_acquisition_ok")
