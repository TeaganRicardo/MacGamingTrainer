-- Offline profile of the shipped resident with explicit, inexpensive native
-- stubs. No game/save data is loaded. Native presentations, engine callbacks,
-- optional reroll families are not represented. Trait rows/catalogs are
-- synthetic ordinary God boons; counts select an explicit inventory scale.
local runtimePath = assert(arg[1])
local samples = assert(tonumber(arg[2]))
local traitCount = assert(tonumber(arg[3] or "0"))
local catalogTraitCount = assert(tonumber(arg[4] or "96"))
local resourceCount = assert(tonumber(arg[5] or "32"))
local mailboxReceipts = arg[6] == "serve-mailbox"
local serve = arg[6] == "serve" or mailboxReceipts
assert(_VERSION == "Lua 5.2", "profiling requires the supported Lua 5.2 ABI")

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

local upgradeQueries = 0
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
    upgradeQueries = upgradeQueries + 1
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

local function verifyInventory(state)
  assert(#state.currentRunTraits == traitCount, "mounted inventory count did not match the workload")
  for index, row in ipairs(state.currentRunTraits) do
    assert(row.instanceId == tostring(index) and row.sameNameCount == 1
      and row.family == "olympianHermes" and row.levelCapability == "increaseOne",
      "mounted inventory identity/eligibility was not observed")
  end
end

local function emit(name, duration)
  print(name .. "\t" .. string.format("%.9f", duration))
end
local function measure(name, work, iterations)
  iterations = iterations or 1
  for _ = 1, 3 do work() end
  for _ = 1, samples do
    local started = os.clock()
    for _ = 1, iterations do work() end
    emit(name, (os.clock() - started) / iterations)
  end
end
local started = os.clock()
dofile(runtimePath)
local M = assert(__MacGamingTrainerV1)
if arg[6] == "load" then return end -- The owned mailbox fixture pumps this state itself.
local function upvalue(owner, key)
  for index = 1, math.huge do
    local name, value = debug.getupvalue(owner, index)
    if name == nil then break end
    if name == key then return value, index end
  end
  error("Offline fixture cannot attribute " .. key)
end

if serve then
  -- Only synthetic operation sources generated by the offline backend enter
  -- this private pipe. All phase wrappers live in the fixture, not the resident.
  local identity, command
  local originalJSON = M.json
  local function phase(name, seconds, bytes, kind)
    local record = { schema = 2, component = "resident", request_id = identity,
      command = command, phase = name, elapsed_ms = seconds * 1000, response_kind = kind or "full" }
    if bytes then record.reply_bytes = bytes end
    io.stderr:write("OperationProfile " .. originalJSON(record) .. "\n")
    io.stderr:flush()
  end
  local function installProbes()
    -- A synchronize call nests reconcileDesired. Count the outer span once;
    -- an explicit feature reconciliation outside it contributes separately.
    local totals, measuring
    local function probe(owner, key, bucket)
      local work, index = upvalue(owner, key)
      debug.setupvalue(owner, index, function(...)
        if measuring or not totals then return work(...) end
        measuring = true
        local start = os.clock()
        local ok, result = pcall(work, ...)
        totals[bucket] = totals[bucket] + os.clock() - start
        measuring = false
        if not ok then error(result, 0) end
        return result
      end)
    end
    local runtime = upvalue(M.dispatch, "runtimeState")
    probe(M.dispatch, "synchronize", "reconcile")
    probe(runtime.dispatch, "reconcileDesired", "reconcile")
    probe(runtime.dispatch, "state", "observe")
    for _, name in ipairs({ "dispatch", "dispatchBatch" }) do
      local original = M[name]
      M[name] = function(...)
        -- Batch replay calls dispatch for each preference; attribute one boundary.
        if totals then return original(...) end
        totals = { reconcile = 0, observe = 0 }
        local start = os.clock()
        local ok, result = pcall(original, ...)
        local elapsed = os.clock() - start
        local measured = totals
        totals = nil
        if not ok then error(result, 0) end
        phase("resident.materialize_dispatch", elapsed)
        phase("resident.reconciliation", measured.reconcile)
        phase("resident.observation", measured.observe)
        -- Includes preflight, ledger and command bookkeeping, not only native work.
        phase((...) == "status" and "resident.read_dispatch" or "resident.mutation_dispatch",
          elapsed - measured.reconcile - measured.observe)
        return result
      end
    end
    M.json = function(input)
      if totals then return originalJSON(input) end
      local start = os.clock()
      local result = originalJSON(input)
      local elapsed = os.clock() - start
      local metadata = type(input) == "table" and input.__trainerObservation
      local kind = metadata and #metadata.retained > 0 and "patch" or "full"
      phase("resident.json_serialize", elapsed, #result, kind)
      return result
    end
  end
  if os.getenv("MGT_PROFILE_OPERATIONS") == "1" then installProbes() end
  for line in io.lines() do
    local id, name, literal = line:match("^([^\t]+)\t([^\t]+)\t(.*)$")
    identity, command = assert(id), assert(name)
    local source = assert(load("return " .. literal, "fixture source literal", "t", _G))()
    local chunk = assert(load(source, "offline resident operation", "t", _G))
    local result
    if mailboxReceipts then
      local ok, value = pcall(chunk)
      result = originalJSON({ ok = ok, text = ok and value or tostring(value) })
    else
      result = chunk()
    end
    -- A cold bootstrap can replace the resident table. Reinstall probe wrappers
    -- only after that request, avoiding changes to the production Lua source.
    if M ~= __MacGamingTrainerV1 then M = __MacGamingTrainerV1; originalJSON = M.json; if os.getenv("MGT_PROFILE_OPERATIONS") == "1" then installProbes() end end
    assert(type(result) == "string")
    io.write(result .. "\n"); io.flush()
  end
  return
end
emit("resident_load", os.clock() - started)
started = os.clock()
local first = M.dispatch("status", { includeCatalogs = true })
assert(first.boons and first.rewards, "cold status omitted catalogs")
M.json(first)
emit("cold_catalog_status_json", os.clock() - started)
verifyInventory(first)
local exactCount = 0
for _, row in ipairs(first.rewards) do
  if row.acquisitionMode == "ordinaryNative" then exactCount = exactCount + 1 end
end
assert(exactCount == catalogTraitCount, "exact catalog count did not match the workload")
measure("warm_catalog_status_json", function()
  M.json(M.dispatch("status", { includeCatalogs = true }))
end)

local observation
measure("status_dispatch", function()
  observation = M.dispatch("status", { includeCatalogs = false })
  assert(observation.boons == nil and observation.rewards == nil)
end)
verifyInventory(observation)
measure("status_json", function() M.json(observation) end)
measure("status_dispatch_json", function()
  M.json(M.dispatch("status", { includeCatalogs = false }))
end)
measure("frame_without_desired", function() UpdateTimers(1 / 60) end, 100)

local enabled = { "infiniteHealth", "infiniteMana",
  "moneyMultiplierEnabled", "resourceMultiplierEnabled", "forceEnableRerolls" }
local featureCalls = {
  { command = "set_feature", params = { feature = "damageMultiplier", value = 3 } },
  { command = "set_feature", params = { feature = "moneyMultiplier", value = 3 } },
  { command = "set_feature", params = { feature = "resourceMultiplier", value = 3 } },
}
for _, feature in ipairs(enabled) do
  featureCalls[#featureCalls + 1] = { command = "set_feature", params = { feature = feature, value = true } }
end

-- Probe private maintenance closures only in this offline fixture. The
-- unmodified UpdateTimers control runs first; instrumented phases overlap and
-- include timer/wrapper overhead. UI stubs count calls, not real native cost.
local function maintenance(name, setup, iterations)
  iterations = iterations or 100
  local function frame()
    if setup then setup() end
    UpdateTimers(1 / 60)
  end
  measure("frame_" .. name .. "_control", frame, iterations)
  local phases, nativeCalls, restores = {}, {}, {}
  local function wrap(work, key)
    return function(...)
      local started = os.clock()
      local result = table.pack(work(...))
      local row = phases[key] or { calls = 0, seconds = 0 }
      row.calls, row.seconds = row.calls + 1, row.seconds + os.clock() - started
      phases[key] = row
      return table.unpack(result, 1, result.n)
    end
  end
  local function instrument(owner, key)
    local value, index = upvalue(owner, key)
    debug.setupvalue(owner, index, wrap(value, key))
    restores[#restores + 1] = function() debug.setupvalue(owner, index, value) end
    return value
  end
  local sync = instrument(assert(M.guardWrapper), "synchronize")
  instrument(sync, "reconcileDesired")
  instrument(M.guardWrapper, "enforceLocks")
  for _, key in ipairs({ "UpdateHealthUI", "UpdateWeaponMana", "UpdateManaMeterUI", "UpdateRerollUI", "UpdateMoneyUI" }) do
    local original = _G[key]
    _G[key] = function(...)
      nativeCalls[key] = (nativeCalls[key] or 0) + 1
      return original(...)
    end
    restores[#restores + 1] = function() _G[key] = original end
  end
  -- Warm-up is outside both the sample counters and the attribution records.
  for _ = 1, 3 do frame() end
  phases, nativeCalls = {}, {}
  for _ = 1, samples do
    local before = {}
    for key, value in pairs(phases) do before[key] = value.seconds end
    local started = os.clock()
    for _ = 1, iterations do frame() end
    emit("frame_" .. name .. "_profiled", (os.clock() - started) / iterations)
    for key, value in pairs(phases) do
      emit("maintenance_" .. name .. "_" .. key, (value.seconds - (before[key] or 0)) / iterations)
    end
  end
  for index = #restores, 1, -1 do restores[index]() end
  print("maintenance\t" .. M.json({ scenario = name, frames = samples * iterations,
    phases = phases, native_calls = nativeCalls }))
end

M.dispatchBatch(featureCalls)
maintenance("features")
local calls = {
  { command = "set_feature", params = { feature = "damageMultiplier", value = 3 } },
  { command = "set_feature", params = { feature = "moneyMultiplier", value = 3 } },
  { command = "set_feature", params = { feature = "resourceMultiplier", value = 3 } },
  { command = "lock_resource", params = { resource = "MetaCurrency", locked = true } },
  { command = "lock_rerolls", params = { locked = true } },
  { command = "lock_vital", params = { vital = "health", locked = true } },
  { command = "lock_element", params = { element = "Water", locked = true } },
  { command = "set_stat", params = { stat = "grasp", value = 30, locked = true } },
  { command = "set_stat", params = { stat = "moveSpeed", value = 120, locked = true } },
  { command = "set_stat", params = { stat = "crit", value = 20, locked = true } },
}
for _, feature in ipairs(enabled) do
  calls[#calls + 1] = { command = "set_feature", params = { feature = feature, value = true } }
end
local function verify(state)
  verifyInventory(state)
  assert(state.healthLocked and state.rerollsLocked, "requested locks did not mount")
  assert(state.stats.grasp.locked and state.stats.moveSpeed.locked and state.stats.crit.locked, "stat locks did not mount")
  assert(next(state.featureErrors) == nil, "fixture feature installation failed")
  for _, feature in ipairs(enabled) do
    assert(state.activeFeatures[feature], feature .. " is not active in the measured fixture")
  end
  M.json(state)
end
verify(M.dispatchBatch(calls))
print("features\t" .. M.json(M.dispatch("status", { includeCatalogs = false }).activeFeatures))
measure("frame_with_desired", function() UpdateTimers(1 / 60) end, 100)
maintenance("locks")
verify(M.dispatch("status", { includeCatalogs = false }))
measure("active_status_dispatch_json", function()
  M.json(M.dispatch("status", { includeCatalogs = false }))
end)

-- Replacing an actual owner forces remount; an absent hero retains independent
-- save/resource ownership and dormant hero intent. Setup is deliberately part
-- of this synthetic transition workload, not claimed as native engine cost.
local run, hero = CurrentRun, CurrentRun.Hero
CurrentRun.Hero = nil
UpdateTimers(1 / 60)
local absent = M.dispatch("status", { includeCatalogs = false })
assert(not absent.activeFeatures.infiniteMana and #absent.resources == resourceCount,
  M.json({ active = absent.activeFeatures, resources = #absent.resources, expected = resourceCount }))
maintenance("missing_hero")
CurrentRun.Hero = hero
UpdateTimers(1 / 60)
local ownerSequence = 10
maintenance("owner_transition", function()
  ownerSequence = ownerSequence + 1
  local replacement = {}
  for key, value in pairs(hero) do replacement[key] = value end
  replacement.ObjectId = ownerSequence
  CurrentRun = {}
  for key, value in pairs(run) do CurrentRun[key] = value end
  CurrentRun.Hero, CurrentRun.CurrentRoom = replacement, {}
  SessionState = {}
end, 1)
verify(M.dispatch("status", { includeCatalogs = false }))

-- Existing durable features are torn down before every timed replay. The
-- cleanup itself is outside the sample; batch installs and observation are in it.
for _ = 1, samples do
  M.dispatch("cleanup", { includeCatalogs = false })
  local started = os.clock()
  local result = M.dispatchBatch(calls)
  local encoded = M.json(result)
  emit("preference_replay_json", os.clock() - started)
  assert(#encoded > 0)
  verify(result)
end

M.dispatch("cleanup", { includeCatalogs = false })
-- Each edit is a distinct one-shot intent. Its returned observation and the
-- underlying resource must agree; measurement never repeats an unknown action.
for index = 1, samples do
  local amount = 100 + index
  local started = os.clock()
  local result = M.dispatch("set_resource", {
    resource = "MetaCurrency", amount = amount,
    requestId = "profile-resource-" .. index, includeCatalogs = false,
  })
  M.json(result)
  emit("resource_edit_json", os.clock() - started)
  assert(GameState.Resources.MetaCurrency == amount, "resource edit did not converge")
  local observed
  for _, resource in ipairs(result.resources) do
    if resource.id == "MetaCurrency" then observed = resource.count end
  end
  assert(observed == amount, "resource observation did not match the completed edit")
  assert(result.lastAction.requestId == "profile-resource-" .. index
    and result.lastAction.outcome == "completed" and not result.lastAction.duplicate,
    "resource edit lost its one-shot receipt")
end

local beforeQueries = upgradeQueries
local final = M.dispatch("status", { includeCatalogs = false })
verifyInventory(final)
print("fixture\t" .. M.json({ mounted_traits = traitCount, catalog_traits = catalogTraitCount, resources = #final.resources, stats = final.stats, lock_set = { resource = true, vital = true, rerolls = true, element = true, grasp = true, moveSpeed = true, crit = true },
  native_upgrade_queries_per_status = upgradeQueries - beforeQueries }))
