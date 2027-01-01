-- Loaded before every command. All state is session-local, outside save tables.
-- Reject unsupported runtimes before cleaning up or installing any resident state.
if _VERSION ~= "Lua 5.2" then error("Unsupported Lua ABI: " .. tostring(_VERSION) .. "; Lua 5.2 required") end
for _, name in ipairs({ "SessionState", "GameState" }) do
  if type(_G[name]) ~= "table" then error("Unsupported game runtime: missing table " .. name) end
end
if type(UpdateTimers) ~= "function" then error("Unsupported game runtime: missing UpdateTimers") end
local residentRevision = "__MGT_RESIDENT_SOURCE_SHA256__"
local previousModule = __MacGamingTrainerV1
if previousModule and previousModule.revision ~= residentRevision then
  if previousModule.terminalActionUnknown then
    error("MGT_OUTCOME_UNKNOWN: Previous action outcome is unknown; do not retry")
  end
  -- Accepted callbacks still close over the previous resident. Keep their
  -- owner until they publish a terminal receipt, before any cleanup runs.
  local pendingAction = false
  for _, request in pairs(previousModule.requests or {}) do
    if request.status == "outcome_unknown" then
      error("MGT_OUTCOME_UNKNOWN: Previous action outcome is unknown; do not retry")
    end
    if request.status == "accepted" or request.nativeModalRunning then pendingAction = true end
  end
  if previousModule.retainsPendingActions ~= true and #(previousModule.requestOrder or {}) >= 128 then
    error("MGT_RESIDENT_RESTART_REQUIRED: previous resident action history may have discarded pending callbacks")
  end
  if pendingAction then
    error("Resident update is waiting for an accepted action to finish")
  end
  local cleanupOk, cleanupMessage = pcall(previousModule.dispatch, "cleanup")
  if not cleanupOk then
    error("MGT_RESIDENT_RESTART_REQUIRED: previous resident cleanup failed: " .. tostring(cleanupMessage))
  end
  __MacGamingTrainerV1 = nil
end
if __MacGamingTrainerV1 == nil then
  local M = {
    version = 1, revision = residentRevision,
    retainsPendingActions = true,
    damageMultiplierLocked = false,
    -- true means force one currently eligible special boon into the native pool.
    boonRarityTarget = "Heroic", boonForceLegendary = false, boonForceDuo = false,
    nextOccurrenceTarget = nil, nextOccurrenceToken = nil, lastConsumedNextOccurrenceToken = nil,
    biomeTimerFrozen = false,
    resourceLocks = {}, vitalLocks = {}, elementLocks = {}, statTargets = {}, statLocks = {}, statRuntime = {}, hooks = {}, featureErrors = {}, gatheringProbabilities = {},
    catalogCache = {}, specialChoiceOpens = {}, specialChoiceRun = nil,
    requests = previousModule and previousModule.requests or {},
    requestOrder = previousModule and previousModule.requestOrder or {},
    lastActionReceipt = previousModule and previousModule.terminalActionUnknown and previousModule.lastActionReceipt or nil,
    terminalActionUnknown = previousModule and previousModule.terminalActionUnknown or false,
    -- Ephemeral install identity used only to reject stale UI selections. It is
    -- intentionally neither saved nor carried across a resident replacement.
    traitInventoryGeneration = tostring({}),
  }
  local runtimeConfig = {}
  -- BEGIN GENERATED DURABLE FEATURE TABLES
  M.desiredFeatures = {
    invincibility = false, infiniteHealth = false, infiniteMana = false,
    infiniteMoney = false, infiniteRerolls = false, instantCastCooldown = false,
    hexAlwaysReady = false, infiniteAmmo = false, autoMiniGames = false,
    boonRarityEnabled = false, forceEnableRerolls = false, moneyMultiplierEnabled = false,
    resourceMultiplierEnabled = false,
  }
  runtimeConfig.residentMultipliers = {
    damageMultiplier = { default = 1, min = 1, max = 100 },
    moneyMultiplier = { default = 2, min = 1, max = 100 },
    resourceMultiplier = { default = 2, min = 1, max = 100 },
  }
  -- END GENERATED DURABLE FEATURE TABLES
  for key, spec in pairs(runtimeConfig.residentMultipliers) do M[key] = spec.default end
  for key, desired in pairs(M.desiredFeatures) do M[key] = desired end
  __MacGamingTrainerV1 = M
  local runtimeState = {}
  runtimeState.preferenceReplayDepth = 0
  -- Nested calls share effect evidence; unrelated yielding native threads do not.
  runtimeState.mutationRevisions = setmetatable({}, { __mode = "k" })
  function runtimeState.mutationRevision()
    return runtimeState.mutationRevisions[coroutine.running()] or 0
  end
  function runtimeState.markMutation()
    runtimeState.mutationRevisions[coroutine.running()] = runtimeState.mutationRevision() + 1
  end
  local catalogs = {}
  local arrayMeta = { __trainerJSONArray = true }
  local jsonNull = {}
  local function finite(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
  end
  local function number(n) return finite(n) and n or 0 end
  function M.json(value)
    -- Observation rows repeat keys and enum strings. Share the escaped bytes
    -- within this encoding only, never across requests or receipt fallbacks.
    local seen, quoted = {}, {}
    local function quote(s)
      local encoded = quoted[s]
      if encoded then return encoded end
      encoded = '"' .. string.gsub(s, '[%z\1-\31\\"]', function(c)
        local escapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n',
          ['\r'] = '\\r', ['\t'] = '\\t', ['\b'] = '\\b', ['\f'] = '\\f' }
        return escapes[c] or string.format('\\u%04x', string.byte(c))
      end) .. '"'
      quoted[s] = encoded
      return encoded
    end
    local function encode(v)
      local kind = type(v)
      if kind == "nil" or v == jsonNull then return "null" end
      if kind == "boolean" then return v and "true" or "false" end
      if kind == "number" then
        if not finite(v) then error("Non-finite JSON number") end
        return tostring(v)
      end
      if kind == "string" then return quote(v) end
      if kind ~= "table" then error("Unsupported JSON value") end
      if seen[v] then error("Cyclic JSON table") end
      seen[v] = true
      local out = {}
      if getmetatable(v) == arrayMeta then
        for i = 1, #v do out[#out + 1] = encode(v[i]) end
        seen[v] = nil
        return "[" .. table.concat(out, ",") .. "]"
      end
      local keys = {}
      for key in pairs(v) do
        if type(key) ~= "string" then error("JSON object keys must be strings") end
        keys[#keys + 1] = key
      end
      table.sort(keys)
      for _, key in ipairs(keys) do out[#out + 1] = quote(key) .. ":" .. encode(v[key]) end
      seen[v] = nil
      return "{" .. table.concat(out, ",") .. "}"
    end
    return encode(value)
  end

  -- Cross-reply retention is driven by small native input fingerprints, not by
  -- materializing a full collection and comparing/copying it afterwards.
  -- Python remains the single owner of complete localized retained collections.
  M.observationRetention = (function()
    local missing = {}
    -- Weak native-reference identities let fingerprints notice owner/function
    -- replacement without pinning dead Run/Hero/Trait objects in the resident.
    -- The retained token is Trainer-owned; a GC-reused native address receives
    -- a new token instead of colliding with its predecessor.
    local identities = setmetatable({}, { __mode = "k" })
    local fingerprints = {}
    local plan, retained, candidates = nil, nil, nil
    local domainOrder = { "resources", "elements", "currentRunTraits" }
    local generation, publishedRevision = nil, 0

    -- A large trait inventory appends thousands of fields. Keep the cursor
    -- local to this fingerprint instead of re-finding the array end each time.
    local function fingerprint()
      local values, index = {}, 0
      local function append(value)
        index = index + 1
        if value == nil then
          values[index] = missing
          return
        end
        local kind = type(value)
        if kind == "table" or kind == "function" or kind == "userdata" or kind == "thread" then
          local token = identities[value]
          if token == nil then
            token = {}
            identities[value] = token
          end
          value = token
        end
        values[index] = value
      end
      return values, append
    end
    local function sameFingerprint(left, right)
      if type(left) ~= "table" or type(right) ~= "table" or #left ~= #right then return false end
      for index = 1, #left do
        if left[index] ~= right[index] then return false end
      end
      return true
    end
    local function retainDomain(name, fingerprint)
      if candidates == nil then return false end
      candidates[name] = fingerprint
      if plan == nil or not sameFingerprint(fingerprints[name], fingerprint) then
        return false
      end
      retained[name] = true
      return true
    end
    local function begin(snapshot, acknowledgedRevision)
      candidates, retained = {}, {}
      if not snapshot and acknowledgedRevision == publishedRevision then
        -- Mutation/action names do not own invalidation. Each collection's
        -- post-dispatch fingerprint decides whether its native inputs changed.
        plan = true
      else
        -- Full snapshots and unacknowledged/lost replies fail fresh.
        plan = nil
      end
    end
    local function finish(succeeded)
      local result = retained or {}
      if succeeded then
        for name, fingerprint in pairs(candidates or {}) do fingerprints[name] = fingerprint end
      end
      plan, retained, candidates = nil, nil, nil
      return result
    end
    local function identify(nonce)
      if generation == nil then
        if type(nonce) ~= "string" or nonce == "" then error("Missing observation install identity") end
        -- The client supplies a fresh UUID on every boundary. A new resident
        -- adopts one once; table addresses can be recycled after Lua GC.
        generation = nonce
        M.traitInventoryGeneration = generation
      end
    end
    local function project(result, retainedDomains)
      local retainedList = setmetatable({}, arrayMeta)
      for _, name in ipairs(domainOrder) do
        if retainedDomains[name] then retainedList[#retainedList + 1] = name end
      end
      publishedRevision = publishedRevision + 1
      result.__trainerObservation = {
        generation = generation, revision = publishedRevision, retained = retainedList,
      }
      return result
    end
    local function run(command, params, nonce, acknowledgedRevision)
      identify(nonce)
      params = params or {}
      begin(command == "status" or params.includeCatalogs == true, acknowledgedRevision)
      local ok, result = pcall(M.dispatch, command, params)
      if not ok then finish(false); error(result) end
      return runtimeState.protectMutation(function()
        local observed = result.__trainerActionObservationError == nil
        local retainedDomains = finish(observed)
        if not observed then return result end
        return project(result, retainedDomains)
      end, nil, runtimeState.mutationResults[result])
    end
    local function runBatch(calls, includeCatalogs, nonce, acknowledgedRevision)
      identify(nonce)
      begin(true, acknowledgedRevision)
      local ok, result = pcall(M.dispatchBatch, calls, includeCatalogs)
      if not ok then finish(false); error(result) end
      return runtimeState.protectMutation(function()
        return project(result, finish(true))
      end, nil, runtimeState.mutationResults[result])
    end
    return { fingerprint = fingerprint, sameFingerprint = sameFingerprint, retain = retainDomain, run = run, runBatch = runBatch }
  end)()
  function M.observe(command, params, nonce, acknowledgedRevision)
    return M.observationRetention.run(command, params, nonce, acknowledgedRevision)
  end
  function M.observeBatch(calls, includeCatalogs, nonce, acknowledgedRevision)
    return M.observationRetention.runBatch(calls, includeCatalogs, nonce, acknowledgedRevision)
  end

  -- Catalog order is semantic, not alphabetical.  The numeric sort keys are
  -- protocol data so the UI can preserve game/family order without re-sorting
  -- localized strings.  Within dynamic NPC boon groups, array order from the
  -- game's UnitSetData is kept whenever the game provides one.
  catalogs.boonDefinitions = {
    -- Fallback mirrors CodexOrdering.OlympianGods from the current game. Runtime
    -- Codex order takes precedence below when available.
    { id = "ZeusUpgrade", name = "宙斯", order = 10 },
    { id = "HeraUpgrade", name = "赫拉", order = 20 },
    { id = "PoseidonUpgrade", name = "波塞冬", order = 30 },
    { id = "DemeterUpgrade", name = "得墨忒尔", order = 40 },
    { id = "ApolloUpgrade", name = "阿波罗", order = 50 },
    { id = "AphroditeUpgrade", name = "阿弗洛狄忒", order = 60 },
    { id = "HephaestusUpgrade", name = "赫菲斯托斯", order = 70 },
    { id = "HestiaUpgrade", name = "赫斯提亚", order = 80 },
    { id = "AresUpgrade", name = "阿瑞斯", order = 90 },
    { id = "HermesUpgrade", name = "赫尔墨斯", order = 130 },
  }
  catalogs.rewardDefinitions = {
    -- Curated ordering for common room rewards.  Runtime discovery below adds
    -- any current/future RewardStoreData entries we do not know about yet.
    { id = "RoomMoneyTinyDrop", name = "少量金币", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "money", familyOrder = 10, itemOrder = 5 },
    { id = "RoomMoneySmallDrop", name = "小份金币", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "money", familyOrder = 10, itemOrder = 8 },
    { id = "RoomMoneyDrop", name = "金币", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "money", familyOrder = 10, itemOrder = 10 },
    { id = "RoomMoneyBigDrop", name = "大量金币", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "money", familyOrder = 10, itemOrder = 20 },
    { id = "RoomMoneyTripleDrop", name = "三份金币", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "money", familyOrder = 10, itemOrder = 30 },
    { id = "MaxHealthDropSmall", name = "小型半人马之心", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "centaurHeart", familyOrder = 20, itemOrder = 10 },
    { id = "MaxHealthDrop", name = "半人马之心", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "centaurHeart", familyOrder = 20, itemOrder = 20 },
    { id = "MaxHealthDropBig", name = "超级半人马之心", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "centaurHeart", familyOrder = 20, itemOrder = 30 },
    { id = "EmptyMaxHealthSmallDrop", name = "小型半人马之魂", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "centaurSoul", familyOrder = 22, itemOrder = 10 },
    { id = "EmptyMaxHealthDrop", name = "半人马之魂", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "centaurSoul", familyOrder = 22, itemOrder = 20 },
    { id = "MaxManaDropSmall", name = "小型灵魂之水", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "soulTonic", familyOrder = 25, itemOrder = 10 },
    { id = "MaxManaDrop", name = "灵魂之水", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "soulTonic", familyOrder = 25, itemOrder = 20 },
    { id = "MaxManaDropBig", name = "超级灵魂之水", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "soulTonic", familyOrder = 25, itemOrder = 30 },
    { id = "RoomRewardHealDrop", name = "新鲜食粮", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "healing", familyOrder = 27, itemOrder = 10 },
    { id = "HealBigDrop", name = "超大份新鲜食粮", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "healing", familyOrder = 27, itemOrder = 20 },
    { id = "HealDropMajor", name = "大型生命恢复", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "healing", familyOrder = 27, itemOrder = 30 },
    { id = "HealDrop", name = "治疗", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "healing", familyOrder = 27, itemOrder = 32 },
    { id = "HealDropMinor", name = "少量治疗", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "healing", familyOrder = 27, itemOrder = 34 },
    { id = "RoomRewardConsolationPrize", name = "红洋葱", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "healing", familyOrder = 27, itemOrder = 40 },
    { id = "ArmorBoost", name = "护盾饰符", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "armor", familyOrder = 28, itemOrder = 10 },
    { id = "ArmorBigBoost", name = "埃癸斯饰符", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "armor", familyOrder = 28, itemOrder = 20 },
    { id = "ChaosWeaponUpgrade", name = "命运铁砧", category = "商店商品", kind = "consumable", group = "pickup", family = "shop", familyOrder = 80, itemOrder = 10 },
    { id = "BlindBoxLoot", name = "神秘祝福", category = "商店商品", kind = "consumable", group = "pickup", family = "shop", familyOrder = 80, itemOrder = 20 },
    { id = "RandomLoot", name = "随机奥林匹斯祝福", category = "商店商品", kind = "consumable", group = "pickup", family = "shop", familyOrder = 80, itemOrder = 30, spawnMode = "random_loot" },
    { id = "BoostedRandomLoot", name = "强化随机祝福", category = "商店商品", kind = "consumable", group = "pickup", family = "shop", familyOrder = 80, itemOrder = 40, spawnMode = "boosted_random_loot" },
    { id = "WeaponUpgradeDrop", name = "狄德勒斯之锤", category = "商店商品", kind = "consumable", group = "pickup", family = "shop", familyOrder = 80, itemOrder = 50, spawnMode = "weapon_loot" },
    { id = "ShopHermesUpgrade", name = "赫尔墨斯的祝福", category = "商店商品", kind = "consumable", group = "pickup", family = "shop", familyOrder = 80, itemOrder = 60, spawnMode = "hermes_loot" },
    { id = "ArmorBoostStore", name = "碎裂之盾", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 10 },
    { id = "DamageSelfDrop", name = "迈达斯的代价", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 20 },
    { id = "EmptyMaxHealthShopItem", name = "半人马之魂", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 30 },
    { id = "HealDropRange", name = "生命的精华", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 40 },
    { id = "LastStandShopItem", name = "冥河之吻", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 50 },
    { id = "LimitedManaRegenDrop", name = "薄雾面纱", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 60 },
    { id = "LimitedSwapTraitDrop", name = "牺牲圣诗", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 70 },
    { id = "MemPointsCommonRange", name = "摇曳的微光", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 80 },
    { id = "MetaCardPointsCommonRange", name = "积灰的袋子", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 90 },
    { id = "MetaCurrencyRange", name = "出土的遗骸", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 100 },
    { id = "RandomStoreItem", name = "命运的作弄", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 110 },
    { id = "SeedMysteryRange", name = "盖亚的礼赠", category = "卡戎之井", kind = "consumable", group = "pickup", family = "well", familyOrder = 85, itemOrder = 120 },
    { id = "trait:ExtendedShopTrait", trait = "ExtendedShopTrait", name = "古老的封印", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 200, storeTrait = true },
    { id = "trait:FirstHitHealTrait", trait = "FirstHitHealTrait", name = "厄洛斯之息", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 210, storeTrait = true },
    { id = "trait:TemporaryBoonRarityTrait", trait = "TemporaryBoonRarityTrait", name = "阿里阿德涅的纱线", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 220, storeTrait = true },
    { id = "trait:TemporaryDiscountTrait", trait = "TemporaryDiscountTrait", name = "渡船优惠券", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 230, storeTrait = true },
    { id = "trait:TemporaryDoorHealTrait", trait = "TemporaryDoorHealTrait", name = "九头蛇轻饮", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 240, storeTrait = true },
    { id = "trait:TemporaryEmptySlotDamageTrait", trait = "TemporaryEmptySlotDamageTrait", name = "达那伊德斯的匕首", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 250, storeTrait = true },
    { id = "trait:TemporaryForcedSecretDoorTrait", trait = "TemporaryForcedSecretDoorTrait", name = "伊克西翁之耀", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 260, storeTrait = true },
    { id = "trait:TemporaryHealExpirationTrait", trait = "TemporaryHealExpirationTrait", name = "善意之瓶", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 270, storeTrait = true },
    { id = "trait:TemporaryImprovedCastTrait", trait = "TemporaryImprovedCastTrait", name = "阿特拉斯的穗带", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 280, storeTrait = true },
    { id = "trait:TemporaryImprovedDefenseTrait", trait = "TemporaryImprovedDefenseTrait", name = "蟒蛇的鳞片", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 290, storeTrait = true },
    { id = "trait:TemporaryImprovedExTrait", trait = "TemporaryImprovedExTrait", name = "女巫的印记", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 300, storeTrait = true },
    { id = "trait:TemporaryImprovedSecondaryTrait", trait = "TemporaryImprovedSecondaryTrait", name = "奇美拉肉干", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 310, storeTrait = true },
    { id = "trait:TemporaryMoveSpeedTrait", trait = "TemporaryMoveSpeedTrait", name = "燃烧的灵液", category = "卡戎之井", kind = "trait", group = "pickup", family = "well", familyOrder = 85, itemOrder = 320, storeTrait = true },
    { id = "WeaponUpgrade", name = "狄德勒斯之锤", category = "资源与常规掉落", kind = "loot", group = "pickup", family = "hammer", familyOrder = 30, itemOrder = 10 },
    { id = "StackUpgrade", name = "力量石榴", category = "资源与常规掉落", kind = "loot", group = "pickup", family = "pom", familyOrder = 40, itemOrder = 10 },
    { id = "StackUpgradeBig", name = "超级力量石榴", category = "资源与常规掉落", kind = "loot", group = "pickup", family = "pom", familyOrder = 40, itemOrder = 20 },
    { id = "StackUpgradeTriple", name = "究极力量石榴", category = "资源与常规掉落", kind = "loot", group = "pickup", family = "pom", familyOrder = 40, itemOrder = 30 },
    { id = "StoreRewardRandomStack", name = "随机祝福强化", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "pom", familyOrder = 40, itemOrder = 40 },
    { id = "RerollDrop", name = "重塑命运", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "utility", familyOrder = 45, itemOrder = 10 },
    { id = "LastStandDrop", name = "冥河之吻", category = "资源与常规掉落", kind = "consumable", group = "pickup", family = "utility", familyOrder = 45, itemOrder = 20 },
    { id = "MinorTalentDrop", name = "黯淡繁星之路", category = "角色奖励", kind = "consumable", group = "special", family = "Selene", familyOrder = 10, itemOrder = 20, sourceId = "Selene", sourceName = "塞勒涅" },
    { id = "TalentDrop", name = "繁星之路", category = "角色奖励", kind = "consumable", group = "special", family = "Selene", familyOrder = 10, itemOrder = 30, sourceId = "Selene", sourceName = "塞勒涅" },
    { id = "TalentBigDrop", name = "闪耀繁星之路", category = "角色奖励", kind = "consumable", group = "special", family = "Selene", familyOrder = 10, itemOrder = 40, sourceId = "Selene", sourceName = "塞勒涅" },
    { id = "GiftDrop", name = "蜜露", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 10 },
    { id = "MetaCurrencyDrop", name = "骨骸", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 20 },
    { id = "MetaCurrencyBigDrop", name = "大量骨骸", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 25 },
    { id = "MetaCardPointsCommonDrop", name = "尘灰", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 30 },
    { id = "MetaCardPointsCommonBigDrop", name = "大量尘灰", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 35 },
    { id = "MemPointsCommonDrop", name = "魂魄", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 40 },
    { id = "MemPointsCommonBigDrop", name = "大量魂魄", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "meta", familyOrder = 60, itemOrder = 45 },
    { id = "OreFSilverDrop", name = "银矿", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 10 },
    { id = "PlantFMolyDrop", name = "摩吕草", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 20 },
    { id = "PlantFNightshadeDrop", name = "颠茄", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 30 },
    { id = "PlantGLotusDrop", name = "莲花", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 40 },
    { id = "MetaFabricDrop", name = "命运丝线", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 50 },
    { id = "TrashPointsDrop", name = "垃圾", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 60 },
    { id = "SeedMysteryDrop", name = "神秘种子", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaHarvest", familyOrder = 62, itemOrder = 70 },
    { id = "MixerFBossDrop", name = "余烬", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 10 },
    { id = "MixerGBossDrop", name = "珍珠", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 20 },
    { id = "MixerHBossDrop", name = "泪珠", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 30 },
    { id = "MixerIBossDrop", name = "玄象砂", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 40 },
    { id = "MixerNBossDrop", name = "羊毛", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 50 },
    { id = "MixerOBossDrop", name = "金苹果", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 60 },
    { id = "MixerPBossDrop", name = "羽毛", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 70 },
    { id = "MixerQBossDrop", name = "虚空之眼", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 80 },
    { id = "MixerMythicDrop", name = "熵", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 85 },
    { id = "Mixer5CommonDrop", name = "星尘", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 90 },
    { id = "Mixer6CommonDrop", name = "黑暗", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaBoss", familyOrder = 64, itemOrder = 100 },
    { id = "WeaponPointsRareDrop", name = "梦魇", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 10 },
    { id = "CardUpgradePointsDrop", name = "月尘", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 20 },
    { id = "FamiliarPointsDrop", name = "女巫之宝", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 30 },
    { id = "CharonPointsDrop", name = "奥波勒斯信用点", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 40 },
    { id = "GemPointsDrop", name = "宝石", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 50 },
    { id = "GemPointsBigDrop", name = "大量宝石", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 60 },
    { id = "DreamPointsDrop", name = "闪亮星星", category = "局外资源奖励", kind = "consumable", group = "pickup", family = "metaAdvanced", familyOrder = 66, itemOrder = 70 },
    { id = "FireBoost", name = "火元素精华", category = "元素奖励", kind = "consumable", group = "pickup", family = "element", familyOrder = 70, itemOrder = 10 },
    { id = "WaterBoost", name = "水元素精华", category = "元素奖励", kind = "consumable", group = "pickup", family = "element", familyOrder = 70, itemOrder = 20 },
    { id = "EarthBoost", name = "土元素精华", category = "元素奖励", kind = "consumable", group = "pickup", family = "element", familyOrder = 70, itemOrder = 30 },
    { id = "AirBoost", name = "风元素精华", category = "元素奖励", kind = "consumable", group = "pickup", family = "element", familyOrder = 70, itemOrder = 40 },
    { id = "ElementalBoost", name = "元素精华", category = "元素奖励", kind = "consumable", group = "pickup", family = "element", familyOrder = 70, itemOrder = 50 },
    { id = "SpellDrop", name = "月之礼赠", category = "角色奖励", kind = "loot", group = "special", family = "Selene", familyOrder = 10, itemOrder = 10, sourceId = "Selene", sourceName = "塞勒涅" },
    { id = "TrialUpgrade", name = "卡俄斯的祝福", category = "角色奖励", kind = "loot", group = "special", family = "Chaos", familyOrder = 20, itemOrder = 10, sourceId = "Chaos", sourceName = "卡俄斯" },
  }
  catalogs.elementNames = { Fire = "火", Water = "水", Earth = "土", Air = "风", Aether = "以太" }
  catalogs.standaloneEffects = {
    AirEssence = { pickup = "AirBoost", operation = "AddTraitToHero" },
    EarthEssence = { pickup = "EarthBoost", operation = "AddTraitToHero" },
    ElementalEssence = { pickup = "ElementalBoost", operation = "AddTraitToHero" },
    FireEssence = { pickup = "FireBoost", operation = "AddTraitToHero" },
    WaterEssence = { pickup = "WaterBoost", operation = "AddTraitToHero" },
    RoomRewardMaxHealthTrait = { pickup = "MaxHealthDrop", operation = "AddMaxHealth" },
    RoomRewardEmptyMaxHealthTrait = { pickup = "EmptyMaxHealthDrop", operation = "AddMaxHealth", noHealing = true },
    RoomRewardMaxManaTrait = { pickup = "MaxManaDrop", operation = "AddMaxMana" },
    MinorArmorBoon = { pickup = "ArmorBoost", operation = "AddArmor", family = "costume" },
    SuitInherentSpeedBoon = { operation = "ApplySprintSpeedIncrease", weapon = "WeaponSuit" },
    UnusedWeaponBonusTrait = { operation = "AddTrait", thirstTier = 1 },
    UnusedWeaponBonusTrait2 = { operation = "AddTrait", thirstTier = 2 },
    DummyBloodDisplayBoon = { operation = "SetupBloodDropDisplay" },
    GodModeTrait = { operation = "AddTraitToHero" },
    InfernalContractBoon = { nativeEvent = "contract" },
    SurfacePenalty = { nativeEvent = "surfacePenalty" },
    ErisCurseTrait = { nativeEvent = "erisCurse" },
    FallbackGold = { nativeEvent = "fallbackChoice" },
    PersistentDionysusSkipKeepsake = { keepsake = "SkipEncounterKeepsake" },
    StorePendingDeliveryItem = { nativeEvent = "surfacePurchase" },
    ManaOverTimeRefundTrait = { pickup = "LimitedManaRegenDrop", operation = "AddLimitedManaRegen",
      counter = "TotalManaRecovered", source = "WellShop" },
    LimitedSwapBonusTrait = { pickup = "LimitedSwapTraitDrop", operation = "AddLimitedSwapTrait",
      counter = "Uses", source = "WellShop", family = "temporary" },
  }
  catalogs.specialSourceDefinitions = {
    { id = "Artemis", name = "阿尔忒弥斯", order = 30 },
    { id = "Athena", name = "雅典娜", order = 40 },
    { id = "Dionysus", name = "迪奥尼索司", order = 50 },
    { id = "Echo", name = "回声", order = 60 },
    { id = "Hades", name = "哈迪斯", order = 70 },
    { id = "Narcissus", name = "纳西索斯", order = 80 },
    { id = "Circe", name = "喀耳刻", order = 90 },
    { id = "Icarus", name = "伊卡洛斯", order = 100 },
    { id = "Medea", name = "美狄亚", order = 110 },
    { id = "Arachne", name = "阿拉克涅", order = 120 },
  }
  catalogs.nativeSpecialChoiceDefinitions = {
    Artemis = { npc = "NPC_Artemis_Field_01", mode = "loot" },
    Athena = { npc = "NPC_Athena_01", mode = "loot" },
    Dionysus = { npc = "NPC_Dionysus_01", mode = "loot" },
    Hades = { npc = "NPC_Hades_Field_01", mode = "loot" },
    Arachne = { npc = "NPC_Arachne_01", choices = "ArachneCostumeChoices", post = "costume" },
    Narcissus = { npc = "NPC_Narcissus_01", choices = "NarcissusBenefitChoices" },
    Echo = { npc = "NPC_Echo_01", choices = "EchoBenefitChoices", rarity = "Epic", echoLastReward = true },
    Medea = { npc = "NPC_Medea_01", choices = "MedeaCurseChoices" },
    Circe = { npc = "NPC_Circe_01", choices = "CirceBlessingChoices", circe = true },
    Icarus = { npc = "NPC_Icarus_01", choices = "IcarusBenefitChoices" },
  }
  catalogs.nativeSpecialChoiceSources = {}
  for sourceId in pairs(catalogs.nativeSpecialChoiceDefinitions) do catalogs.nativeSpecialChoiceSources[sourceId] = true end
  catalogs.nativeChoiceOnlyTraits = {
    EchoLastRunBoon = true,
  }

  catalogs.specialTraitSources, catalogs.specialTraitSourceOrder = {}, {}
  for _, source in ipairs(catalogs.specialSourceDefinitions) do
    catalogs.specialTraitSources[source.id] = source.name
    catalogs.specialTraitSourceOrder[source.id] = source.order
  end
  local trainerSource = "MacGamingTrainer"
  local trainerInvincibilityFlag = "MacGamingTrainerInvincibility"
  local invincibilityProtection
  M.nativeFunctionsAvailable = function(functions)
    for _, name in ipairs(functions) do
      if type(_G[name]) ~= "function" then return false end
    end
    return true
  end
  local function requireFunctions(label, functions)
    for _, name in ipairs(functions) do
      if type(_G[name]) ~= "function" then error("Unsupported " .. label .. ": missing " .. name) end
    end
  end

  function MacGamingTrainerCloseSellTraitScreen(screen, button)
    if type(CurrentRun) == "table"
        and type(CurrentRun.CurrentRoom) == "table"
        and type(CurrentRun.CurrentRoom.Store) == "table"
        and type(CurrentRun.CurrentRoom.Store.StoreOptions) == "table"
        and type(CloseStoreScreen) == "function" then
      return CloseStoreScreen(screen, button)
    end

    local components = type(screen) == "table" and screen.Components or nil
    if type(components) ~= "table" then return end
    local purchaseIds = {}
    for name, component in pairs(components) do
      if type(name) == "string" and name:match("^PurchaseButton%d+$")
          and type(component) == "table" and component.Id ~= nil then
        purchaseIds[#purchaseIds + 1] = component.Id
      end
    end
    UseableOff({ Ids = purchaseIds })
    AltAspectRatioFramesHide()
    OnScreenCloseStarted(screen)
    if screen.CloseAnimationName and components.ShopBackground then
      SetAnimation({ Name = screen.CloseAnimationName, DestinationId = components.ShopBackground.Id })
    end
    CloseScreen(GetAllIds(screen.Components), 0.15)
    OnScreenCloseFinished(screen)
    ShowCombatUI(screen.Name)
    SetPlayerVulnerable(screen.Name)
  end

  -- Durable native-owner matrix:
  --   session/game functions: resources/economy, infinite health, damage, Hex hook,
  --     ammo hook, fishing/minigames, garden, boon rarity, force rerolls,
  --     grasp/crit/enemy damage/enemy health;
  --   live Hero identity: invincibility, infinite mana, cast, vitals/elements,
  --     dodge/charge/move/sprint/dash/attack speed and mana regeneration;
  --   run counter: rerolls;
  --   room-generation owner: gathering/Chaos probabilities (owned by roomGeneration).
  -- Runtime owners are resolved independently inside one continuous game session.
  -- Scene labels are observation only and never authorize a feature.
  M.runtimeOwners = {}
  function M.runtimeOwners.run()
    return type(CurrentRun) == "table" and CurrentRun or nil
  end
  function M.runtimeOwners.hero()
    local run = M.runtimeOwners.run()
    if run == nil or type(run.Hero) ~= "table" then return nil end
    local hero = run.Hero
    if hero.ObjectId == nil then return nil end
    if hero.IsDead and (type(CurrentHubRoom) ~= "table"
        or (type(SessionMapState) == "table" and SessionMapState.HandlingDeath)) then
      return nil
    end
    return hero
  end
  function M.runtimeOwners.heroAvailable()
    return M.runtimeOwners.hero() ~= nil
  end
  function M.runtimeOwners.healthAvailable()
    local hero = M.runtimeOwners.hero()
    return hero ~= nil and finite(hero.Health) and finite(hero.MaxHealth)
  end
  function M.runtimeOwners.manaAvailable()
    local hero = M.runtimeOwners.hero()
    return hero ~= nil and finite(hero.Mana) and finite(hero.MaxMana)
  end
  function M.runtimeOwners.vitalAvailable(vital)
    if vital == "health" then return M.runtimeOwners.healthAvailable() end
    if vital == "mana" then return M.runtimeOwners.manaAvailable() end
    if vital == "primedMana" then
      return M.runtimeOwners.manaAvailable() and type(GetHeroMaxAvailableMana) == "function"
        and type(UpdateWeaponMana) == "function" and type(UpdateManaMeterUI) == "function"
    end
    if vital == "armor" then return M.runtimeOwners.heroAvailable() end
    return false
  end
  function M.runtimeOwners.elementsAvailable()
    local hero = M.runtimeOwners.hero()
    return hero ~= nil and type(hero.Elements) == "table"
  end
  function M.runtimeOwners.rerollsAvailable()
    local run = M.runtimeOwners.run()
    return run ~= nil and finite(run.NumRerolls)
  end
  function M.runtimeOwners.manaRegenAvailable()
    local hero = M.runtimeOwners.hero()
    return hero ~= nil and type(hero.ManaRegenSources) == "table"
  end
  -- CurrentRun.CurrentRoom can survive while the game has already adopted a
  -- distinct hub room. Treat object identity, not a Crossroads/run label, as
  -- the authority for whether that room is current.
  function M.runtimeOwners.currentRoom()
    local run = M.runtimeOwners.run()
    if run == nil or type(run.CurrentRoom) ~= "table" then return nil end
    local room = run.CurrentRoom
    if type(CurrentHubRoom) == "table" and CurrentHubRoom ~= room then return nil end
    return room
  end
  function M.runtimeOwners.runHero()
    local run, hero = M.runtimeOwners.run(), M.runtimeOwners.hero()
    if run == nil or hero == nil then return nil end
    return { run = run, hero = hero }
  end
  function M.runtimeOwners.traitInventory()
    local owner = M.runtimeOwners.runHero()
    if owner == nil or type(owner.hero.Traits) ~= "table" then return nil end
    owner.traits = owner.hero.Traits
    return owner
  end
  function M.runtimeOwners.roomContext()
    local owner, room = M.runtimeOwners.runHero(), M.runtimeOwners.currentRoom()
    if owner == nil or room == nil then return nil end
    owner.room = room
    return owner
  end
  function M.runtimeOwners.rewardContext()
    local owner = M.runtimeOwners.roomContext()
    if owner == nil or type(MapState) ~= "table"
        or type(MapState.RoomRequiredObjects) ~= "table" or type(LootObjects) ~= "table" then
      return nil
    end
    owner.map = MapState
    return owner
  end
  local function sceneName()
    if type(CurrentHubRoom) == "table" then return "crossroads" end
    local hero = M.runtimeOwners.hero()
    if hero ~= nil then
      if type(CurrentRun.CurrentRoom) == "table" then return "run" end
      return "loading"
    end
    return "main_menu"
  end
  local function resourceCatalogReady()
    return type(ResourceData) == "table" and type(ResourceDisplayOrderData) == "table"
      and type(GameState) == "table" and type(GameState.Resources) == "table"
      and type(GameState.LifetimeResourcesGained) == "table"
  end
  local function resourceRunAccountingReady()
    -- Native AddResource and SpendResource update separate per-run ledgers.
    -- Only use those native paths when both ledgers exist.
    return type(CurrentRun) == "table" and type(CurrentRun.ResourcesGained) == "table"
      and type(CurrentRun.ResourcesSpent) == "table"
  end
  function M.runtimeOwners.resourceInventory()
    if not resourceCatalogReady() then return nil end
    -- Container tables can exist before a profile/save is actually in scope.
    -- A live Run or Hub room proves the current GameState belongs to an adopted
    -- save lifecycle without choosing one of those regions as the authority.
    if type(CurrentRun) ~= "table" and type(CurrentHubRoom) ~= "table" then return nil end
    return { gameState = GameState, resources = GameState.Resources }
  end
  local function resourceReady()
    return M.runtimeOwners.resourceInventory() ~= nil
  end
  -- Use the existing weak-reference fingerprint identities for metric owners.
  -- No native token represents a missing Hero, Run, inventory or session.
  M.metricOwnerScope = (function()
    local nonce, serial, scopes = nil, 0, {}
    local sessionStats = { grasp=true, crit=true, enemyDamage=true, enemyHealth=true }
    local function retire() scopes = {} end
    local function witness(domain, present, ...)
      if not present then scopes[domain] = nil; return nil end
      local fields, append = M.observationRetention.fingerprint()
      for index = 1, select("#", ...) do append(select(index, ...)) end
      local previous = scopes[domain]
      if previous == nil or not M.observationRetention.sameFingerprint(previous.fields, fields) then
        if serial >= 9007199254740991 then error("Metric owner identity exhausted") end
        serial = serial + 1
        previous = { fields=fields, token=nonce .. ":metric:" .. domain .. ":" .. tostring(serial) }
        scopes[domain] = previous
      end
      return { token=previous.token }
    end
    local function snapshot()
      local generation = M.traitInventoryGeneration
      if type(generation) ~= "string" or M.terminalActionUnknown then retire(); return {} end
      if generation ~= nonce then retire(); nonce = generation end
      local owner, run, inventory = M.runtimeOwners.runHero(), M.runtimeOwners.run(), M.runtimeOwners.resourceInventory()
      local session = witness("session", type(SessionState) == "table", SessionState, GameState)
      -- Only the already adopted native inventory proves which profile the
      -- first default-Hero acquisition belongs to. A title's tables don't.
      local profile = witness("profile", inventory ~= nil, SessionState,
        inventory and inventory.gameState, inventory and inventory.resources)
      local hero = witness("hero", owner ~= nil, SessionState, GameState, owner and owner.run, owner and owner.hero, CurrentHubRoom)
      if hero ~= nil then
        hero.primedManaSupported = type(GetHeroMaxAvailableMana) == "function" and type(UpdateWeaponMana) == "function" and type(UpdateManaMeterUI) == "function"
        hero.manaSupported = type(UpdateWeaponMana) == "function" and type(UpdateManaMeterUI) == "function"
        hero.biomeActive = owner.run.ActiveBiomeTimer == true
      end
      local elementOwner = owner and type(owner.hero.Elements) == "table" and owner.hero.Elements or nil
      local elements = witness("elements", elementOwner ~= nil, SessionState, GameState, owner and owner.run, owner and owner.hero, CurrentHubRoom, elementOwner)
      if elements ~= nil then
        elements.supported = type(TraitElementData) == "table" and {
          Fire=TraitElementData.Fire ~= nil, Water=TraitElementData.Water ~= nil, Earth=TraitElementData.Earth ~= nil,
          Air=TraitElementData.Air ~= nil, Aether=TraitElementData.Aether ~= nil } or {}
      end
      local counters = witness("run", run ~= nil, SessionState, GameState, run, CurrentHubRoom)
      if counters ~= nil then counters.rerollsSupported = type(UpdateRerollUI) == "function" and type(ShowRerollUI) == "function" end
      -- Gold is reset with the run; do not carry a draft from a previous run/hub
      -- into a different one even when the game reuses its inventory table.
      local money = witness("money", inventory ~= nil, SessionState, inventory and inventory.gameState,
        inventory and inventory.resources, run, CurrentHubRoom)
      if money ~= nil then money.supported = type(ResourceData.Money) == "table" end
      return { session=session, hero=hero, elements=elements, run=counters, money=money, profile=profile }
    end
    local function requireCurrent(command, params)
      if type(params) ~= "table" or params.expectedMetricOwner == nil then return end
      local domain = (command == "set_resource" or command == "lock_resource") and (params.resource == "Money" and "money" or "profile")
        or (command == "set_rerolls" or command == "lock_rerolls") and "run"
        or (command == "set_element" or command == "lock_element") and "elements"
        or command == "set_stat" and sessionStats[params.stat] and "session" or "hero"
      local current = snapshot()[domain]
      if type(params.expectedMetricOwner) ~= "string" or current == nil or params.expectedMetricOwner ~= current.token then
        error("Metric owner changed before action")
      end
    end
    return { snapshot=snapshot, requireCurrent=requireCurrent, retire=retire }
  end)()
  local function economyReady()
    -- Multiplier/lock hooks are global function hooks and can be installed in
    -- the hub before a run exists. The native functions will receive a valid
    -- CurrentRun whenever the game actually awards/spends a resource.
    return resourceCatalogReady() and type(AddResource) == "function" and type(SpendResource) == "function"
  end
  local function requireResources()
    if not resourceCatalogReady() then
      error("Unsupported resource editing: resource tables unavailable")
    end
  end
  local function restoreFlag(record)
    if record and record.owner[record.key] == true then
      runtimeState.markMutation()
      record.owner[record.key] = record.previous
    end
  end
  local function acquireFlag(key)
    local record = { owner = SessionState, key = key, previous = SessionState[key] }
    runtimeState.markMutation()
    SessionState[key] = true
    return record
  end
  local function owns(name)
    local hook = M.hooks[name]
    return hook ~= nil and _G[name] == hook.wrapper and hook.ownerSession == SessionState
  end
  local function releaseHook(name)
    local hook = M.hooks[name]
    if hook and _G[name] == hook.wrapper then runtimeState.markMutation(); _G[name] = hook.original end
    M.hooks[name] = nil
  end
  local function installHook(name, body, scope)
    if owns(name) then return end
    local original = _G[name]
    local hook = { original = original }
    local ownerRun = CurrentRun
    local ownerHero = type(ownerRun) == "table" and ownerRun.Hero or nil
    local ownerSession = SessionState
    hook.ownerSession = ownerSession
    -- Run-bound hooks follow the captured Hero and its *live owner*, including
    -- a native Hub reattachment after death. A dead Hero that has not been
    -- rebound to a live unit still fails the owner guard. Global-safe hooks
    -- installed with no Hero are session-scoped. synchronize() releases and
    -- reconciles hooks when their actual owners change.
    local sessionScoped = scope == "session" or type(ownerHero) ~= "table"
    hook.scope = sessionScoped and "session" or "run"
    hook.wrapper = function(...)
      local active = not M.terminalActionUnknown and M.hooks[name] == hook and SessionState == ownerSession
      if active and not sessionScoped then
        active = CurrentRun == ownerRun and type(CurrentRun) == "table"
          and CurrentRun.Hero == ownerHero and M.runtimeOwners.hero() == ownerHero
      end
      if active then return body(original, ...) end
      return original(...)
    end
    runtimeState.markMutation()
    M.hooks[name] = hook
    _G[name] = hook.wrapper
  end
  local function refreshHealth()
    if type(UpdateHealthUI) == "function" then runtimeState.nativeMutation(UpdateHealthUI)
    elseif type(FrameState) == "table" then runtimeState.markMutation(); FrameState.RequestUpdateHealthUI = true end
  end
  local function refreshMana()
    runtimeState.nativeMutation(UpdateWeaponMana, 0, { ForceCheck = true })
    runtimeState.nativeMutation(UpdateManaMeterUI)
  end
  local function refreshMoney()
    if type(UpdateMoneyUI) == "function" then runtimeState.nativeMutation(UpdateMoneyUI, true) end
  end
  local function releaseHeroDamageRouterIfUnused()
    if not M.invincibility and not M.infiniteHealth and M.statTargets.enemyDamage == nil then releaseHook("Damage") end
  end
  local function releaseInvincibility()
    M.invincibility = false
    releaseHeroDamageRouterIfUnused()
    invincibilityProtection.release()
  end
  local function releaseHealth()
    M.infiniteHealth = false
    restoreFlag(M.deathFlag)
    M.deathFlag = nil
    releaseHook("SacrificeHealth")
    releaseHeroDamageRouterIfUnused()
  end
  local function releaseMana()
    M.infiniteMana = false
    releaseHook("ManaDelta")
    releaseHook("EmptyWeaponCharge")
  end
  local function releaseDamage()
    releaseHook("CalculateDamageMultipliers")
  end
  -- The cast gate is engine-level, not just an ActiveEffect flag.  Current
  -- game traits that turn the normal cast into a repeatable projected cast
  -- disable three cast-control effects and combine that with a small set of
  -- cast-weapon properties (notably AllowMultiFireRequest and
  -- IgnoreOwnerAttackDisabled).  Mirror only those control/cooldown properties
  -- and leave projectile/animation data untouched so ordinary casts keep their
  -- native presentation and boon interactions.
  --
  -- Cast delivery is a family, not one weapon.  The base cast is WeaponCast, but
  -- a cast-shape boon swaps the weapon that is actually fired and binds the cast
  -- control to the swapped name (PowersLogic.Setup*Cast -> SwapWeapon, then
  -- WeaponLogic.CheckSpinControl -> AddWeaponControl(castOverridden)):
  --   CastProjectileBoon (Hestia)     -> WeaponCastProjectile
  --   HadesCastProjectileBoon (Hades) -> WeaponCastProjectileHades
  --   CastAnywhereBoon (Zeus)         -> WeaponAnywhereCast
  --   CastLobBoon (Dionysus)          -> WeaponCastLob
  -- Evidence: the target build's TraitData_*.lua PreEquipWeapons /
  -- OverrideWeaponFireNames pairs and its own OnWeaponFiredFunctions.ValidWeapons
  -- list in TraitData_MetaUpgrade.lua.  The recast gate is a per-weapon engine
  -- property, so overriding only WeaponCast leaves the fired variant's own gate
  -- in force and the recast stays blocked for those shapes.
  M.castControl = (function()
    local castModel = {
      baseWeapon = "WeaponCast",
      variantWeapons = setmetatable({
        "WeaponCastProjectile", "WeaponCastProjectileHades", "WeaponAnywhereCast", "WeaponCastLob",
      }, arrayMeta),
      variantSet = {},
      overrides = {
        IgnoreOwnerAttackDisabled = true,
        Cooldown = 0,
        AllowMultiFireRequest = true,
        IgnoreForceCooldown = true,
        -- A cast weapon also has an engine-level active-projectile cap.  Removing
        -- the cooldown/control effects alone still leaves a live cast occupying
        -- that slot, so a second fire request can be rejected until the first cast
        -- dies.  Keep a generous finite cap instead of touching projectile
        -- lifetime or expiring the player's current cast; overlapping casts
        -- therefore retain their native boon/damage behavior.
        ActiveProjectileCap = 32,
      },
      propertyOrder = {
        "IgnoreOwnerAttackDisabled", "Cooldown", "AllowMultiFireRequest", "IgnoreForceCooldown", "ActiveProjectileCap",
      },
    }
    for _, weaponName in ipairs(castModel.variantWeapons) do castModel.variantSet[weaponName] = true end
    function castModel.isWeapon(weaponName)
      return weaponName == castModel.baseWeapon or castModel.variantSet[weaponName] == true
    end
    -- Resolve the weapons that currently deliver the cast.  This mirrors
    -- WeaponLogic.CheckSpinControl and is re-evaluated on every apply, so acquiring
    -- or removing a supported Cast modifier re-targets the gate without toggling
    -- the feature.  Only the bounded cast-shape family is admitted; a Spell/Hex
    -- PreEquipWeapons entry is not a cast delivery weapon.
    function castModel.effectiveWeapons(hero)
      hero = hero or (type(CurrentRun) == "table" and CurrentRun.Hero or nil)
      local active = { [castModel.baseWeapon] = true }
      if type(hero) == "table" and type(hero.Traits) == "table" then
        for _, trait in ipairs(hero.Traits) do
          if type(trait) == "table" and type(trait.PreEquipWeapons) == "table" then
            for _, equipped in ipairs(trait.PreEquipWeapons) do
              if castModel.variantSet[equipped] then active[equipped] = true end
            end
          end
        end
      end
      local resolved = setmetatable({ castModel.baseWeapon }, arrayMeta)
      for _, weaponName in ipairs(castModel.variantWeapons) do
        if active[weaponName] then resolved[#resolved + 1] = weaponName end
      end
      return resolved
    end
    -- The gate belongs to the weapon that actually fires.  A cast-family weapon
    -- that is not the current delivery shape must keep native behavior, so the
    -- property hook only protects a weapon while it is effective.
    function castModel.protects(weaponName)
      if not castModel.isWeapon(weaponName) then return false end
      for _, effectiveName in ipairs(castModel.effectiveWeapons()) do
        if effectiveName == weaponName then return true end
      end
      return false
    end
    -- The current game's projected-cast traits disable this entire trio.  Treat
    -- them as one reversible group rather than declaring success after changing
    -- only WeaponCastAttackDisable.  Every cast-shape boon in the target build
    -- declares these effects under WeaponName = "WeaponCast" (the effect stays
    -- owned by the base cast weapon even after the fired weapon is swapped), so
    -- the effect group does not follow the delivery weapon.
    local castEffectOverrides = {
      WeaponCastAttackDisable = false,
      WeaponCastSelfSlow = false,
      WeaponCastSelfSlow2 = false,
    }
    local castEffectOrder = { "WeaponCastAttackDisable", "WeaponCastSelfSlow", "WeaponCastSelfSlow2" }
    local function castEffectNaturallyActive(effectName)
      local function containsOverride(value, seen, depth)
        if type(value) ~= "table" or depth > 8 then return false end
        seen = seen or {}
        if seen[value] then return false end
        seen[value] = true
        if value.WeaponName == "WeaponCast" and value.EffectName == effectName
            and value.EffectProperty == "Active" and value.ChangeValue == false then return true end
        for _, child in pairs(value) do
          if containsOverride(child, seen, depth + 1) then return true end
        end
        return false
      end
      local hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      if type(hero) == "table" and type(hero.Traits) == "table" then
        for _, trait in ipairs(hero.Traits) do
          if containsOverride(trait, nil, 0) then return false end
          if type(TraitData) == "table" and type(trait) == "table" and type(trait.Name) == "string"
              and containsOverride(TraitData[trait.Name], nil, 0) then return false end
        end
      end
      return true
    end
    local function readCastWeaponProperty(property, hero, weaponName)
      weaponName = weaponName or castModel.baseWeapon
      hero = hero or (type(CurrentRun) == "table" and CurrentRun.Hero or nil)
      if type(hero) ~= "table" or hero.ObjectId == nil then return nil, false end
      if type(GetWeaponDataValue) == "function" then
        local ok, value = pcall(GetWeaponDataValue, { Id = hero.ObjectId, WeaponName = weaponName, Property = property })
        if ok and value ~= nil then return value, true end
      end
      -- Some engine builds do not surface every inherited Weapon property through
      -- GetWeaponDataValue until it has been overridden once. Use the canonical
      -- base weapon value as the restoration fallback instead of leaking the
      -- trainer's override after the feature is disabled.
      if type(GetBaseDataValue) == "function" then
        local ok, value = pcall(GetBaseDataValue, { Type = "Weapon", Name = weaponName, Property = property })
        if ok and value ~= nil then return value, true end
      end
      return nil, false
    end
    local function writeCastWeaponProperty(property, value, setter, hero, weaponName)
      weaponName = weaponName or castModel.baseWeapon
      setter = setter or SetWeaponProperty
      hero = hero or (type(CurrentRun) == "table" and CurrentRun.Hero or nil)
      if type(hero) ~= "table" or hero.ObjectId == nil or type(setter) ~= "function" then return false end
      -- Match ApplyWeaponPropertyChange: ordinary WeaponProperty mutations omit
      -- DataValue entirely.  Round 7 forced DataValue=false, which only touched
      -- the transient instance layer; the live build then continued reporting
      -- native Cooldown/IgnoreForceCooldown through GetWeaponDataValue.
      runtimeState.nativeMutation(setter, {
        WeaponName = weaponName, DestinationId = hero.ObjectId, Property = property,
        Value = value, ValueChangeType = "Absolute",
      })
      return true
    end
    local function writeCastEffectActive(effectName, active, setter, hero)
      setter = setter or SetEffectProperty
      hero = hero or (type(CurrentRun) == "table" and CurrentRun.Hero or nil)
      if type(hero) ~= "table" or hero.ObjectId == nil or type(setter) ~= "function" then return false end
      runtimeState.nativeMutation(setter, {
        WeaponName = "WeaponCast", EffectName = effectName,
        DestinationId = hero.ObjectId, Property = "Active",
        Value = not not active, ValueChangeType = "Absolute",
      })
      return true
    end
    function castModel.ensureWeaponRuntime(runtime, weaponName, hero)
      local weapon = runtime.weapons[weaponName]
      if weapon ~= nil then return weapon end
      weapon = { nativeProperties = {}, nativePropertyKnown = {}, applied = false }
      for _, property in ipairs(castModel.propertyOrder) do
        local value, ok = readCastWeaponProperty(property, hero, weaponName)
        if ok and value ~= nil then
          weapon.nativeProperties[property] = value
          weapon.nativePropertyKnown[property] = true
        end
      end
      runtime.weapons[weaponName] = weapon
      return weapon
    end
    local function ensureCastRuntime()
      local hero = M.runtimeOwners.hero()
      if hero == nil then return nil end
      if type(M.castRuntime) == "table" and M.castRuntime.hero == hero then return M.castRuntime end
      local runtime = {
        hero = hero, weapons = {}, appliedWeapons = {},
        nativeEffects = {}, nativeEffectKnown = {}, applied = false,
      }
      for _, effectName in ipairs(castEffectOrder) do
        runtime.nativeEffects[effectName] = castEffectNaturallyActive(effectName)
        runtime.nativeEffectKnown[effectName] = true
      end
      for _, weaponName in ipairs(castModel.effectiveWeapons(hero)) do
        castModel.ensureWeaponRuntime(runtime, weaponName, hero)
      end
      M.castRuntime = runtime
      return runtime
    end
    local function applyCastAvailability()
      if not M.instantCastCooldown or not M.runtimeOwners.heroAvailable() then return false end
      local runtime = ensureCastRuntime()
      if runtime == nil then return false end
      local weaponHook = M.hooks["SetWeaponProperty"]
      local effectHook = M.hooks["SetEffectProperty"]
      local weaponSetter = weaponHook and weaponHook.original or SetWeaponProperty
      local effectSetter = effectHook and effectHook.original or SetEffectProperty
      local applied = true
      -- Re-resolve on every apply: a Cast modifier acquired or removed since the
      -- last tick changes which weapon is fired, and the gate has to follow it.
      local effective = castModel.effectiveWeapons(runtime.hero)
      local active = {}
      for _, weaponName in ipairs(effective) do active[weaponName] = true end
      -- A delivery weapon that was replaced or removed must not keep the
      -- trainer's gate; restore the latest native value the game exposed for it.
      for weaponName in pairs(runtime.appliedWeapons) do
        if not active[weaponName] then
          local weapon = runtime.weapons[weaponName]
          if weapon ~= nil then
            for _, property in ipairs(castModel.propertyOrder) do
              if weapon.nativePropertyKnown[property] then
                if not writeCastWeaponProperty(property, weapon.nativeProperties[property], weaponSetter, runtime.hero, weaponName) then
                  applied = false
                end
              end
            end
          end
        end
      end
      for _, weaponName in ipairs(effective) do
        castModel.ensureWeaponRuntime(runtime, weaponName, runtime.hero)
        for _, property in ipairs(castModel.propertyOrder) do
          if not writeCastWeaponProperty(property, castModel.overrides[property], weaponSetter, runtime.hero, weaponName) then
            applied = false
          end
        end
      end
      runtime.appliedWeapons = active
      for _, effectName in ipairs(castEffectOrder) do
        if not writeCastEffectActive(effectName, castEffectOverrides[effectName], effectSetter, runtime.hero) then
          applied = false
        end
      end
      runtime.applied = applied
      return applied
    end
    local function releaseInstantCastCooldown()
      local runtime = M.castRuntime
      local weaponHook = M.hooks["SetWeaponProperty"]
      local effectHook = M.hooks["SetEffectProperty"]
      local weaponSetter = weaponHook and weaponHook.original or SetWeaponProperty
      local effectSetter = effectHook and effectHook.original or SetEffectProperty
      M.instantCastCooldown, M.castRuntime = false, nil
      releaseHook("SetWeaponProperty")
      releaseHook("SetEffectProperty")
      if M.terminalActionUnknown then return end
      -- Do not replay old-Hero properties into a freshly-created run.  When the
      -- user toggles the feature off in-place, however, restore the latest values
      -- the game attempted to set while the trainer was active.
      local currentHero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      if type(runtime) == "table" and runtime.hero == currentHero then
        local nativeKeepsCastOpen = not castEffectNaturallyActive("WeaponCastAttackDisable")
        -- Restore every patched cast weapon to the latest value the game exposed or
        -- attempted while the trainer was active. This is important for
        -- ActiveProjectileCap: leaving the trainer's expanded cap behind would leak
        -- behavior after the toggle is disabled, including when a native
        -- projected-cast boon is owned. Restoring per weapon also undoes a variant
        -- that was gated while a Cast modifier was equipped.
        if type(weaponSetter) == "function" then
          for weaponName, weapon in pairs(runtime.weapons or {}) do
            for _, property in ipairs(castModel.propertyOrder) do
              if weapon.nativePropertyKnown[property] then
                writeCastWeaponProperty(property, weapon.nativeProperties[property], weaponSetter, runtime.hero, weaponName)
              end
            end
          end
        end
        if type(effectSetter) == "function" then
          for _, effectName in ipairs(castEffectOrder) do
            local natural = runtime.nativeEffects[effectName]
            if nativeKeepsCastOpen and castEffectOverrides[effectName] == false then natural = false end
            if type(natural) ~= "boolean" then natural = castEffectNaturallyActive(effectName) end
            writeCastEffectActive(effectName, natural, effectSetter, runtime.hero)
          end
        end
      end
    end
    local function castWeaponGateVerified(runtime)
      local hero = M.runtimeOwners.hero()
      if type(runtime) ~= "table" or hero == nil or runtime.hero ~= hero then return false end
      for _, weaponName in ipairs(castModel.effectiveWeapons(runtime.hero)) do
        for _, property in ipairs(castModel.propertyOrder) do
          local value, ok = readCastWeaponProperty(property, runtime.hero, weaponName)
          if not ok or value ~= castModel.overrides[property] then return false end
        end
      end
      return true
    end
    local function castDiagnostics()
      local runtime = M.castRuntime
      local diagnostics = {
        method = "nativeMultiCastControlSet",
        effectHook = owns("SetEffectProperty"), weaponHook = owns("SetWeaponProperty"),
        effectOverrides = { WeaponCastAttackDisable = false, WeaponCastSelfSlow = false, WeaponCastSelfSlow2 = false },
        castVariantWeapons = castModel.variantWeapons,
      }
      if type(runtime) ~= "table" then return diagnostics end
      diagnostics.heroBound = M.runtimeOwners.heroAvailable() and runtime.hero == M.runtimeOwners.hero() or false
      diagnostics.applied = not not runtime.applied
      if not diagnostics.heroBound then
        diagnostics.weaponGateVerified = false
        return diagnostics
      end
      -- The recast decision belongs to whichever weapon actually fires, so report
      -- the resolved delivery set and each weapon's own gate instead of only the
      -- base WeaponCast.  This is the runtime evidence surface for a modified Cast
      -- shape (for example Hestia's thrown cast or Hades' attached cast).
      local effective = castModel.effectiveWeapons(runtime.hero)
      diagnostics.effectiveWeapons = effective
      local actual = {}
      for _, weaponName in ipairs(effective) do
        local values = {}
        for _, property in ipairs(castModel.propertyOrder) do
          local value, ok = readCastWeaponProperty(property, runtime.hero, weaponName)
          if ok and value ~= nil then values[property] = value end
        end
        actual[weaponName] = values
      end
      diagnostics.weaponProperties = actual
      diagnostics.weaponGateVerified = castWeaponGateVerified(runtime)
      if type(SessionMapState) == "table" then
        diagnostics.lastProjectileId = SessionMapState.LastCastProjectileId
        local tracked = 0
        local seen = {}
        if type(SessionMapState.CastAttachedProjectiles) == "table" then
          for projectileId in pairs(SessionMapState.CastAttachedProjectiles) do
            local exists = true
            if type(ProjectileExists) == "function" then
              local ok, value = pcall(ProjectileExists, { Id = projectileId })
              exists = ok and not not value
            end
            if exists then tracked = tracked + 1; seen[projectileId] = true end
          end
        end
        local lastId = SessionMapState.LastCastProjectileId
        if lastId ~= nil and not seen[lastId] and type(ProjectileExists) == "function" then
          local ok, exists = pcall(ProjectileExists, { Id = lastId })
          if ok and exists then tracked = tracked + 1 end
          diagnostics.lastProjectileExists = ok and not not exists or false
        end
        diagnostics.activeTrackedCasts = tracked
      end
      return diagnostics
    end
    local function installInstantCastCooldown()
      requireFunctions("cast always available", { "SetEffectProperty", "SetWeaponProperty", "GetWeaponDataValue" })
      M.instantCastCooldown = true
      local runtime = ensureCastRuntime()
      if runtime == nil then error("Unable to initialize cast delivery runtime") end
      if not owns("SetWeaponProperty") then
        installHook("SetWeaponProperty", function(original, args, ...)
          if M.instantCastCooldown and type(args) == "table" and castModel.protects(args.WeaponName)
              and castModel.overrides[args.Property] ~= nil
              and (args.DestinationId == nil or args.DestinationId == CurrentRun.Hero.ObjectId) then
            local current = ensureCastRuntime()
            if current then
              local weapon = castModel.ensureWeaponRuntime(current, args.WeaponName, CurrentRun.Hero)
              weapon.nativeProperties[args.Property] = args.Value
              weapon.nativePropertyKnown[args.Property] = args.Value ~= nil
            end
            local protected = {}
            for key, value in pairs(args) do protected[key] = value end
            protected.DestinationId = CurrentRun.Hero.ObjectId
            protected.Value = castModel.overrides[args.Property]
            protected.ValueChangeType = "Absolute"
            -- Preserve the caller's DataValue mode.  Native trait property
            -- changes omit it; injecting false here prevented the engine-level
            -- cast gate from actually changing in revision 13.
            return original(protected, ...)
          end
          return original(args, ...)
        end)
      end
      if not owns("SetEffectProperty") then
        installHook("SetEffectProperty", function(original, args, ...)
          if M.instantCastCooldown and type(args) == "table"
              and args.WeaponName == "WeaponCast" and castEffectOverrides[args.EffectName] ~= nil
              and args.Property == "Active"
              and (args.DestinationId == nil or args.DestinationId == CurrentRun.Hero.ObjectId) then
            local current = ensureCastRuntime()
            if current and type(args.Value) == "boolean" then
              current.nativeEffects[args.EffectName] = args.Value
              current.nativeEffectKnown[args.EffectName] = true
            end
            local protected = {}
            for key, value in pairs(args) do protected[key] = value end
            protected.DestinationId = CurrentRun.Hero.ObjectId
            protected.Value = castEffectOverrides[args.EffectName]
            protected.ValueChangeType = "Absolute"
            return original(protected, ...)
          end
          return original(args, ...)
        end)
      end
      if not applyCastAvailability() then error("Unable to arm cast delivery multi-fire path") end
    end
    local function active(hero)
      return M.instantCastCooldown and owns("SetEffectProperty") and owns("SetWeaponProperty")
        and type(M.castRuntime) == "table" and M.castRuntime.hero == hero
        and M.castRuntime.applied and castWeaponGateVerified(M.castRuntime)
    end
    return {
      install = installInstantCastCooldown,
      release = releaseInstantCastCooldown,
      apply = applyCastAvailability,
      diagnostics = castDiagnostics,
      active = active,
    }
  end)()
  local function releaseHex()
    M.hexAlwaysReady = false
    releaseHook("SpellFire")
    releaseHook("SpellPotion")
  end
  local function releaseAmmo()
    M.infiniteAmmo = false
    releaseHook("UpdateWeaponAmmo")
  end
  local function releaseMiniGames()
    M.autoMiniGames = false
    releaseHook("WaitForFishingInput")
    releaseHook("ExorcismSequence")
  end
  local function releaseBoonRarity()
    M.boonRarityEnabled = false
    releaseHook("SetTraitsOnLoot")
  end
  local function releaseOccurrenceRouting()
    releaseHook("ChooseNextRoomData")
    releaseHook("IsRoomForced")
    releaseHook("IsEncounterForced")
    releaseHook("ChooseEncounter")
    releaseHook("IsEncounterEligible")
    releaseHook("IsRoomEligible")
    releaseHook("ChooseRoomReward")
    releaseHook("GetRandomValue")
    if M.occurrenceRouting then
      for _, name in ipairs(M.occurrenceRouting.realizationHooks) do releaseHook(name) end
    end
    releaseHook("StartRoom")
  end
  local function releaseEconomyRuntime()
    M.infiniteMoney, M.moneyMultiplierEnabled, M.resourceMultiplierEnabled = false, false, false
    releaseHook("AddResource")
    releaseHook("SpendResource")
  end
  local function releaseRerollsRuntime()
    M.infiniteRerolls = false
    M.rerollCurrency.release()
  end
  -- DodgeChance is an engine LifeProperty.  Current game scripts always target
  -- the hero explicitly when writing it; omitting DestinationId is accepted by
  -- Lua but is a no-op in the live build.
  local function originalHeroTraitValue(valueName, args)
    local getter = GetTotalHeroTraitValue
    local hook = M.hooks["GetTotalHeroTraitValue"]
    if hook and GetTotalHeroTraitValue == hook.wrapper then getter = hook.original end
    if type(getter) ~= "function" then return nil end
    local ok, value = pcall(getter, valueName, args)
    return ok and finite(value) and value or nil
  end
  local function getDodgeRaw(hero)
    if type(hero) ~= "table" or hero.ObjectId == nil then return nil end
    return originalHeroTraitValue("DodgeChance")
  end
  local function setDodgeRaw(hero, value)
    if type(hero) ~= "table" or hero.ObjectId == nil or not finite(value) or type(SetLifeProperty) ~= "function" then return false end
    M.dodgeInternalWrite = true
    local ok, message = pcall(runtimeState.nativeMutation, SetLifeProperty, {
      DestinationId = hero.ObjectId, Property = "DodgeChance", Value = value, DataValue = false,
    })
    M.dodgeInternalWrite = false
    if not ok then error(message) end
    return ok
  end
  local function ensureStatTraitValueRouter()
    requireFunctions("stat trait value routing", { "GetTotalHeroTraitValue" })
    if owns("GetTotalHeroTraitValue") then return end
    installHook("GetTotalHeroTraitValue", function(original, valueName, args, ...)
      if M.statTargets.dodge ~= nil and valueName == "DodgeChance" then
        return math.max(0, math.min(1, M.statTargets.dodge / 100))
      end
      if M.statTargets.crit ~= nil and valueName == "OutgoingUnmodifiedCritBonus" then return 0 end
      if valueName == "EnemyProjectileSpeedMultiplier" and M.statRuntime.enemyProjectileSpeed ~= nil
          and args and args.IsMultiplier and (args.Hero == nil or args.Hero == M.runtimeOwners.hero()) then
        return M.statRuntime.enemyProjectileSpeed / 100
      end
      if valueName == "CastDurationMultiplier" and args and args.IsMultiplier
          and (args.Hero == nil or args.Hero == M.runtimeOwners.hero()) then
        local multiplier = M.castStats.durationMultiplier()
        if multiplier ~= nil then return multiplier end
      end
      return original(valueName, args, ...)
    end)
  end
  local function releaseStatTraitValueRouterIfUnused(force)
    if force or (M.statTargets.dodge == nil and M.statTargets.crit == nil and M.statRuntime.castDuration == nil
        and M.statRuntime.enemyProjectileSpeed == nil) then
      releaseHook("GetTotalHeroTraitValue")
    end
  end
  local function releaseGraspLock()
    local wasActive = M.statRuntime.grasp
    M.statRuntime.grasp = false
    releaseHook("GetMaxMetaUpgradeCost")
    if wasActive and not M.terminalActionUnknown and type(GetMaxMetaUpgradeCost) == "function" then
      runtimeState.nativeMutation(GetMaxMetaUpgradeCost)
    end
  end
  local function releaseCritLock()
    M.statRuntime.crit = false
    releaseHook("CalculateCritChance")
    releaseStatTraitValueRouterIfUnused(false)
  end
  local function releaseDodgeLock()
    local runtime = M.statRuntime.dodge
    M.statRuntime.dodge = nil
    releaseHook("SetLifeProperty")
    releaseStatTraitValueRouterIfUnused(false)
    if not M.terminalActionUnknown and type(runtime) == "table" and runtime.hero
        and runtime.hero == (CurrentRun and CurrentRun.Hero) then
      local natural = getDodgeRaw(runtime.hero)
      if not finite(natural) then natural = runtime.natural end
      if finite(natural) then setDodgeRaw(runtime.hero, natural) end
    end
  end

  local function releaseEnemyDamageLock()
    M.statRuntime.enemyDamage = false
    releaseHeroDamageRouterIfUnused()
  end
  local function enemyHealthRuntime()
    local runtime = M.statRuntime.enemyHealth
    if type(runtime) ~= "table" then
      runtime = { factor = 1, records = {} }
      M.statRuntime.enemyHealth = runtime
    end
    return runtime
  end
  local function enemyUnitEligible(unit)
    if type(unit) ~= "table" or unit == (CurrentRun and CurrentRun.Hero) or unit.ObjectId == nil or unit.IsDead then return false end
    if type(ActiveEnemies) == "table" and ActiveEnemies[unit.ObjectId] ~= nil then return true end
    return unit.IsBoss == true or unit.RequiredKill == true
  end
  local function rescaleEnemyHealthUnit(unit, newFactor)
    if not enemyUnitEligible(unit) or not finite(newFactor) or newFactor <= 0 then return false end
    local runtime = enemyHealthRuntime()
    local id = unit.ObjectId
    local record = runtime.records[id]
    local oldFactor = type(record) == "table" and record.factor or 1
    if not finite(oldFactor) or oldFactor <= 0 then oldFactor = 1 end
    if math.abs(oldFactor - newFactor) < 0.000001 then
      runtime.records[id] = { unit = unit, factor = newFactor }
      return true
    end
    local oldMax = unit.MaxHealth
    if not finite(oldMax) or oldMax <= 0 then return false end
    local health = finite(unit.Health) and unit.Health or oldMax
    local ratio = math.max(0, math.min(1, health / oldMax))
    local baseMax = oldMax / oldFactor
    local newMax = math.max(1, baseMax * newFactor)
    runtimeState.markMutation()
    unit.MaxHealth = newMax
    unit.Health = math.max(0, math.min(newMax, newMax * ratio))
    if math.abs(newFactor - 1) < 0.000001 then runtime.records[id] = nil
    else runtime.records[id] = { unit = unit, factor = newFactor } end
    return true
  end
  local function applyEnemyHealthToActive(factor)
    if type(ActiveEnemies) ~= "table" then return end
    for _, unit in pairs(ActiveEnemies) do if type(unit) == "table" then rescaleEnemyHealthUnit(unit, factor) end end
  end
  local function releaseEnemyHealthLock()
    local runtime = M.statRuntime.enemyHealth
    if type(runtime) == "table" and type(runtime.records) == "table" then
      local records = {}
      for id, record in pairs(runtime.records) do records[id] = record end
      for _, record in pairs(records) do
        if type(record) == "table" and type(record.unit) == "table" and not record.unit.IsDead then rescaleEnemyHealthUnit(record.unit, 1) end
      end
    end
    M.statRuntime.enemyHealth = nil
    releaseHook("SetupUnit")
  end
  local function installEnemyHealthLock()
    requireFunctions("enemy health multiplier", { "SetupUnit" })
    local target = M.statTargets.enemyHealth
    if not finite(target) then return end
    local factor = target / 100
    local runtime = enemyHealthRuntime()
    if not owns("SetupUnit") then
      installHook("SetupUnit", function(original, unit, currentRun, args, ...)
        local result = original(unit, currentRun, args, ...)
        if M.statTargets.enemyHealth ~= nil and enemyUnitEligible(unit) then rescaleEnemyHealthUnit(unit, M.statTargets.enemyHealth / 100) end
        return result
      end)
    end
    applyEnemyHealthToActive(factor)
    runtime.factor = factor
  end

  runtimeConfig.trainerChargeSpeedName = "MacGamingTrainerChargeSpeed"
  local function releaseChargeSpeedLock()
    local applied = M.statRuntime.chargeSpeed
    M.statRuntime.chargeSpeed = nil
    if not M.terminalActionUnknown and finite(applied) and type(RemovePlayerAttackSpecialChargeSpeed) == "function" then
      runtimeState.nativeMutation(RemovePlayerAttackSpecialChargeSpeed, runtimeConfig.trainerChargeSpeedName, applied)
    end
  end
  local function installChargeSpeedLock()
    requireFunctions("charge speed lock", { "SetPlayerAttackSpecialChargeSpeed", "RemovePlayerAttackSpecialChargeSpeed" })
    local target = M.statTargets.chargeSpeed
    if not finite(target) then return end
    local multiplier = target / 100
    if M.statRuntime.chargeSpeed == multiplier then return end
    releaseChargeSpeedLock()
    runtimeState.nativeMutation(SetPlayerAttackSpecialChargeSpeed, runtimeConfig.trainerChargeSpeedName, multiplier)
    M.statRuntime.chargeSpeed = multiplier
  end

  -- Speed controls deliberately reuse the same property families as the game:
  -- Unit.Speed for ordinary movement, WeaponSprint SelfVelocity/Cap for sprint,
  -- and each weapon's native SpeedPropertyChanges for attack cadence.  The
  -- trainer applies a reversible multiplier layer instead of overwriting data
  -- tables, so ordinary boons/aspects can continue to stack underneath it.
  local function currentMoveSpeedPercent(hero)
    if type(hero) ~= "table" or hero.ObjectId == nil or type(GetBaseDataValue) ~= "function" or type(GetUnitDataValue) ~= "function" then return nil end
    local okBase, base = pcall(GetBaseDataValue, { Type = "Unit", Name = "_PlayerUnit", Property = "Speed" })
    local okCurrent, current = pcall(GetUnitDataValue, { Id = hero.ObjectId, Property = "Speed" })
    if okBase and okCurrent and finite(base) and base > 0 and finite(current) then return current / base * 100 end
    return nil
  end
  local function currentWeaponVelocityPercent(hero, weaponName)
    if type(hero) ~= "table" or hero.ObjectId == nil or type(GetBaseDataValue) ~= "function" or type(GetWeaponDataValue) ~= "function" then return nil end
    local okBase, base = pcall(GetBaseDataValue, { Type = "Weapon", Name = weaponName, Property = "SelfVelocity" })
    local okCurrent, current = pcall(GetWeaponDataValue, { Id = hero.ObjectId, WeaponName = weaponName, Property = "SelfVelocity" })
    if okBase and okCurrent and finite(base) and base > 0 and finite(current) then return current / base * 100 end
    return nil
  end
  local function currentSprintSpeedPercent(hero) return currentWeaponVelocityPercent(hero, "WeaponSprint") end
  local function currentDashSpeedPercent(hero) return currentWeaponVelocityPercent(hero, "WeaponBlink") end
  local function firstPrimarySecondaryWeapon(hero)
    if type(hero) ~= "table" or type(hero.Weapons) ~= "table" then return nil end
    if type(GetEquippedWeapon) == "function" then
      local ok, name = pcall(GetEquippedWeapon)
      if ok and type(name) == "string" then return name end
    end
    local lookup = type(WeaponSetLookups) == "table" and WeaponSetLookups.HeroPrimarySecondaryWeapons or nil
    for name in pairs(hero.Weapons) do
      if type(name) == "string" and (type(lookup) ~= "table" or lookup[name]) then return name end
    end
    return nil
  end
  local function currentAttackSpeedPercent(hero)
    if type(GetLuaWeaponSpeedMultiplier) ~= "function" then return nil end
    local weaponName = firstPrimarySecondaryWeapon(hero)
    if not weaponName then return nil end
    local ok, timeMultiplier = pcall(GetLuaWeaponSpeedMultiplier, weaponName)
    if ok and finite(timeMultiplier) and timeMultiplier > 0 then return 100 / timeMultiplier end
    return nil
  end
  local function releaseMoveSpeedLock()
    local runtime = M.statRuntime.moveSpeed
    M.statRuntime.moveSpeed = nil
    if not M.terminalActionUnknown and type(runtime) == "table" and runtime.hero == (CurrentRun and CurrentRun.Hero)
        and finite(runtime.factor) and runtime.factor > 0 and type(SetUnitProperty) == "function" then
      runtimeState.nativeMutation(SetUnitProperty, { DestinationId = runtime.hero.ObjectId, Property = "Speed", Value = 1 / runtime.factor, ValueChangeType = "Multiply" })
    end
  end
  local function installMoveSpeedLock()
    requireFunctions("move speed lock", { "SetUnitProperty" })
    local target = M.statTargets.moveSpeed
    if not finite(target) then return end
    local hero = CurrentRun.Hero
    local factor = target / 100
    local runtime = M.statRuntime.moveSpeed
    if type(runtime) == "table" and runtime.hero == hero and math.abs((runtime.factor or 0) - factor) < 0.000001 then return end
    releaseMoveSpeedLock()
    runtimeState.nativeMutation(SetUnitProperty, { DestinationId = hero.ObjectId, Property = "Speed", Value = factor, ValueChangeType = "Multiply" })
    M.statRuntime.moveSpeed = { hero = hero, factor = factor }
  end
  local function releaseWeaponVelocityLock(stat, weaponName)
    local runtime = M.statRuntime[stat]
    M.statRuntime[stat] = nil
    if not M.terminalActionUnknown and type(runtime) == "table" and runtime.hero == (CurrentRun and CurrentRun.Hero)
        and finite(runtime.factor) and runtime.factor > 0 and type(SetWeaponProperty) == "function" then
      for _, property in ipairs({ "SelfVelocity", "SelfVelocityCap" }) do
        runtimeState.nativeMutation(SetWeaponProperty, { WeaponName = weaponName, DestinationId = runtime.hero.ObjectId,
          Property = property, Value = 1 / runtime.factor, ValueChangeType = "Multiply" })
      end
    end
  end
  local function installWeaponVelocityLock(stat, weaponName, label)
    requireFunctions(label .. " lock", { "SetWeaponProperty" })
    local target = M.statTargets[stat]
    if not finite(target) then return end
    local hero = CurrentRun.Hero
    local factor = target / 100
    local runtime = M.statRuntime[stat]
    if type(runtime) == "table" and runtime.hero == hero and math.abs((runtime.factor or 0) - factor) < 0.000001 then return end
    releaseWeaponVelocityLock(stat, weaponName)
    for _, property in ipairs({ "SelfVelocity", "SelfVelocityCap" }) do
      runtimeState.nativeMutation(SetWeaponProperty, { WeaponName = weaponName, DestinationId = hero.ObjectId,
        Property = property, Value = factor, ValueChangeType = "Multiply" })
    end
    M.statRuntime[stat] = { hero = hero, factor = factor }
  end
  local function releaseSprintSpeedLock() releaseWeaponVelocityLock("sprintSpeed", "WeaponSprint") end
  local function installSprintSpeedLock() installWeaponVelocityLock("sprintSpeed", "WeaponSprint", "sprint speed") end
  local function releaseDashSpeedLock() releaseWeaponVelocityLock("dashSpeed", "WeaponBlink") end
  local function installDashSpeedLock() installWeaponVelocityLock("dashSpeed", "WeaponBlink", "dash speed") end
  local function shallowCopy(source)
    local copy = {}
    if type(source) == "table" then for key, value in pairs(source) do copy[key] = value end end
    return copy
  end
  local function buildAttackSpeedChanges(timeFactor)
    local changes = setmetatable({}, arrayMeta)
    local weaponNames = type(WeaponSets) == "table" and WeaponSets.HeroPrimarySecondaryWeapons or nil
    local defaultChanges = type(WeaponData) == "table" and type(WeaponData.DefaultWeaponValues) == "table"
      and WeaponData.DefaultWeaponValues.DefaultSpeedPropertyChanges or nil
    if type(weaponNames) ~= "table" or type(defaultChanges) ~= "table" then return changes end
    for _, weaponName in pairs(weaponNames) do
      if type(weaponName) == "string" then
        local definitions = type(WeaponData[weaponName]) == "table" and WeaponData[weaponName].SpeedPropertyChanges or nil
        if type(definitions) ~= "table" then definitions = defaultChanges end
        for _, definition in pairs(definitions) do
          if type(definition) == "table" then
            local change = shallowCopy(definition)
            change.WeaponNames = nil
            change.WeaponName = weaponName
            change.ChangeType = "Multiply"
            change.ChangeValue = timeFactor
            if change.InvertSource then change.ChangeValue = 1 / change.ChangeValue end
            change.SpeedPropertyChanges = nil
            changes[#changes + 1] = change
          end
        end
      end
    end
    return changes
  end
  local function releaseAttackSpeedLock()
    local runtime = M.statRuntime.attackSpeed
    M.statRuntime.attackSpeed = nil
    if not M.terminalActionUnknown and type(runtime) == "table" and runtime.hero == (CurrentRun and CurrentRun.Hero)
        and type(runtime.changes) == "table" and type(ApplyUnitPropertyChanges) == "function" then
      runtimeState.nativeMutation(ApplyUnitPropertyChanges, runtime.hero, runtime.changes, true, true)
    end
  end
  local function installAttackSpeedLock()
    requireFunctions("attack speed lock", { "ApplyUnitPropertyChanges" })
    local target = M.statTargets.attackSpeed
    if not finite(target) then return end
    if type(WeaponData) ~= "table" or type(WeaponSets) ~= "table" or type(WeaponSets.HeroPrimarySecondaryWeapons) ~= "table" then
      error("Unsupported attack speed lock: weapon speed tables unavailable")
    end
    local hero = CurrentRun.Hero
    local timeFactor = 100 / target
    local runtime = M.statRuntime.attackSpeed
    if type(runtime) == "table" and runtime.hero == hero and math.abs((runtime.timeFactor or 0) - timeFactor) < 0.000001 then return end
    releaseAttackSpeedLock()
    local changes = buildAttackSpeedChanges(timeFactor)
    if #changes == 0 then error("Unsupported attack speed lock: no speed property changes") end
    runtimeState.nativeMutation(ApplyUnitPropertyChanges, hero, changes, true, false)
    M.statRuntime.attackSpeed = { hero = hero, timeFactor = timeFactor, changes = changes }
  end
  runtimeConfig.trainerManaRegenSource = "MacGamingTrainerManaRegen"
  local function currentTrainerManaRegen(hero)
    if type(hero) ~= "table" or type(hero.ManaRegenSources) ~= "table" then return nil end
    local source = hero.ManaRegenSources[runtimeConfig.trainerManaRegenSource]
    return type(source) == "table" and finite(source.Value) and source.Value or 0
  end
  local function releaseManaRegenLock()
    local runtime = M.statRuntime.manaRegen
    M.statRuntime.manaRegen = nil
    if type(runtime) == "table" and type(runtime.hero) == "table" and type(runtime.hero.ManaRegenSources) == "table" then
      runtimeState.markMutation()
      if runtime.previous ~= nil then runtime.hero.ManaRegenSources[runtimeConfig.trainerManaRegenSource] = runtime.previous
      else runtime.hero.ManaRegenSources[runtimeConfig.trainerManaRegenSource] = nil end
    end
  end
  local function installManaRegenLock()
    local target = M.statTargets.manaRegen
    if not finite(target) then return end
    local hero = CurrentRun.Hero
    if type(hero.ManaRegenSources) ~= "table" then error("Unsupported mana regen lock: ManaRegenSources unavailable") end
    local runtime = M.statRuntime.manaRegen
    if type(runtime) == "table" and runtime.hero == hero and runtime.value == target then return end
    releaseManaRegenLock()
    local previous = hero.ManaRegenSources[runtimeConfig.trainerManaRegenSource]
    runtimeState.markMutation()
    hero.ManaRegenSources[runtimeConfig.trainerManaRegenSource] = { Value = target, ShowManaRegen = true }
    M.statRuntime.manaRegen = { hero = hero, previous = previous, value = target }
    if type(ManaRegen) == "function" and type(thread) == "function" then runtimeState.nativeMutation(thread, ManaRegen) end
  end

  M.castStats = (function()
    local durationProperties = { "FuseStart", "Fuse" }
    local radiusFunctions = { "GetBaseDataValue", "GetProjectileDataValue", "SetProjectileProperty",
      "GetDerivedPropertyChangeValues", "ApplyProjectilePropertyChanges", "CreateProjectileFromUnit" }
    local durationFunctions = { "GetBaseDataValue", "GetProjectileDataValue", "SetProjectileProperty",
      "GetTotalHeroTraitValue", "GetDerivedPropertyChangeValues", "ApplyProjectilePropertyChanges" }
    local function available()
      local hero = M.runtimeOwners.hero()
      return hero ~= nil and type(MapState) == "table" and type(MapState.EquippedWeapons) == "table"
        and MapState.EquippedWeapons.WeaponCast == true
    end
    local function projectileChangesAvailable()
      return available() and type(SessionState) == "table" and type(SessionState.PropertyChangeList) == "table"
        and type(SessionState.PropertyChangeList.ProjectileChanges) == "table"
    end
    local function sameCastOwner(record)
      local hero = M.runtimeOwners.hero()
      return record ~= nil and hero ~= nil and record.hero == hero and hero.ObjectId == record.objectId
        and record.map == MapState and record.session == SessionState and record.run == CurrentRun
    end
    local function baseFuse(property)
      return GetBaseDataValue({ Type = "Projectile", Name = "ProjectileCast", Property = property })
    end
    local function readFuse(hero, property)
      return GetProjectileDataValue({ Id = hero.ObjectId, WeaponName = "WeaponCast", Property = property })
    end
    local function fuseMatches(value, seconds)
      return finite(value) and math.abs(value - seconds) <= 0.00001
    end
    local function writeFuse(hero, property, seconds)
      if not fuseMatches(readFuse(hero, property), seconds) then
        runtimeState.nativeMutation(SetProjectileProperty, {
          DestinationId = hero.ObjectId, WeaponName = "WeaponCast", Property = property,
          Value = seconds, ValueChangeType = "Absolute",
        })
      end
    end
    local function baseRadius()
      return GetBaseDataValue({ Type = "Projectile", Name = "ProjectileCast", Property = "DamageRadius" })
    end
    local function readRadius(hero)
      return GetProjectileDataValue({ Id = hero.ObjectId, WeaponName = "WeaponCast", Property = "DamageRadius" })
    end
    local function hestiaProjectileArgs(args, hero)
      local record = M.statRuntime.castRadius
      if not sameCastOwner(record) or hero ~= record.hero or type(args) ~= "table"
          or args.Name ~= "HestiaSprintDefense" or args.Id ~= record.objectId then return args end
      local dataProperties = type(args.DataProperties) == "table" and args.DataProperties or {}
      local nativeRadius = dataProperties.DamageRadius
      if not finite(nativeRadius) then
        nativeRadius = GetBaseDataValue({
          Type = "Projectile", Name = "HestiaSprintDefense", Property = "DamageRadius",
        })
      end
      if not finite(nativeRadius) or nativeRadius <= 0 then
        error("Hestia cast-defense base radius is unavailable")
      end
      local replacement = shallowCopy(args)
      local adjustedProperties = shallowCopy(dataProperties)
      adjustedProperties.DamageRadius = nativeRadius * record.target / 100
      replacement.DataProperties = adjustedProperties
      return replacement
    end
    local function radiusMatches(value, expected)
      return finite(value) and finite(expected)
        and math.abs(value - expected) <= math.max(0.00001, math.abs(expected) * 0.000001)
    end
    local function writeRadius(hero, radius)
      if not radiusMatches(readRadius(hero), radius) then
        runtimeState.nativeMutation(SetProjectileProperty, {
          DestinationId = hero.ObjectId, WeaponName = "WeaponCast", Property = "DamageRadius",
          Value = radius, ValueChangeType = "Absolute",
        })
      end
    end
    local function installDerivedPropertyChanges()
      installHook("GetDerivedPropertyChangeValues", function(original, args, ...)
        local derived = original(args, ...)
        if not args or args.Type ~= "Projectile" or args.WeaponName ~= "WeaponCast"
            or args.ProjectileName ~= "ProjectileCast" then return derived end
        local radiusRecord = M.statRuntime.castRadius
        local durationRecord = M.statRuntime.castDuration
        local radiusOwned, durationOwned = sameCastOwner(radiusRecord), sameCastOwner(durationRecord)
        if not radiusOwned and not durationOwned then return derived end
        if type(derived) ~= "table" then return derived end
        if type(derived.PropertyChanges) ~= "table" then derived.PropertyChanges = {} end
        if radiusOwned then
          -- Familiar Cast creates ProjectileCast from derived properties rather
          -- than firing WeaponCast. Apply the same base-size factor there.
          local nativeRadius = derived.PropertyChanges.DamageRadius
          if not finite(nativeRadius) or radiusMatches(nativeRadius, radiusRecord.appliedRadius) then
            nativeRadius = radiusRecord.baseRadius or baseRadius()
          end
          if finite(nativeRadius) and nativeRadius > 0 then
            radiusRecord.baseRadius = nativeRadius
            derived.PropertyChanges.DamageRadius = nativeRadius * radiusRecord.target / 100
          end
        end
        if durationOwned then
          for _, property in ipairs(durationProperties) do
            derived.PropertyChanges[property] = durationRecord.seconds
          end
        end
        return derived
      end)
    end
    local function releaseDerivedPropertyChangesIfUnused()
      if M.statRuntime.castRadius == nil and M.statRuntime.castDuration == nil then
        releaseHook("GetDerivedPropertyChangeValues")
      end
    end
    local function radiusSupported()
      return M.nativeFunctionsAvailable(radiusFunctions)
    end
    local function radiusAvailable()
      return projectileChangesAvailable()
    end
    local function radiusActive()
      local record = M.statRuntime.castRadius
      return sameCastOwner(record) and record.target == M.statTargets.castRadius and radiusAvailable()
        and owns("ApplyProjectilePropertyChanges") and owns("GetDerivedPropertyChangeValues")
        and radiusMatches(readRadius(record.hero), record.appliedRadius)
    end
    local function radiusValue(hero, support)
      if not support.castRadius or not radiusAvailable() then return nil end
      local base, current = baseRadius(), readRadius(hero)
      if not finite(base) or base <= 0 or not finite(current) then return nil end
      return current / base * 100
    end
    local function applyRadius(record, base)
      local nativeBase = base or readRadius(record.hero)
      if not finite(nativeBase) or nativeBase <= 0 then error("Cast projectile base radius is unavailable") end
      record.baseRadius = nativeBase
      local applied = nativeBase * record.target / 100
      writeRadius(record.hero, applied)
      record.appliedRadius = applied
    end
    local function installRadius()
      local hero, target = M.runtimeOwners.hero(), M.statTargets.castRadius
      local record = M.statRuntime.castRadius
      if sameCastOwner(record) and record.target == target and radiusActive() then return end
      local vanillaBase = baseRadius()
      if not finite(vanillaBase) or vanillaBase <= 0 then error("Cast projectile base radius is unavailable") end
      local hestiaBase = GetBaseDataValue({
        Type = "Projectile", Name = "HestiaSprintDefense", Property = "DamageRadius",
      })
      if not finite(hestiaBase) or hestiaBase <= 0 then error("Hestia cast-defense base radius is unavailable") end
      local current = readRadius(hero)
      local base = current
      if sameCastOwner(record) and radiusMatches(current, record.appliedRadius) then base = record.baseRadius end
      if not finite(base) or base <= 0 then error("Cast projectile base radius is unavailable") end
      M.ensureProjectilePropertyRefresh()
      installDerivedPropertyChanges()
      record = { hero = hero, objectId = hero.ObjectId, run = CurrentRun, map = MapState, session = SessionState,
        target = target, baseRadius = base }
      M.statRuntime.castRadius = record
      M.weaponStats.installIndependentWeaponProjectiles()
      applyRadius(record, base)
      if not radiusActive() then error("Equipped cast did not accept its base size") end
    end
    local function prepareRadiusForRebuild(names)
      local record = M.statRuntime.castRadius
      if (names == nil or names.WeaponCast) and sameCastOwner(record) and radiusAvailable() then
        -- Give the native rebuild its unscaled input so repeated recalculation
        -- cannot compound the trainer multiplier.
        writeRadius(record.hero, record.baseRadius)
      end
    end
    local function refreshRadius(names)
      local record = M.statRuntime.castRadius
      if (names == nil or names.WeaponCast) and sameCastOwner(record) and radiusAvailable() then
        -- ApplyProjectilePropertyChanges has now produced the current native
        -- projectile value, including any boon-driven property changes.
        applyRadius(record, readRadius(record.hero))
      end
    end
    local function releaseRadius()
      local record = M.statRuntime.castRadius
      if record == nil then return end
      M.statRuntime.castRadius = nil
      M.releaseProjectilePropertyRefreshIfUnused()
      M.weaponStats.releaseIndependentWeaponProjectilesIfUnused()
      releaseDerivedPropertyChangesIfUnused()
      if M.terminalActionUnknown or not sameCastOwner(record) or not radiusAvailable() then return end
      -- Clear the temporary multiplier before asking the native derivation
      -- path for its current result, avoiding ambiguity with the locked value.
      writeRadius(record.hero, record.baseRadius)
      if radiusSupported() then
        local derived = GetDerivedPropertyChangeValues({
          Type = "Projectile", WeaponName = "WeaponCast", ProjectileName = "ProjectileCast",
        })
        local changes = type(derived) == "table" and type(derived.PropertyChanges) == "table"
          and derived.PropertyChanges or {}
        local restored = changes.DamageRadius
        if not finite(restored) then restored = record.baseRadius or baseRadius() end
        if finite(restored) and restored > 0 then writeRadius(record.hero, restored) end
      end
    end
    local function durationSupported()
      return M.nativeFunctionsAvailable(durationFunctions)
    end
    local function durationAvailable()
      return projectileChangesAvailable()
    end
    local function durationMultiplier()
      local record = M.statRuntime.castDuration
      if sameCastOwner(record) and available() then return record.seconds / record.baseSeconds end
    end
    local function durationActive(hero, value)
      local record = M.statRuntime.castDuration
      return sameCastOwner(record) and durationAvailable() and owns("ApplyProjectilePropertyChanges")
        and owns("GetDerivedPropertyChangeValues") and fuseMatches(value, record.seconds)
        and fuseMatches(readFuse(hero, "Fuse"), record.seconds)
    end
    local function durationValue(hero, support)
      if support.castDuration and durationAvailable() then return readFuse(hero, "FuseStart") end
    end
    local function applyDuration(record)
      for _, property in ipairs(durationProperties) do writeFuse(record.hero, property, record.seconds) end
    end
    local function installDuration()
      local hero, seconds = M.runtimeOwners.hero(), M.statTargets.castDuration
      local record = M.statRuntime.castDuration
      if sameCastOwner(record) and record.seconds == seconds and owns("ApplyProjectilePropertyChanges")
          and owns("GetDerivedPropertyChangeValues") and owns("GetTotalHeroTraitValue") then return end
      local baseSeconds = baseFuse("FuseStart")
      if not finite(baseSeconds) or baseSeconds <= 0 then error("Cast projectile fuse is unavailable") end
      -- Winner's Circle changes both engine fuses and the Lua timing multiplier.
      -- Reapply after native trait recalculation resets the equipped weapon.
      M.ensureProjectilePropertyRefresh()
      installDerivedPropertyChanges()
      -- Familiar Cast creates ProjectileCast directly from the game's derived
      -- projectile properties instead of firing the equipped weapon.
      ensureStatTraitValueRouter()
      record = { hero = hero, objectId = hero.ObjectId, run = CurrentRun, map = MapState,
        session = SessionState, seconds = seconds, baseSeconds = baseSeconds }
      M.statRuntime.castDuration = record
      applyDuration(record)
      if not durationActive(hero, readFuse(hero, "FuseStart")) then
        error("The equipped cast did not accept its fuse duration")
      end
    end
    local function releaseDuration()
      local record = M.statRuntime.castDuration
      M.statRuntime.castDuration = nil
      M.releaseProjectilePropertyRefreshIfUnused()
      releaseDerivedPropertyChangesIfUnused()
      releaseStatTraitValueRouterIfUnused(false)
      if not M.terminalActionUnknown and sameCastOwner(record) and durationAvailable() and durationSupported() then
        -- Restore the current trait result, including any changes made while
        -- locked. A snapshot from before locking could have stale boon values.
        local derived = GetDerivedPropertyChangeValues({
          Type = "Projectile", WeaponName = "WeaponCast", ProjectileName = "ProjectileCast",
        })
        local changes = type(derived) == "table" and type(derived.PropertyChanges) == "table"
          and derived.PropertyChanges or {}
        for _, property in ipairs(durationProperties) do
          local restored = changes[property] or baseFuse(property)
          if finite(restored) then writeFuse(record.hero, property, restored) end
        end
      end
    end
    return {
      available = available,
      radiusSupported = radiusSupported, radiusAvailable = radiusAvailable, radiusValue = radiusValue,
      radiusActive = radiusActive, installRadius = installRadius, releaseRadius = releaseRadius,
      durationSupported = durationSupported, durationAvailable = durationAvailable, durationValue = durationValue,
      durationMultiplier = durationMultiplier, durationActive = durationActive,
      installDuration = installDuration, releaseDuration = releaseDuration,
      prepareRadiusForRebuild = prepareRadiusForRebuild,
      refreshRadius = refreshRadius,
      hestiaProjectileArgs = hestiaProjectileArgs,
      refreshDuration = function(names)
        local current = M.statRuntime.castDuration
        if (names == nil or names.WeaponCast) and sameCastOwner(current) and durationAvailable() then
          applyDuration(current)
        end
      end,
    }
  end)()

  M.weaponStats = (function()
    local order = { "dashInterval", "attackRange", "specialRange" }
    local boonFor = { attackRange = "ApolloWeaponBoon", specialRange = "ApolloSpecialBoon" }
    local weaponProperties = { BlastRadiusMultiplier = true, ProjectileScaleMultiplier = true }
    local projectileProperties = { BlastStartRadius = true, BlastSpeed = true }
    local requiredFunctions = { "GetWeaponDataValue", "SetWeaponProperty", "OrderAndApplyPropertyChanges",
      "ResetWeapon", "UnequipWeapon" }
    local projectileFunctions = { "GetProjectileDataValue", "SetProjectileProperty", "ApplyProjectilePropertyChanges" }
    local function supported(stat)
      if not M.nativeFunctionsAvailable(requiredFunctions) then return false end
      if stat == "dashInterval" then return true end
      local trait = type(TraitData) == "table" and TraitData[boonFor[stat]] or nil
      return type(trait) == "table" and type(trait.PropertyChanges) == "table"
        and type(WeaponSets) == "table" and type(WeaponSets.LinkedWeaponUpgrades) == "table"
        and (stat ~= "specialRange" or M.nativeFunctionsAvailable(projectileFunctions))
    end
    local function equipped()
      return type(MapState) == "table" and type(MapState.EquippedWeapons) == "table" and MapState.EquippedWeapons or {}
    end
    local function usesProjectileRefresh(stat)
      return stat == "specialRange" or (stat == "attackRange" and equipped().WeaponSuitDash == true
        and M.nativeFunctionsAvailable(projectileFunctions))
    end
    local function available(stat)
      if not M.runtimeOwners.heroAvailable() then return false end
      if stat == "dashInterval" then return equipped().WeaponBlink == true end
      local weapons = equipped()
      for _, change in ipairs(TraitData[boonFor[stat]].PropertyChanges) do
        if change.WeaponName and weapons[change.WeaponName] and
            (weaponProperties[change.WeaponProperty] or projectileProperties[change.ProjectileProperty]) then
          return true
        end
      end
      return false
    end
    local function ownsRecord(record, hero)
      return record ~= nil and hero == record.hero and hero.ObjectId == record.objectId
        and MapState == record.map and CurrentRun == record.run and SessionState == record.session
    end
    local function read(weapon, property, projectile, hero)
      if not equipped()[weapon] then return nil end
      local args = { Id = hero.ObjectId, WeaponName = weapon, Property = property }
      if projectile then
        if GetWeaponDataValue({ Id = hero.ObjectId, WeaponName = weapon, Property = "Projectile" }) ~= projectile then return nil end
        return GetProjectileDataValue(args)
      end
      return GetWeaponDataValue(args)
    end
    local function write(weapon, property, projectile, hero, value)
      runtimeState.nativeMutation(projectile and SetProjectileProperty or SetWeaponProperty, {
        DestinationId = hero.ObjectId, WeaponName = weapon, ProjectileName = projectile, Property = property,
        Value = value, ValueChangeType = "Absolute",
      })
    end
    local function matches(actual, expected)
      return finite(actual) and math.abs(actual - expected) <= math.max(0.00001, math.abs(expected) * 0.000001)
    end
    -- Native PostFire runs this event after the actual FireFx has been attached.
    -- Only native effect names selected by the current weapon are candidates.
    local attackFireFx = {
      WeaponAxe = "AxeSwipe1", WeaponAxe2 = "AxeSwipe2", WeaponAxeDash = "AxeSwipeUpper",
      WeaponDagger = "DaggerSwipeFast", WeaponDagger2 = "DaggerSwipeFastFlip",
      WeaponDaggerDash = "DaggerSwipeFastFlipDash",
      WeaponSuit = "SuitPunchFlare", WeaponSuit2 = "SuitPunchFlare",
      WeaponSuitDouble = "SuitPunchFlare",
    }
    local axeSpecialFireFx = { "AxeSpinDouble", "AxeSwipeUpper" }
    local function matchesFxFamily(effect, families)
      for _, family in ipairs(families) do
        if effect == family or effect:sub(1, #family + 1) == family .. "_" then return true end
      end
      return false
    end
    local function fireFxScale(stat, name, hero, property)
      local record = M.statRuntime[stat]
      if not hero or not ownsRecord(record, hero) or record.target == 100 then return nil end
      local row = record.rows[name .. "/" .. (property or "ProjectileScaleMultiplier") .. "/"]
      if not row or matches(row.applied, row.natural) or not matches(read(name, row.property, nil, hero), row.applied) then
        return nil
      end
      return record.target / 100
    end
    local function scaleWeaponFireFx(trigger)
      local name = type(trigger) == "table" and trigger.name
      local special = name == "WeaponAxeSpecial"
      local family = attackFireFx[name]
      local native = __MGTHadesNativeV1
      if (not special and not family) or type(native) ~= "table" or type(native.scaleFireFx) ~= "function" then return end
      local hero = M.runtimeOwners.hero()
      if not hero or trigger.OwnerTable ~= hero then return end
      local factor = fireFxScale(special and "specialRange" or "attackRange", name, hero)
      if not factor then return end
      local function scale(property)
        local effect = read(name, property, nil, hero)
        if type(effect) ~= "string" then return end
        if special then
          -- The special can also emit a delayed projectile StartFx; this path
          -- only sees the immediate weapon-attached variant.
          if not matchesFxFamily(effect, axeSpecialFireFx) then return end
        elseif effect ~= family and effect:sub(1, #family + 1) ~= family .. "_" then
          return
        end
        native.scaleFireFx(hero.ObjectId, effect, factor)
      end
      scale("FireFx")
      if name == "WeaponSuitDouble" then scale("FireFx2") end
    end
    local function installWeaponFireFx()
      if type(CheckPlayerOnFirePowers) ~= "function" then return end
      installHook("CheckPlayerOnFirePowers", function(original, trigger, ...)
        -- A cosmetic adjustment must not interrupt the native fire event.
        pcall(scaleWeaponFireFx, trigger)
        return original(trigger, ...)
      end)
    end
    -- Each row identifies a visual that is part of the projectile's reach,
    -- not decorative emitters, movement trails, or separately authored blasts.
    local suitPunchFx = { "SuitPunchBase", "SuitPunch" }
    local suitOmegaFx = { "SuitPunchLarge" }
    local projectileStartFx = {
      ProjectileAxeSpecial = { stat = "specialRange", weapon = "WeaponAxeSpecial", effects = axeSpecialFireFx },
      ProjectileDaggerBackstab = { weapon = "WeaponDagger5", effects = { "DaggerSwipe" } },
      ProjectileSuit = { weapon = "WeaponSuit", effects = suitPunchFx },
      ProjectileSuit2 = { weapon = "WeaponSuit2", effects = suitPunchFx },
      ProjectileSuitDouble = { weapon = "WeaponSuitDouble", effects = suitPunchFx },
      ProjectileSuitCharged = { weapon = "WeaponSuitCharged", effects = suitOmegaFx },
      ProjectileSuitCharged_Stage2 = { weapon = "WeaponSuitCharged", effects = suitOmegaFx },
    }
    -- These effective Graphic families live on the projectile, not the weapon
    -- flash. Prefixes are delimited so separate trail emitters do not match.
    local suitRocketBlast = { stat = "specialRange", weapon = "WeaponSuitRanged",
      property = "BlastRadiusMultiplier", families = { "SuitRocketExplosion" }, detonation = true }
    local projectileBodyFx = {
      ProjectileSuitRangedGuided = suitRocketBlast, ProjectileSuitRangedCharged = suitRocketBlast,
      ProjectileSuitRangedGuidedSplit = suitRocketBlast, ProjectileSuitRangedChargedSplit = suitRocketBlast,
      ProjectileSwing5 = { weapon = "WeaponStaffSwing5", families = { "StaffTerrainCircle" }, emitted = true },
      -- AnimationManager follows ChainTo with CopyState, including the
      -- source's scale. Target only the starting stage, never the loop again.
      ProjectileStaffBall = { stat = "specialRange", weapon = "WeaponStaffBall",
        families = { "StaffBallProjectileIn" } },
      ProjectileStaffBallCharged = { stat = "specialRange", weapon = "WeaponStaffBall",
        families = { "StaffBallProjectileChargedIn", "StaffBallProjectileCharged" } },
      ProjectileStaffSwing1 = { weapon = "WeaponStaffSwing", families = { "StaffComboAttack1" } },
      ProjectileStaffDash = { weapon = "WeaponStaffDash", families = { "StaffComboAttack1Dash" } },
      ProjectileStaffDashHuge = { weapon = "WeaponStaffDash", families = { "StaffComboAttack1Dash" } },
      ProjectileDaggerThrow = { stat = "specialRange", weapon = "WeaponDaggerThrow",
        families = { "DaggerProjectileCurved", "DaggerThrowMorrigan" } },
      ProjectileDaggerThrowCharged = { stat = "specialRange", weapon = "WeaponDaggerThrow",
        families = { "DaggerProjectileFx" } },
      ProjectileThrowCharged = { stat = "specialRange", weapon = "WeaponLobSpecial",
        families = { "LobSpecialFx" } },
    }
    local function scaleProjectileVisual(trigger)
      local route = type(trigger) == "table" and (projectileStartFx[trigger.name] or projectileBodyFx[trigger.name])
      if not route then return end
      local hero, id = M.runtimeOwners.hero(), trigger.ProjectileId
      if not hero or trigger.TriggeredByTable ~= hero or not finite(id) or id % 1 ~= 0 or id <= 0 then return end
      local stat = route.stat or "attackRange"
      local factor = fireFxScale(stat, route.weapon, hero, route.property)
      if not factor then return end
      -- With Hel equipped, DoThrowEx takes CustomThrowEx; these waves only
      -- come from the rift's native SpawnOnDetonate, not the Lua wave hook.
      -- SpawnObject forwards the BlinkWeapon, but Projectile::Init only
      -- takes its projectile scale from GunWeapon. Scale the wave body here.
      if trigger.name == "ProjectileThrowCharged" and type(SetProjectileScale) == "function"
          and type(HeroHasTrait) == "function" and HeroHasTrait("LobGunAspect") then
        SetProjectileScale({ Id = id, Fraction = factor, Duration = 0 })
      end
      local native = __MGTHadesNativeV1
      if type(native) ~= "table" then return end
      local scale = native.scaleProjectileStartFx
      if route.families then scale = native.scaleProjectileBodyFx end
      if type(scale) ~= "function" then return end
      local names = route.families
      if not names then
        local effect = GetProjectileDataValue({ Id = id, Property = "StartFx" })
        if type(effect) ~= "string" or not matchesFxFamily(effect, route.effects) then return end
        names = { effect }
      end
      local record = M.statRuntime[stat]
      thread(function()
        -- A rocket can fly for five seconds before it detonates. The native
        -- check is a no-op before detonation; other effects appear at launch.
        local attempts = route.detonation and 720 or 48
        for attempt = 1, attempts do
          if M.terminalActionUnknown or M.statRuntime[stat] ~= record or not ownsRecord(record, M.runtimeOwners.hero())
              or not ProjectileExists({ Id = id }) then return end
          for _, name in ipairs(names) do
            if route.emitted then
              -- The beam can leave several footprint circles. Each newly
              -- attached instance has its own native scale receipt.
              for _ = 1, 8 do if not scale(id, name, factor) then break end end
            elseif scale(id, name, factor) then
              return
            end
          end
          if attempt < attempts then wait(1/120) end
        end
      end)
    end
    local function installProjectileStartFx()
      if type(OnProjectileCreation) ~= "function" or type(thread) ~= "function"
          or type(wait) ~= "function" or type(ProjectileExists) ~= "function"
          or __MGTProjectileStartFxRegistration == OnProjectileCreation then return end
      -- The handler does not retain a resident or run when those are replaced.
      local register = OnProjectileCreation
      local ok = pcall(register, { function(trigger)
        local current = __MacGamingTrainerV1
        if type(trigger) == "table" and current and current.weaponStats and not current.terminalActionUnknown then
          local scale = current.weaponStats.scaleProjectileVisual
          if scale then pcall(scale, trigger) end
        end
      end })
      if ok then __MGTProjectileStartFxRegistration = register end
    end
    local function installIndependentWeaponProjectiles()
      if type(CreateProjectileFromUnit) ~= "function" then return end
      installHook("CreateProjectileFromUnit", function(original, args, ...)
        local hero = type(args) == "table" and M.runtimeOwners.hero()
        if hero and args.Id == hero.ObjectId then
          args = M.castStats.hestiaProjectileArgs(args, hero)
          local stat, weapon, property
          if args.Name == "HammerAxeNova" and args.WeaponName == nil then
            -- CheckAxeNova's Lua spawn has no originating weapon. Native
            -- SpawnOnDetonate already inherits and does not pass here.
            stat, weapon, property = "attackRange", "WeaponAxe", "BlastRadiusModifier"
          elseif args.Name == "ProjectileThrowCharged" and args.WeaponName == "WeaponLobSpecial"
              and not (type(HeroHasTrait) == "function" and HeroHasTrait("LobGunAspect")) then
            -- The Skull's Lua omega waves have a BlinkWeapon origin. The
            -- game's Lua projectile path only inherits GunWeapon scaling.
            -- The regular BlinkWeapon projectile has its own native path.
            stat, weapon, property = "specialRange", "WeaponLobSpecial", "ScaleMultiplier"
          end
          local factor = stat and fireFxScale(stat, weapon, hero)
          local native = property and args[property]
          if factor and (native == nil or finite(native)) then
            local replacement = {}
            for key, value in pairs(args) do replacement[key] = value end
            replacement[property] = (native or 1) * factor
            return original(replacement, ...)
          end
        end
        return original(args, ...)
      end)
    end
    local function releaseIndependentWeaponProjectilesIfUnused()
      if not (M.statRuntime.attackRange or M.statRuntime.specialRange or M.statRuntime.castRadius) then
        releaseHook("CreateProjectileFromUnit")
      end
    end
    -- Anubis finds enemies around the impact with Lua distances, not
    -- projectile collision data. Keep the destination and force unchanged.
    local pullScaleByThread = {}
    local anubisPullFx = { "AnubisVacuumFxFront", "AnubisExVacuumFxFront" }
    local function installAnubisPull()
      if type(CheckStaffProjectilePull) ~= "function" then return end
      if type(CreateAnimation) == "function" then
        installHook("CreateAnimation", function(original, args, ...)
          local factor = pullScaleByThread[coroutine.running()]
          if factor and type(args) == "table" and type(args.Name) == "string"
              and matchesFxFamily(args.Name, anubisPullFx) and (args.Scale == nil or finite(args.Scale)) then
            local replacement = shallowCopy(args)
            replacement.Scale = (args.Scale or 1) * factor
            return original(replacement, ...)
          end
          return original(args, ...)
        end)
      end
      installHook("CheckStaffProjectilePull", function(original, victim, args, trigger, ...)
        local hero = M.runtimeOwners.hero()
        local factor = hero and type(trigger) == "table" and trigger.SourceWeapon == "WeaponStaffBall"
          and fireFxScale("specialRange", "WeaponStaffBall", hero)
        if not (victim and factor and type(args) == "table" and finite(args.Radius) and finite(args.RadiusEx)) then
          return original(victim, args, trigger, ...)
        end
        local adjusted = shallowCopy(args)
        adjusted.Radius, adjusted.RadiusEx = args.Radius * factor, args.RadiusEx * factor
        local co = coroutine.running()
        local previous = pullScaleByThread[co]
        pullScaleByThread[co] = factor
        local values = table.pack(pcall(original, victim, adjusted, trigger, ...))
        pullScaleByThread[co] = previous
        if not values[1] then error(values[2], 0) end
        return table.unpack(values, 2, values.n)
      end)
    end
    local function specs(stat)
      if stat == "dashInterval" then return { { weapon = "WeaponBlink", property = "ClipRegenInterval" } } end
      local result, seen = {}, {}
      local function append(weapon, property, projectile)
        local key = weapon .. "/" .. property .. "/" .. (projectile or "")
        if seen[key] then return end
        seen[key] = true
        result[#result + 1] = { weapon = weapon, property = property, projectile = projectile, key = key }
      end
      -- Use the native Apollo property lists and linked weapons. Their damage,
      -- graphics replacements and unrelated trait properties are out of scope.
      for _, change in ipairs(TraitData[boonFor[stat]].PropertyChanges) do
        local projectile = projectileProperties[change.ProjectileProperty] and change.ProjectileName or nil
        local property = weaponProperties[change.WeaponProperty] and change.WeaponProperty or
          (projectile and change.ProjectileProperty)
        if change.WeaponName and property then
          append(change.WeaponName, property, projectile)
          if not change.ExcludeLinked then
            for _, weapon in ipairs(WeaponSets.LinkedWeaponUpgrades[change.WeaponName] or {}) do
              append(weapon, property, projectile)
            end
          end
        end
      end
      if stat == "attackRange" then
        -- The Coat dash uses radial damage, not punch polygon geometry.
        -- This is the same native property used by the game's dash upgrade.
        append("WeaponSuitDash", "BlastRadiusMultiplier", nil)
        -- Detonate copies the authored starting radius before applying the
        -- multiplier to growth and the ceiling. Scale that start separately,
        -- but leave BlastSpeed to native growth so it is not multiplied twice.
        if usesProjectileRefresh(stat) then
          append("WeaponSuitDash", "BlastStartRadius", "ProjectileSuitDash")
        end
      end
      return result
    end
    local function inScope(spec, names, projectilesOnly)
      return (not names or names[spec.weapon]) and (not projectilesOnly or spec.projectile ~= nil)
    end
    local function restore(record, names, projectilesOnly)
      for key, row in pairs(record.rows) do
        if inScope(row, names, projectilesOnly) then
          local actual = read(row.weapon, row.property, row.projectile, record.hero)
          if matches(actual, row.applied) and not matches(actual, row.natural) then
            write(row.weapon, row.property, row.projectile, record.hero, row.natural)
          end
          record.rows[key] = nil
        end
      end
    end
    local function apply(stat, record, names, projectilesOnly)
      for _, spec in ipairs(record.specs) do
        local key = spec.key or spec.weapon
        if record.rows[key] == nil and inScope(spec, names, projectilesOnly) then
          local natural = read(spec.weapon, spec.property, spec.projectile, record.hero)
          if finite(natural) then
            local applied = stat == "dashInterval" and record.target or natural * record.target / 100
            if not matches(natural, applied) then write(spec.weapon, spec.property, spec.projectile, record.hero, applied) end
            record.rows[key] = { weapon = spec.weapon, property = spec.property, projectile = spec.projectile,
              natural = natural, applied = applied }
          end
        end
      end
    end
    local function afterReset(original, args, ...)
      local results = table.pack(original(args, ...))
      if args.DestinationId == CurrentRun.Hero.ObjectId then
        local names = {}
        if args.Name then names[args.Name] = true end
        for _, name in ipairs(args.Names or {}) do names[name] = true end
        for _, stat in ipairs(order) do
          local record = M.statRuntime[stat]
          if ownsRecord(record, CurrentRun.Hero) then
            for key, row in pairs(record.rows) do
              if names[row.weapon] then record.rows[key] = nil; record.dirty = true end
            end
          end
        end
      end
      return table.unpack(results, 1, results.n)
    end
    local function aroundRebuild(original, names, projectilesOnly, ...)
      local hero = M.runtimeOwners.hero()
      local affected = {}
      for _, stat in ipairs(order) do
        local record = M.statRuntime[stat]
        if ownsRecord(record, hero) then
          record.dirty = true
          restore(record, names, projectilesOnly)
          affected[#affected + 1] = { stat = stat, record = record }
        end
      end
      -- Native recalculation may fail after the trainer temporarily restores
      -- the original values. Reapply the requested scale before propagating
      -- that error, and leave dirty set if reapplication itself fails.
      local results = table.pack(pcall(original, names, ...))
      local ok = results[1]
      for _, item in ipairs(affected) do
        local record = item.record
        if ownsRecord(record, hero) then
          apply(item.stat, record, names, projectilesOnly)
          record.dirty = nil
        end
      end
      if not ok then error(results[2]) end
      return table.unpack(results, 2, results.n)
    end
    local function active(stat, hero)
      local record = M.statRuntime[stat]
      if not ownsRecord(record, hero) or not next(record.rows) or not owns("OrderAndApplyPropertyChanges")
          or not owns("ResetWeapon") or not owns("UnequipWeapon")
          or (record.projectileRefresh and not owns("ApplyProjectilePropertyChanges")) then return false end
      for _, row in pairs(record.rows) do
        if not matches(read(row.weapon, row.property, row.projectile, hero), row.applied) then return false end
      end
      return true
    end
    local function install(stat)
      local hero, target = M.runtimeOwners.hero(), M.statTargets[stat]
      local record = M.statRuntime[stat]
      installHook("ResetWeapon", afterReset)
      installHook("UnequipWeapon", afterReset)
      installHook("OrderAndApplyPropertyChanges", function(original, names, ...)
        return aroundRebuild(original, names, false, ...)
      end)
      if stat == "attackRange" or stat == "specialRange" then
        installWeaponFireFx()
        installProjectileStartFx()
        installIndependentWeaponProjectiles()
      end
      local projectileRefresh = usesProjectileRefresh(stat)
      if projectileRefresh then M.ensureProjectilePropertyRefresh() end
      if stat == "specialRange" then installAnubisPull() end
      if not ownsRecord(record, hero) or record.target ~= target or record.projectileRefresh ~= projectileRefresh then
        if ownsRecord(record, hero) then restore(record) end
        record = { hero = hero, objectId = hero.ObjectId, map = MapState, run = CurrentRun, session = SessionState,
          target = target, projectileRefresh = projectileRefresh, specs = specs(stat), rows = {} }
        M.statRuntime[stat] = record
        apply(stat, record)
        if not active(stat, hero) then error("Equipped weapon did not accept the property change") end
      elseif record.dirty then
        restore(record)
        apply(stat, record)
        if not active(stat, hero) then error("Equipped weapon did not accept the property change") end
        record.dirty = nil
      end
    end
    local function release(stat)
      local record = M.statRuntime[stat]
      if record == nil then return end
      M.statRuntime[stat] = nil
      if stat == "specialRange" then
        releaseHook("CheckStaffProjectilePull")
        releaseHook("CreateAnimation")
      end
      if not (M.statRuntime.attackRange or M.statRuntime.specialRange) then
        releaseHook("CheckPlayerOnFirePowers")
      end
      releaseIndependentWeaponProjectilesIfUnused()
      if not (M.statRuntime.dashInterval or M.statRuntime.attackRange or M.statRuntime.specialRange) then
        releaseHook("OrderAndApplyPropertyChanges")
        releaseHook("ResetWeapon")
        releaseHook("UnequipWeapon")
      end
      M.releaseProjectilePropertyRefreshIfUnused()
      if not M.terminalActionUnknown and ownsRecord(record, M.runtimeOwners.hero()) and supported(stat) then
        restore(record)
      end
    end
    local function value(stat, hero)
      if stat == "dashInterval" then return read("WeaponBlink", "ClipRegenInterval", nil, hero) end
      return active(stat, hero) and M.statRuntime[stat].target or 100
    end
    return { order = order, supported = supported, available = available, install = install, release = release,
      active = active, value = value, aroundRebuild = aroundRebuild,
      installIndependentWeaponProjectiles = installIndependentWeaponProjectiles,
      releaseIndependentWeaponProjectilesIfUnused = releaseIndependentWeaponProjectilesIfUnused,
      scaleProjectileVisual = scaleProjectileVisual }
  end)()

  function M.ensureProjectilePropertyRefresh()
    installHook("ApplyProjectilePropertyChanges", function(original, names, ...)
      -- Restore the unscaled cast radius before the native rebuild, then
      -- reapply both independent cast locks even if the rebuild fails midway.
      M.castStats.prepareRadiusForRebuild(names)
      local results = table.pack(pcall(M.weaponStats.aroundRebuild, original, names, true, ...))
      local radiusRefreshed, radiusError = pcall(M.castStats.refreshRadius, names)
      local durationRefreshed, durationError = pcall(M.castStats.refreshDuration, names)
      if not radiusRefreshed then error(radiusError) end
      if not durationRefreshed then error(durationError) end
      if not results[1] then error(results[2]) end
      return table.unpack(results, 2, results.n)
    end)
  end
  function M.releaseProjectilePropertyRefreshIfUnused()
    local attack = M.statRuntime.attackRange
    if M.statRuntime.castRadius == nil and M.statRuntime.castDuration == nil and M.statRuntime.specialRange == nil
        and not (attack and attack.projectileRefresh) then
      releaseHook("ApplyProjectilePropertyChanges")
    end
  end

  M.costStats = (function()
    local costFunctions = { "GetManaCost", "UpdateWeaponMana" }
    local function manaSupported()
      return M.nativeFunctionsAvailable(costFunctions) and type(WeaponSetLookups) == "table"
        and type(WeaponSetLookups.HeroSpellWeapons) == "table"
    end
    local function manaActive()
      return M.statRuntime.manaCost ~= nil and M.runtimeOwners.manaAvailable() and owns("GetManaCost")
    end
    local function installManaCost()
      local target = M.statTargets.manaCost
      if manaActive() and M.statRuntime.manaCost == target then return end
      installHook("GetManaCost", function(original, weaponData, ...)
        local cost = original(weaponData, ...)
        local scale = M.statRuntime.manaCost
        if scale ~= nil and not WeaponSetLookups.HeroSpellWeapons[weaponData.Name] then
          -- Scale the game's final cost, including its affordability check.
          -- ReserveMana and Selene's GetManaSpendCost are separate paths.
          return math.floor(cost * scale / 100 + 0.5)
        end
        return cost
      end)
      M.statRuntime.manaCost = target
      runtimeState.nativeMutation(UpdateWeaponMana)
    end
    local function releaseManaCost()
      if M.statRuntime.manaCost == nil then return end
      M.statRuntime.manaCost = nil
      releaseHook("GetManaCost")
      if not M.terminalActionUnknown and M.session == SessionState and M.hero == M.runtimeOwners.hero()
          and M.runtimeOwners.manaAvailable()
          and type(UpdateWeaponMana) == "function" and type(MapState) == "table" then
        runtimeState.nativeMutation(UpdateWeaponMana)
      end
    end
    local function installProjectileSpeed()
      ensureStatTraitValueRouter()
      M.statRuntime.enemyProjectileSpeed = M.statTargets.enemyProjectileSpeed
    end
    local function releaseProjectileSpeed()
      if M.statRuntime.enemyProjectileSpeed == nil then return end
      M.statRuntime.enemyProjectileSpeed = nil
      releaseStatTraitValueRouterIfUnused(false)
    end
    local function projectileSpeedActive()
      return M.statRuntime.enemyProjectileSpeed ~= nil and M.runtimeOwners.heroAvailable() and owns("GetTotalHeroTraitValue")
    end
    local function projectileSpeedValue(hero, support)
      if not hero or not support.enemyProjectileSpeed then return nil end
      local value = projectileSpeedActive() and M.statRuntime.enemyProjectileSpeed / 100
        or originalHeroTraitValue("EnemyProjectileSpeedMultiplier", { IsMultiplier = true, Multiplicative = true })
      return finite(value) and value * 100 or nil
    end
    return {
      manaSupported = manaSupported, manaActive = manaActive,
      installManaCost = installManaCost, releaseManaCost = releaseManaCost,
      manaValue = function(hero, support)
        if hero and support.manaCost and M.runtimeOwners.manaAvailable() then
          return manaActive() and M.statRuntime.manaCost or 100
        end
      end,
      installProjectileSpeed = installProjectileSpeed, releaseProjectileSpeed = releaseProjectileSpeed,
      projectileSpeedActive = projectileSpeedActive, projectileSpeedValue = projectileSpeedValue,
    }
  end)()

  local function releaseStatsRuntime(attempt)
    attempt(releaseGraspLock)
    attempt(releaseCritLock)
    attempt(releaseDodgeLock)
    attempt(releaseChargeSpeedLock)
    attempt(releaseMoveSpeedLock)
    attempt(releaseSprintSpeedLock)
    attempt(releaseDashSpeedLock)
    attempt(releaseAttackSpeedLock)
    attempt(releaseManaRegenLock)
    attempt(M.castStats.releaseRadius)
    attempt(M.castStats.releaseDuration)
    for _, stat in ipairs(M.weaponStats.order) do attempt(M.weaponStats.release, stat) end
    attempt(M.costStats.releaseManaCost)
    attempt(M.costStats.releaseProjectileSpeed)
    attempt(releaseEnemyDamageLock)
    attempt(releaseEnemyHealthLock)
    releaseStatTraitValueRouterIfUnused(true)
  end
  local function releaseGuard()
    if M.guardWrapper and UpdateTimers == M.guardWrapper then
      runtimeState.markMutation()
      UpdateTimers = M.originalUpdateTimers
    end
    M.guardWrapper, M.originalUpdateTimers = nil, nil
  end
  local worldActions
  local function deactivateRuntime(retireRun)
    -- Give every owner a chance to detach. The first restore failure closes
    -- native trust immediately, but Lua hooks and flags still need releasing.
    local failure
    local function attempt(work, ...)
      local ok, message = pcall(work, ...)
      if not ok and failure == nil then
        M.terminalActionUnknown = true
        failure = tostring(message)
      end
    end
    attempt(releaseHook, "GetHeroMaxAvailableMana")
    attempt(runtimeState.roomGeneration.release)
    attempt(releaseInvincibility)
    attempt(releaseHealth)
    attempt(releaseMana)
    attempt(releaseDamage)
    attempt(M.castControl.release)
    attempt(releaseHex)
    attempt(releaseAmmo)
    attempt(releaseMiniGames)
    attempt(releaseBoonRarity)
    attempt(runtimeState.forceRerolls.release)
    M.forceEnableRerolls = false
    attempt(releaseOccurrenceRouting)
    attempt(worldActions.release)
    if retireRun then
      releaseHook("KeepsakeScreenClose")
      M.forcedKeepsake, M.forcedArcana = nil, nil
    end
    attempt(releaseEconomyRuntime)
    attempt(releaseRerollsRuntime)
    releaseStatsRuntime(attempt)
    -- A saved enemy damage lock can still be desired for the next Hero.
    releaseHook("Damage")
    return failure
  end
  local function clearDesired()
    M.gatheringProbabilities = {}
    M.chaosGateProbability = nil
    for key in pairs(M.desiredFeatures) do M.desiredFeatures[key] = false end
    M.resourceLocks = {}
    M.vitalLocks = {}
    M.elementLocks = {}
    M.rerollsLock = nil
    M.biomeTimerFrozen = false
    M.statTargets, M.statLocks = {}, {}
    M.nextOccurrenceTarget = nil
    M.nextOccurrenceToken = nil
  end
  local function disable()
    clearDesired()
    M.damageMultiplier, M.damageMultiplierLocked = 1, false
    local failure = deactivateRuntime(true)
    releaseGuard()
    if failure then error(failure, 0) end
  end
  local function anyDesired()
    for _, value in pairs(M.desiredFeatures) do if value then return true end end
    return M.damageMultiplierLocked or M.biomeTimerFrozen or next(M.resourceLocks) ~= nil or next(M.vitalLocks) ~= nil or next(M.elementLocks) ~= nil or M.rerollsLock ~= nil
      or next(M.statTargets) ~= nil or M.nextOccurrenceTarget ~= nil
      or next(M.gatheringProbabilities) ~= nil or M.chaosGateProbability ~= nil
  end
  local function anyRuntimeActive()
    return M.invincibility or M.infiniteHealth or M.infiniteMana or owns("CalculateDamageMultipliers")
      or M.instantCastCooldown or M.hexAlwaysReady or M.infiniteAmmo or M.autoMiniGames or M.boonRarityEnabled
      or M.infiniteMoney or M.infiniteRerolls or M.moneyMultiplierEnabled or M.resourceMultiplierEnabled
      or owns("HeroHasTrait") or owns("OpenUpgradeChoiceMenu") or owns("CreateBoonLootButtons")
      or owns("UpdateStoreReroll") or owns("CreateSurfaceShopButtons") or owns("HandleSurfaceShopAction")
      or owns("HasHeroTraitValue") or owns("AssignRoomToExitDoor")
      or owns("AddResource") or owns("SpendResource") or owns("UpdateRerollUI")
      or owns("CreateRoom") or owns("GetHarvestPointSpawnChance") or owns("RandomChance") or owns("IsSecretDoorEligible")
      or owns("ChooseNextRoomData") or owns("IsRoomForced") or owns("StartRoom")
      or owns("IsEncounterForced") or owns("ChooseEncounter") or owns("GetRandomValue")
      or owns("LeaveRoom") or owns("CreateDoorRewardPreview") or owns("KeepsakeScreenClose")
      or owns("GetMaxMetaUpgradeCost") or owns("CalculateCritChance")
      or owns("GetTotalHeroTraitValue") or M.statRuntime.dodge ~= nil or M.statRuntime.chargeSpeed ~= nil
      or owns("GetHeroTraitValues") or M.statRuntime.castDuration ~= nil
      or owns("GetManaCost") or owns("OrderAndApplyPropertyChanges")
      or M.statRuntime.moveSpeed ~= nil or M.statRuntime.sprintSpeed ~= nil or M.statRuntime.dashSpeed ~= nil or M.statRuntime.attackSpeed ~= nil or M.statRuntime.manaRegen ~= nil or M.statRuntime.enemyDamage or M.statRuntime.enemyHealth ~= nil
  end
  local reconcileDesired
  local forceCastAvailable, currentSpellRuntime, actionLedger, integer
  -- Native calls can yield, commit, then fail during presentation/cleanup.
  -- Own that distinction once for callbacks and asynchronous modal receipts.
  local nativeOperations = (function()
    local readers = {
      session = function() return SessionState end,
      sessionMap = function() return SessionMapState end,
      gameState = function() return GameState end,
      resources = function() return type(GameState) == "table" and GameState.Resources or nil end,
      gardenPlots = function() return type(GameState) == "table" and GameState.GardenPlots or nil end,
      run = function() return M.runtimeOwners.run() end,
      hero = function() return M.runtimeOwners.hero() end,
      room = function() return M.runtimeOwners.currentRoom() end,
      map = function() return MapState end,
    }
    local function owner(keys)
      local frame = {}
      -- Callers introduced by the owner decomposition pass the smallest tuple they
      -- actually depend on. Existing native callback transactions that omit a
      -- tuple retain the pre-decomposition frame: their rollback/commit safety
      -- depends on Run/Hero/Room identity as well as the process session.
      frame.keys = keys or { "session", "run", "hero", "room" }
      for _, key in ipairs(frame.keys) do
        local read = readers[key]
        if read == nil then error("Unknown native owner key: " .. tostring(key)) end
        frame[key] = read()
      end
      return frame
    end
    local function sameOwner(frame)
      for _, key in ipairs(frame and frame.keys or {}) do
        local read = readers[key]
        if read == nil or read() ~= frame[key] then return false end
      end
      if frame and frame.keys == nil then
        for key, value in pairs(frame) do
          local read = readers[key]
          if read == nil or read() ~= value then return false end
        end
      end
      return true
    end
    local function taint(message)
      M.terminalActionUnknown = true
      return "MGT_OUTCOME_UNKNOWN: " .. tostring(message) .. "; do not retry"
    end
    local function validateOwner(frame)
      if frame ~= nil and not sameOwner(frame) then error("Native operation owner changed") end
    end
    local function run(record, completedOutcome, work, frame, crossedAtEntry)
      frame = frame or (record and record.nativeOwner) or owner()
      local crossed = not not crossedAtEntry
      local revision = runtimeState.mutationRevision()
      local operation = {
        owner = frame,
        enter = function()
          if M.terminalActionUnknown then error("Native operation trust closed before commit; do not retry") end
          if not sameOwner(frame) then error("Native operation owner changed before commit") end
          crossed = true
          runtimeState.markMutation()
        end,
        rollback = function(work)
          if not sameOwner(frame) then error("Native operation owner changed; rollback unavailable") end
          if work() ~= true or not sameOwner(frame) then error("Native operation rollback unavailable") end
          crossed = false
          -- A verified rollback restores this scope's effect evidence as well,
          -- so enclosing dispatch/batch scopes retain the same known outcome.
          runtimeState.mutationRevisions[coroutine.running()] = revision
        end,
      }
      local ok, message = pcall(work, operation)
      crossed = crossed or runtimeState.mutationRevision() ~= revision
      if ok and crossed and not sameOwner(frame) then
        ok, message = false, "Native operation owner changed after commit"
      end
      local outcome = ok and completedOutcome or (crossed and "outcome_unknown" or "failed")
      if outcome == "outcome_unknown" then message = taint(message) end
      if record ~= nil then
        record.status = outcome
        record.error = not ok and tostring(message) or nil
        actionLedger.publish(record)
      end
      return ok, message, crossed
    end
    return { run = run, taint = taint, owner = owner, sameOwner = sameOwner, validateOwner = validateOwner }
  end)()
  runtimeState.modalReceipts = (function()
    local pending, rerollInput

    local function finish(record, outcome, message)
      record.status, record.error = outcome, message
      actionLedger.publish(record)
    end

    local function handleInput(original, screen, ...)
      local observer = pending
      -- The native input loop starts after construction. A screen of the
      -- same kind from another coroutine or owner is not this action.
      if observer ~= nil and not observer.opened and observer.thread == coroutine.running()
          and nativeOperations.sameOwner(observer.record.nativeOwner)
          and type(screen) == "table" and screen.KeepOpen == true and not screen.Closing
          and observer.matches(screen) then
        observer.opened = true
        finish(observer.record, "opened")
      end
      if rerollInput ~= nil then return rerollInput(original, screen, ...) end
      return original(screen, ...)
    end

    local function reconcileInputHook()
      if pending ~= nil or rerollInput ~= nil then
        installHook("HandleScreenInput", handleInput)
      else
        releaseHook("HandleScreenInput")
      end
    end

    local function setRerollInput(callback)
      rerollInput = callback
      reconcileInputHook()
    end

    local function retireLostOwner()
      local observer = pending
      if observer ~= nil and not nativeOperations.sameOwner(observer.record.nativeOwner) then
        pending = nil
        observer.record.nativeModalRunning = nil
        reconcileInputHook()
        finish(observer.record, "outcome_unknown", "Native modal owner changed after commit")
        return true
      end
      return false
    end

    local function run(record, work)
      local observer
      local ok, message, crossed = nativeOperations.run(nil, "opened", function(operation)
        -- Admission happened before scheduling. Once the native coroutine
        -- runs, another action may already own the screen.
        if pending ~= nil or AreScreensActive() then error("Another native screen is active") end
        work(operation, function(matches, open, ...)
          observer = { record = record, matches = matches, thread = coroutine.running() }
          pending = observer
          record.nativeModalRunning = true
          reconcileInputHook()
          return pcall(open, ...)
        end)
      end, record.nativeOwner)
      if pending ~= nil and pending == observer then
        pending = nil
        reconcileInputHook()
      end
      record.nativeModalRunning = nil
      if record.status == "outcome_unknown" and record.error ~= nil then return end
      if not ok then
        finish(record, crossed and "outcome_unknown" or "failed", tostring(message))
      elseif observer == nil or not observer.opened then
        finish(record, "failed", "Native menu returned without opening")
      else
        -- Becoming terminal changes the retention budget, not the already
        -- published receipt or its ordering.
        actionLedger.trim()
      end
    end

    return { run = run, setRerollInput = setRerollInput, retireLostOwner = retireLostOwner }
  end)()
  -- Retain effect evidence through the observation and JSON boundary. The
  -- weak keys live only as long as their returned result, never as a replay queue.
  runtimeState.mutationResults = setmetatable({}, { __mode = "k" })
  function runtimeState.protectMutation(work, ownerKeys, crossedAtEntry)
    local frame = ownerKeys and nativeOperations.owner(ownerKeys) or {}
    local ok, result, crossed = nativeOperations.run(nil, "completed", work, frame, crossedAtEntry)
    if not ok then error(result) end
    if crossed and type(result) == "table" then runtimeState.mutationResults[result] = true end
    return result
  end
  function runtimeState.nativeMutation(work, ...)
    local args = table.pack(...)
    local ok, result = nativeOperations.run(nil, "completed", function(operation)
      operation.enter()
      return work(table.unpack(args, 1, args.n))
    end)
    if not ok then error(result) end
    return result
  end
  -- The Vow of Time has a single carried balance. Suppress only its native
  -- UpdateTimers deduction; ordinary IGT, curses and keepsake timers still tick.
  -- The separate expiry penalty loop is independent. The lock is effective
  -- only while the stored balance is positive, so no expired timer can falsely
  -- appear safe.
  function M.updateWithBiomeTimerLock(original, elapsed)
    local run = CurrentRun
    if M.terminalActionUnknown or not M.biomeTimerFrozen or type(run) ~= "table" or not run.ActiveBiomeTimer
        or not finite(run.BiomeTime) or run.BiomeTime <= 0 then
      return original(elapsed)
    end
    run.ActiveBiomeTimer = false
    local ok, result = pcall(original, elapsed)
    if CurrentRun == run and run.ActiveBiomeTimer == false then run.ActiveBiomeTimer = true end
    if not ok then error(result) end
    return result
  end
  local function synchronize()
    return runtimeState.protectMutation(function()
      -- Keep already owned hooks on their captured owner. An uncertain native
      -- coroutine must never adopt a new owner or reinstall a replaced hook.
      -- Native ownership can retire in-place before either Lua table changes.
      if M.terminalActionUnknown or runtimeState.modalReceipts.retireLostOwner() then return end
      local hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      if M.session ~= SessionState or M.run ~= CurrentRun or M.hero ~= hero then
        local newRun = M.session ~= SessionState or M.run ~= CurrentRun
        local failure = deactivateRuntime(newRun)
        if newRun then
          -- A one-time edit belongs to its run. Saved locks follow the next owner.
          M.statTargets = shallowCopy(M.statLocks)
        end
        M.session, M.run, M.hero = SessionState, CurrentRun, hero
        M.featureErrors = {}
        if failure then
          releaseGuard()
          error(failure, 0)
        end
      end
      if M.invincibility and (not owns("Damage") or not invincibilityProtection.active(hero)) then releaseInvincibility() end
      if M.infiniteHealth and (not owns("Damage") or not owns("SacrificeHealth")) then releaseHealth() end
      if M.infiniteMana and (not owns("ManaDelta") or not owns("EmptyWeaponCharge")) then releaseMana() end
      if M.hooks.CalculateDamageMultipliers ~= nil and not owns("CalculateDamageMultipliers") then releaseDamage() end
      if M.instantCastCooldown and (not owns("SetEffectProperty") or not owns("SetWeaponProperty")) then M.castControl.release() end
      if M.hexAlwaysReady and (not owns("SpellFire")
          or (M.hooks.SpellPotion and not owns("SpellPotion"))) then releaseHex() end
      if M.infiniteAmmo and not owns("UpdateWeaponAmmo") then releaseAmmo() end
      if M.autoMiniGames and type(WaitForFishingInput) == "function" and not owns("WaitForFishingInput")
          and type(ExorcismSequence) == "function" and not owns("ExorcismSequence") then releaseMiniGames() end
      if M.boonRarityEnabled and not owns("SetTraitsOnLoot") then releaseBoonRarity() end
      if (M.infiniteMoney or M.moneyMultiplierEnabled or M.resourceMultiplierEnabled or next(M.resourceLocks))
          and (not owns("AddResource") or not owns("SpendResource")) then releaseEconomyRuntime() end
      if (M.infiniteRerolls and (not owns("AttemptPanelReroll") or not owns("AttemptReroll")))
          or (M.rerollsLock ~= nil and not owns("UpdateRerollUI")) then releaseRerollsRuntime() end
      if M.statTargets.grasp ~= nil and M.statRuntime.grasp and not owns("GetMaxMetaUpgradeCost") then releaseGraspLock() end
      if M.statTargets.crit ~= nil and M.statRuntime.crit
          and (not owns("CalculateCritChance") or not owns("GetTotalHeroTraitValue")) then releaseCritLock() end
      if M.statTargets.dodge ~= nil and type(M.statRuntime.dodge) == "table" then
        local runtime = M.statRuntime.dodge
        if runtime.hero ~= hero or not owns("SetLifeProperty") or not owns("GetTotalHeroTraitValue") then releaseDodgeLock() end
      end
      if M.guardWrapper and UpdateTimers ~= M.guardWrapper then
        M.guardWrapper, M.originalUpdateTimers = nil, nil
      end
      if reconcileDesired then reconcileDesired(false) end
      if anyDesired() and not M.guardWrapper then
        local ok, message = pcall(function()
          requireFunctions("scene observer", { "UpdateTimers" })
          local original = UpdateTimers
          local wrapper
          wrapper = function(elapsed)
            if M.guardWrapper == wrapper then synchronize() end
            local result
            if M.guardWrapper == wrapper then result = M.updateWithBiomeTimerLock(original, elapsed)
            else result = original(elapsed) end
            if M.guardWrapper == wrapper and M.enforceLocksInternal then M.enforceLocksInternal() end
            return result
          end
          runtimeState.markMutation()
          M.originalUpdateTimers, M.guardWrapper = original, wrapper
          UpdateTimers = wrapper
        end)
        if not ok then
          M.reconcileError = tostring(message)
          if M.terminalActionUnknown then error(message) end
        end
      elseif not anyDesired() and not anyRuntimeActive() then
        releaseGuard()
      end
    end)
  end
  local function enforceResource(id)
    local target = M.resourceLocks[id]
    if target ~= nil and GameState.Resources[id] ~= target then
      runtimeState.markMutation()
      GameState.Resources[id] = target
      if id == "Money" then refreshMoney() end
    end
  end
  -- Keep native boon reservations intact. An unlocked edit follows changes
  -- in native capacity, while a lock fixes the primed amount across changes.
  function M.setPrimedMana(value)
    local hero = CurrentRun.Hero
    local name = "GetHeroMaxAvailableMana"
    local native = owns(name) and M.hooks[name].original or GetHeroMaxAvailableMana
    local available = native()
    if not finite(available) then error("Metric capacity unavailable") end
    local target = math.min(value, hero.MaxMana)
    local offset = hero.MaxMana - target - available
    runtimeState.markMutation()
    if M.vitalLocks.primedMana then M.vitalLocks.primedMana.current = value end
    M.primedOffset = offset
    if offset == 0 and not M.vitalLocks.primedMana then
      releaseHook(name)
    else
      installHook(name, function(original, ...)
        local lock = M.vitalLocks.primedMana
        if lock then return math.max(0, hero.MaxMana - lock.current) end
        return math.max(0, math.min(hero.MaxMana, original(...) + M.primedOffset))
      end)
    end
    hero.Mana = math.min(hero.Mana, hero.MaxMana - target)
    refreshMana()
  end
  local function enforceVital(vital)
    local lock = M.vitalLocks[vital]
    if type(lock) ~= "table" then return end
    runtimeState.markMutation()
    local hero = CurrentRun.Hero
    if vital == "health" then
      if finite(lock.max) and hero.MaxHealth ~= lock.max then hero.MaxHealth = lock.max end
      if finite(lock.current) then
        local current = math.min(lock.current, number(hero.MaxHealth))
        if hero.Health ~= current then hero.Health = current end
      end
      refreshHealth()
    elseif vital == "mana" then
      if finite(lock.max) and hero.MaxMana ~= lock.max then hero.MaxMana = lock.max end
      local available = number(hero.MaxMana)
      if type(GetHeroMaxAvailableMana) == "function" then
        local ok, value = pcall(GetHeroMaxAvailableMana)
        if ok and finite(value) then available = value end
      end
      if finite(lock.current) then
        local current = math.min(lock.current, math.max(0, available))
        if hero.Mana ~= current then hero.Mana = current end
      end
      refreshMana()
    elseif vital == "primedMana" then
      if not owns("GetHeroMaxAvailableMana") or hero.Mana > math.max(0, hero.MaxMana - lock.current) then
        M.setPrimedMana(lock.current)
      end
    elseif vital == "armor" then
      if finite(lock.current) then
        -- Armor has no user-facing maximum.  MaxHealthBuffer is only an engine
        -- capacity field; grow it when needed so the requested current armor
        -- can survive a room/system refresh, but never lock or shrink it.
        if number(hero.MaxHealthBuffer) < lock.current then hero.MaxHealthBuffer = lock.current end
        if hero.HealthBuffer ~= lock.current then hero.HealthBuffer = lock.current end
      end
      refreshHealth()
    end
  end
  local function refreshHighestElementCount()
    if type(CurrentRun) ~= "table" or type(CurrentRun.Hero) ~= "table" or type(CurrentRun.Hero.Elements) ~= "table" then return end
    local highest = 0
    -- Follow the game's own TraitElementData.BaseElement flag. Aether is a
    -- canonical element but BaseElement=false, so it must not inflate infusion
    -- requirements based on HighestBaseElementCount.
    for element, count in pairs(CurrentRun.Hero.Elements) do
      local data = type(TraitElementData) == "table" and TraitElementData[element] or nil
      if type(data) == "table" and data.BaseElement then highest = math.max(highest, number(count)) end
    end
    CurrentRun.Hero.HighestBaseElementCount = highest
  end
  local function enforceElements()
    local changed = false
    if type(CurrentRun.Hero.Elements) ~= "table" then return end
    for element, target in pairs(M.elementLocks) do
      if finite(target) and CurrentRun.Hero.Elements[element] ~= target then
        runtimeState.markMutation()
        CurrentRun.Hero.Elements[element] = target
        changed = true
      end
    end
    if changed then
      refreshHighestElementCount()
      if type(CheckActivatedTraits) == "function" then runtimeState.nativeMutation(CheckActivatedTraits, CurrentRun.Hero, { SkipPresentation = true }) end
    end
  end
  local function enforceLocks()
    if M.terminalActionUnknown then return end
    return runtimeState.protectMutation(function()
      -- Durable inventory locks remain staged while their save-backed owner is
      -- absent. Enforce them only when the same resource owner used by direct
      -- editing is resolvable; scene labels are not part of this decision.
      if M.runtimeOwners.resourceInventory() ~= nil then
        for id in pairs(M.resourceLocks) do
          if id == "Money" or type(ResourceData[id]) == "table" then enforceResource(id) end
        end
      end
      local hero = M.runtimeOwners.hero()
      if hero == nil then return end
      invincibilityProtection.restoreHits(hero)
      for vital in pairs(M.vitalLocks) do
        if M.runtimeOwners.vitalAvailable(vital) then enforceVital(vital) end
      end
      if M.runtimeOwners.elementsAvailable() then enforceElements() end
      if M.instantCastCooldown then
        if not forceCastAvailable() then
          M.featureErrors.instantCastCooldown = "Unable to keep the cast delivery weapon available"
        end
      end
      if M.rerollsLock ~= nil and M.runtimeOwners.rerollsAvailable()
          and CurrentRun.NumRerolls ~= M.rerollsLock and type(UpdateRerollUI) == "function" then
        runtimeState.markMutation()
        CurrentRun.NumRerolls = M.rerollsLock
        runtimeState.nativeMutation(UpdateRerollUI, M.rerollsLock)
      end
      if M.statTargets.dodge ~= nil and type(M.statRuntime.dodge) == "table" then
        -- There is no reliable public getter for the live LifeProperty in this
        -- build, so reapply the exact target after the game's timer update.
        setDodgeRaw(CurrentRun.Hero, M.statTargets.dodge / 100)
      end
    end, { "session", "gameState", "resources", "run", "hero" })
  end
  M.enforceLocksInternal = enforceLocks
  local function installGuard()
    if M.guardWrapper then return end
    requireFunctions("scene observer", { "UpdateTimers" })
    local original = UpdateTimers
    local wrapper
    wrapper = function(elapsed)
      if M.guardWrapper == wrapper then synchronize() end
      local result
      if M.guardWrapper == wrapper then result = M.updateWithBiomeTimerLock(original, elapsed)
      else result = original(elapsed) end
      if M.guardWrapper == wrapper then enforceLocks() end
      return result
    end
    runtimeState.markMutation()
    M.originalUpdateTimers, M.guardWrapper = original, wrapper
    UpdateTimers = wrapper
  end
  local seleneModel, hammerModel, echoModel, traitManagement
  M.catalogProjection = (function()
    local function resourceSectionKind(id)
      if string.find(id, "Gift", 1, true) then return "gifts" end
      if string.find(id, "Plant", 1, true) or string.find(id, "Seed", 1, true) then return "plants" end
      if string.find(id, "Ore", 1, true) then return "ores" end
      if string.find(id, "Fish", 1, true) then return "fish" end
      if string.find(id, "Boss", 1, true) then return "boss" end
      return "resources"
    end
    catalogs.resourceInventorySectionKinds = {
      InventoryScreen_ResourcesTab = "resources",
      InventoryScreen_GardenTab = "plants",
      InventoryScreen_GiftsTab = "gifts",
      InventoryScreen_FishTab = "fish",
    }
    local function inventoryResourceLayout()
      local order, metadata, seen = {}, {}, {}
      local categories = type(ScreenData) == "table" and type(ScreenData.InventoryScreen) == "table"
        and ScreenData.InventoryScreen.ItemCategories or nil
      if type(categories) == "table" then
        for categoryIndex, category in ipairs(categories) do
          local sectionId = type(category) == "table" and category.Name or nil
          local sectionKind = type(sectionId) == "string" and catalogs.resourceInventorySectionKinds[sectionId] or nil
          if sectionKind ~= nil then
            local itemOrder = 0
            for _, id in ipairs(category) do
              if type(id) == "string" and id ~= "Money" and not seen[id]
                  and type(ResourceData) == "table" and type(ResourceData[id]) == "table" then
                itemOrder = itemOrder + 1
                seen[id] = true
                order[#order + 1] = id
                metadata[id] = {
                  sectionId = sectionId, sectionKind = sectionKind,
                  sectionOrder = categoryIndex, itemOrder = itemOrder,
                }
              end
            end
          end
        end
      end
      -- Fallback/forward compatibility: append game resources that are not part
      -- of the Inventory screen categories in ResourceDisplayOrderData order.
      if type(ResourceDisplayOrderData) == "table" and type(ResourceData) == "table" then
        for _, id in ipairs(ResourceDisplayOrderData) do
          if type(id) == "string" and id ~= "Money" and not seen[id] and type(ResourceData[id]) == "table" then
            seen[id] = true
            order[#order + 1] = id
            metadata[id] = {
              sectionId = "", sectionKind = resourceSectionKind(id),
              sectionOrder = 999, itemOrder = #order,
            }
          end
        end
      end
      return order, metadata
    end
    local function resourceCatalog()
      local cached = M.catalogCache.resources
      if type(cached) == "table" then return cached.order, cached.metadata, cached.allowed end
      if type(ResourceDisplayOrderData) ~= "table" or type(ResourceData) ~= "table" then return {}, {}, {} end
      -- Prefer the Inventory screen's own category arrays: they are the game's
      -- source of truth for both grouping and per-category presentation order.
      -- ResourceDisplayOrderData remains the fallback for uncategorized/future
      -- resources so the catalog never silently drops a real ResourceData item.
      local order, metadata = inventoryResourceLayout()
      local allowed = {}
      for _, id in ipairs(order) do
        if type(id) == "string" and id ~= "Money" and type(ResourceData[id]) == "table" then allowed[id] = true end
      end
      -- Do not freeze the fallback-only layout if InventoryScreen has not been
      -- initialized yet; the next state call can still discover official groups.
      local categories = type(ScreenData) == "table" and type(ScreenData.InventoryScreen) == "table"
        and ScreenData.InventoryScreen.ItemCategories or nil
      if type(categories) == "table" then
        cached = { order = order, metadata = metadata, allowed = allowed }
        M.catalogCache.resources = cached
      end
      return order, metadata, allowed
    end
    local function resourceFingerprint()
      local result, append = M.observationRetention.fingerprint()
      append(GameState)
      append(type(GameState) == "table" and GameState.Resources or nil)
      append(ResourceData)
      append(M.resourceLocks)
      local order, _, allowed = resourceCatalog()
      -- resourceCatalog may publish its stable native layout on first use. Record
      -- the post-discovery owner so the next warm request does not invalidate
      -- solely because this observation itself initialized the cache.
      append(M.catalogCache.resources)
      -- order/metadata/allowed are immutable catalog presentation for this
      -- resident source generation. Warm freshness tracks only mutable values;
      -- replacing ResourceData/catalog owners above invalidates the whole domain.
      for _, id in ipairs(order) do
        if allowed[id] then
          append(id)
          append(type(GameState) == "table"
            and type(GameState.Resources) == "table" and GameState.Resources[id] or nil)
          append(M.resourceLocks[id])
        end
      end
      return result
    end
    M.observationRetention.resourceFingerprint = resourceFingerprint
    local function resources()
      local result = setmetatable({}, arrayMeta)
      local order, metadata, allowed = resourceCatalog()
      for index, id in ipairs(order) do
        if allowed[id] then
          local presentation = metadata[id] or {}
          result[#result + 1] = {
            id = id,
            displayId = type(ResourceData[id].DisplayName) == "string" and ResourceData[id].DisplayName or id,
            count = number(GameState.Resources and GameState.Resources[id]),
            locked = M.resourceLocks[id] ~= nil, sortOrder = index,
            sectionId = presentation.sectionId or "",
            sectionKind = presentation.sectionKind or resourceSectionKind(id),
          }
        end
      end
      return result, allowed
    end
    local function officialOlympianOrder()
      local order = {}
      local list = type(CodexOrdering) == "table" and CodexOrdering.OlympianGods or nil
      if type(list) ~= "table" and type(CodexData) == "table" then list = CodexData.OlympianGods end
      if type(list) == "table" then
        for index, id in ipairs(list) do
          if type(id) == "string" then order[id] = index * 10 end
        end
      end
      return order
    end
    local function boons()
      local cached = M.catalogCache.boons
      if type(cached) == "table" then return cached.list, cached.allowed end
      local result, allowed = setmetatable({}, arrayMeta), {}
      local officialOrder = officialOlympianOrder()
      for _, entry in ipairs(catalogs.boonDefinitions) do
        if type(LootData) == "table" and type(LootData[entry.id]) == "table" then
          allowed[entry.id] = true
          result[#result + 1] = { id = entry.id, name = entry.name, sortSection = 20, sortGroup = officialOrder[entry.id] or entry.order, sortOrder = 0 }
        end
      end
      table.sort(result, function(a,b) return (a.sortGroup or 999) < (b.sortGroup or 999) end)
      if type(LootData) == "table" and (type(CodexOrdering) == "table" or type(CodexData) == "table") then
        M.catalogCache.boons = { list = result, allowed = allowed }
      end
      return result, allowed
    end
    local function officialSpecialSourceOrder()
      local order, codexRank = {}, {}
      if type(CodexOrdering) == "table" then
        local chapters = CodexOrdering.Order
        if type(chapters) ~= "table" then chapters = { "ChthonicGods", "OlympianGods", "OtherDenizens" } end
        for chapterIndex, chapterName in ipairs(chapters) do
          local entries = CodexOrdering[chapterName]
          if type(entries) == "table" then
            for itemIndex, id in ipairs(entries) do
              if type(id) == "string" then codexRank[id] = chapterIndex * 1000 + itemIndex end
            end
          end
        end
      end
      for sourceId, codexId in pairs(catalogs.specialSourceCodexIds) do
        if codexRank[codexId] then order[sourceId] = codexRank[codexId] end
      end
      return order
    end
    -- Exact acquisition applies the caller's rarity and level; the Boon Rarity
    -- panel governs naturally offered boons only. What a target accepts is
    -- native trait data: its own RarityLevels in the game's
    -- TraitRarityData.RarityValues order (a single entry for a fixed
    -- Legendary/Duo definition), and native stacking, which Pom eligibility
    -- denies to BlockStacking and duration (RemainingUses) traits. Hammer
    -- upgrades rarify natively (UpgradeHammers) but never stack. Selene, Echo's
    -- previous-run grant and Arachne's outfit fix rarity and level through
    -- their own native owner, so their targets accept neither.
    local function orderedRarities(levels)
      local result = setmetatable({}, arrayMeta)
      local values = type(TraitRarityData) == "table" and TraitRarityData.RarityValues or nil
      if type(levels) ~= "table" or type(values) ~= "table" then return result end
      for rarity in pairs(levels) do
        if finite(values[rarity]) then result[#result + 1] = rarity end
      end
      table.sort(result, function(a, b)
        if values[a] ~= values[b] then return values[a] < values[b] end
        return a < b
      end)
      return result
    end
    -- The whole native rarity scale in the same order. A frontend offering one
    -- rarity choice for several targets orders that choice by this list; the
    -- per-target lists above are subsequences of it.
    local function rarityOrder()
      return orderedRarities(type(TraitRarityData) == "table" and TraitRarityData.RarityValues or nil)
    end
    local function nativeStackable(definition)
      return type(definition) == "table" and not definition.BlockStacking
        and definition.RemainingUses == nil
    end
    local function acquisitionOptions(mode, traitName)
      local definition = type(TraitData) == "table" and TraitData[traitName] or nil
      local options = { rarities = setmetatable({}, arrayMeta), supportsLevel = false }
      if (mode == "ordinaryNative" or mode == "direct" or mode == "chaosBlessing"
          or mode == "hammerNative") and type(definition) == "table" then
        options.rarities = orderedRarities(definition.RarityLevels)
        options.supportsLevel = mode ~= "hammerNative" and nativeStackable(definition)
      end
      return options
    end
    -- An exact Chaos curse is paired with a blessing drawn from the native pool
    -- at operation time, and the pair takes the blessing's rarity and level.
    local function chaosCounterpartOptions(blessingNames)
      local levels, supportsLevel = {}, false
      for _, name in ipairs(blessingNames) do
        local options = acquisitionOptions("chaosBlessing", name)
        for _, rarity in ipairs(options.rarities) do levels[rarity] = true end
        supportsLevel = supportsLevel or options.supportsLevel
      end
      return { rarities = orderedRarities(levels), supportsLevel = supportsLevel }
    end
    local function orderedTraitIds(traits)
      local result, found = {}, {}
      if type(traits) ~= "table" or type(TraitData) ~= "table" then return result end
      local function add(name)
        if type(name) == "string" and type(TraitData[name]) == "table" and not found[name] then
          found[name] = true; result[#result + 1] = name
        end
      end
      -- Array order is the closest thing to an official presentation order for
      -- in-person boon pools. Preserve it before considering keyed fallbacks.
      for _, value in ipairs(traits) do
        if type(value) == "string" then add(value)
        elseif type(value) == "table" then add(value.TraitName or value.Name) end
      end
      local fallback = {}
      for key, value in pairs(traits) do
        local name
        if type(value) == "string" then name = value
        elseif type(value) == "table" then name = value.TraitName or value.Name
        elseif type(key) == "string" and (value == true or finite(value)) then name = key end
        if type(name) == "string" and not found[name] then fallback[#fallback + 1] = name end
      end
      table.sort(fallback)
      for _, name in ipairs(fallback) do add(name) end
      return result
    end
    local function sortRewards(result)
      table.sort(result, function(a, b)
        local sa, sb = a.sortSection or 999, b.sortSection or 999
        if sa ~= sb then return sa < sb end
        local ga, gb = a.sortGroup or 999, b.sortGroup or 999
        if ga ~= gb then return ga < gb end
        local oa, ob = a.sortOrder or 999, b.sortOrder or 999
        if oa ~= ob then return oa < ob end
        return a.id < b.id
      end)
    end

    local function includeManagedInventory(result, allowed)
      local listed = {}
      for _, entry in ipairs(result) do
        if entry.group == "exact" then listed[entry.trait] = true end
      end
      local targets = traitManagement.unlistedTargets(listed)
      if #targets == 0 then return result, allowed end

      -- Keep the native reward cache independent of mounted instances. The
      -- inventory join is fresh for this Run/Hero and never grants an effect
      -- merely because Boon Management can observe it.
      local joined, joinedAllowed, nativeTargets = setmetatable({}, arrayMeta), {}, {}
      for _, entry in ipairs(result) do joined[#joined + 1] = entry end
      for id, entry in pairs(allowed) do
        joinedAllowed[id] = entry
        if entry.group == "exact" and type(entry.trait) == "string"
            and (nativeTargets[entry.trait] == nil or id < nativeTargets[entry.trait].id) then
          nativeTargets[entry.trait] = entry
        end
      end
      for _, target in ipairs(targets) do
        -- Invested Selene nodes and mounted, ineligible Hammer upgrades retain
        -- their native acquisition identity and its current owner validation.
        local entry = nativeTargets[target.name]
        if entry == nil then
          entry = {
            id = "managed:" .. target.name, name = target.name, trait = target.name,
            kind = "trait", group = "exact", acquisitionMode = "managedObserved",
            family = target.family, sourceId = target.sourceId, displayId = target.displayId,
            rarities = setmetatable({}, arrayMeta), supportsLevel = false,
            sortSection = 25, sortGroup = 900, sortOrder = 0,
          }
        end
        joined[#joined + 1] = entry
        joinedAllowed[entry.id] = entry
      end
      sortRewards(joined)
      return joined, joinedAllowed
    end

    local previousCatalog, catalogRevision = nil, 0
    local function catalogContext()
      local selene = seleneModel.catalogSignature()
      local hammer = hammerModel.catalogSignature()
      local echo = echoModel.catalogSignature()
      -- A Lua generation outlives runs, loadouts and mounted-only rows. Keep
      -- native identities local and transmit just a small monotonic revision.
      local fields, append = M.observationRetention.fingerprint()
      append(selene); append(hammer); append(echo)
      append(CurrentRun); append(GameState)
      append(type(GameState) == "table" and GameState.EquippedFamiliar or nil)
      append(type(GameState) == "table" and GameState.LastAwardTrait or nil)
      local owner = M.runtimeOwners.traitInventory()
      append(owner and owner.hero)
      for _, trait in ipairs(owner and owner.traits or {}) do
        if type(trait) == "table" and type(trait.Name) == "string" and trait.Name ~= "" then
          append(trait.Name); append(trait.Slot); append(trait.CustomTitle)
          append(trait.LootDataName); append(trait.SourceId); append(trait.BiomeStateTrait)
          append(trait.IsHammerTrait); append(trait.IsWeaponEnchantment); append(trait.RequiredWeapon)
        end
      end
      if not M.observationRetention.sameFingerprint(previousCatalog, fields) then
        previousCatalog = fields
        catalogRevision = catalogRevision + 1
      end
      return { revision = catalogRevision, selene = selene, hammer = hammer, echo = echo }
    end

    local function rewards(context)
      local cached = M.catalogCache.rewards
      context = context or catalogContext()
      local seleneSignature, hammerSignature, echoSignature = context.selene, context.hammer, context.echo
      if type(cached) == "table"
          and cached.seleneSignature == seleneSignature
          and cached.hammerSignature == hammerSignature
          and cached.echoSignature == echoSignature then
        return includeManagedInventory(cached.list, cached.allowed)
      end
      local result, allowed = setmetatable({}, arrayMeta), {}
      local officialSourceOrder = officialSpecialSourceOrder()
      local familyTitles = {
        money = "金币", centaurHeart = "半人马之心", centaurSoul = "半人马之魂", soulTonic = "灵魂之水",
        healing = "恢复", armor = "护甲", hammer = "狄德勒斯之锤", pom = "力量石榴",
        utility = "其他局内奖励", meta = "局外资源奖励",
        metaHarvest = "采集与杂项资源", metaBoss = "首领资源", metaAdvanced = "高阶资源", element = "元素奖励", shop = "商店商品", well = "卡戎之井",
      }
      local knownBoonIds = {}
      for _, entry in ipairs(catalogs.boonDefinitions) do knownBoonIds[entry.id] = true end
      local function addDefinition(entry)
        if allowed[entry.id] then return end
        local traitId = entry.trait
        if traitId == nil and entry.kind == "trait" then traitId = string.match(entry.id, "^trait:(.+)$") end
        local exists = (entry.kind == "loot" and type(LootData) == "table" and type(LootData[entry.id]) == "table")
          or (entry.kind == "consumable" and type(ConsumableData) == "table" and type(ConsumableData[entry.id]) == "table")
          or (entry.kind == "trait" and type(TraitData) == "table" and type(TraitData[traitId]) == "table")
        if exists then
          local section = entry.group == "pickup" and 10 or (entry.group == "exact" and 25 or 30)
          allowed[entry.id] = {
            id = entry.id, name = entry.name, category = entry.category, group = entry.group or "pickup", kind = entry.kind,
            family = entry.family, trait = traitId, storeTrait = entry.storeTrait, spawnMode = entry.spawnMode,
            acquisitionMode = entry.acquisitionMode, spellName = entry.spellName, sortSection = section,
            sortGroup = (entry.group == "special" or entry.group == "exact")
              and (officialSourceOrder[entry.sourceId] or entry.familyOrder or 999) or (entry.familyOrder or 0),
            sortOrder = entry.itemOrder or 0, sourceId = entry.sourceId, sourceName = entry.sourceName,
            sectionTitle = (entry.group == "special" or entry.group == "exact") and entry.sourceName or familyTitles[entry.family],
          }
          result[#result + 1] = allowed[entry.id]
        end
      end
      for _, entry in ipairs(catalogs.rewardDefinitions) do addDefinition(entry) end

      -- RewardStoreData is the game's authoritative list of room reward pools.
      -- Add any direct LootData/ConsumableData entries that are not yet in our
      -- curated catalog. This prevents the trainer catalog from silently going
      -- stale when Supergiant adds or rearranges rewards.
      if type(RewardStoreData) == "table" then
        local storeNames = {}
        for storeName, store in pairs(RewardStoreData) do
          if storeName ~= "InvalidOverrides" and type(store) == "table" then storeNames[#storeNames + 1] = storeName end
        end
        table.sort(storeNames)
        local discovered, seenDiscovered = {}, {}
        for _, storeName in ipairs(storeNames) do
          local store = RewardStoreData[storeName]
          for _, definition in ipairs(store) do
            local id = type(definition) == "table" and definition.Name or nil
            if type(id) == "string" and not seenDiscovered[id] then
              seenDiscovered[id] = true
              local kind = type(ConsumableData) == "table" and type(ConsumableData[id]) == "table" and "consumable" or nil
              if kind == nil and type(LootData) == "table" and type(LootData[id]) == "table" then kind = "loot" end
              if kind ~= nil and not allowed[id] and not knownBoonIds[id] then
                discovered[#discovered + 1] = { id = id, kind = kind, store = storeName }
              end
            end
          end
        end
        table.sort(discovered, function(a, b) return a.id < b.id end)
        for index, entry in ipairs(discovered) do
          addDefinition({
            id = entry.id, name = entry.id, category = "其他房间奖励", kind = entry.kind,
            group = "pickup", family = "runtimeReward", familyOrder = 90, itemOrder = index,
          })
          if allowed[entry.id] then allowed[entry.id].sectionTitle = "其他房间奖励" end
        end
      end

      local officialGodOrder = officialOlympianOrder()
      for _, entry in ipairs(catalogs.boonDefinitions) do
        local item = { id = entry.id, name = entry.name, category = "奥林匹斯的祝福", group = "olympian", kind = "loot", sortSection = 20, sortGroup = officialGodOrder[entry.id] or entry.order, sortOrder = 0, sectionTitle = "奥林匹斯诸神" }
        if type(LootData) == "table" and type(LootData[entry.id]) == "table" then allowed[entry.id] = item; result[#result + 1] = item end
      end
      -- Exact ordinary acquisition is projected from the same native GodLoot
      -- sources that own eligibility/replacement. These rows are catalog targets,
      -- not authorization to bypass the source's operation-time rules.
      for _, entry in ipairs(catalogs.boonDefinitions) do
        local source = type(LootData) == "table" and LootData[entry.id] or nil
        if type(source) == "table" then
          local seen, ordered = {}, {}
          local function collectExact(pool)
            for _, traitName in ipairs(orderedTraitIds(pool)) do
              if not seen[traitName] then
                seen[traitName] = true
                ordered[#ordered + 1] = traitName
              end
            end
          end
          collectExact(source.PriorityUpgrades)
          collectExact(source.WeaponUpgrades)
          collectExact(source.Traits)
          for index, traitName in ipairs(ordered) do
            local id = "exact:" .. entry.id .. ":" .. traitName
            if not allowed[id] then
              local options = acquisitionOptions("ordinaryNative", traitName)
              local item = {
                id = id, name = traitName, category = "奥林匹斯的祝福", group = "exact", kind = "trait",
                trait = traitName, family = "olympianHermes", sourceId = entry.id, sourceName = entry.name,
                sectionTitle = entry.name, acquisitionMode = "ordinaryNative",
                rarities = options.rarities, supportsLevel = options.supportsLevel,
                sortSection = 25, sortGroup = officialGodOrder[entry.id] or entry.order or 999, sortOrder = index,
              }
              allowed[id] = item
              result[#result + 1] = item
            end
          end
        end
      end

      -- Chaos exact targets remain paired lifecycle choices. Selecting one
      -- exact phase narrows only that side of TrialUpgrade; the counterpart is
      -- still chosen from the target build's eligible native pool at operation time.
      local chaosSource = type(LootData) == "table" and LootData.TrialUpgrade or nil
      if type(chaosSource) == "table" and chaosSource.TransformingTraits then
        local chaosOrder = officialSourceOrder.Chaos or 20
        local counterpartOptions = chaosCounterpartOptions(orderedTraitIds(chaosSource.PermanentTraits))
        local function addChaosExactRows(pool, prefix, mode, sectionTitle, orderOffset)
          for index, traitName in ipairs(orderedTraitIds(pool)) do
            local id = "chaos:" .. prefix .. ":" .. traitName
            if not allowed[id] then
              local options = mode == "chaosCurse" and counterpartOptions
                or acquisitionOptions(mode, traitName)
              local item = {
                id = id, name = traitName, category = "卡俄斯的祝福", group = "exact", kind = "trait",
                trait = traitName, family = "chaos", sourceId = "Chaos", sourceName = "卡俄斯",
                sectionTitle = sectionTitle, acquisitionMode = mode,
                rarities = options.rarities, supportsLevel = options.supportsLevel,
                sortSection = 25, sortGroup = chaosOrder + orderOffset, sortOrder = index,
              }
              allowed[id] = item
              result[#result + 1] = item
            end
          end
        end
        addChaosExactRows(chaosSource.PermanentTraits, "blessing", "chaosBlessing", "卡俄斯的祝福", 0)
        addChaosExactRows(chaosSource.TemporaryTraits, "curse", "chaosCurse", "卡俄斯的祝福", 1)
      end

      -- Selene exact targets are projected from the native spell owner. Main
      -- Hexes come from SpellData; talents come only from the current generated
      -- Path of Stars rather than the global TraitData talent universe.
      if type(SpellData) == "table" and type(TraitData) == "table" then
        local seleneOrder = officialSourceOrder.Selene or 10
        local spellNames = {}
        for spellName, spellData in pairs(SpellData) do
          if type(spellName) == "string" and type(spellData) == "table"
              and not spellData.Skip
              and not (type(spellData.GameStateRequirements) == "table"
                and spellData.GameStateRequirements.Skip)
              and type(spellData.TraitName) == "string"
              and type(TraitData[spellData.TraitName]) == "table" then
            spellNames[#spellNames + 1] = spellName
          end
        end
        table.sort(spellNames)
        for index, spellName in ipairs(spellNames) do
          local spellData = SpellData[spellName]
          local id = "selene:spell:" .. spellName
          local item = {
            id = id, name = spellData.TraitName, category = "角色奖励", group = "exact", kind = "trait",
            trait = spellData.TraitName, family = "hex", sourceId = "Selene", sourceName = "塞勒涅",
            sectionTitle = "塞勒涅", acquisitionMode = "seleneSpell", spellName = spellName,
            rarities = setmetatable({}, arrayMeta), supportsLevel = false,
            sortSection = 25, sortGroup = seleneOrder, sortOrder = index,
          }
          allowed[id] = item
          result[#result + 1] = item
        end

        local slotted = seleneModel.currentSpell()
        if type(slotted) == "table" and type(slotted.Name) == "string"
            and type(slotted.Talents) == "table" then
          local talentNames, seenTalents, availableTalents = {}, {}, {}
          for _, column in ipairs(slotted.Talents) do
            for _, node in pairs(type(column) == "table" and column or {}) do
              if type(node) == "table" and type(node.Name) == "string"
                  and type(TraitData[node.Name]) == "table" then
                if not seenTalents[node.Name] then
                  seenTalents[node.Name] = true
                  talentNames[#talentNames + 1] = node.Name
                end
                if not node.Invested then availableTalents[node.Name] = true end
              end
            end
          end
          table.sort(talentNames)
          for index, traitName in ipairs(talentNames) do
            local id = "selene:talent:" .. slotted.Name .. ":" .. traitName
            local item = {
              id = id, name = traitName, category = "角色奖励", group = "exact", kind = "trait",
              trait = traitName, family = "hexTalent", sourceId = "Selene", sourceName = "塞勒涅",
              sectionTitle = "繁星之路", acquisitionMode = "seleneTalent", spellName = slotted.Name,
              rarities = setmetatable({}, arrayMeta), supportsLevel = false,
              sortSection = 25, sortGroup = seleneOrder + 1, sortOrder = index,
            }
            allowed[id] = item
            if availableTalents[traitName] then result[#result + 1] = item end
          end
        end
      end

      -- Echo's previous-run blessing is an owner action, not a trait target.
      -- Project the concrete God boons from the latest run history directly so
      -- exact acquisition never opens/waits on Echo's random three-choice menu.
      do
        local echoOrder = officialSourceOrder.Echo or 60
        for index, target in ipairs(echoModel.catalogTargets()) do
          local id = "echo:lastRun:" .. target.name
          local item = {
            id = id, name = target.name, category = "角色奖励", group = "exact", kind = "trait",
            trait = target.name, family = "Echo", sourceId = "Echo", sourceName = "回声",
            sectionTitle = "上局祝福", acquisitionMode = "echoLastRunExact",
            rarities = setmetatable({}, arrayMeta), supportsLevel = false,
            sortSection = 25, sortGroup = echoOrder, sortOrder = index,
          }
          allowed[id] = item
          result[#result + 1] = item
        end
      end


      -- Daedalus Hammer exact targets are the game's current native eligibility
      -- for the equipped weapon/aspect.  Mounted targets remain in the internal
      -- allowed map only so an identical completed request can return its receipt
      -- after the game removes that target from the visible eligible pool.
      do
        local visibleNames, allowedNames = hammerModel.catalogNames()
        local visible = {}
        for _, name in ipairs(visibleNames) do visible[name] = true end
        local hammerOrder = 850
        for index, traitName in ipairs(allowedNames) do
          local id = "hammer:" .. traitName
          local options = acquisitionOptions("hammerNative", traitName)
          local item = {
            id = id, name = traitName, category = "角色奖励", group = "exact", kind = "trait",
            trait = traitName, family = "hammer", sourceId = "WeaponUpgrade",
            sourceName = "狄德勒斯之锤", sectionTitle = "狄德勒斯之锤",
            acquisitionMode = "hammerNative",
            rarities = options.rarities, supportsLevel = options.supportsLevel,
            sortSection = 25, sortGroup = hammerOrder, sortOrder = index,
          }
          allowed[id] = item
          if visible[traitName] then result[#result + 1] = item end
        end
      end

      local buckets = {}
      for _, source in ipairs(catalogs.specialSourceDefinitions) do buckets[source.id] = { seen = {}, traits = {} } end
      local function collect(sourceId, traits)
        local bucket = buckets[sourceId]
        if not bucket then return end
        for _, traitName in ipairs(orderedTraitIds(traits)) do
          if not bucket.seen[traitName] then bucket.seen[traitName] = true; bucket.traits[#bucket.traits + 1] = traitName end
        end
      end
      if type(UnitSetData) == "table" then
        for setKey, unitSet in pairs(UnitSetData) do
          if type(unitSet) == "table" then
            for unitKey, unit in pairs(unitSet) do
              if type(unit) == "table" then
                local speaker = type(unit.SpeakerName) == "string" and unit.SpeakerName or ""
                local sourceId = catalogs.specialTraitSources[speaker] and speaker or nil
                if sourceId == nil and type(unitKey) == "string" then
                  for _, source in ipairs(catalogs.specialSourceDefinitions) do
                    if string.find(unitKey, source.id, 1, true) then sourceId = source.id; break end
                  end
                end
                if sourceId == nil and type(setKey) == "string" then
                  for _, source in ipairs(catalogs.specialSourceDefinitions) do
                    if string.find(setKey, source.id, 1, true) then sourceId = source.id; break end
                  end
                end
                if sourceId then collect(sourceId, unit.Traits) end
              end
            end
          end
        end
      end
      for _, source in ipairs(catalogs.specialSourceDefinitions) do
        local bucket = buckets[source.id]
        for index, traitName in ipairs(bucket and bucket.traits or {}) do
          local id = "trait:" .. traitName
          if not allowed[id] and not catalogs.nativeChoiceOnlyTraits[traitName] then
            local mode = source.id == "Arachne" and "costume" or "direct"
            local options = acquisitionOptions(mode, traitName)
            local item = {
              id = id, name = traitName, category = "角色奖励", group = "exact", kind = "trait", trait = traitName,
              family = source.id, sourceId = source.id, sourceName = source.name, sectionTitle = source.name,
              nativeChoice = catalogs.nativeSpecialChoiceSources[source.id] == true,
              acquisitionMode = mode,
              rarities = options.rarities, supportsLevel = options.supportsLevel,
              sortSection = 25, sortGroup = officialSourceOrder[source.id] or catalogs.specialTraitSourceOrder[source.id] or 999, sortOrder = index,
            }
            allowed[id] = item; result[#result + 1] = item
          end
        end
      end
      local function addManagedTrait(id, name, family, mode, sourceId, displayId, order)
        if allowed[id] ~= nil or type(TraitData) ~= "table" or type(TraitData[name]) ~= "table" then
          return
        end
        local item = {
          id = id, name = name, group = "exact", kind = "trait", trait = name,
          displayId = displayId, family = family, sourceId = sourceId, acquisitionMode = mode,
          rarities = setmetatable({}, arrayMeta), supportsLevel = false,
          sortSection = 25, sortGroup = 900, sortOrder = order or 0,
        }
        allowed[id] = item
        result[#result + 1] = item
      end
      for name, effect in pairs(catalogs.standaloneEffects) do
        addManagedTrait("effect:" .. name, name, effect.family or "other", "standaloneEffect", effect.source or effect.weapon)
      end
      local rack = type(ScreenData) == "table" and ScreenData.KeepsakeRack or nil
      for index, name in ipairs(orderedTraitIds(type(rack) == "table" and rack.ItemOrder or nil)) do
        addManagedTrait("keepsake:" .. name, name, "keepsake", "keepsake", nil, nil, index)
      end
      for _, entry in ipairs(catalogs.rewardDefinitions) do
        if entry.storeTrait then
          addManagedTrait("temporary:" .. entry.trait, entry.trait, "temporary", "storeTrait", nil, nil, entry.itemOrder)
        end
      end
      if type(StoreData) == "table" and type(StoreData.RoomShop) == "table" then
        local shop = StoreData.RoomShop
        for _, name in ipairs(orderedTraitIds(shop.Traits)) do
          addManagedTrait("temporary:" .. name, name, "temporary", "storeTrait")
        end
        local healing = type(shop.HealingOffers) == "table" and shop.HealingOffers.WeightedList or nil
        for _, offer in ipairs(type(healing) == "table" and healing or {}) do
          if type(offer) == "table" and offer.Type == "Trait" and type(offer.Name) == "string" then
            addManagedTrait("temporary:" .. offer.Name, offer.Name, "temporary", "storeTrait")
          end
        end
      end
      local primaryWeapons = type(WeaponSets) == "table" and WeaponSets.HeroPrimaryWeapons or nil
      local weaponScreen = type(ScreenData) == "table" and ScreenData.WeaponUpgradeScreen or nil
      local aspectsByWeapon = type(weaponScreen) == "table" and weaponScreen.DisplayOrder or nil
      for _, weapon in ipairs(type(primaryWeapons) == "table" and primaryWeapons or {}) do
        local data = type(WeaponData) == "table" and WeaponData[weapon] or nil
        local base = type(data) == "table" and data.DummyTraitName or nil
        if type(base) == "string" then
          addManagedTrait("weapon:" .. base, base, "weaponAspect", "weaponBase", weapon, weapon, 0)
        end
        local aspects = type(aspectsByWeapon) == "table" and aspectsByWeapon[weapon] or nil
        for aspectIndex, name in ipairs(orderedTraitIds(aspects)) do
          addManagedTrait("weapon:" .. name, name, "weaponAspect", "weaponAspect", weapon, nil, aspectIndex)
        end
      end
      for card, data in pairs(type(MetaUpgradeCardData) == "table" and MetaUpgradeCardData or {}) do
        if type(data) == "table" and type(data.TraitName) == "string" and not data.DebugOnly then
          addManagedTrait("arcana:" .. card, data.TraitName, "arcana", "arcana", card)
        end
      end
      for owner, data in pairs(type(FamiliarData) == "table" and FamiliarData or {}) do
        local names = type(data) == "table" and data.TraitNames or nil
        for index, name in ipairs(orderedTraitIds(names)) do
          addManagedTrait("familiar:" .. owner .. ":" .. name, name, "familiar", "familiar", owner, nil, index)
        end
      end
      local biomeStates = type(BiomeStateData) == "table" and BiomeStateData.BiomeStates or nil
      for state, data in pairs(type(biomeStates) == "table" and biomeStates or {}) do
        if type(data) == "table" and type(data.TraitName) == "string" then
          addManagedTrait("biome:" .. data.TraitName, data.TraitName, "biomeState", "biomeState", state)
        end
      end
      sortRewards(result)
      if type(LootData) == "table" and type(ConsumableData) == "table"
          and type(RewardStoreData) == "table" and type(UnitSetData) == "table" and type(TraitData) == "table" then
        M.catalogCache.rewards = {
          list = result, allowed = allowed, seleneSignature = seleneSignature,
          hammerSignature = hammerSignature, echoSignature = echoSignature,
        }
      end
      return includeManagedInventory(result, allowed)
    end
    return {
      resourceCatalog = resourceCatalog,
      resources = resources,
      boons = boons,
      orderedTraitIds = orderedTraitIds,
      acquisitionOptions = acquisitionOptions,
      rarityOrder = rarityOrder,
      rewards = rewards,
      catalogContext = catalogContext,
    }
  end)()
  catalogs.specialSourceCodexIds = {
    Selene = "SpellDrop", Chaos = "TrialUpgrade",
    Artemis = "NPC_Artemis_01", Athena = "NPC_Athena_01", Dionysus = "NPC_Dionysus_01",
    Echo = "NPC_Echo_01", Hades = "NPC_Hades_Field_01", Narcissus = "NPC_Narcissus_01",
    Circe = "NPC_Circe_01", Icarus = "NPC_Icarus_01", Medea = "NPC_Medea_01",
    Arachne = "NPC_Arachne_01",
  }
  seleneModel = (function()
    local function currentSpell()
      local hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      local slotted = type(hero) == "table" and hero.SlottedSpell or nil
      return type(slotted) == "table" and slotted or nil
    end

    local function talentNodes(traitName, invested)
      local result = setmetatable({}, arrayMeta)
      local slotted = currentSpell()
      local talents = slotted and slotted.Talents or nil
      if type(traitName) ~= "string" or type(talents) ~= "table" then return result end
      for depth, column in ipairs(talents) do
        if type(column) == "table" then
          for slot, node in pairs(column) do
            if type(node) == "table" and node.Name == traitName
                and (invested == nil or not not node.Invested == invested) then
              result[#result + 1] = { depth = depth, slot = slot, node = node }
            end
          end
        end
      end
      table.sort(result, function(a, b)
        if a.depth ~= b.depth then return a.depth < b.depth end
        return tostring(a.slot) < tostring(b.slot)
      end)
      return result
    end

    local function catalogSignature()
      local slotted = currentSpell()
      if type(slotted) ~= "table" then return "none" end
      local parts = { tostring(slotted.Name or ""), tostring(slotted.TraitName or "") }
      for depth, column in ipairs(type(slotted.Talents) == "table" and slotted.Talents or {}) do
        local keys = {}
        for slot in pairs(type(column) == "table" and column or {}) do keys[#keys + 1] = slot end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, slot in ipairs(keys) do
          local node = column[slot]
          if type(node) == "table" and type(node.Name) == "string" then
            parts[#parts + 1] = table.concat({
              tostring(depth), tostring(slot), node.Name,
              node.Invested and "1" or "0", tostring(node.Rarity or ""),
            }, ":")
          end
        end
      end
      return table.concat(parts, "|")
    end

    local function investedTalentNames(slotted)
      local names = {}
      for _, column in ipairs(type(slotted) == "table" and slotted.Talents or {}) do
        for _, node in pairs(type(column) == "table" and column or {}) do
          if type(node) == "table" and node.Invested and type(node.Name) == "string" then
            names[node.Name] = true
          end
        end
      end
      return names
    end

    local function teardown(nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      local slotted = currentSpell()
      if type(slotted) ~= "table" then return nil end
      requireFunctions("Selene spell teardown", {
        "HeroHasTrait", "RemoveTrait", "UnequipWeapon", "UpdateTalentPointInvestedCache",
      })
      local hero = CurrentRun.Hero
      for traitName in pairs(investedTalentNames(slotted)) do
        while HeroHasTrait(traitName) do
          nativeOperations.validateOwner(nativeOwner)
          RemoveTrait(hero, traitName, { Silent = true, SkipExpire = true })
          nativeOperations.validateOwner(nativeOwner)
        end
        nativeOperations.validateOwner(nativeOwner)
      end
      local mainTraitName = slotted.TraitName
      local mainTrait = nil
      for _, trait in ipairs(hero.Traits or {}) do
        if type(trait) == "table" and trait.Name == mainTraitName then
          mainTrait = trait
          break
        end
      end
      if type(mainTrait) ~= "table" and type(mainTraitName) == "string"
          and type(TraitData) == "table" then
        mainTrait = TraitData[mainTraitName]
      end
      if type(mainTrait) == "table" and type(SpellUnreadyPresentation) == "function" then
        pcall(SpellUnreadyPresentation, mainTrait)
        nativeOperations.validateOwner(nativeOwner)
      elseif type(SessionMapState) == "table" then
        SessionMapState.SpellWorldReadyFx = nil
      end
      if type(MapState) == "table" then MapState.ActiveSpellPresentation = nil end
      for _, weaponName in pairs(type(mainTrait) == "table" and mainTrait.PreEquipWeapons or {}) do
        UnequipWeapon({
          DestinationId = hero.ObjectId, Name = weaponName, UnloadPackages = false,
        })
        nativeOperations.validateOwner(nativeOwner)
        if type(MapState) == "table" and type(MapState.EquippedWeapons) == "table" then
          MapState.EquippedWeapons[weaponName] = nil
        end
      end
      if type(mainTraitName) == "string" then
        while HeroHasTrait(mainTraitName) do
          nativeOperations.validateOwner(nativeOwner)
          RemoveTrait(hero, mainTraitName, { Silent = true, SkipExpire = true })
          nativeOperations.validateOwner(nativeOwner)
        end
        nativeOperations.validateOwner(nativeOwner)
      end
      hero.SlottedSpell = nil
      CurrentRun.SpellCharge = 0
      CurrentRun.AllSpellInvestedCache = false
      CurrentRun.AllUniqueSpellInvestedCache = false
      if type(SessionMapState) == "table" then SessionMapState.PendingSpellChanges = nil end
      UpdateTalentPointInvestedCache()
      nativeOperations.validateOwner(nativeOwner)
      return mainTraitName
    end

    local function applySpell(spellName, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      requireFunctions("Selene spell acquisition", {
        "DeepCopyTable", "CreateTalentTree", "AddTraitToHero", "UpdateTalentPointInvestedCache",
      })
      local spellData = type(SpellData) == "table" and SpellData[spellName] or nil
      if type(spellData) ~= "table" or spellData.Skip
          or (type(spellData.GameStateRequirements) == "table" and spellData.GameStateRequirements.Skip)
          or type(spellData.TraitName) ~= "string" then
        error("Selene spell target is unavailable")
      end
      local slotted = DeepCopyTable(spellData)
      nativeOperations.validateOwner(nativeOwner)
      slotted.Name = spellName
      local talents = CreateTalentTree(spellData)
      nativeOperations.validateOwner(nativeOwner)
      slotted.Talents = DeepCopyTable(talents)
      nativeOperations.validateOwner(nativeOwner)
      slotted.HasDuoTalent = false
      for _, column in ipairs(slotted.Talents or {}) do
        for _, node in pairs(type(column) == "table" and column or {}) do
          local talentData = type(node) == "table" and type(TraitData) == "table"
            and TraitData[node.Name] or nil
          if type(talentData) == "table" and talentData.IsDuoBoon then
            slotted.HasDuoTalent = true
            break
          end
        end
        if slotted.HasDuoTalent then break end
      end

      teardown(nativeOwner)
      requireFunctions("Selene spell acquisition", { "HeroHasTrait" })
      local ok, added = pcall(AddTraitToHero, {
        TraitName = spellData.TraitName, SkipNewTraitHighlight = true,
      })
      nativeOperations.validateOwner(nativeOwner)
      if not ok or type(added) ~= "table" then
        local mounted = HeroHasTrait(spellData.TraitName)
        nativeOperations.validateOwner(nativeOwner)
        if mounted then
          CurrentRun.Hero.SlottedSpell = slotted
          CurrentRun.SpellCharge = 0
        end
        UpdateTalentPointInvestedCache()
        if not ok then error(added) end
        error("Selene spell acquisition failed")
      end
      CurrentRun.Hero.SlottedSpell = slotted
      CurrentRun.SpellCharge = 0

      if slotted.CheckSpellReadyOnAcquire then
        if type(added.CheckChargeFunctionName) == "string" then
          requireFunctions("Selene spell ready check", { "thread", "CallFunctionName" })
          thread(CallFunctionName, added.CheckChargeFunctionName, CurrentRun.Hero)
        end
      else
        requireFunctions("Selene spell ready presentation", { "thread", "SpellReadyPresentation" })
        thread(SpellReadyPresentation, added, 1.5)
      end
      nativeOperations.validateOwner(nativeOwner)
      UpdateTalentPointInvestedCache()
      nativeOperations.validateOwner(nativeOwner)
      return added
    end

    local function applyTalent(traitName, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      local available = talentNodes(traitName, false)
      if #available == 0 then error("Selene talent is no longer available in the current Path of Stars") end
      requireFunctions("Selene talent acquisition", {
        "HeroHasTrait", "GetHeroTrait", "AddTraitToHero", "IncreaseTraitLevel",
        "UpdateTalentPointInvestedCache",
      })
      local selected = available[1].node
      selected.Invested = true
      selected.QueuedInvested = nil
      local runtimeTrait
      local mounted = HeroHasTrait(traitName)
      nativeOperations.validateOwner(nativeOwner)
      if mounted then
        runtimeTrait = GetHeroTrait(traitName)
        nativeOperations.validateOwner(nativeOwner)
        if type(runtimeTrait) ~= "table" then error("Mounted Selene talent is unavailable") end
        local beforeLevel = tonumber(runtimeTrait.StackNum) or 1
        local ok, upgraded = pcall(IncreaseTraitLevel, runtimeTrait)
        nativeOperations.validateOwner(nativeOwner)
        local liveLevel = tonumber(runtimeTrait.StackNum) or 1
        if not ok then
          if liveLevel == beforeLevel then
            selected.Invested = false
            selected.QueuedInvested = nil
          end
          UpdateTalentPointInvestedCache()
          error(upgraded)
        end
        if type(upgraded) ~= "table" or (tonumber(upgraded.StackNum) or liveLevel) <= beforeLevel then
          if liveLevel == beforeLevel then
            selected.Invested = false
            selected.QueuedInvested = nil
          end
          UpdateTalentPointInvestedCache()
          error("Selene talent acquisition failed")
        end
        runtimeTrait = upgraded
        local base = type(TraitData) == "table" and TraitData[traitName] or nil
        if type(base) == "table" and type(base.AcquireFunctionName) == "string" then
          requireFunctions("Selene talent acquire callback", { "CallFunctionName" })
          CallFunctionName(base.AcquireFunctionName, base.AcquireFunctionArgs, runtimeTrait)
          nativeOperations.validateOwner(nativeOwner)
        end
      else
        local ok, added = pcall(AddTraitToHero, {
          TraitName = traitName, Rarity = selected.Rarity, FromLoot = true,
        })
        nativeOperations.validateOwner(nativeOwner)
        if not ok then
          local mounted = HeroHasTrait(traitName)
          nativeOperations.validateOwner(nativeOwner)
          if not mounted then
            selected.Invested = false
            selected.QueuedInvested = nil
          end
          UpdateTalentPointInvestedCache()
          error(added)
        end
        runtimeTrait = added
      end
      if type(runtimeTrait) ~= "table" then
        local mounted = HeroHasTrait(traitName)
        nativeOperations.validateOwner(nativeOwner)
        if not mounted then
          selected.Invested = false
          selected.QueuedInvested = nil
        end
        UpdateTalentPointInvestedCache()
        error("Selene talent acquisition failed")
      end
      local base = type(TraitData) == "table" and TraitData[traitName] or nil
      if type(base) == "table" and base.IsDuoBoon then
        CurrentRun.Hero.SlottedSpell.ObtainedDuoTalent = true
      end
      UpdateTalentPointInvestedCache()
      nativeOperations.validateOwner(nativeOwner)
      return runtimeTrait
    end

    return {
      currentSpell = currentSpell,
      talentNodes = talentNodes,
      catalogSignature = catalogSignature,
      teardown = teardown,
      applySpell = applySpell,
      applyTalent = applyTalent,
    }
  end)()

  hammerModel = (function()
    local parentWeapons = {
      StaffHammerTrait = "WeaponStaffSwing",
      DaggerHammerTrait = "WeaponDagger",
      AxeHammerTrait = "WeaponAxe",
      TorchHammerTrait = "WeaponTorch",
      LobHammerTrait = "WeaponLob",
      SuitHammerTrait = "WeaponSuit",
    }

    local function source()
      local value = type(LootData) == "table" and LootData.WeaponUpgrade or nil
      return type(value) == "table" and value or nil
    end

    local function sourceTraitNames()
      local result, seen = setmetatable({}, arrayMeta), {}
      local value = source()
      if value == nil then return result end
      for _, pool in ipairs({ value.PriorityUpgrades, value.WeaponUpgrades, value.Traits }) do
        for _, name in ipairs(M.catalogProjection.orderedTraitIds(pool)) do
          if not seen[name] then
            seen[name] = true
            result[#result + 1] = name
          end
        end
      end
      return result
    end

    local function sourceContains(name)
      if type(name) ~= "string" then return false end
      for _, candidate in ipairs(sourceTraitNames()) do
        if candidate == name then return true end
      end
      return false
    end

    local function ownerWeaponForDefinition(definition)
      if type(definition) ~= "table" then return nil end
      if type(definition.CodexWeapon) == "string" and definition.CodexWeapon ~= "" then
        return definition.CodexWeapon
      end
      for _, parent in ipairs(type(definition.InheritFrom) == "table" and definition.InheritFrom or {}) do
        if parentWeapons[parent] ~= nil then return parentWeapons[parent] end
      end
      return nil
    end

    local function ownerWeapon(name, runtimeTrait)
      local runtimeOwner = ownerWeaponForDefinition(runtimeTrait)
      if runtimeOwner ~= nil then return runtimeOwner end
      local definition = type(TraitData) == "table" and TraitData[name] or nil
      return ownerWeaponForDefinition(definition)
    end

    local function currentWeapon()
      if type(GetEquippedWeapon) == "function" then
        local ok, value = pcall(GetEquippedWeapon)
        if ok and type(value) == "string" and value ~= "" then return value end
      end
      local hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      local weapons = type(hero) == "table" and hero.Weapons or nil
      if type(weapons) ~= "table" then return nil end
      local candidates = {}
      for _, name in ipairs(sourceTraitNames()) do
        local weapon = ownerWeapon(name)
        if type(weapon) == "string" then candidates[weapon] = true end
      end
      local ordered = {}
      for weapon in pairs(candidates) do ordered[#ordered + 1] = weapon end
      table.sort(ordered)
      for _, weapon in ipairs(ordered) do
        if weapons[weapon] then return weapon end
      end
      return nil
    end

    local function currentAspect(weapon)
      local selected = type(GameState) == "table" and GameState.LastWeaponUpgradeName or nil
      return type(selected) == "table" and type(selected[weapon]) == "string" and selected[weapon] or ""
    end

    local function isHammerTrait(trait)
      if type(trait) ~= "table" then return false end
      if trait.IsHammerTrait then return true end
      return type(trait.Name) == "string" and sourceContains(trait.Name)
    end

    local function isRuntimeAspect(trait)
      if type(trait) ~= "table" then return false end
      if trait.IsWeaponEnchantment then return true end
      if trait.Slot ~= "Aspect" or type(trait.RequiredWeapon) ~= "string" then return false end
      if type(trait.InheritFrom) == "table" then
        for _, parent in ipairs(trait.InheritFrom) do
          if parent == "WeaponEnchantmentTrait" then return true end
        end
      end
      return false
    end

    local function ownerMatchesCurrent(name, runtimeTrait)
      local current = currentWeapon()
      if current == nil then return false end
      local owner = ownerWeapon(name, runtimeTrait)
      return owner ~= nil and owner == current
    end

    local function nativeEligible(sourceLookup)
      local names, lookup = setmetatable({}, arrayMeta), {}
      local value = source()
      if value == nil or currentWeapon() == nil or type(GetEligibleUpgrades) ~= "function" then
        return names, lookup
      end
      local ok, options = pcall(GetEligibleUpgrades, {}, value, value)
      if not ok or type(options) ~= "table" then return names, lookup end
      if sourceLookup == nil then
        sourceLookup = {}
        for _, name in ipairs(sourceTraitNames()) do sourceLookup[name] = true end
      end
      for _, option in pairs(options) do
        local name = type(option) == "table" and (option.ItemName or option.TraitName or option.Name) or option
        if type(name) == "string" and sourceLookup[name] and not lookup[name] then
          lookup[name] = true
          names[#names + 1] = name
        end
      end
      table.sort(names)
      return names, lookup
    end

    local function mountedCurrent(name)
      local hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      if type(hero) ~= "table" or type(hero.Traits) ~= "table" then return false end
      for _, trait in ipairs(hero.Traits) do
        if type(trait) == "table" and trait.Name == name and isHammerTrait(trait)
            and ownerMatchesCurrent(name, trait) then
          return true
        end
      end
      return false
    end

    local function catalogNames()
      local visible, eligibleLookup = nativeEligible()
      local allowed = setmetatable({}, arrayMeta)
      for _, name in ipairs(sourceTraitNames()) do
        if ownerMatchesCurrent(name)
            and (eligibleLookup[name] or mountedCurrent(name)) then
          allowed[#allowed + 1] = name
        end
      end
      return visible, allowed
    end

    local function catalogSignature()
      local weapon = currentWeapon()
      local parts = { tostring(weapon or ""), currentAspect(weapon) }
      -- Scan the native pool once, rather than once per mounted trait.
      local sourceLookup = {}
      for _, name in ipairs(sourceTraitNames()) do sourceLookup[name] = true end
      local eligible = nativeEligible(sourceLookup)
      for _, name in ipairs(eligible) do parts[#parts + 1] = "eligible:" .. name end
      local hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      if type(hero) == "table" then
        for _, trait in ipairs(type(hero.Traits) == "table" and hero.Traits or {}) do
          if type(trait) == "table" and (trait.IsHammerTrait or sourceLookup[trait.Name]) then
            parts[#parts + 1] = table.concat({
              "mounted", tostring(trait.Name or ""), tostring(trait.Id or ""),
              tostring(trait.Rarity or ""), tostring(ownerWeapon(trait.Name, trait) or ""),
            }, ":")
          elseif isRuntimeAspect(trait) then
            parts[#parts + 1] = table.concat({
              "aspect", tostring(trait.Name or ""), tostring(trait.Id or ""),
              tostring(trait.Rarity or ""), tostring(trait.RequiredWeapon or ""),
            }, ":")
          end
        end
      end
      return table.concat(parts, "|")
    end

    -- Native WeaponUpgrade loot is ForceCommon; a Hammer whose definition
    -- carries its own rarities is acquired at the caller's rarity instead.
    local function applyExact(name, rarity, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      local value = source()
      if value == nil or not sourceContains(name) then
        error("Selected boon is not currently eligible")
      end
      requireFunctions("exact Hammer acquisition", {
        "GetEligibleUpgrades", "GetProcessedTraitData", "AddTraitToHero",
      })
      local _, eligible = nativeEligible()
      nativeOperations.validateOwner(nativeOwner)
      if not eligible[name] then error("Selected boon is not currently eligible") end
      local processed = GetProcessedTraitData({
        Unit = CurrentRun.Hero, TraitName = name, Rarity = rarity or "Common",
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(processed) ~= "table" then error("Exact boon processing failed") end
      local added = AddTraitToHero({
        TraitData = processed,
        PreProcessedForDisplay = true,
        FromLoot = true,
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(added) ~= "table" then error("Exact boon acquisition did not return a trait") end
      if type(CurrentRun.PickedTraits) == "table" then CurrentRun.PickedTraits[name] = true end
      if type(SessionMapState) == "table" then SessionMapState.LastUpgradeChoice = name end
      return added
    end

    local function needsUnequip(trait)
      return type(trait) == "table" and type(trait.PreEquipWeapons) == "table"
        and next(trait.PreEquipWeapons) ~= nil
    end

    local function removalReady(trait)
      if type(RemoveTraitData) ~= "function" then return false end
      return not needsUnequip(trait) or type(UnequipWeapon) == "function"
    end

    local function removeMounted(trait)
      if type(trait) ~= "table" or not isHammerTrait(trait) then
        error("Trait removal is unavailable for the selected target")
      end
      requireFunctions("Hammer trait removal", { "RemoveTraitData" })
      local helperWeapons = {}
      for _, weaponName in pairs(type(trait.PreEquipWeapons) == "table" and trait.PreEquipWeapons or {}) do
        if type(weaponName) == "string" then helperWeapons[#helperWeapons + 1] = weaponName end
      end
      if #helperWeapons > 0 then requireFunctions("Hammer helper weapon removal", { "UnequipWeapon" }) end
      local instanceId = trait.Id ~= nil and tostring(trait.Id) or ""
      RemoveTraitData(CurrentRun.Hero, trait, { Silent = true, SkipExpire = true })
      for _, candidate in ipairs(CurrentRun.Hero.Traits or {}) do
        if type(candidate) == "table" and candidate.Id ~= nil
            and tostring(candidate.Id) == instanceId then
          error("Direct trait removal left the selected instance mounted")
        end
      end
      for _, weaponName in ipairs(helperWeapons) do
        local owned = false
        for _, candidate in ipairs(CurrentRun.Hero.Traits or {}) do
          for _, referenced in pairs(type(candidate) == "table"
              and type(candidate.PreEquipWeapons) == "table" and candidate.PreEquipWeapons or {}) do
            if referenced == weaponName then owned = true; break end
          end
          if owned then break end
        end
        if not owned then
          UnequipWeapon({
            DestinationId = CurrentRun.Hero.ObjectId,
            Name = weaponName,
            UnloadPackages = false,
          })
          if type(MapState) == "table" and type(MapState.EquippedWeapons) == "table" then
            MapState.EquippedWeapons[weaponName] = nil
          end
        end
      end
    end

    return {
      catalogNames = catalogNames,
      catalogSignature = catalogSignature,
      isHammerTrait = isHammerTrait,
      isRuntimeAspect = isRuntimeAspect,
      removalReady = removalReady,
      applyExact = applyExact,
      removeMounted = removeMounted,
    }
  end)()

  echoModel = (function()
    local prefix = "echo:lastRun:"

    local function previousRun()
      local history = type(GameState) == "table" and GameState.RunHistory or nil
      if type(history) ~= "table" or #history == 0 then return nil end
      local value = history[#history]
      return type(value) == "table" and value or nil
    end

    local function sourceRarity(name)
      local previous = previousRun()
      if type(previous) ~= "table" then return nil end
      if type(previous.SpecialInteractRecord) == "table" and previous.SpecialInteractRecord.Shrine then
        return nil
      end
      local cache = previous.TraitRarityCache
      if type(cache) ~= "table" or cache[name] == nil then return nil end
      local definition = type(TraitData) == "table" and TraitData[name] or nil
      if type(definition) ~= "table" or definition.ExcludeTraitFromLastRunBoonPool then return nil end
      if type(IsGodTrait) ~= "function" then return nil end
      local ok, isGod = pcall(IsGodTrait, name, { ForShop = true, ForLastRunBoon = true })
      if not ok or not isGod then return nil end
      local rarity = cache[name]
      return type(rarity) == "string" and rarity or "Common"
    end

    local function catalogTargets()
      local result = setmetatable({}, arrayMeta)
      local previous = previousRun()
      local cache = type(previous) == "table" and previous.TraitRarityCache or nil
      if type(cache) ~= "table" then return result end
      local names = {}
      for name in pairs(cache) do
        if type(name) == "string" and sourceRarity(name) ~= nil then names[#names + 1] = name end
      end
      table.sort(names)
      for _, name in ipairs(names) do
        result[#result + 1] = { name = name, rarity = sourceRarity(name) }
      end
      return result
    end

    local function catalogSignature()
      local previous = previousRun()
      if type(previous) ~= "table" then return "none" end
      local parts = {
        type(previous.SpecialInteractRecord) == "table" and previous.SpecialInteractRecord.Shrine
          and "shrine" or "ordinary",
      }
      local cache = previous.TraitRarityCache
      if type(cache) ~= "table" then return table.concat(parts, "|") end
      local names = {}
      for name in pairs(cache) do if type(name) == "string" then names[#names + 1] = name end end
      table.sort(names)
      for _, name in ipairs(names) do
        parts[#parts + 1] = tostring(name) .. ":" .. tostring(cache[name] or "")
      end
      return table.concat(parts, "|")
    end

    local function eligibleRarity(name)
      local rarity = sourceRarity(name)
      if rarity == nil then return false, nil end
      local definition = type(TraitData) == "table" and TraitData[name] or nil
      if type(definition) ~= "table" then return false, nil end
      if type(HeroHasTrait) ~= "function" or HeroHasTrait(name) then return false, nil end
      if type(IsTraitEligible) ~= "function" or not IsTraitEligible(definition) then return false, nil end
      if definition.Slot ~= nil then
        if type(HeroSlotFilled) ~= "function" or HeroSlotFilled(definition.Slot) then return false, nil end
      end
      if type(GetHeroTrait) == "function" then
        local floor = GetHeroTrait("ElementalRarityUpgradeBoon")
        if type(floor) == "table" and floor.Activated
            and (rarity == "" or rarity == "Common") then
          rarity = "Rare"
        end
      end
      return true, rarity ~= "" and rarity or "Common"
    end

    local function hiddenEntry(rewardId)
      if type(rewardId) ~= "string" or string.sub(rewardId, 1, #prefix) ~= prefix then return nil end
      local name = string.sub(rewardId, #prefix + 1)
      if name == "" or type(TraitData) ~= "table" or type(TraitData[name]) ~= "table" then return nil end
      return {
        id = rewardId, name = name, category = "角色奖励", group = "exact", kind = "trait",
        trait = name, family = "Echo", sourceId = "Echo", sourceName = "回声",
        sectionTitle = "上局祝福", acquisitionMode = "echoLastRunExact",
        rarities = setmetatable({}, arrayMeta), supportsLevel = false,
      }
    end

    local function applyPreviousRunExact(name, rarity, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      requireFunctions("Echo previous-run exact acquisition", {
        "GetProcessedTraitData", "AddTraitToHero",
      })
      local processed = GetProcessedTraitData({
        Unit = CurrentRun.Hero, TraitName = name, Rarity = rarity,
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(processed) ~= "table" then error("Echo previous-run boon acquisition failed") end

      local lootSource = GetLootSourceName(name, {
        CheckEnemyData = true, GetPackageName = true,
      })
      nativeOperations.validateOwner(nativeOwner)
      if lootSource ~= nil then
        requireFunctions("Echo previous-run package preparation", {
          "LoadPackages", "IncrementTableValue",
        })
        if type(CurrentRun.LootTypeHistory) ~= "table" then
          error("Echo previous-run boon acquisition failed")
        end
        LoadPackages({ Name = lootSource, IgnoreAssert = true })
        nativeOperations.validateOwner(nativeOwner)
        IncrementTableValue(CurrentRun.LootTypeHistory, lootSource)
        nativeOperations.validateOwner(nativeOwner)
        if type(processed.AcquireFunctionArgs) == "table"
            and processed.AcquireFunctionArgs.GlobalVoiceLines ~= nil then
          requireFunctions("Echo previous-run voice preparation", { "LoadVoiceBanks" })
          LoadVoiceBanks(lootSource, nil, true)
          nativeOperations.validateOwner(nativeOwner)
        end
      end

      local added = AddTraitToHero({
        FromLoot = true,
        TraitData = processed,
        OverwriteArgs = {
          OffsetX = -50, OffsetY = -50,
          AngleMin = 90, AngleMax = 180,
          ForceMin = 80, ForceMax = 180,
          UpwardForceMin = 300, UpwardForceMax = 700,
          ReRandomizeForcePerItem = true,
          ForceToValidLocation = false,
          KeepCollision = false,
        },
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(added) ~= "table" then error("Echo previous-run boon acquisition failed") end
      if type(SessionMapState) == "table" then SessionMapState.LastUpgradeChoice = name end
      return added
    end

    return {
      catalogTargets = catalogTargets,
      catalogSignature = catalogSignature,
      eligibleRarity = eligibleRarity,
      hiddenEntry = hiddenEntry,
      applyExact = applyPreviousRunExact,
    }
  end)()

  local statOrder, statRegistry
  local function statSupport()
    local result = {}
    for _, stat in ipairs(statOrder or {}) do
      local entry = statRegistry and statRegistry[stat] or nil
      local supported = false
      if entry ~= nil then
        if entry.support == nil then supported = true
        else
          local ok, value = pcall(entry.support)
          supported = ok and not not value
        end
      end
      result[stat] = supported
    end
    return result
  end
  local function statState(stat, hero, support)
    local entry = statRegistry and statRegistry[stat] or nil
    local value, observedPercent
    local read = entry and (entry.measurePercent or entry.value)
    if read then
      local ok, result = pcall(read, hero, support)
      if ok and finite(result) then
        if entry.measurePercent then
          -- A native bonus is already included in this measurement. Only
          -- the Trainer layer belongs in the editor and in lock-only writes.
          observedPercent = result
          value = M.statTargets[stat] or 100
        else
          value = result
        end
      end
    end
    local target = M.statLocks[stat]
    local locked = target ~= nil
    if locked and entry and entry.active then
      local ok, active = pcall(entry.active, hero, value)
      locked = ok and active == true
    end
    return { value = value, observedPercent = observedPercent, target = locked and target or nil, locked = locked }
  end
  local function statAvailableMap(support)
    local result = {}
    for _, stat in ipairs(statOrder or {}) do
      local entry = statRegistry and statRegistry[stat] or nil
      local available = false
      if support[stat] and entry ~= nil then
        if entry.available ~= nil then
          local ok, value = pcall(entry.available)
          available = ok and not not value
        end
      end
      result[stat] = available
    end
    return result
  end
  local function anyAvailableStat(available)
    for _, stat in ipairs(statOrder or {}) do if available[stat] then return true end end
    return false
  end
  local function featureAvailable(entry)
    if entry == nil or entry.available == nil then return false end
    -- Session hooks need their native entry points, not an unrelated Hero.
    -- While game packages load, absence remains dormant durable intent.
    if entry.support ~= nil then
      local ok, supported = pcall(entry.support)
      if not ok or not supported then return false end
    end
    local ok, available = pcall(entry.available)
    return ok and not not available
  end
  local featureOrder, featureRegistry
  local function featureRuntimeMaps(hero)
    local supportMap, activeMap, dormantMap = {}, {}, {}
    for _, key in ipairs(featureOrder or {}) do
      local entry = featureRegistry and featureRegistry[key] or nil
      local function evaluate(callback, default)
        if callback == nil then return default end
        local ok, value = pcall(callback, hero)
        return ok and not not value or false
      end
      supportMap[key] = entry ~= nil and evaluate(entry.support, true) or false
      activeMap[key] = entry ~= nil and evaluate(entry.active, false) or false
      local desired = false
      if entry ~= nil then
        if entry.desired ~= nil then desired = evaluate(entry.desired, false)
        else desired = not not M.desiredFeatures[key] end
      end
      local waitingForEnvironment = desired and not activeMap[key] and not featureAvailable(entry)
      if entry and (evaluate(entry.dormant, false) or waitingForEnvironment) then dormantMap[key] = true end
    end
    return supportMap, activeMap, dormantMap
  end
  -- Current-run trait/buff inventory and management capability projection.
  --
  -- The inventory remains live runtime observation. The ids below are only a
  -- target snapshot: resident generation + CurrentRun table identity + trait.Id.
  -- None is persisted, and every mutation re-resolves the selection immediately
  -- before it calls a game-owned operation.
  traitManagement = (function()
    local deferredTraitIssues = {
      other = 221,
    }
    local rarityOrder = { "Common", "Rare", "Epic", "Heroic" }
    local function isArachneCostumeChoice(name)
      if type(name) ~= "string" or type(PresetEventArgs) ~= "table" then return false end
      local choiceData = PresetEventArgs.ArachneCostumeChoices
      if type(choiceData) ~= "table" or type(choiceData.UpgradeOptions) ~= "table" then return false end
      for _, option in pairs(choiceData.UpgradeOptions) do
        if type(option) == "table" and option.ItemName == name then return true end
      end
      return false
    end

    local function isArachneCostumeTrait(name)
      if type(name) ~= "string" or type(TraitData) ~= "table" then return false end
      local definition = TraitData[name]
      if type(definition) ~= "table" or type(definition.InheritFrom) ~= "table" then return false end
      local costume = false
      for _, parent in ipairs(definition.InheritFrom) do
        if parent == "CostumeTrait" then
          costume = true
          break
        end
      end
      if not costume then return false end
      if isArachneCostumeChoice(name) then return true end
      local npc = type(EnemyData) == "table" and EnemyData.NPC_Arachne_01 or nil
      for _, traitName in pairs(type(npc) == "table" and npc.Traits or {}) do
        if traitName == name then return true end
      end
      return false
    end

    local function applyCostume(name, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      if not isArachneCostumeChoice(name) then error("Exact costume target is unavailable") end
      requireFunctions("Arachne costume acquisition", { "AddTraitToHero", "SetupCostume" })

      local previous = {}
      for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
        if type(trait) == "table" and trait.Name ~= name and isArachneCostumeTrait(trait.Name) then
          previous[#previous + 1] = trait
        end
      end
      if #previous > 0 then
        requireFunctions("Arachne costume replacement", { "RemoveTraitData" })
      end

      for _, trait in ipairs(previous) do
        local ok, message = pcall(
          RemoveTraitData, CurrentRun.Hero, trait, { Silent = true, SkipExpire = true }
        )
        nativeOperations.validateOwner(nativeOwner)
        local stillMounted = false
        for _, candidate in ipairs(CurrentRun.Hero.Traits or {}) do
          if candidate == trait then
            stillMounted = true
            break
          end
        end
        if not ok or stillMounted then
          pcall(SetupCostume)
          if not ok then error(message) end
          error("Arachne costume replacement left previous owner mounted")
        end
      end

      local ok, added = pcall(AddTraitToHero, { TraitName = name, FromLoot = true })
      nativeOperations.validateOwner(nativeOwner)
      local setupOk, setupMessage = pcall(SetupCostume)
      nativeOperations.validateOwner(nativeOwner)
      if not ok then error(added) end
      if type(added) ~= "table" then error("Arachne costume acquisition failed") end
      if not setupOk then error(setupMessage) end

      for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
        if trait ~= added and type(trait) == "table" and isArachneCostumeTrait(trait.Name) then
          error("Arachne costume replacement left previous owner mounted")
        end
      end
      return added
    end

    local function removeCostume(trait)
      if type(trait) ~= "table" or not isArachneCostumeTrait(trait.Name) then
        error("Trait removal is unavailable for the selected target")
      end
      requireFunctions("Arachne costume removal", { "RemoveTraitData", "SetupCostume" })
      local instanceId = trait.Id ~= nil and tostring(trait.Id) or ""
      local ok, message = pcall(
        RemoveTraitData, CurrentRun.Hero, trait, { Silent = true, SkipExpire = true }
      )
      local stillMounted = false
      for _, candidate in ipairs(CurrentRun.Hero.Traits or {}) do
        if candidate == trait or (type(candidate) == "table" and candidate.Id ~= nil
            and instanceId ~= "" and tostring(candidate.Id) == instanceId) then
          stillMounted = true
          break
        end
      end
      if not stillMounted then
        local setupOk, setupMessage = pcall(SetupCostume)
        if not setupOk then error(setupMessage) end
      end
      if not ok then error(message) end
      if stillMounted then error("Arachne costume removal left owner state mounted") end
    end

    local function traitLevel(trait)
      if type(trait) ~= "table" then return 1 end
      local value = trait.StackNum
      if not finite(value) or value < 1 then return 1 end
      return math.floor(value)
    end

    local function traitRarity(trait)
      return type(trait) == "table" and type(trait.Rarity) == "string" and trait.Rarity or ""
    end

    local function sameNameCount(name)
      local count = 0
      if type(CurrentRun) == "table" and type(CurrentRun.Hero) == "table"
          and type(CurrentRun.Hero.Traits) == "table" then
        for _, trait in ipairs(CurrentRun.Hero.Traits) do
          if type(trait) == "table" and trait.Name == name then count = count + 1 end
        end
      end
      return count
    end

    local function specialTraitSourceId(name)
      if type(name) ~= "string" or name == "" then return "" end
      for sourceId, definition in pairs(catalogs.nativeSpecialChoiceDefinitions) do
        local npcData = type(EnemyData) == "table" and EnemyData[definition.npc] or nil
        if type(npcData) == "table" and type(npcData.Traits) == "table" then
          for _, traitName in pairs(npcData.Traits) do
            if traitName == name then return sourceId end
          end
        end
        local choiceData = definition.choices ~= nil and type(PresetEventArgs) == "table"
          and PresetEventArgs[definition.choices] or nil
        if type(choiceData) == "table" and type(choiceData.UpgradeOptions) == "table" then
          for _, option in pairs(choiceData.UpgradeOptions) do
            if type(option) == "table" and option.ItemName == name then return sourceId end
          end
        end
      end
      return ""
    end

    local function directSpecialEditLifecycleSafe(trait)
      if type(trait) ~= "table" or type(trait.Name) ~= "string" then return false end
      local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
      if type(definition) ~= "table" then return false end

      -- Acquisition callbacks grant state outside the mounted row. Rebuilding
      -- or levelling that row cannot undo/recompute those one-shot rewards.
      for _, key in ipairs({ "AcquireFunctionName", "AcquireFunction" }) do
        if trait[key] ~= nil or definition[key] ~= nil then return false end
      end

      -- IncreaseTraitLevel/AddRarityToTraits both rebuild with SkipSetup. A
      -- setup/counter owner is editable only when the game provides its own
      -- explicit level/rarity reconciliation callback.
      local hasReconcile = type(definition.OnLevelOrRarityChangeFunctionName) == "string"
          and definition.OnLevelOrRarityChangeFunctionName ~= ""
      for _, key in ipairs({
        "CurrentRoom", "RoomsPerUpgrade", "Uses", "RemainingUses",
        "OnExpire", "OnExpireFunctionName", "SetupFunction", "SetupFunctions",
        "PreEquipWeapons", "UseFunctionName", "UseFunctionNames",
      }) do
        if (trait[key] ~= nil or definition[key] ~= nil) and not hasReconcile then
          return false
        end
      end
      return true
    end

    local function directSpecialLevelMeaningful(trait)
      if type(trait) ~= "table" or type(trait.Name) ~= "string"
          or type(IncreaseTraitLevel) ~= "function"
          or type(GetProcessedTraitData) ~= "function"
          or type(ExtractValues) ~= "function"
          or not directSpecialEditLifecycleSafe(trait) then
        return false
      end
      local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
      if trait.BlockStacking or (type(definition) == "table" and definition.BlockStacking) then
        return false
      end
      local function signature(stackNum)
        local ok, processed = pcall(GetProcessedTraitData, {
          Unit = CurrentRun.Hero,
          TraitName = trait.Name,
          StackNum = stackNum,
          RarityMultiplier = trait.RarityMultiplier,
        })
        if not ok or type(processed) ~= "table" then return nil end
        processed.Rarity = trait.Rarity or processed.Rarity
        local extracted = pcall(ExtractValues, CurrentRun.Hero, processed, processed)
        if not extracted or type(processed.ExtractData) ~= "table" then return nil end
        local encoded, value = pcall(M.json, processed.ExtractData)
        return encoded and value or nil
      end
      local current = traitLevel(trait)
      local before = signature(current)
      local after = signature(current + 1)
      return before ~= nil and after ~= nil and before ~= after
    end

    local function directSpecialRarityMeaningful(trait)
      if type(trait) ~= "table" or type(trait.Name) ~= "string"
          or type(AddRarityToTraits) ~= "function" then
        return false
      end
      local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
      if type(definition) ~= "table" or type(definition.RarityLevels) ~= "table"
          or trait.BlockInRunRarify or definition.BlockInRunRarify
          or not directSpecialEditLifecycleSafe(trait) then
        return false
      end
      return true
    end

    local function directSpecialRemovalSafe(trait)
      if type(trait) ~= "table" or type(trait.Name) ~= "string"
          or type(RemoveTraitData) ~= "function" then
        return false
      end
      local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
      if type(definition) ~= "table" then return false end
      -- RemoveTraitData is authoritative for trait-local callbacks/properties.
      -- These markers instead indicate acquisition/setup/counter/weapon state
      -- that lives outside the row and therefore needs an owner-specific path.
      for _, key in ipairs({
        "AcquireFunctionName", "AcquireFunction", "SetupFunction", "SetupFunctions",
        "OnExpire", "OnExpireFunctionName", "Uses", "RemainingUses",
        "CurrentRoom", "RoomsPerUpgrade", "PreEquipWeapons",
        "UseFunctionName", "UseFunctionNames", "AddMetaUpgradeLastStands",
      }) do
        if trait[key] ~= nil or definition[key] ~= nil then return false end
      end
      return true
    end

    local function directSpecialCostumeArmor(trait)
      if type(trait) ~= "table" or type(trait.Name) ~= "string" then return false end
      local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
      if type(definition) ~= "table" then return false end

      local function inheritsCostume(value)
        if type(value) ~= "table" then return false end
        if value.CostumeTrait == true then return true end
        for _, parent in pairs(type(value.InheritFrom) == "table" and value.InheritFrom or {}) do
          if parent == "CostumeTrait" then return true end
        end
        return false
      end
      if not inheritsCostume(trait) and not inheritsCostume(definition) then return false end

      local function hasCostumeArmor(value)
        if type(value) ~= "table" then return false end
        if type(value.SetupFunction) == "table" and value.SetupFunction.Name == "CostumeArmor" then
          return true
        end
        for _, setup in pairs(type(value.SetupFunctions) == "table" and value.SetupFunctions or {}) do
          if type(setup) == "table" and setup.Name == "CostumeArmor" then return true end
        end
        return false
      end
      return hasCostumeArmor(trait) or hasCostumeArmor(definition)
    end

    local function removeDirectSpecial(trait)
      if type(trait) ~= "table" or trait.Id == nil then
        error("Trait removal is unavailable for the selected target")
      end
      local refreshCostume = directSpecialCostumeArmor(trait)
      if refreshCostume and type(SetupCostume) ~= "function" then
        error("Direct costume armor removal is unavailable")
      end
      local instanceId = tostring(trait.Id)
      local ok, message = pcall(
        RemoveTraitData, CurrentRun.Hero, trait, { Silent = true, SkipExpire = true }
      )
      local stillMounted = false
      for _, candidate in ipairs(CurrentRun.Hero.Traits or {}) do
        if type(candidate) == "table" and candidate.Id ~= nil
            and tostring(candidate.Id) == instanceId then
          stillMounted = true
          break
        end
      end

      -- Native RemoveTraitData already owns armor-source teardown. Costume
      -- refresh is the remaining owner state and must run even when removal
      -- acknowledged late, before the request is surfaced outcome-unknown.
      if not stillMounted and refreshCostume then
        local setupOk, setupMessage = pcall(SetupCostume)
        if not setupOk then error(setupMessage) end
      end
      if not ok then error(message) end
      if stillMounted then error("Direct trait removal left the selected instance mounted") end
    end

    local function traitSourceId(trait)
      if type(trait) ~= "table" then return "" end
      if hammerModel.isHammerTrait(trait) or hammerModel.isRuntimeAspect(trait) then
        return "WeaponUpgrade"
      end
      local specialSource = specialTraitSourceId(trait.Name)
      if specialSource ~= "" then return specialSource end
      if type(trait.LootDataName) == "string" and trait.LootDataName ~= "" then return trait.LootDataName end
      if type(trait.SourceId) == "string" and trait.SourceId ~= "" then return trait.SourceId end
      if type(GetLootSourceName) == "function" and type(trait.Name) == "string" then
        local ok, source = pcall(GetLootSourceName, trait.Name, { ForBoonInfo = true, CheckEnemyData = true })
        if ok and type(source) == "string" then return source end
      end
      return ""
    end

    local function sellScreenEligible(trait)
      if type(trait) ~= "table" then return false, "missingTarget" end
      if type(trait.Name) ~= "string" or trait.Name == "" then return false, "noTraitName" end
      if trait.Rarity == nil then return false, "noRarity" end
      if type(IsGodTrait) ~= "function" then return false, "predicateUnavailable" end
      local ok, isGod = pcall(IsGodTrait, trait.Name, { ForShop = true })
      if not ok then return false, "predicateFailed" end
      if not isGod then return false, "notShopGodOwned" end
      return true, ""
    end

    local function listHasTraitName(list, name)
      if type(list) ~= "table" or type(name) ~= "string" then return false end
      for _, value in pairs(list) do
        local candidate = type(value) == "table" and (value.ItemName or value.TraitName or value.Name) or value
        if candidate == name then return true end
      end
      return false
    end

    local function chaosLifecycleState(trait)
      if type(trait) ~= "table" or type(trait.Name) ~= "string" then return "" end
      local source = type(LootData) == "table" and LootData.TrialUpgrade or nil
      if type(source) ~= "table" then return "" end
      if listHasTraitName(source.TemporaryTraits, trait.Name) then return "curse" end
      if listHasTraitName(source.PermanentTraits, trait.Name) then return "blessing" end
      return ""
    end

    local function chaosLinkedTraitName(trait)
      if chaosLifecycleState(trait) ~= "curse" then return "" end
      local onExpire = trait.OnExpire
      local linked = type(onExpire) == "table" and onExpire.TraitData or nil
      return type(linked) == "table" and type(linked.Name) == "string" and linked.Name or ""
    end

    local keepsakeModel = (function()
      local function ownerName()
        local forced = M.forcedKeepsake
        if forced and forced.run == CurrentRun and type(HeroHasTrait) == "function" and HeroHasTrait(forced.name) then
          return forced.name
        end
        if type(GameState) ~= "table" or type(GameState.LastAwardTrait) ~= "string"
            or GameState.LastAwardTrait == "" then
          return ""
        end
        local name = GameState.LastAwardTrait
        if type(TraitData) ~= "table" or type(TraitData[name]) ~= "table" then return "" end
        return name
      end

      local function isMounted(trait)
        local name = ownerName()
        return name ~= "" and type(trait) == "table" and trait.Name == name
      end

      local function mountedTrait(name)
        for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
          if type(trait) == "table" and trait.Name == name then return trait end
        end
        return nil
      end

      local function removalReady()
        return ownerName() ~= "" and type(UnequipKeepsake) == "function"
      end

      local function rankReady(trait)
        if type(trait) == "table" and M.forcedKeepsake and M.forcedKeepsake.run == CurrentRun
            and M.forcedKeepsake.name == trait.Name then return false end
        if not isMounted(trait) or type(trait.Rarity) ~= "string"
            or type(UnequipKeepsake) ~= "function" or type(EquipKeepsake) ~= "function"
            or type(PersistentKeepsakeKeys) ~= "table" or type(UpdateTraitNumber) ~= "function" then
          return false
        end
        local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
        return type(definition) == "table" and type(definition.RarityLevels) == "table"
      end

      local function targetRankAvailable(trait, rarity)
        if not rankReady(trait) or type(rarity) ~= "string" then return false end
        local definition = TraitData[trait.Name]
        return definition.RarityLevels[rarity] ~= nil
      end

      local function teardownOwner()
        if not removalReady() then error("Keepsake owner removal is unavailable") end
        local name = ownerName()
        UnequipKeepsake(CurrentRun.Hero, name, { AdvanceKeepsakeMoment = true })
        for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
          if type(trait) == "table" and trait.Name == name then
            error("Keepsake owner removal left the selected trait mounted")
          end
        end
      end

      local function rebuildRarity(trait, targetRarity)
        if not targetRankAvailable(trait, targetRarity) then
          error("Trait rarity editing is unavailable for the selected target")
        end
        local name = ownerName()
        local persistentValues = {}
        for _, key in pairs(PersistentKeepsakeKeys) do
          local value = trait[key]
          if key == "DoorHealReserve" and value ~= nil and type(round) == "function" then
            value = round(value)
          end
          persistentValues[key] = value
        end

        local firstError = nil
        local function attempt(work)
          local ok, value = pcall(work)
          if not ok then
            if firstError == nil then firstError = tostring(value) end
            return nil
          end
          return value
        end

        -- This mirrors the game's AdvanceKeepsake(fromTrait=true) rebuild
        -- shape, with ForceRarity as the only semantic difference. No durable
        -- chamber progress or selected Keepsake identity is touched.
        attempt(function()
          UnequipKeepsake(CurrentRun.Hero, name, {
            SkipValidateHealth = true,
            AdvanceKeepsakeMoment = true,
          })
        end)
        if mountedTrait(name) ~= nil then
          if firstError ~= nil then error(firstError) end
          error("Trait rarity recompute did not reach the requested rarity")
        end

        attempt(function()
          return EquipKeepsake(CurrentRun.Hero, name, {
            SkipSetup = true,
            ForceRarity = targetRarity,
          })
        end)
        local rebuilt = mountedTrait(name)
        if type(rebuilt) ~= "table" then
          if firstError ~= nil then error(firstError) end
          error("Trait rarity recompute did not reach the requested rarity")
        end

        -- Even if EquipKeepsake acknowledged late after mounting the owner,
        -- restore the same runtime-owned fields that native AdvanceKeepsake
        -- preserves before surfacing outcome-unknown.
        for key, value in pairs(persistentValues) do rebuilt[key] = value end

        if rebuilt.CostumeTrait and type(rebuilt.SetupFunction) == "table"
            and rebuilt.SetupFunction.Name == "CostumeArmor"
            and finite(rebuilt.CurrentArmor) and rebuilt.CurrentArmor ~= 0
            and type(AddHealthBuffer) == "function" then
          attempt(function()
            AddHealthBuffer(rebuilt.CurrentArmor, rebuilt.Name)
            if type(FrameState) == "table" then FrameState.RequestUpdateHealthUI = true end
          end)
        end
        if name == "LowHealthCritKeepsake" then
          if type(IsTraitActive) == "function" and not IsTraitActive(rebuilt)
              and type(rebuilt.PropertyChanges) == "table"
              and type(rebuilt.PropertyChanges[1]) == "table" then
            rebuilt.PropertyChanges[1].ChangeValue = 1
          end
          if type(ValidateMaxHealth) == "function" then
            attempt(function() ValidateMaxHealth(true) end)
          end
          if type(FrameState) == "table" then FrameState.RequestUpdateHealthUI = true end
        end
        if name == "ReincarnationKeepsake" then rebuilt.CustomTrayText = nil end
        if name == "DecayingBoostKeepsake" then
          rebuilt.CurrentKeepsakeDamageBonus = rebuilt.InitialKeepsakeDamageBonus
        end
        if name == "ManaOverTimeRefundKeepsake" and type(ValidateMaxMana) == "function" then
          attempt(function() ValidateMaxMana() end)
        end
        attempt(function() UpdateTraitNumber(rebuilt) end)

        if rebuilt.Rarity ~= targetRarity then
          error("Trait rarity recompute did not reach the requested rarity")
        end
        if firstError ~= nil then error(firstError) end
        return rebuilt
      end

      return {
        ownerName = ownerName,
        isMounted = isMounted,
        removalReady = removalReady,
        rankReady = rankReady,
        targetRankAvailable = targetRankAvailable,
        rebuildRarity = rebuildRarity,
        teardown = teardownOwner,
      }
    end)()

    local arcanaModel = (function()
      local unsafeTraitKeys = {
        "AcquireFunctionName", "AcquireFunction", "SetupFunction", "SetupFunctions",
        "OnExpire", "OnExpireFunctionName", "Uses", "RemainingUses", "CurrentRoom",
        "RerollCount", "BonusMoney", "AddMetaUpgradeLastStands", "MetaConversionUses",
        "BossEncounterShieldHits",
      }

      local function ownerName(trait)
        if type(trait) ~= "table" or type(trait.Name) ~= "string" or trait.Name == ""
            or type(GameState) ~= "table" or type(GameState.MetaUpgradeState) ~= "table"
            or type(MetaUpgradeCardData) ~= "table" then
          return ""
        end
        local forced = M.forcedArcana
        if forced and forced.run == CurrentRun and forced.cards[trait.Name] then
          return forced.cards[trait.Name]
        end
        local found = ""
        for cardName, state in pairs(GameState.MetaUpgradeState) do
          local card = MetaUpgradeCardData[cardName]
          if type(state) == "table" and state.Equipped
              and type(card) == "table" and card.TraitName == trait.Name then
            if found ~= "" and found ~= cardName then return "" end
            found = cardName
          end
        end
        return found
      end

      local function ownerState(trait)
        local name = ownerName(trait)
        if name == "" then return "", nil, nil end
        return name, GameState.MetaUpgradeState[name], MetaUpgradeCardData[name]
      end

      local function mountedTrait(name)
        local found = nil
        for _, mounted in ipairs(CurrentRun.Hero.Traits or {}) do
          if type(mounted) == "table" and mounted.Name == name then
            if found ~= nil then return nil end
            found = mounted
          end
        end
        return found
      end

      local function definitionSafe(trait, card)
        if type(trait) ~= "table" or type(card) ~= "table" then return false end
        if card.OnGrantedFunctionName ~= nil or card.OnUpgradedFunctionName ~= nil then
          return false
        end
        local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
        if type(definition) ~= "table" or type(definition.RarityLevels) ~= "table" then
          return false
        end
        for _, key in ipairs(unsafeTraitKeys) do
          if trait[key] ~= nil or definition[key] ~= nil then return false end
        end
        return true
      end

      local function rarityInNativeOrder(rarity)
        local order = type(TraitRarityData) == "table" and TraitRarityData.RarityUpgradeOrder or nil
        if type(order) ~= "table" then return false end
        for _, value in ipairs(order) do
          if value == rarity then return true end
        end
        return false
      end

      local function adjacencyMultiplier(state)
        local bonuses = type(state) == "table" and state.AdjacencyBonuses or nil
        local custom = type(bonuses) == "table" and bonuses.CustomMultiplier or nil
        if custom == nil then return 1 end
        if not finite(custom) then return nil end
        return 1 + custom
      end

      local function rankReady(trait)
        local _, state, card = ownerState(trait)
        if type(state) ~= "table" or not state.Equipped or type(card) ~= "table"
            or type(trait.Rarity) ~= "string"
            or type(RemoveWeaponTrait) ~= "function" or type(AddTraitToHero) ~= "function"
            or type(ValidateMaxHealth) ~= "function" or type(ValidateMaxMana) ~= "function"
            or type(HandleWeaponAnimSwaps) ~= "function"
            or adjacencyMultiplier(state) == nil then
          return false
        end
        return definitionSafe(trait, card)
      end

      local function targetRankAvailable(trait, rarity)
        if not rankReady(trait) or type(rarity) ~= "string" or not rarityInNativeOrder(rarity) then
          return false
        end
        return TraitData[trait.Name].RarityLevels[rarity] ~= nil
      end

      local function durableSnapshot(state)
        local adjacency = type(state.AdjacencyBonuses) == "table" and state.AdjacencyBonuses or nil
        return {
          state = state,
          unlocked = state.Unlocked,
          equipped = state.Equipped,
          level = state.Level,
          adjacency = adjacency,
          adjacencyMultiplier = adjacency and adjacency.CustomMultiplier or nil,
        }
      end

      local function durableUnchanged(owner, before)
        local state = type(GameState) == "table" and type(GameState.MetaUpgradeState) == "table"
          and GameState.MetaUpgradeState[owner] or nil
        if state ~= before.state or state.Unlocked ~= before.unlocked
            or state.Equipped ~= before.equipped or state.Level ~= before.level
            or state.AdjacencyBonuses ~= before.adjacency then
          return false
        end
        local currentMultiplier = type(state.AdjacencyBonuses) == "table"
          and state.AdjacencyBonuses.CustomMultiplier or nil
        return currentMultiplier == before.adjacencyMultiplier
      end

      local function rebuildRarity(trait, targetRarity)
        if not targetRankAvailable(trait, targetRarity) then
          error("Trait rarity editing is unavailable for the selected target")
        end
        local owner, state = ownerState(trait)
        local name = trait.Name
        local multiplier = adjacencyMultiplier(state)
        local before = durableSnapshot(state)
        local firstError = nil

        local function attempt(work)
          local ok, value = pcall(work)
          if not ok then
            if firstError == nil then firstError = tostring(value) end
            return nil
          end
          return value
        end

        -- Mirror the native pre-run Arcana owner path while keeping
        -- MetaUpgradeState read-only. A forced rarity changes only this
        -- mounted run effect and carries the owner's current adjacency state.
        attempt(function() RemoveWeaponTrait(name, { Silent = true }) end)
        if mountedTrait(name) ~= nil then
          if firstError ~= nil then error(firstError) end
          error("Trait rarity recompute did not reach the requested rarity")
        end

        attempt(function()
          return AddTraitToHero({
            SkipNewTraitHighlight = true,
            TraitName = name,
            Rarity = targetRarity,
            CustomMultiplier = multiplier,
            SourceName = owner,
          })
        end)
        local rebuilt = mountedTrait(name)
        if type(rebuilt) ~= "table" then
          if firstError ~= nil then error(firstError) end
          error("Trait rarity recompute did not reach the requested rarity")
        end

        -- These are the native pre-run derived refreshes that are safe to
        -- replay for the declarative subset. Cards with one-shot grant/upgrade
        -- callbacks or mutable setup state never receive this capability.
        attempt(function() ValidateMaxHealth() end)
        attempt(function() ValidateMaxMana() end)
        attempt(function() HandleWeaponAnimSwaps() end)

        if rebuilt.Rarity ~= targetRarity or ownerName(rebuilt) ~= owner then
          error("Trait rarity recompute did not reach the requested rarity")
        end
        if not durableUnchanged(owner, before) then
          error("Arcana runtime edit changed durable card progression")
        end
        if firstError ~= nil then error(firstError) end
        return rebuilt
      end

      return {
        ownerName = ownerName,
        isMounted = function(trait) return ownerName(trait) ~= "" end,
        rankReady = rankReady,
        targetRankAvailable = targetRankAvailable,
        rebuildRarity = rebuildRarity,
      }
    end)()

    local familiarModel = (function()
      local function ownerName()
        if type(GameState) ~= "table" or type(GameState.EquippedFamiliar) ~= "string"
            or GameState.EquippedFamiliar == "" then
          return ""
        end
        local name = GameState.EquippedFamiliar
        if type(FamiliarData) ~= "table" or type(FamiliarData[name]) ~= "table" then
          return ""
        end
        return name
      end

      local function ownerData()
        local name = ownerName()
        return name ~= "" and FamiliarData[name] or nil
      end

      local function mountedName(name)
        if type(name) ~= "string" or name == "" then return false end
        local data = ownerData()
        if type(data) ~= "table" or type(data.TraitNames) ~= "table" then return false end
        for _, traitName in ipairs(data.TraitNames) do
          if traitName == name then return true end
        end
        if name ~= "RestedFamiliarResourceBonus" then return false end
        for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
          if type(trait) == "table" and trait.Name == name then return true end
        end
        return false
      end

      local function isMounted(trait)
        return type(trait) == "table" and mountedName(trait.Name)
      end

      local function canLevel(trait)
        if not isMounted(trait) or type(IncreaseTraitLevel) ~= "function" then return false end
        -- Toula's primary stack also owns a live Last Stand record, and the
        -- damage-modifier helper traits are copied onto the live Familiar unit
        -- at spawn time. Do not expose a half-applied runtime level edit.
        if trait.Name == "LastStandFamiliar"
            or trait.Name == "RestedFamiliarResourceBonus" then return false end
        local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
        local model = type(definition) == "table" and definition or trait
        if type(model.FamiliarDataModifiers) == "table" then return false end
        return not trait.BlockStacking
      end

      local function removalReady()
        local data = ownerData()
        if type(data) ~= "table" or type(data.TraitNames) ~= "table"
            or type(RemoveTrait) ~= "function" then
          return false
        end
        if data.TraitNames[1] == "LastStandFamiliar"
            and (type(RemoveLastStand) ~= "function" or type(UpdateLifePips) ~= "function") then
          return false
        end
        local unit = type(MapState) == "table" and MapState.FamiliarUnit or nil
        if type(unit) == "table" and unit.ObjectId ~= nil and type(Destroy) ~= "function" then
          return false
        end
        return true
      end

      local function teardownOwner()
        if not removalReady() then error("Familiar owner removal is unavailable") end
        local name = ownerName()
        local data = ownerData()
        local names = {}
        for _, traitName in ipairs(data.TraitNames) do names[#names + 1] = traitName end
        if mountedName("RestedFamiliarResourceBonus") then
          names[#names + 1] = "RestedFamiliarResourceBonus"
        end

        -- Each owner step is attempted at most once. If an engine callback
        -- acknowledges late or throws after mutating, finish the other distinct
        -- cleanup steps so the runtime owner is not left half-mounted, then
        -- surface outcome-unknown through the action ledger. Never retry the
        -- uncertain callback.
        local firstError = nil
        local function attempt(work)
          local ok, message = pcall(work)
          if not ok and firstError == nil then firstError = tostring(message) end
        end

        for _, traitName in ipairs(names) do
          attempt(function() RemoveTrait(CurrentRun.Hero, traitName) end)
        end

        if data.TraitNames[1] == "LastStandFamiliar" then
          attempt(function() RemoveLastStand(CurrentRun.Hero, "LastStandFamiliar") end)
          if finite(CurrentRun.Hero.MaxLastStands) and CurrentRun.Hero.MaxLastStands > 0 then
            CurrentRun.Hero.MaxLastStands = CurrentRun.Hero.MaxLastStands - 1
          end
          attempt(function() UpdateLifePips(CurrentRun.Hero) end)
        end

        local unit = type(MapState) == "table" and MapState.FamiliarUnit or nil
        if type(unit) == "table" and unit.ObjectId ~= nil then
          attempt(function() Destroy({ Id = unit.ObjectId }) end)
        end
        if type(GameState) == "table" and GameState.EquippedFamiliar == name then
          GameState.EquippedFamiliar = nil
        end
        if type(MapState) == "table" and MapState.FamiliarUnit == unit then
          MapState.FamiliarUnit = nil
        end

        for _, traitName in ipairs(names) do
          for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
            if type(trait) == "table" and trait.Name == traitName then
              error("Familiar owner removal left a mounted trait")
            end
          end
        end
        if type(GameState) == "table" and GameState.EquippedFamiliar == name then
          error("Familiar owner removal left the owner equipped")
        end
        if firstError ~= nil then error(firstError) end
      end

      return {
        ownerName = ownerName,
        isMounted = isMounted,
        canLevel = canLevel,
        removalReady = removalReady,
        teardown = teardownOwner,
      }
    end)()

    local temporaryModel = (function()
      local function hasParent(value, parent)
        if type(value) ~= "table" then return false end
        for _, name in ipairs(type(value.InheritFrom) == "table" and value.InheritFrom or {}) do
          if name == parent then return true end
        end
        return false
      end

      local function isWellOwner(trait)
        if type(trait) ~= "table" or type(trait.Name) ~= "string" then return false end
        if hasParent(trait, "ShopTrait") then return true end
        local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
        return hasParent(definition, "ShopTrait")
      end

      local function counterKind(trait)
        if not isWellOwner(trait) then return nil end
        if finite(trait.RemainingUses) then return "remainingUses" end
        if finite(trait.Uses) then return "uses" end
        return nil
      end

      local function counterValue(trait)
        local kind = counterKind(trait)
        if kind == "remainingUses" then return trait.RemainingUses end
        if kind == "uses" then return trait.Uses end
        return nil
      end

      local function refreshCounter(trait)
        requireFunctions("temporary effect counter editing", { "UpdateTraitNumber" })
        UpdateTraitNumber(trait)
        if type(TraitUIUpdateText) == "function" then TraitUIUpdateText(trait) end
      end

      local function setCounter(trait, value)
        local kind = counterKind(trait)
        if kind == "remainingUses" then
          trait.RemainingUses = value
        elseif kind == "uses" then
          trait.Uses = value
        else
          error("Temporary effect duration editing is unavailable for the selected target")
        end
        refreshCounter(trait)
        if counterValue(trait) ~= value then
          error("Temporary effect duration did not reach the requested remaining uses")
        end
      end

      local function canSetCounter(trait)
        return counterKind(trait) ~= nil and type(UpdateTraitNumber) == "function"
      end

      local function canExpire(trait)
        local value = counterValue(trait)
        if not finite(value) or value <= 0 then return false end
        local kind = counterKind(trait)
        if kind == "remainingUses" then
          return type(RemoveTraitData) == "function"
        end
        return kind == "uses"
          and type(UpdateTraitNumber) == "function"
          and type(RemoveTraitData) == "function"
      end

      local function instanceStillMounted(trait)
        if type(trait) ~= "table" or trait.Id == nil then return false end
        for _, mounted in ipairs(CurrentRun.Hero.Traits or {}) do
          if type(mounted) == "table" and mounted.Id ~= nil
              and tostring(mounted.Id) == tostring(trait.Id) then
            return true
          end
        end
        return false
      end

      local function expire(trait)
        local kind = counterKind(trait)
        local value = counterValue(trait)
        if not finite(value) or value <= 0 then
          error("Temporary effect expiry is unavailable for the selected target")
        end
        if kind == "remainingUses" then
          requireFunctions("temporary effect expiry", { "RemoveTraitData" })
          trait.RemainingUses = 0
          RemoveTraitData(CurrentRun.Hero, trait, { Silent = true })
          if instanceStillMounted(trait) then
            error("Temporary effect expiry left the selected instance mounted")
          end
          return
        end
        if kind == "uses" then
          trait.Uses = 0
          refreshCounter(trait)
          if trait.Uses ~= 0 then
            error("Temporary effect duration did not reach the requested remaining uses")
          end
          requireFunctions("temporary effect expiry", { "RemoveTraitData" })
          RemoveTraitData(CurrentRun.Hero, trait, { Silent = true })
          if instanceStillMounted(trait) then
            error("Temporary effect expiry left the selected instance mounted")
          end
          return
        end
        error("Temporary effect expiry is unavailable for the selected target")
      end

      local function cancel(trait)
        -- Well ownership is the cancellation authority. Some persistent Well
        -- effects have no duration counter, but still require explicit owner
        -- teardown; duration/expiry controls remain gated separately.
        requireFunctions("temporary effect cancellation", { "RemoveTraitData" })
        RemoveTraitData(CurrentRun.Hero, trait, { Silent = true, SkipExpire = true })
        if instanceStillMounted(trait) then
          error("Temporary effect cancellation left the selected instance mounted")
        end
      end

      return {
        isManaged = isWellOwner,
        value = counterValue,
        canSet = canSetCounter,
        canExpire = canExpire,
        set = setCounter,
        expire = expire,
        cancel = cancel,
      }
    end)()

    local ordinaryRemovalModel = (function()
      local modifierRoles = {
        { "AddIncomingDamageModifiers", "IncomingDamageModifiers" },
        { "AddOutgoingDamageModifiers", "OutgoingDamageModifiers" },
        { "AddOutgoingCritModifiers", "OutgoingCritModifiers" },
        { "AddOutgoingDoubleDamageModifiers", "OutgoingDoubleDamageModifiers" },
        { "AddOutgoingLifestealModifiers", "OutgoingLifestealModifiers" },
      }

      local function siblingsOf(trait)
        local siblings = {}
        for _, mounted in ipairs(CurrentRun.Hero.Traits or {}) do
          if mounted ~= trait and type(mounted) == "table" and mounted.Name == trait.Name then
            siblings[#siblings + 1] = mounted
          end
        end
        return siblings
      end

      -- Native modifier records have a source name, not a trait instance ID.
      -- Match the processed source values while preserving extra live fields
      -- (for example usage state), rather than assuming Traits/registry order.
      local function sourceMatches(record, source, ignoreName)
        if type(source) ~= "table" then return record == source end
        if type(record) ~= "table" then return false end
        for key, value in pairs(source) do
          if not (ignoreName and key == "Name") and not sourceMatches(record[key], value) then return false end
        end
        return true
      end

      local function modifierSnapshots(trait)
        local snapshots = {}
        local function exclude(field, source, name)
          if type(source) ~= "table" then return true end
          local registry = CurrentRun.Hero[field]
          if type(registry) ~= "table" then return false end
          local snapshot = snapshots[field]
          if snapshot == nil then
            snapshot = { registry = registry, excluded = {} }
            snapshots[field] = snapshot
          end
          for _, record in pairs(registry) do
            if type(record) == "table" and record.Name == name
                and not snapshot.excluded[record] and sourceMatches(record, source, true) then
              snapshot.excluded[record] = true
              return true
            end
          end
          return false
        end
        for _, role in ipairs(modifierRoles) do
          if not exclude(role[2], trait[role[1]], trait.Name) then return nil end
        end
        for index, source in pairs(trait.AddOutgoingDamageModifiersArray or {}) do
          if not exclude("OutgoingDamageModifiers", source, trait.Name .. index) then return nil end
        end
        for _, snapshot in pairs(snapshots) do
          local indices, retained = {}, {}
          for index, record in pairs(snapshot.registry) do
            if type(index) == "number" then
              indices[#indices + 1] = index
            else
              retained[index] = record
            end
          end
          table.sort(indices)
          for _, index in ipairs(indices) do
            local record = snapshot.registry[index]
            if not snapshot.excluded[record] then retained[#retained + 1] = record end
          end
          snapshot.retained = retained
        end
        return snapshots
      end

      local function weaponProperties(trait, visit)
        for _, property in ipairs(trait.PropertyChanges or {}) do
          if type(property) == "table" and (property.WeaponName or property.WeaponNames) then
            if visit(property) == false then return false end
          end
        end
        return true
      end

      local function armorSnapshot(trait, siblings)
        local sources = type(MapState) == "table" and MapState.HealthBufferSources or nil
        -- A missing source is the native inactive/expired boundary. A mounted
        -- row's old CurrentArmor does not authorize restarting that lifecycle.
        if type(sources) ~= "table" or sources[trait.Name] == nil then return nil end
        for _, sibling in ipairs(siblings) do
          if sibling.CostumeTrait and finite(sibling.CurrentArmor) then
            -- Native GetHeroTrait uses the first mounted name owner. Reproject
            -- its remaining armor, never the selected peer's source amount or
            -- an acquisition/setup amount, and leave every row's value intact.
            return {
              amount = sibling.CurrentArmor,
              temporary = type(MapState.TemporaryHealthBufferSources) == "table"
                and MapState.TemporaryHealthBufferSources[trait.Name] or nil,
            }
          end
        end
        return nil
      end

      local function repairArmor(hero, trait, armor)
        if armor == nil then return end
        MapState.HealthBufferSources[trait.Name] = armor.amount
        MapState.TemporaryHealthBufferSources[trait.Name] = armor.temporary
        local total = 0
        for _, value in pairs(MapState.HealthBufferSources) do total = total + value end
        hero.HealthBuffer = total
        FrameState.RequestUpdateHealthUI = true
      end

      local function ready(trait)
        if type(RemoveTraitData) ~= "function" or type(UpdateHeroTraitDictionary) ~= "function" then
          return false
        end
        local siblings = siblingsOf(trait)
        if #siblings == 0 then return true end
        if type(CheckActivatedTraits) ~= "function" then return false end
        if trait.AnchorId ~= nil and (type(IsShownInHUD) ~= "function"
            or type(TraitUIAdd) ~= "function" or type(GetRarityValue) ~= "function") then return false end
        for _, sibling in ipairs(siblings) do
          if sibling.AnchorId ~= nil and type(UpdateTraitNumber) ~= "function" then return false end
        end
        local function propertyReady(property)
          return type(DeepCopyTable) == "function" and type(RecordTraitPropertyChange) == "function"
            and type(ProcessHeroTraitChanges) == "function"
            and type(MapState) == "table" and type(MapState.EquippedWeapons) == "table"
            and (property.ExcludeLinked or type(AddLinkedWeapons) == "function")
        end
        if not weaponProperties(trait, propertyReady) then return false end
        for _, sibling in ipairs(siblings) do
          if not weaponProperties(sibling, propertyReady) then return false end
        end
        return true
      end

      local function repairWeapons(trait, siblings)
        local affected = {}
        local function visitWeapons(property, record)
          local names = {}
          if property.WeaponName then names[#names + 1] = property.WeaponName end
          for _, name in ipairs(property.WeaponNames or {}) do names[#names + 1] = name end
          if not property.ExcludeLinked then names = AddLinkedWeapons(names) end
          for _, name in ipairs(names) do
            if MapState.EquippedWeapons[name] then
              affected[name] = true
              if record then
                local copy = DeepCopyTable(property)
                copy.ExcludeLinked, copy.WeaponName, copy.WeaponNames = true, name, nil
                RecordTraitPropertyChange(trait.Name, copy)
              end
            end
          end
        end
        local hasProperties = false
        local function collect(property) hasProperties = true; visitWeapons(property, false) end
        weaponProperties(trait, collect)
        for _, sibling in ipairs(siblings) do weaponProperties(sibling, collect) end
        if not hasProperties then return end

        -- RemoveTraitData deletes property records by ParentTraitName. Clear
        -- any untouched sibling targets too before rebuilding just this name.
        local function prune(node, depth)
          for key, value in pairs(node or {}) do
            if depth > 0 then
              prune(value, depth - 1)
            else
              local kept = {}
              for _, property in ipairs(value) do
                if property.ParentTraitName ~= trait.Name then kept[#kept + 1] = property end
              end
              node[key] = kept
            end
          end
        end
        local registry = SessionState.PropertyChangeList
        prune(registry and registry.WeaponChanges, 1)
        prune(registry and registry.ProjectileChanges, 1)
        prune(registry and registry.EffectChanges, 2)
        for _, sibling in ipairs(siblings) do
          weaponProperties(sibling, function(property) visitWeapons(property, true) end)
        end
        for name in pairs(affected) do
          -- The native force-refresh branch resets/reapplies one weapon.
          -- No survivor unit/Lua property, acquisition, or setup is replayed.
          ProcessHeroTraitChanges({ Name = trait.Name, ForceWeaponRefreshOnRemove = name }, true)
        end
      end

      local function validate(trait)
        if not ready(trait) then error("Trait removal is unavailable for the selected target") end
        local siblings = siblingsOf(trait)
        local snapshots = #siblings > 0 and modifierSnapshots(trait) or {}
        if snapshots == nil then error("Trait removal is unavailable for the selected target") end
        return siblings, snapshots, armorSnapshot(trait, siblings)
      end

      local function remove(trait)
        local siblings, snapshots, armor = validate(trait)
        local hero = CurrentRun.Hero
        local hadIcon = trait.AnchorId ~= nil
        local ok, message = pcall(RemoveTraitData, hero, trait, {
          Silent = true,
          -- Ordinary expiration releases name-owned reserved mana. Keep that
          -- owner mounted while siblings exist; preserve native last removal.
          SkipExpire = #siblings > 0,
          SkipActivatedTraitUpdate = #siblings > 0,
        })
        for _, mounted in ipairs(hero.Traits or {}) do
          if mounted == trait or (mounted.Id ~= nil and tostring(mounted.Id) == tostring(trait.Id)) then
            if not ok then error(message) end
            error("Direct trait removal left the selected instance mounted")
          end
        end

        -- A callback can acknowledge late after removal. Finish each distinct
        -- repair once, then preserve the first error for outcome-unknown.
        local firstError = not ok and tostring(message) or nil
        local function attempt(work)
          local repaired, repairMessage = pcall(work)
          if not repaired and firstError == nil then firstError = tostring(repairMessage) end
        end
        attempt(function() repairArmor(hero, trait, armor) end)
        attempt(function()
          hero.FirstTraitWithPropertyCache = {}
          UpdateHeroTraitDictionary()
        end)
        if #siblings > 0 then
          for field, snapshot in pairs(snapshots) do hero[field] = snapshot.retained end
          attempt(function() repairWeapons(trait, siblings) end)
          attempt(function() CheckActivatedTraits(hero) end)
          local showing = nil
          for _, sibling in ipairs(siblings) do
            if sibling.AnchorId ~= nil then showing = sibling; break end
          end
          if showing then
            attempt(function() UpdateTraitNumber(showing) end)
          end
          if hadIcon then
            attempt(function()
              if showing ~= nil then return end
              for _, sibling in ipairs(siblings) do
                if not sibling.Hidden and IsShownInHUD(sibling)
                    and (showing == nil or GetRarityValue(sibling.Rarity) > GetRarityValue(showing.Rarity)) then
                  showing = sibling
                end
              end
              if showing then TraitUIAdd(showing, { Show = true }) end
            end)
          end
        end
        if firstError ~= nil then error(firstError) end
      end

      return { ready = ready, validate = validate, remove = remove }
    end)()

    local function traitFamily(trait, sellEligible)
      if type(trait) ~= "table" then return "other" end
      local name = trait.Name or ""
      if trait.BiomeStateTrait then return "biomeState" end
      if chaosLifecycleState(trait) ~= "" then return "chaos" end
      local slotted = seleneModel.currentSpell()
      if type(slotted) == "table" and slotted.TraitName == name then return "hex" end
      if #seleneModel.talentNodes(name, true) > 0 then return "hexTalent" end
      if trait.Slot == "Spell" or string.find(name, "Spell", 1, true) ~= nil
          or string.find(name, "Hex", 1, true) ~= nil then return "hex" end
      if hammerModel.isRuntimeAspect(trait) then return "weaponAspect" end
      if hammerModel.isHammerTrait(trait) then return "hammer" end
      if arcanaModel.isMounted(trait) then return "arcana" end
      if keepsakeModel.isMounted(trait) then return "keepsake" end
      if familiarModel.isMounted(trait) then return "familiar" end
      if temporaryModel.isManaged(trait) then return "temporary" end
      -- Arachne's outfit is an actual owner lifecycle. Other game-owned boons
      -- may inherit CostumeTrait only to participate in armor/appearance
      -- mechanics, so inheritance alone must not steal their stronger owner.
      if isArachneCostumeTrait(name) then return "costume" end

      -- TreatAsGodLootByShops makes several field/special NPC rewards sellable,
      -- but that does not make their lifecycle an ordinary Olympian/Hermes one.
      -- Special-NPC source ownership therefore still wins over shop eligibility.
      local source = traitSourceId(trait)
      if type(source) == "string" and source ~= "" then
        if string.find(source, "NPC_", 1, true) == 1
            or catalogs.nativeSpecialChoiceDefinitions[source] ~= nil then
          return "directSpecial"
        end
      end
      if sellEligible then return "olympianHermes" end
      if type(trait.InheritFrom) == "table" then
        for _, parent in ipairs(trait.InheritFrom) do
          if parent == "CostumeTrait" then return "costume" end
        end
      end
      return "other"
    end

    local function availableRarities(trait)
      local result = setmetatable({}, arrayMeta)
      if type(trait) ~= "table" then return result end
      local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
      local levels = type(definition) == "table" and definition.RarityLevels or trait.RarityLevels
      if type(levels) ~= "table" and chaosLifecycleState(trait) == "curse" then
        local linkedName = chaosLinkedTraitName(trait)
        local linked = type(TraitData) == "table" and TraitData[linkedName] or nil
        levels = type(linked) == "table" and linked.RarityLevels
          or (type(trait.OnExpire) == "table" and type(trait.OnExpire.TraitData) == "table"
            and trait.OnExpire.TraitData.RarityLevels or nil)
      end
      if type(levels) ~= "table" then return result end
      for _, rarity in ipairs(rarityOrder) do
        if levels[rarity] ~= nil then result[#result + 1] = rarity end
      end
      if hammerModel.isHammerTrait(trait) and levels.Legendary ~= nil then
        result[#result + 1] = "Legendary"
      end
      return result
    end

    local function nativeLevelEligible(trait, observation)
      if type(trait) ~= "table" or type(GetAllUpgradeableGodTraits) ~= "function" then return false end
      local eligible = observation and observation.levelEligibility
      if eligible == nil then
        local ok, result = pcall(GetAllUpgradeableGodTraits, 1)
        eligible = ok and type(result) == "table" and result or false
        if observation then observation.levelEligibility = eligible end
      end
      return type(eligible) == "table" and eligible[trait.Name] == true
    end

    local function operationCapabilities(trait, family, sellEligible, sameCount, observation)
      local levelCapability, levelReason = "none", "ownerSpecificLifecycle"
      local rarityCapability, rarityReason = "none", "ownerSpecificLifecycle"
      local removalCapability, removalReason = "none", "ownerSpecificLifecycle"
      local hasIdentity = trait.Id ~= nil

      if not hasIdentity then
        levelReason, rarityReason, removalReason = "missingInstanceIdentity", "missingInstanceIdentity", "missingInstanceIdentity"
      else
        if sameCount > 1 then
          levelReason = "multipleMatchingInstances"
        elseif family == "hexTalent" and #seleneModel.talentNodes(trait.Name, false) > 0
            and type(IncreaseTraitLevel) == "function"
            and type(UpdateTalentPointInvestedCache) == "function"
            and (type(TraitData) ~= "table" or type(TraitData[trait.Name]) ~= "table"
              or type(TraitData[trait.Name].AcquireFunctionName) ~= "string"
              or type(CallFunctionName) == "function") then
          levelCapability, levelReason = "increaseOne", ""
        elseif family == "chaos"
            and type(GetProcessedTraitData) == "function"
            and type(RemoveTraitData) == "function"
            and type(AddTraitToHero) == "function" then
          levelCapability, levelReason = "increaseOne", ""
        elseif family == "familiar" and familiarModel.canLevel(trait) then
          levelCapability, levelReason = "increaseOne", ""
        elseif family == "hammer" or family == "weaponAspect" or family == "costume"
            or family == "temporary" then
          levelReason = "notMeaningful"
        elseif family == "familiar" then
          levelReason = "ownerSpecificLifecycle"
        elseif family == "keepsake" or family == "arcana" then
          levelReason = "notMeaningful"
        elseif type(IncreaseTraitLevel) ~= "function" then
          levelReason = "nativePathUnavailable"
        elseif family == "directSpecial" and directSpecialLevelMeaningful(trait) then
          levelCapability, levelReason = "increaseOne", ""
        elseif family == "directSpecial" then
          levelReason = "notMeaningful"
        elseif family == "olympianHermes" and nativeLevelEligible(trait, observation) then
          levelCapability, levelReason = "increaseOne", ""
        else
          levelReason = family == "olympianHermes" and "notMeaningful" or "ownerSpecificLifecycle"
        end

        local rarities = availableRarities(trait)
        if sameCount > 1 then
          rarityReason = "multipleMatchingInstances"
        elseif trait.Rarity == nil or #rarities < 2 then
          rarityReason = "notMeaningful"
        elseif family == "hexTalent" and type(AddRarityToTraits) == "function" then
          rarityCapability, rarityReason = "setExact", ""
        elseif family == "chaos"
            and type(GetProcessedTraitData) == "function"
            and type(RemoveTraitData) == "function"
            and type(AddTraitToHero) == "function" then
          rarityCapability, rarityReason = "setExact", ""
        elseif family == "hammer" and type(AddRarityToTraits) == "function"
            and type(TraitData) == "table" and type(TraitData[trait.Name]) == "table"
            and type(TraitData[trait.Name].RarityLevels) == "table"
            and TraitData[trait.Name].RarityLevels.Legendary ~= nil then
          rarityCapability, rarityReason = "setExact", ""
        elseif family == "weaponAspect" then
          rarityReason = "permanentProgressionOwned"
        elseif family == "costume" or family == "temporary" or family == "familiar" then
          rarityReason = "notMeaningful"
        elseif family == "keepsake" and keepsakeModel.rankReady(trait) then
          rarityCapability, rarityReason = "setExact", ""
        elseif family == "keepsake" then
          rarityReason = "nativePathUnavailable"
        elseif family == "arcana" and arcanaModel.rankReady(trait) then
          rarityCapability, rarityReason = "setExact", ""
        elseif family == "arcana" then
          rarityReason = "ownerSpecificLifecycle"
        elseif type(AddRarityToTraits) ~= "function" then
          rarityReason = "nativePathUnavailable"
        elseif family == "directSpecial" and directSpecialRarityMeaningful(trait) then
          rarityCapability, rarityReason = "setExact", ""
        elseif family == "directSpecial" then
          rarityReason = "notMeaningful"
        elseif family == "olympianHermes" and sellEligible then
          rarityCapability, rarityReason = "setExact", ""
        else
          rarityReason = "ownerSpecificLifecycle"
        end

        local slotted = seleneModel.currentSpell()
        if sameCount > 1 and (family == "hex" or family == "hexTalent" or family == "costume") then
          removalReason = "multipleMatchingInstances"
        elseif family == "hex" and type(slotted) == "table" and slotted.TraitName == trait.Name
            and type(HeroHasTrait) == "function" and type(RemoveTrait) == "function"
            and type(UnequipWeapon) == "function" and type(UpdateTalentPointInvestedCache) == "function" then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "hexTalent" and #seleneModel.talentNodes(trait.Name, true) > 0
            and type(RemoveTraitData) == "function"
            and type(UpdateTalentPointInvestedCache) == "function" then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "chaos" and type(RemoveTraitData) == "function" then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "hammer" and hammerModel.removalReady(trait) then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "costume" and isArachneCostumeTrait(trait.Name)
            and type(RemoveTraitData) == "function" and type(SetupCostume) == "function" then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "temporary" and type(RemoveTraitData) == "function" then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "familiar" and familiarModel.removalReady() then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "keepsake" and keepsakeModel.removalReady() then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "arcana" then
          removalReason = "permanentProgressionOwned"
        elseif family == "weaponAspect" then
          removalReason = "permanentProgressionOwned"
        elseif family == "directSpecial" and directSpecialCostumeArmor(trait)
            and type(RemoveTraitData) == "function" and type(SetupCostume) == "function" then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "directSpecial" and directSpecialRemovalSafe(trait) then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "directSpecial" then
          removalReason = "ownerSpecificLifecycle"
        elseif family == "olympianHermes" and sellEligible and ordinaryRemovalModel.ready(trait) then
          removalCapability, removalReason = "singleInstanceForce", ""
        elseif family == "olympianHermes" and sellEligible then
          removalReason = "nativePathUnavailable"
        end
      end

      return levelCapability, levelReason, rarityCapability, rarityReason,
        removalCapability, removalReason
    end

    local function observationFingerprint()
      local result, append = M.observationRetention.fingerprint()
      local owner = M.runtimeOwners.traitInventory()
      local function appendSequence(value)
        append(value)
        if type(value) == "table" then
          for _, item in ipairs(value) do append(item) end
        end
      end
      local function appendMap(value)
        append(value)
        if type(value) ~= "table" then return end
        -- The same native table has stable traversal while untouched. Any
        -- insertion/removal may reorder pairs and conservatively invalidates
        -- the domain, which is safe and cheaper than sorting every request.
        for key, item in pairs(value) do append(key); append(item) end
      end

      append(M.traitInventoryGeneration)
      append(SessionState)
      append(CurrentRun)
      append(type(CurrentRun) == "table" and CurrentRun.CurrentRoom or nil)
      append(owner and owner.hero or nil)
      append(owner and owner.traits or nil)
      append(TraitData)
      append(LootData)
      append(GameState)
      append(type(GameState) == "table" and GameState.LastAwardTrait or nil)
      append(type(GameState) == "table" and GameState.EquippedFamiliar or nil)
      append(type(GameState) == "table" and GameState.MetaUpgradeState or nil)
      append(MetaUpgradeCardData)
      append(FamiliarData)
      append(PersistentKeepsakeKeys)
      append(TraitRarityData)
      append(MapState)
      append(type(MapState) == "table" and MapState.FamiliarUnit or nil)
      append(type(MapState) == "table" and type(MapState.FamiliarUnit) == "table"
        and MapState.FamiliarUnit.ObjectId or nil)

      -- Capability projection depends on function ownership as well as trait
      -- values. Function replacement is rare, but must invalidate a retained
      -- domain rather than preserve stale edit affordances.
      for _, name in ipairs({
        "IsGodTrait", "GetAllUpgradeableGodTraits", "IncreaseTraitLevel", "AddRarityToTraits",
        "GetProcessedTraitData", "RemoveTraitData", "AddTraitToHero", "GetTraitTooltipTitle",
        "GetLootSourceName", "UpdateTalentPointInvestedCache", "UpdateTraitNumber",
        "UnequipKeepsake", "EquipKeepsake", "UnequipWeapon", "RemoveTrait", "RemoveLastStand",
        "RemoveWeaponTrait", "UpdateLifePips", "Destroy", "SetupCostume", "CallFunctionName",
        "ValidateMaxHealth", "ValidateMaxMana", "HandleWeaponAnimSwaps", "GetEquippedWeapon",
        "HeroHasTrait", "ExtractValues", "UpdateHeroTraitDictionary", "CheckActivatedTraits",
        "RecordTraitPropertyChange", "ProcessHeroTraitChanges", "AddLinkedWeapons", "DeepCopyTable",
        "IsShownInHUD", "TraitUIAdd", "GetRarityValue",
      }) do append(_G[name]) end

      local hero = owner and owner.hero or nil
      append(type(hero) == "table" and hero.Weapons or nil)
      if type(hero) == "table" and type(hero.Weapons) == "table" then appendMap(hero.Weapons) end
      appendMap(type(MapState) == "table" and MapState.EquippedWeapons or nil)
      local aspect = type(GameState) == "table" and GameState.LastWeaponUpgradeName or nil
      if type(aspect) == "table" then appendMap(aspect) else append(aspect) end

      local slotted = type(hero) == "table" and hero.SlottedSpell or nil
      append(slotted)
      append(type(slotted) == "table" and slotted.TraitName or nil)
      append(type(slotted) == "table" and slotted.ObtainedDuoTalent or nil)
      local talents = type(slotted) == "table" and slotted.Talents or nil
      append(talents)
      if type(talents) == "table" then
        for depth, column in ipairs(talents) do
          append(depth); append(column)
          if type(column) == "table" then
            for slot, node in pairs(column) do
              append(slot); append(node)
              append(type(node) == "table" and node.Name or nil)
              append(type(node) == "table" and node.Invested or nil)
              append(type(node) == "table" and node.QueuedInvested or nil)
            end
          end
        end
      end

      local meta = type(GameState) == "table" and GameState.MetaUpgradeState or nil
      if type(meta) == "table" then
        for name, state in pairs(meta) do
          append(name); append(state)
          append(type(state) == "table" and state.Unlocked or nil)
          append(type(state) == "table" and state.Equipped or nil)
          append(type(state) == "table" and state.Level or nil)
          local adjacency = type(state) == "table" and state.AdjacencyBonuses or nil
          append(adjacency)
          append(type(adjacency) == "table" and adjacency.CustomMultiplier or nil)
          local card = type(MetaUpgradeCardData) == "table" and MetaUpgradeCardData[name] or nil
          append(card)
          append(type(card) == "table" and card.TraitName or nil)
          append(type(card) == "table" and card.OnGrantedFunctionName or nil)
          append(type(card) == "table" and card.OnUpgradedFunctionName or nil)
        end
      end

      local familiarName = type(GameState) == "table" and GameState.EquippedFamiliar or nil
      local familiar = type(FamiliarData) == "table" and FamiliarData[familiarName] or nil
      append(familiar)
      appendSequence(type(familiar) == "table" and familiar.TraitNames or nil)

      for index, trait in ipairs(owner and owner.traits or {}) do
        append(index); append(trait)
        if type(trait) == "table" then
          append(trait.Name); append(trait.Id); append(trait.StackNum); append(trait.Rarity)
          append(trait.RemainingUses); append(trait.Uses); append(trait.Slot)
          append(trait.BiomeStateTrait); append(trait.LootDataName); append(trait.SourceId)
          append(trait.CustomTitle); append(trait.IsHammerTrait); append(trait.IsWeaponEnchantment)
          append(trait.RequiredWeapon); append(trait.BlockStacking); append(trait.CurrentArmor)
          append(trait.RarityMultiplier); append(trait.BlockInRunRarify)
          append(trait.AnchorId)
          appendSequence(trait.PropertyChanges)
          for _, property in ipairs(trait.PropertyChanges or {}) do
            append(property.WeaponName); append(property.ExcludeLinked)
            appendSequence(property.WeaponNames)
          end
          append(trait.AcquireFunctionName); append(trait.AcquireFunction)
          append(trait.OnExpireFunctionName); append(trait.CurrentRoom); append(trait.RoomsPerUpgrade)
          append(trait.UseFunctionName); appendSequence(trait.UseFunctionNames)
          append(trait.AddMetaUpgradeLastStands); append(trait.OnLevelOrRarityChangeFunctionName)
          appendSequence(trait.InheritFrom)
          appendMap(trait.PreEquipWeapons)
          local traitSetup = trait.SetupFunction
          append(traitSetup); append(type(traitSetup) == "table" and traitSetup.Name or nil)
          append(trait.SetupFunctions)
          if type(trait.SetupFunctions) == "table" then
            for _, setup in pairs(trait.SetupFunctions) do
              append(setup); append(type(setup) == "table" and setup.Name or nil)
            end
          end

          local onExpire = trait.OnExpire
          append(onExpire)
          local linked = type(onExpire) == "table" and onExpire.TraitData or nil
          append(linked)
          append(type(linked) == "table" and linked.Name or nil)
          append(type(linked) == "table" and linked.RarityLevels or nil)

          -- TraitData is static source truth for one resident generation.
          -- Its table identity is sufficient; mutable mounted-instance state is
          -- tracked explicitly above. A replaced definition invalidates safely.
          local definition = type(TraitData) == "table" and TraitData[trait.Name] or nil
          append(definition)
          append(trait.RarityLevels)
          if type(trait.RarityLevels) == "table" then
            for _, rarity in ipairs({ "Common", "Rare", "Epic", "Heroic", "Legendary" }) do
              append(trait.RarityLevels[rarity])
            end
          end
        end
      end
      return result
    end

    local function traitIdentity(trait, sellEligible)
      local family = traitFamily(trait, sellEligible)
      local displayId = trait.Name
      if type(GetTraitTooltipTitle) == "function" then
        local titleOk, title = pcall(GetTraitTooltipTitle, trait)
        if titleOk and type(title) == "string" and title ~= "" then displayId = title end
      elseif type(trait.CustomTitle) == "string" and trait.CustomTitle ~= "" then
        displayId = trait.CustomTitle
      end
      local sourceId = family == "chaos" and "Chaos"
        or ((family == "hex" or family == "hexTalent") and "Selene"
        or (family == "hammer" and "WeaponUpgrade"
        or (family == "familiar" and familiarModel.ownerName()
        or (family == "keepsake" and keepsakeModel.ownerName()
        or (family == "arcana" and arcanaModel.ownerName(trait)
        or (family == "weaponAspect" and "" or traitSourceId(trait)))))))
      return {
        name = trait.Name, displayId = displayId, family = family, sourceId = sourceId,
        owner = family == "weaponAspect" and "WeaponAspect" or sourceId,
      }
    end

    local function unlistedTargets(listed)
      local targets = {}
      local owner = M.runtimeOwners.traitInventory()
      if owner == nil then return targets end
      for _, trait in ipairs(owner.traits) do
        if type(trait) == "table" and type(trait.Name) == "string" and trait.Name ~= ""
            and not listed[trait.Name] then
          listed[trait.Name] = true
          targets[#targets + 1] = traitIdentity(trait, sellScreenEligible(trait))
        end
      end
      return targets
    end

    local currentRunTraits = function()
      local result = setmetatable({}, arrayMeta)
      local owner = M.runtimeOwners.traitInventory()
      if owner == nil then return result, "noTraitOwner" end
      local runId = tostring(owner.run)
      -- These whole-inventory reads belong to this synchronous observation.
      -- No result survives into another dispatch or mutation revalidation.
      local observation = { nameCounts = {} }
      for _, trait in ipairs(owner.traits) do
        if type(trait) == "table" and type(trait.Name) == "string" then
          observation.nameCounts[trait.Name] = (observation.nameCounts[trait.Name] or 0) + 1
        end
      end
      for index, trait in ipairs(owner.traits) do
        if type(trait) == "table" and type(trait.Name) == "string" and trait.Name ~= "" then
          local sellEligible, sellReason = sellScreenEligible(trait)
          local identity = traitIdentity(trait, sellEligible)
          local family = identity.family
          local count = observation.nameCounts[trait.Name]
          local levelCapability, levelReason, rarityCapability, rarityReason,
            removalCapability, removalReason = operationCapabilities(trait, family, sellEligible, count, observation)
          if removalCapability == "none" and removalReason == "ownerSpecificLifecycle"
              and sellReason ~= "" and family == "olympianHermes" then
            removalReason = sellReason
          end
          result[#result + 1] = {
            generationId = M.traitInventoryGeneration,
            runId = runId,
            -- A row without the game-owned Id remains observable but cannot mutate.
            instanceId = trait.Id ~= nil and tostring(trait.Id) or ("missing:" .. tostring(index)),
            name = trait.Name,
            displayId = identity.displayId,
            family = family,
            sourceId = identity.sourceId,
            owner = identity.owner,
            level = traitLevel(trait),
            rarity = traitRarity(trait),
            hasRarity = trait.Rarity ~= nil,
            availableRarities = availableRarities(trait),
            sameNameCount = count,
            remainingUses = family == "temporary" and temporaryModel.value(trait)
              or (finite(trait.RemainingUses) and trait.RemainingUses or nil),
            lifecycleState = family == "chaos" and chaosLifecycleState(trait) or "",
            linkedTrait = family == "chaos" and chaosLinkedTraitName(trait) or "",
            canAdvanceLifecycle = family == "chaos" and chaosLifecycleState(trait) == "curse"
              and chaosLinkedTraitName(trait) ~= "" and type(RemoveTraitData) == "function",
            canSetRemainingUses = family == "temporary" and temporaryModel.canSet(trait),
            canExpire = family == "temporary" and temporaryModel.canExpire(trait),
            levelCapability = levelCapability,
            levelReason = levelReason,
            rarityCapability = rarityCapability,
            rarityReason = rarityReason,
            removalCapability = removalCapability,
            removalReason = removalReason,
            removalScopeAllMatching = (removalCapability == "nameLevelAllMatching"),
            deferredIssue = deferredTraitIssues[family],
          }
        end
      end
      return result, nil
    end

    local function resolveTraitTarget(params)
      local owner = M.runtimeOwners.traitInventory()
      if owner == nil then error("Trait mutation requires a live trait owner") end
      if params.generationId ~= M.traitInventoryGeneration then
        error("Trait selection belongs to a stale runtime generation")
      end
      if params.runId ~= tostring(owner.run) then error("Trait selection belongs to a stale run") end
      if type(params.instanceId) ~= "string" or params.instanceId == ""
          or string.find(params.instanceId, "missing:", 1, true) == 1 then
        error("Trait instance is no longer present")
      end
      local target = nil
      for _, trait in ipairs(owner.traits) do
        if type(trait) == "table" and trait.Id ~= nil and tostring(trait.Id) == params.instanceId then
          target = trait
          break
        end
      end
      if target == nil then error("Trait instance is no longer present") end
      local sellEligible = sellScreenEligible(target)
      local family = traitFamily(target, sellEligible)
      local count = sameNameCount(target.Name)
      local expectedRarity = type(params.expectedRarity) == "string" and params.expectedRarity or ""
      local expectedRemainingUses = params.expectedRemainingUses
      local observedRemainingUses = family == "temporary" and temporaryModel.value(target)
        or (finite(target.RemainingUses) and target.RemainingUses or nil)
      if target.Name ~= params.trait or family ~= params.family
          or traitLevel(target) ~= params.expectedLevel or traitRarity(target) ~= expectedRarity
          or count ~= params.expectedSameNameCount
          or (expectedRemainingUses ~= nil and observedRemainingUses ~= expectedRemainingUses) then
        error("Trait target changed since selection")
      end
      return target, family, sellEligible, count
    end

    local function targetHasRarity(rarities, rarity)
      for _, value in ipairs(rarities) do if value == rarity then return true end end
      return false
    end

    local function rebuildChaosTarget(target, targetLevel, targetRarity)
      if chaosLifecycleState(target) == "" then error("Chaos trait editing is unavailable") end
      requireFunctions("Chaos trait editing", { "GetProcessedTraitData", "RemoveTraitData", "AddTraitToHero", "DeepCopyTable" })
      local level = targetLevel or traitLevel(target)
      local rarity = targetRarity or traitRarity(target)
      local rebuilt = GetProcessedTraitData({
        Unit = CurrentRun.Hero, TraitName = target.Name, StackNum = level, Rarity = rarity,
      })
      if type(rebuilt) ~= "table" then error("Chaos trait edit failed") end
      rebuilt.Id = target.Id
      rebuilt.StackNum = level
      rebuilt.Rarity = rarity

      for _, key in ipairs({ "RemainingUses", "Uses", "CurrentRoom", "TraitTitle" }) do
        if target[key] ~= nil then rebuilt[key] = DeepCopyTable(target[key]) end
      end

      if chaosLifecycleState(target) == "curse" then
        local linkedName = chaosLinkedTraitName(target)
        if linkedName == "" then error("Chaos trait editing is unavailable") end
        local queuedLevel = targetLevel or traitLevel(target.OnExpire.TraitData)
        local queued = GetProcessedTraitData({
          Unit = CurrentRun.Hero, TraitName = linkedName, StackNum = queuedLevel, Rarity = rarity,
        })
        if type(queued) ~= "table" then error("Chaos trait edit failed") end
        queued.StackNum = queuedLevel
        queued.Rarity = rarity
        rebuilt.OnExpire = type(target.OnExpire) == "table" and DeepCopyTable(target.OnExpire) or {}
        rebuilt.OnExpire.TraitData = queued
        rebuilt.TraitTitle = target.TraitTitle or rebuilt.TraitTitle
          or ("ChaosCombo_" .. target.Name .. "_" .. linkedName)
      end

      RemoveTraitData(CurrentRun.Hero, target, {
        Silent = true, SkipExpire = true, SkipActivatedTraitUpdate = true,
      })
      local added = AddTraitToHero({
        TraitData = rebuilt,
        SkipNewTraitHighlight = true,
        SkipActivatedTraitUpdate = true,
        SkipSetup = true,
        SkipQuestStatusCheck = true,
      })
      if type(added) ~= "table" or tostring(added.Id) ~= tostring(target.Id) then
        error("Chaos trait edit failed")
      end
      return added
    end

    local function mutate(command, params)
      if command == "set_trait_level" then
        local function validateLevelTarget()
          local target, family, sellEligible, count = resolveTraitTarget(params)
          integer(params.targetLevel, 1)
          if params.targetLevel <= traitLevel(target) then
            error("Trait target level must be higher than the current level")
          end
          local levelCapability = operationCapabilities(target, family, sellEligible, count)
          if levelCapability ~= "increaseOne" then
            error("Trait level editing is unavailable for the selected target")
          end
          if family == "chaos" then
            requireFunctions("Chaos trait level editing", { "GetProcessedTraitData", "RemoveTraitData", "AddTraitToHero", "DeepCopyTable" })
          elseif family == "hexTalent" then
            local delta = params.targetLevel - traitLevel(target)
            if #seleneModel.talentNodes(target.Name, false) < delta then
              error("Not enough uninvested Path of Stars nodes remain for the requested level")
            end
            requireFunctions("Selene talent level editing", {
              "IncreaseTraitLevel", "UpdateTalentPointInvestedCache",
            })
            local base = type(TraitData) == "table" and TraitData[target.Name] or nil
            if type(base) == "table" and type(base.AcquireFunctionName) == "string" then
              requireFunctions("Selene talent acquire callback", { "CallFunctionName" })
            end
          elseif family == "familiar" then
            requireFunctions("Familiar trait level editing", { "IncreaseTraitLevel" })
          elseif family == "directSpecial" then
            requireFunctions("direct special trait level editing", { "IncreaseTraitLevel" })
          -- Ordinary God boons are re-checked against the game's real Pom
          -- eligibility. Direct special traits have their own processed-effect
          -- capability gate above and never borrow GodLoot eligibility.
          elseif family == "olympianHermes" then
            requireFunctions("trait level editing", { "GetAllUpgradeableGodTraits", "IncreaseTraitLevel" })
            local ok, eligible = pcall(GetAllUpgradeableGodTraits, 1)
            if not ok or type(eligible) ~= "table" or not eligible[target.Name] then
              error("Trait is no longer eligible for a meaningful level increase")
            end
          else
            requireFunctions("trait level editing", { "IncreaseTraitLevel" })
          end
          return target, family
        end
        return actionLedger.run(command, params, function()
          -- Resolve again immediately before the mutation, after the deterministic
          -- preflight and after action() has ruled out a duplicate request.
          local live, family = validateLevelTarget()
          local upgraded
          if family == "chaos" then
            upgraded = rebuildChaosTarget(live, params.targetLevel, nil)
          elseif family == "hexTalent" then
            local before = traitLevel(live)
            local delta = params.targetLevel - before
            local nodes = seleneModel.talentNodes(live.Name, false)
            local base = type(TraitData) == "table" and TraitData[live.Name] or nil
            upgraded = live
            for index = 1, delta do
              local selected = nodes[index] and nodes[index].node or nil
              if type(selected) ~= "table" then
                error("Selene talent tree changed before the requested level was applied")
              end
              selected.Invested = true
              selected.QueuedInvested = nil
              local beforeStep = traitLevel(upgraded)
              local ok, nextTrait = pcall(IncreaseTraitLevel, upgraded)
              local liveStep = traitLevel(upgraded)
              if not ok then
                if liveStep == beforeStep then
                  selected.Invested = false
                  selected.QueuedInvested = nil
                end
                UpdateTalentPointInvestedCache()
                error(nextTrait)
              end
              if type(nextTrait) ~= "table" or traitLevel(nextTrait) <= beforeStep then
                if liveStep == beforeStep then
                  selected.Invested = false
                  selected.QueuedInvested = nil
                end
                UpdateTalentPointInvestedCache()
                error("Trait level increase did not reach the requested target level")
              end
              upgraded = nextTrait
              if type(base) == "table" and type(base.AcquireFunctionName) == "string" then
                CallFunctionName(base.AcquireFunctionName, base.AcquireFunctionArgs, upgraded)
              end
            end
            UpdateTalentPointInvestedCache()
          else
            local before = traitLevel(live)
            local delta = params.targetLevel - before
            upgraded = IncreaseTraitLevel(live, delta)
          end
          if type(upgraded) ~= "table" or traitLevel(upgraded) ~= params.targetLevel then
            error("Trait level increase did not reach the requested target level")
          end
        end, validateLevelTarget)
      end
      if command == "set_trait_rarity" then
        local function validateRarityTarget()
          local target, family, sellEligible, count = resolveTraitTarget(params)
          local _, _, rarityCapability = operationCapabilities(target, family, sellEligible, count)
          local rarities = availableRarities(target)
          if rarityCapability ~= "setExact" or not targetHasRarity(rarities, params.rarity)
              or params.rarity == traitRarity(target) then
            error("Trait rarity editing is unavailable for the selected target")
          end
          if family == "chaos" then
            requireFunctions("Chaos trait rarity editing", { "GetProcessedTraitData", "RemoveTraitData", "AddTraitToHero", "DeepCopyTable" })
          elseif family == "hexTalent" then
            requireFunctions("Selene talent rarity editing", { "AddRarityToTraits" })
          elseif family == "keepsake" then
            if not keepsakeModel.targetRankAvailable(target, params.rarity) then
              error("Trait rarity editing is unavailable for the selected target")
            end
          elseif family == "arcana" then
            if not arcanaModel.targetRankAvailable(target, params.rarity) then
              error("Trait rarity editing is unavailable for the selected target")
            end
            requireFunctions("Arcana runtime rank editing", {
              "RemoveWeaponTrait", "AddTraitToHero", "ValidateMaxHealth",
              "ValidateMaxMana", "HandleWeaponAnimSwaps",
            })
          else
            requireFunctions("trait rarity editing", { "AddRarityToTraits" })
          end
          return target, family
        end
        return actionLedger.run(command, params, function()
          local live, family = validateRarityTarget()
          local upgraded
          if family == "chaos" then
            upgraded = rebuildChaosTarget(live, nil, params.rarity)
          elseif family == "keepsake" then
            upgraded = keepsakeModel.rebuildRarity(live, params.rarity)
          elseif family == "arcana" then
            upgraded = arcanaModel.rebuildRarity(live, params.rarity)
          else
            upgraded = AddRarityToTraits({}, {
              NumTraits = 1,
              ForceUpgrade = { live },
              TargetRarityName = params.rarity,
              Silent = true,
            })
          end
          if type(upgraded) ~= "table" or upgraded.Rarity ~= params.rarity then
            error("Trait rarity recompute did not reach the requested rarity")
          end
        end, validateRarityTarget)
      end
      if command == "set_trait_remaining_uses" then
        local function validateTemporaryDurationTarget()
          local target, family = resolveTraitTarget(params)
          if family ~= "temporary" or not temporaryModel.canSet(target) then
            error("Temporary effect duration editing is unavailable for the selected target")
          end
          integer(params.targetRemainingUses, 1)
          return target
        end
        return actionLedger.run(command, params, function()
          local live = validateTemporaryDurationTarget()
          temporaryModel.set(live, params.targetRemainingUses)
        end, validateTemporaryDurationTarget)
      end
      if command == "expire_trait" then
        local function validateTemporaryExpiryTarget()
          local target, family = resolveTraitTarget(params)
          if family ~= "temporary" or not temporaryModel.canExpire(target) then
            error("Temporary effect expiry is unavailable for the selected target")
          end
          return target
        end
        return actionLedger.run(command, params, function()
          local live = validateTemporaryExpiryTarget()
          temporaryModel.expire(live)
        end, validateTemporaryExpiryTarget)
      end
      if command == "remove_trait" then
        local function validateRemovalTarget()
          local target, family, sellEligible, count = resolveTraitTarget(params)
          local _, _, _, _, removalCapability = operationCapabilities(target, family, sellEligible, count)
          if removalCapability == "none" then
            error("Trait removal is unavailable for the selected target")
          end
          if removalCapability == "singleInstanceForce" and family == "olympianHermes" then
            ordinaryRemovalModel.validate(target)
          elseif removalCapability == "singleInstanceForce" and family == "hex" then
            requireFunctions("Selene spell removal", {
              "HeroHasTrait", "RemoveTrait", "UnequipWeapon", "UpdateTalentPointInvestedCache",
            })
          elseif removalCapability == "singleInstanceForce" and family == "hexTalent" then
            requireFunctions("Selene talent removal", {
              "RemoveTraitData", "UpdateTalentPointInvestedCache",
            })
          elseif removalCapability == "singleInstanceForce" and family == "hammer" then
            requireFunctions("Hammer trait removal", { "RemoveTraitData" })
            if type(target) == "table" and type(target.PreEquipWeapons) == "table"
                and next(target.PreEquipWeapons) ~= nil then
              requireFunctions("Hammer helper weapon removal", { "UnequipWeapon" })
            end
          elseif removalCapability == "singleInstanceForce" and family == "directSpecial"
              and directSpecialCostumeArmor(target) then
            requireFunctions("direct costume armor removal", { "RemoveTraitData", "SetupCostume" })
          elseif removalCapability == "singleInstanceForce" and family == "costume" then
            requireFunctions("Arachne costume removal", { "RemoveTraitData", "SetupCostume" })
          elseif removalCapability == "singleInstanceForce" and family == "temporary" then
            requireFunctions("temporary effect cancellation", { "RemoveTraitData" })
          elseif removalCapability == "singleInstanceForce" and family == "familiar" then
            if not familiarModel.removalReady() then
              error("Familiar owner removal is unavailable")
            end
          elseif removalCapability == "singleInstanceForce" and family == "keepsake" then
            if not keepsakeModel.removalReady() then
              error("Keepsake owner removal is unavailable")
            end
          elseif removalCapability == "singleInstanceForce" then
            requireFunctions("direct trait removal", { "RemoveTraitData" })
          else
            error("Trait removal capability is unknown")
          end
          return target, removalCapability, family
        end
        return actionLedger.run(command, params, function()
          local live, removalCapability, family = validateRemovalTarget()
          if family == "olympianHermes" then
            ordinaryRemovalModel.remove(live)
          elseif family == "hex" then
            seleneModel.teardown()
            local slotted = seleneModel.currentSpell()
            if type(slotted) == "table" or HeroHasTrait(live.Name) then
              error("Selene spell removal left owner state mounted")
            end
          elseif family == "hammer" then
            hammerModel.removeMounted(live)
          elseif family == "costume" then
            removeCostume(live)
          elseif family == "temporary" then
            temporaryModel.cancel(live)
          elseif family == "familiar" then
            familiarModel.teardown()
          elseif family == "keepsake" then
            keepsakeModel.teardown()
          elseif family == "directSpecial" then
            removeDirectSpecial(live)
          elseif family == "hexTalent" then
            local ok, removalError = pcall(
              RemoveTraitData, CurrentRun.Hero, live, { Silent = true, SkipExpire = true }
            )
            local stillMounted = false
            for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
              if type(trait) == "table" and trait.Name == live.Name then
                stillMounted = true
                break
              end
            end
            if not stillMounted then
              for _, nodeEntry in ipairs(seleneModel.talentNodes(live.Name, true)) do
                nodeEntry.node.Invested = false
                nodeEntry.node.QueuedInvested = nil
              end
              UpdateTalentPointInvestedCache()
            end
            if not ok then error(removalError) end
            if stillMounted then error("Selene talent removal left the mounted effect present") end
          else
            -- Bounded object-level force removal for an audited declarative trait.
            -- SkipExpire prevents a one-shot/reward expiration path from firing;
            -- capability projection refuses owner state that cannot be torn down here.
            RemoveTraitData(CurrentRun.Hero, live, { Silent = true, SkipExpire = true })
            for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
              if type(trait) == "table" and trait.Id ~= nil and tostring(trait.Id) == params.instanceId then
                error("Direct trait removal left the selected instance mounted")
              end
            end
          end
        end, validateRemovalTarget)
      end
      if command == "advance_trait_lifecycle" then
        local function validateChaosAdvance()
          local target, family = resolveTraitTarget(params)
          if family ~= "chaos" or chaosLifecycleState(target) ~= "curse"
              or chaosLinkedTraitName(target) == "" then
            error("Chaos lifecycle transition is unavailable")
          end
          requireFunctions("Chaos lifecycle transition", { "RemoveTraitData" })
          return target, chaosLinkedTraitName(target)
        end
        return actionLedger.run(command, params, function()
          local live, linkedName = validateChaosAdvance()
          RemoveTraitData(CurrentRun.Hero, live, { Silent = true })
          local replacement = nil
          for _, trait in ipairs(CurrentRun.Hero.Traits or {}) do
            if type(trait) == "table" and trait.Id ~= nil
                and tostring(trait.Id) == params.instanceId then
              replacement = trait
              break
            end
          end
          if type(replacement) ~= "table" or replacement.Name ~= linkedName
              or chaosLifecycleState(replacement) ~= "blessing" then
            error("Chaos lifecycle transition failed")
          end
        end, validateChaosAdvance)
      end
      error("Unknown trait mutation command")
    end

    return {
      currentRunTraits = currentRunTraits,
      unlistedTargets = unlistedTargets,
      observationFingerprint = observationFingerprint,
      mutate = mutate,
      isArachneCostumeChoice = isArachneCostumeChoice,
      applyCostume = applyCostume,
    }
  end)()

  runtimeState.roomGeneration = (function()
    -- The single Hades gathering strategy declaration. Wire enums name these
    -- families; native source, cache, tool and collection meaning lives here.
    local strategies = {
      flora = { point = "HarvestPoint", num = "NumHarvestPoints", cache = "HarvestPointChoicesIds", allowed = "HarvestPointsAllowed", usable = "UseableHarvestPoint", familiarTool = "ToolHarvest", data = "HarvestData", callback = "UseHarvestPoint" },
      mining = { point = "PickaxePoint", num = "NumPickaxePoints", cache = "PickaxePointChoices", allowed = "PickaxePointsAllowed", flag = "PickaxePointSuccess", usable = "UseablePickaxePoint", tool = "ToolPickaxe", data = "PickaxePointData", chosen = "ChosenPickaxePointData", callback = "UsePickaxePoint" },
      digging = { point = "ShovelPoint", num = "NumShovelPoints", cache = "ShovelPointChoices", allowed = "ShovelPointsAllowed", flag = "ShovelPointSuccess", usable = "UseableShovelPoint", tool = "ToolShovel", data = "ShovelPointData", callback = "UseShovelPoint" },
      shades = { point = "ExorcismPoint", num = "NumExorcismPoints", cache = "ExorcismPointChoices", allowed = "ExorcismPointsAllowed", flag = "ExorcismPointSuccess", usable = "UseableExorcismPoint", tool = "ToolExorcismBook", data = "ExorcismData", chosen = "ChosenExorcismPointData", used = "ExorcismPointUsed", complex = true, callback = "UseExorcismPoint" },
      fishing = { point = "FishingPoint", num = "NumFishingPoints", cache = "FishingPointChoices", allowed = "FishingPointsAllowed", flag = "FishingPointSuccess", usable = "UseableFishingPoint", tool = "ToolFishingRod", data = "FishingData", used = "FishingPointUsed", complex = true, callback = "UseFishingPoint" },
    }
    local pointCounters = {}
    for _, strategy in pairs(strategies) do pointCounters[strategy.num] = true end

    local function gatheringRequirementsWithoutFrequencyLimits(requirements, isAccumulationBranch)
      local copy = {}
      for key, value in pairs(requirements) do
        if type(key) ~= "number" then copy[key] = value end
      end
      if isAccumulationBranch then copy.ChanceToPlay = nil end
      for _, rule in ipairs(requirements) do
        local path = rule.Path
        local spacing = rule.SumPrevRooms ~= nil and rule.Comparison == "<=" and rule.Value == 0
          and type(path) == "table" and #path == 1 and pointCounters[path[1]]
        if not spacing then copy[#copy + 1] = rule end
      end
      if requirements.OrRequirements ~= nil then
        copy.OrRequirements = {}
        for i, branch in ipairs(requirements.OrRequirements) do
          -- Regional collection/accumulation alternatives add a second spawn roll.
          copy.OrRequirements[i] = gatheringRequirementsWithoutFrequencyLimits(branch, true)
        end
      end
      return copy
    end

    local function chaosRequirementsWithoutSpacing(requirements)
      if type(requirements) ~= "table" or type(requirements.NamedRequirements) ~= "table" then return requirements end
      local copy = ShallowCopyTable(requirements)
      copy.NamedRequirements = {}
      for _, name in ipairs(requirements.NamedRequirements) do
        if name ~= "NoRecentChaosEncounter" then copy.NamedRequirements[#copy.NamedRequirements + 1] = name end
      end
      return copy
    end

    local frames = setmetatable({}, { __mode = "k" })
    local chaosRooms = setmetatable({}, { __mode = "k" })
    local preparedChaosFrame
    local function liveFrame(frame)
      return frame ~= nil and not M.terminalActionUnknown and frame.session == SessionState
        and frame.run == CurrentRun and type(CurrentRun) == "table" and frame.hero == CurrentRun.Hero
    end
    local function enabled()
      return next(M.gatheringProbabilities) ~= nil or M.chaosGateProbability ~= nil or liveFrame(preparedChaosFrame)
    end
    local nativeFunctions = {
      room = { "CreateRoom", "DeepCopyTable", "ShallowCopyTable" },
      chaos = { "IsSecretDoorEligible", "IsRoomEligible", "GetIdsByType", "ChooseNextRoomData", "HandleSecretSpawns", "AttemptUseDoor", "GetSecretDoorCost" },
      chaosAction = { "SpawnObstacle", "AssignRoomToExitDoor", "UseHeroTraitsWithValue",
        "RemoveRandomValue", "RandomSynchronize", "IsEmpty", "DeepCopyTable", "SetupHarvestPoints",
        "CheckRoomExitsReady", "CreateDoorRewardPreview", "ExitDoorUnlockedPresentation", "thread" },
      gathering = { "HasFamiliarTool", "GetTotalHeroTraitValue", "IsGameStateEligible" },
      toolChance = { "GetHarvestPointSpawnChance", "RandomChance" },
    }
    local function functionsPresent(names)
      for _, name in ipairs(names) do if type(_G[name]) ~= "function" then return false end end
      return true
    end
    local function usesToolChance()
      for family, strategy in pairs(strategies) do
        if strategy.tool and M.gatheringProbabilities[family] ~= nil then return true end
      end
      return false
    end
    -- Independent native owner prerequisites. The shared CreateRoom interception
    -- stays active for either owner, even while the other is waiting for its
    -- own entry points. This is not an all-or-nothing room availability gate.
    local function gatheringAvailable()
      return next(M.gatheringProbabilities) ~= nil and functionsPresent(nativeFunctions.room)
        and functionsPresent(nativeFunctions.gathering)
        and (not usesToolChance() or functionsPresent(nativeFunctions.toolChance))
    end
    local function chaosAvailable()
      return functionsPresent(nativeFunctions.room) and functionsPresent(nativeFunctions.chaos)
    end
    local function chaosDestinationAvailable(run, room)
      if type(RoomData) ~= "table" or type(RoomSets) ~= "table" or type(RoomSets.Chaos) ~= "table"
          or type(RoomSets[room.RoomSetName]) ~= "table" or room.RoomSetName == "Chaos" or room.UsePreviousRoomSet or room.DoAnomalies then return false end
      local function eligible(data)
        return type(data) == "table" and data.RoomSetName == "Chaos" and data.UsePreviousRoomSet and data.PauseBiomeState
          and IsRoomEligible(run, room, data, { ForceNextRoomSet = "Chaos" })
      end
      -- The native chooser gives this global override priority over its requested
      -- room set. Validate that actual destination before any force consumption.
      if ForceNextRoom ~= nil and RoomData[ForceNextRoom] ~= nil then
        local inPool = false
        for _, name in ipairs(RoomSets.Chaos) do if name == ForceNextRoom then inPool = true; break end end
        return inPool and eligible(RoomData[ForceNextRoom])
      end
      for _, name in ipairs(RoomSets.Chaos) do if eligible(RoomData[name]) then return true end end
      return false
    end
    local function release()
      releaseHook("CreateRoom")
      releaseHook("GetHarvestPointSpawnChance")
      releaseHook("RandomChance")
      releaseHook("IsSecretDoorEligible")
      preparedChaosFrame = nil
      if next(chaosRooms) ~= nil then chaosRooms = setmetatable({}, { __mode = "k" }) end
    end
    local function install()
      local gathering, chaos = gatheringAvailable(), chaosAvailable()
      local rollsChaos = chaos and M.chaosGateProbability ~= nil
      -- Returning to Default stops new rolls but keeps positive prepared rooms
      -- on their captured eligibility path until the run ends.
      if chaos and (rollsChaos or liveFrame(preparedChaosFrame)) then
        installHook("IsSecretDoorEligible", function(original, run, room)
          local captured = chaosRooms[room]
          if not liveFrame(captured) or room.ForceSecretDoor or run ~= CurrentRun
              or room ~= CurrentRun.CurrentRoom or not chaosAvailable() then return original(run, room) end
          -- Zero suppresses uncommitted Hero force before its native owner can
          -- consume it. Nonzero retains that force source's native eligibility.
          if captured.probability == 0 then
            if M.chaosGateProbability == nil then return original(run, room) end
            return false
          end
          local points = GetIdsByType({ Name = "SecretPoint" })
          if type(points) ~= "table" or next(points) == nil or not chaosDestinationAvailable(run, room) then return false end
          local eligibilityRoom = ShallowCopyTable(room)
          local requirements = room.SecretDoorRequirements or (RoomData.BaseRoom and RoomData.BaseRoom.SecretDoorRequirements)
          eligibilityRoom.SecretDoorRequirements = chaosRequirementsWithoutSpacing(requirements)
          return original(run, eligibilityRoom)
        end, "session")
      else releaseHook("IsSecretDoorEligible") end
      if gathering and usesToolChance() then
        installHook("GetHarvestPointSpawnChance", function(original, data, room)
          local frame = frames[coroutine.running()]
          if not liveFrame(frame) then return original(data, room) end
          for family, strategy in pairs(strategies) do
            if strategy.tool and _G[strategy.data] == data then
              local percentage = frame.probabilities[family]
              if percentage == nil then break end
              if percentage == 0 or room[data.RoomChanceName] == 0 then return -1 end
              frame.nextGatheringRoll = strategy.flag
              return percentage / 100
            end
          end
          return original(data, room)
        end, "session")
        installHook("RandomChance", function(original, ...)
          local frame = frames[coroutine.running()]
          local flag = liveFrame(frame) and frame.nextGatheringRoll
          if not flag then return original(...) end
          frame.nextGatheringRoll = nil
          -- CreateRoom rolls immediately after reading the tool chance. Keep its
          -- draw in place, but withhold this candidate from native arbitration.
          if original(...) then frame.gatheringSuccesses[flag] = true end
          return false
        end, "session")
      else
        releaseHook("GetHarvestPointSpawnChance")
        releaseHook("RandomChance")
      end
      if not gathering and not rollsChaos then releaseHook("CreateRoom"); return end
      installHook("CreateRoom", function(original, roomData, args)
        local gatheringReady = gatheringAvailable()
        local chaosReady = M.chaosGateProbability ~= nil and chaosAvailable()
        if M.terminalActionUnknown or type(CurrentRun) ~= "table"
            or (not gatheringReady and not chaosReady) then return original(roomData, args) end
        local input, inputArgs = DeepCopyTable(roomData), DeepCopyTable(args or {})
        local probabilities = gatheringReady and ShallowCopyTable(M.gatheringProbabilities) or {}
        local chaos = chaosReady and M.chaosGateProbability or nil
        local overrides = inputArgs.RoomOverrides or {}
        local effective = ShallowCopyTable(input)
        for key, value in pairs(overrides) do effective[key] = value end
        if chaos ~= nil and effective.RoomSetName ~= "Chaos" then
          overrides.SecretSpawnChance = chaos == 0 and -1 or chaos / 100
        else chaos = nil
        end

        local projectedRequirements = {}
        if not CurrentRun.ActiveBounty and not CurrentRun.IsDreamRun then
          for family, percentage in pairs(probabilities) do
            local strategy = strategies[family]
            if percentage > 0 and effective["Has" .. strategy.point] then
              local key = strategy.point .. "Requirements"
              local data = _G[strategy.data]
              local requirements = effective[key] or (data and data.DefaultGameStateRequirements)
              if type(requirements) == "table" then
                overrides[key] = gatheringRequirementsWithoutFrequencyLimits(requirements, false)
                projectedRequirements[key] = true
              end
            end
          end
        end
        local flora = probabilities.flora
        if flora ~= nil then
          local familiar = HasFamiliarTool("ToolHarvest")
          -- Native eligibility/force checks run exactly once in CreateRoom.
          -- The pure bonus read is safe only with the native Hero trait owner;
          -- early rooms without that owner retain their native arrays.
          local ordinary = not CurrentRun.ActiveBounty and not CurrentRun.IsDreamRun and effective.HasHarvestPoint
          local canProject = not familiar or (type(CurrentRun.Hero) == "table" and type(CurrentRun.Hero.Traits) == "table")
          if ordinary and canProject then
            local chances = effective.HarvestPointChances or HarvestData.DefaultSpawnChances
            local bonus = familiar and GetTotalHeroTraitValue("FamiliarResourceBonusChance") or 0
            local projected = {}
            for index in ipairs(chances) do projected[index] = (flora == 0 and -1 or flora / 100) - bonus end
            if overrides.HarvestPointChances ~= nil then overrides.HarvestPointChances = projected
            else input.HarvestPointChances = projected end
          end
        end
        local key = coroutine.running()
        local previous = frames[key]
        if next(overrides) ~= nil then inputArgs.RoomOverrides = overrides end
        local frame = { probabilities = probabilities, probability = chaos, gatheringSuccesses = {},
          session = SessionState, run = CurrentRun, hero = CurrentRun.Hero }
        frames[key] = frame
        local ok, result = pcall(original, input, inputArgs)
        frames[key] = previous
        if type(args) == "table" then args.RewardStoreName = inputArgs.RewardStoreName end
        if not ok then error(result) end
        if type(result) == "table" then
          for field in pairs(projectedRequirements) do result[field] = effective[field] end
          if liveFrame(frame) then
            for flag in pairs(frame.gatheringSuccesses) do result[flag] = true end
            if chaos ~= nil then
              chaosRooms[result] = frame
              if chaos > 0 then preparedChaosFrame = frame end
            end
          end
        end
        return result
      end, "session")
    end
    local function setProbabilities(values)
      if type(values) ~= "table" then error("Invalid gathering probability") end
      local normalized = {}
      for family, value in pairs(values) do
        if strategies[family] == nil or not finite(value) or value < 0 or value > 100 then error("Invalid gathering probability") end
        normalized[family] = value
      end
      runtimeState.markMutation()
      M.gatheringProbabilities = normalized
      install()
    end
    local function setChaosProbability(value)
      if value ~= nil and (not finite(value) or value < 0 or value > 100) then error("Invalid Chaos Gate probability") end
      runtimeState.markMutation()
      M.chaosGateProbability = value
      install()
    end
    local generated = setmetatable({}, { __mode = "k" })
    local observation, serial = nil, 0
    local function resourcesUsable(values)
      if type(values) ~= "table" or next(values) == nil then return false end
      for name, amount in pairs(values) do if type(ResourceData) ~= "table" or ResourceData[name] == nil or not finite(amount) or amount <= 0 then return false end end
      return true
    end
    local function eligiblePool(family, room)
      local strategy = strategies[family]
      local data = _G[strategy.data]
      if type(data) ~= "table" then return {} end
      local pool = {}
      if family == "fishing" then
        if type(GetCurrentFishingBiomeName) ~= "function" or type(data.BiomeFish) ~= "table" or type(data.FishValues) ~= "table" then return pool end
        for index, option in ipairs(data.BiomeFish[GetCurrentFishingBiomeName()] or data.BiomeFish.Defaults or {}) do
          if data.FishValues[option.Name] ~= nil and IsGameStateEligible(option, option.GameStateRequirements) then pool[index] = option end
        end
      else
        for index, option in ipairs(data.WeightedOptions or {}) do
          local usable = family == "mining" and finite(option.MaxHealth) and option.MaxHealth > 0 and type(ResourceData) == "table" and ResourceData[option.ResourceName] ~= nil
            or family ~= "mining" and not option.ConsumableName and resourcesUsable(option.AddResources)
          if usable and IsGameStateEligible(option, option.GameStateRequirements, { RoomSetName = room.RoomSetName }) then pool[index] = option end
        end
      end
      return pool
    end
    local function inspect(family)
      local strategy = strategies[family]
      local owner = M.runtimeOwners.roomContext()
      if not strategy or M.terminalActionUnknown or owner == nil
          or type(MapState) ~= "table" or type(MapState.ActiveObstacles) ~= "table" then
        return nil, "hades2.gathering.unavailable.scene"
      end
      local room, hero = owner.room, owner.hero
      if MapState.HostilePolymorph then return nil, "hades2.gathering.unavailable.polymorph" end
      if (type(ScreenState) == "table" and ScreenState.InTransition) or next(ActiveScreens or {}) ~= nil then return nil, "hades2.gathering.unavailable.scene" end
      for _, name in ipairs({ "SetupHarvestPoints", "GetInactiveIdsByType", "Activate", "SetupObstacle", "IsUseable", "IsGameStateEligible", "HasFamiliarTool", "DeepCopyTable", "GetConfigOptionValue", "IsEmpty", "RemoveRandomValue", strategy.callback }) do
        if type(_G[name]) ~= "function" then return nil, "hades2.gathering.unavailable.native" end
      end
      if GetConfigOptionValue({ Name = "EditingMode" }) or not finite(room[strategy.num]) or type(CurrentRun.BiomeHarvestPointsSeen) ~= "table" then return nil, "hades2.gathering.unavailable.scene" end
      if type(ObstacleData) ~= "table" or type(ObstacleData[strategy.point]) ~= "table" or ObstacleData[strategy.point].OnUsedFunctionName ~= strategy.callback then return nil, "hades2.gathering.unavailable.native" end
      local familiarTool = strategy.tool or strategy.familiarTool
      if HasFamiliarTool(familiarTool) and (type(MapState.FamiliarUnit) ~= "table" or not finite(MapState.FamiliarUnit.ObjectId) or MapState.FamiliarUnit.ObjectId <= 0) then return nil, "hades2.gathering.unavailable.familiar" end
      if strategy.tool and type(HasAccessToTool) ~= "function" then return nil, "hades2.gathering.unavailable.native" end
      local toolAccess = not strategy.tool or not not HasAccessToTool(strategy.tool)
      if strategy.complex and (type(IsComplexHarvestAllowed) ~= "function" or not IsComplexHarvestAllowed()) then return nil, "hades2.gathering.unavailable.complex" end
      if family == "fishing" and type(ScreenAnchors) == "table" and ScreenAnchors.LavaVignetteId then return nil, "hades2.gathering.unavailable.lava" end
      if number(room[strategy.num]) > 0 or room[strategy.usable] or strategy.used and room[strategy.used]
          or type(room[strategy.cache]) == "table" and next(room[strategy.cache]) ~= nil
          or strategy.chosen and room[strategy.chosen] ~= nil or generated[room] and generated[room][family] then return nil, "hades2.gathering.unavailable.existing" end
      for _, object in pairs(MapState.ActiveObstacles) do if type(object) == "table" and object.Name == strategy.point then return nil, "hades2.gathering.unavailable.existing" end end
      local id
      for _, candidate in ipairs(GetInactiveIdsByType({ Name = strategy.point }) or {}) do
        if finite(candidate) and candidate > 0 and MapState.ActiveObstacles[candidate] == nil then id = candidate; break end
      end
      if id == nil then return nil, "hades2.gathering.unavailable.placement" end
      local pool = eligiblePool(family, room)
      if next(pool) == nil then return nil, "hades2.gathering.unavailable.pool" end
      local functions = { "OverwriteTableKeys" }
      if family == "flora" then functions[#functions + 1] = "GetRandomValueFromWeightedList"; functions[#functions + 1] = "ChangeDrawGroup"
      elseif family == "mining" or family == "shades" then functions[#functions + 1] = "GetRandomEligibleValueFromWeightedList" end
      if family == "shades" then for _, name in ipairs({ "RestoreMapStateObject", "CreateAnimation", "ExorcismGenerateMoveSequence", "ExorcismPointChosenPresentation", "SetAnimation" }) do functions[#functions + 1] = name end end
      if family == "fishing" then functions[#functions + 1] = "SetAnimation" end
      if family == "mining" then functions[#functions + 1] = "SetGeometry" end
      for _, name in ipairs(functions) do if type(_G[name]) ~= "function" then return nil, "hades2.gathering.unavailable.native" end end
      local keys = {}
      for index, option in pairs(pool) do
        local payload = {}
        for name, amount in pairs(option.AddResources or {}) do payload[#payload + 1] = name .. ":" .. tostring(amount) end
        table.sort(payload)
        keys[#keys + 1] = tostring(index) .. ":" .. tostring(option) .. ":" .. tostring(option.Weight)
          .. ":" .. tostring(option.Name) .. ":" .. tostring(option.ResourceName) .. ":" .. tostring(option.MaxHealth) .. ":" .. table.concat(payload, ",")
      end
      table.sort(keys)
      return { family = family, strategy = strategy, session = SessionState, run = CurrentRun, hero = hero, room = room, map = MapState, familiar = MapState.FamiliarUnit, familiarId = type(MapState.FamiliarUnit) == "table" and MapState.FamiliarUnit.ObjectId or nil, familiarLinked = HasFamiliarTool(familiarTool), roomName = room.Name, biome = room.RoomSetName, id = id, pool = pool, poolKey = table.concat(keys, "|"), toolAccess = toolAccess }
    end
    local function sameTarget(left, right)
      return left ~= nil and right ~= nil and left.session == right.session and left.run == right.run and left.hero == right.hero
        and left.room == right.room and left.map == right.map and left.familiar == right.familiar and left.familiarId == right.familiarId and left.familiarLinked == right.familiarLinked and left.roomName == right.roomName and left.biome == right.biome and left.id == right.id and left.poolKey == right.poolKey and left.toolAccess == right.toolAccess
    end
    local function observe()
      local targets, prior = {}, observation or {}
      local nextObservation = {}
      for family in pairs(strategies) do
        local ok, target, reason = pcall(inspect, family)
        if not ok then target, reason = nil, "hades2.gathering.unavailable.native" end
        if target then
          if sameTarget(prior[family], target) then target.token = prior[family].token
          else serial = serial + 1; target.token = M.traitInventoryGeneration .. ":gathering:" .. tostring(serial) end
          nextObservation[family] = target
          targets[family] = { available = true, scopeToken = target.token }
        else targets[family] = { available = false, reason = reason } end
      end
      observation = nextObservation
      return targets
    end
    local function prepare(params)
      local previous = observation and observation[params.family]
      local target, reason = inspect(params.family)
      if type(params.scopeToken) ~= "string" or previous == nil or params.scopeToken ~= previous.token or not sameTarget(previous, target) then error(reason or "hades2.gathering.unavailable.stale") end
      return target
    end
    local function ownerMatches(target)
      return SessionState == target.session and CurrentRun == target.run and CurrentRun.Hero == target.hero
        and CurrentRun.CurrentRoom == target.room and MapState == target.map
    end
    local function generate(record, target)
      local room, strategy, family = target.room, target.strategy, target.family
      if not sameTarget(target, inspect(family)) then record.status = "failed"; record.error = "hades2.gathering.unavailable.stale"; return nil, "failed" end
      -- Let native RNG choose from the validated native pool before changing any
      -- room field. A chooser failure has not activated an authored point.
      local choice
      if family == "flora" then
        local weights = {}; for index, option in pairs(target.pool) do weights[index] = option.Weight or 1 end
        local ok, selected = pcall(GetRandomValueFromWeightedList, weights)
        if not ok or target.pool[selected] == nil then record.status = "failed"; record.error = "hades2.gathering.unavailable.pool"; return nil, "failed" end
        choice = selected
      elseif strategy.chosen then
        local ok, selected = pcall(GetRandomEligibleValueFromWeightedList, target.pool, { RoomSetName = room.RoomSetName })
        local member = false; for _, option in pairs(target.pool) do if option == selected then member = true end end
        if not ok or not member then record.status = "failed"; record.error = "hades2.gathering.unavailable.pool"; return nil, "failed" end
        choice = selected
      end
      if not ownerMatches(target) then record.status = "failed"; record.error = "hades2.gathering.unavailable.stale"; return nil, "failed" end
      local originalValues, masked = {}, {}
      local function stage(key, value) if not masked[key] then originalValues[key] = { value = room[key] }; masked[key] = true end; room[key] = value end
      for name, entry in pairs(strategies) do
        if name == family then stage(entry.allowed, 1); if entry.flag then stage(entry.flag, true) end
        else if entry.flag then stage(entry.flag, false) else stage(entry.allowed, 0) end end
      end
      stage(strategy.cache, { target.id })
      if family == "flora" then stage("HarvestPointChoicesOptions", { choice })
      elseif strategy.chosen then stage(strategy.chosen, choice) end
      local originalActivate, entered = Activate, false
      local activateLease = function(args)
        if args.Id == target.id then
          if not ownerMatches(target) then error("hades2.gathering.unavailable.stale") end
          entered = true
        end
        return originalActivate(args)
      end
      Activate = activateLease
      local ok, failure = pcall(SetupHarvestPoints, room)
      if Activate == activateLease then Activate = originalActivate end
      -- Restore unrelated native fields even on failure, including absent fields.
      for key, saved in pairs(originalValues) do
        local selected = key == strategy.allowed or key == strategy.flag or key == strategy.cache or key == strategy.chosen or family == "flora" and key == "HarvestPointChoicesOptions"
        if not selected or not entered then room[key] = saved.value end
      end
      if not entered then
        record.status = "failed"; record.error = ok and "hades2.gathering.unavailable.placement" or tostring(failure)
        return nil, "failed"
      end
      generated[room] = generated[room] or {}; generated[room][family] = true
      if not ok then error(failure) end
      if not ownerMatches(target) then error("Gathering owner changed after native activation") end
      if MapState.FamiliarUnit ~= target.familiar or (type(MapState.FamiliarUnit) == "table" and MapState.FamiliarUnit.ObjectId or nil) ~= target.familiarId
          or target.familiarLinked and not finite(target.familiarId) or HasFamiliarTool(strategy.tool or strategy.familiarTool) ~= target.familiarLinked
          or MapState.HostilePolymorph or strategy.tool and (not not HasAccessToTool(strategy.tool)) ~= target.toolAccess
          or strategy.complex and not IsComplexHarvestAllowed()
          or family == "fishing" and ScreenAnchors.LavaVignetteId then error("Native gathering access changed after activation") end
      local object = MapState.ActiveObstacles[target.id]
      if type(object) ~= "table" or object.Name ~= strategy.point or object.OnUsedFunctionName ~= strategy.callback
          or target.toolAccess and (not room[strategy.usable] or not IsUseable({ Id = target.id })) then
        error("Native gathering point is not usable")
      end
      if family == "flora" or family == "shades" then if not resourcesUsable(object.AddResources) then error("Native gathering reward is unavailable") end
      elseif family == "mining" then if not finite(object.Health) or object.Health <= 0 or not ResourceData[object.ResourceName] then error("Native mining point is not collectible") end end
      return target.id, "completed"
    end
    local function snapshot()
      local result = {}
      for family, value in pairs(M.gatheringProbabilities) do result[family] = value end
      return result
    end

    -- Session-only observed authority. A new room, Hero, map, route or
    -- reservation invalidates the outstanding token before native mutation.
    local chaosObservation, chaosSerial = nil, 0
    local chaosGenerated = setmetatable({}, { __mode = "k" })
    local function inspectChaos()
      local owner = M.runtimeOwners.roomContext()
      if M.terminalActionUnknown or owner == nil or type(MapState) ~= "table"
          or type(MapState.ActiveObstacles) ~= "table" or type(CurrentRun) ~= "table"
          or type(CurrentRun.CurrentRoom) ~= "table" then
        return nil, "hades2.chaosGate.unavailable.scene"
      end
      local room = owner.room
      if MapState.HostilePolymorph or (type(ScreenState) == "table" and ScreenState.InTransition)
          or next(ActiveScreens or {}) ~= nil or room ~= CurrentRun.CurrentRoom
          or room.ExitsUnlocked ~= true or type(CheckRoomExitsReady) ~= "function"
          or not CheckRoomExitsReady(room) then
        return nil, "hades2.chaosGate.unavailable.scene"
      end
      if not functionsPresent(nativeFunctions.chaos) or not functionsPresent(nativeFunctions.chaosAction)
          or not functionsPresent({ "IsGameStateEligible", "HasHeroTraitValue" })
          or type(ObstacleData) ~= "table" or type(ObstacleData.SecretDoor) ~= "table"
          or type(RoomData) ~= "table" or type(RoomData.BaseRoom) ~= "table"
          or type(MapState.OfferedExitDoors) ~= "table"
          or type(room.ExitDoorRooms) ~= "table" then
        return nil, "hades2.chaosGate.unavailable.native"
      end
      if chaosGenerated[room] or room.ForceSecretDoor or room.SecretDoorHealthCost ~= nil then
        return nil, "hades2.chaosGate.unavailable.existing"
      end
      -- Query the native secret-door type directly. Scanning every active
      -- obstacle on every status would scale with the entire chamber map.
      local existingGateIds = GetIdsByType({ Name = "SecretDoor" })
      if type(existingGateIds) == "table" and next(existingGateIds) ~= nil then
        return nil, "hades2.chaosGate.unavailable.existing"
      end
      for _, door in pairs(MapState.OfferedExitDoors or {}) do
        if type(door) == "table" and (door.Name == "SecretDoor"
            or type(door.Room) == "table" and door.Room.RoomSetName == "Chaos") then
          return nil, "hades2.chaosGate.unavailable.existing"
        end
      end
      local forced = HasHeroTraitValue("ForceSecretDoor")
      if not chaosDestinationAvailable(CurrentRun, room) then return nil, "hades2.chaosGate.unavailable.route" end
      local availablePoints = GetIdsByType({ Name = "SecretPoint" })
      if type(availablePoints) ~= "table" then return nil, "hades2.chaosGate.unavailable.placement" end
      local point
      for _, id in ipairs(availablePoints) do
        local occupant = MapState.ActiveObstacles[id]
        local unclaimedMarker = occupant == nil or (
          occupant.Name == "SecretPoint"
          and occupant.OnUsedFunctionName == nil
          and not occupant.BlockedByRequirements
          and not occupant.InUse
        )
        if finite(id) and id > 0 and unclaimedMarker
            and MapState.OfferedExitDoors[id] == nil
            and (type(MapState.RoomRequiredObjects) ~= "table"
              or MapState.RoomRequiredObjects[id] == nil)
            and (type(SessionMapState) ~= "table"
              or type(SessionMapState.SpawnPointsUsed) ~= "table"
              or SessionMapState.SpawnPointsUsed[id] == nil) then
          point = id
          break
        end
      end
      if point == nil then return nil, "hades2.chaosGate.unavailable.placement" end
      return {
        session = SessionState, run = CurrentRun, hero = owner.hero,
        room = room, map = MapState, roomName = room.Name,
        biome = room.RoomSetName, point = point,
        forceNextRoom = ForceNextRoom, forced = forced,
        runDepth = CurrentRun.RunDepthCache, roomHistory = CurrentRun.RoomHistory,
        roomHistorySize = type(CurrentRun.RoomHistory) == "table" and #CurrentRun.RoomHistory or 0,
      }
    end
    local function sameChaosTarget(left, right)
      if left == nil or right == nil then return false end
      for _, key in ipairs({
        "session", "run", "hero", "room", "map", "roomName", "biome", "point",
        "forceNextRoom", "forced", "runDepth", "roomHistory", "roomHistorySize",
      }) do
        if left[key] ~= right[key] then return false end
      end
      return true
    end
    local function observeChaos()
      local ok, target, reason = pcall(inspectChaos)
      if not ok then target, reason = nil, "hades2.chaosGate.unavailable.native" end
      if target == nil then chaosObservation = nil; return { available = false, reason = reason } end
      if sameChaosTarget(chaosObservation, target) then target.token = chaosObservation.token
      else chaosSerial = chaosSerial + 1; target.token = M.traitInventoryGeneration .. ":chaos:" .. tostring(chaosSerial) end
      chaosObservation = target
      return { available = true, scopeToken = target.token }
    end
    local function prepareCurrentChaosGate(params)
      local previous = chaosObservation
      local target, reason = inspectChaos()
      if type(params.scopeToken) ~= "string" or previous == nil or
          params.scopeToken ~= previous.token or not sameChaosTarget(previous, target) then
        error(reason or "hades2.chaosGate.unavailable.stale")
      end
      return target
    end
    local function generateChaos(record, target)
      local current, reason = inspectChaos()
      if not sameChaosTarget(target, current) then
        record.status = "failed"; record.error = reason or "hades2.chaosGate.unavailable.stale"
        return nil, "failed"
      end
      -- The game source combines gate generation with unrelated facilities.
      -- Isolate the one native branch during this invocation and restore
      -- everything, including on an exception. No future-room chance changes.
      local room, map, id = target.room, target.map, target.point
      local oldChance, oldAnomaly = room.SecretChanceSuccess, room.AnomalyDoorChanceSuccess
      local originalIds, originalHarvest = GetIdsByType, SetupHarvestPoints
      local originalEligibility = IsSecretDoorEligible
      local seen = {}
      for doorId in pairs(map.OfferedExitDoors or {}) do seen[doorId] = true end
      local function onlySecretPoint(args)
        if type(args) == "table" and args.Name == "ChallengeSwitchBase" then return {} end
        if type(args) == "table" and args.Name == "SecretPoint" then return { id } end
        return originalIds(args)
      end
      local function explicitEligibility(run, checkingRoom)
        if run == target.run and checkingRoom == room then return true end
        return originalEligibility(run, checkingRoom)
      end
      room.SecretChanceSuccess = true
      room.AnomalyDoorChanceSuccess = false
      local suppressedHarvest = function() end
      GetIdsByType, SetupHarvestPoints = onlySecretPoint, suppressedHarvest
      IsSecretDoorEligible = explicitEligibility
      local ok, failure = pcall(HandleSecretSpawns, CurrentRun)
      if GetIdsByType == onlySecretPoint then GetIdsByType = originalIds end
      if SetupHarvestPoints == suppressedHarvest then SetupHarvestPoints = originalHarvest end
      if IsSecretDoorEligible == explicitEligibility then IsSecretDoorEligible = originalEligibility end
      room.SecretChanceSuccess, room.AnomalyDoorChanceSuccess = oldChance, oldAnomaly
      if not ok then error(failure) end
      if SessionState ~= target.session or CurrentRun ~= target.run
          or CurrentRun.Hero ~= target.hero or CurrentRun.CurrentRoom ~= room
          or MapState ~= map then error("Native Chaos source room changed") end
      local created, count
      count = 0
      for doorId, door in pairs(map.OfferedExitDoors or {}) do
        if not seen[doorId] and type(door) == "table"
            and type(door.Room) == "table" and door.Room.RoomSetName == "Chaos" then
          count = count + 1
          created = door
        end
      end
      if count ~= 1 or not room.ForceSecretDoor or type(created) ~= "table"
          or not finite(created.ObjectId) or not finite(created.HealthCost)
          or created.HealthCost < 0 or room.SecretDoorHealthCost ~= created.HealthCost
          or room.ExitDoorRooms[created.ObjectId] ~= created.Room.Name
          or not created.Room.UsePreviousRoomSet or not created.Room.PauseBiomeState
          or type(map.ActiveObstacles[created.ObjectId]) ~= "table"
          or created.OnUsedFunctionName ~= "AttemptUseDoor" then
        error("Native Chaos gate was not registered as an interactable exit")
      end
      -- HandleSecretSpawns normally runs before DoUnlockRoomExits. A gate
      -- generated after the room was cleared never gets that later pass, so
      -- the native door unlock stage must be applied to this door alone.
      -- Do not call DoUnlockRoomExits: it regenerates unrelated exit rewards.
      if created.SkipUnlock then error("Native Chaos gate is marked SkipUnlock") end
      CreateDoorRewardPreview(created)
      created.ReadyToUse = true
      thread(ExitDoorUnlockedPresentation, created)
      if not created.ReadyToUse or not CheckRoomExitsReady(room) then
        error("Native Chaos gate is not ready to enter")
      end
      chaosGenerated[room] = true
      chaosObservation = nil
      return created.ObjectId, "completed"
    end

    -- Native in-room facilities use the same authored ChallengeSwitchBase pool.
    -- Keep this strategy beside the Chaos room-generation owner because native
    -- HandleSecretSpawns owns the *entire* shared placement and activation flow.
    local facilityDefinitions = {
      { id = "well", labelKey = "hades2.facility.well",
        field = "WellShop", force = "ForceWellShop", chance = "WellShopChanceSuccess",
        use = "UseWellShop", requiresStore = true },
      { id = "shrine", labelKey = "hades2.facility.shrine",
        field = "SurfaceShop", force = "ForceSurfaceShop", chance = "SurfaceShopChanceSuccess",
        use = "ShowSurfaceShopScreen", requiresStore = true },
      { id = "purging", labelKey = "hades2.facility.purging",
        field = "SellTraitShop", force = "ForceSellShop", chance = "SellShopChanceSuccess",
        use = "OpenSellTraitMenu", requiresSell = true },
      { id = "trove", labelKey = "hades2.facility.trove", field = "ChallengeSwitch",
        chance = "ChallengeChanceSuccess",
        requirements = "TimeChallengeSwitchRequirements", defaultRequirements = "TimeChallengeSwitchRequirements",
        challenge = "TimeChallengeOptions" },
      { id = "sigil", labelKey = "hades2.facility.sigil", field = "ChallengeSwitch",
        chance = "ChallengeChanceSuccess",
        requirements = "PerfectClearSwitchRequirements", defaultRequirements = "PerfectClearSwitchRequirements",
        challenge = "PerfectClearOptions" },
      { id = "monument", labelKey = "hades2.facility.monument", field = "ChallengeSwitch",
        chance = "ChallengeChanceSuccess",
        requirements = "EliteSwitchRequirements", defaultRequirements = "EliteSwitchRequirements",
        challenge = "EliteChallengeOptions" },
      { id = "gift", labelKey = "hades2.facility.gift", field = "MetaRewardStand",
        force = "ForceMetaRewardStand", chance = "MetaRewardStandSuccess",
        requirements = "MetaRewardStandRequirements", defaultRequirements = "MetaRewardStandRequirements",
        use = "UseMetaRewardStand", requiresMeta = true },
    }
    local facilityById = {}
    for _, entry in ipairs(facilityDefinitions) do facilityById[entry.id] = entry end
    local facilityObservations, facilitySerial = {}, 0
    local facilityGenerated = setmetatable({}, { __mode = "k" })
    local facilityNativeFunctions = {
      "GetIdsByType", "HandleSecretSpawns", "IsGameStateEligible", "SetupObstacle",
      "UseableOn", "IsUseable", "RemoveRandomValue", "DeepCopyTable", "RandomSynchronize",
      "IsWellShopEligible", "IsSurfaceShopEligible", "IsSellTraitShopEligible",
      "IsTimeChallengeForced", "IsPerfectClearChallengeForced",
      "IsEliteChallengeForced", "IsMetaRewardStandEligible",
      "GenerateSellTraitShop", "SetupHarvestPoints", "SetAnimation",
      "CheckRoomExitsReady", "RefreshUseButton", "PlaySound", "CreateAnimation",
    }
    local challengeFunctions = {
      "GetRandomValue", "IsTimeChallengeForced", "IsPerfectClearChallengeForced",
      "IsEliteChallengeForced", "UseHeroTraitsWithValue", "GenerateEncounter", "IsHorizontallyFlipped",
      "Attach", "CreateTextBox", "ModifyTextBox", "GetRunDepth",
      "GetTotalHeroTraitValue", "round", "RandomInt", "SetThingProperty", "SpawnObstacle",
    }
    local metaRewardFunctions = {
      "GetRandomEligibleValueFromWeightedList", "SpawnObstacle",
      "SetScale", "Attach", "SetThingProperty", "StopAnimation", "IsAlive",
      "thread", "CallFunctionName",
    }
    local function filterFacilityRequirements(requirements, stripTalentLegal)
      if type(requirements) ~= "table" then return nil end
      local function containsValue(list, targetValue)
        for _, item in ipairs(list) do
          if item == targetValue then return true end
        end
        return false
      end
      local function isPacingClause(clause)
        if type(clause) ~= "table" then return false end
        if clause.FunctionName == "RequiredMinRoomsSinceEvent" or clause.SumPrevRooms ~= nil then
          return true
        end
        if type(clause.Path) == "table" then
          local tail = clause.Path[#clause.Path]
          if tail == "BiomeDepthCache" or tail == "LastMetaRewardStandDepth" or tail == "ActiveBounty" then
            return true
          end
        end
        if type(clause.PathFalse) == "table" then
          local tail = clause.PathFalse[#clause.PathFalse]
          if tail == "ActiveBounty" or tail == "LastMetaRewardStandDepth" then
            return true
          end
        end
        return false
      end
      local filtered = {}
      for key, value in pairs(requirements) do
        if type(key) == "number" and type(value) == "table" then
          if not isPacingClause(value) then
            if type(value.HasNone) == "table" and containsValue(value.HasNone, "ActiveBounty") then
              local kept = {}
              for _, item in ipairs(value.HasNone) do
                if item ~= "ActiveBounty" then kept[#kept + 1] = item end
              end
              if #kept > 0 then
                local copied = {}
                for k, v in pairs(value) do copied[k] = v end
                copied.HasNone = kept
                filtered[#filtered + 1] = copied
              end
            else
              filtered[#filtered + 1] = value
            end
          end
        elseif key == "NamedRequirements" and stripTalentLegal and type(value) == "table" then
          local kept = {}
          for _, item in ipairs(value) do
            if item ~= "TalentLegal" then kept[#kept + 1] = item end
          end
          if #kept > 0 then filtered.NamedRequirements = kept end
        else
          filtered[key] = value
        end
      end
      return filtered
    end
    local function inspectFacility(kind, getSharedBaseIds)
      local definition = facilityById[kind]
      local owner = M.runtimeOwners.roomContext()
      if definition == nil or M.terminalActionUnknown or owner == nil
          or type(CurrentRun) ~= "table" or type(MapState) ~= "table"
          or type(MapState.ActiveObstacles) ~= "table" or type(CurrentRun.CurrentRoom) ~= "table" then
        return nil, "hades2.facility.unavailable.scene"
      end
      local room = owner.room
      if (type(ScreenState) == "table" and ScreenState.InTransition)
          or next(ActiveScreens or {}) ~= nil or MapState.HostilePolymorph
          or type(room.Encounter) == "table" and room.Encounter.InProgress
            and not room.Encounter.ExitsDontRequireCompleted
          or type(room.ChallengeEncounter) == "table" and room.ChallengeEncounter.InProgress
          or CurrentRun.IsDreamRun or room ~= CurrentRun.CurrentRoom
          or room.ExitsUnlocked ~= true or type(CheckRoomExitsReady) ~= "function"
          or not CheckRoomExitsReady(room) then
        return nil, "hades2.facility.unavailable.scene"
      end
      if not functionsPresent(facilityNativeFunctions)
          or definition.requiresStore and not functionsPresent({ "RunShopGeneration", "FillInShopOptions" })
          or definition.requiresSell and not functionsPresent({ "IsGodTrait", "GenerateSellTraitValues" })
          or definition.challenge and not functionsPresent(challengeFunctions)
          or definition.challenge and (type(EncounterSets) ~= "table" or type(EncounterData) ~= "table")
          or definition.requiresMeta and not functionsPresent(metaRewardFunctions)
          or type(ObstacleData) ~= "table" or type(ObstacleData[definition.field]) ~= "table"
          or type(RoomData) ~= "table" or type(RoomData.BaseRoom) ~= "table" then
        return nil, "hades2.facility.unavailable.native"
      end
      local useFunction = definition.challenge and "UseChallengeSwitch" or definition.use
      if type(useFunction) ~= "string" or type(_G[useFunction]) ~= "function"
          or type(_G.AttemptUseChallengeSwitch) ~= "function" then
        return nil, "hades2.facility.unavailable.native"
      end
      local authored = RoomData[room.Name] or room
      if definition.requiresStore and (room.Store ~= nil or room.StoreDataName ~= nil
          or room.ChosenRewardType == "Shop") then return nil, "hades2.facility.unavailable.existing" end
      if type(room[definition.field]) == "table"
          or definition.force ~= nil and room[definition.force] then
        return nil, "hades2.facility.unavailable.existing"
      end
      if definition.id == "shrine" and room.RoomSetName ~= "N" and room.RoomSetName ~= "O"
          and room.RoomSetName ~= "P" and room.RoomSetName ~= "Q" then
        return nil, "hades2.facility.unavailable.route"
      end
      if definition.requiresMeta then
        -- RoomLogic.lua's IsMetaRewardStandEligible references the game-owned
        -- global roomData set by OnAnyLoad. Require that source-room identity
        -- before relying on its native I/Q and world-upgrade requirements.
        if type(roomData) ~= "table" or roomData ~= RoomData[room.Name] then
          return nil, "hades2.facility.unavailable.scene"
        end
        if room.RoomSetName ~= "I" and room.RoomSetName ~= "Q" then
          return nil, "hades2.facility.unavailable.route"
        end
        local cost = ObstacleData.MetaRewardStand.RequiredShrinePoints
        if not finite(cost) or cost < 0 or type(GameState) ~= "table"
            or not finite(GameState.SpentShrinePointsCache)
            or GameState.SpentShrinePointsCache < cost then
          return nil, "hades2.facility.unavailable.fear"
        end
      end
      local baseUnlockRequirements = nil
      if definition.challenge then
        local rawBaseRequirements = authored.ChallengeSpawnRequirements
          or RoomData.BaseRoom.ChallengeSpawnRequirements
        baseUnlockRequirements = filterFacilityRequirements(rawBaseRequirements, false)
        if baseUnlockRequirements ~= nil and next(baseUnlockRequirements) ~= nil
            and not IsGameStateEligible(room, baseUnlockRequirements) then
          return nil, "hades2.facility.unavailable.progression"
        end
      end
      local unlockRequirements
      if definition.challenge or definition.requiresMeta then
        local rawRequirements = authored[definition.requirements] or room[definition.requirements]
          or definition.defaultRequirements and RoomData.BaseRoom[definition.defaultRequirements]
        unlockRequirements = filterFacilityRequirements(rawRequirements, definition.id == "monument")
        if unlockRequirements ~= nil and next(unlockRequirements) ~= nil
            and not IsGameStateEligible(room, unlockRequirements) then
          return nil, "hades2.facility.unavailable.progression"
        end
      end
      if definition.requiresStore then
        local stock = type(StoreData) == "table"
          and type(StoreData[definition.id == "well" and "RoomShop" or "SurfaceShop"]) == "table"
        if not stock then return nil, "hades2.facility.unavailable.stock" end
      elseif definition.requiresMeta then
        local weighted = type(MetaRewardStandData) == "table"
          and MetaRewardStandData.WeightedOptions or nil
        if type(weighted) ~= "table" or next(weighted) == nil
            or type(ResourceData) ~= "table" then
          return nil, "hades2.facility.unavailable.stock"
        end
        local eligible = false
        for _, reward in pairs(weighted) do
          if type(reward) ~= "table" then return nil, "hades2.facility.unavailable.stock" end
          if reward.GameStateRequirements == nil
              or IsGameStateEligible(reward, reward.GameStateRequirements) then
            local resource = ResourceData[reward.Name]
            if type(resource) ~= "table" or type(resource.MetaRewardStandPickupSound) ~= "string"
                or type(reward.Animation) ~= "string"
                or not finite(reward.Amount) or reward.Amount <= 0
                or not finite(reward.Weight) or reward.Weight <= 0 then
              return nil, "hades2.facility.unavailable.stock"
            end
            eligible = true
          end
        end
        if not eligible then return nil, "hades2.facility.unavailable.stock" end
      elseif definition.requiresSell then
        local traitEligible = false
        for _, trait in ipairs(owner.hero.Traits or {}) do
          if type(trait) == "table" and trait.Rarity and type(trait.Name) == "string"
              and IsGodTrait(trait.Name, { ForShop = true }) then
            traitEligible = true
            break
          end
        end
        if not traitEligible then return nil, "hades2.facility.unavailable.stock" end
      end
      local variants
      if definition.challenge then
        variants = {}
        for _, name in ipairs(EncounterSets[definition.challenge] or {}) do
          local obstacle = ObstacleData[name]
          if type(obstacle) == "table" and type(obstacle.EncounterOptionsName) == "string"
              and (obstacle.Requirements == nil
                or IsGameStateEligible(obstacle, obstacle.Requirements)) then
            local encounters = room[obstacle.EncounterOptionsName]
            if type(encounters) == "table" and next(encounters) ~= nil then
              local valid = true
              for _, encounterName in ipairs(encounters) do
                if type(EncounterData[encounterName]) ~= "table" then valid = false; break end
              end
              if valid then variants[#variants + 1] = name end
            end
          end
        end
        if #variants == 0 then return nil, "hades2.facility.unavailable.encounter" end
      end
      -- Status observations share one native base-point lookup; mutation
      -- preflight always calls this inspector again with fresh native data.
      local points
      if getSharedBaseIds then points = getSharedBaseIds()
      else points = GetIdsByType({ Name = "ChallengeSwitchBase" }) end
      if type(points) ~= "table" then return nil, "hades2.facility.unavailable.placement" end
      local occupied = {}
      for _, field in ipairs({
        "WellShop", "SurfaceShop", "SellTraitShop", "ChallengeSwitch", "MetaRewardStand",
      }) do
        if type(room[field]) == "table" and finite(room[field].ObjectId) then
          occupied[room[field].ObjectId] = true
        end
      end
      local point
      local forcedId = definition.id == "well" and authored.WellShopChallengeBaseId or nil
      for _, id in ipairs(points) do
        local resident = MapState.ActiveObstacles[id]
        if finite(id) and id > 0 and (forcedId == nil or forcedId == id)
            and not occupied[id]
            and (resident == nil or
              (resident.Name == "ChallengeSwitchBase" or resident.Template == "ChallengeSwitchBase") and
              resident.OnUsedFunctionName == nil)
            and (type(MapState.RoomRequiredObjects) ~= "table"
              or MapState.RoomRequiredObjects[id] == nil)
            and (type(SessionMapState) ~= "table" or type(SessionMapState.SpawnPointsUsed) ~= "table"
              or SessionMapState.SpawnPointsUsed[id] == nil) then
          point = id
          break
        end
      end
      if point == nil then return nil, "hades2.facility.unavailable.placement" end
      if facilityGenerated[room] and facilityGenerated[room][kind] then
        return nil, "hades2.facility.unavailable.existing"
      end
      return {
        definition = definition, id = kind, session = SessionState,
        run = CurrentRun, hero = owner.hero, room = room, map = MapState,
        name = room.Name, biome = room.RoomSetName,
        point = point, authored = authored,
        baseUnlockRequirements = baseUnlockRequirements,
        unlockRequirements = unlockRequirements,
        forceNextRoom = ForceNextRoom, depth = CurrentRun.RunDepthCache,
        store = room.Store,
        challengeVariants = variants, challengeKey = variants and table.concat(variants, "|") or nil,
      }
    end
    local function sameFacility(left, right)
      if left == nil or right == nil then return false end
      for _, key in ipairs({
        "id", "session", "run", "hero", "room", "map", "name",
        "biome", "point", "authored",
        "forceNextRoom", "depth", "store", "challengeKey",
      }) do
        if left[key] ~= right[key] then return false end
      end
      return true
    end
    local facilityReasonPriority = {
      ["hades2.facility.unavailable.scene"] = 1,
      ["hades2.facility.unavailable.placement"] = 2,
      ["hades2.facility.unavailable.existing"] = 3,
      ["hades2.facility.unavailable.progression"] = 4,
      ["hades2.facility.unavailable.stock"] = 5,
      ["hades2.facility.unavailable.encounter"] = 6,
      ["hades2.facility.unavailable.fear"] = 7,
      ["hades2.facility.unavailable.route"] = 8,
      ["hades2.facility.unavailable.native"] = 9,
    }
    local function observeFacilities()
      local options, nextObservations = {}, {}
      local choices = {}
      local summaryReason, summaryPriority = nil, 999
      local pointIds, queried = nil, false
      local function sharedPoints()
        if not queried then
          queried = true
          pointIds = GetIdsByType({ Name = "ChallengeSwitchBase" })
        end
        return pointIds
      end
      for _, entry in ipairs(facilityDefinitions) do
        local ok, target, reason = pcall(inspectFacility, entry.id, sharedPoints)
        if not ok then target, reason = nil, "hades2.facility.unavailable.native" end
        if target ~= nil then
          local old = facilityObservations[entry.id]
          if sameFacility(old, target) then target.token = old.token
          else
            facilitySerial = facilitySerial + 1
            target.token = M.traitInventoryGeneration .. ":facility:" .. tostring(facilitySerial)
          end
          local row = {
            id = entry.id, labelKey = entry.labelKey, scopeToken = target.token,
          }
          options[#options + 1] = row
          choices[#choices + 1] = row
          nextObservations[entry.id] = target
        elseif type(reason) == "string" then
          if reason ~= "hades2.facility.unavailable.scene" then
            choices[#choices + 1] = { id = entry.id, labelKey = entry.labelKey, reason = reason }
          end
          local priority = facilityReasonPriority[reason] or 99
          if priority < summaryPriority then
            summaryPriority = priority
            summaryReason = reason
          end
        end
      end
      facilityObservations = nextObservations
      return setmetatable(options, arrayMeta), #options == 0 and summaryReason or nil, setmetatable(choices, arrayMeta)
    end
    local function prepareFacility(params)
      local prior = facilityObservations[params.facility]
      local target, reason = inspectFacility(params.facility)
      if type(params.scopeToken) ~= "string" or prior == nil
          or params.scopeToken ~= prior.token or not sameFacility(prior, target) then
        error(reason or "hades2.facility.unavailable.stale")
      end
      return target
    end
    local function generateFacility(record, target)
      local current, reason = inspectFacility(target.id)
      if not sameFacility(target, current) then
        record.status = "failed"
        record.error = reason or "hades2.facility.unavailable.stale"
        return nil, "failed"
      end
      local room, definition, id = target.room, target.definition, target.point
      local savedChance, savedAnomaly = room[definition.chance], room.AnomalyDoorChanceSuccess
      local savedOtherChallengeChance = room.ChallengeChanceSuccess
      local originalMetaEligible = IsMetaRewardStandEligible
      local originalIds, originalHarvest = GetIdsByType, SetupHarvestPoints
      local originalWell, originalSurface, originalSell = IsWellShopEligible, IsSurfaceShopEligible, IsSellTraitShopEligible
      local originalTime, originalPerfect, originalElite =
        IsTimeChallengeForced, IsPerfectClearChallengeForced, IsEliteChallengeForced
      local originalUseHeroTraits = UseHeroTraitsWithValue
      local explicitChallengeForce = {
        TimeChallengeOptions = "ForceChallengeSwitch",
        PerfectClearOptions = "ForcePerfectClearSwitch",
        EliteChallengeOptions = "ForceEliteSwitch",
      }
      local challengePools = { "TimeChallengeOptions", "PerfectClearOptions", "EliteChallengeOptions" }
      local previousPools = {}
      local function pointLease(args)
        if type(args) == "table" and args.Name == "ChallengeSwitchBase" then return { id } end
        if type(args) == "table" and args.Name == "SecretPoint" then return {} end
        return originalIds(args)
      end
      local function nativeEligible(kind)
        return function(run, checkingRoom)
          return kind == target.id and run == target.run and checkingRoom == room
        end
      end
      -- Sell-trait eligibility accepts only the room.
      local function sellEligible(checkingRoom)
        return target.id == "purging" and checkingRoom == room
      end
      local suppressHarvest = function() end
      -- Only the selected challenge family receives an invocation-scoped force
      -- result. Preserve all unrelated Hero force effects and their native rules.
      if definition.challenge then room[definition.chance] = false
      else room[definition.chance] = true end
      room.AnomalyDoorChanceSuccess = false
      -- HandleSecretSpawns owns the *whole* shared pedestal pool. A one-shot
      -- must never create an unrelated Gift of Night or fall through to a
      -- different challenge when its requested family is not produced.
      if not definition.requiresMeta then
        IsMetaRewardStandEligible = function() return false end
      end
      if not definition.challenge then
        room.ChallengeChanceSuccess = false
        IsTimeChallengeForced = function() return false end
        IsPerfectClearChallengeForced = function() return false end
        IsEliteChallengeForced = function() return false end
      end
      if definition.challenge then
        for _, pool in ipairs(challengePools) do
          previousPools[pool] = EncounterSets[pool]
          EncounterSets[pool] = pool == definition.challenge and target.challengeVariants or {}
        end
        IsTimeChallengeForced = function(checkingRoom)
          return checkingRoom == room and definition.challenge == "TimeChallengeOptions"
        end
        IsPerfectClearChallengeForced = function(checkingRoom)
          return checkingRoom == room and definition.challenge == "PerfectClearOptions"
        end
        IsEliteChallengeForced = function(checkingRoom)
          return checkingRoom == room and definition.challenge == "EliteChallengeOptions"
        end
        -- The forced result above is synthetic and room-local. Native
        -- HandleSecretSpawns consumes the corresponding Hero future-room
        -- force effect unconditionally when the check succeeds. An explicit
        -- one-shot must leave that separate, uncommitted force effect intact.
        -- Intercept only this specific consumption during the native call.
        local explicitForce = explicitChallengeForce[definition.challenge]
        local skipped = false
        UseHeroTraitsWithValue = function(name, ...)
          if name == explicitForce and not skipped then
            skipped = true
            return
          end
          return originalUseHeroTraits(name, ...)
        end
      end
      local savedReqs = {}
      local function stageReq(owner, key, value)
        if type(owner) ~= "table" or type(key) ~= "string" then return end
        local raw = rawget(owner, key)
        savedReqs[#savedReqs + 1] = { owner = owner, key = key, existed = raw ~= nil, value = raw }
        owner[key] = value
      end
      if definition.challenge then
        stageReq(target.authored, "ChallengeSpawnRequirements", target.baseUnlockRequirements or {})
        stageReq(target.authored, definition.requirements, target.unlockRequirements or {})
        if room ~= target.authored then
          stageReq(room, "ChallengeSpawnRequirements", target.baseUnlockRequirements or {})
          stageReq(room, definition.requirements, target.unlockRequirements or {})
        end
      elseif definition.requiresMeta then
        if type(roomData) == "table" then
          stageReq(roomData, "MetaRewardStandRequirements", target.unlockRequirements or {})
        end
        if room ~= roomData then
          stageReq(room, "MetaRewardStandRequirements", target.unlockRequirements or {})
        end
      end
      GetIdsByType, SetupHarvestPoints = pointLease, suppressHarvest
      IsWellShopEligible = nativeEligible("well")
      IsSurfaceShopEligible = nativeEligible("shrine")
      IsSellTraitShopEligible = sellEligible
      local ok, failure = pcall(function()
        if definition.requiresStore then RunShopGeneration(room) end
        HandleSecretSpawns(CurrentRun)
      end)
      -- Every temporary override is invocation-local, even when the game
      -- throws. Preserve any other resident's newer replacement if present.
      for index = #savedReqs, 1, -1 do
        local entry = savedReqs[index]
        if entry.existed then entry.owner[entry.key] = entry.value
        else entry.owner[entry.key] = nil end
      end
      if GetIdsByType == pointLease then GetIdsByType = originalIds end
      if SetupHarvestPoints == suppressHarvest then SetupHarvestPoints = originalHarvest end
      IsWellShopEligible, IsSurfaceShopEligible, IsSellTraitShopEligible =
        originalWell, originalSurface, originalSell
      IsTimeChallengeForced, IsPerfectClearChallengeForced, IsEliteChallengeForced =
        originalTime, originalPerfect, originalElite
      IsMetaRewardStandEligible = originalMetaEligible
      if definition.challenge then
        UseHeroTraitsWithValue = originalUseHeroTraits
        for _, pool in ipairs(challengePools) do EncounterSets[pool] = previousPools[pool] end
      end
      room[definition.chance], room.AnomalyDoorChanceSuccess = savedChance, savedAnomaly
      room.ChallengeChanceSuccess = savedOtherChallengeChance
      if not ok then error(failure) end
      if SessionState ~= target.session or CurrentRun ~= target.run
          or CurrentRun.Hero ~= target.hero or CurrentRun.CurrentRoom ~= room
          or MapState ~= target.map then error("Native facility source owner changed") end
      local object = room[definition.field]
      if type(object) ~= "table" or object.ObjectId ~= id
          or MapState.ActiveObstacles[id] ~= object
          or object.OnUsedFunctionName ~= "AttemptUseChallengeSwitch"
          or not IsUseable({ Id = id }) then
        error("Native facility was not registered as interactable")
      end
      if definition.requiresMeta then
        if type(object.ResourceData) ~= "table" or type(object.ResourceData.Name) ~= "string"
            or not finite(object.RewardAmount) or object.RewardAmount <= 0
            or not finite(object.DisplayItemId) or not IsAlive({ Id = object.DisplayItemId }) then
          error("Native Gift of Night resource and display were not registered")
        end
        if type(GameState) ~= "table" or not finite(GameState.SpentShrinePointsCache)
            or GameState.SpentShrinePointsCache < object.RequiredShrinePoints then
          error("Native Gift of Night is not claimable at current Fear")
        end
      end
      if definition.challenge then
        local encounter = room.ChallengeEncounter
        local fromFamily = false
        for _, variant in ipairs(target.challengeVariants) do
          if object.EncounterOptionsName == ObstacleData[variant].EncounterOptionsName
              and object.RewardType == ObstacleData[variant].RewardType then
            fromFamily = true
            break
          end
        end
        if not fromFamily or object.ChallengeSwitchUseFunctionName ~= "UseChallengeSwitch"
            or type(encounter) ~= "table" or encounter.Switch ~= object
            or encounter.SpawnNearId ~= id
            or CurrentRun.LastChallengeDepth ~= target.depth then
          error("Native challenge encounter is not linked to its switch")
        end
      elseif object.ChallengeSwitchUseFunctionName ~= definition.use then
        error("Native shop interaction is unavailable")
      end
      if definition.requiresStore then
        if type(room.Store) ~= "table" or type(room.Store.StoreOptions) ~= "table"
            or next(room.Store.StoreOptions) == nil then
          error("Native facility has no usable shop stock")
        end
      elseif definition.requiresSell and (type(room.SellOptions) ~= "table" or next(room.SellOptions) == nil) then
        error("Native Purging Pool has no generated sell options")
      end
      -- HandleSecretSpawns normally precedes DoUnlockRoomExits. Generating a
      -- facility after room clear skips that game's unlock pass. Reproduce
      -- only its native *object-local* unlock stage (RoomLogic.lua:4040-4090):
      -- never call DoUnlockRoomExits, which would reroll unrelated room exits.
      if not CheckRoomExitsReady(room) or not room.ExitsUnlocked then
        error("Native room became unavailable for facility interaction")
      end
      -- DoUnlockRoomExits normally schedules this for every live obstacle
      -- before making its individual use button ready. Replay the new
      -- stand's authored callback only; never redo the whole exit unlock.
      if definition.requiresMeta and type(object.ExitsUnlockedFunctionName) == "string" then
        thread(CallFunctionName, object.ExitsUnlockedFunctionName,
               object, object.ExitsUnlockedFunctionArgs)
      end
      local animation, sound, availableText
      if definition.challenge then
        local starting = object.StartingValue or 0
        if object.RewardType == "Health" then
          if type(CalculateHealingMultiplier) ~= "function" then
            error("Native challenge healing multiplier unavailable")
          end
          starting = starting * CalculateHealingMultiplier()
        end
        if object.RewardType == "Money" and HasHeroTraitValue("BlockMoney") then
          starting = 0
        end
        object.StartingValue = round(starting)
        availableText = object.ChallengeAvailableUseText
        animation = object.UnlockedAnimationName
        sound = "/SFX/ChallengeChestUnlocked"
      elseif definition.id == "well" then
        availableText, animation, sound = object.AvailableUseText, "WellShopUnlocked", "/SFX/WellShopUnlocked"
      elseif definition.id == "shrine" then
        availableText, animation, sound = object.AvailableUseText, "SurfaceShopUnlocked", "/SFX/Menu Sounds/KeepsakeHermesFastClear2"
      elseif definition.id == "purging" then
        if object.BlockedByRequirements then
          error("Native Purging Pool is blocked by game requirements")
        end
        availableText, animation, sound = object.AvailableUseText, "SellTraitShopUnlocked", "/SFX/WellShopUnlocked"
      elseif definition.requiresMeta then
        availableText, animation, sound = object.AvailableUseText, "MetaRewardStandUnlocked", "/SFX/WellShopUnlocked"
        StopAnimation({ Name = "MetaRewardStandLockedFx", DestinationId = id })
      end
      if type(availableText) ~= "string" or type(animation) ~= "string" then
        error("Native facility unlock presentation data is unavailable")
      end
      object.ReadyToUse = true
      object.UseText = availableText
      RefreshUseButton(id, object)
      SetAnimation({ Name = animation, DestinationId = id })
      if definition.challenge and object.UnlockedFxAnimationName then
        CreateAnimation({ DestinationId = id, Name = object.UnlockedFxAnimationName })
      end
      PlaySound({ Name = sound, Id = id })
      if not IsUseable({ Id = id }) or not object.ReadyToUse then
        error("Native facility is not ready for interaction")
      end
      facilityGenerated[room] = facilityGenerated[room] or {}
      facilityGenerated[room][target.id] = true
      facilityObservations = {}
      return id, "completed"
    end

    return { release = release, install = install, enabled = enabled, setChaosProbability = setChaosProbability, setProbabilities = setProbabilities, snapshot = snapshot, observe = observe, prepare = prepare, generate = generate, observeChaos = observeChaos, prepareChaos = prepareCurrentChaosGate, generateChaos = generateChaos, observeFacilities = observeFacilities, prepareFacility = prepareFacility, generateFacility = generateFacility }
  end)()

  runtimeState.forceRerolls = (function()
    local callbackName = "MacGamingTrainerForceRerollChoice"
    local seleneCallbackName = "MacGamingTrainerForceRerollSelene"
    local surfaceShopCallbackName = "MacGamingTrainerForceRerollSurfaceShop"
    local nemesisTradeCallbackName = "MacGamingTrainerForceRerollNemesisTrade"
    local callback
    local seleneCallback
    local surfaceShopCallback
    local nemesisTradeCallback
    local storePanelDepth = 0
    local screenPatches = {}
    local nemesisTradeArgs = setmetatable({}, { __mode = "k" })
    local nemesisTradeScreens = setmetatable({}, { __mode = "k" })
    local forcedSources = setmetatable({}, { __mode = "k" })
    local forcedButtons = setmetatable({}, { __mode = "k" })
    local nativeDoorCapability
    local forcedDoorCapability = {
      Name = "MacGamingTrainerForceDoorRerollCapability",
      AllowDoorReroll = true,
    }
    local syntheticSpent = setmetatable({}, { __mode = "k" })
    local npcOwners = {}
    for id, definition in pairs(catalogs.nativeSpecialChoiceDefinitions) do
      npcOwners[definition.npc] = definition
      npcOwners["MacGamingTrainerSpecial_" .. id] = definition
    end

    local function candidateKey(option)
      return tostring(option.Type) .. ":" .. tostring(option.ItemName)
        .. ":" .. tostring(option.SecondaryItemName) .. ":" .. tostring(option.Rarity)
    end

    local function candidatesKey(options)
      if type(options) ~= "table" then return "" end
      local keys = {}
      for _, option in ipairs(options) do keys[#keys + 1] = candidateKey(option) end
      table.sort(keys)
      return table.concat(keys, "|")
    end

    local function owner(source)
      if type(source) ~= "table" then return nil end
      if source.Name == "NPC_Echo_01" and source.MenuTitle == "EchoChoiceMenu_LastRun"
          and source.OnPressedFunctionNameOverride == "SelectEchoBoon" then
        return "echoPrevious"
      end
      local definition = npcOwners[source.Name]
      if definition ~= nil then return definition.choices and "fixed" or "loot", definition end
      if source.Name == "WeaponUpgrade" or source.Name == "TrialUpgrade"
          or source.Name == "StackUpgrade" or source.Name == "HermesUpgrade" then
        return "loot"
      end
      if type(LootData) == "table" and type(LootData[source.Name]) == "table"
          and LootData[source.Name].GodLoot then
        return "loot"
      end
      return nil
    end

    local function currentScreen()
      local screen = type(ScreenAnchors) == "table" and ScreenAnchors.ChoiceScreen
      if type(screen) ~= "table" or screen.Name ~= "UpgradeChoice"
          or type(screen.Source) ~= "table" or screen.ChoiceMade
          or screen.TraitTrayOpened or screen.Closing or screen.KeepOpen == false then
        return nil
      end
      return screen
    end

    local function currentNamedScreen(name)
      local screen = type(ActiveScreens) == "table" and ActiveScreens[name] or nil
      if type(screen) ~= "table" or screen.Name ~= name
          or screen.Closing or screen.KeepOpen == false then
        return nil
      end
      return screen
    end

    local function screenDataPresent(name)
      return type(ScreenData) == "table" and type(ScreenData[name]) == "table"
    end

    local function storePanelPresent()
      return screenDataPresent("WellShop") or screenDataPresent("SellTraits")
        or type(UpdateStoreReroll) == "function"
    end

    local function storePanelSupported()
      return type(UpdateStoreReroll) == "function"
    end

    local function updateCurrentStorePanel(name)
      local screen = currentNamedScreen(name)
      if screen == nil then return end
      if name == "WellShop" then
        UpdateStoreReroll(screen)
      elseif name == "SellTraits" then
        local room = type(CurrentRun) == "table" and CurrentRun.CurrentRoom or nil
        local options = type(room) == "table" and room.SellOptions or nil
        UpdateStoreReroll(screen, options, "SellTraitScreenReroll")
      end
    end

    local function updateCurrentStorePanels()
      if not storePanelSupported() then return end
      updateCurrentStorePanel("WellShop")
      updateCurrentStorePanel("SellTraits")
    end

    local function doorPresent()
      return type(HasHeroTraitValue) == "function"
        or type(AssignRoomToExitDoor) == "function"
        or type(CheckSpecialDoorRequirement) == "function"
        or type(RefreshUseButton) == "function"
    end

    local function doorSupported()
      return type(HasHeroTraitValue) == "function"
        and type(AssignRoomToExitDoor) == "function"
        and type(CheckSpecialDoorRequirement) == "function"
        and type(RefreshUseButton) == "function"
        and type(thread) == "function"
    end

    local function doorOwnerKind(target)
      if type(target) ~= "table" then return nil end
      if target.RerollFunctionName == "AttemptRerollShipWheel" then return "shipWheel" end
      if target.RerollFunctionName == "AttemptRerollDoor"
          or target.RerollFunctionName == "AttemptRerollFieldsDoor" then
        return "exitDoor"
      end
      return nil
    end

    local function doorRequirementClear(target)
      if type(CheckSpecialDoorRequirement) ~= "function" then return false end
      local ok, requirement = pcall(CheckSpecialDoorRequirement, target)
      return ok and requirement == nil
    end

    local function doorHasReward(room)
      if type(room.CageRewards) == "table" then return #room.CageRewards > 0 end
      return not room.NoReward and room.ChosenRewardType ~= nil
    end

    local function forceDoorEligible(target)
      local kind = doorOwnerKind(target)
      if kind == nil then return false end
      if kind == "shipWheel" then
        return target.ReadyToUse ~= false
          and target.ChosenRewardType ~= nil
          and target.ChosenRewardType ~= "Shop"
      end

      local room = target.Room
      return type(room) == "table"
        and not room.NoReroll
        and doorHasReward(room)
        and room.ChosenRewardType ~= "Shop"
        and target.EncounterCost == nil
        and doorRequirementClear(target)
    end

    local function nativeDoorCapabilityEnabled()
      local query = nativeDoorCapability
      if type(query) ~= "function" then return false end
      local ok, value = pcall(query, "AllowDoorReroll")
      return ok and value ~= nil and value ~= false
    end

    local function nativeDoorEligible(target)
      local kind = doorOwnerKind(target)
      if kind == nil or not nativeDoorCapabilityEnabled() then return false end
      if kind == "shipWheel" then
        return target.ReadyToUse ~= false
          and target.ChosenRewardType ~= nil
          and target.ChosenRewardType ~= "Shop"
      end

      local room = target.Room
      return type(room) == "table"
        and (target.AllowReroll or target.EncounterCostStarted)
        and not room.NoReroll
        and doorHasReward(room)
        and room.ChosenRewardType ~= "Shop"
        and target.EncounterCost == nil
        and doorRequirementClear(target)
    end

    local function refreshDoorOwner(target)
      if type(RefreshUseButton) == "function" and finite(target and target.ObjectId) then
        -- Native RefreshUseButton hides/fades, waits even for duration zero,
        -- destroys the old anchor and then recreates the prompt. Reconciliation
        -- runs synchronously from dispatch/UpdateTimers and cannot yield.
        thread(RefreshUseButton, target.ObjectId, target)
      end
    end

    local function setDoorRerollCapability(target, enabled)
      if target.CanBeRerolled == enabled then return end
      target.CanBeRerolled = enabled
      refreshDoorOwner(target)
    end

    local function configureDoorOwner(target)
      if not M.desiredFeatures.forceEnableRerolls or not forceDoorEligible(target) then
        return false
      end
      setDoorRerollCapability(target, true)
      return true
    end

    local function currentDoorOwners()
      local result, seen = {}, {}
      local function add(values)
        for _, target in pairs(type(values) == "table" and values or {}) do
          if type(target) == "table" and not seen[target] and doorOwnerKind(target) ~= nil then
            seen[target] = true
            result[#result + 1] = target
          end
        end
      end
      add(type(MapState) == "table" and MapState.OfferedExitDoors or nil)
      add(type(MapState) == "table" and MapState.ShipWheels or nil)
      return result
    end

    local function configureCurrentDoorOwners()
      for _, target in ipairs(currentDoorOwners()) do
        configureDoorOwner(target)
      end
    end

    local function restoreCurrentDoorOwners()
      for _, target in ipairs(currentDoorOwners()) do
        -- Native owners may first publish a door while the synthetic trait
        -- query is mounted. Its current Boolean cannot identify authorization.
        setDoorRerollCapability(target, not not nativeDoorEligible(target))
      end
    end

    local function surfaceShopPresent()
      return screenDataPresent("SurfaceShop")
        or (type(StoreData) == "table" and type(StoreData.SurfaceShop) == "table")
    end

    local function rerollScreenData(name)
      local screenData = type(ScreenData) == "table" and ScreenData[name] or nil
      local root = type(screenData) == "table" and screenData.ComponentData or nil
      local actionBar = type(root) == "table" and root.ActionBar or nil
      local children = type(actionBar) == "table" and actionBar.Children or nil
      local upgrade = type(ScreenData) == "table" and ScreenData.UpgradeChoice or nil
      local template = type(upgrade) == "table" and upgrade.ComponentData or nil
      local templateActionBar = type(template) == "table" and template.ActionBar or nil
      local templateChildren = type(templateActionBar) == "table" and templateActionBar.Children or nil
      if type(root) ~= "table" or type(actionBar) ~= "table" or type(children) ~= "table"
          or type(template) ~= "table" or type(template.RerollIcon) ~= "table"
          or type(templateChildren) ~= "table"
          or type(templateChildren.RerollButton) ~= "table" then
        return nil
      end
      return root, actionBar, children, template, templateChildren
    end

    local function surfaceShopSupported()
      local data = type(StoreData) == "table" and StoreData.SurfaceShop or nil
      return type(DeepCopyTable) == "function"
        and type(FillInShopOptions) == "function"
        and type(StoreItemEligible) == "function"
        and type(IsGameStateEligible) == "function"
        and type(CreateSurfaceShopButtons) == "function"
        and type(HandleSurfaceShopAction) == "function"
        and type(Destroy) == "function"
        and type(CreateComponentFromData) == "function"
        and type(Attach) == "function"
        and type(GetDisplayName) == "function"
        and type(ApproximateStringWidth) == "function"
        and rerollScreenData("SurfaceShop") ~= nil
        and type(data) == "table" and type(data.GroupsOf) == "table"
    end

    local function selenePresent()
      return screenDataPresent("SpellScreen") or screenDataPresent("TalentScreen")
    end

    local function seleneSupported()
      return type(DeepCopyTable) == "function"
        and type(CreateSpellButtons) == "function"
        and type(CreateTalentTree) == "function"
        and type(CreateTalentTreeIcons) == "function"
        and type(UpdateTalentButtons) == "function"
        and type(Destroy) == "function"
        and type(CreateComponentFromData) == "function"
        and type(Attach) == "function"
        and type(GetDisplayName) == "function"
        and type(ApproximateStringWidth) == "function"
        and rerollScreenData("SpellScreen") ~= nil
        and rerollScreenData("TalentScreen") ~= nil
    end

    local function patchRerollScreenData(name)
      if screenPatches[name] ~= nil then return end
      local root, actionBar, children, template, templateChildren = rerollScreenData(name)
      if root == nil then return end

      local injectedIcon = DeepCopyTable(template.RerollIcon)
      local injectedButton = DeepCopyTable(templateChildren.RerollButton)
      local injectedOrder = DeepCopyTable(actionBar.ChildrenOrder or {})
      local hasReroll = false
      for _, key in ipairs(injectedOrder) do
        if key == "RerollButton" then hasReroll = true break end
      end
      if not hasReroll then injectedOrder[#injectedOrder + 1] = "RerollButton" end

      screenPatches[name] = {
        root = root,
        children = children,
        originalIcon = root.RerollIcon,
        originalButton = children.RerollButton,
        originalOrder = actionBar.ChildrenOrder,
        injectedIcon = injectedIcon,
        injectedButton = injectedButton,
        injectedOrder = injectedOrder,
      }
      root.RerollIcon = injectedIcon
      children.RerollButton = injectedButton
      actionBar.ChildrenOrder = injectedOrder
    end

    local function restoreRerollScreenData()
      for name, patch in pairs(screenPatches) do
        local actionBar = type(patch.root) == "table" and patch.root.ActionBar or nil
        if patch.root.RerollIcon == patch.injectedIcon then
          patch.root.RerollIcon = patch.originalIcon
        end
        if patch.children.RerollButton == patch.injectedButton then
          patch.children.RerollButton = patch.originalButton
        end
        if type(actionBar) == "table" and actionBar.ChildrenOrder == patch.injectedOrder then
          actionBar.ChildrenOrder = patch.originalOrder
        end
        screenPatches[name] = nil
      end
    end

    local function contextualSpacing(screen, data)
      if type(data) ~= "table" or type(data.TextArgs) ~= "table"
          or type(UIData) ~= "table" then
        return nil
      end
      if data.Requirements ~= nil and type(IsGameStateEligible) == "function"
          and not IsGameStateEligible(screen, data.Requirements) then
        return 0
      end
      local dataWidth = data.TextArgs.Width or UIData.ContextualButtonSpacing
      local fontSize = data.TextArgs.FontSize or 20
      local label = GetDisplayName({ Text = data.Text }) or ""
      local labelAlt = GetDisplayName({ Text = data.AltText }) or ""
      local len = math.max(ApproximateStringWidth(label), ApproximateStringWidth(labelAlt))
      for _, text in ipairs(data.AltTexts or {}) do
        len = math.max(len, ApproximateStringWidth(GetDisplayName({ Text = text }) or ""))
      end
      local glyphWidth = number(UIData.AutoAlignContextualButtonGlyphWidth)
      local minimum = number(UIData.AutoAlignContextualButtonMinWidth)
      local gap = number(UIData.AutoAlignContextualButtonSpacing)
      local approx = math.max(fontSize * len - glyphWidth, minimum)
      return math.min(dataWidth, approx) + gap
    end

    local function contextualOffset(screen, actionBar, targetName)
      local offset = 0
      for _, name in ipairs(actionBar.ChildrenOrder or {}) do
        if name == targetName then return offset end
        local data = type(actionBar.Children) == "table" and actionBar.Children[name] or nil
        if type(data) == "table" then
          local spacing = contextualSpacing(screen, data)
          if spacing ~= nil then
            if actionBar.AutoAlignJustification == "Left" then
              offset = offset + spacing
            elseif actionBar.AutoAlignJustification == "Right" then
              offset = offset - spacing
            end
          end
        end
      end
      return nil
    end

    local function ensureInjectedRerollComponents(screen)
      if type(screen) ~= "table" or type(screen.Components) ~= "table"
          or (screen.Name ~= "SpellScreen" and screen.Name ~= "TalentScreen"
            and screen.Name ~= "SurfaceShop" and screen.Name ~= "TradeScreen") then
        return false
      end
      if type(screen.Components.RerollIcon) == "table"
          and type(screen.Components.RerollButton) == "table" then
        return true
      end

      local screenData = type(ScreenData) == "table" and ScreenData[screen.Name] or nil
      local root = type(screenData) == "table" and screenData.ComponentData or nil
      local actionBar = type(root) == "table" and root.ActionBar or nil
      local children = type(actionBar) == "table" and actionBar.Children or nil
      local parent = screen.Components.ActionBar
      local iconData = type(root) == "table" and root.RerollIcon or nil
      local buttonData = type(children) == "table" and children.RerollButton or nil
      local offset = contextualOffset(screen, actionBar or {}, "RerollButton")
      if type(parent) ~= "table" or not finite(parent.Id)
          or type(iconData) ~= "table" or type(buttonData) ~= "table"
          or offset == nil then
        return false
      end

      if type(screen.Components.RerollIcon) ~= "table" then
        local icon = CreateComponentFromData(root, DeepCopyTable(iconData))
        if type(icon) ~= "table" or not finite(icon.Id) then return false end
        icon.Screen = screen
        screen.Components.RerollIcon = icon
      end
      if type(screen.Components.RerollButton) ~= "table" then
        local button = CreateComponentFromData(root, DeepCopyTable(buttonData))
        if type(button) ~= "table" or not finite(button.Id) then return false end
        button.Screen = screen
        screen.Components.RerollButton = button
        Attach({ Id = button.Id, DestinationId = parent.Id, OffsetX = offset })
      end
      return true
    end

    local function nativeSource(source, definition)
      if definition ~= nil and source.Name ~= definition.npc then
        local original = ShallowCopyTable(source)
        original.Name = definition.npc
        return original
      end
      return source
    end

    local function firstVisibleName(source)
      for _, option in ipairs(source.UpgradeOptions or {}) do
        if type(option) == "table" and not option.Blocked then return option.ItemName end
      end
      return nil
    end

    local function fixedCandidateEligible(target, option, excluded)
      if type(target) ~= "table" or type(option) ~= "table" or option.ItemName == excluded then
        return false
      end
      if option.Type == "Trait" then
        local name = option.ItemName
        if type(name) ~= "string" or type(TraitData) ~= "table"
            or type(TraitData[name]) ~= "table" or HeroHasTrait(name)
            or (type(target.run) == "table" and (target.run.PickedTraits or {})[name]) then
          return false
        end
      end
      if option.GameStateRequirements ~= nil then
        if type(IsGameStateEligible) ~= "function"
            or not IsGameStateEligible(target.eligibilitySource, option.GameStateRequirements) then
          return false
        end
      end
      return true
    end

    local function fixedPools(target, excluded)
      local definition = target.definition
      local data = type(PresetEventArgs) == "table" and PresetEventArgs[definition.choices]
      if type(data) ~= "table" or type(data.UpgradeOptions) ~= "table" then
        error("Force reroll source is unavailable")
      end
      requireFunctions("fixed choice force reroll", {
        "IsGameStateEligible", "RemoveRandomValue", "PassRarityCheck", "ShallowCopyTable", "HeroHasTrait",
      })
      target.eligibilitySource = target.eligibilitySource or nativeSource(target.source, definition)
      local priority, eligible = {}, {}
      for _, option in pairs(data.UpgradeOptions) do
        if fixedCandidateEligible(target, option, excluded) then
          local candidate = ShallowCopyTable(option)
          if definition.rarity then candidate.Rarity = definition.rarity end
          local pool = candidate.PriorityRequirements ~= nil
              and IsGameStateEligible(target.eligibilitySource, candidate.PriorityRequirements)
              and priority or eligible
          pool[#pool + 1] = candidate
        end
      end
      return priority, eligible
    end

    local function fixedOptions(target, priority, eligible)
      local definition = target.definition
      local result = {}
      for _ = 1, 3 do
        local option
        if #priority > 0 then
          option = RemoveRandomValue(priority)
          if option then option.SlotEntranceAnimation = option.PrioritySlotEntranceAnimation end
        elseif #eligible > 0 then
          option = RemoveRandomValue(eligible)
          if option and definition.rarity == nil and option.Rarity and #eligible > 0
              and not PassRarityCheck(option.Rarity) then
            option = RemoveRandomValue(eligible)
          end
        end
        if option then result[#result + 1] = option end
      end
      if target.run.IsDreamRun and type(TraitRarityData) == "table" then
        local order = TraitRarityData.RarityUpgradeOrder or {}
        for _, option in ipairs(result) do
          option.Rarity = order[target.run.EnteredBiomes] or option.Rarity
        end
      end
      return result
    end

    local function previousRarity(name)
      local history = type(GameState.RunHistory) == "table" and GameState.RunHistory
      local previous = history and history[#history]
      local rarity = type(previous) == "table" and type(previous.TraitRarityCache) == "table"
        and previous.TraitRarityCache[name]
      local trait = type(TraitData) == "table" and TraitData[name]
      if rarity == nil or type(trait) ~= "table" or HeroHasTrait(name)
          or not IsGodTrait(name, { ForShop = true, ForLastRunBoon = true })
          or not IsTraitEligible(trait)
          or (trait.Slot and HeroSlotFilled(trait.Slot))
          or trait.ExcludeTraitFromLastRunBoonPool then
        return nil
      end
      local floor = GetHeroTrait("ElementalRarityUpgradeBoon")
      if floor and floor.Activated and rarity == "Common" then rarity = "Rare" end
      return rarity
    end

    local function previousOptions(target, excluded)
      requireFunctions("Echo previous-run force reroll", {
        "HeroHasTrait", "IsGodTrait", "IsTraitEligible", "HeroSlotFilled", "GetHeroTrait", "RemoveRandomValue",
      })
      local history = type(GameState.RunHistory) == "table" and GameState.RunHistory
      local previous = history and history[#history]
      if type(previous) ~= "table" then return {} end
      local pool, result = {}, {}
      for name in pairs(previous.TraitRarityCache or {}) do
        local rarity = previousRarity(name)
        if name ~= excluded and rarity ~= nil then
          pool[#pool + 1] = { ItemName = name, Type = "Trait", Rarity = rarity }
        end
      end
      for _ = 1, 3 do
        if #pool > 0 then result[#result + 1] = RemoveRandomValue(pool) end
      end
      return result
    end

    local function familiarPreview(target, options)
      if not (target.definition and target.definition.circe) then return nil end
      local preview = {}
      for _, option in ipairs(options) do
        if option.ItemName == "DoubleFamiliarTrait" then
          requireFunctions("Circe familiar force reroll", { "GetProcessedTraitData", "SetTraitTextData" })
          local familiar
          for _, trait in ipairs(target.hero.Traits or {}) do
            if trait.FamiliarTrait then familiar = trait end
          end
          local rarityData = type(TraitData.DoubleFamiliarTrait) == "table"
            and TraitData.DoubleFamiliarTrait.RarityLevels
          rarityData = rarityData and rarityData[option.Rarity or "Common"]
          if familiar == nil or type(rarityData) ~= "table" or not finite(rarityData.Multiplier) then
            error("Force reroll source is unavailable")
          end
          local multiplier = rarityData.Multiplier + 1
          local traitData = TraitData[familiar.Name] or {}
          preview.old = DeepCopyTable(familiar)
          preview.new = GetProcessedTraitData({
            Unit = target.hero,
            TraitName = familiar.Name,
            StackNum = (familiar.StackNum or 1) * multiplier
              + (traitData.CirceBonusStacks or 0) * (multiplier - 1),
          })
          if type(preview.new) ~= "table" then error("Force reroll source is unavailable") end
          SetTraitTextData(preview.old)
          SetTraitTextData(preview.new)
          if familiar.FamiliarLastStandHealAmount ~= nil then
            preview.old.ExtractData.TooltipLastStandAmount = 1
            preview.new.ExtractData.TooltipLastStandAmount = multiplier
          end
          preview.statLine = traitData.CirceStatLine
        end
      end
      return preview
    end

    local function prepareFixedPlan(source, definition, excluded)
      local target = {
        source = source, definition = definition, run = CurrentRun,
        hero = CurrentRun and CurrentRun.Hero or {},
      }
      local priority, eligible = fixedPools(target, excluded)
      if #priority == 0 and #eligible == 0 then error("No eligible special blessings are available") end
      -- Eligibility preparation has no random draw. The accepted action owns
      -- synchronization, sampling and any familiar preview effects.
      return function()
        local options = fixedOptions(target, priority, eligible)
        if #options == 0 then error("No eligible special blessings are available") end
        return options, familiarPreview(target, options)
      end
    end

    local function fixedPlan(source, definition, excluded)
      return prepareFixedPlan(source, definition, excluded)()
    end

    local function changedPlan(source, kind, definition)
      local excluded = firstVisibleName(source)
      local options, preview
      if kind == "fixed" then
        options, preview = fixedPlan(source, definition, excluded)
      elseif kind == "echoPrevious" then
        options = previousOptions({ source = source, run = CurrentRun, hero = CurrentRun.Hero }, excluded)
      else
        return nil
      end
      local wanted = math.min(3, #(source.UpgradeOptions or {}))
      if #options < wanted or #options == 0
          or candidatesKey(options) == candidatesKey(source.UpgradeOptions) then
        return nil
      end
      return { options = options, preview = preview }
    end

    local function hasAlternative(source, kind, definition)
      local current = {}
      for _, option in ipairs(source.UpgradeOptions or {}) do
        if type(option) == "table" and not option.Blocked then current[option.ItemName] = true end
      end
      local excluded = firstVisibleName(source)
      local wanted = math.min(3, #(source.UpgradeOptions or {}))
      local count, changed = 0, false
      if kind == "fixed" then
        local data = type(PresetEventArgs) == "table" and PresetEventArgs[definition.choices]
        if type(data) ~= "table" or type(data.UpgradeOptions) ~= "table" then return false end
        local target = {
          source = source,
          definition = definition,
          run = CurrentRun,
          eligibilitySource = nativeSource(source, definition),
        }
        for _, option in pairs(data.UpgradeOptions) do
          if fixedCandidateEligible(target, option, excluded) then
            count = count + 1
            if not current[option.ItemName] then changed = true end
          end
        end
      elseif kind == "echoPrevious" then
        local history = type(GameState.RunHistory) == "table" and GameState.RunHistory
        local previous = history and history[#history]
        if type(previous) ~= "table" then return false end
        for name in pairs(previous.TraitRarityCache or {}) do
          if name ~= excluded and previousRarity(name) ~= nil then
            count = count + 1
            if not current[name] then changed = true end
          end
        end
      else
        return true
      end
      return count >= wanted and changed
    end

    local function panelRerollCost(base, count, step)
      if not finite(base) or base < 1 or base % 1 ~= 0
          or not finite(count) or count < 0
          or not finite(step) or step < 0 then
        return nil
      end
      local cost = base + count * step
      if cost < 1 or cost > 999999 or cost % 1 ~= 0 then return nil end
      return cost
    end

    local function forcedCost(screen, source)
      source = type(source) == "table" and source or {}
      if type(RerollCosts) ~= "table"
          or not finite(RerollCosts.ReuseIncrement) or RerollCosts.ReuseIncrement < 0 then
        return nil
      end
      local spent = type(CurrentRun) == "table" and type(CurrentRun.CurrentRoom) == "table"
        and CurrentRun.CurrentRoom.SpentRerolls or {}
      local key = source.ObjectId ~= nil and source.ObjectId ~= -1 and source.ObjectId or nil
      local count = key ~= nil and number(spent and spent[key]) or number(syntheticSpent[screen])
      return panelRerollCost(RerollCosts.Boon, count, RerollCosts.ReuseIncrement), key
    end

    local nemesisTradeFamilies = {
      NemesisBuyItemChoices = "money",
      NemesisTakeDamageForItemChoices = "damage",
      NemesisGiveTraitForItemChoices = "traitSale",
    }

    local function nemesisTradeFamily(args)
      if type(args) ~= "table" or type(PresetEventArgs) ~= "table" then return nil end
      for key, family in pairs(nemesisTradeFamilies) do
        if PresetEventArgs[key] == args then return family end
      end
      return nil
    end

    local function nemesisTradePresent()
      if type(PresetEventArgs) == "table" then
        for key in pairs(nemesisTradeFamilies) do
          if type(PresetEventArgs[key]) == "table" then return true end
        end
      end
      return type(NemesisTradeChoice) == "function"
        or type(ScreenData) == "table" and type(ScreenData.TradeScreen) == "table"
    end

    local function nemesisTradeSupported()
      return type(DeepCopyTable) == "function"
        and type(IsGameStateEligible) == "function"
        and type(GetRandomValue) == "function"
        and type(NemesisTradeChoice) == "function"
        and type(OpenTradeScreen) == "function"
        and type(HandleScreenInput) == "function"
        and type(CloseTradeScreen) == "function"
        and type(Destroy) == "function"
        and type(CreateComponentFromData) == "function"
        and type(Attach) == "function"
        and type(GetDisplayName) == "function"
        and type(ApproximateStringWidth) == "function"
        and rerollScreenData("TradeScreen") ~= nil
    end

    local function eligibleNemesisTradeOptions(options)
      local result = {}
      for _, option in ipairs(type(options) == "table" and options or {}) do
        if type(option) == "table"
            and (option.GameStateRequirements == nil
              or IsGameStateEligible(option, option.GameStateRequirements)) then
          result[#result + 1] = option
        end
      end
      return result
    end

    local function nemesisTradeOptionKey(option)
      if type(option) ~= "table" then return tostring(option) end
      return table.concat({
        tostring(option.Name),
        tostring(option.DisplayName),
        tostring(not not option.UseGetCost),
        tostring(not not option.UseGetDamage),
        tostring(not not option.SellTrait),
        tostring(option.CostResourceName),
        tostring(option.CostResourceMin),
        tostring(option.CostResourceMax),
        tostring(option.DamageAmountMin),
        tostring(option.DamageAmountMax),
      }, "|")
    end

    local function nemesisTradePlanKey(giveOption, getOption)
      return nemesisTradeOptionKey(giveOption) .. "=>" .. nemesisTradeOptionKey(getOption)
    end

    local function nemesisTradeHasAlternative(owner, giveOption, getOption)
      if type(owner) ~= "table" or type(owner.args) ~= "table" then return false end
      local currentKey = nemesisTradePlanKey(giveOption, getOption)
      local giveOptions = eligibleNemesisTradeOptions(owner.args.GiveOptions)
      local getOptions = eligibleNemesisTradeOptions(owner.args.GetOptions)
      -- All three verified 1.143476 Nemesis families have exactly one give
      -- owner. Fail closed if a future target changes that shape instead of
      -- inventing a multi-give RNG policy that the supported build never had.
      if #giveOptions ~= 1 or #getOptions == 0 then return false end
      for _, get in ipairs(getOptions) do
        if nemesisTradePlanKey(giveOptions[1], get) ~= currentKey then return true end
      end
      return false
    end

    local function changedNemesisTradePlan(owner, giveOption, getOption)
      if type(owner) ~= "table" or type(owner.args) ~= "table" then return nil end
      local currentKey = nemesisTradePlanKey(giveOption, getOption)
      local giveOptions = eligibleNemesisTradeOptions(owner.args.GiveOptions)
      local getOptions = eligibleNemesisTradeOptions(owner.args.GetOptions)
      if #giveOptions ~= 1 or #getOptions == 0 then return nil end

      -- Match native NemesisTradeChoice RNG shape: one give draw, then one get
      -- draw. The verified give pool contains one owner, while the get draw is
      -- restricted to a genuinely changed eligible offer.
      local selectedGive = GetRandomValue(giveOptions)
      if type(selectedGive) ~= "table" then return nil end
      local eligibleGets = {}
      for _, get in ipairs(getOptions) do
        if nemesisTradePlanKey(selectedGive, get) ~= currentKey then
          eligibleGets[#eligibleGets + 1] = get
        end
      end
      if #eligibleGets == 0 then return nil end

      local selectedGet = GetRandomValue(eligibleGets)
      if type(selectedGet) ~= "table" then return nil end
      return {
        give = DeepCopyTable(selectedGive),
        get = DeepCopyTable(selectedGet),
      }
    end

    local function visibleSpellNames(screen)
      local result = {}
      local components = type(screen) == "table" and screen.Components or {}
      for index = 1, 3 do
        local button = components["PurchaseButton" .. index]
        if type(button) == "table" and type(button.SpellName) == "string" then
          result[#result + 1] = button.SpellName
        end
      end
      return result
    end

    local function eligibleSpellNames(screen)
      local result = {}
      if type(SpellData) ~= "table" or type(IsGameStateEligible) ~= "function" then return result end
      for spellName, spellData in pairs(SpellData) do
        if type(spellName) == "string" and type(spellData) == "table"
            and (screen.StripRequirements or spellData.GameStateRequirements == nil
              or IsGameStateEligible(spellData, spellData.GameStateRequirements)) then
          result[#result + 1] = spellName
        end
      end
      table.sort(result)
      return result
    end

    local function spellHasAlternative(screen)
      local current = visibleSpellNames(screen)
      if #current == 0 then return false end
      local currentSet = {}
      for _, name in ipairs(current) do currentSet[name] = true end
      local eligible = eligibleSpellNames(screen)
      if #eligible < #current then return false end
      for _, name in ipairs(eligible) do
        if not currentSet[name] then return true end
      end
      return false
    end

    local function spellPlan(screen)
      local current = visibleSpellNames(screen)
      if #current == 0 then return nil end
      local currentSet = {}
      for _, name in ipairs(current) do currentSet[name] = true end
      local eligible = eligibleSpellNames(screen)
      if #eligible < #current then return nil end

      local alternatives = {}
      for _, name in ipairs(eligible) do
        if not currentSet[name] then alternatives[#alternatives + 1] = name end
      end
      if #alternatives == 0 then return nil end

      requireFunctions("Selene Hex force reroll", { "RemoveRandomValue" })
      local first = RemoveRandomValue(alternatives)
      if first == nil then return nil end
      local result = { first }
      local used = { [first] = true }
      local remaining = {}
      for _, name in ipairs(eligible) do
        if not used[name] then remaining[#remaining + 1] = name end
      end
      while #result < #current and #remaining > 0 do
        local name = RemoveRandomValue(remaining)
        result[#result + 1] = name
        used[name] = true
      end
      if #result ~= #current then return nil end
      return result
    end

    local function destroySpellButtons(screen)
      requireFunctions("Selene Hex force reroll", { "Destroy" })
      local components = screen.Components or {}
      local ids = {}
      for index = 1, 3 do
        for _, key in ipairs({
          "PurchaseButton" .. index,
          "PurchaseButtonTitle" .. index,
          "PurchaseButton" .. index .. "Highlight",
          "Icon" .. index,
          "PurchaseButton" .. index .. "QuestIcon",
          "PurchaseButton" .. index .. "Frame",
          "DuoOverlay" .. index,
          "PurchaseButton" .. index .. "MoonIcon",
          "PurchaseButton" .. index .. "OlympianDuo",
        }) do
          local component = components[key]
          if type(component) == "table" and finite(component.Id) then ids[#ids + 1] = component.Id end
          components[key] = nil
        end
      end
      if #ids > 0 then Destroy({ Ids = ids }) end
    end

    local function updateSpellDuoEligibility(screen, names)
      if type(SessionMapState) ~= "table" or type(SpellTalentData) ~= "table"
          or type(TraitData) ~= "table" or type(IsGameStateEligible) ~= "function" then
        return
      end
      SessionMapState.DuoTalentEligibleSpell = SessionMapState.DuoTalentEligibleSpell or {}
      local any = false
      for _, spellName in ipairs(names) do
        local eligible = false
        local spellData = type(SpellData) == "table" and SpellData[spellName] or nil
        local legendary = type(spellData) == "table" and type(spellData.Talents) == "table"
          and spellData.Talents.Legendary or {}
        for _, traitName in pairs(legendary or {}) do
          local traitData = TraitData[traitName]
          if type(traitData) == "table" and traitData.IsDuoBoon
              and (traitData.GameStateRequirements == nil
                or IsGameStateEligible(screen.Source or {}, traitData.GameStateRequirements))
              and (SpellTalentData.ServeDuoGameRequirements == nil
                or IsGameStateEligible(screen.Source or {}, SpellTalentData.ServeDuoGameRequirements)) then
            eligible = true
            any = true
            break
          end
        end
        SessionMapState.DuoTalentEligibleSpell[spellName] = eligible or nil
      end
      if any then SessionMapState.DuoTalentEligible = true end
    end

    local function rerollSpellScreen(screen)
      local plan = spellPlan(screen)
      if plan == nil then return false end
      destroySpellButtons(screen)
      SessionMapState.SelectedSpells = ShallowCopyTable(plan)
      updateSpellDuoEligibility(screen, plan)
      CreateSpellButtons(screen)
      return true
    end

    local function treeShapeKey(tree)
      if type(tree) ~= "table" then return "" end
      local parts = {}
      for depth, column in ipairs(tree) do
        local slots = {}
        for slot in pairs(type(column) == "table" and column or {}) do slots[#slots + 1] = slot end
        table.sort(slots, function(a, b) return tostring(a) < tostring(b) end)
        for _, slot in ipairs(slots) do
          local node = column[slot]
          local links = {}
          for _, target in pairs(type(node) == "table" and node.LinkTo or {}) do
            links[#links + 1] = tostring(target)
          end
          table.sort(links)
          parts[#parts + 1] = table.concat({
            tostring(depth), tostring(slot), table.concat(links, ","),
          }, ":")
        end
      end
      return table.concat(parts, "|")
    end

    local function talentHasMutableNode(screen)
      if type(screen) ~= "table" or screen.ReadOnly then return false end
      local slotted = seleneModel.currentSpell()
      if type(slotted) ~= "table" or type(slotted.Talents) ~= "table" then return false end
      for _, column in ipairs(slotted.Talents) do
        for _, node in pairs(type(column) == "table" and column or {}) do
          if type(node) == "table" and not node.Invested and not node.QueuedInvested then
            return true
          end
        end
      end
      return false
    end

    local function talentPlan(screen)
      if not talentHasMutableNode(screen) then return nil end
      local slotted = seleneModel.currentSpell()
      local spellData = type(SpellData) == "table" and SpellData[slotted.Name] or nil
      if type(spellData) ~= "table" then return nil end
      local currentShape = treeShapeKey(slotted.Talents)
      local protectedNames = {}
      for _, column in ipairs(slotted.Talents) do
        for _, node in pairs(type(column) == "table" and column or {}) do
          if type(node) == "table" and (node.Invested or node.QueuedInvested)
              and type(node.Name) == "string" then
            protectedNames[node.Name] = true
          end
        end
      end

      for _ = 1, 32 do
        local candidate = CreateTalentTree(spellData)
        if type(candidate) == "table" and treeShapeKey(candidate) == currentShape then
          local changed, conflict = false, false
          for depth, column in ipairs(slotted.Talents) do
            for slot, node in pairs(type(column) == "table" and column or {}) do
              if type(node) == "table" and not node.Invested and not node.QueuedInvested then
                local fresh = type(candidate[depth]) == "table" and candidate[depth][slot] or nil
                if type(fresh) ~= "table" or protectedNames[fresh.Name] then
                  conflict = true
                  break
                end
                if fresh.Name ~= node.Name or fresh.Rarity ~= node.Rarity then changed = true end
              end
            end
            if conflict then break end
          end
          if changed and not conflict then return candidate end
        end
      end
      return nil
    end

    local function rebuildTalentScreen(screen)
      requireFunctions("Selene Path of Stars force reroll", {
        "Destroy", "CreateTalentTreeIcons", "UpdateTalentButtons",
      })
      local components = screen.Components or {}
      local ids = {}
      for _, listName in ipairs({ "TalentIds", "TalentFrameIds", "LinkObjects" }) do
        for _, id in ipairs(type(components[listName]) == "table" and components[listName] or {}) do
          if finite(id) then ids[#ids + 1] = id end
        end
      end
      local removeKeys = {}
      for key, component in pairs(components) do
        if type(key) == "string" and string.find(key, "TalentObject", 1, true) == 1
            and type(component) == "table" then
          if finite(component.BadgeId) then ids[#ids + 1] = component.BadgeId end
          removeKeys[#removeKeys + 1] = key
        end
      end
      for _, key in ipairs(removeKeys) do components[key] = nil end
      if #ids > 0 then Destroy({ Ids = ids }) end
      CreateTalentTreeIcons(screen, {
        ObstacleName = "ButtonTalent",
        OnPressedFunctionName = "OnTalentPressed",
      })
      UpdateTalentButtons(screen)
      if type(UpdateAdditionalTalentPointButton) == "function" then
        UpdateAdditionalTalentPointButton(screen)
      end
    end

    local function rerollTalentScreen(screen)
      local candidate = talentPlan(screen)
      if candidate == nil then return false end
      local slotted = seleneModel.currentSpell()
      for depth, column in ipairs(slotted.Talents) do
        for slot, node in pairs(type(column) == "table" and column or {}) do
          if type(node) == "table" and not node.Invested and not node.QueuedInvested then
            local fresh = candidate[depth][slot]
            node.Name = fresh.Name
            node.Rarity = fresh.Rarity
          end
        end
      end
      rebuildTalentScreen(screen)
      return true
    end

    local function needsAdapter(source, kind, definition)
      if kind == "fixed" or kind == "echoPrevious" then return true end
      return definition ~= nil and source.Name ~= definition.npc
    end

    local function setButtonVisible(button, visible)
      button.Visible = not not visible
      if type(SetAlpha) == "function" and finite(button.Id) then
        SetAlpha({ Id = button.Id, Fraction = visible and 1.0 or 0.0, Duration = 0.2 })
      end
    end

    local function moveRerollUI(screen)
      if not screen.MovedRerollUIGroup then
        screen.MovedRerollUIGroup = true
        if type(ScreenAnchors) == "table" and finite(ScreenAnchors.Reroll)
            and type(RemoveFromGroup) == "function" and type(AddToGroup) == "function" then
          RemoveFromGroup({ Id = ScreenAnchors.Reroll, Name = "Combat_UI" })
          AddToGroup({ Id = ScreenAnchors.Reroll, Name = "Combat_Menu_Overlay", DrawGroup = true })
        end
      end
      local icon = type(screen.Components) == "table" and screen.Components.RerollIcon or nil
      if type(icon) == "table" and finite(icon.Id) then
        if type(ModifyTextBox) == "function" then
          ModifyTextBox({ Id = icon.Id, Text = CurrentRun.NumRerolls, AutoSetDataProperties = false })
        end
        if type(SetAlpha) == "function" then
          SetAlpha({ Id = icon.Id, Fraction = 1.0, Duration = 0.2 })
        end
      end
    end

    local function clearRerollControl(screen, hideIcon)
      local components = type(screen) == "table" and screen.Components or nil
      local button = type(components) == "table" and components.RerollButton or nil
      if type(button) == "table" then
        button.OnPressedFunctionName = nil
        button.RerollFunctionName = nil
        button.Cost = -1
        setButtonVisible(button, false)
      end
      local icon = type(components) == "table" and components.RerollIcon or nil
      if hideIcon and type(icon) == "table" and finite(icon.Id) and type(SetAlpha) == "function" then
        SetAlpha({ Id = icon.Id, Fraction = 0.0, Duration = 0.2 })
      end
    end

    local function configureRerollControl(screen, args)
      local components = type(screen) == "table" and screen.Components or nil
      local button = type(components) == "table" and components.RerollButton or nil
      local icon = type(components) == "table" and components.RerollIcon or nil
      if type(args) ~= "table" or not finite(args.cost)
          or type(button) ~= "table" or not finite(button.Id)
          or type(icon) ~= "table" or not finite(icon.Id)
          or type(AttemptPanelReroll) ~= "function" then
        return false
      end
      if args.moveUI then
        moveRerollUI(screen)
      elseif args.showIcon then
        if type(ModifyTextBox) == "function" then
          ModifyTextBox({ Id = icon.Id, Text = CurrentRun.NumRerolls, AutoSetDataProperties = false })
        end
        if type(SetAlpha) == "function" then
          SetAlpha({ Id = icon.Id, Fraction = 1.0, Duration = 0.2 })
        end
      end
      button.Cost = args.cost
      button.RerollColor = args.color
      button.RerollId = args.rerollId
      if args.lootData ~= nil then button.LootData = args.lootData end
      button.OnPressedFunctionName = "AttemptPanelReroll"
      button.RerollFunctionName = args.callback
      forcedButtons[button] = args.callback
      if type(ModifyTextBox) == "function" then
        ModifyTextBox({
          Id = button.Id, Text = "Boon_Reroll",
          LuaKey = "TempTextData", LuaValue = { Amount = args.cost },
        })
      end
      setButtonVisible(button, number(CurrentRun and CurrentRun.NumRerolls) >= args.cost)
      return true
    end

    local function configureNemesisTrade(screen)
      if not M.desiredFeatures.forceEnableRerolls
          or type(screen) ~= "table" or screen.Name ~= "TradeScreen"
          or type(screen.Source) ~= "table"
          or screen.Source.Name ~= "NPC_Nemesis_01"
          or not ensureInjectedRerollComponents(screen) then
        return false
      end
      local owner = nemesisTradeArgs[screen.Args]
      if type(owner) ~= "table" or owner.source ~= screen.Source
          or owner.run ~= CurrentRun then
        return false
      end
      nemesisTradeScreens[screen] = owner
      if not nemesisTradeHasAlternative(owner, screen.ChosenGiveOption, screen.ChosenGetOption) then
        clearRerollControl(screen, true)
        return false
      end
      local cost, key = forcedCost(screen, screen.Source)
      if cost == nil then
        clearRerollControl(screen, true)
        return false
      end
      return configureRerollControl(screen, {
        cost = cost,
        rerollId = key,
        callback = nemesisTradeCallbackName,
        showIcon = true,
      })
    end

    local function restoreCurrentNemesisTrade()
      local screen = currentNamedScreen("TradeScreen")
      if screen ~= nil and type(screen.Components) == "table" then
        clearRerollControl(screen, true)
      end
    end

    local function configure(screen, source)
      if not M.desiredFeatures.forceEnableRerolls or type(screen) ~= "table"
          or type(source) ~= "table" or type(screen.Components) ~= "table" then
        return false
      end
      local kind, definition = owner(source)
      if kind == nil then return false end
      local button = screen.Components.RerollButton
      local icon = screen.Components.RerollIcon
      if type(button) ~= "table" or not finite(button.Id)
          or type(icon) ~= "table" or not finite(icon.Id)
          or type(AttemptPanelReroll) ~= "function" then
        return false
      end
      if (kind == "fixed" or kind == "echoPrevious")
          and not hasAlternative(source, kind, definition) then
        clearRerollControl(screen, true)
        return false
      end
      local cost, key = forcedCost(screen, source)
      if cost == nil then return false end
      return configureRerollControl(screen, {
        cost = cost,
        color = source.LootColor,
        rerollId = key,
        lootData = source,
        callback = needsAdapter(source, kind, definition) and callbackName or "RerollBoonLoot",
        moveUI = true,
      })
    end

    local function surfaceShopState()
      local room = type(CurrentRun) == "table" and CurrentRun.CurrentRoom or nil
      local store = type(room) == "table" and room.Store or nil
      local options = type(store) == "table" and store.StoreOptions or nil
      local data = type(StoreData) == "table" and StoreData.SurfaceShop or nil
      if type(room) ~= "table" or type(store) ~= "table"
          or type(options) ~= "table" or type(data) ~= "table"
          or type(data.GroupsOf) ~= "table" then
        return nil
      end
      return room, store, options, data
    end

    local function surfaceShopLayout(options, data)
      local groups, totalMutable, slot = {}, 0, 1
      for groupIndex, group in ipairs(data.GroupsOf or {}) do
        local offers = math.max(0, math.floor(number(group.Offers)))
        local indexes = {}
        for _ = 1, offers do
          local option = options[slot]
          if type(option) == "table" and not option.Purchased then
            indexes[#indexes + 1] = slot
            totalMutable = totalMutable + 1
          end
          slot = slot + 1
        end
        groups[groupIndex] = { indexes = indexes, source = group }
      end
      return groups, totalMutable, slot - 1
    end

    local function surfaceShopCurrentNames(options)
      local names, lookup = {}, {}
      for _, option in pairs(options or {}) do
        if type(option) == "table" and type(option.Name) == "string" then
          names[#names + 1] = option.Name
          lookup[option.Name] = true
        end
      end
      return names, lookup
    end

    local function surfaceShopItemEligible(item, group, args, excluded)
      local itemData = type(item) == "table" and item or { Name = item }
      local name = itemData.Name
      if type(name) ~= "string" or excluded[name] then return false end
      local source = type(ConsumableData) == "table" and ConsumableData[name] or nil
      if source == nil and type(LootData) == "table" then source = LootData[name] end
      if type(source) ~= "table" then return false end
      if itemData.AdditionalRequirements ~= nil
          and not IsGameStateEligible(itemData, itemData.AdditionalRequirements) then
        return false
      end
      if itemData.ReplaceRequirements ~= nil then
        return IsGameStateEligible(itemData, itemData.ReplaceRequirements)
      end
      if group.SkipRequirements then return true end
      return StoreItemEligible(DeepCopyTable(source), args)
    end

    local function surfaceShopEligibleCount(group, args, excluded)
      local count, seen = 0, {}
      for _, item in pairs(group.OptionsData or {}) do
        local name = type(item) == "table" and item.Name or item
        if not seen[name] and surfaceShopItemEligible(item, group, args, excluded) then
          seen[name] = true
          count = count + 1
        end
      end
      for _, name in pairs(group.Options or {}) do
        if not seen[name] and surfaceShopItemEligible(name, group, args, excluded) then
          seen[name] = true
          count = count + 1
        end
      end
      return count
    end

    local function surfaceShopCanReroll()
      local room, _, options, data = surfaceShopState()
      if room == nil then return false end
      local groups, totalMutable = surfaceShopLayout(options, data)
      if totalMutable == 0 then return false end
      local names, excluded = surfaceShopCurrentNames(options)
      local args = { StoreData = data, RoomName = room.Name, ExclusionNames = names }
      for index, state in ipairs(groups) do
        if #state.indexes > 0
            and surfaceShopEligibleCount(data.GroupsOf[index], args, excluded) < #state.indexes then
          return false
        end
      end
      return true
    end

    local function surfaceShopPlan()
      local room, _, options, data = surfaceShopState()
      if room == nil or not surfaceShopCanReroll() then return nil end
      local groups, totalMutable = surfaceShopLayout(options, data)
      local names, current = surfaceShopCurrentNames(options)
      local rerollData = DeepCopyTable(data)
      for index, state in ipairs(groups) do
        rerollData.GroupsOf[index].Offers = #state.indexes
      end
      local generated = FillInShopOptions({
        StoreData = rerollData,
        RoomName = room.Name,
        ExclusionNames = names,
      })
      generated = type(generated) == "table" and generated.StoreOptions or nil
      if type(generated) ~= "table" or #generated ~= totalMutable then return nil end
      local replacements, cursor = {}, 1
      for _, state in ipairs(groups) do
        for _, slot in ipairs(state.indexes) do
          local option = generated[cursor]
          if type(option) ~= "table" or type(option.Name) ~= "string"
              or current[option.Name] then
            return nil
          end
          replacements[slot] = option
          cursor = cursor + 1
        end
      end
      return replacements
    end

    local function destroySurfaceShopRows(screen)
      local _, store, options, data = surfaceShopState()
      if store == nil or type(screen) ~= "table" or type(screen.Components) ~= "table" then return end
      local _, _, maxSlots = surfaceShopLayout(options, data)
      local ids = {}
      for index = 1, maxSlots do
        for _, key in ipairs({
          "PurchaseButton" .. index,
          "PurchaseButton" .. index .. "Highlight",
          "PurchaseButton" .. index .. "QuestIcon",
          "Icon" .. index,
          "IconBacking" .. index,
          "Backing" .. index,
          "HermesSpeedUp" .. index,
          "PurchaseButtonCost" .. index,
          "PurchaseButtonTitle" .. index,
          "PurchaseButtonDelivery" .. index,
        }) do
          local component = screen.Components[key]
          if type(component) == "table" and finite(component.Id) then ids[#ids + 1] = component.Id end
          screen.Components[key] = nil
        end
      end
      if #ids > 0 then Destroy({ Ids = ids }) end
      store.Buttons = {}
    end

    local function rerollSurfaceShop(screen)
      local replacements = surfaceShopPlan()
      if replacements == nil then return false end
      local _, _, options = surfaceShopState()
      if type(options) ~= "table" then error("Force reroll source changed") end
      destroySurfaceShopRows(screen)
      for index, option in pairs(replacements) do options[index] = option end
      if type(UpdateStoreOptionsDictionary) == "function" then UpdateStoreOptionsDictionary() end
      CreateSurfaceShopButtons(screen)
      return true
    end

    local function surfaceShopCost(screen)
      if type(RerollCosts) ~= "table"
          or not finite(RerollCosts.ReuseIncrement) or RerollCosts.ReuseIncrement < 0 then
        return nil
      end
      local spent = type(CurrentRun) == "table" and type(CurrentRun.CurrentRoom) == "table"
        and CurrentRun.CurrentRoom.SpentRerolls or nil
      local increment = type(spent) == "table" and number(spent[screen.Name]) or 0
      return panelRerollCost(RerollCosts.Shop, increment, 1)
    end

    local function configureSurfaceShop(screen)
      if not M.desiredFeatures.forceEnableRerolls or not surfaceShopSupported()
          or type(screen) ~= "table" or screen.Name ~= "SurfaceShop"
          or type(screen.Components) ~= "table" then
        return false
      end
      if not ensureInjectedRerollComponents(screen) then return false end
      local button = screen.Components.RerollButton
      local icon = screen.Components.RerollIcon
      if type(button) ~= "table" or not finite(button.Id)
          or type(icon) ~= "table" or not finite(icon.Id)
          or type(AttemptPanelReroll) ~= "function" then
        return false
      end
      local cost = surfaceShopCanReroll() and surfaceShopCost(screen) or nil
      if cost == nil then
        clearRerollControl(screen, true)
        return false
      end
      return configureRerollControl(screen, {
        cost = cost,
        color = { 48, 25, 83, 255 },
        rerollId = screen.Name,
        callback = surfaceShopCallbackName,
        showIcon = true,
      })
    end

    local function configureSelene(screen)
      if not M.desiredFeatures.forceEnableRerolls or type(screen) ~= "table"
          or type(screen.Components) ~= "table" then
        return false
      end
      local isSpell = screen.Name == "SpellScreen"
      local isTalent = screen.Name == "TalentScreen"
      if not isSpell and not isTalent then return false end

      if not ensureInjectedRerollComponents(screen) then return false end
      local button = screen.Components.RerollButton
      local icon = screen.Components.RerollIcon
      if type(button) ~= "table" or not finite(button.Id)
          or type(icon) ~= "table" or not finite(icon.Id)
          or type(AttemptPanelReroll) ~= "function" then
        return false
      end

      local available = isSpell and spellHasAlternative(screen)
        or (isTalent and talentHasMutableNode(screen))
      if not available then
        clearRerollControl(screen, true)
        return false
      end

      local source = type(screen.Source) == "table" and screen.Source or {}
      local cost, key = forcedCost(screen, source)
      if cost == nil then return false end
      return configureRerollControl(screen, {
        cost = cost,
        color = source.LootColor,
        rerollId = key,
        lootData = source,
        callback = seleneCallbackName,
        moveUI = true,
      })
    end

    local function restoreRerollPresentation(screen, hideIcon)
      if screen.MovedRerollUIGroup then
        screen.MovedRerollUIGroup = nil
        if type(ScreenAnchors) == "table" and finite(ScreenAnchors.Reroll)
            and type(RemoveFromGroup) == "function" and type(AddToGroup) == "function" then
          RemoveFromGroup({ Id = ScreenAnchors.Reroll, Names = { "Combat_Menu_Overlay" } })
          AddToGroup({ Id = ScreenAnchors.Reroll, Name = "Combat_UI", DrawGroup = true })
        end
      end
      if hideIcon and type(screen.Components) == "table" then
        local icon = screen.Components.RerollIcon
        if type(icon) == "table" and finite(icon.Id) and type(SetAlpha) == "function" then
          SetAlpha({ Id = icon.Id, Fraction = 0.0, Duration = 0.2 })
        end
      end
    end

    local function restoreCurrentSelene()
      for _, name in ipairs({ "SpellScreen", "TalentScreen" }) do
        local screen = currentNamedScreen(name)
        if screen ~= nil and type(screen.Components) == "table" then
          clearRerollControl(screen, true)
          restoreRerollPresentation(screen, true)
        end
      end
    end

    local function restoreCurrentSurfaceShop()
      local screen = currentNamedScreen("SurfaceShop")
      if screen == nil or type(screen.Components) ~= "table" then return end
      clearRerollControl(screen, true)
    end

    local function restoreCurrentNative()
      local screen = currentScreen()
      if screen == nil or type(screen.Components) ~= "table" then return end
      local source = screen.Source
      local button = screen.Components.RerollButton
      if type(button) ~= "table" then return end
      local allowed = type(HeroHasTrait) == "function"
        and HeroHasTrait("PanelRerollMetaUpgrade") and not source.BlockReroll
      local baseCost = type(RerollCosts) == "table"
        and (source.Name == "WeaponUpgrade" and RerollCosts.Hammer or RerollCosts.Boon)
      if not allowed or not finite(baseCost) or baseCost < 1 then
        button.OnPressedFunctionName = nil
        button.RerollFunctionName = nil
        button.Cost = -1
        setButtonVisible(button, false)
        restoreRerollPresentation(screen, true)
        return
      end
      local spent = type(CurrentRun.CurrentRoom.SpentRerolls) == "table"
        and number(CurrentRun.CurrentRoom.SpentRerolls[source.ObjectId]) or 0
      local cost = baseCost + spent
      button.Cost = cost
      button.RerollId = source.ObjectId
      button.LootData = source
      button.OnPressedFunctionName = "AttemptPanelReroll"
      button.RerollFunctionName = "RerollBoonLoot"
      setButtonVisible(button, number(CurrentRun.NumRerolls) >= cost)
    end

    local function rollbackPanelSpend(screen, button, retainedCurrency)
      local run = type(CurrentRun) == "table" and CurrentRun or nil
      local room = type(run) == "table" and run.CurrentRoom or nil
      local cost = type(button) == "table" and button.Cost or nil
      if type(room) ~= "table" or not finite(cost) or cost < 0 or not finite(run.NumRerolls) then
        return false
      end
      if retainedCurrency then
        -- The protected native entry point omitted this operation's debit.
        -- Its captured mode matters even if presentation yielded and the user
        -- has since disabled Infinite Rerolls.
      elseif M.rerollsLock ~= nil then
        run.NumRerolls = M.rerollsLock
      else
        run.NumRerolls = run.NumRerolls + cost
      end
      local rerollId = button.RerollId
      local spent = room.SpentRerolls
      if rerollId ~= nil and type(spent) == "table" then
        local count = number(spent[rerollId])
        if count > 0 then
          count = count - 1
          spent[rerollId] = count > 0 and count or nil
        end
      end
      if type(UpdateRerollUI) == "function" then pcall(UpdateRerollUI, run.NumRerolls) end
      return true
    end

    local function failNoPlanAfterSpend(screen, button, operation)
      operation.rollback(function()
        return rollbackPanelSpend(screen, button, operation.retainedRerollCurrency)
      end)
      error("Force reroll pool has no changed eligible candidates")
    end

    local pendingRerollOwners = setmetatable({}, { __mode = "k" })
    local callbacksInstalled = false
    local function releaseUnusedCallbacks()
      if callbacksInstalled or next(pendingRerollOwners) ~= nil then return end
      if _G[callbackName] == callback then _G[callbackName] = nil end
      if _G[seleneCallbackName] == seleneCallback then _G[seleneCallbackName] = nil end
      if _G[surfaceShopCallbackName] == surfaceShopCallback then
        _G[surfaceShopCallbackName] = nil
      end
      if _G[nemesisTradeCallbackName] == nemesisTradeCallback then
        _G[nemesisTradeCallbackName] = nil
      end
    end
    local function reportRerollFailure(screen, message)
      if M.terminalActionUnknown then
        M.featureErrors.forceEnableRerolls = "hades2.error.outcomeUnknownRuntime"
        pcall(clearRerollControl, screen, true)
      end
      if type(DebugPrint) == "function" then
        DebugPrint({ Text = "MacGamingTrainer native reroll: " .. tostring(message) })
      end
    end
    local function runReroll(screen, button, work)
      local pending = pendingRerollOwners[button]
      local frame = pending and pending.owner or nil
      pendingRerollOwners[button] = nil
      local ok, message = nativeOperations.run(nil, "completed", function(operation)
        -- Hades invokes this callback only after reroll currency/history have
        -- been mutated. A captured pre-spend frame therefore enters here with
        -- the native boundary already crossed, even if its owner went stale
        -- before callback dispatch.
        operation.retainedRerollCurrency = pending and pending.spend and pending.spend.retained
        operation.enter()
        return work(operation)
      end, frame, frame ~= nil)
      if not ok then reportRerollFailure(screen, message) end
      if ok then return message end
    end

    callback = function(screen, button)
      runReroll(screen, button, function(operation)
        local source = type(button) == "table" and button.LootData
          or type(screen) == "table" and screen.Source
        local kind, definition = owner(source)
        if kind == nil or type(screen) ~= "table" or screen.Source ~= source then
          error("Force reroll source changed")
        end
        local synthetic = source.ObjectId == nil or source.ObjectId == -1
        if kind == "loot" then
          local native = nativeSource(source, definition)
          if native == source then
            RerollBoonLoot(screen, button)
            return
          end
          requireFunctions("synthetic loot force reroll", {
            "DeepCopyTable", "SetTraitsOnLoot", "DestroyBoonLootButtons", "CreateBoonLootButtons",
          })
          local names = {}
          for _, option in ipairs(source.UpgradeOptions or {}) do names[#names + 1] = option.ItemName end
          local planned = DeepCopyTable(source)
          planned.Name = definition.npc
          planned.UpgradeOptions = nil
          SetTraitsOnLoot(planned, {
            BoonRaritiesOverride = source.RarityChances,
            IgnoreAllRarityBonus = true,
            IgnoreRoomRarityBonus = true,
            ExclusionNames = names,
          })
          if type(planned.UpgradeOptions) ~= "table" or #planned.UpgradeOptions == 0
              or candidatesKey(planned.UpgradeOptions) == candidatesKey(source.UpgradeOptions) then
            failNoPlanAfterSpend(screen, button, operation)
          end
          if synthetic then
            syntheticSpent[screen] = number(syntheticSpent[screen]) + RerollCosts.ReuseIncrement
          end
          DestroyBoonLootButtons(screen, source)
          for _, key in ipairs({
            "UpgradeOptions", "Rarity", "RarityChances", "BoonRaritiesOverride",
            "ForceCommon", "ForceCommonWithoutCurse", "UseSwapTrait",
          }) do
            source[key] = planned[key]
          end
          CreateBoonLootButtons(screen, source, true)
          return
        end

        local plan = changedPlan(source, kind, definition)
        if plan == nil then failNoPlanAfterSpend(screen, button, operation) end
        if synthetic then
          syntheticSpent[screen] = number(syntheticSpent[screen]) + RerollCosts.ReuseIncrement
        end
        if plan.preview then
          SessionMapState.OldFamiliarTrait = plan.preview.old
          SessionMapState.NewFamiliarTrait = plan.preview.new
          SessionMapState.StatLine = plan.preview.statLine
        end
        DestroyBoonLootButtons(screen, source)
        source.UpgradeOptions = plan.options
        if type(ModifyTextBox) == "function" and type(screen.Components.RerollIcon) == "table" then
          ModifyTextBox({
            Id = screen.Components.RerollIcon.Id,
            Text = CurrentRun.NumRerolls,
            AutoSetDataProperties = false,
          })
        end
        CreateBoonLootButtons(screen, source, true)
      end)
    end

    seleneCallback = function(screen, button)
      runReroll(screen, button, function(operation)
        if type(screen) ~= "table" or type(button) ~= "table"
            or button.RerollFunctionName ~= seleneCallbackName then
          error("Force reroll source changed")
        end
        local live = currentNamedScreen(screen.Name)
        if live ~= screen then error("Force reroll source changed") end
        local source = type(screen.Source) == "table" and screen.Source or {}
        local applied
        if screen.Name == "SpellScreen" then
          applied = rerollSpellScreen(screen)
        elseif screen.Name == "TalentScreen" then
          applied = rerollTalentScreen(screen)
        else
          error("Force reroll source changed")
        end
        if not applied then failNoPlanAfterSpend(screen, button, operation) end
        if source.ObjectId == nil or source.ObjectId == -1 then
          syntheticSpent[screen] = number(syntheticSpent[screen]) + RerollCosts.ReuseIncrement
        end
      end)
    end

    surfaceShopCallback = function(screen, button)
      runReroll(screen, button, function(operation)
        if type(screen) ~= "table" or screen.Name ~= "SurfaceShop"
            or type(button) ~= "table"
            or button.RerollFunctionName ~= surfaceShopCallbackName
            or currentNamedScreen("SurfaceShop") ~= screen then
          error("Force reroll source changed")
        end
        if not rerollSurfaceShop(screen) then failNoPlanAfterSpend(screen, button, operation) end
      end)
    end

    nemesisTradeCallback = function(screen, button)
      local pending = pendingRerollOwners[button]
      local owner = pending and pending.nemesisTradeOwner
        or type(screen) == "table" and nemesisTradeScreens[screen] or nil
      runReroll(screen, button, function(operation)
        if type(screen) ~= "table" or screen.Name ~= "TradeScreen"
            or type(button) ~= "table"
            or button.RerollFunctionName ~= nemesisTradeCallbackName
            or type(owner) ~= "table"
            or owner.source ~= screen.Source
            or owner.args ~= screen.Args
            or owner.run ~= CurrentRun then
          error("Nemesis trade reroll owner changed after native spend")
        end

        local plan = changedNemesisTradePlan(
          owner, screen.ChosenGiveOption, screen.ChosenGetOption
        )
        if plan == nil then
          operation.rollback(function() return rollbackPanelSpend(screen, button, operation.retainedRerollCurrency) end)
          error("Force reroll pool has no changed eligible candidates")
        end
        owner.operation.enter()
        CloseTradeScreen(screen, button)
        owner.nextPlan = plan
      end)
    end

    local function attemptPanelReroll(original, screen, button, ...)
      if not M.desiredFeatures.forceEnableRerolls then return original(screen, button, ...) end
      if M.terminalActionUnknown then
        pcall(clearRerollControl, screen, true)
        return
      end
      if type(button) == "table"
          and button.RerollFunctionName == nemesisTradeCallbackName then
        local owner = type(screen) == "table" and nemesisTradeScreens[screen] or nil
        if type(owner) ~= "table"
            or owner.source ~= screen.Source
            or owner.args ~= screen.Args
            or owner.run ~= CurrentRun
            or currentNamedScreen("TradeScreen") ~= screen then
          clearRerollControl(screen, true)
          return
        end
      end

      local rerollFunctionName = type(button) == "table" and button.RerollFunctionName or nil
      local trainerOwnedCallback = rerollFunctionName == callbackName
        or rerollFunctionName == seleneCallbackName
        or rerollFunctionName == surfaceShopCallbackName
        or rerollFunctionName == nemesisTradeCallbackName
      -- Native acceptance reads the cost now, then dispatches the callback
      -- after a wait. Live eligibility and teardown may change the UI button
      -- in between; keep this action's data and source references intact.
      if type(button) == "table" then button = shallowCopy(button) end
      if trainerOwnedCallback then
        pendingRerollOwners[button] = {
          owner = nativeOperations.owner(),
          spend = M.rerollCurrency.pendingSpend(),
          nemesisTradeOwner = nemesisTradeScreens[screen],
        }
      end

      -- Hades II 1.143476 AttemptPanelReroll and both presentation owners
      -- yield through wait(). Keep that game coroutine outside protected
      -- Trainer calls; classify only our callback after the native spend.
      local result = original(screen, button, ...)
      if trainerOwnedCallback then
        pendingRerollOwners[button] = nil
        releaseUnusedCallbacks()
      end
      return result
    end

    local function install()
      requireFunctions("Force Enable Rerolls", {
        "HeroHasTrait", "OpenUpgradeChoiceMenu", "CreateBoonLootButtons",
        "AttemptPanelReroll", "RerollBoonLoot", "DestroyBoonLootButtons",
      })
      if _G[callbackName] ~= nil and _G[callbackName] ~= callback then
        error("Force Enable Rerolls callback name is already owned")
      end
      if _G[seleneCallbackName] ~= nil and _G[seleneCallbackName] ~= seleneCallback then
        error("Force Enable Rerolls Selene callback name is already owned")
      end
      if _G[surfaceShopCallbackName] ~= nil
          and _G[surfaceShopCallbackName] ~= surfaceShopCallback then
        error("Force Enable Rerolls SurfaceShop callback name is already owned")
      end
      if _G[nemesisTradeCallbackName] ~= nil
          and _G[nemesisTradeCallbackName] ~= nemesisTradeCallback then
        error("Force Enable Rerolls Nemesis trade callback name is already owned")
      end
      callbacksInstalled = true
      _G[callbackName] = callback
      if seleneSupported() then
        _G[seleneCallbackName] = seleneCallback
        patchRerollScreenData("SpellScreen")
        patchRerollScreenData("TalentScreen")
      end
      if surfaceShopSupported() then
        _G[surfaceShopCallbackName] = surfaceShopCallback
        patchRerollScreenData("SurfaceShop")
      end
      if nemesisTradeSupported() then
        _G[nemesisTradeCallbackName] = nemesisTradeCallback
        patchRerollScreenData("TradeScreen")
      end

      if doorSupported() then
        if not owns("HasHeroTraitValue") then nativeDoorCapability = HasHeroTraitValue end
        installHook("HasHeroTraitValue", function(original, propertyName, ...)
          if propertyName == "AllowDoorReroll"
              and M.desiredFeatures.forceEnableRerolls then
            return forcedDoorCapability
          end
          return original(propertyName, ...)
        end)

        installHook("AssignRoomToExitDoor", function(original, door, room, ...)
          local result = original(door, room, ...)
          if M.desiredFeatures.forceEnableRerolls then
            if not configureDoorOwner(door) then
              setDoorRerollCapability(door, nativeDoorEligible(door))
            end
          end
          return result
        end)
      end

      installHook("HeroHasTrait", function(original, name, ...)
        if name == "PanelRerollMetaUpgrade" and M.desiredFeatures.forceEnableRerolls then
          if storePanelDepth > 0 then return true end
          local screen = currentScreen()
          if screen ~= nil and owner(screen.Source) ~= nil then return true end
        end
        return original(name, ...)
      end)

      if storePanelSupported() then
        installHook("UpdateStoreReroll", function(original, screen, options, rerollFunctionName, ...)
          if not M.desiredFeatures.forceEnableRerolls then
            return original(screen, options, rerollFunctionName, ...)
          end
          storePanelDepth = storePanelDepth + 1
          local ok, result = pcall(original, screen, options, rerollFunctionName, ...)
          storePanelDepth = storePanelDepth - 1
          if not ok then error(result) end
          return result
        end)
      end

      if surfaceShopSupported() then
        installHook("CreateSurfaceShopButtons", function(original, screen, ...)
          local result = original(screen, ...)
          if M.desiredFeatures.forceEnableRerolls then configureSurfaceShop(screen) end
          return result
        end)
        installHook("HandleSurfaceShopAction", function(original, screen, button, ...)
          local result = original(screen, button, ...)
          if M.desiredFeatures.forceEnableRerolls
              and currentNamedScreen("SurfaceShop") == screen then
            configureSurfaceShop(screen)
          end
          return result
        end)
      end

      if nemesisTradeSupported() then
        installHook("NemesisTradeChoice", function(original, source, args, screen, ...)
          local family = M.desiredFeatures.forceEnableRerolls
            and source and source.Name == "NPC_Nemesis_01" and nemesisTradeFamily(args) or nil
          if family == nil then return original(source, args, screen, ...) end

          local copiedArgs = DeepCopyTable(args)
          local owner = {
            source = source,
            args = copiedArgs,
            run = CurrentRun,
          }
          nemesisTradeArgs[copiedArgs] = owner
          local extraArgs = table.pack(...)
          local ok, result = nativeOperations.run(nil, "completed", function(operation)
            owner.operation = operation
            local nativeOk, result = pcall(original, source, copiedArgs, screen, table.unpack(extraArgs, 1, extraArgs.n))
            if nativeOk and source.Accepted and owner.finalPlan ~= nil then
              copiedArgs.ChosenGiveOption = owner.finalPlan.give
              copiedArgs.ChosenGetOption = owner.finalPlan.get
            end
            nemesisTradeArgs[copiedArgs] = nil
            if not nativeOk then error(result) end
            return result
          end)
          if not ok then
            local tradeScreen = currentNamedScreen("TradeScreen")
            if nemesisTradeScreens[tradeScreen] ~= owner then tradeScreen = nil end
            reportRerollFailure(tradeScreen, result)
            error(result)
          end
          return result
        end)

        installHook("OpenTradeScreen", function(original, source, args, giveOption, getOption, ...)
          local owner = M.desiredFeatures.forceEnableRerolls
            and type(args) == "table" and nemesisTradeArgs[args] or nil
          if type(owner) ~= "table" or owner.source ~= source or owner.run ~= CurrentRun then
            return original(source, args, giveOption, getOption, ...)
          end

          local currentGive = DeepCopyTable(giveOption)
          local currentGet = DeepCopyTable(getOption)
          while true do
            owner.nextPlan = nil
            local ok, result = pcall(original, source, args, currentGive, currentGet, ...)
            if not ok then error(result) end
            local nextPlan = owner.nextPlan
            if nextPlan == nil then
              owner.finalPlan = { give = currentGive, get = currentGet }
              return result
            end
            currentGive = nextPlan.give
            currentGet = nextPlan.get
          end
        end)

        runtimeState.modalReceipts.setRerollInput(function(original, screen, ...)
          if M.desiredFeatures.forceEnableRerolls
              and type(screen) == "table" and screen.Name == "TradeScreen"
              and nemesisTradeArgs[screen.Args] ~= nil then
            configureNemesisTrade(screen)
          end
          local result = original(screen, ...)
          nemesisTradeScreens[screen] = nil
          return result
        end)
      end

      installHook("OpenUpgradeChoiceMenu", function(original, source, ...)
        local kind = M.desiredFeatures.forceEnableRerolls and owner(source) or nil
        if kind == nil then return original(source, ...) end
        if forcedSources[source] == nil then
          forcedSources[source] = { value = source.BlockReroll }
        end
        source.BlockReroll = nil
        local ok, result = pcall(original, source, ...)
        local saved = forcedSources[source]
        if saved ~= nil then
          source.BlockReroll = saved.value
          forcedSources[source] = nil
        end
        if not ok then error(result) end
        return result
      end)

      installHook("CreateBoonLootButtons", function(original, screen, source, reroll, args, ...)
        -- OpenUpgradeChoiceMenu stores its native presentation group on the
        -- screen. NPC reroll callbacks lack the original opening args; retain
        -- that owner context when rebuilding choices above narrative artwork.
        if args == nil and type(screen) == "table" and screen.ButtonGroupName ~= nil then
          args = { ButtonGroupName = screen.ButtonGroupName }
        end
        local result = original(screen, source, reroll, args, ...)
        if M.desiredFeatures.forceEnableRerolls then configure(screen, source) end
        return result
      end)

      if seleneSupported() then
        installHook("CreateSpellButtons", function(original, screen, ...)
          local result = original(screen, ...)
          if M.desiredFeatures.forceEnableRerolls then configureSelene(screen) end
          return result
        end)
        installHook("UpdateTalentButtons", function(original, screen, ...)
          local result = original(screen, ...)
          if M.desiredFeatures.forceEnableRerolls then configureSelene(screen) end
          return result
        end)
      end

      local screen = currentScreen()
      if screen ~= nil then configure(screen, screen.Source) end
      local spellScreen = currentNamedScreen("SpellScreen")
      if spellScreen ~= nil then configureSelene(spellScreen) end
      local talentScreen = currentNamedScreen("TalentScreen")
      if talentScreen ~= nil then configureSelene(talentScreen) end
      local surfaceScreen = currentNamedScreen("SurfaceShop")
      if surfaceScreen ~= nil then configureSurfaceShop(surfaceScreen) end
      if storePanelSupported() then updateCurrentStorePanels() end
      if doorSupported() then configureCurrentDoorOwners() end
    end

    local function release()
      if not callbacksInstalled then return end
      local hadStorePanelRuntime = owns("UpdateStoreReroll")
      local hadDoorRuntime = nativeDoorCapability ~= nil
        or owns("HasHeroTraitValue") or owns("AssignRoomToExitDoor")
      for source, saved in pairs(forcedSources) do
        source.BlockReroll = saved.value
        forcedSources[source] = nil
      end
      releaseHook("HandleSurfaceShopAction")
      releaseHook("CreateSurfaceShopButtons")
      runtimeState.modalReceipts.setRerollInput(nil)
      releaseHook("OpenTradeScreen")
      releaseHook("NemesisTradeChoice")
      releaseHook("UpdateTalentButtons")
      releaseHook("CreateSpellButtons")
      releaseHook("CreateBoonLootButtons")
      releaseHook("OpenUpgradeChoiceMenu")
      releaseHook("UpdateStoreReroll")
      releaseHook("HeroHasTrait")
      releaseHook("AssignRoomToExitDoor")
      releaseHook("HasHeroTraitValue")
      -- Retire our live buttons before releasing their handlers. An already
      -- accepted spend has its own copy and keeps its callback until it ends.
      for button, callback in pairs(forcedButtons) do
        if button.RerollFunctionName == callback and button.OnPressedFunctionName == "AttemptPanelReroll" then
          button.OnPressedFunctionName, button.RerollFunctionName = nil, nil
          button.Cost, button.Visible = -1, false
        end
        forcedButtons[button] = nil
      end
      storePanelDepth = 0
      callbacksInstalled = false
      releaseUnusedCallbacks()
      for args in pairs(nemesisTradeArgs) do nemesisTradeArgs[args] = nil end
      for screen in pairs(nemesisTradeScreens) do nemesisTradeScreens[screen] = nil end
      restoreRerollScreenData()
      if M.terminalActionUnknown then
        nativeDoorCapability = nil
        return
      end
      if hadDoorRuntime then restoreCurrentDoorOwners() end
      nativeDoorCapability = nil
      if hadStorePanelRuntime then updateCurrentStorePanels() end
      restoreCurrentSelene()
      restoreCurrentSurfaceShop()
      restoreCurrentNemesisTrade()
      restoreCurrentNative()
    end

    local function supported()
      local base = type(HeroHasTrait) == "function"
        and type(OpenUpgradeChoiceMenu) == "function"
        and type(CreateBoonLootButtons) == "function"
        and type(AttemptPanelReroll) == "function"
        and type(RerollBoonLoot) == "function"
        and type(DestroyBoonLootButtons) == "function"
      return base
        and (not selenePresent() or seleneSupported())
        and (not storePanelPresent() or storePanelSupported())
        and (not surfaceShopPresent() or surfaceShopSupported())
        and (not nemesisTradePresent() or nemesisTradeSupported())
        and (not doorPresent() or doorSupported())
    end

    local function active()
      if M.terminalActionUnknown or not supported() then return false end
      local seleneActive = not selenePresent()
        or (owns("CreateSpellButtons") and owns("UpdateTalentButtons")
          and _G[seleneCallbackName] == seleneCallback)
      local storePanelActive = not storePanelPresent() or owns("UpdateStoreReroll")
      local surfaceShopActive = not surfaceShopPresent()
        or (owns("CreateSurfaceShopButtons") and owns("HandleSurfaceShopAction")
          and _G[surfaceShopCallbackName] == surfaceShopCallback)
      local nemesisTradeActive = not nemesisTradePresent()
        or (owns("NemesisTradeChoice") and owns("OpenTradeScreen")
          and owns("HandleScreenInput") and owns("AttemptPanelReroll")
          and _G[nemesisTradeCallbackName] == nemesisTradeCallback)
      local doorActive = not doorPresent()
        or (owns("HasHeroTraitValue") and owns("AssignRoomToExitDoor"))
      return M.desiredFeatures.forceEnableRerolls
        and owns("HeroHasTrait") and owns("OpenUpgradeChoiceMenu")
        and owns("CreateBoonLootButtons") and _G[callbackName] == callback
        and seleneActive and storePanelActive and surfaceShopActive
        and nemesisTradeActive and doorActive
    end

    return {
      install = install, release = release, supported = supported,
      active = active, fixedPlan = fixedPlan, prepareFixedPlan = prepareFixedPlan,
      attemptPanelReroll = attemptPanelReroll,
    }
  end)()

  M.gardenMaturity = (function()
    local observed, token, serial = nil, nil, 0
    local function inspect()
      if type(CurrentHubRoom) ~= "table" or not M.runtimeOwners.heroAvailable()
          or type(GameState.GardenPlots) ~= "table" or type(GardenData) ~= "table"
          or type(MapState) ~= "table" or type(MapState.ActiveObstacles) ~= "table"
          or type(GardenData.Seeds) ~= "table"
          or not M.nativeFunctionsAvailable({ "GardenTimeTick", "GardenPlotTimeUpdatePresentation" }) then return nil end
      local plots = {}
      for id, plot in pairs(GameState.GardenPlots) do
        local seed = type(plot) == "table" and GardenData.Seeds[plot.SeedName] or nil
        local outcome = type(seed) == "table" and type(seed.RandomOutcomes) == "table"
          and seed.RandomOutcomes[plot.OutcomeKey] or nil
        if finite(id) and type(plot) == "table" and MapState.ActiveObstacles[id] == plot
            and plot.ObjectId == id and finite(plot.PlantId)
            and type(plot.SeedName) == "string" and type(outcome) == "table"
            and not plot.ReadyForHarvest and finite(plot.GrowTimeRemaining) and plot.GrowTimeRemaining > 0 then
          plots[#plots + 1] = { id = id, plot = plot, seed = plot.SeedName, outcome = plot.OutcomeKey,
            plantId = plot.PlantId, timesUsed = plot.TimesUsed }
        end
      end
      if #plots == 0 then return nil end
      table.sort(plots, function(left, right) return left.id < right.id end)
      return { session = SessionState, gameState = GameState, garden = GameState.GardenPlots,
        run = CurrentRun, hero = M.runtimeOwners.hero(), room = CurrentHubRoom, map = MapState, plots = plots }
    end
    local function same(left, right)
      if left == nil or right == nil then return false end
      for _, key in ipairs({ "session", "gameState", "garden", "run", "hero", "room", "map" }) do
        if left[key] ~= right[key] then return false end
      end
      if #left.plots ~= #right.plots then return false end
      for index, row in ipairs(left.plots) do
        local other = right.plots[index]
        for _, key in ipairs({ "id", "plot", "seed", "outcome", "plantId", "timesUsed" }) do
          if row[key] ~= other[key] then return false end
        end
      end
      return true
    end
    local function scopeToken()
      local current = inspect()
      if current == nil then observed, token = nil, nil; return nil end
      if not same(observed, current) then
        serial = serial + 1
        observed, token = current, M.traitInventoryGeneration .. ":garden:" .. tostring(serial)
      end
      return token
    end
    local function prepareGardenMaturity(params)
      local current = inspect()
      if type(params.scopeToken) ~= "string" or params.scopeToken ~= token
          or not same(observed, current) then error("hades2.garden.unavailable") end
      return current
    end
    local function mature(record, target)
      nativeOperations.run(record, "completed", function(operation)
        if not same(target, inspect()) then error("hades2.garden.unavailable") end
        for _, row in ipairs(target.plots) do
          operation.enter()
          -- GardenTimeTick owns the native maturity transition and its live
          -- presentation. One final tick avoids replaying every elapsed room
          -- and leaves crop identity/outcome and native harvesting intact.
          row.plot.GrowTimeRemaining = 1
          GardenTimeTick({ PlotId = row.id, Ticks = 1, UpdatePlotPresentation = true })
          if not row.plot.ReadyForHarvest or row.plot.GrowTimeRemaining > 0 then
            error("Native garden maturity did not complete")
          end
        end
      end)
    end
    return { scopeToken = scopeToken, prepare = prepareGardenMaturity, mature = mature }
  end)()

  local occurrenceTargets, occurrenceTargetOrder

  M.observationRetention.elementOrder = { "Fire", "Water", "Earth", "Air", "Aether" }
  function M.observationRetention.elementFingerprint(hero)
    local result, append = M.observationRetention.fingerprint()
    append(hero)
    append(type(hero) == "table" and hero.Elements or nil)
    append(TraitElementData)
    append(M.elementLocks)
    for _, element in ipairs(M.observationRetention.elementOrder) do
      local values = type(hero) == "table" and type(hero.Elements) == "table" and hero.Elements or nil
      append(element)
      append(values and values[element] or nil)
      append(type(TraitElementData) == "table" and TraitElementData[element] or nil)
      append(M.elementLocks[element])
    end
    return result
  end
  function M.observationRetention.buildElements(hero)
    local result = setmetatable({}, arrayMeta)
    local values = type(hero) == "table" and type(hero.Elements) == "table" and hero.Elements or {}
    for _, element in ipairs(M.observationRetention.elementOrder) do
      if values[element] ~= nil or (type(TraitElementData) == "table" and TraitElementData[element] ~= nil) then
        result[#result + 1] = {
          id = element, name = catalogs.elementNames[element] or element,
          count = number(values[element]), locked = M.elementLocks[element] ~= nil,
        }
      end
    end
    return result
  end

  function M.catalogProjection.snapshot(context)
    local boons, rewards = M.catalogProjection.boons(), M.catalogProjection.rewards(context)
    local rarityOrder = M.catalogProjection.rarityOrder()
    local occurrenceList = setmetatable({}, arrayMeta)
    if type(occurrenceTargets) == "table" and type(occurrenceTargetOrder) == "table" then
      for _, id in ipairs(occurrenceTargetOrder) do
        local definition = occurrenceTargets[id]
        if type(definition) == "table" then
          occurrenceList[#occurrenceList + 1] = {
            id = id,
            kind = definition.kind,
            sourceId = definition.sourceId,
          }
        end
      end
    end
    return {
      boons = boons,
      rewards = rewards,
      nativeRarityOrder = rarityOrder,
      occurrenceTargets = occurrenceList,
    }
  end

  function runtimeState.observedNumber(value)
    return finite(value) and value or jsonNull
  end

  local function state(includeCatalogs)
    if runtimeState.preferenceReplayDepth > 0 then return {} end
    local hero = CurrentRun and CurrentRun.Hero or {}
    local heroOwner = M.runtimeOwners.hero()
    local runOwner = M.runtimeOwners.run()
    local resourceOwner = M.runtimeOwners.resourceInventory()
    local observedNumber = runtimeState.observedNumber
    local resourceFingerprint = M.observationRetention.resourceFingerprint()
    local retainResources = M.observationRetention.retain("resources", resourceFingerprint)
    local list
    if not retainResources then list = M.catalogProjection.resources() end
    local catalogContext = M.catalogProjection.catalogContext()
    local catalog = includeCatalogs ~= false and M.catalogProjection.snapshot(catalogContext) or {}
    local support = statSupport()
    local statAvailable = statAvailableMap(support)
    local currentScene = sceneName()
    local availableMana = observedNumber(heroOwner and heroOwner.MaxMana)
    if heroOwner ~= nil and type(GetHeroMaxAvailableMana) == "function" then
      local ok, value = pcall(GetHeroMaxAvailableMana)
      availableMana = ok and observedNumber(value) or jsonNull
    end
    -- Native combat and resource reads define a missing balance as zero
    -- once their owner exists. A missing owner is not a zero balance.
    local armor = heroOwner and heroOwner.HealthBuffer
    if heroOwner ~= nil and armor == nil then armor = 0 end
    local money = resourceOwner and resourceOwner.resources.Money
    if resourceOwner ~= nil and money == nil then money = 0 end
    local featureSupportMap, activeFeatureMap, dormantFeatureMap = featureRuntimeMaps(hero)
    local spellChargeCost = nil
    if type(currentSpellRuntime) == "function" then
      local ok, _, _, _, cost = pcall(currentSpellRuntime)
      if ok and finite(cost) then spellChargeCost = cost end
    end
    local economySupported = type(AddResource) == "function" and type(SpendResource) == "function" and resourceCatalogReady()
    local activeMoney = not not (M.moneyMultiplierEnabled and owns("AddResource") and owns("SpendResource"))
    local activeResources = not not (M.resourceMultiplierEnabled and owns("AddResource") and owns("SpendResource"))
    featureSupportMap.infiniteMoney = economySupported and M.nativeFunctionsAvailable(M.moneySpendFunctions)
    activeFeatureMap.infiniteMoney = not not (M.infiniteMoney and owns("SpendResource"))
    if M.desiredFeatures.infiniteMoney and not activeFeatureMap.infiniteMoney then dormantFeatureMap.infiniteMoney = true end
    featureSupportMap.infiniteRerolls = M.rerollCurrency.supported()
    activeFeatureMap.infiniteRerolls = not not (M.infiniteRerolls and owns("AttemptPanelReroll") and owns("AttemptReroll") and M.runtimeOwners.rerollsAvailable())
    if M.desiredFeatures.infiniteRerolls and not activeFeatureMap.infiniteRerolls then dormantFeatureMap.infiniteRerolls = true end
    featureSupportMap.moneyMultiplierEnabled = economySupported
    featureSupportMap.resourceMultiplierEnabled = economySupported
    activeFeatureMap.moneyMultiplierEnabled = activeMoney
    activeFeatureMap.resourceMultiplierEnabled = activeResources
    if M.desiredFeatures.moneyMultiplierEnabled and economySupported and not activeMoney then dormantFeatureMap.moneyMultiplierEnabled = true end
    if M.desiredFeatures.resourceMultiplierEnabled and economySupported and not activeResources then dormantFeatureMap.resourceMultiplierEnabled = true end
    local traitOwner = M.runtimeOwners.traitInventory()
    local roomOwner = M.runtimeOwners.roomContext()
    local rewardOwner = M.runtimeOwners.rewardContext()
    local runHeroOwner = M.runtimeOwners.runHero()
    local sellTraitsFunctions = {
      "OpenSellTraitMenu", "AreScreensActive", "HandleScreenInput", "thread", "DeepCopyTable",
      "AltAspectRatioFramesHide", "OnScreenCloseStarted", "SetAnimation", "UseableOff",
      "CloseScreen", "GetAllIds", "OnScreenCloseFinished", "ShowCombatUI", "SetPlayerVulnerable",
    }
    local specialChoiceFunctions = {
      "AreScreensActive", "HandleScreenInput", "OpenUpgradeChoiceMenu", "ShallowCopyTable", "DeepCopyTable",
      "IsGameStateEligible", "RemoveRandomValue", "RandomSynchronize", "thread",
    }
    local chaosPairFunctions = {
      "GetEligibleTransformingTrait", "GetProcessedTraitData", "AddTraitToHero",
    }
    local canSellTraits = traitOwner ~= nil and M.nativeFunctionsAvailable(sellTraitsFunctions)
      and type(ScreenData) == "table" and type(ScreenData.SellTraits) == "table"
    local canOpenSpecialChoice = runHeroOwner ~= nil and M.nativeFunctionsAvailable(specialChoiceFunctions)
      and type(EnemyData) == "table" and type(PresetEventArgs) == "table" and type(TraitData) == "table"
    local chaosSource = type(LootData) == "table" and LootData.TrialUpgrade or nil
    local canAcquireChaosPair = runHeroOwner ~= nil and M.nativeFunctionsAvailable(chaosPairFunctions)
      and type(chaosSource) == "table" and not not chaosSource.TransformingTraits
    -- Current-run trait/buff inventory: live runtime truth, never the catalog
    -- and never desired state. Fingerprints inspect only native inputs; the
    -- expensive capability/presentation projection runs only when that domain
    -- actually changed or the current boundary requires a full snapshot.
    local retainTraits = M.observationRetention.retain(
      "currentRunTraits", traitManagement.observationFingerprint()
    )
    local traitList, traitListReason
    if retainTraits then
      traitList = nil
      traitListReason = traitOwner == nil and "noTraitOwner" or nil
    else
      traitList, traitListReason = traitManagement.currentRunTraits()
    end
    local retainElements = M.observationRetention.retain(
      "elements", M.observationRetention.elementFingerprint(hero)
    )
    local elementList
    if not retainElements then elementList = M.observationRetention.buildElements(hero) end
    local runCount = 0
    if type(GameState.RunHistory) == "table" then runCount = #GameState.RunHistory + (type(CurrentRun) == "table" and 1 or 0) end
    local statsState = {}
    for _, stat in ipairs(statOrder or {}) do statsState[stat] = statState(stat, hero, support) end
    -- Session display readiness is distinct from native operation ownership.
    -- Editable commands independently expose the owner-specific capabilities.
    local sceneOperational = currentScene == "crossroads"
      or (currentScene == "run" and M.runtimeOwners.heroAvailable())
    local gardenScopeToken = M.gardenMaturity.scopeToken()
    local facilityOptions, facilityReason, facilityChoices = runtimeState.roomGeneration.observeFacilities()
    return {
      status = sceneOperational and "ready" or "waiting", scene = currentScene,
      capabilities = {
        -- Desired feature state can be accepted as soon as the Lua runtime is
        -- loaded. Individual owners decide whether their controls are usable;
        -- session-safe hooks can arm while Hero-owned state remains dormant.
        setFeature = true,
        traitInventory = traitOwner ~= nil,
        traitMutation = traitOwner ~= nil,
        roomContext = roomOwner ~= nil,
        sellTraits = canSellTraits,
        specialChoice = canOpenSpecialChoice,
        acquireExactReward = runHeroOwner ~= nil,
        acquireChaosPair = canAcquireChaosPair,
        setHealth = M.runtimeOwners.healthAvailable(),
        setMana = M.runtimeOwners.manaAvailable() and type(UpdateWeaponMana) == "function"
          and type(UpdateManaMeterUI) == "function",
        setPrimedMana = M.runtimeOwners.vitalAvailable("primedMana") and finite(availableMana),
        setArmor = M.runtimeOwners.heroAvailable(),
        setRerolls = M.runtimeOwners.rerollsAvailable() and type(UpdateRerollUI) == "function"
          and type(ShowRerollUI) == "function",
        setSpellCharge = M.runtimeOwners.heroAvailable(),
        setBiomeTime = M.runtimeOwners.heroAvailable() and type(CurrentRun) == "table"
          and CurrentRun.ActiveBiomeTimer == true and finite(CurrentRun.BiomeTime),
        matureGarden = gardenScopeToken ~= nil,
        setResource = resourceReady(),
        spawnReward = rewardOwner ~= nil, setStats = anyAvailableStat(statAvailable),
        setElements = M.runtimeOwners.elementsAvailable(),
        worldActions = worldActions ~= nil and worldActions.available(),
        hotBackup = true, hotRestore = false,
      },
      metricOwnerScope = M.metricOwnerScope.snapshot(),
      featureSupport = featureSupportMap,
      gardenScopeToken = gardenScopeToken or jsonNull,
      desiredFeatures = shallowCopy(M.desiredFeatures),
      activeFeatures = activeFeatureMap,
      dormantFeatures = dormantFeatureMap,
      invincibility = M.desiredFeatures.invincibility, infiniteHealth = M.desiredFeatures.infiniteHealth,
      infiniteMana = M.desiredFeatures.infiniteMana,
      infiniteMoney = M.desiredFeatures.infiniteMoney, infiniteRerolls = M.desiredFeatures.infiniteRerolls,
      instantCastCooldown = M.desiredFeatures.instantCastCooldown,
      hexAlwaysReady = M.desiredFeatures.hexAlwaysReady, infiniteAmmo = M.desiredFeatures.infiniteAmmo,
      autoMiniGames = M.desiredFeatures.autoMiniGames,
      boonRarityEnabled = M.desiredFeatures.boonRarityEnabled,
      boonRarity = { target = M.boonRarityTarget, multiplier = 100,
        forceLegendary = M.boonForceLegendary, forceDuo = M.boonForceDuo },
      -- Identity is current-run only. D00 proved `trait.Id` is assigned by
      -- GetTraitUniqueId and is NOT stable across run reload or restart, so the
      -- payload says so rather than implying a durable identifier.
      currentRunTraits = traitList,
      currentRunTraitIdentityScope = "currentRunInstance",
      currentRunTraitIdentityPersistent = false,
      currentRunTraitsReason = traitListReason == nil and jsonNull or traitListReason,
      worldActions = worldActions ~= nil and worldActions.observe(includeCatalogs ~= false) or jsonNull,
      damageMultiplier = M.damageMultiplier, damageMultiplierLocked = M.damageMultiplierLocked,
      moneyMultiplier = M.moneyMultiplier, moneyMultiplierEnabled = M.desiredFeatures.moneyMultiplierEnabled,
      resourceMultiplier = M.resourceMultiplier, resourceMultiplierEnabled = M.desiredFeatures.resourceMultiplierEnabled,
      health = observedNumber(heroOwner and heroOwner.Health), maxHealth = observedNumber(heroOwner and heroOwner.MaxHealth),
      healthLocked = M.vitalLocks.health ~= nil,
      mana = observedNumber(heroOwner and heroOwner.Mana), maxMana = observedNumber(heroOwner and heroOwner.MaxMana),
      manaLocked = M.vitalLocks.mana ~= nil,
      availableMana = availableMana, totalMaxMana = observedNumber(heroOwner and heroOwner.MaxMana),
      primedMana = heroOwner and finite(heroOwner.MaxMana) and finite(availableMana)
        and type(GetHeroMaxAvailableMana) == "function" and math.max(0, heroOwner.MaxMana - availableMana) or jsonNull,
      primedManaLocked = M.vitalLocks.primedMana ~= nil,
      armor = observedNumber(armor), armorLocked = M.vitalLocks.armor ~= nil,
      spellCharge = observedNumber(heroOwner and runOwner.SpellCharge), spellChargeCost = observedNumber(spellChargeCost),
      biomeTime = (type(CurrentRun) == "table" and CurrentRun.ActiveBiomeTimer and finite(CurrentRun.BiomeTime))
        and CurrentRun.BiomeTime or jsonNull,
      biomeTimeLocked = M.biomeTimerFrozen,
      money = observedNumber(money), moneyLocked = M.resourceLocks.Money ~= nil,
      rerolls = observedNumber(runOwner and runOwner.NumRerolls), rerollsLocked = M.rerollsLock ~= nil,
      -- Private resident receipt of the durable lock targets. These tables
      -- represent intent even when their native owners are not yet mounted.
      residentDesiredLocks = {
        statLocks = M.statLocks, vitalLocks = M.vitalLocks,
        resourceLocks = M.resourceLocks, elementLocks = M.elementLocks,
        rerollsLock = M.rerollsLock == nil and jsonNull or M.rerollsLock,
      },
      gatheringProbabilities = runtimeState.roomGeneration.snapshot(),
      chaosGateProbability = M.chaosGateProbability == nil and jsonNull or M.chaosGateProbability,
      gatheringTargets = runtimeState.roomGeneration.observe(),
      chaosGateTarget = runtimeState.roomGeneration.observeChaos(),
      facilityOptions = facilityOptions,
      facilityChoices = facilityChoices,
      facilityReason = facilityReason == nil and jsonNull or facilityReason,
      runCount = runCount, elements = elementList,
      statSupport = support, statAvailable = statAvailable, stats = statsState,
      catalogRevision = catalogContext.revision,
      resources = list, boons = catalog.boons, rewards = catalog.rewards,
      nativeRarityOrder = catalog.nativeRarityOrder,
      occurrenceTargets = catalog.occurrenceTargets,
      lastAction = actionLedger.latestReceipt() or jsonNull,
      runtimeOutcomeUnknown = not not M.terminalActionUnknown,
      featureErrors = M.featureErrors,
      runtimeDiagnostics = {
        revision = M.revision, heroObjectId = hero.ObjectId or jsonNull, runCount = runCount,
        guardInstalled = not not (M.guardWrapper and UpdateTimers == M.guardWrapper),
        castHook = owns("SetEffectProperty") and owns("SetWeaponProperty"), castRuntime = M.castControl.diagnostics(),
        hexRuntime = M.hexSpend.observation(),
        miniGameHooks = { fishing = owns("WaitForFishingInput"), exorcism = owns("ExorcismSequence") },
        boonRarityHooks = { options = owns("SetTraitsOnLoot") },
        nextOccurrenceHooks = {
          room = owns("ChooseNextRoomData") and owns("IsRoomForced")
            and owns("StartRoom") and owns("GetRandomValue"),
          encounter = owns("ChooseEncounter") and owns("IsEncounterForced")
            and owns("GetRandomValue"),
        },
        nextOccurrenceToken = M.nextOccurrenceToken or jsonNull,
        nextOccurrenceDecision = M.occurrenceRouting and M.occurrenceRouting.decision or jsonNull,
        lastConsumedNextOccurrenceToken = M.lastConsumedNextOccurrenceToken or jsonNull,
      },
    }
  end
  local function ensureHeroDamageRouter()
    requireFunctions("hero damage routing", { "Damage" })
    if owns("Damage") then return end
    installHook("Damage", function(original, victim, triggerArgs)
      local hero = M.runtimeOwners.hero()
      if hero ~= nil and victim == hero then
        if invincibilityProtection.protects(victim) then
          -- OnHit increments Hero.Hits before it reaches Damage(). Restore the
          -- pre-Invincibility baseline before skipping the vanilla damage pipeline.
          invincibilityProtection.restoreHits(victim)
          -- Stop at the outer Lua damage entry. This skips armor loss, hit-stun,
          -- knockback and normal hostile on-hit processing inside Damage().
          return nil
        end
        local routedArgs = triggerArgs
        if M.statTargets.enemyDamage ~= nil and type(triggerArgs) == "table" and finite(triggerArgs.DamageAmount) then
          local attackerId = triggerArgs.AttackerId
          if attackerId == nil and type(triggerArgs.AttackerTable) == "table" then attackerId = triggerArgs.AttackerTable.ObjectId end
          -- Only scale damage that can be attributed to something other than
          -- the hero. Self-damage / sacrifices retain their native semantics.
          if attackerId ~= nil and attackerId ~= hero.ObjectId then
            routedArgs = {}
            for key, value in pairs(triggerArgs) do routedArgs[key] = value end
            routedArgs.DamageAmount = math.max(0, triggerArgs.DamageAmount * M.statTargets.enemyDamage / 100)
          end
        end
        if M.infiniteHealth and type(routedArgs) == "table" and finite(victim.Health) then
          -- Preserve the normal hit pipeline while preventing the final health
          -- value from dropping below the pre-hit value. Health buffers/armor
          -- and hit presentations remain owned by the game.
          local previousMin = routedArgs.MinHealth
          local floor = victim.Health
          if previousMin == nil or (finite(previousMin) and previousMin < floor) then routedArgs.MinHealth = floor end
          local result = original(victim, routedArgs)
          routedArgs.MinHealth = previousMin
          return result
        end
        return original(victim, routedArgs)
      end
      return original(victim, triggerArgs)
    end)
  end
  invincibilityProtection = (function()
    -- Engine effects and impact forces precede Lua Damage, even for attacks
    -- with no damage. Block only verified hostile payloads on the current Hero;
    -- enemy enhancements, player skills/curses and scripted transformations
    -- retain their native owners. See #448's target-build coverage inventory.
    local blockedEffects = {
      "HecatePolymorphStun", "MiasmaSlow", "StasisStun", "EliteManaDrain",
      "HeroOnHitStun", "OnHitStun", "EliteAttributeStun", "Rooted",
      "KnockbackGrip", "MeleeAttackVictimGrip", "ScreamerSlow", "VacuumSlow",
      "LavaSlow", "ChillEffect", "ChillStatueEffect", "MatiHypnosisSlow",
      "WebSlow", "GhostWallHalt", "Inked",
    }
    local required = {
      "Damage", "SetUnitInvulnerable", "SetUnitVulnerable",
      "AddEffectBlock", "RemoveEffectBlock", "ClearEffect",
      "AddPlayerImmuneToForce", "RemovePlayerImmuneToForce", "SetThingProperty",
      "GetPlayerGameplayElapsedTimeMultiplier", "SetupHeroObject",
    }
    local owner
    local function supported()
      for _, name in ipairs(required) do if type(_G[name]) ~= "function" then return false end end
      local native = __MGTHadesNativeV1
      return type(native) == "table" and native.abi == 1 and type(native.snapshotEffectBlocks) == "function"
        and type(native.unitIdentity) == "function"
    end
    local function identity(record)
      local ok, token, message = pcall(record.native.unitIdentity, record.objectId)
      if not ok or message ~= nil then
        message = not ok and token or message
        if record.phase ~= "sampling" then message = nativeOperations.taint(message) end
        error(message)
      end
      return token
    end
    local function sameFrame(record)
      return record.session == SessionState and record.run == CurrentRun
        and record.room == (CurrentRun and CurrentRun.CurrentRoom)
        and record.hero == (CurrentRun and CurrentRun.Hero)
        and record.hero.ObjectId == record.objectId
    end
    local function current(record)
      return owner == record and record.intercepting and sameFrame(record)
    end
    local function protects(hero)
      -- Installed feature state is a projection. Callback authority belongs to
      -- this generation, including the Damage router and automatic Hits upkeep.
      return owner ~= nil and owner.published and owner.hero == hero and current(owner)
    end
    local function restoreHits(hero)
      if protects(hero) then hero.Hits = owner.hitBaseline end
    end
    local function active(hero)
      return owner ~= nil and owner.published and owner.phase == "protected" and owner.hero == hero and current(owner)
        and identity(owner) == owner.unitToken
        and type(hero.InvulnerableFlags) == "table" and hero.InvulnerableFlags[trainerInvincibilityFlag]
        and type(hero.ImmuneToForceFlags) == "table" and hero.ImmuneToForceFlags[trainerInvincibilityFlag]
        and hero.InvulnerableFlags == owner.invulnerableFlags and hero.ImmuneToForceFlags == owner.forceFlags
        and owns("AddEffectBlock") and owns("RemoveEffectBlock") and owns("SetupHeroObject")
        and owns("GetPlayerGameplayElapsedTimeMultiplier")
    end
    local function mutation(work)
      local ok, message = nativeOperations.run(nil, "completed", work)
      if not ok then error(message) end
    end
    local function enter(record, operation)
      if not current(record) or identity(record) ~= record.unitToken
          or record.phase ~= "releasing" and (record.hero.InvulnerableFlags ~= record.invulnerableFlags
            or record.hero.ImmuneToForceFlags ~= record.forceFlags)
          or not owns("AddEffectBlock") or not owns("RemoveEffectBlock") or not owns("SetupHeroObject") then
        error("Invincibility owner changed before native mutation")
      end
      operation.enter()
    end
    local function refreshPlayerTime(record, operation)
      record.timeArgs.Value = GetPlayerGameplayElapsedTimeMultiplier()
      enter(record, operation)
      SetThingProperty(record.timeArgs)
    end
    local function releaseHooks()
      releaseHook("AddEffectBlock")
      releaseHook("RemoveEffectBlock")
      releaseHook("SetupHeroObject")
      releaseHook("GetPlayerGameplayElapsedTimeMultiplier")
    end
    local function restoreProtection(previous)
      if M.terminalActionUnknown or previous.phase == "sampling" then return end
      if not owns("AddEffectBlock") or not owns("RemoveEffectBlock") then
        error(nativeOperations.taint("Native effect-block tracking was replaced"))
      end
      -- A room/setup generation is part of identity: the allocator may reuse
      -- both ObjectId and Unit*. Never tear an old lease down against that unit.
      local sameUnit = sameFrame(previous) and identity(previous) == previous.unitToken
      if sameUnit then
        mutation(function(operation)
          previous.phase = "releasing"
          for _, slot in ipairs(previous.slots) do
            enter(previous, operation)
            if slot.present then previous.add(slot.args) else previous.remove(slot.args) end
            slot.held = false
          end
          if previous.invulnerabilityAcquired then
            if previous.hero.InvulnerableFlags == previous.invulnerableFlags then
              enter(previous, operation)
              SetUnitVulnerable(previous.hero, trainerInvincibilityFlag)
            else previous.invulnerableFlags[trainerInvincibilityFlag] = nil end
          end
          if previous.forceAcquired then
            enter(previous, operation)
            previous.forceFlags[trainerInvincibilityFlag] = previous.forceBaseline
            if previous.hero.ImmuneToForceFlags == previous.forceFlags and next(previous.forceFlags) == nil then
              SetThingProperty(previous.forceArgs)
            end
          end
          releaseHook("GetPlayerGameplayElapsedTimeMultiplier")
          refreshPlayerTime(previous, operation)
        end)
        restoreHits(previous.hero)
      else
        -- Only the captured Lua records survive their native unit's lifetime.
        -- Clearing them does not address the replacement unit or its new flags.
        if previous.invulnerabilityAcquired then
          previous.invulnerableFlags[trainerInvincibilityFlag] = nil
        end
        if previous.forceAcquired then previous.forceFlags[trainerInvincibilityFlag] = previous.forceBaseline end
      end
    end
    local function release()
      if owner == nil then return end
      local ok, message = pcall(restoreProtection, owner)
      releaseHooks()
      owner = nil
      if not ok then error(message, 0) end
    end
    local function install(hero)
      requireFunctions("invincibility", required)
      if owner ~= nil and active(hero) then return end
      if owner ~= nil then release() end
      if not supported() then error("Unsupported invincibility: native effect-block query unavailable") end
      if type(hero.ImmuneToForceFlags) ~= "table" or type(hero.InvulnerableFlags) ~= "table" then
        error("Unsupported invincibility: native protection flags unavailable")
      end
      local record = { hero = hero, objectId = hero.ObjectId, session = SessionState,
        run = CurrentRun, room = CurrentRun.CurrentRoom, native = __MGTHadesNativeV1,
        hitBaseline = false, published = false,
        slots = {}, names = {}, phase = "sampling", intercepting = true, unitToken = false,
        invulnerableFlags = false, forceFlags = false, forceBaseline = false,
        invulnerabilityAcquired = false, forceAcquired = false,
        add = AddEffectBlock, remove = RemoveEffectBlock,
        forceArgs = { DestinationId = hero.ObjectId, Property = "ImmuneToForce", Value = false },
        timeArgs = { DestinationId = hero.ObjectId, Property = "ElapsedTimeMultiplier",
          Value = 1, ValueChangeType = "Absolute", DataValue = false }, silent = { Silent = true } }
      record.unitToken = identity(record)
      if record.unitToken == nil then error("Unsupported invincibility: native Hero unavailable") end
      -- Preallocate the event slots before interception. Sampling updates must
      -- not allocate and trigger a nested finalizer that reverses event order.
      for _, name in ipairs(blockedEffects) do
        local slot = { name = name, seen = false, present = false, held = false,
          args = { Id = record.objectId, Name = name } }
        record.slots[#record.slots + 1] = slot
        record.names[name] = slot
      end
      local ok, message = nativeOperations.run(nil, "completed", function(operation)
        local installed, failure = pcall(function()
          owner = record
          local function tracked(args)
            return current(record) and type(args) == "table"
              and args.Id == record.objectId and type(args.Name) == "string"
              and not (tonumber(args.Delay) and tonumber(args.Delay) > 0)
              and not (tonumber(args.MaxInterval) and tonumber(args.MaxInterval) > 0)
              and record.names[args.Name]
          end
          -- The supported content uses synchronous scalar Id/Name calls. Other
          -- native shapes remain untouched; native scheduled actions cannot be
          -- represented by inventing a Lua timer or a reference count.
          installHook("AddEffectBlock", function(original, args, ...)
            local slot = tracked(args)
            if not slot then return original(args, ...) end
            -- Preserve normal game calls even if Trainer's own mutation trust is
            -- closed. Native calls precede the nonallocating last-intent update.
            local ok, result = pcall(original, args, ...)
            if not ok then
              if record.phase ~= "sampling" then result = nativeOperations.taint(result) end
              error(result)
            end
            slot.present, slot.seen = true, true
            return result
          end)
          installHook("RemoveEffectBlock", function(original, args, ...)
            -- All clears a separate native byte; it never clears named blocks.
            if type(args) == "table" and (args.All == true
                or type(args.All) == "string" and string.lower(args.All) == "true") then
              return original(args, ...)
            end
            local slot = tracked(args)
            if not slot then return original(args, ...) end
            local result = args
            if not slot.held then result = original(args, ...) end
            slot.present, slot.seen = false, true
            return result
          end)
          installHook("SetupHeroObject", function(original, ...)
            if M.terminalActionUnknown then
              -- Keep uncertain ownership evidence, but never apply that old lease
              -- to the Unit rebuilt by ordinary game setup, even with a reused ID.
              record.intercepting = false
              return original(...)
            end
            -- SetupHeroObject rebinds the same Lua Hero and resets its flag tables.
            -- Retire the old generation before any new unit setup is observed.
            releaseInvincibility()
            return original(...)
          end)
          local snapshot, message = record.native.snapshotEffectBlocks(record.objectId)
          if type(snapshot) ~= "table" then error(message or "Native effect-block snapshot unavailable") end
          if owner ~= record or not sameFrame(record) or identity(record) ~= record.unitToken
              or snapshot.unitToken ~= record.unitToken or snapshot.objectId ~= record.objectId
              or type(snapshot.blocked) ~= "table" or not owns("AddEffectBlock") or not owns("RemoveEffectBlock") then
            error("Hero changed while sampling native effect blocks")
          end
          for _, slot in ipairs(record.slots) do
            if not slot.seen then slot.present = not not snapshot.blocked[slot.name] end
          end
          -- Query table construction may run game finalizers. Capture the flag
          -- owners only after sampling, immediately before Trainer's first write.
          mutation(function(operation)
            -- nativeOperations allocates its frame/closures before invoking work;
            -- a finalizer there is still sampling and must enter the baseline.
            record.invulnerableFlags, record.forceFlags = hero.InvulnerableFlags, hero.ImmuneToForceFlags
            if type(record.invulnerableFlags) ~= "table" or type(record.forceFlags) ~= "table" then
              error("Hero protection flags changed while sampling")
            end
            record.hitBaseline = hero.Hits
            record.forceBaseline = record.forceFlags[trainerInvincibilityFlag]
            for _, slot in ipairs(record.slots) do
              enter(record, operation)
              record.phase = "protected"
              slot.held = true
              record.add(slot.args)
              enter(record, operation)
              ClearEffect(slot.args)
            end
            if not record.forceFlags[trainerInvincibilityFlag] then
              record.forceAcquired = true
              enter(record, operation)
              AddPlayerImmuneToForce(trainerInvincibilityFlag)
            end
            if not record.invulnerableFlags[trainerInvincibilityFlag] then
              record.invulnerabilityAcquired = true
              enter(record, operation)
              SetUnitInvulnerable(hero, trainerInvincibilityFlag, record.silent)
            end
            installHook("GetPlayerGameplayElapsedTimeMultiplier", function(original, ...)
              if not current(record)
                  or type(SessionState.PlayerGameplaySlows) ~= "table" then return original(...) end
              local result = 1
              for name, data in pairs(SessionState.PlayerGameplaySlows) do
                if name ~= "ChronosTimeSlow" then result = math.min(result, data.Amount) end
              end
              return result
            end)
            refreshPlayerTime(record, operation)
          end)
          record.published = true
        end)
        if not installed then
          if record.phase == "sampling" and not M.terminalActionUnknown then
            -- Sampling hooks only observe native membership. Before the first
            -- Trainer write, their removal proves this acquisition had no effect.
            operation.rollback(function()
              if owner ~= record then return false end
              releaseHooks()
              owner = nil
              return true
            end)
          end
          error(failure)
        end
      end, {})
      if not ok then error(message) end
    end
    return { install = install, release = release, supported = supported, active = active,
      protects = protects, restoreHits = restoreHits }
  end)()
  local function installInvincibility()
    local hero = CurrentRun.Hero
    invincibilityProtection.install(hero)
    ensureHeroDamageRouter()
    M.invincibility = true
  end
  local function installHealth()
    requireFunctions("infinite health", { "SacrificeHealth", "Damage" })
    ensureHeroDamageRouter()
    if not owns("SacrificeHealth") then
      installHook("SacrificeHealth", function(original, args)
        if M.infiniteHealth and args and args.DeductHealth then
          local protected = {}
          for key, value in pairs(args) do protected[key] = value end
          protected.DeductHealth = false
          return original(protected)
        end
        return original(args)
      end)
    end
    if not M.deathFlag then M.deathFlag = acquireFlag("BlockHeroDeath") end
    M.infiniteHealth = true
  end
  local function installEnemyDamageLock()
    requireFunctions("enemy damage multiplier", { "Damage" })
    if not finite(M.statTargets.enemyDamage) then return end
    ensureHeroDamageRouter()
    M.statRuntime.enemyDamage = true
  end
  forceCastAvailable = function()
    if not M.instantCastCooldown then return false end
    return M.castControl.apply()
  end
  currentSpellRuntime = function()
    local hero = M.runtimeOwners.hero()
    if hero == nil or type(hero.Traits) ~= "table"
        or type(GetWeaponData) ~= "function" or type(GetManaSpendCost) ~= "function" then return nil end
    for _, trait in ipairs(hero.Traits) do
      if type(trait) == "table" and trait.Slot == "Spell" and type(trait.PreEquipWeapons) == "table"
          and type(trait.PreEquipWeapons[1]) == "string" then
        local weaponName = trait.PreEquipWeapons[1]
        local okData, data = pcall(GetWeaponData, hero, weaponName)
        if okData and type(data) == "table" then
          local okCost, cost = pcall(GetManaSpendCost, data)
          if okCost and finite(cost) and cost > 0 then return trait, weaponName, data, cost end
        end
      end
    end
    return nil
  end
  -- SpellLogic.lua: do not replace the general reset paths. LaserHoldClear
  -- also owns polymorph, grab and encounter teardown; SpellMultiuseExpire
  -- intentionally expires a temporary leap charge. Moon Beam cleanup also
  -- disables its weapon and starts cooldown after a long native coroutine.
  -- No proven debit-only owner for those mixed paths; leave them native.
  M.hexSpend = (function()
    local common = { "SpellFire", "GetWeaponData", "GetManaSpendCost", "OnSpellFired",
      "notifyExistingWaiters", "UpdateSpellActiveStatus" }
    local potion = { "SpellPotion", "ClearEffect", "GetHeroTrait", "UpdateTraitNumber",
      "SpellReloadStarted", "GetTotalHeroTraitValue", "ManaDelta", "HasHeroTraitValue",
      "thread", "PotionExCast", "PotionRetaliate", "wait", "SpellPotionUsedPresentation",
      "round", "CalculateHealingMultiplier", "Heal", "GushMoney", "HeroHasTrait" }
    local function supported()
      return M.nativeFunctionsAvailable(common)
    end
    local function variantSupported(weaponName)
      if weaponName == "WeaponSpellPotion" then return M.nativeFunctionsAvailable(potion) end
      return weaponName == "WeaponSpellTransform" or weaponName == "WeaponSpellMeteor"
        or weaponName == "WeaponSpellSummon" or weaponName == "WeaponSpellPolymorph"
        or weaponName == "WeaponSpellTimeSlow" or weaponName == "WeaponSpellLeap"
    end
    local function eligible(weaponData)
      local trait, weaponName, _, cost = currentSpellRuntime()
      if not M.hexAlwaysReady or trait == nil or weaponData.Name ~= weaponName
          or not variantSupported(weaponName) or not finite(CurrentRun.SpellCharge) or CurrentRun.SpellCharge < cost
          or (trait.RemainingUses ~= nil and trait.RemainingUses <= 0) then return nil end
      return trait
    end
    local function observation()
      local trait, weaponName, _, cost = currentSpellRuntime()
      if trait == nil then return { ready = false, reason = "noSpell" } end
      return { ready = finite(CurrentRun.SpellCharge) and CurrentRun.SpellCharge >= cost, weapon = weaponName, cost = cost,
        charge = CurrentRun.SpellCharge,
        reason = not variantSupported(weaponName) and "unprovenDebitOwner" or nil }
    end
    local function active()
      local _, weaponName = currentSpellRuntime()
      return M.hexAlwaysReady and weaponName ~= nil and finite(CurrentRun.SpellCharge) and variantSupported(weaponName)
        and owns("SpellFire")
        and (weaponName ~= "WeaponSpellPotion" or owns("SpellPotion"))
    end
    local function install()
      requireFunctions("non-consuming Hex", common)
      if not owns("SpellFire") then
        installHook("SpellFire", function(original, owner, weaponData, ...)
          if not eligible(weaponData) then return original(owner, weaponData, ...) end
          -- Keep the successful fire reactions and waiter notification. There
          -- is no cooldown transition, so neither disable the weapon nor
          -- activate unready UI/cooldown buffs.
          OnSpellFired()
          notifyExistingWaiters(weaponData.Name .. "Fire")
          UpdateSpellActiveStatus()
        end)
      end
      if M.nativeFunctionsAvailable(potion) and not owns("SpellPotion") then
        installHook("SpellPotion", function(original, owner, weaponData, args, ...)
          local trait = eligible(weaponData)
          if trait == nil or trait.Name ~= "SpellPotionTrait" then
            return original(owner, weaponData, args, ...)
          end
          ClearEffect({ Name = "MedeaPoison", Id = CurrentRun.Hero.ObjectId })
          -- Native potion use consumes one room-limited use, then performs
          -- healing, bonuses and reactions. Omit only the use/charge debit.
          UpdateTraitNumber(trait)
          SpellReloadStarted(owner, weaponData)
          local manaRestore = GetTotalHeroTraitValue("PotionManaRestored")
          if manaRestore > 0 then ManaDelta(manaRestore) end
          if HasHeroTraitValue("PotionExCast") then thread(PotionExCast) end
          local retaliate = GetHeroTrait("HealRetaliateTalent")
          if retaliate then thread(PotionRetaliate, retaliate.HealRetaliateCount or 3) end
          if args.HealDelay then wait(args.HealDelay) end
          thread(SpellPotionUsedPresentation, owner, weaponData)
          local healAmount = round((args.Amount + GetTotalHeroTraitValue("BonusSpellHeal")
            + SessionMapState.SpellHealWindow) * CalculateHealingMultiplier())
          Heal(CurrentRun.Hero, { HealAmount = healAmount, SourceName = "SpellPotion", Silent = false })
          SessionMapState.SpellHealWindow = 0
          UpdateTraitNumber(trait)
          local gold = GetTotalHeroTraitValue("MoneyOnSpell")
            * GetTotalHeroTraitValue("MoneyMultiplier", { IsMultiplier = true })
          if gold > 0 then
            thread(GushMoney, { Amount = gold, LocationId = CurrentRun.Hero.ObjectId,
              Radius = 100, Source = "Spell Gold Trait" })
          end
          if HeroHasTrait("ClearCastTalent") then SessionMapState.QueuedClearCast = true end
        end)
      end
      M.hexAlwaysReady = true
    end
    return { install = install, active = active, supported = supported, observation = observation }
  end)()
  local function installAmmo()
    requireFunctions("infinite ammo", { "UpdateWeaponAmmo" })
    if not owns("UpdateWeaponAmmo") then
      installHook("UpdateWeaponAmmo", function(original, weaponName, delta, args)
        if M.infiniteAmmo and finite(delta) and delta < 0 then delta = 0 end
        return original(weaponName, delta, args)
      end)
    end
    M.infiniteAmmo = true
  end
  local function installMiniGames()
    if type(WaitForFishingInput) ~= "function" and type(ExorcismSequence) ~= "function" then
      error("Unsupported auto minigames: fishing/exorcism entry points unavailable")
    end
    if type(WaitForFishingInput) == "function" and not owns("WaitForFishingInput") then
      installHook("WaitForFishingInput", function(original, args, ...)
        if not M.autoMiniGames then return original(args, ...) end
        args = args or {}
        if type(ToggleCombatControl) == "function" then
          pcall(ToggleCombatControl, { "Use" }, true, "Fishing")
        end
        if type(FishingReadyForInputPresentation) == "function" and args.FishingAnimationPointId ~= nil then
          pcall(FishingReadyForInputPresentation, args.FishingAnimationPointId)
        end
        -- Do not fabricate the fish/reward. Wait for the game's own genuine
        -- success window, then submit the same state transition as a valid Use
        -- press. This keeps rarity selection and FishingEndPresentation native.
        local hero = M.runtimeOwners.hero()
        if hero == nil then return original(args, ...) end
        while M.autoMiniGames and M.runtimeOwners.hero() == hero and not hero.FishingInput do
          if hero.FishingState == "Success" then
            hero.FishingInput = true
            if type(SetThreadWait) == "function" then pcall(SetThreadWait, "Fishing", 0.01) end
            return
          end
          wait(0.01)
        end
        if not M.autoMiniGames and M.runtimeOwners.hero() == hero then return original(args, ...) end
      end)
    end
    if type(ExorcismSequence) == "function" and not owns("ExorcismSequence") then
      installHook("ExorcismSequence", function(original, source, exorcismData, args, user, ...)
        if M.autoMiniGames then return true end
        return original(source, exorcismData, args, user, ...)
      end)
    end
    M.autoMiniGames = true
  end
  runtimeConfig.rarityRank = { Common = 1, Rare = 2, Epic = 3, Heroic = 4 }
  local function traitSpecialRarity(traitName)
    local data = type(TraitData) == "table" and TraitData[traitName] or nil
    if type(data) ~= "table" then return nil end
    if data.IsDuoBoon then return "Duo" end
    local inherited = type(data) == "table" and data.InheritFrom or nil
    if type(inherited) == "string" then inherited = { inherited } end
    if type(inherited) == "table" then
      for _, parent in pairs(inherited) do
        if parent == "SynergyTrait" then return "Duo" end
        if parent == "LegendaryTrait" then return "Legendary" end
      end
    end
    local levels = data.RarityLevels
    if type(levels) == "table" then
      if type(levels.Duo) == "table" then return "Duo" end
      if type(levels.Legendary) == "table" and levels.Common == nil and levels.Rare == nil
          and levels.Epic == nil and levels.Heroic == nil then return "Legendary" end
    end
    return nil
  end
  local function isBoonOption(option)
    return type(option) == "table" and type(option.ItemName) == "string"
      and (option.Type == nil or option.Type == "Trait")
  end
  local function specialOptionKind(option)
    if not isBoonOption(option) then return nil end
    if option.Rarity == "Legendary" or option.Rarity == "Duo" then return option.Rarity end
    return traitSpecialRarity(option.ItemName)
  end
  local function applyMinimumBoonRarity(lootData, args)
    local target = runtimeConfig.rarityRank[M.boonRarityTarget] or 1
    for _, option in ipairs(lootData.UpgradeOptions) do
      if isBoonOption(option) and not specialOptionKind(option) then
        local current = runtimeConfig.rarityRank[option.Rarity or "Common"]
        local data = type(TraitData) == "table" and TraitData[option.ItemName] or nil
        local levels = type(data) == "table" and data.RarityLevels or nil
        -- Native offers can have gaps in their levels. Raise only to the
        -- highest allowed level at or below the requested minimum.
        if current and current < target and type(levels) == "table" and not data.ForceCommon then
          local promoted
          for rarity, rank in pairs(runtimeConfig.rarityRank) do
            if rank > current and rank <= target and levels[rarity]
                and (type(args.BlockRarities) ~= "table" or args.BlockRarities[rarity] == nil) then
              promoted, current = rarity, rank
            end
          end
          if promoted then option.Rarity = promoted end
        end
      end
    end
  end
  local function hasSpecialBoonOption(lootData, wanted)
    if type(lootData) ~= "table" or type(lootData.UpgradeOptions) ~= "table" then return false end
    for _, option in ipairs(lootData.UpgradeOptions) do
      if specialOptionKind(option) == wanted then return true end
    end
    return false
  end
  local function forceSpecialBoonOption(lootData, args, wanted)
    if wanted == "Legendary" and not M.boonForceLegendary then return false end
    if wanted == "Duo" and not M.boonForceDuo then return false end
    if type(args.BlockRarities) == "table" and args.BlockRarities[wanted] ~= nil then return false end
    if hasSpecialBoonOption(lootData, wanted) then return true end

    -- Ask the game's own eligibility pipeline for the current pool so trait
    -- prerequisites, ownership, bans and room restrictions remain native.
    local ok, eligible = pcall(GetEligibleUpgrades, lootData.UpgradeOptions, lootData, lootData)
    if not ok or type(eligible) ~= "table" then return false end
    local selected = {}
    for _, option in ipairs(lootData.UpgradeOptions) do
      if type(option) == "table" and type(option.ItemName) == "string" then selected[option.ItemName] = true end
    end
    if type(args.ExclusionNames) == "table" then
      for _, name in pairs(args.ExclusionNames) do
        if type(name) == "string" then selected[name] = true end
      end
    end
    local candidate = nil
    for _, option in ipairs(eligible) do
      if isBoonOption(option) and not selected[option.ItemName] and traitSpecialRarity(option.ItemName) == wanted then
        candidate = { ItemName = option.ItemName, Type = option.Type or "Trait", Rarity = wanted }
        break
      end
    end
    if candidate == nil then return false end

    -- Preserve the native number of visible choices. Replace the last normal
    -- option; only append when the game produced fewer choices on its own.
    local replacement = nil
    for index = #lootData.UpgradeOptions, 1, -1 do
      local option = lootData.UpgradeOptions[index]
      if isBoonOption(option) and not specialOptionKind(option) then replacement = index; break end
    end
    if replacement ~= nil then
      lootData.UpgradeOptions[replacement] = candidate
    elseif #lootData.UpgradeOptions < 3 then
      lootData.UpgradeOptions[#lootData.UpgradeOptions + 1] = candidate
    else
      return false
    end
    return true
  end
  local function installBoonRarity()
    requireFunctions("boon rarity control", { "SetTraitsOnLoot", "GetEligibleUpgrades" })
    if not owns("SetTraitsOnLoot") then
      installHook("SetTraitsOnLoot", function(original, lootData, args, ...)
        local packed = table.pack(original(lootData, args, ...))
        args = type(args) == "table" and args or {}
        if M.boonRarityEnabled and type(lootData) == "table" and type(lootData.UpgradeOptions) == "table"
            and (lootData.GodLoot or lootData.TreatAsGodLootByShops)
            and not (lootData.ForceCommon or args.ForceCommon or lootData.StackOnly or lootData.TransformingTraits) then
          applyMinimumBoonRarity(lootData, args)
          forceSpecialBoonOption(lootData, args, "Legendary")
          forceSpecialBoonOption(lootData, args, "Duo")
        end
        return table.unpack(packed, 1, packed.n)
      end)
    end
    M.boonRarityEnabled = true
  end

  occurrenceTargetOrder = {
    "npc:Arachne", "npc:Artemis", "npc:Narcissus", "npc:Echo",
    "npc:Nemesis", "npc:Hades", "npc:Medea", "npc:Heracles",
    "npc:Circe", "npc:Icarus", "npc:Dionysus", "npc:Athena",
    "shop:Charon",
  }
  occurrenceTargets = {
    ["npc:Arachne"] = {
      kind = "character", sourceId = "Arachne",
      rooms = { F_Story01 = true },
      encounters = { ArachneCombatF = true, ArachneCombatG = true },
      realization = { SetupArachneCombatEncounter = "cocoons" },
    },
    ["npc:Narcissus"] = { kind = "character", sourceId = "Narcissus", rooms = { G_Story01 = true } },
    ["npc:Hades"] = { kind = "character", sourceId = "Hades", rooms = { I_Story01 = true } },
    ["npc:Medea"] = { kind = "character", sourceId = "Medea", rooms = { N_Story01 = true } },
    ["npc:Circe"] = { kind = "character", sourceId = "Circe", rooms = { O_Story01 = true } },
    ["npc:Dionysus"] = { kind = "character", sourceId = "Dionysus", rooms = { P_Story01 = true } },
    ["npc:Echo"] = { kind = "character", sourceId = "Echo", encounters = { Story_Echo_01 = true },
      bridge = "Story_Echo_01", admission = { Story_Echo_01 = true } },
    ["npc:Artemis"] = { kind = "character", sourceId = "Artemis", encounters = {
      ArtemisCombatF = true, ArtemisCombatF2 = true, ArtemisCombatIntro = true,
      ArtemisCombatG = true, ArtemisCombatG2 = true,
      ArtemisCombatN = true, ArtemisCombatN2 = true,
    }, realization = { HandleArtemisSpawn = "ArtemisId" } },
    ["npc:Athena"] = { kind = "character", sourceId = "Athena", encounters = {
      AthenaCombatP = true, AthenaCombatP02 = true, AthenaCombatIntro = true,
    }, intervention = true },
    ["npc:Icarus"] = { kind = "character", sourceId = "Icarus", encounters = {
      IcarusCombatO = true, IcarusCombatO2 = true, IcarusCombatIntro = true,
      IcarusCombatP = true, IcarusCombatP2 = true,
    }, realization = { HandleIcarusSpawn = "IcarusId" } },
    ["npc:Nemesis"] = { kind = "character", sourceId = "Nemesis", encounters = {
      NemesisCombatF = true, NemesisCombatG = true, NemesisCombatH = true,
      NemesisCombatI = true, NemesisCombatIntro = true,
      NemesisRandomEvent = true, BridgeNemesisRandomEvent = true,
    }, realization = { HandleNemesisCombatSpawn = "NemesisId", SpawnNemesisForRandomEvents = "nemesis" },
      bridge = "BridgeNemesisRandomEvent" },
    ["npc:Heracles"] = { kind = "character", sourceId = "Heracles", encounters = {
      HeraclesCombatN = true, HeraclesCombatN2 = true, HeraclesCombatIntro = true,
      HeraclesCombatO = true, HeraclesCombatO2 = true,
      HeraclesCombatP = true, HeraclesCombatP2 = true,
    }, realization = { HandleHeraclesSpawn = "HeraclesId" } },
    ["shop:Charon"] = {
      kind = "shop", sourceId = "Charon",
      rooms = {
        F_Shop01 = true, G_Shop01 = true, I_Shop01 = true,
        N_Shop01 = true, O_Shop01 = true, P_Shop01 = true,
      },
      naturalRooms = {
        F_PreBoss01 = true, G_PreBoss01 = true, H_PreBoss01 = true, I_PreBoss01 = true,
        N_PreBoss01 = true, O_PreBoss01 = true, P_PreBoss01 = true, Q_PreBoss01 = true,
      },
      encounters = { BridgeShop = true }, bridge = "BridgeShop", admission = { BridgeShop = true },
    },
  }

  local function occurrenceDefinition()
    return occurrenceTargets[M.nextOccurrenceTarget]
  end

  local function occurrenceRoomMatches(definition, room)
    return type(definition) == "table" and type(definition.rooms) == "table"
      and type(room) == "table" and definition.rooms[room.Name] == true
  end

  local function occurrenceEncounterMatches(definition, encounter)
    return type(definition) == "table" and type(definition.encounters) == "table"
      and type(encounter) == "table" and definition.encounters[encounter.Name] == true
  end

  local function consumeNextOccurrence(target, token)
    if M.nextOccurrenceTarget ~= target or M.nextOccurrenceToken ~= token
        or not M.occurrenceRouting.liveOwner() then return false end
    M.occurrenceRouting.report("fulfilled", CurrentRun.CurrentRoom)
    M.lastConsumedNextOccurrenceToken = token
    M.occurrenceRouting.roomClaim = nil
    M.occurrenceRouting.encounterClaim = nil
    M.occurrenceRouting.ownerRun = nil
    M.occurrenceRouting.ownerHero = nil
    M.nextOccurrenceTarget = nil
    M.nextOccurrenceToken = nil
    M.featureErrors.nextOccurrence = nil
    releaseOccurrenceRouting()
    return true
  end

  M.occurrenceRouting = {
    selection = nil, roomClaim = nil, encounterClaim = nil,
    ownerRun = nil, ownerHero = nil,
    realizationHooks = {
      "HandleArtemisSpawn", "HandleIcarusSpawn", "HandleHeraclesSpawn", "HandleNemesisCombatSpawn",
      "SpawnNemesisForRandomEvents", "SetupArachneCombatEncounter",
      "AthenaSpawnPresentation", "SpawnUnit", "HandleEnemySpawns",
    },
    cooldowns = {
      NoRecentArachneEncounter = true, NoRecentFieldNPCEncounter = true,
      NoRecentHeraclesEncounter = true, NoRecentNemesisEncounter = true,
    },
  }

  function M.occurrenceRouting.report(reason, room, encounter)
    M.occurrenceRouting.decision = {
      target = M.nextOccurrenceTarget, reason = reason,
      room = type(room) == "table" and room.Name or nil, encounter = encounter,
    }
  end

  function M.occurrenceRouting.matches(kind, definition, candidate)
    if kind == "room" then return occurrenceRoomMatches(definition, candidate) end
    return occurrenceEncounterMatches(definition, candidate)
  end

  function M.occurrenceRouting.withoutPacing(candidate)
    local requirements = candidate.GameStateRequirements
    if type(requirements) ~= "table" and candidate.MinRoomsBetweenType == nil then return candidate end
    local scoped = {}
    for key, value in pairs(candidate) do scoped[key] = value end
    scoped.MinRoomsBetweenType = nil
    if type(requirements) ~= "table" then return scoped end
    local filtered = {}
    for key, value in pairs(requirements) do
      if type(key) ~= "number" and key ~= "NamedRequirements" and key ~= "ChanceToPlay" then
        filtered[key] = value
      end
    end
    for _, requirement in ipairs(requirements.NamedRequirements or {}) do
      if not M.occurrenceRouting.cooldowns[requirement] then
        filtered.NamedRequirements = filtered.NamedRequirements or {}
        table.insert(filtered.NamedRequirements, requirement)
      end
    end
    -- Named field cooldowns and the fallback variants' previous-run counters
    -- control ordinary appearance pacing. Run limits, narrative and reward rules stay native.
    for _, requirement in ipairs(requirements) do
      if requirement.SumPrevRuns == nil then table.insert(filtered, requirement) end
    end
    scoped.GameStateRequirements = filtered
    return scoped
  end

  function M.occurrenceRouting.eligible(kind, original, run, room, candidate, ...)
    local selection = M.occurrenceRouting.selection
    if M.terminalActionUnknown or selection == nil or selection.kind ~= kind
        or selection.token ~= M.nextOccurrenceToken
        or not M.occurrenceRouting.matches(kind, occurrenceTargets[selection.target], candidate) then
      return original(run, room, candidate, ...)
    end
    local eligible = original(run, room, M.occurrenceRouting.withoutPacing(candidate), ...)
    if not eligible then selection.incompatible = true end
    return eligible
  end

  function M.occurrenceRouting.optionalRoomForce(run, room, candidate)
    if candidate.AlwaysForce or candidate.AlwaysForceRequirements or candidate.AlwaysForceOncePerRoom
        or candidate.ForceIfEncounterNotCompleted or candidate.ForceAtRunDepth or candidate.ForceAtBiomeDepth
        or candidate.RequiresLinked or room.LinkedRoom or room.LinkedRooms then return false end
    if candidate.ForceAtRunDepthMax and run.RunDepthCache >= candidate.ForceAtRunDepthMax then return false end
    if candidate.ForceAtBiomeDepthMax and run.BiomeDepthCache >= candidate.ForceAtBiomeDepthMax then return false end
    return candidate.ForceIfUnseenForRuns ~= nil or candidate.ForceAtRunDepthMin ~= nil
      or candidate.ForceAtBiomeDepthMin ~= nil
  end

  function M.occurrenceRouting.liveOwner()
    if M.nextOccurrenceTarget == nil then return false end
    if M.occurrenceRouting.ownerRun ~= CurrentRun
        or M.occurrenceRouting.ownerHero ~= (type(CurrentRun) == "table" and CurrentRun.Hero) then
      M.occurrenceRouting.report("run_ended", CurrentRun and CurrentRun.CurrentRoom)
      M.nextOccurrenceTarget, M.nextOccurrenceToken = nil, nil
      M.occurrenceRouting.roomClaim = nil
      M.occurrenceRouting.encounterClaim = nil
      M.occurrenceRouting.ownerRun = nil
      M.occurrenceRouting.ownerHero = nil
      M.featureErrors.nextOccurrence = nil
      releaseOccurrenceRouting()
      return false
    end
    return true
  end

  function M.occurrenceRouting.claim()
    local claim = M.occurrenceRouting.roomClaim
    if not claim then return nil end
    if claim.token ~= M.nextOccurrenceToken or claim.run ~= CurrentRun
        or claim.source ~= (CurrentRun and CurrentRun.CurrentRoom) then
      M.occurrenceRouting.roomClaim = nil
      return nil
    end
    -- A claimed native room is initially selected before its door is assigned.
    -- Once assigned, a native reroll/replacement releases the reservation.
    local doors = type(MapState) == "table" and MapState.OfferedExitDoors or nil
    if type(doors) == "table" then
      if claim.door then
        if doors[claim.door.ObjectId] ~= claim.door or claim.door.Room ~= claim.room then
          M.occurrenceRouting.roomClaim = nil
          return nil
        end
      else
        for _, door in pairs(doors) do
          if type(door) == "table" and type(door.Room) == "table"
              and door.Room.Name == claim.name then
            claim.door, claim.room = door, door.Room
            break
          end
        end
      end
    end
    return claim
  end

  function M.occurrenceRouting.liveEncounterClaim()
    local claim = M.occurrenceRouting.encounterClaim
    if not claim then return nil end
    if claim.token ~= M.nextOccurrenceToken or claim.run ~= CurrentRun
        or claim.hero ~= (type(CurrentRun) == "table" and CurrentRun.Hero)
        or type(claim.room) ~= "table" then
      M.occurrenceRouting.encounterClaim = nil
      return nil
    end
    local current = type(CurrentRun) == "table" and CurrentRun.CurrentRoom or nil
    -- Once the source room changes, only admission into the exact claimed room
    -- may retain this reversible encounter owner. Old OfferedExitDoors entries
    -- from the departed source cannot keep the claim alive.
    if claim.source ~= current then
      if claim.room == current then return claim end
      M.occurrenceRouting.encounterClaim = nil
      return nil
    end
    if claim.room == current then return claim end
    local doors = type(MapState) == "table" and MapState.OfferedExitDoors or nil
    for _, door in pairs(type(doors) == "table" and doors or {}) do
      if type(door) == "table" and door.Room == claim.room then return claim end
    end
    -- An unattached speculative room must not reserve a subsequent selection.
    M.occurrenceRouting.encounterClaim = nil
    return nil
  end

  function M.occurrenceRouting.choose(kind, original, ...)
    local target, token = M.nextOccurrenceTarget, M.nextOccurrenceToken
    local definition = occurrenceTargets[target]
    if M.terminalActionUnknown or definition == nil or token == nil or select(1, ...) ~= CurrentRun
        or not M.occurrenceRouting.liveOwner() then return original(...) end
    -- One run-scoped request may expose several native strategies. The first
    -- reversible room or encounter selection owns this request until it is
    -- committed or abandoned; another strategy remains fully native meanwhile.
    if M.occurrenceRouting.claim() ~= nil
        or M.occurrenceRouting.liveEncounterClaim() ~= nil then
      return original(...)
    end
    local previous = M.occurrenceRouting.selection
    M.occurrenceRouting.selection = {
      kind = kind, target = target, token = token, eligible = {}, candidates = {}, nativeForced = false,
      room = kind == "encounter" and select(2, ...) or CurrentRun.CurrentRoom,
    }
    local selection = M.occurrenceRouting.selection
    if kind == "room" then
      local args = select(2, ...)
      local nativeRoomData = RoomData[selection.room.Name] or selection.room
      selection.nativeForced = (ForceNextRoom ~= nil and RoomData[ForceNextRoom] ~= nil)
        or (type(args) == "table" and args.ForceNextRoom ~= nil and RoomData[args.ForceNextRoom] ~= nil)
        or (nativeRoomData.LinkedRoom ~= nil and not (type(args) == "table" and args.ForceNextRoomSet ~= nil))
    else
      selection.nativeForced = ForceNextEncounter ~= nil or CurrentRun.ForceNextEncounterData ~= nil
    end
    local packed = table.pack(pcall(original, ...))
    M.occurrenceRouting.selection = previous
    if not packed[1] then error(packed[2]) end
    if M.nextOccurrenceToken == token and not M.terminalActionUnknown then
      local selected = packed[2]
      if M.occurrenceRouting.matches(kind, definition, selected) then
        M.occurrenceRouting.report("selected", selection.room, selected.Name)
      else
        if M.occurrenceRouting.encounterClaim and M.occurrenceRouting.encounterClaim.room == selection.room
            and kind == "encounter" then M.occurrenceRouting.encounterClaim = nil end
        M.occurrenceRouting.report(selection.nativeForced and "required_progression"
          or selection.incompatible and "incompatible" or "waiting", selection.room)
      end
    end
    return table.unpack(packed, 2, packed.n)
  end

  function M.occurrenceRouting.observeForced(kind, original, currentRun, room, candidate, ...)
    local native = original(currentRun, room, candidate, ...)
    local selection = M.occurrenceRouting.selection
    if selection ~= nil and selection.kind == kind and M.nextOccurrenceTarget == selection.target
        and M.nextOccurrenceToken == selection.token then
      if type(candidate) == "table" then
        selection.eligible[candidate] = true
        table.insert(selection.candidates, candidate)
        if native and (kind ~= "room" or not M.occurrenceRouting.optionalRoomForce(currentRun, room, candidate)) then
          selection.nativeForced = true
        end
      end
    end
    return native
  end

  function M.occurrenceRouting.random(original, pool, ...)
    local selection = M.occurrenceRouting.selection
    if not M.terminalActionUnknown and selection ~= nil and not selection.nativeForced
        and M.nextOccurrenceTarget == selection.target and M.nextOccurrenceToken == selection.token
        and type(pool) == "table" then
      local definition = occurrenceTargets[selection.target]
      local choices = {}
      local roomNames = selection.kind == "room" and type(pool[1]) == "string"
      for _, candidate in ipairs(pool) do
        local data = roomNames and RoomData[candidate] or candidate
        if not selection.eligible[data] then return original(pool, ...) end
      end
      if #pool == 0 then return original(pool, ...) end
      for _, data in ipairs(selection.candidates) do
        if M.occurrenceRouting.matches(selection.kind, definition, data) then
          choices[#choices + 1] = roomNames and data.Name or data
        end
      end
      if #choices > 0 then
        -- Preserve native weighted sampling among multiple legal variants.
        local chosen = original(choices, ...)
        local data = type(chosen) == "string" and type(RoomData) == "table"
          and RoomData[chosen] or chosen
        if selection.kind == "room" then
          M.occurrenceRouting.roomClaim = {
            run = CurrentRun, source = CurrentRun.CurrentRoom,
            token = selection.token, name = type(data) == "table" and data.Name or tostring(chosen),
          }
        elseif selection.kind == "encounter" and type(data) == "table" then
          M.occurrenceRouting.encounterClaim = {
            run = CurrentRun,
            hero = type(CurrentRun) == "table" and CurrentRun.Hero or nil,
            source = type(CurrentRun) == "table" and CurrentRun.CurrentRoom or nil,
            room = selection.room,
            token = selection.token,
            name = data.Name,
          }
        end
        return chosen
      end
    end
    return original(pool, ...)
  end

  -- Room strategies fulfill a named one-shot only when StartRoom admits the
  -- exact native destination. Merely offering a door is still reversible.
  local function installRoomAdmission()
    if owns("StartRoom") then return end
    requireFunctions("native world room admission", { "StartRoom" })
    installHook("StartRoom", function(original, run, room, ...)
      -- RoomLogic has already assigned CurrentRoom. StartRoom itself can
      -- yield through presentation and the encounter, even past the next Apply.
      local routing = M.occurrenceRouting
      if run == CurrentRun and run.CurrentRoom == room and routing.liveOwner() then
        if routing.admitted(occurrenceDefinition(), room) then
          consumeNextOccurrence(M.nextOccurrenceTarget, M.nextOccurrenceToken)
        else
          -- Taking another exit abandons the offer, not the run-scoped request.
          local leftRoom = routing.roomClaim and routing.roomClaim.room ~= room
          local leftEncounter = routing.encounterClaim and routing.encounterClaim.room ~= room
          if leftRoom then routing.roomClaim = nil end
          if leftEncounter then routing.encounterClaim = nil end
          if leftRoom or leftEncounter then routing.report("waiting", room) end
        end
      end
      return original(run, room, ...)
    end)
  end

  function M.occurrenceRouting.admitted(definition, room)
    if type(definition) ~= "table" or type(room) ~= "table" then return false end
    if occurrenceRoomMatches(definition, room)
        or (definition.naturalRooms and definition.naturalRooms[room.Name]) then return true end
    if type(definition.admission) ~= "table" then return false end
    for _, encounter in ipairs(room.Encounters or { room.Encounter }) do
      if definition.admission[encounter.Name] and not encounter.SpawnsSkipped then return true end
    end
    return false
  end

  function M.occurrenceRouting.realizationId(kind, room, encounter)
    if kind == "cocoons" then return room.SpawnRewardOnId end
    if kind == "nemesis" then
      local nemesis = SessionMapState and SessionMapState.Nemesis
      return nemesis and nemesis.ObjectId
    end
    return encounter[kind]
  end

  function M.occurrenceRouting.installRealization(name, kind)
    installHook(name, function(original, encounter, ...)
      local target, token = M.nextOccurrenceTarget, M.nextOccurrenceToken
      local room = CurrentRun and CurrentRun.CurrentRoom
      if token == nil or type(room) ~= "table" or type(encounter) ~= "table"
          or not (kind == "nemesis" or occurrenceEncounterMatches(occurrenceTargets[target], encounter)) then
        return original(encounter, ...)
      end
      local before = M.occurrenceRouting.realizationId(kind, room, encounter)
      local result = table.pack(original(encounter, ...))
      local after = M.occurrenceRouting.realizationId(kind, room, encounter)
      if CurrentRun and CurrentRun.CurrentRoom == room and not encounter.SpawnsSkipped and after and after ~= before then
        consumeNextOccurrence(target, token)
      end
      return table.unpack(result, 1, result.n)
    end)
  end

  M.occurrenceRouting.athenaPresentation = setmetatable({}, { __mode = "k" })

  function M.occurrenceRouting.observeAthenaSpawn()
    installHook("AthenaSpawnPresentation", function(original, encounter, ...)
      local token, room = M.nextOccurrenceToken, CurrentRun.CurrentRoom
      if token == nil or not M.occurrenceRouting.liveOwner() then return original(encounter, ...) end
      local frames, threadOwner = M.occurrenceRouting.athenaPresentation, coroutine.running()
      local previous = frames[threadOwner]
      frames[threadOwner] = { token = token, room = room }
      local result = table.pack(pcall(original, encounter, ...))
      frames[threadOwner] = previous
      if not result[1] then error(result[2]) end
      return table.unpack(result, 2, result.n)
    end)
    installHook("SpawnUnit", function(original, args, ...)
      local frames, threadOwner = M.occurrenceRouting.athenaPresentation, coroutine.running()
      local frame = frames[threadOwner]
      local result = table.pack(original(args, ...))
      if frame and type(args) == "table" and args.Name == "NPC_Athena_01"
          and finite(result[1]) and result[1] > 0 and frame.room == CurrentRun.CurrentRoom then
        -- Native Athena presentation yields after creating the NPC. A cancel
        -- during those animations must observe the occurrence as fulfilled.
        frames[threadOwner] = nil
        consumeNextOccurrence("npc:Athena", frame.token)
      end
      return table.unpack(result, 1, result.n)
    end)
  end

  function M.occurrenceRouting.athenaKeepsakeWillRun()
    local trait = GetHeroTrait("AthenaEncounterKeepsake")
    local unique = type(trait) == "table" and trait.UniqueEncounterArgs
    return type(unique) == "table" and IsTraitActive(trait)
      and IsGameStateEligible(trait, unique.GameStateRequirements)
  end

  function M.occurrenceRouting.installAthenaIntervention()
    M.occurrenceRouting.observeAthenaSpawn()
    installHook("HandleEnemySpawns", function(original, encounter, ...)
      local room, token = CurrentRun.CurrentRoom, M.nextOccurrenceToken
      local definition = occurrenceDefinition()
      local request = not M.terminalActionUnknown and token ~= nil and definition and definition.intervention
        and M.occurrenceRouting.liveOwner() and room and room.Encounter == encounter
      local compatible = request and type(encounter) == "table" and encounter.EncounterType == "Default"
        and not room.BlockAthenaEncounterKeepsake and not encounter.BlockAthenaEncounterKeepsake
        and not encounter.Completed and not CurrentRun.IsDreamRun
        and IsGameStateEligible(encounter, { NamedRequirementsFalse = { "SurfaceRouteLockedByTyphonKill" } })
      local nativeAthena = false
      if compatible then
        nativeAthena = occurrenceEncounterMatches(definition, encounter)
          or M.occurrenceRouting.athenaKeepsakeWillRun()
        for _, stage in ipairs(room.Encounters or {}) do
          if occurrenceEncounterMatches(definition, stage) then nativeAthena = true end
        end
      end
      local result = table.pack(original(encounter, ...))
      if request and M.nextOccurrenceToken == token and not M.terminalActionUnknown
          and M.occurrenceRouting.liveOwner() and CurrentRun.CurrentRoom == room then
        if compatible and not nativeAthena and encounter.SpawnsComplete and not encounter.SpawnsSkipped
            and not encounter.ForceEnd and not encounter.Completed and not CurrentRun.Hero.IsDead then
          -- The explicit request waits for actual enemy waves without altering
          -- their cap or consuming the keepsake. Native spawn and presentation
          -- run before regular combat cleanup can advance the room.
          M.occurrenceRouting.report("selected", room, encounter.Name)
          LoadPackages({ Names = { "Athena" }, IgnoreAssert = true })
          AthenaSpawnPresentation(encounter, {})
        elseif not compatible or encounter.SpawnsSkipped or encounter.ForceEnd then
          M.occurrenceRouting.report("incompatible", room, encounter and encounter.Name)
        end
      end
      return table.unpack(result, 1, result.n)
    end)
  end

  function M.occurrenceRouting.installBridgeReward()
    installHook("ChooseRoomReward", function(original, run, room, store, previous, args, ...)
      local definition = occurrenceDefinition()
      -- The bridge room and offered reward stay native. Select an existing
      -- compatible ForcedRewards entry before the normal preview is created.
      if not M.terminalActionUnknown and definition and definition.bridge and run == CurrentRun
          and M.occurrenceRouting.liveOwner() and type(room) == "table" and room.Name == "H_Bridge01"
          and not (args and (args.ForcedRewards or args.IgnoreForcedReward)) then
        local encounter = EncounterData[definition.bridge]
        local bridge = RoomData.H_Bridge01
        if encounter and bridge and encounter.RequireRoomReward ~= nil then
          local candidate = {}
          for key, value in pairs(room) do candidate[key] = value end
          candidate.ChosenRewardType = encounter.RequireRoomReward
          local eligibility = M.hooks.IsEncounterEligible
          eligibility = eligibility and eligibility.original or IsEncounterEligible
          if eligibility(run, candidate, M.occurrenceRouting.withoutPacing(encounter)) then
            for _, reward in ipairs(bridge.ForcedRewards or {}) do
              if reward.Name == encounter.RequireRoomReward then
                local options = {}
                for key, value in pairs(args or {}) do options[key] = value end
                options.ForcedRewards = { reward }
                for _, alternate in ipairs(bridge.ForcedRewards) do
                  if alternate ~= reward then table.insert(options.ForcedRewards, alternate) end
                end
                return original(run, room, store, previous, options, ...)
              end
            end
          end
        end
      end
      return original(run, room, store, previous, args, ...)
    end)
  end

  M.occurrenceRouting.availableFor = function(target)
    local definition = type(target) == "string" and occurrenceTargets[target] or nil
    if definition == nil or type(StartRoom) ~= "function" or type(GetRandomValue) ~= "function" then return false end
    if definition.rooms and not M.nativeFunctionsAvailable({
        "ChooseNextRoomData", "IsRoomEligible", "IsRoomForced",
      }) then return false end
    if definition.encounters and not M.nativeFunctionsAvailable({
        "ChooseEncounter", "IsEncounterEligible", "IsEncounterForced",
      }) then return false end
    for name in pairs(definition.realization or {}) do
      if type(_G[name]) ~= "function" then return false end
    end
    if definition.bridge and type(ChooseRoomReward) ~= "function" then return false end
    return not definition.intervention or M.nativeFunctionsAvailable({
      "HandleEnemySpawns", "AthenaSpawnPresentation", "SpawnUnit", "LoadPackages",
      "GetHeroTrait", "IsTraitActive", "IsGameStateEligible",
    })
  end

  M.occurrenceRouting.available = function()
    return M.occurrenceRouting.availableFor(M.nextOccurrenceTarget)
  end

  local function installOccurrenceRouting()
    local definition = occurrenceDefinition()
    if definition == nil then error("Unsupported next occurrence target") end
    installRoomAdmission()
    if definition.rooms then
      installHook("ChooseNextRoomData", function(original, ...)
        return M.occurrenceRouting.choose("room", original, ...)
      end)
      installHook("IsRoomEligible", function(original, ...)
        return M.occurrenceRouting.eligible("room", original, ...)
      end)
      installHook("IsRoomForced", function(original, ...)
        return M.occurrenceRouting.observeForced("room", original, ...)
      end)
    end
    if definition.encounters then
      installHook("ChooseEncounter", function(original, ...)
        return M.occurrenceRouting.choose("encounter", original, ...)
      end)
      installHook("IsEncounterEligible", function(original, ...)
        return M.occurrenceRouting.eligible("encounter", original, ...)
      end)
      installHook("IsEncounterForced", function(original, ...)
        return M.occurrenceRouting.observeForced("encounter", original, ...)
      end)
    end
    for name, kind in pairs(definition.realization or {}) do M.occurrenceRouting.installRealization(name, kind) end
    if definition.bridge then M.occurrenceRouting.installBridgeReward() end
    if definition.intervention then M.occurrenceRouting.installAthenaIntervention() end
    installHook("GetRandomValue", function(original, ...)
      return M.occurrenceRouting.random(original, ...)
    end)
  end

  worldActions = (function()
    local leases = setmetatable({}, { __mode = "k" })
    local cageLeases = setmetatable({}, { __mode = "k" })
    local wheelLeases = setmetatable({}, { __mode = "k" })
    local identities = setmetatable({}, { __mode = "k" })
    local doorObservations = setmetatable({}, { __mode = "k" })
    local cageObservations = setmetatable({}, { __mode = "k" })
    local wheelObservations = setmetatable({}, { __mode = "k" })
    -- Target catalogs are expensive native eligibility observations. Retain
    -- them per physical door/token when a sparse status omits full catalogs;
    -- a changed token always forces a fresh, read-only probe.
    local targetCatalogs = setmetatable({}, { __mode = "k" })
    local cageCatalogs = setmetatable({}, { __mode = "k" })
    local wheelCatalogs = setmetatable({}, { __mode = "k" })
    local nextIdentity, nextLease = 0, 0
    local routeOrder = { "combat", "miniboss", "story", "shop", "reprieve" }
    local rewardFields = {
      "Reward", "ChosenRewardType", "ForceLootName", "RewardOverrides",
      "RewardPreviewOverride", "ForcedReward", "RewardStoreName", "NeedsReward",
      "DeferReward",
    }

    local function identity(value)
      if type(value) ~= "table" then return tostring(value) end
      local valueId = identities[value]
      if valueId == nil then
        nextIdentity = nextIdentity + 1
        valueId = nextIdentity
        identities[value] = valueId
      end
      return tostring(valueId)
    end

    local function currentSource()
      return type(CurrentRun) == "table" and type(CurrentRun.CurrentRoom) == "table"
        and CurrentRun.CurrentRoom or nil
    end

    local function currentHero()
      return type(CurrentRun) == "table" and type(CurrentRun.Hero) == "table"
        and CurrentRun.Hero or nil
    end

    local function doorCageRewards(door)
      local room = type(door) == "table" and door.Room or nil
      if type(room) == "table" and type(room.CageRewards) == "table" and #room.CageRewards > 0 then
        return room.CageRewards
      end
      return nil
    end

    local function cageRewardsSignature(cageRewards)
      if type(cageRewards) ~= "table" or #cageRewards == 0 then return "" end
      local parts = {}
      for index, entry in ipairs(cageRewards) do
        if type(entry) == "table" then
          parts[#parts + 1] = tostring(index) .. ":" .. tostring(entry.RewardType)
            .. ":" .. tostring(entry.ForceLootName)
        end
      end
      return table.concat(parts, ",")
    end

    local function routeBaseSignature(door)
      local room = type(door) == "table" and door.Room or nil
      if type(room) ~= "table" then return "" end
      return table.concat({
        identity(room), tostring(room.Name), tostring(room.ChosenRewardType),
        tostring(room.ForceLootName), identity(room.RewardOverrides),
        identity(room.Reward), identity(room.Encounter),
      }, ":")
    end

    local function routeSignature(door)
      local room = type(door) == "table" and door.Room or nil
      if type(room) ~= "table" then return "" end
      return routeBaseSignature(door) .. ":" .. cageRewardsSignature(room.CageRewards)
    end

    local function physicalTokenFor(door)
      local source = currentSource()
      if type(door) ~= "table" or type(door.Room) ~= "table"
          or type(source) ~= "table" or type(CurrentRun) ~= "table" then return nil end
      return table.concat({
        "exit", identity(CurrentRun), identity(currentHero()), identity(source),
        identity(door), tostring(door.ObjectId), identity(door.Room),
      }, ":")
    end

    local function nextObservedToken(observationTable, owner, physical, signature, locallyApplied)
      local observation = observationTable[owner]
      if not observation then
        observation = { physical = physical, signature = signature, epoch = 0 }
        observationTable[owner] = observation
      elseif observation.physical ~= physical or observation.signature ~= signature then
        -- The native target can return to the old reward after a reroll (ABA).
        -- A monotonic observed epoch prevents stale Apply/Cancel tokens from
        -- becoming authoritative again.
        if observation.physical ~= physical or not locallyApplied then
          observation.epoch = observation.epoch + 1
        end
        observation.physical = physical
        observation.signature = signature
      end
      return physical .. ":" .. tostring(observation.epoch)
    end

    local function tokenFor(door)
      local physical = physicalTokenFor(door)
      if physical == nil then return nil end
      local signature = routeSignature(door)
      local lease = leases[door]
      local locallyApplied = type(lease) == "table" and lease.kind == "reward"
        and lease.run == CurrentRun and lease.hero == currentHero()
        and lease.sourceRoom == currentSource()
        and lease.appliedSignature == signature
      return nextObservedToken(doorObservations, door, physical, signature, locallyApplied)
    end

    local function cageSlotSignature(door, slotIndex)
      local cageRewards = doorCageRewards(door)
      local entry = cageRewards and cageRewards[slotIndex] or nil
      return routeBaseSignature(door) .. ":cage:" .. tostring(slotIndex)
        .. ":" .. tostring(type(entry) == "table" and entry.RewardType or nil)
        .. ":" .. tostring(type(entry) == "table" and entry.ForceLootName or nil)
    end

    local function tokenForCageSlot(door, slotIndex)
      local physicalDoor = physicalTokenFor(door)
      if physicalDoor == nil then return nil end
      local physical = physicalDoor .. ":cage:" .. tostring(slotIndex)
      local signature = cageSlotSignature(door, slotIndex)
      local slotObservations = cageObservations[door]
      if type(slotObservations) ~= "table" then
        slotObservations = {}
        cageObservations[door] = slotObservations
      end
      local doorSlots = cageLeases[door]
      local lease = type(doorSlots) == "table" and doorSlots[slotIndex] or nil
      local locallyApplied = type(lease) == "table" and lease.kind == "cageReward"
        and lease.run == CurrentRun and lease.hero == currentHero()
        and lease.sourceRoom == currentSource()
        and lease.appliedSignature == signature
      return nextObservedToken(slotObservations, slotIndex, physical, signature, locallyApplied)
    end

    local function editableShipWheel(wheel)
      local source = currentSource()
      if type(wheel) ~= "table" or source == nil or wheel.ObjectId == nil
          or wheel.ReadyToUse ~= true or wheel.Room ~= source then return false end
      if type(wheel.ChosenRewardType) ~= "string" or wheel.ChosenRewardType == "" then return false end
      if type(MapState) ~= "table" or type(MapState.ShipWheels) ~= "table"
          or MapState.ShipWheels[wheel.ObjectId] ~= wheel then return false end
      if type(IsUseable) == "function" and not IsUseable({ Id = wheel.ObjectId }) then return false end
      if type(IsAlive) == "function" and not IsAlive({ Id = wheel.ObjectId }) then return false end
      return true
    end

    local function wheelSide(wheel)
      if type(wheel) ~= "table" then return "forward" end
      if wheel.Name == "ShipsSteeringWheelLeft" then return "left" end
      if wheel.Name == "ShipsSteeringWheelRight" then return "right" end
      return "forward"
    end

    local function wheelSignature(wheel)
      if type(wheel) ~= "table" then return "" end
      return table.concat({
        identity(wheel), tostring(wheel.Name), tostring(wheel.ChosenRewardType),
        tostring(wheel.ForceLootName), tostring(wheel.RewardStoreName),
      }, ":")
    end

    local function physicalTokenForWheel(wheel)
      local source = currentSource()
      if type(wheel) ~= "table" or type(source) ~= "table" or type(CurrentRun) ~= "table" then return nil end
      return table.concat({
        "wheel", identity(CurrentRun), identity(currentHero()), identity(source),
        identity(wheel), tostring(wheel.ObjectId),
      }, ":")
    end

    local function tokenForWheel(wheel)
      local physical = physicalTokenForWheel(wheel)
      if physical == nil then return nil end
      local signature = wheelSignature(wheel)
      local lease = wheelLeases[wheel]
      local locallyApplied = type(lease) == "table" and lease.kind == "shipWheel"
        and lease.run == CurrentRun and lease.hero == currentHero()
        and lease.sourceRoom == currentSource()
        and lease.appliedSignature == signature
      return nextObservedToken(wheelObservations, wheel, physical, signature, locallyApplied)
    end

    local function nativeOfferedExitDoorArray()
      if type(MapState) ~= "table" or type(MapState.OfferedExitDoors) ~= "table" then
        return {}
      end
      local offered
      if type(CollapseTableOrdered) == "function" then
        local ok, result = pcall(CollapseTableOrdered, MapState.OfferedExitDoors)
        if ok and type(result) == "table" then offered = result end
      end
      if offered == nil then
        offered = {}
        for _, door in pairs(MapState.OfferedExitDoors) do
          offered[#offered + 1] = door
        end
        table.sort(offered, function(a, b)
          return number(a and a.ObjectId) < number(b and b.ObjectId)
        end)
      end
      -- Match RoomLogic.DoUnlockRoomExits: UnavailableDoorIds contains
      -- positions in the collapsed native exit array, not ObjectIds.
      local source = currentSource()
      local unavailable = type(source) == "table" and source.UnavailableDoorIds or nil
      if type(unavailable) == "table" then
        for _, position in pairs(unavailable) do
          local index = tonumber(position)
          if index ~= nil and index >= 1 and index % 1 == 0 then
            offered[index] = nil
          end
        end
      end
      return offered
    end

    local function editableDoor(door)
      if type(door) ~= "table" or type(door.Room) ~= "table"
          or door.ObjectId == nil or door.ReadyToUse ~= true or door.SkipUnlock then return false end
      if door.ReturnToPreviousRoom or door.ReturnToPreviousRoomName then return false end
      if type(MapState) ~= "table" or type(MapState.OfferedExitDoors) ~= "table"
          or MapState.OfferedExitDoors[door.ObjectId] ~= door then return false end
      for _, offered in ipairs(nativeOfferedExitDoorArray()) do
        if offered == door then return true end
      end
      return false
    end

    local function activeLease(door)
      local lease = leases[door]
      if type(lease) ~= "table" then return nil end
      local expectedDoorToken = lease.physicalDoorToken or lease.doorToken
      if lease.run ~= CurrentRun or lease.hero ~= currentHero()
          or lease.sourceRoom ~= currentSource() or expectedDoorToken ~= tokenFor(door) then
        leases[door] = nil
        return nil
      end
      if lease.kind == "roomCategory" then
        if lease.signature ~= routeSignature(door) then
          leases[door] = nil
          return nil
        end
      elseif lease.kind == "reward" then
        local room = door.Room
        if room.ChosenRewardType ~= lease.appliedRewardType
            or room.ForceLootName ~= lease.appliedForceLoot
            or room.Reward ~= lease.appliedReward
            or routeSignature(door) ~= lease.appliedSignature then
          leases[door] = nil
          return nil
        end
      end
      return lease
    end

    local function activeCageLease(door, slotIndex)
      local doorSlots = cageLeases[door]
      if type(doorSlots) ~= "table" then return nil end
      local lease = doorSlots[slotIndex]
      if type(lease) ~= "table" then return nil end
      local cageRewards = doorCageRewards(door)
      local entry = cageRewards and cageRewards[slotIndex] or nil
      if type(entry) ~= "table" or lease.run ~= CurrentRun or lease.hero ~= currentHero()
          or lease.sourceRoom ~= currentSource()
          or lease.doorToken ~= tokenForCageSlot(door, slotIndex)
          or entry.RewardType ~= lease.appliedRewardType
          or entry.ForceLootName ~= lease.appliedForceLoot
          or cageSlotSignature(door, slotIndex) ~= lease.appliedSignature then
        doorSlots[slotIndex] = nil
        return nil
      end
      return lease
    end

    local function hasAnyCageLease(door, excludedSlot)
      local cageRewards = doorCageRewards(door)
      if cageRewards == nil then return false end
      for slotIndex = 1, #cageRewards do
        if slotIndex ~= excludedSlot and activeCageLease(door, slotIndex) ~= nil then return true end
      end
      return false
    end

    local function activeWheelLease(wheel)
      local lease = wheelLeases[wheel]
      if type(lease) ~= "table" then return nil end
      if not editableShipWheel(wheel) or lease.run ~= CurrentRun or lease.hero ~= currentHero()
          or lease.sourceRoom ~= currentSource() or lease.doorToken ~= tokenForWheel(wheel)
          or wheel.ChosenRewardType ~= lease.appliedRewardType
          or wheel.ForceLootName ~= lease.appliedForceLoot
          or wheelSignature(wheel) ~= lease.appliedSignature then
        wheelLeases[wheel] = nil
        return nil
      end
      return lease
    end

    local function findTarget(targetToken)
      if type(targetToken) ~= "string" or targetToken == "" then
        error("World exit token is invalid or stale")
      end
      for _, door in pairs(type(MapState) == "table" and MapState.OfferedExitDoors or {}) do
        if editableDoor(door) then
          local cageRewards = doorCageRewards(door)
          if cageRewards ~= nil then
            for slotIndex = 1, #cageRewards do
              if tokenForCageSlot(door, slotIndex) == targetToken then
                return { kind = "cageSlot", door = door, slotIndex = slotIndex }
              end
            end
          elseif tokenFor(door) == targetToken then
            return { kind = "door", door = door }
          end
        end
      end
      for _, wheel in pairs(type(MapState) == "table" and MapState.ShipWheels or {}) do
        if editableShipWheel(wheel) and tokenForWheel(wheel) == targetToken then
          return { kind = "shipWheel", wheel = wheel }
        end
      end
      error("World exit token is invalid or stale")
    end

    local function snapshotField(owner, key)
      return { present = rawget(owner, key) ~= nil, value = owner[key] }
    end

    local function restoreField(owner, key, snapshot)
      if snapshot.present then owner[key] = snapshot.value else owner[key] = nil end
    end

    -- Snapshot an exit's native map entry without creating tables merely by
    -- observing it. Native AssignRoomToExitDoor may create a missing map;
    -- cancellation must restore its absence without deleting another exit's
    -- independently written entries.
    local function snapshotDoorMap(source, field, doorId)
      local collection = type(source[field]) == "table" and source[field] or nil
      return {
        existed = collection ~= nil, original = collection,
        entry = collection and snapshotField(collection, doorId) or { present = false },
      }
    end

    local function restoreDoorMap(source, field, doorId, snapshot)
      local collection = type(source[field]) == "table" and source[field] or nil
      if collection == nil then
        if not snapshot.existed then return end
        collection = snapshot.original
        source[field] = collection
      end
      restoreField(collection, doorId, snapshot.entry)
      if not snapshot.existed and next(collection) == nil then source[field] = nil end
    end

    local function callPresentation(operation, callback, ...)
      if operation then operation.enter() end
      local identityBefore = operation and operation.presentationIdentity and operation.presentationIdentity()
      callback(...)
      if identityBefore and operation.presentationIdentity() ~= identityBefore then
        error("World exit changed during native restoration")
      end
      -- A native presentation can replace an owner without throwing. Stop
      -- before any remaining restoration work reaches that replacement.
      if operation then operation.enter() end
    end

    local function refreshUsePrompt(target, operation)
      if type(RefreshUseButton) ~= "function" or type(target) ~= "table" or target.ObjectId == nil then
        return
      end
      if type(thread) == "function" then
        callPresentation(operation, thread, RefreshUseButton, target.ObjectId, target)
      else
        callPresentation(operation, RefreshUseButton, target.ObjectId, target)
      end
    end

    local function refreshCageSlotPreview(door, slotIndex, operation)
      local cageRewards = doorCageRewards(door)
      local entry = cageRewards and cageRewards[slotIndex] or nil
      if type(CreateDoorRewardPreview) == "function" and type(entry) == "table" then
        local reuse = type(door.RewardPreviewIconIds) == "table"
          and door.RewardPreviewIconIds[slotIndex] ~= nil
        local args = {
          SkipCageRewards = true,
          SkipRoomSubIcons = slotIndex < #cageRewards,
          ReUseIds = reuse and true or nil,
        }
        callPresentation(operation, CreateDoorRewardPreview, door, entry.RewardType, entry.ForceLootName, slotIndex, args)
      end
      refreshUsePrompt(door, operation)
    end

    local function setExtraCagePreviewAlpha(door, alpha, operation)
      if type(SetAlpha) ~= "function" then return end
      for _, field in ipairs({ "RewardPreviewIconIds", "RewardPreviewBackingIds" }) do
        local ids = type(door) == "table" and door[field] or nil
        if type(ids) == "table" then
          for index = 2, #ids do
            if ids[index] ~= nil then
              callPresentation(operation, SetAlpha, { Id = ids[index], Fraction = alpha, Duration = 0.0 })
            end
          end
        end
      end
    end

    local function refreshPreview(door, operation)
      local cageRewards = doorCageRewards(door)
      local doorLease = activeLease(door)
      if cageRewards ~= nil and not (type(doorLease) == "table" and doorLease.kind == "roomCategory") then
        for slotIndex = 1, #cageRewards do
          refreshCageSlotPreview(door, slotIndex, operation)
        end
        return
      end
      if type(CreateDoorRewardPreview) ~= "function" then return end
      local reuse = type(door.RewardPreviewIconIds) == "table" and next(door.RewardPreviewIconIds) ~= nil
      if reuse then callPresentation(operation, CreateDoorRewardPreview, door, nil, nil, nil, { ReUseIds = true })
      else callPresentation(operation, CreateDoorRewardPreview, door) end
    end

    local function refreshWheelPreview(wheel, operation)
      if type(CreateDoorRewardPreview) == "function" then
        local reuse = type(wheel.RewardPreviewIconIds) == "table" and next(wheel.RewardPreviewIconIds) ~= nil
        if reuse then
          callPresentation(operation, CreateDoorRewardPreview, wheel, wheel.ChosenRewardType, wheel.ForceLootName, nil, { ReUseIds = true })
        else
          callPresentation(operation, CreateDoorRewardPreview, wheel, wheel.ChosenRewardType, wheel.ForceLootName)
        end
      end
      refreshUsePrompt(wheel, operation)
    end

    local function routeKind(name)
      if type(name) ~= "string" then return nil end
      if string.find(name, "MiniBoss", 1, true) then return "miniboss" end
      if string.find(name, "_Story", 1, true) then return "story" end
      if string.find(name, "_Shop", 1, true) then return "shop" end
      if string.find(name, "_Reprieve", 1, true) then return "reprieve" end
      if string.find(name, "_Combat", 1, true) then return "combat" end
      return nil
    end

    local function routeSourceSafe(door)
      local source = currentSource()
      if type(source) ~= "table" then return false, "source_unavailable" end
      if type(door) ~= "table" then return false, "door_unavailable" end
      local sourceData = type(RoomData) == "table" and RoomData[source.Name] or nil
      sourceData = type(sourceData) == "table" and sourceData or source
      local args = type(door.ChooseRoomArgs) == "table" and door.ChooseRoomArgs or {}
      if ForceNextRoom ~= nil then return false, "global_forced_destination" end
      if door.ForceRoomName ~= nil then return false, "door_forced_destination" end
      if args.ForceNextRoom ~= nil then return false, "door_forced_destination" end
      if args.ForceNextRoomSet ~= nil then return false, "door_forced_room_set" end
      if source.ForceNextRoomSet ~= nil or sourceData.ForceNextRoomSet ~= nil then
        return false, "source_forced_room_set"
      end
      if source.NextRoomSet ~= nil or sourceData.NextRoomSet ~= nil then
        return false, "source_next_room_set"
      end
      if source.UsePreviousRoomSet or sourceData.UsePreviousRoomSet then
        return false, "source_uses_previous_room_set"
      end
      if sourceData.LinkedRoom ~= nil or sourceData.LinkedRooms ~= nil
          or source.LinkedRoom ~= nil or source.LinkedRooms ~= nil then
        return false, "source_linked_destination"
      end
      if source.PersistentRoomForDoors or sourceData.PersistentRoomForDoors then
        return false, "source_persistent_door_rooms"
      end
      if door.ReturnToPreviousRoom or door.ReturnToPreviousRoomName then
        return false, "door_returns_to_previous_room"
      end
      if type(sourceData.PredeterminedDoorRooms) == "table"
          and sourceData.PredeterminedDoorRooms[door.ObjectId] ~= nil then
        return false, "door_has_predetermined_destination"
      end
      return true, "safe"
    end

    local function nativeProbeWithoutRNG(callback, ...)
      local originals = {}
      local usedRandom = false
      local function replace(name, replacement)
        local original = _G[name]
        if type(original) == "function" then
          originals[name] = original
          _G[name] = replacement
        end
      end
      replace("RandomChance", function(chance)
        if type(chance) == "number" and chance > 0 then
          usedRandom = true
          return true
        end
        return false
      end)
      replace("GetRandomValue", function(values, ...)
        usedRandom = true
        if type(values) == "table" then return values[1] end
        return values
      end)
      replace("RandomInt", function(minimum) usedRandom = true; return minimum end)
      replace("RandomFloat", function(minimum) usedRandom = true; return minimum end)
      -- Native requirement checks increment a per-frame SessionMapState
      -- counter. Observe eligibility against a detached top-level frame so
      -- catalog reads neither advance that counter nor consume native RNG.
      local originalSession = SessionMapState
      if type(originalSession) == "table" then
        local probeSession = {}
        for key, value in pairs(originalSession) do probeSession[key] = value end
        SessionMapState = probeSession
      end
      local result = table.pack(pcall(callback, ...))
      SessionMapState = originalSession
      for name, original in pairs(originals) do _G[name] = original end
      if not result[1] then error(result[2], 0) end
      return result[2], usedRandom
    end

    local function copyProbeArgs(args)
      local copied = {}
      if type(args) == "table" then
        for key, value in pairs(args) do copied[key] = value end
      end
      return copied
    end

    local function couldBeForced(data, args, otherDoors)
      if type(IsRoomForced) ~= "function" then return true, false end
      local result, usedRandom = nativeProbeWithoutRNG(
        IsRoomForced, CurrentRun, currentSource(), data, copyProbeArgs(args), otherDoors
      )
      -- A random-dependent force decision remains opaque. Keep the same
      -- fail-closed behavior while distinguishing it from a deterministic
      -- native-forced destination in the observation.
      return not not result, usedRandom
    end

    -- An exit's room types come from the region of the room the door already
    -- leads to, so a region transition (native NextRoomSet) offers the next
    -- region's rooms. A native anomaly swap (ChooseNextRoomData with
    -- ForceNextRoomSet "Anomaly") is not the door's region: keep the source's.
    local function regionFor(door, source, args)
      local own = type(door.Room) == "table" and door.Room.RoomSetName or nil
      if own ~= nil and own ~= "Anomaly" and type(RoomSets[own]) == "table" then return own end
      return args.RoomSetName or source.RoomSetName or "F"
    end

    -- Every buildable room of the exit's region, bucketed by room type and by
    -- named miniboss (#832). The game's own selection rules (eligibility,
    -- forced progression, anomaly replacement) choose the preferred pool and
    -- the warning; they never remove a room. A DebugOnly template or a room
    -- whose native probe threw is not buildable.
    local function routeCandidatesWithDiagnostics(door, diagnostics)
      diagnostics = diagnostics or {}
      local function unavailable(reason)
        diagnostics.reason = reason
        return nil
      end
      if not editableDoor(door) then return unavailable("exit_not_editable") end
      local _, safetyReason = routeSourceSafe(door)
      diagnostics.sourceSafety = safetyReason
      if type(RoomSets) ~= "table" then return unavailable("room_sets_unavailable") end
      if type(RoomData) ~= "table" then return unavailable("room_data_unavailable") end
      local source = currentSource()
      if type(source) ~= "table" then return unavailable("source_unavailable") end
      local args = type(door.ChooseRoomArgs) == "table" and door.ChooseRoomArgs or {}
      local roomSetName = regionFor(door, source, args)
      diagnostics.roomSetName = tostring(roomSetName)
      local roomSet = RoomSets[roomSetName]
      if type(roomSet) ~= "table" then return unavailable("room_set_unavailable") end
      diagnostics.roomSetCount = #roomSet
      diagnostics.eligibilityUnavailable = type(IsRoomEligible) ~= "function" or nil

      local otherDoors = {}
      -- Native ChooseNextRoomData receives the complete collapsed exit array
      -- after positional UnavailableDoorIds have been removed. IsRoomForced
      -- may inspect a preassigned room in any remaining sibling slot,
      -- including a later slot. Exclude only this exact door so its existing
      -- destination cannot satisfy its own AlwaysForceOncePerRoom predicate.
      for _, offered in ipairs(nativeOfferedExitDoorArray()) do
        if type(offered) == "table" and offered ~= door
            and type(offered.Room) == "table" then
          otherDoors[#otherDoors + 1] = offered
        end
      end
      local function mark(field, name)
        diagnostics[field] = diagnostics[field] or {}
        diagnostics[field][name] = true
      end
      local result = {}
      local inspected, eligibleCount, ineligibleCount = 0, 0, 0
      for _, roomName in ipairs(roomSet) do
        local data = type(roomName) == "table" and roomName or RoomData[roomName]
        -- Rooms without a selectable type (a pre-boss, an intro) are still
        -- probed: their forced progression warns every other type.
        if type(data) == "table" and not data.DebugOnly then
          local kind = routeKind(data.Name)
          inspected = inspected + 1
          local name = tostring(data.Name)
          -- IsRoomEligible normalizes missing Tags in-place in the supported
          -- build. Probe a shallow descriptor copy so observation stays read-only.
          local probe = {}
          for key, value in pairs(data) do probe[key] = value end
          local eligible, failed, forced, anomaly = false, false, false, false
          if not diagnostics.eligibilityUnavailable then
            local ok, value, usedRandom = pcall(
              nativeProbeWithoutRNG, IsRoomEligible, CurrentRun, source, probe, copyProbeArgs(args)
            )
            if not ok then
              failed = true
              diagnostics.probeErrorRoom = name
              diagnostics.probeError = string.sub(tostring(value), 1, 160)
              mark("probeErrorRooms", name)
            elseif usedRandom then
              -- Opaque eligibility is never sampled; the room stays buildable.
              diagnostics.randomEligibilityRoom = name
              mark("randomEligibilityRooms", name)
            else
              eligible = value and true or false
            end
          end
          if eligible then
            eligibleCount = eligibleCount + 1
            if source.DoAnomalies and data.AllowAnomalyReplacement then
              -- Native ChooseNextRoomData would swap this destination for the
              -- Anomaly room set; a direct build skips that swap.
              anomaly = true
              mark("anomalyReplacementRooms", name)
            else
              local forceOK, value, forceUsesRandom = pcall(couldBeForced, probe, args, otherDoors)
              if not forceOK then
                failed = true
                diagnostics.probeErrorRoom = name
                diagnostics.probeError = string.sub(tostring(value), 1, 160)
                mark("forceProbeErrorRooms", name)
              elseif forceUsesRandom then
                -- A probabilistic native force is not a deterministic progress
                -- lock. Do not advance native RNG merely to inspect the menu.
                diagnostics.randomForceRoom = name
              elseif value then
                forced = true
                diagnostics.forcedRoom = diagnostics.forcedRoom or name
              end
            end
          elseif not failed then
            ineligibleCount = ineligibleCount + 1
          end
          local keys = { kind }
          -- A named miniboss room is also its own exact target.
          if kind == "miniboss" then keys[2] = name end
          if kind == nil then keys = {} end
          for _, key in ipairs(keys) do
            local bucket = result[key]
            if bucket == nil then
              bucket = { all = {}, eligible = {}, forced = {}, anomaly = 0, probeErrors = 0 }
              result[key] = bucket
            end
            if failed then
              bucket.probeErrors = bucket.probeErrors + 1
            else
              bucket.all[#bucket.all + 1] = data
              if eligible then bucket.eligible[#bucket.eligible + 1] = data end
              if forced then bucket.forced[#bucket.forced + 1] = data end
              if anomaly then bucket.anomaly = bucket.anomaly + 1 end
            end
          end
        end
      end
      local function byName(a, b) return tostring(a.Name) < tostring(b.Name) end
      for _, bucket in pairs(result) do
        table.sort(bucket.all, byName)
        table.sort(bucket.eligible, byName)
        table.sort(bucket.forced, byName)
      end
      diagnostics.candidateCountByCategory = {}
      for _, kind in ipairs(routeOrder) do
        diagnostics.candidateCountByCategory[kind] = result[kind] and #result[kind].eligible or 0
      end
      diagnostics.inspectedRoomCount = inspected
      diagnostics.eligibleRoomCount = eligibleCount
      diagnostics.ineligibleRoomCount = ineligibleCount
      diagnostics.reason = "available"
      return result
    end

    local function routeCandidates(door)
      return routeCandidatesWithDiagnostics(door)
    end

    -- The rooms a reservation builds from: native forced progression first,
    -- then native-eligible rooms, then every buildable room of that type.
    local function routeRooms(bucket)
      if type(bucket) ~= "table" then return nil end
      if #bucket.forced > 0 then return bucket.forced end
      if #bucket.eligible > 0 then return bucket.eligible end
      return bucket.all
    end

    -- Every reward this exit could hold (#832). The door's own pool comes
    -- first, then its reference store, then the RunProgress and MetaProgress
    -- pools. The game's own reward rules become a per-reward warning; only a
    -- native probe that throws refuses a reward. Room-level rules of the
    -- door's current room (NoReward, deferred, forced or fixed rewards) are
    -- returned separately: they apply only to an in-place reward edit.
    local function referenceStore(name)
      if type(name) ~= "string" or name == "" then return nil end
      if type(GetRewardStoreData) == "function" then
        local ok, value = pcall(GetRewardStoreData, name)
        if ok and type(value) == "table" then return value end
      end
      return type(RewardStoreData) == "table" and RewardStoreData[name] or nil
    end

    local function evaluateRewardStoreCandidates(opts)
      local diagnostics = opts.diagnostics or {}
      local probeRoom = opts.probeRoom
      local storeName = opts.storeName
      local currentStore = opts.currentStore
      local previously = opts.previously or {}
      local excludedGods = opts.excludedGods or {}
      local siblingGods = opts.siblingGods or {}
      local eligibilityArgs = opts.eligibilityArgs or {}

      local gods, eligibleGods, godEligibilityKnown = {}, {}, false
      local godEligibilityReason = "god_eligibility_unavailable"
      if type(LootData) == "table" then
        for name, data in pairs(LootData) do
          if type(name) == "string" and string.sub(name, -7) == "Upgrade"
              and type(data) == "table" and data.GodLoot == true
              and not data.DebugOnly then
            gods[#gods + 1] = name
          end
        end
        table.sort(gods)
      end
      local godLimit = false
      if #gods > 0 and type(GetEligibleLootNames) == "function" then
        local ok, names, random = pcall(
          nativeProbeWithoutRNG, GetEligibleLootNames, excludedGods
        )
        if ok and type(names) == "table" and not random then
          godEligibilityKnown = true
          godEligibilityReason = nil
          for _, name in pairs(names) do eligibleGods[name] = true end
        elseif random then
          godEligibilityReason = "god_eligibility_requires_rng"
        end
      end
      if #gods > 0 and type(ReachedMaxGods) == "function" then
        local ok, limit, random = pcall(
          nativeProbeWithoutRNG, ReachedMaxGods, excludedGods
        )
        godLimit = ok and not random and limit == true
      end

      local result, byID = {}, {}
      local inspected, ineligible, randomDependent, probeErrors = 0, 0, 0, 0
      local enabledCount, warnedCount, currentEligibleCount = 0, 0, 0
      local currentEligibleIDs = {}
      local function offer(reward, forceLootName, sourceKind)
        local id = forceLootName or reward.ForceLootName or reward.Name
        if type(id) ~= "string" or id == "" then return end
        inspected = inspected + 1
        local refused, warning = nil, nil
        if type(IsRoomRewardEligible) ~= "function" then
          warning = "reward_eligibility_unavailable"
        else
          local probe = {}
          for key, value in pairs(reward) do probe[key] = value end
          local ok, eligible, random = pcall(
            nativeProbeWithoutRNG,
            IsRoomRewardEligible, CurrentRun, probeRoom, probe, previously, eligibilityArgs
          )
          if not ok then
            refused = "reward_eligibility_probe_error"
            probeErrors = probeErrors + 1
            if diagnostics.probeError == nil then
              diagnostics.probeError = string.sub(tostring(eligible), 1, 160)
            end
          elseif random then
            warning = "reward_eligibility_requires_rng"
            randomDependent = randomDependent + 1
          elseif not eligible then
            warning = "reward_not_available"
            ineligible = ineligible + 1
          end
        end
        if refused == nil and warning == nil and forceLootName ~= nil then
          if siblingGods[forceLootName] then
            warning = "reward_not_available"
          elseif not godEligibilityKnown then
            warning = godEligibilityReason or "god_eligibility_unavailable"
          elseif not eligibleGods[forceLootName] then
            warning = godLimit and "god_limit" or "god_not_eligible"
          end
        end
        -- Native ChooseRoomReward refills only its own store, and only once
        -- that store has no eligible entry; any other pool is off-pool.
        if refused == nil and warning == nil and (sourceKind == "other"
            or (sourceKind == "reference" and currentEligibleCount > 0)) then
          warning = "reward_not_in_current_store"
        end
        local candidate = {
          id = id, rewardType = reward.Name,
          forceLoot = forceLootName or reward.ForceLootName,
          reward = reward, enabled = refused == nil, reason = refused, warning = warning,
        }
        if sourceKind == "current" and refused == nil and warning == nil
            and not currentEligibleIDs[id] then
          currentEligibleIDs[id] = true
          currentEligibleCount = currentEligibleCount + 1
        end
        local old = byID[id]
        if old == nil then
          result[#result + 1] = candidate
          byID[id] = #result
        elseif (candidate.enabled and not result[old].enabled)
            or (candidate.enabled and result[old].warning ~= nil and warning == nil) then
          result[old] = candidate
        end
      end
      local scanned = {}
      local function scan(store, sourceKind)
        if type(store) ~= "table" or scanned[store] then return end
        scanned[store] = true
        for _, reward in ipairs(store) do
          if type(reward) == "table" and type(reward.Name) == "string"
              and reward.Name ~= "Story" and reward.Name ~= "Shop"
              and reward.Name ~= "Empty" and reward.Name ~= "Devotion" then
            if reward.Name == "Boon" and reward.ForceLootName == nil and #gods > 0 then
              for _, name in ipairs(gods) do offer(reward, name, sourceKind) end
            else
              offer(reward, nil, sourceKind)
            end
          end
        end
      end
      scan(currentStore, "current")
      scan(referenceStore(storeName), "reference")
      for _, name in ipairs({ "RunProgress", "MetaProgress" }) do
        if name ~= storeName then scan(referenceStore(name), "other") end
      end
      for _, candidate in ipairs(result) do
        if candidate.enabled then enabledCount = enabledCount + 1 end
        if candidate.warning ~= nil then warnedCount = warnedCount + 1 end
      end
      diagnostics.currentStoreEligibleTargetCount = currentEligibleCount
      diagnostics.refillRequired = currentEligibleCount == 0 and type(currentStore) == "table"
      diagnostics.inspectedRewardCount = inspected
      diagnostics.ineligibleRewardCount = ineligible
      diagnostics.randomDependentRewardCount = randomDependent
      diagnostics.probeErrorCount = probeErrors
      diagnostics.candidateCount = enabledCount
      diagnostics.warnedCandidateCount = warnedCount
      diagnostics.disabledCandidateCount = #result - enabledCount
      diagnostics.reason = enabledCount > 0 and "available"
        or (probeErrors > 0 and "reward_eligibility_probe_error") or "no_reward_target"
      return result
    end

    local function rewardCandidatesWithDiagnostics(door, diagnostics, slotIndex)
      diagnostics = diagnostics or {}
      local room = editableDoor(door) and door.Room or nil
      if type(room) ~= "table" then
        diagnostics.reason = "exit_room_unavailable"
        diagnostics.candidateCount = 0
        return {}
      end
      diagnostics.roomName = tostring(room.Name or "")
      local isCageSlot = slotIndex ~= nil
      local locked = nil
      if not isCageSlot then
        locked = room.NoReward and "room_no_reward"
          or (room.DeferReward and "room_reward_deferred")
          or ((room.ForcedReward ~= nil or room.ForcedFirstReward ~= nil)
            and "room_has_forced_reward")
          or ((room.ChosenRewardType == "Story" or room.ChosenRewardType == "Shop"
            or room.ChosenRewardType == "Empty" or room.ChosenRewardType == "Devotion")
            and "room_has_fixed_reward_category") or nil
      end

      local storeName = room.RewardStoreName
      diagnostics.storeName = type(storeName) == "string" and storeName or ""
      local stores = type(CurrentRun) == "table" and CurrentRun.RewardStores or nil
      local currentStore = type(stores) == "table" and stores[storeName] or nil
      diagnostics.storeCount = type(currentStore) == "table" and #currentStore or 0
      if locked == nil and (type(storeName) ~= "string" or storeName == "") then
        locked = "reward_store_name_missing"
      end
      if locked == nil and type(currentStore) ~= "table" then
        locked = "reward_store_unavailable"
      end
      diagnostics.roomWarning = locked

      local previously, excludedGods, siblingGods = {}, {}, {}
      local function addPrevious(rewardType, forceLootName)
        if type(rewardType) ~= "string" or rewardType == "" then return end
        previously[#previously + 1] = {
          RewardType = rewardType, ForceLootName = forceLootName,
        }
        if rewardType == "Boon" and type(forceLootName) == "string" and forceLootName ~= "" then
          if not siblingGods[forceLootName] then
            excludedGods[#excludedGods + 1] = forceLootName
            siblingGods[forceLootName] = true
          end
        end
      end
      local source = currentSource()
      if type(source) == "table" and type(source.OfferedRewards) == "table" then
        for objectId, offered in pairs(source.OfferedRewards) do
          if objectId ~= door.ObjectId and type(offered) == "table" then
            addPrevious(offered.Type, offered.ForceLootName)
          end
        end
      end
      if isCageSlot then
        for _, otherDoor in ipairs(nativeOfferedExitDoorArray()) do
          local otherCages = doorCageRewards(otherDoor)
          if otherCages ~= nil then
            for index, entry in ipairs(otherCages) do
              if (otherDoor ~= door or index ~= slotIndex) and type(entry) == "table" then
                addPrevious(entry.RewardType, entry.ForceLootName)
              end
            end
          end
        end
      end

      local probeRoom = room
      if isCageSlot then
        probeRoom = {}
        for key, value in pairs(room) do probeRoom[key] = value end
        probeRoom.NoReward = false
      end

      return evaluateRewardStoreCandidates({
        diagnostics = diagnostics,
        probeRoom = probeRoom,
        storeName = storeName,
        currentStore = currentStore,
        previously = previously,
        excludedGods = excludedGods,
        siblingGods = siblingGods,
        eligibilityArgs = { Door = door },
      })
    end

    local function rewardCandidates(door, slotIndex)
      return rewardCandidatesWithDiagnostics(door, nil, slotIndex)
    end

    local function rewardCandidatesForWheelWithDiagnostics(wheel, diagnostics)
      diagnostics = diagnostics or {}
      if not editableShipWheel(wheel) then
        diagnostics.reason = "exit_room_unavailable"
        diagnostics.candidateCount = 0
        return {}
      end
      local room = wheel.Room
      diagnostics.roomName = tostring(room.Name or "")
      local storeName = wheel.RewardStoreName
        or (type(CurrentRun) == "table" and CurrentRun.NextRewardStoreName) or "RunProgress"
      diagnostics.storeName = type(storeName) == "string" and storeName or ""
      local stores = type(CurrentRun) == "table" and CurrentRun.RewardStores or nil
      local currentStore = type(stores) == "table" and stores[storeName] or nil
      diagnostics.storeCount = type(currentStore) == "table" and #currentStore or 0
      local locked = nil
      if type(storeName) ~= "string" or storeName == "" then
        locked = "reward_store_name_missing"
      elseif type(currentStore) ~= "table" then
        locked = "reward_store_unavailable"
      end
      diagnostics.roomWarning = locked

      local previously, excludedGods, siblingGods = {}, {}, {}
      for _, otherWheel in pairs(type(MapState) == "table" and MapState.ShipWheels or {}) do
        if otherWheel ~= wheel and editableShipWheel(otherWheel)
            and type(otherWheel.ChosenRewardType) == "string" then
          previously[#previously + 1] = {
            RewardType = otherWheel.ChosenRewardType,
            ForceLootName = otherWheel.ForceLootName,
          }
          if otherWheel.ChosenRewardType == "Boon"
              and type(otherWheel.ForceLootName) == "string"
              and otherWheel.ForceLootName ~= ""
              and not siblingGods[otherWheel.ForceLootName] then
            excludedGods[#excludedGods + 1] = otherWheel.ForceLootName
            siblingGods[otherWheel.ForceLootName] = true
          end
        end
      end

      local probeRoom = {}
      for key, value in pairs(room) do probeRoom[key] = value end
      probeRoom.NoReward = false

      return evaluateRewardStoreCandidates({
        diagnostics = diagnostics,
        probeRoom = probeRoom,
        storeName = storeName,
        currentStore = currentStore,
        previously = previously,
        excludedGods = excludedGods,
        siblingGods = siblingGods,
        eligibilityArgs = { IgnoreForcedReward = true },
      })
    end

    -- Why native routing would not pick this room. A warning only (#832).
    local function roomUnavailableReason(data, door, routeDiagnostics)
      routeDiagnostics = routeDiagnostics or {}
      local name = tostring(data.Name or "")
      if routeDiagnostics.randomEligibilityRooms
          and routeDiagnostics.randomEligibilityRooms[name] then
        return "room_eligibility_requires_rng"
      end

      local run = type(CurrentRun) == "table" and CurrentRun or {}
      local source = currentSource() or {}
      local args = type(door) == "table" and type(door.ChooseRoomArgs) == "table"
        and door.ChooseRoomArgs or {}
      if type(args.ExcludedNames) == "table" and args.ExcludedNames[name] then
        return "room_excluded_by_exit_rules"
      end
      if type(args.ExcludedTypes) == "table" and args.ExcludedTypes[data.Type] then
        return "room_excluded_by_exit_rules"
      end
      if type(args.ExcludedRewards) == "table" and type(data.RewardTypes) == "table"
          and #data.RewardTypes > 0 and type(ContainsAll) == "function"
          and ContainsAll(args.ExcludedRewards, data.RewardTypes) then
        return "room_excluded_by_exit_rules"
      end
      if type(args.RequireTags) == "table" and type(ContainsAll) == "function"
          and (type(data.Tags) ~= "table" or not ContainsAll(data.Tags, args.RequireTags)) then
        return "room_required_tags_missing"
      end
      if source.Name == name then return "room_same_as_source" end
      local linkedTarget = source.LinkedRoom == name
      if not linkedTarget and type(source.LinkedRooms) == "table"
          and type(Contains) == "function" then
        linkedTarget = Contains(source.LinkedRooms, name)
      end
      if data.RequiresLinked and not linkedTarget then
        return "room_linked_route_required"
      end
      if source.RequireWingEndMiniBoss and data.WingEndRoom
          and not data.WingEndMiniBoss and not data.AllowAsAnyWingEnd then
        return "room_wrong_wing_end"
      end
      if not source.RequireWingEndMiniBoss and data.WingEndRoom
          and data.WingEndMiniBoss and not data.AllowAsAnyWingEnd then
        return "room_miniboss_wing_required"
      end
      if args.OutdoorRequiresIndoorTag and type(source.Tags) == "table"
          and type(Contains) == "function" and Contains(source.Tags, "Outdoor")
          and (type(data.Tags) ~= "table" or not Contains(data.Tags, "Indoor")) then
        return "room_requires_indoor"
      end
      local depth = number(run.BiomeDepthCache)
      if data.ForceAtBiomeDepthMin ~= nil and depth < data.ForceAtBiomeDepthMin then
        return "biome_depth_too_low"
      end
      if data.ForceAtBiomeDepth ~= nil and depth ~= data.ForceAtBiomeDepth then
        return depth < data.ForceAtBiomeDepth and "biome_depth_too_low"
          or "biome_depth_too_high"
      end
      if data.MaxCreationsPerRoom ~= nil
          and type(source.RoomCreations) == "table" and source.RoomCreations[name] ~= nil
          and number(source.RoomCreations[name]) >= data.MaxCreationsPerRoom then
        return "room_max_creations_per_room"
      end
      if data.MaxAppearancesThisRun ~= nil
          and type(run.RoomCountCache) == "table" and run.RoomCountCache[name] ~= nil
          and number(run.RoomCountCache[name]) >= data.MaxAppearancesThisRun then
        return "room_max_appearances_this_run"
      end
      if data.MaxAppearancesThisBiome ~= nil
          and type(run.BiomeRoomCountCache) == "table" and run.BiomeRoomCountCache[name] ~= nil
          and number(run.BiomeRoomCountCache[name]) >= data.MaxAppearancesThisBiome then
        return "max_appearances_this_biome"
      end
      if data.MaxCreationsThisRun ~= nil
          and type(run.RoomCreations) == "table" and run.RoomCreations[name] ~= nil
          and number(run.RoomCreations[name]) >= data.MaxCreationsThisRun then
        return "max_creations_this_run"
      end
      if data.GameStateRequirements ~= nil and type(IsGameStateEligible) == "function" then
        local probeData = {}
        for key, value in pairs(data) do probeData[key] = value end
        local ok, eligible, usedRandom = pcall(
          nativeProbeWithoutRNG, IsGameStateEligible, probeData,
          data.GameStateRequirements, copyProbeArgs(args)
        )
        if not ok then return "room_eligibility_probe_error" end
        if usedRandom then return "room_eligibility_requires_rng" end
        if not eligible then return "game_state_requirements" end
      elseif data.GameStateRequirements ~= nil then
        return "game_state_requirements"
      end
      return "native_ineligible"
    end

        local function stableValueSignature(value, depth)
      if type(value) ~= "table" then return tostring(value) end
      local keys = {}
      for key in pairs(value) do keys[#keys + 1] = key end
      table.sort(keys, function(a, b)
        local left, right = tostring(a), tostring(b)
        if left == right then return type(a) < type(b) end
        return left < right
      end)
      local parts = {}
      for _, key in ipairs(keys) do
        local item = value[key]
        local encoded
        if type(item) == "table" then
          encoded = depth > 0 and stableValueSignature(item, depth - 1) or identity(item)
        else
          encoded = tostring(item)
        end
        parts[#parts + 1] = type(key) .. ":" .. tostring(key) .. "=" .. encoded
      end
      return "{" .. table.concat(parts, ";") .. "}"
    end

    local function catalogContextSignature()
      local run = type(CurrentRun) == "table" and CurrentRun or {}
      local source = currentSource() or {}
      local hero = currentHero() or {}
      local game = type(GameState) == "table" and GameState or {}
      local parts = {
        tostring(run.BiomeDepthCache), tostring(run.RunDepthCache),
        tostring(run.EncounterDepth), tostring(run.BiomeEncounterDepth),
        tostring(run.LastDevotionDepth), tostring(run.EnteredBiomes),
        tostring(run.NumRerolls),
        tostring(run.MaxGodsPerRun), tostring(run.NextRewardStoreName),
        tostring(run.ActiveBounty), tostring(run.IsDreamRun),
        stableValueSignature(run.RoomsEntered, 1),
        stableValueSignature(run.RoomCreations, 1),
        stableValueSignature(run.RoomCountCache, 1),
        stableValueSignature(run.BiomeRoomCountCache, 1),
        stableValueSignature(run.LootTypeHistory, 1),
        stableValueSignature(source.UnavailableDoorIds, 1),
        stableValueSignature(source.RoomCreations, 1),
        stableValueSignature(source.OfferedRewards, 2),
        stableValueSignature(source.NextRoomSet, 1),
        stableValueSignature(source.LinkedRooms, 1),
        stableValueSignature(source.PredeterminedDoorRooms, 1),
        tostring(source.DoAnomalies), tostring(source.RoomSetName),
        tostring(source.ForceNextRoomSet), tostring(source.UsePreviousRoomSet),
        tostring(source.PersistentRoomForDoors), tostring(source.RequireWingEndMiniBoss),
        stableValueSignature(hero.Traits, 2),
        stableValueSignature(hero.Weapons, 2),
        stableValueSignature(game.TextLinesRecord, 1),
        stableValueSignature(game.EncountersCompletedCache, 1),
        stableValueSignature(game.EncountersOccurredCache, 1),
        stableValueSignature(game.WorldUpgrades, 1),
        stableValueSignature(game.WorldUpgradesAdded, 1),
        stableValueSignature(game.LifetimeResourcesGained, 1),
        stableValueSignature(game.PackagedBountyClears, 1),
        tostring(game.CompletedRunsCache),
      }
      for _, offered in ipairs(nativeOfferedExitDoorArray()) do
        parts[#parts + 1] = tostring(offered.ObjectId) .. ":" .. routeSignature(offered)
          .. ":" .. stableValueSignature(offered.ChooseRoomArgs, 2)
        local storeName = type(offered.Room) == "table" and offered.Room.RewardStoreName or nil
        local store = type(run.RewardStores) == "table" and run.RewardStores[storeName] or nil
        parts[#parts + 1] = tostring(storeName) .. ":" .. stableValueSignature(store, 2)
      end
      local wheels = type(MapState) == "table" and type(MapState.ShipWheels) == "table"
        and MapState.ShipWheels or nil
      if wheels ~= nil then
        local wheelKeys = {}
        for id, wheel in pairs(wheels) do
          if editableShipWheel(wheel) then wheelKeys[#wheelKeys + 1] = id end
        end
        table.sort(wheelKeys, function(a, b) return number(a) < number(b) end)
        for _, id in ipairs(wheelKeys) do
          local wheel = wheels[id]
          parts[#parts + 1] = "wheel:" .. tostring(id) .. ":" .. wheelSignature(wheel)
          local storeName = wheel.RewardStoreName or run.NextRewardStoreName or "RunProgress"
          local store = type(run.RewardStores) == "table" and run.RewardStores[storeName] or nil
          parts[#parts + 1] = tostring(storeName) .. ":" .. stableValueSignature(store, 2)
        end
      end
      return table.concat(parts, "|")
    end

    -- The single warning shown on a room-type target (#832): the game's own
    -- routing for this exit, then forced progression elsewhere, then why
    -- native routing would not pick this type.
    local function routeWarning(bucket, door, diagnostics)
      if diagnostics.sourceSafety ~= nil and diagnostics.sourceSafety ~= "safe" then
        return diagnostics.sourceSafety
      end
      if #bucket.eligible == 0 then
        if diagnostics.eligibilityUnavailable then return "room_eligibility_unavailable" end
        return roomUnavailableReason(bucket.all[1], door, diagnostics)
      end
      if diagnostics.forcedRoom ~= nil and #bucket.forced == 0 then
        return "native_forced_room_present"
      end
      if bucket.anomaly >= #bucket.eligible then return "source_anomaly_replacement" end
      return nil
    end

    local function buildDoorTargetCatalog(door, slotIndex)
      local targets = setmetatable({}, arrayMeta)
      local diagnostics = {
        roomName = tostring(door.Room and door.Room.Name or ""),
        reward = {},
        routes = {},
      }
      local enabledCount = 0
      for _, candidate in ipairs(rewardCandidatesWithDiagnostics(door, diagnostics.reward, slotIndex)) do
        targets[#targets + 1] = {
          kind = "reward", id = candidate.id, enabled = candidate.enabled,
          reason = candidate.reason, warning = candidate.warning,
        }
        if candidate.enabled then enabledCount = enabledCount + 1 end
      end
      local routes = routeCandidatesWithDiagnostics(door, diagnostics.routes)
      local currentKind = routeKind(door.Room.Name)
      local currentListed = false
      local function addRoom(id, bucket, acceptsReward)
        local rooms = routeRooms(bucket)
        local enabled = #rooms > 0
        targets[#targets + 1] = {
          kind = "roomCategory", id = id, enabled = enabled, acceptsReward = acceptsReward,
          reason = not enabled and (bucket.probeErrors > 0
            and "room_eligibility_probe_error" or "no_room_route") or nil,
          warning = enabled and routeWarning(bucket, door, diagnostics.routes) or nil,
        }
        if enabled then enabledCount = enabledCount + 1 end
        -- A refused or room-only category cannot offer an in-place reward
        -- edit, so it still leaves "current" for that operation.
        if enabled and acceptsReward and (id == currentKind or id == door.Room.Name) then
          currentListed = true
        end
      end
      for _, kind in ipairs(type(routes) == "table" and routeOrder or {}) do
        if routes[kind] ~= nil then
          addRoom(kind, routes[kind], kind == "combat" or kind == "miniboss")
          if kind == "miniboss" then
            local names = {}
            for key in pairs(routes) do
              if key ~= kind and routeKind(key) == kind then names[#names + 1] = key end
            end
            table.sort(names)
            for _, name in ipairs(names) do addRoom(name, routes[name], true) end
          end
        end
      end
      if not currentListed then
        -- The door's own category has no reward submenu. Its reward can
        -- still change in place, without building a different room.
        targets[#targets + 1] = {
          kind = "roomCategory", id = "current", enabled = true, acceptsReward = true,
        }
        enabledCount = enabledCount + 1
      end
      diagnostics.targetCount = #targets
      diagnostics.enabledTargetCount = enabledCount
      diagnostics.disabledTargetCount = #targets - enabledCount
      diagnostics.reason = enabledCount > 0 and "available" or "no_legal_target"
      return targets, diagnostics
    end

    local function targetCatalogForDoor(door, doorToken, refresh, contextSignature)
      local cached = targetCatalogs[door]
      if not refresh and type(cached) == "table" and cached.doorToken == doorToken
          and cached.contextSignature == contextSignature then
        return cached.targets, cached.diagnostics
      end
      local targets, diagnostics = buildDoorTargetCatalog(door, nil)
      targetCatalogs[door] = {
        doorToken = doorToken,
        contextSignature = contextSignature,
        targets = targets,
        diagnostics = diagnostics,
      }
      return targets, diagnostics
    end

    local function targetCatalogForDoorSlot(door, slotIndex, doorToken, refresh, contextSignature)
      local slotCache = cageCatalogs[door]
      if type(slotCache) ~= "table" then
        slotCache = {}
        cageCatalogs[door] = slotCache
      end
      local cached = slotCache[slotIndex]
      if not refresh and type(cached) == "table" and cached.doorToken == doorToken
          and cached.contextSignature == contextSignature then
        return cached.targets, cached.diagnostics
      end
      local targets, diagnostics = buildDoorTargetCatalog(door, slotIndex)
      slotCache[slotIndex] = {
        doorToken = doorToken,
        contextSignature = contextSignature,
        targets = targets,
        diagnostics = diagnostics,
      }
      return targets, diagnostics
    end

    local function targetCatalogForWheel(wheel, wheelToken, refresh, contextSignature)
      local cached = wheelCatalogs[wheel]
      if not refresh and type(cached) == "table" and cached.doorToken == wheelToken
          and cached.contextSignature == contextSignature then
        return cached.targets, cached.diagnostics
      end
      local targets = setmetatable({}, arrayMeta)
      local diagnostics = {
        roomName = tostring(wheel.Room and wheel.Room.Name or ""),
        reward = {},
        routes = { reason = "ship_wheel_reward_only" },
      }
      local enabledCount = 0
      for _, candidate in ipairs(rewardCandidatesForWheelWithDiagnostics(wheel, diagnostics.reward)) do
        targets[#targets + 1] = {
          kind = "reward", id = candidate.id, enabled = candidate.enabled,
          reason = candidate.reason, warning = candidate.warning,
        }
        if candidate.enabled then enabledCount = enabledCount + 1 end
      end
      targets[#targets + 1] = {
        kind = "roomCategory", id = "current", enabled = true, acceptsReward = true,
      }
      enabledCount = enabledCount + 1
      diagnostics.targetCount = #targets
      diagnostics.enabledTargetCount = enabledCount
      diagnostics.disabledTargetCount = #targets - enabledCount
      diagnostics.reason = enabledCount > 0 and "available" or "no_legal_target"
      wheelCatalogs[wheel] = {
        doorToken = wheelToken,
        contextSignature = contextSignature,
        targets = targets,
        diagnostics = diagnostics,
      }
      return targets, diagnostics
    end

    local function rewardCandidate(door, target, slotIndex)
      for _, candidate in ipairs(rewardCandidates(door, slotIndex)) do
        if candidate.id == target and candidate.enabled then return candidate end
      end
      return nil
    end

    local function rewardCandidateForWheel(wheel, target)
      for _, candidate in ipairs(rewardCandidatesForWheelWithDiagnostics(wheel)) do
        if candidate.id == target and candidate.enabled then return candidate end
      end
      return nil
    end

    -- A category reservation has not selected a concrete room yet. Project
    -- the chosen reward, which the late commit forces, or else only a native
    -- generic category icon; never display a candidate's name, boon, NPC icon
    -- or reward as a false promise.
    local function previewRoom(door, route, reward)
      local proxy = {}
      for key, value in pairs(door.Room) do proxy[key] = value end
      proxy.Reward = nil
      proxy.CageRewards = nil
      proxy.ChosenRewardType = nil
      proxy.ForceLootName = nil
      proxy.ForceBoonChosenTrait = nil
      proxy.RewardStoreName = nil
      proxy.RewardOverrides = nil
      proxy.RewardPreviewIcon = nil
      proxy.RewardPreviewFx = nil
      proxy.Encounter = nil
      proxy.NextRoomSet = nil
      proxy.NextRoomSetNoGenerate = nil
      if type(reward) == "table" then
        proxy.Reward = reward.reward
        proxy.ChosenRewardType = reward.rewardType
        proxy.ForceLootName = reward.forceLoot
        proxy.RewardPreviewOverride = nil
        return proxy
      end
      -- These three animation names are owned by the supported game's
      -- CreateDoorRewardPreview/RewardPresentation native renderer.
      proxy.RewardPreviewOverride = route == "shop" and "ShopPreview"
        or (route == "story" and "StoryPreview" or "ExitPreview")
      return proxy
    end

    local function hasRouteLease()
      for door, lease in pairs(leases) do
        if lease.kind == "roomCategory" and activeLease(door) ~= nil then return true end
      end
      return false
    end

    local function releaseDoorHooksIfUnused()
      if not hasRouteLease() then
        releaseHook("CreateDoorRewardPreview")
        for door in pairs(cageLeases) do
          if hasAnyCageLease(door) then return end
        end
        releaseHook("LeaveRoom")
      end
    end

    local restoreReward, restoreCageReward, restoreShipWheelReward
    local function clearSource(source, committedDoor)
      local cleanupFailed = false
      for door, lease in pairs(leases) do
        if lease.sourceRoom == source then
          local restore = door ~= committedDoor and activeLease(door) == lease
          -- Revoke every source-room lease before presentation cleanup: a
          -- broken native icon callback cannot prevent the paid door transit.
          leases[door] = nil
          if restore then
            local ok
            if lease.kind == "reward" then
              ok = pcall(restoreReward, door, lease)
            elseif lease.kind == "roomCategory" then
              ok = pcall(function()
                if doorCageRewards(door) ~= nil then setExtraCagePreviewAlpha(door, 1) end
                refreshPreview(door)
              end)
            else
              ok = false
            end
            if not ok then cleanupFailed = true end
          end
        end
      end
      for door, doorSlots in pairs(cageLeases) do
        if type(doorSlots) == "table" then
          for slotIndex, lease in pairs(doorSlots) do
            if type(lease) == "table" and lease.sourceRoom == source then
              local active = activeCageLease(door, slotIndex) == lease
              doorSlots[slotIndex] = nil
              if active and door == committedDoor then
                -- A preview owns its physical cage only. Publish the reward
                -- when native door use commits this exact slot, preserving
                -- all offerings already recorded by native or sibling owners.
                if type(MapState) == "table" and type(MapState.OfferedRewards) == "table"
                    and type(lease.appliedRewardType) == "string" then
                  MapState.OfferedRewards[lease.appliedRewardType] = true
                end
              elseif active then
                local ok = pcall(restoreCageReward, door, slotIndex, lease)
                if not ok then cleanupFailed = true end
              end
            end
          end
        end
      end
      for wheel, lease in pairs(wheelLeases) do
        if type(lease) == "table" and lease.sourceRoom == source then
          local restore = activeWheelLease(wheel) == lease
          wheelLeases[wheel] = nil
          if restore then
            local ok = pcall(restoreShipWheelReward, wheel, lease)
            if not ok then cleanupFailed = true end
          end
        end
      end
      releaseDoorHooksIfUnused()
      if cleanupFailed then M.featureErrors.worldActions = "hades2.error.worldActionUnavailable" end
    end

    local function contains(list, wanted)
      if type(list) ~= "table" then return false end
      for _, value in pairs(list) do if value == wanted then return true end end
      return false
    end

    local function prepareFallbackEncounter(run, target)
      if type(target) ~= "table" or target.Encounter ~= nil
          or target.Encounters ~= nil or target.MultipleEncountersData ~= nil then
        return false
      end
      if ForceNextEncounter ~= nil or run.ForceNextEncounterData ~= nil then
        return false
      end
      if type(target.LegalEncounters) ~= "table" or type(EncounterData) ~= "table"
          or type(IsEncounterEligible) ~= "function" or type(SetupEncounter) ~= "function" then
        return false
      end
      local candidates, probed = {}, {}
      for _, encounterName in ipairs(target.LegalEncounters) do
        local data = type(encounterName) == "string" and EncounterData[encounterName] or nil
        if type(data) == "table" then
          candidates[#candidates + 1] = data
          if probed[encounterName] == nil then
            local probe = {}
            for key, value in pairs(data) do probe[key] = value end
            local ok, eligible, usedRandom = pcall(
              nativeProbeWithoutRNG, IsEncounterEligible, run, target, probe
            )
            if not ok or usedRandom or eligible then
              return false
            end
            probed[encounterName] = true
          end
        end
      end
      if #candidates == 0 then return false end
      local chosen = GetRandomValue(candidates)
      if type(chosen) ~= "table" then error("World exit route encounter setup failed") end
      local encounter = SetupEncounter(chosen, target)
      if type(encounter) ~= "table" then error("World exit route encounter setup failed") end
      target.Encounter = encounter
      return true
    end

    local function setupExplicitReward(run, room, previously, door, candidate)
      room.Reward = type(DeepCopyTable) == "function"
        and DeepCopyTable(candidate.reward) or candidate.reward
      room.ChosenRewardType = candidate.rewardType
      room.ForceLootName = candidate.forceLoot
      room.RewardOverrides = type(room.Reward) == "table" and room.Reward.Overrides or nil
      room.RewardPreviewOverride = nil
      room.DeferReward = nil
      -- A named boon is already resolved. Native SetupRoomReward would read
      -- the previous offer for this door in Ephyra and replace its god.
      local namedBoon = candidate.rewardType == "Boon" and candidate.forceLoot ~= nil
      if not namedBoon and type(SetupRoomReward) == "function" then
        SetupRoomReward(run, room, previously, { Door = door })
      end
    end

    local function materializeRoute(run, door, lease)
      local routes = routeCandidates(door)
      local candidates = routeRooms(type(routes) == "table" and routes[lease.target] or nil)
      if type(candidates) ~= "table" or #candidates == 0 then
        error("World exit route has no buildable room")
      end
      local data = GetRandomValue(candidates)
      if type(data) ~= "table" then error("World exit route has no native destination") end
      local source = lease.sourceRoom
      local roomOverrides = type(source) == "table" and source.NextRoomOverrides or nil
      local target = CreateRoom(data, {
        SkipChooseReward = true, SkipChooseEncounter = true, RoomOverrides = roomOverrides,
      })
      if type(target) ~= "table" then error("World exit route creation failed") end
      target.NeedsReward = true
      local originalRoom = door.Room
      local storeName = target.IndividualRewardStore
      local invalidOverrides = type(RewardStoreData) == "table" and RewardStoreData.InvalidOverrides or nil
      if storeName == nil and target.ForcedRewardStore ~= nil
          and not contains(invalidOverrides, target.ForcedRewardStore) then
        storeName = target.ForcedRewardStore
      end
      storeName = storeName or originalRoom.RewardStoreName or run.NextRewardStoreName
      if storeName == nil and type(ChooseNextRewardStore) == "function" then
        storeName = ChooseNextRewardStore(run)
      end
      target.RewardStoreName = storeName
      local previously = {}
      for objectId, offered in pairs(type(source) == "table" and source.OfferedRewards or {}) do
        if objectId ~= door.ObjectId and type(offered) == "table" and offered.Type ~= nil then
          previously[#previously + 1] = {
            RewardType = offered.Type, ForceLootName = offered.ForceLootName,
          }
        end
      end
      local chosen = lease.reward
      if type(chosen) == "table" then
        setupExplicitReward(run, target, previously, door, chosen)
      elseif not target.NoReward and not target.DeferReward and type(ChooseRoomReward) == "function" then
        if type(storeName) ~= "string" then error("World exit reward store is unavailable") end
        target.ChosenRewardType = ChooseRoomReward(
          run, target, storeName, previously, { Door = door }
        )
        if target.ChosenRewardType ~= nil and type(SetupRoomReward) == "function" then
          SetupRoomReward(run, target, previously, {
            Door = door, IgnoreForceLootName = target.IgnoreForceLootName,
          })
        end
      end
      target.NeedsReward = false
      if target.MaxCageRewards ~= nil then
        target.CageRewards = {}
        local count = (type(source) == "table" and tonumber(source.NumDoorCageRewards)) or 2
        if count > target.MaxCageRewards then count = target.MaxCageRewards end
        if count < 1 then count = 1 end
        local startSlot = 1
        if type(chosen) == "table" then
          local entry = { RewardType = chosen.rewardType, ForceLootName = chosen.forceLoot }
          target.CageRewards[1] = entry
          previously[#previously + 1] = entry
          startSlot = 2
        end
        for slotIndex = startSlot, count do
          if type(ChooseRoomReward) == "function" then
            local cageRoom = {}
            for key, value in pairs(target) do cageRoom[key] = value end
            cageRoom.NeedsReward = true
            cageRoom.NoReward = false
            cageRoom.ForceLootName = nil
            cageRoom.Reward = nil
            cageRoom.RewardOverrides = nil
            cageRoom.ChosenRewardType = ChooseRoomReward(
              run, cageRoom, cageRoom.RewardStoreName, previously
            )
            if cageRoom.ChosenRewardType ~= nil and type(SetupRoomReward) == "function" then
              SetupRoomReward(run, cageRoom, previously, {
                Door = door, IgnoreForceLootName = cageRoom.IgnoreForceLootName,
              })
            end
            local entry = {
              RewardType = cageRoom.ChosenRewardType,
              ForceLootName = cageRoom.ForceLootName,
            }
            target.CageRewards[#target.CageRewards + 1] = entry
            previously[#previously + 1] = entry
          end
        end
      end
      if target.UseOptionalOverrides and type(target.OptionalOverrides) == "table" then
        for key, value in pairs(target.OptionalOverrides) do target[key] = value end
      end
      local usedFallbackEncounter = prepareFallbackEncounter(run, target)
      -- Assign is the only native graph write. The LeaveRoom owner will
      -- release leases after this succeeds, or restore the exact native
      -- graph if assignment/preparation throws after the door was paid for.
      AssignRoomToExitDoor(door, target)
      return target, usedFallbackEncounter
    end

    local function installDoorCommitHook()
      requireFunctions("exact world exit commit", { "LeaveRoom" })
      if not owns("LeaveRoom") then
        installHook("LeaveRoom", function(original, run, door, ...)
          local source = currentSource()
          local lease = activeLease(door)
          if type(lease) == "table" and lease.kind == "roomCategory" then
            -- Native AttemptUseDoor already checked access and may have paid a
            -- health/encounter cost. Failing a late destination preparation
            -- must never strand the player before native LeaveRoom. Keep the
            -- original generated destination as the safe transition fallback.
            local originalRoom = door.Room
            local offered = snapshotDoorMap(source, "OfferedRewards", door.ObjectId)
            local exitRooms = snapshotDoorMap(source, "ExitDoorRooms", door.ObjectId)
            local allowReroll = snapshotField(door, "AllowReroll")
            local canReroll = snapshotField(door, "CanBeRerolled")
            local materializedRoom, usedFallbackEncounter = nil, false
            local ok, reason = pcall(function()
              if run ~= CurrentRun or lease.run ~= run or lease.sourceRoom ~= source then
                error("World exit route lost its native owner")
              end
              materializedRoom, usedFallbackEncounter = materializeRoute(run, door, lease)
            end)
            if not ok then
              -- CreateRoom and reward setup can consume native RNG/counts.
              -- Never attempt a fabricated rewind; discard this reservation
              -- and let the game's already-generated room finish normally.
              door.Room = originalRoom
              restoreDoorMap(source, "OfferedRewards", door.ObjectId, offered)
              restoreDoorMap(source, "ExitDoorRooms", door.ObjectId, exitRooms)
              restoreField(door, "AllowReroll", allowReroll)
              restoreField(door, "CanBeRerolled", canReroll)
              M.featureErrors.worldActions = "hades2.error.worldActionUnavailable"
              if type(DebugPrint) == "function" then
                pcall(DebugPrint, { Text = "MGT World Actions route fallback: " .. tostring(reason) })
              end
            else
              if type(materializedRoom) == "table" and materializedRoom.CloseDoorsOnUse
                  and type(materializedRoom.Name) == "string" and materializedRoom.Name ~= ""
                  and materializedRoom.Name ~= "N_Hub"
                  and (type(source) ~= "table" or materializedRoom.Name ~= source.Name)
                  and type(run.ClosedDoors) == "table" then
                run.ClosedDoors[materializedRoom.Name] = nil
              end
              if usedFallbackEncounter and type(materializedRoom) == "table"
                  and type(materializedRoom.Encounter) == "table"
                  and type(RecordEncounter) == "function" then
                RecordEncounter(run, materializedRoom.Encounter)
              end
              M.featureErrors.worldActions = nil
            end
          end
          clearSource(source, door)
          -- Keep the yieldable native transition outside pcall.
          return original(run, door, ...)
        end)
      end
    end

    local function requireRouteFunctions()
      requireFunctions("exact world exit route", {
        "CreateDoorRewardPreview", "LeaveRoom", "CreateRoom", "AssignRoomToExitDoor",
        "GetRandomValue", "IsRoomEligible", "IsRoomForced",
      })
    end

    local function installRouteHooks()
      requireRouteFunctions()
      if not owns("CreateDoorRewardPreview") then
        installHook("CreateDoorRewardPreview", function(original, door, ...)
          local lease = activeLease(door)
          if type(lease) ~= "table" or lease.kind ~= "roomCategory" then
            return original(door, ...)
          end
          local actual = door.Room
          door.Room = previewRoom(door, lease.target, lease.reward)
          local reply = table.pack(pcall(original, door, ...))
          door.Room = actual
          if not reply[1] then error(reply[2], 0) end
          return table.unpack(reply, 2, reply.n)
        end)
      end
      installDoorCommitHook()
    end

    local function leaseToken(doorToken, roomID, rewardID)
      nextLease = nextLease + 1
      return table.concat({ doorToken, roomID, rewardID or "", tostring(nextLease) }, ":")
    end

    local function snapshotReward(door)
      local room, source = door.Room, currentSource()
      local snapshot = { fields = {}, door = {}, source = source }
      for _, key in ipairs(rewardFields) do snapshot.fields[key] = snapshotField(room, key) end
      snapshot.door.AllowReroll = snapshotField(door, "AllowReroll")
      snapshot.door.CanBeRerolled = snapshotField(door, "CanBeRerolled")
      snapshot.offered = snapshotDoorMap(source, "OfferedRewards", door.ObjectId)
      snapshot.exitRoom = snapshotDoorMap(source, "ExitDoorRooms", door.ObjectId)
      return snapshot
    end

    restoreReward = function(door, lease, operation)
      local room, source = door.Room, lease.sourceRoom
      for _, key in ipairs(rewardFields) do restoreField(room, key, lease.snapshot.fields[key]) end
      restoreField(door, "AllowReroll", lease.snapshot.door.AllowReroll)
      restoreField(door, "CanBeRerolled", lease.snapshot.door.CanBeRerolled)
      restoreDoorMap(source, "OfferedRewards", door.ObjectId, lease.snapshot.offered)
      restoreDoorMap(source, "ExitDoorRooms", door.ObjectId, lease.snapshot.exitRoom)
      refreshUsePrompt(door, operation)
      -- Explicit Trainer Cancel/unused-sibling cleanup restores the native
      -- snapshot; it is not an external reroll of this physical exit.
      local observed = doorObservations[door]
      if observed and observed.physical == physicalTokenFor(door) then
        observed.signature = routeSignature(door)
      end
      refreshPreview(door, operation)
    end

    local function applyReward(door, candidate, doorToken, roomID)
      local lease = {
        kind = "reward", target = candidate.id, room = roomID, rewardID = candidate.id,
        doorToken = doorToken, physicalDoorToken = doorToken,
        run = CurrentRun, hero = currentHero(), sourceRoom = currentSource(),
        snapshot = snapshotReward(door),
      }
      lease.leaseToken = leaseToken(doorToken, roomID, candidate.id)
      local room = door.Room
      setupExplicitReward(CurrentRun, room, {}, door, candidate)
      -- The installed native AssignRoomToExitDoor assumes ExitDoorRooms exists.
      -- Create it only at mutation time; the lease restores prior absence.
      lease.sourceRoom.ExitDoorRooms = lease.sourceRoom.ExitDoorRooms or {}
      AssignRoomToExitDoor(door, room)
      lease.appliedRewardType = room.ChosenRewardType
      lease.appliedForceLoot = room.ForceLootName
      lease.appliedReward = room.Reward
      lease.appliedSignature = routeSignature(door)
      leases[door] = lease
      refreshPreview(door)
      return lease
    end

    restoreCageReward = function(door, slotIndex, lease, operation)
      local cageRewards = doorCageRewards(door)
      if type(cageRewards) == "table" and type(lease.snapshot) == "table" then
        cageRewards[slotIndex] = lease.snapshot.entry
        restoreField(door, "AllowReroll", lease.snapshot.door.AllowReroll)
        restoreField(door, "CanBeRerolled", lease.snapshot.door.CanBeRerolled)
      end
      local slotObservations = cageObservations[door]
      local observed = type(slotObservations) == "table" and slotObservations[slotIndex] or nil
      local physicalDoor = physicalTokenFor(door)
      if observed and physicalDoor and observed.physical == physicalDoor .. ":cage:" .. tostring(slotIndex) then
        observed.signature = cageSlotSignature(door, slotIndex)
      end
      refreshCageSlotPreview(door, slotIndex, operation)
    end

    local function applyCageReward(door, slotIndex, candidate, slotToken, roomID)
      local cageRewards = doorCageRewards(door)
      local existing = type(cageRewards) == "table" and cageRewards[slotIndex] or nil
      if type(existing) ~= "table" then error("World exit reward slot is unavailable") end
      installDoorCommitHook()
      local snapshotEntry = {}
      for key, value in pairs(existing) do snapshotEntry[key] = value end
      local lease = {
        kind = "cageReward", slotIndex = slotIndex,
        target = candidate.id, room = roomID, rewardID = candidate.id,
        doorToken = slotToken,
        run = CurrentRun, hero = currentHero(), sourceRoom = currentSource(),
        snapshot = {
          entry = snapshotEntry,
          door = {
            AllowReroll = snapshotField(door, "AllowReroll"),
            CanBeRerolled = snapshotField(door, "CanBeRerolled"),
          },
        },
      }
      lease.leaseToken = leaseToken(slotToken, roomID, candidate.id)
      local updated = {}
      for key, value in pairs(existing) do updated[key] = value end
      updated.RewardType = candidate.rewardType
      updated.ForceLootName = candidate.forceLoot
      cageRewards[slotIndex] = updated
      lease.appliedRewardType = updated.RewardType
      lease.appliedForceLoot = updated.ForceLootName
      lease.appliedSignature = cageSlotSignature(door, slotIndex)
      local doorSlots = cageLeases[door]
      if type(doorSlots) ~= "table" then
        doorSlots = {}
        cageLeases[door] = doorSlots
      end
      doorSlots[slotIndex] = lease
      refreshCageSlotPreview(door, slotIndex)
      return lease
    end

    restoreShipWheelReward = function(wheel, lease, operation)
      if type(wheel) ~= "table" or type(lease.snapshot) ~= "table" then return end
      restoreField(wheel, "ChosenRewardType", lease.snapshot.ChosenRewardType)
      restoreField(wheel, "ForceLootName", lease.snapshot.ForceLootName)
      restoreField(wheel, "AllowReroll", lease.snapshot.AllowReroll)
      restoreField(wheel, "CanBeRerolled", lease.snapshot.CanBeRerolled)
      local observed = wheelObservations[wheel]
      if observed and observed.physical == physicalTokenForWheel(wheel) then
        observed.signature = wheelSignature(wheel)
      end
      if editableShipWheel(wheel) then
        refreshWheelPreview(wheel, operation)
      end
    end

    local function applyShipWheelReward(wheel, candidate, wheelToken, roomID)
      local lease = {
        kind = "shipWheel",
        target = candidate.id, room = roomID, rewardID = candidate.id,
        doorToken = wheelToken,
        run = CurrentRun, hero = currentHero(), sourceRoom = currentSource(),
        snapshot = {
          ChosenRewardType = snapshotField(wheel, "ChosenRewardType"),
          ForceLootName = snapshotField(wheel, "ForceLootName"),
          AllowReroll = snapshotField(wheel, "AllowReroll"),
          CanBeRerolled = snapshotField(wheel, "CanBeRerolled"),
        },
      }
      lease.leaseToken = leaseToken(wheelToken, roomID, candidate.id)
      wheel.ChosenRewardType = candidate.rewardType
      wheel.ForceLootName = candidate.forceLoot
      lease.appliedRewardType = wheel.ChosenRewardType
      lease.appliedForceLoot = wheel.ForceLootName
      lease.appliedSignature = wheelSignature(wheel)
      wheelLeases[wheel] = lease
      refreshWheelPreview(wheel)
      return lease
    end

    local function applyRoute(door, roomID, reward, callerToken)
      installRouteHooks()
      local physicalDoorToken = tokenFor(door)
      local lease = {
        kind = "roomCategory", target = roomID, room = roomID,
        reward = reward, rewardID = reward and reward.id or nil,
        doorToken = callerToken, physicalDoorToken = physicalDoorToken,
        run = CurrentRun, hero = currentHero(), sourceRoom = currentSource(),
        originalRoom = door.Room, signature = routeSignature(door),
      }
      lease.leaseToken = leaseToken(callerToken, roomID, lease.rewardID)
      leases[door] = lease
      local ok, failure = pcall(refreshPreview, door)
      if not ok then
        leases[door] = nil
        if doorCageRewards(door) ~= nil then setExtraCagePreviewAlpha(door, 1) end
        releaseDoorHooksIfUnused()
        error(failure, 0)
      end
      if doorCageRewards(door) ~= nil then setExtraCagePreviewAlpha(door, 0) end
      return lease
    end

    local function releaseExitLease(target, lease, operation)
      if lease.kind == "shipWheel" then
        wheelLeases[target.wheel] = nil
        restoreShipWheelReward(target.wheel, lease, operation)
        return
      end
      local door = target.door
      if lease.kind == "cageReward" then
        local doorSlots = cageLeases[door]
        if type(doorSlots) == "table" then doorSlots[lease.slotIndex] = nil end
        restoreCageReward(door, lease.slotIndex, lease, operation)
      else
        leases[door] = nil
        if lease.kind == "reward" then
          restoreReward(door, lease, operation)
        else
          if doorCageRewards(door) ~= nil then setExtraCagePreviewAlpha(door, 1, operation) end
          refreshPreview(door, operation)
        end
      end
      releaseDoorHooksIfUnused()
    end

    -- One Apply carries a room type and an optional reward (#832). A reward
    -- for the room type the door already leads to edits that room in place;
    -- any other room type is a reservation built when the player walks
    -- through. Only what cannot be built is refused.
    local function preflightApply(params)
      local target = findTarget(params.doorToken)
      local roomID, rewardID = params.room, params.reward
      if type(roomID) ~= "string" or roomID == "" then error("World exit target is invalid") end
      if target.kind == "shipWheel" then
        local wheel = target.wheel
        if roomID ~= "current" or type(rewardID) ~= "string" or rewardID == "" then
          error("World exit target is invalid")
        end
        local reward = rewardCandidateForWheel(wheel, rewardID)
        if reward == nil then error("World exit reward is unavailable") end
        return target, "shipWheel", reward, activeWheelLease(wheel)
      end
      local door = target.door
      local previous = activeLease(door)
      if previous ~= nil and previous.doorToken ~= params.doorToken then
        error("World exit already has an active lease")
      end
      if target.kind == "cageSlot" then previous = previous or activeCageLease(door, target.slotIndex) end
      local reward = nil
      if rewardID ~= nil then
        reward = type(rewardID) == "string" and rewardCandidate(door, rewardID, target.slotIndex) or nil
        if reward == nil then error("World exit reward is unavailable") end
      end
      if reward ~= nil and (roomID == "current" or roomID == door.Room.Name
          or roomID == routeKind(door.Room.Name)) then
        if target.kind == "cageSlot" then
          requireFunctions("exact world exit commit", { "LeaveRoom" })
          return target, "cageReward", reward, previous
        end
        requireFunctions("exact world exit reward", { "AssignRoomToExitDoor" })
        return target, "reward", reward, previous
      end
      if roomID == "current" then error("World exit target is invalid") end
      if target.kind == "cageSlot" and hasAnyCageLease(door, target.slotIndex) then
        error("World exit already has an active lease")
      end
      local routes = routeCandidates(door)
      local rooms = routeRooms(type(routes) == "table" and routes[roomID] or nil)
      if type(rooms) ~= "table" or #rooms == 0 then error("World exit room type is unavailable") end
      requireRouteFunctions()
      return target, "roomCategory", reward, previous
    end

    local function apply(params)
      local target, mode, reward, previous = preflightApply(params)
      -- Restore the native baseline only after B has passed preflight. Undo
      -- for B then restores the original exit, including an absent map entry.
      -- The one-shot ledger classifies a failure after this boundary as unknown.
      if previous ~= nil then
        runtimeState.protectMutation(function(operation)
          local object = target.wheel or target.door
          local room = object.Room
          local collection = target.wheel and "ShipWheels" or "OfferedExitDoors"
          local function requireExactExit()
            operation.enter()
            for _, candidate in pairs(MapState[collection] or {}) do
              if candidate == object and candidate.Room == room then return end
            end
            error("World exit changed during native restoration")
          end
          local function presentationIdentity()
            if target.wheel then return wheelSignature(object) end
            if target.slotIndex then return cageSlotSignature(object, target.slotIndex) end
            return routeSignature(object)
          end
          requireExactExit()
          releaseExitLease(target, previous, {
            enter = requireExactExit, presentationIdentity = presentationIdentity,
          })
          requireExactExit()
        end, { "session", "run", "hero", "room", "map" })
      end
      if mode == "shipWheel" then
        local wheel = target.wheel
        applyShipWheelReward(wheel, reward, tokenForWheel(wheel), params.room)
      elseif mode == "cageReward" then
        local door = target.door
        applyCageReward(door, target.slotIndex, reward, tokenForCageSlot(door, target.slotIndex), params.room)
      elseif mode == "reward" then
        local door = target.door
        applyReward(door, reward, tokenFor(door), params.room)
      else
        local door = target.door
        local callerToken = target.kind == "cageSlot"
          and tokenForCageSlot(door, target.slotIndex) or tokenFor(door)
        applyRoute(door, params.room, reward, callerToken)
      end
    end

    local function preflightCancel(params)
      local target = findTarget(params.doorToken)
      if type(params.leaseToken) ~= "string" then
        error("World exit lease is invalid or stale")
      end
      if target.kind == "shipWheel" then
        local lease = activeWheelLease(target.wheel)
        if type(lease) ~= "table" or lease.leaseToken ~= params.leaseToken then
          error("World exit lease is invalid or stale")
        end
        return target, lease
      end
      if target.kind == "cageSlot" then
        local slotLease = activeCageLease(target.door, target.slotIndex)
        if type(slotLease) == "table" and slotLease.leaseToken == params.leaseToken then
          return target, slotLease
        end
      end
      local lease = activeLease(target.door)
      if type(lease) ~= "table" or lease.leaseToken ~= params.leaseToken then
        error("World exit lease is invalid or stale")
      end
      return target, lease
    end

    local function cancel(params)
      return runtimeState.protectMutation(function(operation)
        local target, lease = preflightCancel(params)
        operation.enter()
        releaseExitLease(target, lease, operation)
      end, { "session", "run", "hero", "room", "map" })
    end

    local function preflightOccurrenceApply(params)
      if type(params.target) ~= "string" or occurrenceTargets[params.target] == nil
          or CurrentRun == nil or currentHero() == nil then
        error("World occurrence target is unavailable")
      end
      if M.nextOccurrenceTarget ~= nil or M.nextOccurrenceToken ~= nil then
        M.occurrenceRouting.liveOwner()
      end
      if M.nextOccurrenceTarget ~= nil or M.nextOccurrenceToken ~= nil then
        error("World occurrence already has an active lease")
      end
      if not M.occurrenceRouting.availableFor(params.target) then
        error("World occurrence target is unavailable")
      end
      return params.target
    end

    local function applyOccurrence(params)
      local target = preflightOccurrenceApply(params)
      local token = params.requestId
      M.nextOccurrenceTarget = target
      M.nextOccurrenceToken = token
      M.occurrenceRouting.report("waiting", currentSource())
      M.occurrenceRouting.ownerRun = CurrentRun
      M.occurrenceRouting.ownerHero = type(CurrentRun) == "table" and CurrentRun.Hero or nil
      M.occurrenceRouting.roomClaim = nil
      M.occurrenceRouting.encounterClaim = nil
      M.featureErrors.nextOccurrence = nil
      reconcileDesired(true, "nextOccurrence")
      if anyDesired() then installGuard() elseif not anyRuntimeActive() then releaseGuard() end
      return token
    end

    local function preflightOccurrenceCancel(params)
      if M.nextOccurrenceTarget ~= nil then M.occurrenceRouting.liveOwner() end
      if type(params.leaseToken) == "string" and params.leaseToken == M.lastConsumedNextOccurrenceToken then
        return nil
      end
      if type(params.leaseToken) ~= "string" or params.leaseToken == ""
          or M.nextOccurrenceTarget == nil or M.nextOccurrenceToken ~= params.leaseToken then
        error("World occurrence lease is invalid or stale")
      end
      return M.nextOccurrenceTarget
    end

    local function cancelOccurrence(params)
      if preflightOccurrenceCancel(params) == nil then return end
      M.occurrenceRouting.report("cancelled", currentSource())
      M.nextOccurrenceTarget = nil
      M.nextOccurrenceToken = nil
      M.occurrenceRouting.roomClaim = nil
      M.occurrenceRouting.encounterClaim = nil
      M.occurrenceRouting.ownerRun = nil
      M.occurrenceRouting.ownerHero = nil
      M.featureErrors.nextOccurrence = nil
      reconcileDesired(true, "nextOccurrence")
      if anyDesired() then installGuard() elseif not anyRuntimeActive() then releaseGuard() end
    end

    local wheelSideOrder = { left = 1, forward = 2, right = 3 }
    local function observe(includeTargets)
      local exits = setmetatable({}, arrayMeta)
      local result = { exits = exits }
      if M.nextOccurrenceTarget ~= nil then M.occurrenceRouting.liveOwner() end
      if M.nextOccurrenceTarget ~= nil and M.nextOccurrenceToken ~= nil then
        result.occurrence = {
          target = M.nextOccurrenceTarget,
          leaseToken = M.nextOccurrenceToken,
          reason = M.occurrenceRouting.decision and M.occurrenceRouting.decision.reason or "waiting",
        }
      end
      if type(MapState) ~= "table"
          or (type(MapState.OfferedExitDoors) ~= "table" and type(MapState.ShipWheels) ~= "table")
          or currentSource() == nil or currentHero() == nil then return result end
      -- Sparse Host replies may omit a full catalog request, but sibling door
      -- rewards/routes and run eligibility can still change in place. A cheap
      -- state fingerprint refreshes cached catalogs only when those inputs do.
      local contextSignature = catalogContextSignature()
      local doors = {}
      for _, door in pairs(type(MapState.OfferedExitDoors) == "table" and MapState.OfferedExitDoors or {}) do
        if editableDoor(door) then doors[#doors + 1] = door end
      end
      table.sort(doors, function(a, b) return number(a.ObjectId) < number(b.ObjectId) end)
      for doorOrdinal, door in ipairs(doors) do
        local doorLease = activeLease(door)
        local cageRewards = doorCageRewards(door)
        if cageRewards ~= nil then
          for slotIndex, entry in ipairs(cageRewards) do
            local slotToken = tokenForCageSlot(door, slotIndex)
            local targets, targetDiagnostics = targetCatalogForDoorSlot(
              door, slotIndex, slotToken, includeTargets == true, contextSignature
            )
            local lease = activeCageLease(door, slotIndex) or doorLease
            exits[#exits + 1] = {
              doorToken = slotToken, objectId = door.ObjectId,
              exitKind = "cageReward", doorOrdinal = doorOrdinal, slotIndex = slotIndex,
              roomName = door.Room.Name,
              roomKind = routeKind(door.Room.Name) or "",
              reward = (type(entry) == "table" and (entry.ForceLootName or entry.RewardType)) or "",
              rewardWarning = targetDiagnostics.reward and targetDiagnostics.reward.roomWarning or nil,
              targets = targets,
              targetDiagnostics = targetDiagnostics,
              activeLease = type(lease) == "table" and {
                room = lease.room, reward = lease.rewardID, leaseToken = lease.leaseToken,
              } or nil,
            }
          end
        else
          local doorToken = tokenFor(door)
          local targets, targetDiagnostics = targetCatalogForDoor(
            door, doorToken, includeTargets == true, contextSignature
          )
          -- What the door holds now, as the game reports it; an unbuilt
          -- room-type reservation is reported only as the active lease.
          exits[#exits + 1] = {
            doorToken = doorToken, objectId = door.ObjectId,
            exitKind = "door", doorOrdinal = doorOrdinal,
            roomName = door.Room.Name,
            roomKind = routeKind(door.Room.Name) or "",
            reward = door.Room.ForceLootName or door.Room.ChosenRewardType or "",
            rewardWarning = targetDiagnostics.reward and targetDiagnostics.reward.roomWarning or nil,
            targets = targets,
            targetDiagnostics = targetDiagnostics,
            activeLease = type(doorLease) == "table" and {
              room = doorLease.room, reward = doorLease.rewardID, leaseToken = doorLease.leaseToken,
            } or nil,
          }
        end
      end
      local wheels = {}
      for _, wheel in pairs(type(MapState.ShipWheels) == "table" and MapState.ShipWheels or {}) do
        if editableShipWheel(wheel) then wheels[#wheels + 1] = wheel end
      end
      table.sort(wheels, function(a, b)
        local sa = wheelSideOrder[wheelSide(a)] or 9
        local sb = wheelSideOrder[wheelSide(b)] or 9
        if sa ~= sb then return sa < sb end
        return number(a.ObjectId) < number(b.ObjectId)
      end)
      for _, wheel in ipairs(wheels) do
        local wheelToken = tokenForWheel(wheel)
        local targets, targetDiagnostics = targetCatalogForWheel(
          wheel, wheelToken, includeTargets == true, contextSignature
        )
        local lease = activeWheelLease(wheel)
        exits[#exits + 1] = {
          doorToken = wheelToken, objectId = wheel.ObjectId,
          exitKind = "shipWheel", wheelSide = wheelSide(wheel),
          roomName = wheel.Room.Name,
          roomKind = "",
          reward = wheel.ForceLootName or wheel.ChosenRewardType or "",
          rewardWarning = targetDiagnostics.reward and targetDiagnostics.reward.roomWarning or nil,
          targets = targets,
          targetDiagnostics = targetDiagnostics,
          activeLease = type(lease) == "table" and {
            room = lease.room, reward = lease.rewardID, leaseToken = lease.leaseToken,
          } or nil,
        }
      end
      for index, row in ipairs(exits) do row.ordinal = index end
      return result
    end

    local function restoreLeases()
      -- Explicit Trainer teardown must retain uncertainty from native restore
      -- callbacks. Paid native door transit has its separate warning owner.
      return runtimeState.protectMutation(function(operation)
        for door, lease in pairs(leases) do
          local expectedDoorToken = type(lease) == "table" and (lease.physicalDoorToken or lease.doorToken) or nil
          if type(lease) == "table" and lease.run == CurrentRun
              and lease.sourceRoom == currentSource() and expectedDoorToken == tokenFor(door) then
            operation.enter()
            if lease.kind == "reward" then restoreReward(door, lease, operation)
            elseif lease.kind == "roomCategory" then
              leases[door] = nil
              if doorCageRewards(door) ~= nil then setExtraCagePreviewAlpha(door, 1, operation) end
              refreshPreview(door, operation)
            end
          end
          leases[door] = nil
        end
        for door, doorSlots in pairs(cageLeases) do
          if type(doorSlots) == "table" then
            for slotIndex, lease in pairs(doorSlots) do
              if type(lease) == "table" and lease.run == CurrentRun
                  and lease.sourceRoom == currentSource()
                  and lease.doorToken == tokenForCageSlot(door, slotIndex) then
                operation.enter()
                restoreCageReward(door, slotIndex, lease, operation)
              end
              doorSlots[slotIndex] = nil
            end
          end
          cageLeases[door] = nil
        end
        for wheel, lease in pairs(wheelLeases) do
          if type(lease) == "table" and lease.run == CurrentRun
              and lease.sourceRoom == currentSource()
              and lease.doorToken == tokenForWheel(wheel) then
            operation.enter()
            restoreShipWheelReward(wheel, lease, operation)
          end
          wheelLeases[wheel] = nil
        end
      end, { "session", "run", "hero", "room", "map" })
    end
    local function release()
      local ok, message = true
      if not M.terminalActionUnknown then ok, message = pcall(restoreLeases) end
      -- Unrestored leases have no authority over later door callbacks.
      if M.terminalActionUnknown or not ok then
        leases = setmetatable({}, { __mode = "k" })
        cageLeases = setmetatable({}, { __mode = "k" })
        wheelLeases = setmetatable({}, { __mode = "k" })
      end
      releaseHook("CreateDoorRewardPreview")
      releaseHook("LeaveRoom")
      if not ok then error(message, 0) end
    end

    local function available()
      return currentSource() ~= nil and currentHero() ~= nil
        and M.nativeFunctionsAvailable({
          "AssignRoomToExitDoor", "CreateDoorRewardPreview", "LeaveRoom",
          "CreateRoom", "GetRandomValue", "IsRoomEligible", "IsRoomForced",
        })
    end

    return {
      observe = observe, available = available, release = release,
      apply = apply, cancel = cancel,
      preflightApply = preflightApply, preflightCancel = preflightCancel,
      applyOccurrence = applyOccurrence, cancelOccurrence = cancelOccurrence,
      preflightOccurrenceApply = preflightOccurrenceApply,
      preflightOccurrenceCancel = preflightOccurrenceCancel,
    }
  end)()

  -- ManaLogic.lua (supported build): ManaDelta owns the direct Mana write.
  -- Keep its spend-only work, including mana-spend powers/Hex charge, recovery
  -- eligibility and reservation, but omit the balance debit. Positive deltas,
  -- zero and non-trainer-owned calls still take the native entry point.
  M.manaSpendFunctions = { "ManaDelta", "GetHeroMaxAvailableMana", "HeraManaRestoreEligible",
    "ClearCastRestoreEligible", "GetHeroTrait", "CallFunctionName", "thread",
    "CheckOnManaSpendPowers", "killTaggedThreads", "ManaRegen", "HeroHasTrait",
    "ReserveMana", "ChaosManaDrainPresentation", "UpdateWeaponMana", "UpdateManaMeterUI",
    "EmptyWeaponCharge", "GetManaCost", "GetHeroTraitValues", "ShallowCopyTable", "MergeTables",
    "ApplyEffect", "ChargeSpell", "IsEmpty", "CreateAnimation" }
  M.manaStage = setmetatable({}, { __mode = "k" })
  -- Protected counterpart of ManaLogic.CheckOnManaSpendPowers. The two
  -- explicitly named repayment owners must not pay back a debit that never
  -- happened. Keep the native effect/callback dispatch and charge reaction.
  -- This captured operation owns its choice across a native callback yield,
  -- even if the user disables Infinite Magick before it finishes.
  function M.protectedManaSpendPowers(delta, args)
    local applied = {}
    for _, action in pairs(GetHeroTraitValues("OnManaSpendAction")) do
      if action.EffectName ~= nil or action.EffectNames ~= nil then
        local names = ShallowCopyTable(action.EffectNames) or {}
        local effectArgs = ShallowCopyTable(action.Args) or {}
        if action.EffectName then
          table.insert(names, action.EffectName)
          table.insert(effectArgs, action.Args)
        end
        for index, name in pairs(names) do
          local properties = MergeTables(EffectData[name].EffectData, effectArgs[index])
          ApplyEffect({ DestinationId = CurrentRun.Hero.ObjectId, Id = CurrentRun.Hero.ObjectId,
            EffectName = name, DataProperties = properties })
        end
      end
      local name = action.FunctionName
      if name and not applied[name] and (not args.ManaDrain or action.ManaDrainTriggers) then
        if name == "CheckClearCastManaRefund" then
          -- PowersLogic:3968–3982. Preserve the native eligibility and
          -- animation, but omit ManaOverTimeRefund for this unpaid cost.
          local source = args.Source
          local invalid = source == "WeaponStaffSwing" or source == "WeaponStaffSwing2"
            or source == "WeaponStaffSwing3" or source == "WeaponStaffDash" or source == "WeaponAxe3"
          if (not IsEmpty(MapState.ClearCastWeapons) or ClearCastRestoreEligible(delta))
              and (not invalid or CurrentRun.Hero.ActiveEffects.ClearCastPoseidon
                or CurrentRun.Hero.ActiveEffects.ClearCast) then
            CreateAnimation({ Name = action.FunctionArgs.AnimationName, DestinationId = CurrentRun.Hero.ObjectId })
          end
        elseif name ~= "CheckOverTimeManaRefund" then
          -- KeepsakeLogic:491–512. Without a paid debit, neither the refund
          -- nor the native refund-budget consumption is due.
          CallFunctionName(name, action.FunctionArgs, delta, args)
        end
        applied[name] = true
      end
    end
    if not args.ManaDrain then ChargeSpell(delta, args) end
  end
  local function installMana()
    requireFunctions("infinite mana", M.manaSpendFunctions)
    if M.infiniteMana then return end
    installHook("EmptyWeaponCharge", function(original, weaponData, stageReached, stageData, ...)
      local pending = SessionMapState.PendingStageManaRefund
      local name = weaponData.Name
      if not M.infiniteMana or stageReached < 1 or not stageData.ManaCost
          or stageData.SkipManaSpendOnFire or (weaponData.CheckPostFireFail and FrameState[name .. "PostFireFail"])
          or not pending[name] then return original(weaponData, stageReached, stageData, ...) end
      local threadID = coroutine.running()
      local previous = M.manaStage[threadID]
      local record = { run = CurrentRun, pending = pending, name = name,
        delta = -GetManaCost(weaponData, false, { ManaCostOverride = stageData.ManaCost }) }
      M.manaStage[threadID] = record
      local results = table.pack(original(weaponData, stageReached, stageData, ...))
      if M.manaStage[threadID] == record then M.manaStage[threadID] = previous end
      return table.unpack(results, 1, results.n)
    end)
    installHook("ManaDelta", function(original, delta, args)
      if not M.infiniteMana or not finite(delta) or delta >= 0 then return original(delta, args) end
      args = args or {}
      -- ReserveMana deliberately clamps current Mana to the newly reserved
      -- capacity; that is not an ordinary spend.
      if args.ReserveMana then return original(delta, args) end
      local hero = CurrentRun.Hero
      if hero.Mana + delta < 0 then
        if HeraManaRestoreEligible(delta) then
          local trait = GetHeroTrait("HeraManaBoon")
          CallFunctionName("CheckHeraManaRestore", trait.LastMomentManaRechargeArgs, delta)
          delta = 0
        elseif ClearCastRestoreEligible(delta) then
          local trait = GetHeroTrait("PoseidonManaBoon")
          local actions = trait.OnWeaponFiredFunctions
          if actions and actions.FunctionName then
            CallFunctionName(actions.FunctionName, nil, actions.FunctionArgs, { Force = true })
          end
          thread(CheckOnManaSpendPowers, delta, args)
          return
        end
      end
      if hero.Mana <= 0 and delta < 0 then return end
      if delta < 0 then
        local threadID = coroutine.running()
        local stage = M.manaStage[threadID]
        if stage and not stage.consumed and stage.run == CurrentRun and stage.pending == SessionMapState.PendingStageManaRefund
            and delta == stage.delta then
          -- Native EmptyWeaponCharge immediately refunds this same staged
          -- cost when PendingStageManaRefund is set. It was never paid.
          local omitted = hero.Mana - math.max(0, math.ceil(hero.Mana + delta))
          local remainder = stage.pending[stage.name] - omitted
          stage.pending[stage.name] = remainder > 0 and remainder or nil
          stage.consumed = true
        end
      end
      if math.ceil(hero.Mana + delta) >= 0 and delta < 0 then
        if not args.IgnoreSpend or args.ManaDrain then
          thread(M.protectedManaSpendPowers, delta, args)
        end
        killTaggedThreads("ManaRegenInterval")
        thread(ManaRegen)
      end
      if HeroHasTrait("ChaosManaFocusCurse") and delta < 0 and not args.ReserveMana and not args.IgnoreSpend then
        ReserveMana(math.abs(delta), "ManaFocusCurse")
        thread(ChaosManaDrainPresentation)
      end
      -- No Mana threshold was crossed by the protected debit; a zero delta
      -- would force a native eligibility recheck and replay out-of-mana
      -- reactions. Actual recovery/reservation already owns its updates.
      if delta == 0 then UpdateWeaponMana(0) end
      UpdateManaMeterUI()
    end)
    M.infiniteMana = true
  end
  local function installDamage()
    requireFunctions("damage multiplier", { "CalculateDamageMultipliers" })
    if owns("CalculateDamageMultipliers") then return end
    installHook("CalculateDamageMultipliers", function(original, attacker, victim, weaponData, triggerArgs)
      local result = original(attacker, victim, weaponData, triggerArgs)
      local hero = M.runtimeOwners.hero()
      if M.damageMultiplierLocked and hero ~= nil and attacker == hero then return result * M.damageMultiplier end
      return result
    end)
  end
  M.moneySpendFunctions = { "round", "thread", "CheckQuestStatus", "CallFunctionName", "ResourceSpendPresentation" }
  local function installEconomy()
    requireResources()
    requireFunctions("resource modifiers", { "AddResource", "SpendResource" })
    if M.desiredFeatures.infiniteMoney then requireFunctions("non-consuming gold", M.moneySpendFunctions) end
    installHook("AddResource", function(original, id, amount, source, args)
      if finite(amount) and amount > 0 and source ~= trainerSource then
        if id == "Money" and M.moneyMultiplierEnabled then amount = amount * M.moneyMultiplier
        elseif id ~= "Money" and M.resourceMultiplierEnabled then
          local _, _, allowed = M.catalogProjection.resourceCatalog()
          if allowed[id] then amount = amount * M.resourceMultiplier end
        end
      end
      local result = original(id, amount, source, args)
      enforceResource(id)
      return result
    end)
    installHook("SpendResource", function(original, id, amount, source, args)
      if M.infiniteMoney and id == "Money" and source ~= trainerSource and source ~= "DionysusBank"
          and finite(amount) and amount > 0 then
        -- ResourceLogic.lua: affordability, rounded spend accounting, quests.
        -- BankGold transfers principal, which is later returned by the boon;
        -- it is not a purchase and must still transfer the actual balance.
        -- Native callbacks/presentation are independent of the balance write.
        local balance = GameState.Resources[id]
        if balance == nil or balance < amount then return false end
        args = args or {}
        local rounded = round(amount)
        if not args.NoLifetimeEffect then
          GameState.LifetimeResourcesSpent[id] = (GameState.LifetimeResourcesSpent[id] or 0) + rounded
        end
        CurrentRun.ResourcesSpent[id] = (CurrentRun.ResourcesSpent[id] or 0) + rounded
        if not args.SkipQuestStatusCheck then thread(CheckQuestStatus) end
        local data = ResourceData[id]
        if data.OnSpentFunctionName ~= nil then
          CallFunctionName(data.OnSpentFunctionName, id, amount, source, args)
        end
        if not data.SkipResourceSpendPresentation and not args.SkipResourceSpendPresentation then
          thread(ResourceSpendPresentation, id, amount, args)
        end
        return true
      end
      if M.resourceLocks[id] ~= nil and finite(amount) and amount > 0 then
        -- Preserve the game's spend path/presentations without consuming the
        -- locked currency.  Passing zero is safer than spending then writing
        -- the save-backed resource table back after the fact.
        local result = original(id, 0, source, args)
        enforceResource(id)
        return result
      end
      local result = original(id, amount, source, args)
      enforceResource(id)
      return result
    end)
  end
  M.rerollCurrency = (function()
    local pending = setmetatable({}, { __mode = "k" })
    local functions = { "UpdateRerollUI", "AttemptPanelReroll", "AttemptReroll", "AddInputBlock",
      "HideTopMenuScreenTooltips", "IncrementTableValue", "RandomSynchronize", "InvalidateCheckpoint",
      "PreRerollPanelPresentation", "PostRerollPanelPresentation", "CallFunctionName", "wait",
      "RemoveInputBlock", "thread", "RerollSpendPresentation", "RandomInt",
      "PreRerollPresentation", "PostRerollPresentation" }
    local function supported()
      return M.nativeFunctionsAvailable(functions)
    end
    local function pendingSpend()
      return pending[coroutine.running()]
    end
    -- InteractLogic.lua: the two native entry points own direct NumRerolls
    -- writes. These branches preserve the accepted action, cost history,
    -- input blocks, RNG/checkpoint and yielding native presentations without
    -- executing the debit. No counter restoration is attached to the HUD.
    local function panelWithoutDebit(screen, button)
      local afterCost = CurrentRun.NumRerolls - button.Cost
      AddInputBlock({ Name = "AttemptPanelReroll" })
      HideTopMenuScreenTooltips({})
      CurrentRun.CurrentRoom.SpentRerolls = CurrentRun.CurrentRoom.SpentRerolls or {}
      if button.RerollId then
        IncrementTableValue(CurrentRun.CurrentRoom.SpentRerolls, button.RerollId, RerollCosts.ReuseIncrement)
      end
      UpdateRerollUI(CurrentRun.NumRerolls)
      RandomSynchronize(afterCost)
      InvalidateCheckpoint()
      if button.RerollFunctionName ~= nil then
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
    local function doorWithoutDebit(run, target)
      local afterCost = run.NumRerolls - 1
      UpdateRerollUI(run.NumRerolls)
      thread(RerollSpendPresentation, 1)
      RandomSynchronize(afterCost)
      local room = target.Room
      if room.CageRewards ~= nil then
        target.RerollIndex = RandomInt(1, #room.CageRewards)
        target.RerollFunctionName = "AttemptRerollFieldsDoor"
      end
      AddInputBlock({ Name = "AttemptReroll" })
      PreRerollPresentation(run, target)
      CallFunctionName(target.RerollFunctionName, run, target)
      PostRerollPresentation(run, target)
      InvalidateCheckpoint()
      RemoveInputBlock({ Name = "AttemptReroll" })
    end
    local function install()
      M.infiniteRerolls = M.desiredFeatures.infiniteRerolls
      if M.infiniteRerolls then requireFunctions("non-consuming rerolls", functions) end
      if M.rerollsLock ~= nil then
        requireFunctions("reroll lock", { "UpdateRerollUI" })
        installHook("UpdateRerollUI", function(original, value)
          if M.rerollsLock ~= nil and M.runtimeOwners.rerollsAvailable() then
            CurrentRun.NumRerolls, value = M.rerollsLock, M.rerollsLock
          end
          return original(value)
        end)
      else releaseHook("UpdateRerollUI") end
      if M.infiniteRerolls or M.desiredFeatures.forceEnableRerolls then
        requireFunctions("panel reroll owner", { "AttemptPanelReroll" })
        installHook("AttemptPanelReroll", function(original, screen, button, ...)
          local cost = type(button) == "table" and button.Cost or nil
          if M.infiniteRerolls and M.runtimeOwners.rerollsAvailable() and finite(cost)
              and cost > 0 and CurrentRun.NumRerolls >= cost and not ScreenState.InTransition then
            local threadID = coroutine.running()
            local previous = pending[threadID]
            local spend = { retained = true }
            pending[threadID] = spend
            local results = table.pack(runtimeState.forceRerolls.attemptPanelReroll(
              panelWithoutDebit, screen, button, ...))
            if pending[threadID] == spend then pending[threadID] = previous end
            return table.unpack(results, 1, results.n)
          end
          return runtimeState.forceRerolls.attemptPanelReroll(original, screen, button, ...)
        end, "session")
      else releaseHook("AttemptPanelReroll") end
      if M.infiniteRerolls then
        installHook("AttemptReroll", function(original, run, target, ...)
          if run == CurrentRun and M.runtimeOwners.rerollsAvailable() and run.NumRerolls > 0
              and target ~= nil and target.CanBeRerolled and target.RerollFunctionName ~= nil
              and M.infiniteRerolls then
            return doorWithoutDebit(run, target)
          end
          return original(run, target, ...)
        end, "session")
      else releaseHook("AttemptReroll") end
    end
    local function release()
      releaseHook("UpdateRerollUI")
      releaseHook("AttemptPanelReroll")
      releaseHook("AttemptReroll")
      pending = setmetatable({}, { __mode = "k" })
    end
    return { supported = supported, pendingSpend = pendingSpend, install = install, release = release }
  end)()
  local function containsDodgeChange(value, seen, depth)
    if type(value) ~= "table" or depth > 5 then return false end
    seen = seen or {}; if seen[value] then return false end; seen[value] = true
    if value.LifeProperty == "DodgeChance" then return true end
    for _, child in pairs(value) do if containsDodgeChange(child, seen, depth + 1) then return true end end
    return false
  end
  local function installGraspLock()
    requireFunctions("grasp lock", { "GetMaxMetaUpgradeCost" })
    if type(GameState) == "table" and M.statTargets.grasp ~= nil then
      runtimeState.markMutation()
      GameState.MaxMetaUpgradeCostCache = M.statTargets.grasp
    end
    if not owns("GetMaxMetaUpgradeCost") then
      installHook("GetMaxMetaUpgradeCost", function(original, ...)
        if M.statTargets.grasp ~= nil then
          if type(GameState) == "table" then GameState.MaxMetaUpgradeCostCache = M.statTargets.grasp end
          return M.statTargets.grasp
        end
        return original(...)
      end)
    end
    M.statRuntime.grasp = true
  end
  local function installCritLock()
    requireFunctions("critical chance lock", { "CalculateCritChance", "GetTotalHeroTraitValue" })
    ensureStatTraitValueRouter()
    if not owns("CalculateCritChance") then
      installHook("CalculateCritChance", function(original, attacker, victim, weaponData, triggerArgs, ...)
        local hero = M.runtimeOwners.hero()
        if M.statTargets.crit ~= nil and hero ~= nil and attacker == hero then
          local luck = GetTotalHeroTraitValue("LuckMultiplier", { IsMultiplier = true })
          if not finite(luck) or luck <= 0 then luck = 1 end
          local chance = math.max(0, math.min(1, M.statTargets.crit / 100)) / luck
          if type(triggerArgs) == "table" then triggerArgs.CritChance = chance end
          return chance
        end
        return original(attacker, victim, weaponData, triggerArgs, ...)
      end)
    end
    M.statRuntime.crit = true
  end
  local function installDodgeLock()
    requireFunctions("dodge lock", { "GetTotalHeroTraitValue", "SetLifeProperty" })
    local hero = CurrentRun.Hero
    if type(M.statRuntime.dodge) ~= "table" or M.statRuntime.dodge.hero ~= hero then
      releaseDodgeLock()
      local natural = getDodgeRaw(hero)
      if not finite(natural) then error("Unsupported dodge lock: trait DodgeChance unavailable") end
      M.statRuntime.dodge = { hero = hero, natural = natural }
    end
    ensureStatTraitValueRouter()
    if not owns("SetLifeProperty") then
      installHook("SetLifeProperty", function(original, args, ...)
        if M.statTargets.dodge ~= nil and type(args) == "table" and args.Property == "DodgeChance" then
          local destination = args.DestinationId
          if destination == nil or destination == CurrentRun.Hero.ObjectId then
            local protected = {}
            for key, item in pairs(args) do protected[key] = item end
            protected.DestinationId = CurrentRun.Hero.ObjectId
            protected.DataValue = false
            protected.Value = M.statTargets.dodge / 100
            protected.ValueChangeType = nil
            return original(protected, ...)
          end
        end
        return original(args, ...)
      end)
    end
    if not setDodgeRaw(hero, M.statTargets.dodge / 100) then
      error("Unsupported dodge lock: SetLifeProperty failed")
    end
  end
  local function installForceEnableRerolls()
    runtimeState.forceRerolls.install()
    M.forceEnableRerolls = true
  end
  local function releaseForceEnableRerolls()
    runtimeState.forceRerolls.release()
    M.forceEnableRerolls = false
  end

  featureRegistry = {
    invincibility = {
      install = installInvincibility, release = releaseInvincibility,
      available = function()
        local hero = M.runtimeOwners.hero()
        return hero ~= nil and type(hero.InvulnerableFlags) == "table"
          and type(hero.ImmuneToForceFlags) == "table"
      end,
      support = invincibilityProtection.supported,
      active = function(hero) return M.invincibility and owns("Damage") and invincibilityProtection.active(hero) end,
    },
    infiniteHealth = {
      install = installHealth, release = releaseHealth, available = function() return true end,
      support = function() return type(Damage) == "function" and type(SacrificeHealth) == "function" end,
      active = function() return M.infiniteHealth and owns("Damage") and owns("SacrificeHealth") and SessionState.BlockHeroDeath end,
    },
    infiniteMana = {
      install = installMana, release = releaseMana, available = M.runtimeOwners.manaAvailable,
      support = function() return M.nativeFunctionsAvailable(M.manaSpendFunctions) end,
      active = function() return M.infiniteMana and owns("ManaDelta") and owns("EmptyWeaponCharge") end,
    },
    damageMultiplier = {
      desired = function() return M.damageMultiplierLocked end,
      install = installDamage, release = releaseDamage, available = function() return true end,
      support = function() return type(CalculateDamageMultipliers) == "function" end,
      active = function() return M.damageMultiplierLocked and owns("CalculateDamageMultipliers") end,
    },
    instantCastCooldown = {
      install = M.castControl.install, release = M.castControl.release, available = M.runtimeOwners.heroAvailable,
      support = function() return type(SetEffectProperty) == "function" and type(SetWeaponProperty) == "function" and type(GetWeaponDataValue) == "function" end,
      active = M.castControl.active,
    },
    hexAlwaysReady = {
      install = M.hexSpend.install, release = releaseHex, available = function() return true end,
      support = M.hexSpend.supported, active = M.hexSpend.active,
      dormant = function() return M.desiredFeatures.hexAlwaysReady and not M.hexSpend.active() end,
    },
    infiniteAmmo = {
      install = installAmmo, release = releaseAmmo, available = function() return true end,
      support = function() return type(UpdateWeaponAmmo) == "function" end,
      active = function() return M.infiniteAmmo and owns("UpdateWeaponAmmo") end,
    },
    autoMiniGames = {
      install = installMiniGames, release = releaseMiniGames, available = function() return true end,
      support = function() return type(WaitForFishingInput) == "function" or type(ExorcismSequence) == "function" end,
      active = function() return M.autoMiniGames and (owns("WaitForFishingInput") or owns("ExorcismSequence")) end,
    },
    boonRarityEnabled = {
      install = installBoonRarity, release = releaseBoonRarity, available = function() return true end,
      support = function() return type(SetTraitsOnLoot) == "function" and type(GetEligibleUpgrades) == "function" end,
      active = function() return M.boonRarityEnabled and owns("SetTraitsOnLoot") end,
    },
    forceEnableRerolls = {
      install = installForceEnableRerolls, release = releaseForceEnableRerolls, available = function() return true end,
      support = runtimeState.forceRerolls.supported,
      active = function() return M.forceEnableRerolls and runtimeState.forceRerolls.active() end,
    },
  }
  featureOrder = {
    "invincibility", "infiniteHealth", "infiniteMana", "instantCastCooldown",
    "hexAlwaysReady", "infiniteAmmo", "autoMiniGames", "boonRarityEnabled",
    "forceEnableRerolls", "damageMultiplier",
  }
  statOrder = { "grasp", "dodge", "crit", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed",
    "manaRegen", "enemyDamage", "enemyHealth", "castRadius", "castDuration",
    "dashInterval", "manaCost", "enemyProjectileSpeed", "attackRange", "specialRange" }
  statRegistry = {
    grasp = {
      install = installGraspLock, release = releaseGraspLock, min = 0, max = 999, integer = true, available = function() return true end,
      support = function() return type(GetMaxMetaUpgradeCost) == "function" end,
      value = function(_, support)
        if not support.grasp then return nil end
        -- This native query refreshes GameState's cache, even during observation.
        local ok, value = pcall(runtimeState.nativeMutation, GetMaxMetaUpgradeCost)
        return ok and finite(value) and value or nil
      end,
    },
    dodge = {
      install = installDodgeLock, release = releaseDodgeLock, min = 0, max = 100, available = M.runtimeOwners.heroAvailable,
      support = function() return type(GetTotalHeroTraitValue) == "function" and type(SetLifeProperty) == "function" end,
      value = function(hero) if M.statTargets.dodge ~= nil then return M.statTargets.dodge end local v=getDodgeRaw(hero); return finite(v) and v * 100 or nil end,
    },
    crit = {
      install = installCritLock, release = releaseCritLock, min = 0, max = 100, available = function() return true end,
      support = function() return type(CalculateCritChance) == "function" and type(GetTotalHeroTraitValue) == "function" end,
      value = function() return M.statTargets.crit end,
    },
    chargeSpeed = {
      install = installChargeSpeedLock, release = releaseChargeSpeedLock, min = 10, max = 1000, available = M.runtimeOwners.heroAvailable,
      support = function() return type(SetPlayerAttackSpecialChargeSpeed) == "function" and type(RemovePlayerAttackSpecialChargeSpeed) == "function" end,
      value = function() return M.statTargets.chargeSpeed or 100 end,
    },
    moveSpeed = {
      available = M.runtimeOwners.heroAvailable, install = installMoveSpeedLock, release = releaseMoveSpeedLock, min = 10, max = 1000,
      support = function() return type(SetUnitProperty) == "function" end,
      measurePercent = currentMoveSpeedPercent,
    },
    sprintSpeed = {
      available = M.runtimeOwners.heroAvailable, install = installSprintSpeedLock, release = releaseSprintSpeedLock, min = 10, max = 1000,
      support = function() return type(SetWeaponProperty) == "function" end,
      measurePercent = currentSprintSpeedPercent,
    },
    dashSpeed = {
      available = M.runtimeOwners.heroAvailable, install = installDashSpeedLock, release = releaseDashSpeedLock, min = 10, max = 1000,
      support = function() return type(SetWeaponProperty) == "function" and type(GetBaseDataValue) == "function" and type(GetWeaponDataValue) == "function" end,
      measurePercent = currentDashSpeedPercent,
    },
    attackSpeed = {
      available = M.runtimeOwners.heroAvailable, install = installAttackSpeedLock, release = releaseAttackSpeedLock, min = 10, max = 1000,
      support = function() return type(ApplyUnitPropertyChanges) == "function" and type(WeaponData) == "table" and type(WeaponSets) == "table" and type(WeaponSets.HeroPrimarySecondaryWeapons) == "table" end,
      measurePercent = currentAttackSpeedPercent,
    },
    castRadius = {
      install = M.castStats.installRadius, release = M.castStats.releaseRadius, min = 10, max = 1000,
      available = M.castStats.radiusAvailable, support = M.castStats.radiusSupported,
      measurePercent = M.castStats.radiusValue, active = M.castStats.radiusActive,
    },
    castDuration = {
      install = M.castStats.installDuration, release = M.castStats.releaseDuration, min = 0.3, max = 30,
      available = M.castStats.durationAvailable, support = M.castStats.durationSupported,
      value = M.castStats.durationValue, active = M.castStats.durationActive,
    },
    manaCost = {
      install = M.costStats.installManaCost, release = M.costStats.releaseManaCost, min = 0, max = 1000,
      available = M.runtimeOwners.manaAvailable, support = M.costStats.manaSupported,
      value = M.costStats.manaValue, active = M.costStats.manaActive,
    },
    enemyProjectileSpeed = {
      install = M.costStats.installProjectileSpeed, release = M.costStats.releaseProjectileSpeed, min = 10, max = 1000,
      available = M.runtimeOwners.heroAvailable, support = function() return type(GetTotalHeroTraitValue) == "function" end,
      value = M.costStats.projectileSpeedValue, active = M.costStats.projectileSpeedActive,
    },
    manaRegen = {
      install = installManaRegenLock, release = releaseManaRegenLock, min = 0, max = 1000, available = M.runtimeOwners.manaRegenAvailable,
      value = function(hero) return M.statTargets.manaRegen or currentTrainerManaRegen(hero) or 0 end,
    },
    enemyDamage = {
      install = installEnemyDamageLock, release = releaseEnemyDamageLock, min = 0, max = 1000, available = function() return true end,
      support = function() return type(Damage) == "function" end,
      value = function() return M.statTargets.enemyDamage or 100 end,
    },
    enemyHealth = {
      install = installEnemyHealthLock, release = releaseEnemyHealthLock, min = 10, max = 1000, available = function() return true end,
      support = function() return type(SetupUnit) == "function" end,
      value = function() return M.statTargets.enemyHealth or 100 end,
    },
  }

  for _, stat in ipairs(M.weaponStats.order) do
    local min, max = 10, 1000
    if stat == "dashInterval" then min, max = 0.05, 5 end
    statRegistry[stat] = {
      min = min, max = max,
      install = function() M.weaponStats.install(stat) end,
      release = function() M.weaponStats.release(stat) end,
      support = function() return M.weaponStats.supported(stat) end,
      available = function() return M.weaponStats.available(stat) end,
      value = function(hero, support)
        if hero and support[stat] and M.weaponStats.available(stat) then return M.weaponStats.value(stat, hero) end
      end,
      active = function(hero) return M.weaponStats.active(stat, hero) end,
    }
  end

  local function featureAttempt(key, desired, install, release, raiseOnError, preserveActiveOnError)
    if not desired then
      release()
      M.featureErrors[key] = nil
      return true
    end
    if M.featureErrors[key] ~= nil and not raiseOnError then return false end
    local ok, message = nativeOperations.run(nil, "completed", install)
    if ok then
      M.featureErrors[key] = nil
      return true
    end
    M.featureErrors[key] = tostring(message)
    if M.terminalActionUnknown then error(message) end
    if not preserveActiveOnError then runtimeState.protectMutation(release) end
    if raiseOnError then error(message) end
    return false
  end
  local function reconcileEconomy(raiseOnError)
    local desired = M.desiredFeatures.infiniteMoney or M.desiredFeatures.moneyMultiplierEnabled
      or M.desiredFeatures.resourceMultiplierEnabled or next(M.resourceLocks) ~= nil
    return featureAttempt("economy", desired, function()
      installEconomy()
      M.infiniteMoney = M.desiredFeatures.infiniteMoney
      M.moneyMultiplierEnabled = M.desiredFeatures.moneyMultiplierEnabled
      M.resourceMultiplierEnabled = M.desiredFeatures.resourceMultiplierEnabled
    end, releaseEconomyRuntime, raiseOnError)
  end
  local function reconcileStat(stat, raiseOnError, preserveActiveOnError)
    local entry = statRegistry[stat]
    if entry == nil then error("Unknown stat") end
    return featureAttempt(
      "stat:" .. stat, M.statTargets[stat] ~= nil, entry.install, entry.release, raiseOnError, preserveActiveOnError
    )
  end
  reconcileDesired = function(raiseOnError, onlyKey, preserveActiveOnError)
    -- Reject a missing observer before an installer changes hooks or native
    -- properties. Restoring desired fields alone cannot undo those effects.
    if anyDesired() and not M.guardWrapper then requireFunctions("scene observer", { "UpdateTimers" }) end
    local allOk = true
    local function run(key, desired, entry)
      if onlyKey == nil or onlyKey == key then
        if desired and not featureAvailable(entry) then
          -- Desired state stays set, but the resident implementation is not
          -- mounted until its required runtime owner becomes available.
          entry.release()
          M.featureErrors[key] = nil
        elseif not featureAttempt(key, desired, entry.install, entry.release, raiseOnError) then
          allOk = false
        end
      end
    end
    for _, key in ipairs(featureOrder) do
      local entry = featureRegistry[key]
      local desired
      if entry.desired ~= nil then desired = entry.desired() else desired = M.desiredFeatures[key] end
      run(key, desired, entry)
    end
    if onlyKey == nil or onlyKey == "gathering" or onlyKey == "chaosGate" then
      if not featureAttempt("roomGeneration", runtimeState.roomGeneration.enabled(),
          runtimeState.roomGeneration.install, runtimeState.roomGeneration.release, raiseOnError) then
        allOk = false
      end
    end
    if onlyKey == nil or onlyKey == "infiniteMoney" or onlyKey == "moneyMultiplierEnabled" or onlyKey == "resourceMultiplierEnabled" or onlyKey == "economy" then
      if (M.desiredFeatures.infiniteMoney or M.desiredFeatures.moneyMultiplierEnabled or M.desiredFeatures.resourceMultiplierEnabled or next(M.resourceLocks) ~= nil) and not economyReady() then
        releaseEconomyRuntime(); M.featureErrors.economy = nil
      elseif not reconcileEconomy(raiseOnError) then allOk = false end
    end
    if onlyKey == nil or onlyKey == "rerolls" or onlyKey == "infiniteRerolls" or onlyKey == "forceEnableRerolls" then
      if (M.desiredFeatures.infiniteRerolls or M.rerollsLock ~= nil or M.desiredFeatures.forceEnableRerolls) and M.runtimeOwners.rerollsAvailable() then
        if not featureAttempt("rerolls", true, M.rerollCurrency.install, releaseRerollsRuntime, raiseOnError) then allOk = false end
      else
        releaseRerollsRuntime(); M.featureErrors.rerolls = nil
      end
    end
    if onlyKey == nil or onlyKey == "nextOccurrence" then
      if M.nextOccurrenceTarget ~= nil and M.occurrenceRouting.available() then
        if not featureAttempt("nextOccurrence", true, installOccurrenceRouting, releaseOccurrenceRouting, raiseOnError) then allOk = false end
      else
        releaseOccurrenceRouting(); M.featureErrors.nextOccurrence = nil
      end
    end
    local availableStats = statAvailableMap(statSupport())
    for _, stat in ipairs(statOrder) do
      if onlyKey == nil or onlyKey == "stat:" .. stat then
        local entry = statRegistry[stat]
        if M.statTargets[stat] ~= nil and not availableStats[stat] then
          entry.release()
          M.featureErrors["stat:" .. stat] = nil
        elseif not reconcileStat(stat, raiseOnError, preserveActiveOnError) then allOk = false end
      end
    end
    if anyDesired() then
      local ok, message = pcall(installGuard)
      if ok then M.featureErrors.guard = nil
      else
        M.featureErrors.guard = tostring(message)
        allOk = false
        if raiseOnError then error(message) end
      end
    else
      M.featureErrors.guard = nil
    end
    return allOk
  end
  local function validateResource(id)
    requireResources()
    local _, _, allowed = M.catalogProjection.resourceCatalog()
    if type(id) ~= "string" or not (allowed[id] or id == "Money") or type(ResourceData[id]) ~= "table" then
      error("Unknown or unsupported resource")
    end
  end
  integer = function(value, minimum)
    if not finite(value) or value % 1 ~= 0 or value < minimum or value > 999999 then
      error("Amount must be an integer " .. minimum .. "..999999")
    end
  end
  actionLedger = (function()
    local actionOwnerKeys = {
      set_resource = function()
        local keys = { "session", "gameState", "resources" }
        if resourceRunAccountingReady()
            and type(AddResource) == "function" and type(SpendResource) == "function" then
          keys[#keys + 1] = "run"
        end
        return keys
      end,
      set_rerolls = { "session", "run" },
      open_sell_traits = { "session", "run", "hero" },
      set_trait_level = { "session", "run", "hero" },
      set_trait_rarity = { "session", "run", "hero" },
      set_trait_remaining_uses = { "session", "run", "hero" },
      expire_trait = { "session", "run", "hero" },
      remove_trait = { "session", "run", "hero" },
      advance_trait_lifecycle = { "session", "run", "hero" },
      open_special_choice = { "session", "run", "hero" },
      generate_gathering = { "session", "run", "hero", "room", "map" },
      generate_chaos_gate = { "session", "run", "hero", "room", "map" },
      generate_chamber_facility = { "session", "run", "hero", "room", "map" },
      mature_garden = { "session", "gameState", "gardenPlots", "run", "hero", "room", "map" },
      acquire_chaos_pair = { "session", "sessionMap", "gameState", "run", "hero" },
      spawn_reward = function(context)
        return type(context) == "table" and context.ownerKeys
          or { "session", "run", "hero", "room", "map" }
      end,
      apply_world_exit = { "session", "run", "hero", "room", "map" },
      cancel_world_exit = { "session", "run", "hero", "room", "map" },
      apply_world_occurrence = { "session", "run", "hero" },
      cancel_world_occurrence = { "session", "run", "hero" },
    }
    local actionSemanticKeys = {
      set_resource = { "resource", "amount", "expectedMetricOwner" },
      set_rerolls = { "amount", "expectedMetricOwner" },
      open_sell_traits = {},
      set_trait_level = { "generationId", "runId", "instanceId", "trait", "family", "expectedLevel", "expectedRarity", "expectedSameNameCount", "expectedRemainingUses", "targetLevel" },
      set_trait_rarity = { "generationId", "runId", "instanceId", "trait", "family", "expectedLevel", "expectedRarity", "expectedSameNameCount", "expectedRemainingUses", "rarity" },
      set_trait_remaining_uses = { "generationId", "runId", "instanceId", "trait", "family", "expectedLevel", "expectedRarity", "expectedSameNameCount", "expectedRemainingUses", "targetRemainingUses" },
      expire_trait = { "generationId", "runId", "instanceId", "trait", "family", "expectedLevel", "expectedRarity", "expectedSameNameCount", "expectedRemainingUses" },
      remove_trait = { "generationId", "runId", "instanceId", "trait", "family", "expectedLevel", "expectedRarity", "expectedSameNameCount", "expectedRemainingUses" },
      advance_trait_lifecycle = { "generationId", "runId", "instanceId", "trait", "family", "expectedLevel", "expectedRarity", "expectedSameNameCount", "expectedRemainingUses" },
      open_special_choice = { "source" },
      generate_gathering = { "family", "scopeToken" },
      generate_chaos_gate = { "scopeToken" },
      generate_chamber_facility = { "facility", "scopeToken" },
      mature_garden = { "scopeToken" },
      acquire_chaos_pair = { "blessing", "curse", "rarity", "level", "encounters" },
      spawn_reward = { "reward", "rarity", "level", "force" },
      apply_world_exit = { "doorToken", "room", "reward" },
      cancel_world_exit = { "doorToken", "leaseToken" },
      apply_world_occurrence = { "target" },
      cancel_world_occurrence = { "leaseToken" },
    }
    local knownActionStatuses = { completed = true, accepted = true, opened = true, failed = true }
    local function actionFingerprint(command, params)
      local keys = actionSemanticKeys[command]
      if type(keys) ~= "table" then error("Action fingerprint is undefined for " .. tostring(command)) end
      local fingerprint = { command = command }
      for _, key in ipairs(keys) do fingerprint[key] = params[key] end
      return fingerprint
    end
    local function sameActionFingerprint(left, right)
      if type(left) ~= "table" or type(right) ~= "table" then return false end
      for key, value in pairs(left) do if right[key] ~= value then return false end end
      for key, value in pairs(right) do if left[key] ~= value then return false end end
      return true
    end
    local function actionReceipt(record, requestId, duplicate)
      return {
        requestId = requestId,
        command = record.command,
        outcome = record.status,
        duplicate = not not duplicate,
        error = record.error,
      }
    end
    local function trimActionReceipts()
      -- A native callback owns its captured resident until it returns, even
      -- after a modal has already published evidence that it opened.
      local completed = 0
      for index = #M.requestOrder, 1, -1 do
        local requestId = M.requestOrder[index]
        if M.requests[requestId].status ~= "accepted" and not M.requests[requestId].nativeModalRunning then
          completed = completed + 1
          if completed > 128 then
            M.requests[requestId] = nil
            table.remove(M.requestOrder, index)
          end
        end
      end
    end
    local function publishActionReceipt(record)
      if record.status == "outcome_unknown" then nativeOperations.taint(record.error) end
      M.lastActionReceipt = actionReceipt(record, record.requestId, false)
      for index, requestId in ipairs(M.requestOrder) do
        if requestId == record.requestId then table.remove(M.requestOrder, index); break end
      end
      M.requestOrder[#M.requestOrder + 1] = record.requestId
      trimActionReceipts()
    end
    local function addResultFields(result, record, duplicate)
      result.requestId, result.duplicate = record.requestId, duplicate
      result.actionOutcome = record.status
      result.applied = record.status == "completed" or record.status == "opened"
      result.actionError = record.error
      result.lootObjectId = record.lootObjectId
      return result
    end
    local function receiptOnly(record, duplicate, message)
      return addResultFields({
        __trainerActionObservationError = type(message) == "string" and message or "Action observation failed",
        lastAction = actionReceipt(record, record.requestId, duplicate),
        runtimeOutcomeUnknown = not not M.terminalActionUnknown,
      }, record, duplicate)
    end
    local function observeResult(record, duplicate, includeCatalogs)
      local ok, result = pcall(state, includeCatalogs)
      if not ok then return receiptOnly(record, duplicate, result) end
      return addResultFields(result, record, duplicate)
    end
    local function encodeObservation(result, limit)
      local ok, payload = pcall(M.json, result)
      local record = type(result) == "table" and M.requests[result.requestId] or nil
      if ok and (not record or not limit or #payload <= limit) then
        if type(result) == "table" then runtimeState.mutationResults[result] = nil end
        return payload
      end
      if record == nil then
        if runtimeState.mutationResults[result] then error(nativeOperations.taint("Mutation result could not be encoded")) end
        error(payload)
      end
      -- A retained action must prove its outcome in the first reply. Large
      -- observations can be refreshed separately, without repeating the action.
      if ok or result.__trainerActionObservationError == nil then
        local detail = ok and "Action observation exceeded the reply limit" or payload
        ok, payload = pcall(M.json, receiptOnly(record, result.duplicate, detail))
        if ok and (not limit or #payload <= limit) then
          runtimeState.mutationResults[result] = nil
          return payload
        end
      end
      error(nativeOperations.taint("Action receipt could not be encoded"))
    end
    local function action(command, params, work, preflight)
      local requestId = params.requestId
      if type(requestId) ~= "string" or #requestId == 0 or #requestId > 128 then
        error("Action requires a requestId of 1..128 characters")
      end
      local fingerprint = actionFingerprint(command, params)
      local prior = M.requests[requestId]
      if prior then
        if not sameActionFingerprint(prior.fingerprint, fingerprint) then
          error("requestId reused for a different action")
        end
        if not knownActionStatuses[prior.status] then
          error("MGT_OUTCOME_UNKNOWN: Previous action outcome is unknown; do not retry")
        end
        return observeResult(prior, true, params.includeCatalogs)
      end
      -- Deterministic validation belongs after request-id deduplication. A
      -- duplicate successful mutation must return its prior receipt even though
      -- the live target has since changed or disappeared.
      local preflightContext = preflight ~= nil and preflight() or nil
      local ownerSpec = actionOwnerKeys[command]
      local ownerKeys = type(ownerSpec) == "function" and ownerSpec(preflightContext) or ownerSpec
      if type(ownerKeys) ~= "table" then error("Action owner is undefined for " .. tostring(command)) end
      local record = { requestId = requestId, command = command, fingerprint = fingerprint,
        status = "outcome_unknown", nativeOwner = nativeOperations.owner(ownerKeys) }
      M.requests[requestId] = record
      M.requestOrder[#M.requestOrder + 1] = requestId
      runtimeState.markMutation()
      local ok, value, outcome = pcall(work, record)
      if ok and outcome ~= "accepted" and outcome ~= "failed"
          and record.status ~= "accepted" and record.status ~= "failed"
          and not nativeOperations.sameOwner(record.nativeOwner) then
        ok, value = false, "Action owner changed after mutation"
      end
      if not ok then
        record.status = "outcome_unknown"
        record.error = tostring(value)
        publishActionReceipt(record)
        error("MGT_OUTCOME_UNKNOWN: " .. record.error)
      end
      if record.status == "outcome_unknown" and record.error == nil then record.status = outcome or "completed" end
      record.lootObjectId = value
      publishActionReceipt(record)
      return observeResult(record, false, params.includeCatalogs)
    end
    return {
      run = action,
      publish = publishActionReceipt,
      trim = trimActionReceipts,
      encodeObservation = encodeObservation,
      latestReceipt = function() return M.lastActionReceipt end,
    }
  end)()

  do
    local statusPayload, catalogPayload

    local function snapshotPage(payload, offset, limit)
      assert(payload and offset >= 0 and offset < #payload, "Resident snapshot page is unavailable")
      local page = { __trainerStatusPage = "", offset = offset, totalBytes = #payload }
      -- The fragment is already JSON text. Quoting it can at most double it.
      local last = math.min(offset + math.floor((limit - #M.json(page)) / 2), #payload)
      if last < #payload then
        -- Keep each reply valid UTF-8 even if a character crosses the byte limit.
        while true do
          local nextByte = payload:byte(last + 1)
          if nextByte < 128 or nextByte >= 192 then break end
          last = last - 1
        end
      end
      page.__trainerStatusPage = payload:sub(offset + 1, last)
      return M.json(page), last == #payload
    end

    function M.readStatusPage(offset, limit)
      local page, finished = snapshotPage(statusPayload, offset, limit)
      if finished then statusPayload = nil end
      return page
    end

    function M.readCatalogPage(generation, offset, limit)
      if generation ~= M.traitInventoryGeneration or not catalogPayload then
        return M.json({ catalogUnavailable = true })
      end
      local page, finished = snapshotPage(catalogPayload, offset, limit)
      if finished then catalogPayload = nil end
      return page
    end

    function M.encodeCatalogSnapshot(generation, limit)
      catalogPayload = nil
      if generation ~= M.traitInventoryGeneration then
        return M.json({ catalogUnavailable = true })
      end
      local context = M.catalogProjection.catalogContext()
      local snapshot = M.catalogProjection.snapshot(context)
      snapshot.catalogGeneration = generation
      snapshot.catalogRevision = context.revision
      local payload = M.json(snapshot)
      if #payload <= limit then return payload end
      catalogPayload = payload
      return M.readCatalogPage(generation, 0, limit)
    end

    function M.encodeObservation(result, limit)
      statusPayload = nil
      local payload = actionLedger.encodeObservation(result, limit)
      if not limit or #payload <= limit then return payload end
      -- Subsequent reads transfer these same bytes without observing the game again.
      statusPayload = payload
      return M.readStatusPage(0, limit)
    end
    M.encodeStatus = M.encodeObservation
  end

  local rewardAcquisition = (function()
    local function listContains(list, wanted)
      if type(list) ~= "table" then return false end
      for _, value in pairs(list) do
        local name = type(value) == "table" and (value.ItemName or value.TraitName or value.Name) or value
        if name == wanted then return true end
      end
      return false
    end

    local function singleTargetList(list, wanted)
      return listContains(list, wanted) and { wanted } or {}
    end

    local function findTargetOption(options, wanted)
      if type(options) ~= "table" then return nil end
      for _, option in pairs(options) do
        if type(option) == "table" and option.ItemName == wanted then return option end
      end
      return nil
    end

    -- Exact acquisition takes rarity and level only from the caller and only
    -- as the target's catalog options allow. A target without rarities takes
    -- none; an absent level is the native single stack.
    local function rarityAccepted(options, rarity)
      if rarity == nil then return #options.rarities == 0 end
      return listContains(options.rarities, rarity)
    end

    local function levelAccepted(options, level)
      return level == 1 or options.supportsLevel
    end

    local noAcquisitionOptions = { rarities = {}, supportsLevel = false }

    local function requestedAcquisition(params, options)
      if not rarityAccepted(options, params.rarity) then
        error("Selected boon does not support the requested rarity")
      end
      local level = params.level
      if level == nil then level = 1 end
      integer(level, 1)
      if not levelAccepted(options, level) then
        error("Selected boon does not support the requested level")
      end
      return { rarity = params.rarity, level = level }
    end

    -- Native transforming loot draws each unselected side of the pair from its
    -- eligible pool (SetTransformingTraitsOnLoot). The pair takes the caller's
    -- rarity, and its blessing the caller's level, so an unselected blessing is
    -- drawn only from blessings that accept both.
    local function prepareChaos(blessingName, curseName, requirementLabel, acquisition, encounters)
      local required = { "GetEligibleTransformingTrait", "GetProcessedTraitData", "AddTraitToHero" }
      if blessingName == nil or curseName == nil then required[#required + 1] = "GetRandomValue" end
      requireFunctions(requirementLabel or "exact Chaos acquisition", required)
      local source = type(LootData) == "table" and LootData.TrialUpgrade or nil
      if type(source) ~= "table" or not source.TransformingTraits then
        error("Chaos exact acquisition is unavailable")
      end

      if blessingName ~= nil
          and (type(blessingName) ~= "string" or blessingName == ""
            or type(TraitData) ~= "table" or type(TraitData[blessingName]) ~= "table"
            or not listContains(source.PermanentTraits, blessingName)) then
        error("Chaos exact acquisition is unavailable")
      end
      if curseName ~= nil
          and (type(curseName) ~= "string" or curseName == ""
            or type(TraitData) ~= "table" or type(TraitData[curseName]) ~= "table"
            or not listContains(source.TemporaryTraits, curseName)) then
        error("Chaos exact acquisition is unavailable")
      end

      local blessings = {}
      if blessingName ~= nil then
        if not listContains(GetEligibleTransformingTrait({ blessingName }), blessingName) then
          error("Chaos exact acquisition is unavailable")
        end
        blessings[1] = blessingName
      else
        local eligible = GetEligibleTransformingTrait(source.PermanentTraits)
        for _, name in ipairs(type(eligible) == "table" and eligible or {}) do
          local options = M.catalogProjection.acquisitionOptions("chaosBlessing", name)
          if rarityAccepted(options, acquisition.rarity) and levelAccepted(options, acquisition.level) then
            blessings[#blessings + 1] = name
          end
        end
        if #blessings == 0 then error("Chaos exact acquisition is unavailable") end
      end

      local curses
      if curseName ~= nil then
        if not listContains(GetEligibleTransformingTrait({ curseName }), curseName) then
          error("Chaos exact acquisition is unavailable")
        end
        curses = { curseName }
      else
        curses = GetEligibleTransformingTrait(source.TemporaryTraits)
        if type(curses) ~= "table" or next(curses) == nil then
          error("Chaos exact acquisition is unavailable")
        end
      end

      return {
        mode = "chaos",
        blessing = blessingName,
        curse = curseName,
        blessings = blessings,
        curses = curses,
        acquisition = acquisition,
        encounters = encounters,
      }
    end

    local function runChaos(plan, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      local blessingName = plan.blessing or GetRandomValue(plan.blessings)
      nativeOperations.validateOwner(nativeOwner)
      local curseName = plan.curse or GetRandomValue(plan.curses)
      nativeOperations.validateOwner(nativeOwner)
      local blessing = GetProcessedTraitData({
        Unit = CurrentRun.Hero, TraitName = blessingName,
        Rarity = plan.acquisition.rarity, StackNum = plan.acquisition.level,
      })
      nativeOperations.validateOwner(nativeOwner)
      local curse = GetProcessedTraitData({
        Unit = CurrentRun.Hero, TraitName = curseName, Rarity = plan.acquisition.rarity,
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(blessing) ~= "table" or type(curse) ~= "table" then
        error("Chaos exact acquisition failed")
      end
      if plan.encounters ~= nil then curse.RemainingUses = plan.encounters end
      curse.OnExpire = curse.OnExpire or {}
      curse.OnExpire.TraitData = blessing
      curse.TraitTitle = "ChaosCombo_" .. curse.Name .. "_" .. blessing.Name
      local added = AddTraitToHero({
        TraitData = curse,
        PreProcessedForDisplay = true,
        FromLoot = true,
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(added) ~= "table" then error("Chaos exact acquisition failed") end
      if type(CurrentRun.PickedTraits) == "table" then CurrentRun.PickedTraits[curse.Name] = true end
      if type(SessionMapState) == "table" then SessionMapState.LastUpgradeChoice = curse.Name end
      return nil
    end

    local function prepareStandaloneEffect(entry, effect)
      if effect.nativeEvent == "contract" then error("Infernal Contract is awarded by its native encounter") end
      if effect.nativeEvent == "surfacePenalty" then error("Surface curse is applied by the opening story event") end
      if effect.nativeEvent == "erisCurse" then error("Eris curse requires its native story interaction") end
      if effect.nativeEvent == "fallbackChoice" then error("Fallback Gold requires an exhausted native boon choice") end
      if effect.nativeEvent == "surfacePurchase" then error("Pending delivery requires a native Surface Shop purchase") end
      requireFunctions("exact standalone effect", { effect.operation })
      local plan = { mode = "standaloneEffect", effect = effect }
      if effect.pickup then
        local pickup = type(ConsumableData) == "table" and ConsumableData[effect.pickup] or nil
        if type(pickup) ~= "table" then error("Selected effect has no native pickup definition") end
        if effect.counter then
          local args = pickup.UseFunctionArgs
          if pickup.UseFunctionName ~= effect.operation or type(args) ~= "table"
              or not finite(args.Amount) or args.Amount <= 0 then
            error("Selected effect has no native pickup definition")
          end
          requireFunctions("exact well effect", { "GetHeroTrait" })
          local existing = GetHeroTrait(entry.trait)
          if existing and not finite(existing[effect.counter]) then
            error("Selected boon is not currently eligible")
          end
          plan.args = args
          plan.oldCounter = existing and existing[effect.counter] or 0
        elseif effect.operation == "AddTraitToHero" then
          requireFunctions("exact elemental eligibility", { "IsGameStateEligible" })
          local args = type(pickup.UseFunctionArgs) == "table" and pickup.UseFunctionArgs[1] or nil
          if type(pickup.UseFunctionNames) ~= "table" or pickup.UseFunctionNames[1] ~= effect.operation
              or type(args) ~= "table" or args.TraitName ~= entry.trait then
            error("Selected effect has no native pickup definition")
          end
          if not IsGameStateEligible(pickup, pickup.GameStateRequirements) then
            error("Elemental essence requires Divination of the Elements")
          end
        else
          plan.amount = pickup[effect.operation]
          if not finite(plan.amount) or plan.amount <= 0 then error("Selected effect has no native pickup definition") end
          if effect.operation == "AddArmor" then
            requireFunctions("exact armor acquisition", { "GetHeroTrait" })
            local current = GetHeroTrait(entry.trait)
            if current and not finite(current.CurrentArmor) then error("Existing armor value is unavailable") end
            plan.oldArmor = current and current.CurrentArmor or nil
          end
        end
      elseif effect.weapon then
        requireFunctions("exact sprint effect weapon", { "GetEquippedWeapon" })
        if GetEquippedWeapon() ~= effect.weapon then error("Sprint speed effect requires the Black Coat") end
      elseif effect.thirstTier then
        local upgrades = GameState.WorldUpgrades
        local history = GameState.RunHistory
        local previous = PrevRun or (type(history) == "table" and history[#history] or nil)
        local weapon = type(previous) == "table" and previous.BonusUnusedWeaponName or nil
        local tier = type(upgrades) == "table" and upgrades.WorldUpgradeUnusedWeaponBonus
          and (upgrades.WorldUpgradeUnusedWeaponBonusT2 and 2 or 1) or nil
        local otherBonus = effect.thirstTier == 1 and "UnusedWeaponBonusTrait2" or "UnusedWeaponBonusTrait"
        if tier ~= effect.thirstTier or type(weapon) ~= "string"
            or type(CurrentRun.Hero.Weapons) ~= "table" or not CurrentRun.Hero.Weapons[weapon]
            or HeroHasTrait(otherBonus) then
          error("Unused weapon effect requires the marked weapon and matching incantation")
        end
      elseif entry.trait == "DummyBloodDisplayBoon" then
        if not (HeroHasTrait("RendBloodDropBoon") or HeroHasTrait("AresManaBoon")
            or HeroHasTrait("BloodDropRevengeBoon")) then
          error("Blood Drop status requires an active Ares boon")
        end
      elseif entry.trait == "GodModeTrait" then
        if type(ConfigOptionCache) ~= "table" or not ConfigOptionCache.EasyMode then
          error("God Mode status requires the native God Mode setting")
        end
      end
      return plan
    end

    local function validateAcquisitionOwner(entry, plan, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      if GameState ~= plan.gameState
          or (plan.resources ~= nil and GameState.Resources ~= plan.resources)
          or (plan.weaponSelections ~= nil and GameState.LastWeaponUpgradeName ~= plan.weaponSelections)
          or (plan.arcanaStates ~= nil and (GameState.MetaUpgradeState ~= plan.arcanaStates
            or plan.arcanaStates[entry.sourceId] ~= plan.state)) then
        error("Exact acquisition owner changed")
      end
    end

    local function prepareExactReward(entry, acquisition)
      if entry.kind ~= "trait" or entry.group ~= "exact" then return nil end
      if entry.acquisitionMode == "managedObserved" then error("Selected boon is already owned") end
      if type(entry.trait) ~= "string" or type(TraitData) ~= "table"
          or type(TraitData[entry.trait]) ~= "table" then
        error("Exact boon target is unavailable")
      end
      requireFunctions("exact boon ownership", { "HeroHasTrait" })
      local definition = TraitData[entry.trait]
      local force = acquisition.force
      local effect = entry.acquisitionMode == "standaloneEffect" and catalogs.standaloneEffects[entry.trait] or nil
      if entry.acquisitionMode ~= "seleneTalent"
          and not (entry.acquisitionMode == "storeTrait" and definition.IncreaseUsesOnStack)
          and not (effect and effect.pickup)
          and HeroHasTrait(entry.trait) then
        error("Selected boon is already owned")
      end

      if effect and effect.keepsake then
        local owner = TraitData[effect.keepsake]
        if type(owner) ~= "table" or owner.AcquireFunctionName ~= "DionysusSkipTrait"
            or HeroHasTrait(effect.keepsake) then
          error("Persistent Fig Leaf effect requires its native keepsake acquisition")
        end
        requireFunctions("native keepsake effect", { "DionysusSkipTrait" })
        local ownerEntry = {
          kind = "trait", group = "exact", trait = effect.keepsake, acquisitionMode = "keepsake",
        }
        return {
          mode = "keepsakeEffect", ownerEntry = ownerEntry,
          ownerPlan = prepareExactReward(ownerEntry, acquisition),
        }
      end
      if effect then return prepareStandaloneEffect(entry, effect) end

      if entry.acquisitionMode == "keepsake" then
        requireFunctions("exact keepsake acquisition", {
          "GetKeepsakeData", "IsGameStateEligible", "EquipKeepsake", "UnequipKeepsake",
          "CanFreeSwapKeepsakes", "UpdateFateStatus",
        })
        if force then requireFunctions("forced keepsake selection", { "KeepsakeScreenClose" }) end
        local data = GetKeepsakeData(entry.trait)
        local gift = type(data) == "table" and data.GiftLevelData or nil
        local unlocked = type(gift) == "table" and (SessionState.AllKeepsakeUnlocked
            or IsGameStateEligible(gift, gift.GameStateRequirements))
        if not force and not unlocked then
          error("Keepsake is not unlocked")
        end
        local freeSwap = CanFreeSwapKeepsakes()
        if not force and not freeSwap and (listContains(CurrentRun.BlockedKeepsakes, entry.trait)
            or (entry.trait == "AthenaEncounterKeepsake" and type(CurrentRun.UseRecord) == "table"
              and CurrentRun.UseRecord.NPC_Athena_01)) then
          error("Keepsake is blocked for this run")
        end
        if not force and definition.BlockedByEnding and not IsGameStateEligible(gift, {
          NamedRequirementsFalse = { "SurfaceRouteLockedByTyphonKill" },
        }) then
          error("Keepsake is blocked for this run")
        end
        if not force and type(FatedEnableKeepsakes) == "table" and FatedEnableKeepsakes[entry.trait] then
          requireFunctions("exact Fated keepsake acquisition", { "IsFateValid" })
          if not IsFateValid() and not freeSwap then error("Keepsake is blocked for this run") end
        end
        local previous = GameState.LastAwardTrait
        local forced = M.forcedKeepsake
        if forced and forced.run == CurrentRun and HeroHasTrait(forced.name) then previous = forced.name end
        local cache = not force and CurrentHubRoom == nil
        if (cache and type(CurrentRun.KeepsakeCache) ~= "table")
            or (not force and not freeSwap and type(CurrentRun.BlockedKeepsakes) ~= "table") then
          error("Selected boon is not currently eligible")
        end
        if previous ~= nil and HeroHasTrait(previous) then
          requireFunctions("keepsake tray restoration", { "TraitUIAdd" })
        end
        if not force and definition.SwapInvalidateCheckpoint then
          requireFunctions("keepsake checkpoint invalidation", { "InvalidateCheckpoint" })
        end
        if not freeSwap and entry.trait == "BonusMoneyKeepsake" then
          requireFunctions("keepsake currency grant", { "AddResource", "GetHeroTrait", "GetTotalHeroTraitValue", "round" })
        end
        local resources = not freeSwap and entry.trait == "BonusMoneyKeepsake" and GameState.Resources or nil
        if not freeSwap and entry.trait == "BonusMoneyKeepsake" and type(resources) ~= "table" then
          error("Selected boon is not currently eligible")
        end
        return { mode = "keepsake", previous = previous, freeSwap = freeSwap, cache = cache,
          force = force, forceRarity = force and not unlocked and "Common" or nil,
          gameState = GameState, resources = resources }
      end
      if entry.acquisitionMode == "storeTrait" then
        requireFunctions("exact temporary effect", {
          "GetProcessedTraitData", "AddTraitToHero", "RecalculateStoreTraitDurations",
        })
        return { mode = "storeTrait" }
      end
      if entry.acquisitionMode == "weaponAspect" or entry.acquisitionMode == "weaponBase" then
        requireFunctions("exact weapon state", {
          "GetEquippedWeapon", "EquipWeaponUpgrade", "UnequipWeaponUpgrade",
          "EquipWeapon", "UnequipWeapon", "OrderAndApplyPropertyChanges", "IsCombatEncounterActive",
        })
        local weapon = entry.sourceId
        if IsCombatEncounterActive(CurrentRun) then
          error("Weapon state cannot be changed during combat")
        end
        if GetEquippedWeapon() ~= weapon then error("Equip the matching weapon first") end
        if type(GameState.LastWeaponUpgradeName) ~= "table"
            or type(MapState) ~= "table" or type(MapState.EquippedWeapons) ~= "table" then
          error("Selected boon is not currently eligible")
        end
        local weaponScreen = type(ScreenData) == "table" and ScreenData.WeaponUpgradeScreen or nil
        local free = type(weaponScreen) == "table" and weaponScreen.FreeUnlocks or nil
        if not force and entry.acquisitionMode == "weaponAspect"
            and not (type(free) == "table" and free[weapon] == entry.trait)
            and not (type(GameState.WeaponsUnlocked) == "table" and GameState.WeaponsUnlocked[entry.trait]) then
          error("Weapon Aspect is not unlocked")
        end
        local related = type(WeaponSets.HeroWeaponSets) == "table" and WeaponSets.HeroWeaponSets[weapon] or nil
        local weapons, weaponLookup = { weapon }, { [weapon] = true }
        for _, name in ipairs(related or {}) do
          if not weaponLookup[name] then weapons[#weapons + 1] = name end
          weaponLookup[name] = true
        end
        return { mode = entry.acquisitionMode, weapons = weapons, weaponLookup = weaponLookup,
          gameState = GameState, weaponSelections = GameState.LastWeaponUpgradeName, force = force }
      end
      if entry.acquisitionMode == "arcana" then
        requireFunctions("exact Arcana acquisition", { "GetMetaUpgradeLevel", "AddTraitToHero" })
        local card = MetaUpgradeCardData[entry.sourceId]
        local states = GameState.MetaUpgradeState
        local state = type(states) == "table" and states[entry.sourceId] or nil
        if not force and (type(state) ~= "table" or not state.Unlocked) then error("Arcana card is not unlocked") end
        local grant = type(state) ~= "table" or not state.Equipped
        if grant then
          if CurrentHubRoom ~= nil or CurrentRun.Hero.IsDead or M.runtimeOwners.currentRoom() == nil
              or not force and type(CurrentRun.TemporaryMetaUpgrades) ~= "table"
              or (not force and GameState.FatedStatus == "Fated" and type(FatedDisableMetaUpgrades) == "table"
                and FatedDisableMetaUpgrades[entry.sourceId]) then
            error("Arcana card is blocked for this run")
          end
          if force and card.OnGrantedFunctionName == "GrantMetaUpgradeCurrency" then
            requireFunctions("forced Arcana currency", { "HasHeroTraitValue", "AddResource" })
          elseif card.OnGrantedFunctionName ~= nil then
            requireFunctions("exact Arcana grant callback", { "thread", "CallFunctionName" })
          end
        end
        local plan = { mode = "arcana", grant = grant,
          card = card, state = state, gameState = GameState, arcanaStates = states, force = force }
        local rarities = type(TraitRarityData) == "table" and TraitRarityData.RarityUpgradeOrder or nil
        local level = type(state) == "table" and state.Unlocked == true and GetMetaUpgradeLevel(entry.sourceId) or 1
        local rarity = type(rarities) == "table" and rarities[level] or nil
        validateAcquisitionOwner(entry, plan)
        if type(rarity) ~= "string" then error("Selected boon is not currently eligible") end
        local adj = not grant and state.AdjacencyBonuses or nil
        plan.rarity = rarity
        plan.multiplier = 1 + (type(adj) == "table" and number(adj.CustomMultiplier) or 0)
        return plan
      end
      if entry.acquisitionMode == "familiar" then
        requireFunctions("exact Familiar acquisition", {
          "EquipFamiliar", "UnequipFamiliar", "UpdateFamiliarKits", "IsUseable",
        })
        local kits = type(MapState) == "table" and MapState.FamiliarKits or nil
        local unit
        for _, kit in pairs(type(kits) == "table" and kits or {}) do
          if type(kit) == "table" and kit.Name == entry.sourceId and type(kit.Unit) == "table"
              and type(kit.Unit.ObjectId) == "number" and kit.Unit.OnUsedFunctionName == "UseFamiliar"
              and IsUseable({ Id = kit.Unit.ObjectId }) then
            unit = kit.Unit
            break
          end
        end
        if unit == nil or GameState.EquippedFamiliar == entry.sourceId then
          error("Familiar is not available in this room")
        end
        return { mode = "familiar", unit = unit, gameState = GameState }
      end
      if entry.acquisitionMode == "biomeState" then
        requireFunctions("exact biome state", { "CheckBiomeStateStart", "IsGameStateEligible" })
        local room = CurrentHubRoom == nil and M.runtimeOwners.currentRoom() or nil
        if type(room) ~= "table" or not room.BiomeStartRoom then
          error("Biome state can only be changed at a region entrance")
        end
        local states = BiomeStateData.BiomeStates
        local previous = CurrentRun.BiomeStateName and states[CurrentRun.BiomeStateName] or nil
        if type(previous) == "table" and previous.PreGeneratePresentationFunctionName ~= nil then
          error("Active weather must end before changing biome state")
        end
        local data = states[entry.sourceId]
        local traitRequirements = data.TraitGameStateRequirements
        if (traitRequirements ~= nil and not IsGameStateEligible(data, traitRequirements))
            or (entry.sourceId == BiomeStateData.DefaultBiomeState and BiomeStateData.DefaultBiomeStateRequirements ~= nil
              and not IsGameStateEligible(data, BiomeStateData.DefaultBiomeStateRequirements)) then
          error("Selected boon is not currently eligible")
        end
        return { mode = "biomeState", room = room }
      end

      if entry.acquisitionMode == "chaosBlessing" then
        return prepareChaos(entry.trait, nil, nil, acquisition)
      end
      if entry.acquisitionMode == "chaosCurse" then
        return prepareChaos(nil, entry.trait, nil, acquisition)
      end
      if entry.acquisitionMode == "seleneSpell" then
        local spellData = type(SpellData) == "table" and SpellData[entry.spellName] or nil
        if type(spellData) ~= "table" or spellData.TraitName ~= entry.trait
            or spellData.Skip
            or (type(spellData.GameStateRequirements) == "table"
              and spellData.GameStateRequirements.Skip) then
          error("Selene spell target is unavailable")
        end
        local spellRequirements = {
          "DeepCopyTable", "CreateTalentTree", "AddTraitToHero", "RemoveTrait",
          "UnequipWeapon", "UpdateTalentPointInvestedCache", "thread",
        }
        if spellData.CheckSpellReadyOnAcquire then
          spellRequirements[#spellRequirements + 1] = "CallFunctionName"
        else
          spellRequirements[#spellRequirements + 1] = "SpellReadyPresentation"
        end
        requireFunctions("exact Selene spell acquisition", spellRequirements)
        return { mode = "seleneSpell", spellName = entry.spellName }
      end
      if entry.acquisitionMode == "hammerNative" then
        requireFunctions("exact Hammer acquisition", {
          "GetEligibleUpgrades", "GetProcessedTraitData", "AddTraitToHero",
        })
        local source = type(LootData) == "table" and LootData.WeaponUpgrade or nil
        if type(source) ~= "table" then error("Selected boon is not currently eligible") end
        local eligible = GetEligibleUpgrades({}, source, source)
        if findTargetOption(eligible, entry.trait) == nil then
          error("Selected boon is not currently eligible")
        end
        return { mode = "hammerNative", acquisition = acquisition }
      end
      if entry.acquisitionMode == "seleneTalent" then
        local slotted = seleneModel.currentSpell()
        if type(slotted) ~= "table" or slotted.Name ~= entry.spellName
            or #seleneModel.talentNodes(entry.trait, false) == 0 then
          error("Selene talent is unavailable for the current Path of Stars")
        end
        local talentRequirements = {
          "HeroHasTrait", "GetHeroTrait", "AddTraitToHero", "IncreaseTraitLevel",
          "UpdateTalentPointInvestedCache",
        }
        local base = type(TraitData) == "table" and TraitData[entry.trait] or nil
        if HeroHasTrait(entry.trait) and type(base) == "table"
            and type(base.AcquireFunctionName) == "string" then
          talentRequirements[#talentRequirements + 1] = "CallFunctionName"
        end
        requireFunctions("exact Selene talent acquisition", talentRequirements)
        return { mode = "seleneTalent", spellName = entry.spellName }
      end
      if entry.acquisitionMode == "echoLastRunExact" then
        requireFunctions("Echo previous-run exact eligibility", {
          "HeroHasTrait", "GetHeroTrait", "IsGodTrait", "IsTraitEligible", "HeroSlotFilled",
          "GetProcessedTraitData", "AddTraitToHero", "GetLootSourceName",
        })
        local eligible, rarity = echoModel.eligibleRarity(entry.trait)
        if not eligible then error("Echo previous-run boon is no longer eligible") end
        return { mode = "echoLastRunExact", rarity = rarity }
      end
      if entry.acquisitionMode == "direct" or entry.acquisitionMode == "costume" then
        requireFunctions("exact special boon acquisition", { "AddTraitToHero" })
        if entry.acquisitionMode == "costume" then
          if entry.sourceId ~= "Arachne" or not traitManagement.isArachneCostumeChoice(entry.trait) then
            error("Exact costume target is unavailable")
          end
          requireFunctions("exact costume acquisition", { "SetupCostume" })
        end
        return { mode = entry.acquisitionMode, acquisition = acquisition }
      end
      if entry.acquisitionMode ~= "ordinaryNative" then
        error("Exact boon acquisition strategy is unavailable")
      end

      requireFunctions("exact Olympian boon acquisition", {
        "DeepCopyTable", "GetReplacementTraits", "GetEligibleUpgrades",
        "GetProcessedTraitData", "RemoveWeaponTrait", "AddTraitToHero",
      })
      local source = type(LootData) == "table" and LootData[entry.sourceId] or nil
      if type(source) ~= "table" then error("Exact boon source is unavailable") end
      source = DeepCopyTable(source)
      source.PriorityUpgrades = singleTargetList(source.PriorityUpgrades, entry.trait)
      source.WeaponUpgrades = singleTargetList(source.WeaponUpgrades, entry.trait)
      source.Traits = singleTargetList(source.Traits, entry.trait)

      local replacement = findTargetOption(GetReplacementTraits({ entry.trait }), entry.trait)
      if replacement and replacement.TraitToReplace then
        return {
          mode = "ordinaryReplacement", source = source, option = replacement,
          acquisition = acquisition,
        }
      end

      local eligible = GetEligibleUpgrades({}, source, source)
      if findTargetOption(eligible, entry.trait) == nil then
        error("Selected boon is not currently eligible")
      end
      return { mode = "ordinaryNative", source = source, acquisition = acquisition }
    end

    -- The selected trait is processed at the caller's rarity and level, never
    -- through SetTraitsOnLoot: that native offer roll is where the Boon Rarity
    -- panel and forced Legendary/Duo options act on naturally offered boons.
    local function addOrdinaryExact(entry, exactPlan, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      local source = exactPlan.source
      local replacement = exactPlan.option
      local processed = GetProcessedTraitData({
        Unit = CurrentRun.Hero, TraitName = entry.trait,
        Rarity = exactPlan.acquisition.rarity, StackNum = exactPlan.acquisition.level,
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(processed) ~= "table" then error("Exact boon processing failed") end
      if replacement ~= nil then
        processed.TraitToReplace = replacement.TraitToReplace
        processed.OldRarity = replacement.OldRarity
        RemoveWeaponTrait(replacement.TraitToReplace)
        nativeOperations.validateOwner(nativeOwner)
      end
      local added = AddTraitToHero({
        TraitData = processed,
        PreProcessedForDisplay = replacement == nil,
        FromLoot = true,
      })
      nativeOperations.validateOwner(nativeOwner)
      if type(added) ~= "table" then error("Exact boon acquisition did not return a trait") end
      if type(CurrentRun.PickedTraits) == "table" then CurrentRun.PickedTraits[entry.trait] = true end
      if type(SessionMapState) == "table" then SessionMapState.LastUpgradeChoice = entry.trait end
      if type(CheckNewTraitManaReserveShrineUpgrade) == "function" then
        CheckNewTraitManaReserveShrineUpgrade(added, { IsGodLoot = true })
        nativeOperations.validateOwner(nativeOwner)
      end
      if type(CheckAndAddOlympianDuo) == "function" then
        CheckAndAddOlympianDuo(source)
        nativeOperations.validateOwner(nativeOwner)
      end
      return nil
    end

    local function prepareStoreTrait(entry, definition)
      requireFunctions("store trait spawning", { "GetProcessedTraitData", "AddTraitToHero" })
      local plan = {}
      if type(HeroHasTrait) == "function" and HeroHasTrait("ExtendedShopTrait") then
        requireFunctions("extended store trait eligibility", { "GetHeroTrait", "IsTraitActive" })
        local extension = GetHeroTrait("ExtendedShopTrait")
        if type(extension) == "table" and type(extension.ValidPermanentItemsLookup) == "table"
            and extension.ValidPermanentItemsLookup[entry.trait] and IsTraitActive(extension) then
          plan.makePermanent = true
          if finite(extension.BossExtension) then
            requireFunctions("extended store trait", { "UseHeroTraitsWithValue" })
            plan.bossExtension = extension.BossExtension
            if definition.CustomStatLinesWithShrineUpgrade ~= nil then
              requireFunctions("extended store trait shrine display", { "GetNumShrineUpgrades" })
            end
          end
        end
      end
      if definition.IncreaseUsesOnStack and type(HeroHasTrait) == "function" and HeroHasTrait(entry.trait) then
        requireFunctions("store trait stacking", { "GetHeroTrait", "UpdateTraitNumber" })
        plan.currentTrait = GetHeroTrait(entry.trait)
        if type(plan.currentTrait) ~= "table" then error("Existing store trait is unavailable") end
      end
      local room = CurrentRun.CurrentRoom
      if definition.StoreCostMultiplier and type(room) == "table" and type(room.Store) == "table"
          and type(room.Store.StoreOptions) == "table" then
        requireFunctions("store cost refresh", { "ShallowCopyTable" })
      end
      return plan
    end

    local function addStoreTrait(entry, plan, nativeOwner)
      -- Native processing can roll trait values. Resolve capabilities and the
      -- mounted owner before entering this first potentially effectful step.
      nativeOperations.validateOwner(nativeOwner)
      local traitData = GetProcessedTraitData({ Unit = CurrentRun.Hero, TraitName = entry.trait })
      nativeOperations.validateOwner(nativeOwner)
      if type(traitData) ~= "table" then error("Store trait processing failed") end
      if type(RecalculateStoreTraitDurations) == "function" then RecalculateStoreTraitDurations(traitData) end
      nativeOperations.validateOwner(nativeOwner)
      if plan.makePermanent then traitData.MakePermanent = true end
      if plan.bossExtension then
        traitData.UsesAsEncounters = false
        traitData.UsesAsRooms = false
        traitData.UsesAsBosses = true
        traitData.RemainingUses = plan.bossExtension
        traitData.StatLines = { "ExtendedStoreUsesRemainingDisplay1" }
        if traitData.CustomStatLinesWithShrineUpgrade ~= nil then
          local count = GetNumShrineUpgrades(traitData.CustomStatLinesWithShrineUpgrade.ShrineUpgradeName)
          nativeOperations.validateOwner(nativeOwner)
          if count > 0 then
            traitData.CustomStatLinesWithShrineUpgrade.StatLines[1] = "ExtendedStoreUsesRemainingDisplay1"
          end
        end
        UseHeroTraitsWithValue("BossExtension", true)
        nativeOperations.validateOwner(nativeOwner)
      end
      if plan.currentTrait then
        local currentTrait = GetHeroTrait(entry.trait)
        nativeOperations.validateOwner(nativeOwner)
        if currentTrait ~= plan.currentTrait then error("Existing store trait changed") end
        currentTrait.RemainingUses = number(currentTrait.RemainingUses) + number(traitData.RemainingUses)
        UpdateTraitNumber(currentTrait)
      else
        AddTraitToHero({ TraitData = traitData, SkipQuestStatusCheck = true, SkipAddToHUD = true })
      end
      nativeOperations.validateOwner(nativeOwner)
      if traitData.StoreCostMultiplier
          and type(CurrentRun.CurrentRoom) == "table"
          and type(CurrentRun.CurrentRoom.Store) == "table"
          and type(CurrentRun.CurrentRoom.Store.StoreOptions) == "table" then
        for _, currentUpgradeData in pairs(CurrentRun.CurrentRoom.Store.StoreOptions) do
          if type(currentUpgradeData) == "table" then
            currentUpgradeData.Processed = nil
            local overrides = ShallowCopyTable(currentUpgradeData)
            nativeOperations.validateOwner(nativeOwner)
            currentUpgradeData.DataOverrides = overrides
            currentUpgradeData.DataOverrides.ResourceCosts = nil
          end
        end
      end
      return nil
    end

    local function applyStandaloneEffect(entry, plan, nativeOwner)
      nativeOperations.validateOwner(nativeOwner)
      local operation = plan.effect.operation
      local hero = CurrentRun.Hero
      local count = #hero.Traits
      if plan.args then
        _G[operation](plan.args)
      elseif operation == "AddTraitToHero" then
        AddTraitToHero({ TraitName = entry.trait })
      elseif operation == "AddMaxHealth" then
        AddMaxHealth(plan.amount, nil, { NoHealing = plan.effect.noHealing, Silent = true })
      elseif operation == "AddMaxMana" then
        AddMaxMana(plan.amount, nil, { Silent = true })
      elseif operation == "AddArmor" then
        AddArmor(plan.amount, { Silent = true })
      elseif operation == "ApplySprintSpeedIncrease" then
        ApplySprintSpeedIncrease()
      elseif operation == "SetupBloodDropDisplay" then
        SetupBloodDropDisplay()
      else
        AddTrait(hero, entry.trait)
      end
      nativeOperations.validateOwner(nativeOwner)
      if not HeroHasTrait(entry.trait) then error("Exact effect did not mount") end
      if plan.oldCounter ~= nil then
        local value = GetHeroTrait(entry.trait)[plan.effect.counter]
        if not finite(value) or value <= plan.oldCounter then error("Exact effect did not mount") end
      elseif plan.oldArmor ~= nil then
        local armor = GetHeroTrait(entry.trait).CurrentArmor
        if not finite(armor) or armor <= plan.oldArmor then error("Exact effect did not mount") end
      elseif #hero.Traits <= count then
        error("Exact effect did not mount")
      end
    end

    local function addTraitReward(entry, exactPlan, nativeOwner)
      if exactPlan and exactPlan.mode == "chaos" then return runChaos(exactPlan, nativeOwner) end
      if exactPlan and exactPlan.mode == "seleneSpell" then
        seleneModel.applySpell(exactPlan.spellName, nativeOwner)
        return nil
      end
      if exactPlan and exactPlan.mode == "seleneTalent" then
        seleneModel.applyTalent(entry.trait, nativeOwner)
        return nil
      end
      if exactPlan and exactPlan.mode == "hammerNative" then
        hammerModel.applyExact(entry.trait, exactPlan.acquisition.rarity, nativeOwner)
        return nil
      end
      if exactPlan and exactPlan.mode == "echoLastRunExact" then
        echoModel.applyExact(entry.trait, exactPlan.rarity, nativeOwner)
        return nil
      end
      if exactPlan and exactPlan.mode == "costume" then
        traitManagement.applyCostume(entry.trait, nativeOwner)
        return nil
      end
      if exactPlan and exactPlan.mode == "standaloneEffect" then
        return applyStandaloneEffect(entry, exactPlan, nativeOwner)
      end
      if exactPlan and exactPlan.mode == "keepsakeEffect" then
        addTraitReward(exactPlan.ownerEntry, exactPlan.ownerPlan, nativeOwner)
        if not HeroHasTrait(entry.trait) then error("Exact effect did not mount") end
        return nil
      end
      if exactPlan and exactPlan.mode == "keepsake" then
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        local hero = CurrentRun.Hero
        local previous = exactPlan.previous
        GameState.LastAwardTrait = entry.trait
        local hasPrevious = previous and HeroHasTrait(previous)
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        local reAdd = hasPrevious and UnequipKeepsake(hero, previous) or nil
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        EquipKeepsake(hero, entry.trait, { FromLoot = true, AddToCache = exactPlan.cache,
          ForceRarity = exactPlan.forceRarity, SkipQuestStatusCheck = exactPlan.force })
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if not HeroHasTrait(entry.trait) then error("Exact keepsake did not mount") end
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if not exactPlan.force and TraitData[entry.trait].SwapInvalidateCheckpoint then InvalidateCheckpoint() end
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if reAdd ~= nil then TraitUIAdd(reAdd) end
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if previous ~= nil and not exactPlan.freeSwap and not exactPlan.force then
          CurrentRun.BlockedKeepsakes[#CurrentRun.BlockedKeepsakes + 1] = previous
        end
        if type(CurrentRun.ExpiredKeepsakes) == "table" then
          CurrentRun.ExpiredKeepsakes[entry.trait] = nil
        end
        if not exactPlan.freeSwap and entry.trait == "BonusMoneyKeepsake" then
          local trait = GetHeroTrait(entry.trait)
          local amount = round(trait.BonusMoney * GetTotalHeroTraitValue("MoneyMultiplier", {
            IsMultiplier = true,
          }))
          validateAcquisitionOwner(entry, exactPlan, nativeOwner)
          local flags = exactPlan.force and { NoLifetimeEffect = true, IgnoreAsLastResourceGained = true } or nil
          AddResource("Money", amount, entry.trait, flags)
          validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        end
        if exactPlan.force then
          M.forcedKeepsake = { run = CurrentRun, name = entry.trait }
          installHook("KeepsakeScreenClose", function(original, screen, ...)
            local forced = M.forcedKeepsake
            -- The native screen captured the durable choice, but a manual
            -- switch has to unmount the actual current-run keepsake.
            local selected = GameState.LastAwardTrait
            local swapping = forced and forced.run == CurrentRun and screen.LastTrait ~= selected
              and HeroHasTrait(forced.name)
            if swapping then screen.LastTrait = forced.name end
            local reply = table.pack(original(screen, ...))
            if M.forcedKeepsake == forced and forced and forced.run == CurrentRun
                and (not HeroHasTrait(forced.name) or swapping and selected ~= nil
                  and selected == GameState.LastAwardTrait and HeroHasTrait(selected)) then
              M.forcedKeepsake = nil
              releaseHook("KeepsakeScreenClose")
            end
            return table.unpack(reply, 1, reply.n)
          end, "session")
        else
          M.forcedKeepsake = nil
          releaseHook("KeepsakeScreenClose")
          UpdateFateStatus()
        end
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        return nil
      end
      if exactPlan and (exactPlan.mode == "weaponAspect" or exactPlan.mode == "weaponBase") then
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        local hero = CurrentRun.Hero
        UnequipWeaponUpgrade()
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        UnequipWeapon({ DestinationId = hero.ObjectId, Names = exactPlan.weapons, UnloadPackages = false })
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        for _, name in ipairs(exactPlan.weapons) do MapState.EquippedWeapons[name] = nil end
        EquipWeapon({ DestinationId = hero.ObjectId, Names = exactPlan.weapons })
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        for _, name in ipairs(exactPlan.weapons) do MapState.EquippedWeapons[name] = true end
        OrderAndApplyPropertyChanges(exactPlan.weaponLookup)
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        GameState.LastWeaponUpgradeName[entry.sourceId] = exactPlan.mode == "weaponAspect" and entry.trait or nil
        EquipWeaponUpgrade(hero, { SkipTraitHighlight = true, SkipQuestStatusCheck = true })
        if not HeroHasTrait(entry.trait) or GetEquippedWeapon() ~= entry.sourceId then
          error("Exact weapon state did not mount")
        end
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        return nil
      end
      if exactPlan and exactPlan.mode == "arcana" then
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if exactPlan.grant and not exactPlan.force then
          exactPlan.state.Equipped = true
          CurrentRun.TemporaryMetaUpgrades[entry.sourceId] = true
        end
        local trait = AddTraitToHero({
          TraitName = entry.trait, Rarity = exactPlan.rarity, SkipNewTraitHighlight = true,
          CustomMultiplier = exactPlan.multiplier, SourceName = entry.sourceId,
          SkipQuestStatusCheck = exactPlan.force,
        })
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if type(trait) ~= "table" or not HeroHasTrait(entry.trait) then error("Exact Arcana did not mount") end
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        local card = exactPlan.card
        if exactPlan.grant and card.OnGrantedFunctionName ~= nil then
          if exactPlan.force and card.OnGrantedFunctionName == "GrantMetaUpgradeCurrency" then
            if not HasHeroTraitValue("BlockMoney") then
              AddResource("Money", trait.BonusMoney, "RunStart",
                { NoLifetimeEffect = true, IgnoreAsLastResourceGained = true })
            end
          else
            thread(CallFunctionName, card.OnGrantedFunctionName, entry.trait, card.OnGrantedFunctionArgs, {})
          end
          validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        end
        if exactPlan.force then
          if not M.forcedArcana or M.forcedArcana.run ~= CurrentRun then
            M.forcedArcana = { run = CurrentRun, cards = {} }
          end
          M.forcedArcana.cards[entry.trait] = entry.sourceId
        end
        return nil
      end
      if exactPlan and exactPlan.mode == "familiar" then
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if GameState.EquippedFamiliar ~= nil then
          UnequipFamiliar(CurrentRun.Hero, { SkipPresentation = true })
          validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        end
        EquipFamiliar(exactPlan.unit, { FamiliarName = entry.sourceId, EnableAI = true })
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        UpdateFamiliarKits()
        validateAcquisitionOwner(entry, exactPlan, nativeOwner)
        if GameState.EquippedFamiliar ~= entry.sourceId or not HeroHasTrait(entry.trait) then
          error("Exact Familiar effect did not mount")
        end
        return nil
      end
      if exactPlan and exactPlan.mode == "biomeState" then
        GameState.NextBiomeStateName = entry.sourceId
        CheckBiomeStateStart(exactPlan.room)
        nativeOperations.validateOwner(nativeOwner)
        if CurrentRun.BiomeStateName ~= entry.sourceId or not HeroHasTrait(entry.trait) then
          error("Exact biome effect did not mount")
        end
        return nil
      end
      if exactPlan and (exactPlan.mode == "ordinaryNative" or exactPlan.mode == "ordinaryReplacement") then
        return addOrdinaryExact(entry, exactPlan, nativeOwner)
      end
      if exactPlan and exactPlan.mode == "direct" then
        AddTraitToHero({
          TraitName = entry.trait, FromLoot = true,
          Rarity = exactPlan.acquisition.rarity, StackNum = exactPlan.acquisition.level,
        })
        return nil
      end
      AddTraitToHero({ TraitName = entry.trait, FromLoot = true })
      nativeOperations.validateOwner(nativeOwner)
      if entry.sourceId == "Arachne" then
        SetupCostume()
      end
      return nil
    end

    local function spawnConsumable(rewardId, nativeOwner)
      local objectId = SpawnObstacle({
        Name = rewardId, DestinationId = CurrentRun.Hero.ObjectId, Group = "Standing", OffsetX = 100,
      })
      if not finite(objectId) then error("Consumable spawn did not return an object ID") end
      nativeOperations.validateOwner(nativeOwner)
      local item = CreateConsumableItem(objectId, rewardId, 0, {
        IgnoreSounds = true, RunProgressUpgradeEligible = true, AutoLoadPackages = true, IgnoreAssert = true,
      })
      if item == nil then error("Consumable initialization failed") end
      if type(item) == "table" then
        item.DoesNotBlockExit = true
        item.IgnorePurchase = true
        item.PurchaseRequirements = nil
      end
      return objectId
    end

    local function prepareGenericLoot(rewardId)
      local lootData = type(LootData) == "table" and LootData[rewardId] or nil
      if type(lootData) ~= "table" then error("Loot reward is unavailable") end
      if rewardId == "SpellDrop" then
        requireFunctions("Selene room reward spawning", { "SpawnRoomReward" })
        return
      end
      requireFunctions("loot spawning", { "CreateLoot" })
      local setup = lootData.SetupEvents
      if setup ~= nil then
        if type(setup) ~= "table" then error("Unsupported loot setup events") end
        -- Validate every event before even the first package load, including
        -- sparse tables that ipairs would stop inspecting at the first gap.
        for _, event in pairs(setup) do
          local fn = type(event) == "table" and event.FunctionName or nil
          if fn ~= "SilenceForDreamRun" and fn ~= "PregenerateSpells" then
            error("Unsupported loot setup event: " .. tostring(fn))
          end
          requireFunctions("loot setup", { fn })
          if event.Args ~= nil and (type(event.Args) ~= "table" or event.Args.BlockInteract or event.Args.ForceTextLines) then
            error("Unsupported loot setup arguments")
          end
        end
      end
      local packages, packageSeen = {}, {}
      local function addPackage(value)
        if type(value) == "string" and value ~= "" then
          if not packageSeen[value] then
            packageSeen[value] = true
            packages[#packages + 1] = value
          end
        elseif type(value) == "table" then
          if type(value.Name) == "string" then addPackage(value.Name) end
          if type(value.Names) == "table" then addPackage(value.Names) end
          for key, item in pairs(value) do
            if key ~= "Name" and key ~= "Names"
                and (type(item) == "string" or type(item) == "table") then
              addPackage(item)
            end
          end
        end
      end
      addPackage(lootData.RequiredPackage)
      addPackage(lootData.RequiredPackages)
      if type(GameData) == "table" and type(GameData.MissingPackages) == "table" then
        addPackage(GameData.MissingPackages[rewardId])
      end
      if #packages > 0 then requireFunctions("loot package loading", { "LoadPackages" }) end
      return packages
    end

    local function spawnGenericLoot(rewardId, packages, nativeOwner)
      if rewardId == "SpellDrop" then
        local loot = SpawnRoomReward(CurrentRun.CurrentRoom, {
          RewardOverride = "SpellDrop",
          SpawnRewardOnId = CurrentRun.Hero.ObjectId, AutoLoadPackages = true,
        })
        if type(loot) ~= "table" or not finite(loot.ObjectId) then
          error("Selene loot spawn did not return an object ID")
        end
        return loot.ObjectId
      end
      if #packages > 0 then
        local ok, message = pcall(LoadPackages, { Names = packages })
        if not ok then error("Loot package loading failed: " .. tostring(message)) end
        nativeOperations.validateOwner(nativeOwner)
      end
      local loot = CreateLoot({
        Name = rewardId, SpawnPoint = CurrentRun.Hero.ObjectId,
        OffsetX = 100, AutoLoadPackages = true, DoesNotBlockExit = true,
      })
      if type(loot) ~= "table" or not finite(loot.ObjectId) then
        error("Loot spawn did not return an object ID")
      end
      return loot.ObjectId
    end

    local function equipForRun(entry, plan, nativeOwner)
      local state = plan.gameState
      local original, traitsTaken = state.TraitsTaken, {}
      for key, value in pairs(original) do traitsTaken[key] = value end
      local lastPicked, lastAward = state.LastPickedTraitName, state.LastAwardTrait
      local weapons = plan.weaponSelections
      local selectedAspect = weapons and weapons[entry.sourceId]
      state.TraitsTaken = traitsTaken
      local ok, result = pcall(addTraitReward, entry, plan, nativeOwner)
      local ownsTraitsTaken = state.TraitsTaken == traitsTaken
      if ownsTraitsTaken then state.TraitsTaken = original end
      state.LastPickedTraitName = lastPicked
      state.LastAwardTrait = lastAward
      if weapons then weapons[entry.sourceId] = selectedAspect end
      if not ok then error(result, 0) end
      if not ownsTraitsTaken then error("Exact acquisition owner changed") end
      return result
    end

    local function runReward(plan, nativeOwner)
      local entry, rewardId, exactPlan = plan.entry, plan.rewardId, plan.exactPlan
      if entry.spawnMode == "weapon_loot" then
        local loot = CreateWeaponLoot({
          SpawnPoint = CurrentRun.Hero.ObjectId, OffsetX = 100,
          DoesNotBlockExit = true, SuppressSpawnSounds = true,
        })
        if type(loot) ~= "table" or not finite(loot.ObjectId) then
          error("Daedalus Hammer shop spawn did not return an object ID")
        end
        return loot.ObjectId
      end
      if entry.spawnMode == "hermes_loot" then
        local loot = CreateHermesLoot({
          SpawnPoint = CurrentRun.Hero.ObjectId, OffsetX = 100,
          DoesNotBlockExit = true, SuppressSpawnSounds = true, BoughtFromShop = true,
        })
        if type(loot) ~= "table" or not finite(loot.ObjectId) then
          error("Hermes shop spawn did not return an object ID")
        end
        loot.CanReceiveGift = false
        return loot.ObjectId
      end
      if entry.spawnMode == "random_loot" or entry.spawnMode == "boosted_random_loot" then
        local forceLootName = plan.forceLootName
        if plan.gods then
          forceLootName = GetRandomValue(plan.gods)
          nativeOperations.validateOwner(nativeOwner)
          if type(forceLootName) ~= "string" or forceLootName == "" then
            error("Olympian boon selection failed")
          end
        end
        local lootArgs = {
          ForceLootName = forceLootName, SpawnPoint = CurrentRun.Hero.ObjectId, OffsetX = 100,
          BoughtFromShop = true, DoesNotBlockExit = true, AutoLoadPackages = true,
        }
        if entry.spawnMode == "boosted_random_loot" then
          lootArgs.AddBoostedAnimation = true
          lootArgs.BoonRaritiesOverride = { Legendary = 0.1, Epic = 0.25, Rare = 0.90 }
        end
        local loot = GiveLoot(lootArgs)
        if type(loot) ~= "table" or not finite(loot.ObjectId) then
          error("Random shop boon spawn did not return an object ID")
        end
        loot.CanReceiveGift = false
        if lootArgs.BoonRaritiesOverride ~= nil then
          loot.BoonRaritiesOverride = lootArgs.BoonRaritiesOverride
        end
        return loot.ObjectId
      end
      if entry.kind == "trait" then
        if plan.store then
          addStoreTrait(entry, plan.store, nativeOwner)
          if exactPlan and not HeroHasTrait(entry.trait) then error("Exact temporary effect did not mount") end
          return nil
        end
        if exactPlan and exactPlan.force then return equipForRun(entry, exactPlan, nativeOwner) end
        return addTraitReward(entry, exactPlan, nativeOwner)
      end
      if entry.kind == "consumable" then return spawnConsumable(rewardId, nativeOwner) end
      return spawnGenericLoot(rewardId, plan.packages, nativeOwner)
    end

    local function prepareSpawn(plan)
      local entry, rewardId = plan.entry, plan.rewardId
      if entry.kind == "consumable" and (type(ConsumableData) ~= "table" or type(ConsumableData[rewardId]) ~= "table") then
        error("Consumable reward is unavailable")
      end
      if entry.spawnMode == "weapon_loot" then
        requireFunctions("shop hammer spawning", { "CreateWeaponLoot" })
      elseif entry.spawnMode == "hermes_loot" then
        requireFunctions("shop Hermes spawning", { "CreateHermesLoot" })
      elseif entry.spawnMode == "random_loot" or entry.spawnMode == "boosted_random_loot" then
        requireFunctions("random shop boon spawning", { "GiveLoot" })
        if type(GetEligibleInteractedGods) == "function" then
          -- GetEligibleInteractedGod draws from the global RNG even for an
          -- empty list. Check the native pool first and only draw in work.
          requireFunctions("random shop boon spawning", { "GetRandomValue" })
          plan.gods = GetEligibleInteractedGods()
          if type(plan.gods) ~= "table" or next(plan.gods) == nil then
            error("No eligible Olympian boon is available")
          end
          for _, name in pairs(plan.gods) do
            if type(name) ~= "string" or name == "" then error("Olympian boon pool is unavailable") end
          end
        else
          requireFunctions("random shop boon spawning", { "GetEligibleInteractedGod" })
          plan.forceLootName = GetEligibleInteractedGod()
          if type(plan.forceLootName) ~= "string" or plan.forceLootName == "" then
            error("No eligible Olympian boon is available")
          end
        end
      elseif entry.kind == "trait" then
        local definition = type(TraitData) == "table" and TraitData[entry.trait] or nil
        if type(definition) ~= "table" then error("Trait reward is unavailable") end
        if entry.storeTrait or (plan.exactPlan and plan.exactPlan.mode == "storeTrait") then
          plan.store = prepareStoreTrait(entry, definition)
        elseif not plan.exactPlan then
          requireFunctions("special blessing", { "AddTraitToHero" })
          if entry.sourceId == "Arachne" then requireFunctions("Arachne costume spawning", { "SetupCostume" }) end
        end
      elseif entry.kind == "consumable" then
        requireFunctions("consumable spawning", { "SpawnObstacle", "CreateConsumableItem" })
      else
        plan.packages = prepareGenericLoot(rewardId)
      end
    end

    local function prepare(command, params)
      if command == "acquire_chaos_pair" then
        if M.runtimeOwners.runHero() == nil
            or (type(ScreenState) == "table" and ScreenState.InTransition)
            or type(params.blessing) ~= "string" or params.blessing == ""
            or type(params.curse) ~= "string" or params.curse == "" then
          error("Chaos exact acquisition is unavailable")
        end
        local encounters = nil
        if params.encounters ~= nil then
          if type(params.encounters) ~= "number"
              or params.encounters ~= math.floor(params.encounters)
              or params.encounters < 1 or params.encounters > 100 then
            error("Chaos encounter count must be a whole number from 1 to 100")
          end
          encounters = params.encounters
        end
        local acquisition = requestedAcquisition(
          params, M.catalogProjection.acquisitionOptions("chaosBlessing", params.blessing))
        return {
          chaosPlan = prepareChaos(params.blessing, params.curse, "exact Chaos pair acquisition", acquisition, encounters),
        }
      end
      if command ~= "spawn_reward" then error("Unknown reward acquisition command") end

      local _, allowed = M.catalogProjection.rewards()
      local rewardId = params.reward
      local entry = type(rewardId) == "string" and allowed[rewardId] or nil
      if not entry then entry = echoModel.hiddenEntry(rewardId) end
      if not entry then error("Unknown or unsupported reward") end
      local exactTrait = entry.kind == "trait" and entry.group == "exact"
      if exactTrait then
        if M.runtimeOwners.runHero() == nil then
          error("Exact reward acquisition requires a live Hero/run owner")
        end
      elseif M.runtimeOwners.rewardContext() == nil then
        error("Reward spawning requires a live reward context")
      end
      if type(ScreenState) == "table" and ScreenState.InTransition then
        error("Cannot spawn a reward during a transition")
      end
      -- Pickups and loot carry no acquisition options, so they accept neither.
      local acquisition = requestedAcquisition(params, exactTrait and entry or noAcquisitionOptions)
      if params.force ~= nil and type(params.force) ~= "boolean" then error("Force equipment is unavailable") end
      if params.force then
        if not exactTrait or (entry.acquisitionMode ~= "keepsake" and entry.acquisitionMode ~= "weaponAspect"
            and entry.acquisitionMode ~= "arcana") or type(GameState.TraitsTaken) ~= "table"
            or M.runtimeOwners.currentRoom() == nil or CurrentHubRoom ~= nil then
          error("Force equipment is unavailable")
        end
        acquisition.force = true
      end
      local exactPlan = prepareExactReward(entry, acquisition)
      local roomScoped = exactPlan and (exactPlan.mode == "keepsake" or exactPlan.mode == "keepsakeEffect" or exactPlan.mode == "storeTrait"
        or exactPlan.mode == "weaponAspect" or exactPlan.mode == "weaponBase"
        or exactPlan.mode == "familiar" or exactPlan.mode == "biomeState"
        or (exactPlan.mode == "arcana" and exactPlan.grant)
        or (exactPlan.mode == "standaloneEffect" and exactPlan.effect.operation == "AddArmor"))
      local ownerKeys = exactTrait and not roomScoped
        and { "session", "run", "hero" } or { "session", "run", "hero", "room", "map" }
      local mode = exactPlan and exactPlan.mode
      -- These acquisition paths publish choice/spell bookkeeping themselves.
      if mode == "ordinaryNative" or mode == "ordinaryReplacement" or mode == "chaos"
          or mode == "hammerNative" or mode == "echoLastRunExact" or mode == "seleneSpell" then
        ownerKeys[#ownerKeys + 1] = "sessionMap"
      end
      if mode == "seleneSpell" then ownerKeys[#ownerKeys + 1] = "map" end
      -- Native AddTraitData records TraitsTaken under GameState for every
      -- mounted acquisition, including Chaos and source-derived effects.
      if entry.kind == "trait" then ownerKeys[#ownerKeys + 1] = "gameState" end
      local persistentPlan = exactPlan and (exactPlan.ownerPlan or exactPlan)
      if persistentPlan and persistentPlan.resources ~= nil then ownerKeys[#ownerKeys + 1] = "resources" end
      local plan = { rewardId = rewardId, entry = entry, exactPlan = exactPlan, ownerKeys = ownerKeys }
      local owner = nativeOperations.owner(ownerKeys)
      prepareSpawn(plan)
      nativeOperations.validateOwner(owner)
      return plan
    end

    local function run(command, record, plan)
      if command == "acquire_chaos_pair" then return runChaos(plan.chaosPlan, record.nativeOwner) end
      if command == "spawn_reward" then return runReward(plan, record.nativeOwner) end
      error("Unknown reward acquisition command")
    end

    return { prepare = prepare, run = run }
  end)()

  local function editResource(id, target)
    local current = number(GameState.Resources[id])
    if M.resourceLocks[id] ~= nil then M.resourceLocks[id] = target end
    local delta = target - current
    if delta == 0 then return end
    if resourceRunAccountingReady() and type(AddResource) == "function" and type(SpendResource) == "function" then
      local args = { Silent = true, SkipVoiceLines = true, SkipInventoryObjective = true,
        IgnoreAsLastResourceGained = true, SkipQuestStatusCheck = true, SkipResourceSpendPresentation = true }
      if delta > 0 then AddResource(id, delta, trainerSource, args)
      else SpendResource(id, -delta, trainerSource, args) end
    else
      -- The Crossroads can exist without CurrentRun.ResourcesGained/Spent.
      -- Native AddResource indexes those tables unconditionally, so use the
      -- save-backed resource fields directly and keep lifetime accounting
      -- coherent rather than fabricating a fake run.
      GameState.Resources[id] = target
      if delta > 0 then
        GameState.LifetimeResourcesGained[id] = number(GameState.LifetimeResourcesGained[id]) + delta
      else
        GameState.LifetimeResourcesSpent = GameState.LifetimeResourcesSpent or {}
        GameState.LifetimeResourcesSpent[id] = number(GameState.LifetimeResourcesSpent[id]) - delta
      end
    end
    if number(GameState.Resources[id]) ~= target then error("Resource setter did not reach the requested amount") end
    if id == "Money" then refreshMoney() end
  end
  local function editVital(vital, field, value, exact)
    if vital ~= "health" and vital ~= "mana" and vital ~= "armor" and vital ~= "primedMana" then error("Unknown vital") end
    if not M.runtimeOwners.vitalAvailable(vital) then error("Vital owner is unavailable for editing") end
    if not finite(value) or value < 0 or value > 999999 then error("Vital value must be 0..999999") end
    if field ~= "current" and field ~= "max" then error("Unknown vital field") end
    local hero = CurrentRun.Hero
    if vital == "health" then
      if field == "max" then
        if value < 1 then error("Maximum health must be at least 1") end
        runtimeState.markMutation()
        hero.MaxHealth = value
        if number(hero.Health) > value then hero.Health = value end
        if number(hero.Health) < 1 then hero.Health = 1 end
      else
        if value < 1 then error("Current health must be at least 1") end
        if exact and value > hero.MaxHealth then error("Metric target exceeds current capacity") end
        runtimeState.markMutation()
        hero.Health = math.min(value, number(hero.MaxHealth))
      end
      if type(M.vitalLocks.health) == "table" then
        M.vitalLocks.health = { current = number(hero.Health), max = number(hero.MaxHealth) }
      end
      refreshHealth()
      return
    end
    if vital == "primedMana" then
      if field ~= "current" then error("Unknown vital field") end
      if value > hero.MaxMana then error("Metric target exceeds current capacity") end
      M.setPrimedMana(value)
      return
    end
    if vital == "mana" then
      requireFunctions("mana editing", { "UpdateWeaponMana", "UpdateManaMeterUI" })
      if field == "max" then
        runtimeState.markMutation()
        hero.MaxMana = value
        local available = value
        if type(GetHeroMaxAvailableMana) == "function" then
          local ok, result = pcall(GetHeroMaxAvailableMana)
          if ok and finite(result) then available = result end
        end
        if number(hero.Mana) > available then hero.Mana = math.max(0, available) end
      else
        local available = number(hero.MaxMana)
        if type(GetHeroMaxAvailableMana) == "function" then
          local ok, result = pcall(GetHeroMaxAvailableMana)
          if ok and finite(result) then available = result
          elseif exact then error("Metric capacity unavailable") end
        end
        available = math.max(0, available)
        if exact and value > available then error("Metric target exceeds current capacity") end
        runtimeState.markMutation()
        hero.Mana = math.min(value, available)
      end
      if type(M.vitalLocks.mana) == "table" then
        M.vitalLocks.mana = { current = number(hero.Mana), max = number(hero.MaxMana) }
      end
      refreshMana()
      return
    end
    -- Armor/HealthBuffer is a temporary pool, not a user-facing current/max
    -- pair. Keep only its current amount in the trainer. MaxHealthBuffer may be
    -- raised internally so the engine can hold a requested larger buffer, but
    -- it is neither displayed nor locked as an independent stat.
    if field ~= "current" then error("Armor exposes only a current value") end
    local maximum = number(hero.MaxHealthBuffer)
    runtimeState.markMutation()
    if value > maximum then hero.MaxHealthBuffer = value; maximum = value end
    hero.HealthBuffer = math.min(value, maximum)
    if type(M.vitalLocks.armor) == "table" then M.vitalLocks.armor.current = number(hero.HealthBuffer) end
    refreshHealth()
  end
  function runtimeState.dispatch(command, params)
    params = params or {}
    if type(params) ~= "table" then error("Parameters must be a table") end
    -- A yielding native action can become uncertain between Host observations.
    -- Close the resident mutation boundary immediately, before reconciliation
    -- can restore desired hooks or a different request can spend again.
    if M.terminalActionUnknown then
      if command == "status" then return state(params.includeCatalogs) end
      if command ~= "cleanup" and command ~= "disable_all" then
        error("MGT_OUTCOME_UNKNOWN: Previous action outcome is unknown; do not retry")
      end
    end
    M.metricOwnerScope.requireCurrent(command, params)
    if command == "status" then return state(params.includeCatalogs) end
    if command == "stage_desired_locks" then
      -- This is an internal, idempotent preference-replay operation. In a menu
      -- or Hero-less hub, transport the complete lock intent into resident Lua
      -- once, so the existing frame/owner guard can remount it later without a
      -- Host timer or an unrelated status request.
      if runtimeState.preferenceReplayDepth == 0 then error("Desired lock staging requires a replay batch") end
      for _, key in ipairs({ "statLocks", "vitalLocks", "resourceLocks", "elementLocks" }) do
        if type(params[key]) ~= "table" then error("Invalid staged lock family: " .. key) end
      end
      local stats, vitals, resources, elements = {}, {}, {}, {}
      for stat, value in pairs(params.statLocks) do
        local entry = statRegistry[stat]
        if entry == nil or not finite(value) or value < entry.min or value > entry.max
            or entry.integer and value % 1 ~= 0 then error("Invalid staged stat") end
        stats[stat] = value
      end
      for vital, row in pairs(params.vitalLocks) do
        local minimum = vital == "health" and 1 or 0
        if (vital ~= "health" and vital ~= "mana" and vital ~= "armor" and vital ~= "primedMana")
            or type(row) ~= "table" or not finite(row.current)
            or row.current < minimum or row.current > 999999 then error("Invalid staged vital") end
        if vital ~= "armor" and vital ~= "primedMana" then
          if not finite(row.max) or row.max < minimum or row.max > 999999
              or row.current > row.max then error("Invalid staged vital maximum") end
          vitals[vital] = { current = row.current, max = row.max }
        else
          vitals[vital] = { current = row.current }
        end
      end
      for id, value in pairs(params.resourceLocks) do
        if type(id) ~= "string" or #id == 0 or not finite(value)
            or value % 1 ~= 0 or value < 0 or value > 999999 then error("Invalid staged resource") end
        resources[id] = value
      end
      for element, value in pairs(params.elementLocks) do
        if type(element) ~= "string" or #element == 0 or not finite(value)
            or value % 1 ~= 0 or value < 0 or value > 999999 then error("Invalid staged element") end
        elements[element] = value
      end
      local rerolls = params.rerollsLock
      if rerolls ~= nil and (not finite(rerolls) or rerolls % 1 ~= 0
          or rerolls < 0 or rerolls > 999999) then error("Invalid staged rerolls") end
      runtimeState.markMutation()
      for stat in pairs(M.statLocks) do M.statTargets[stat] = nil end
      for stat, value in pairs(stats) do M.statTargets[stat] = value end
      M.statLocks, M.vitalLocks, M.resourceLocks = stats, vitals, resources
      M.elementLocks, M.rerollsLock = elements, rerolls
      reconcileDesired(false)
      if anyDesired() then installGuard()
      elseif not anyRuntimeActive() then releaseGuard() end
      return state(params.includeCatalogs)
    end
    if command == "generate_chamber_facility" then
      local target
      return actionLedger.run(command, params,
        function(record) return runtimeState.roomGeneration.generateFacility(record, target) end,
        function() target = runtimeState.roomGeneration.prepareFacility(params) end)
    end
    if command == "generate_chaos_gate" then
      local target
      return actionLedger.run(command, params,
        function(record) return runtimeState.roomGeneration.generateChaos(record, target) end,
        function() target = runtimeState.roomGeneration.prepareChaos(params) end)
    end
    if command == "generate_gathering" then
      local target
      return actionLedger.run(command, params, function(record) return runtimeState.roomGeneration.generate(record, target) end,
        function() target = runtimeState.roomGeneration.prepare(params) end)
    end
    if command == "mature_garden" then
      local target
      return actionLedger.run(command, params, function(record) M.gardenMaturity.mature(record, target) end,
        function() target = M.gardenMaturity.prepare(params) end)
    end
    if command == "spawn_reward" or command == "acquire_chaos_pair" then
      local plan
      return actionLedger.run(command, params,
        function(record) return rewardAcquisition.run(command, record, plan) end,
        function()
          plan = rewardAcquisition.prepare(command, params)
          return plan
        end)
    end
    if command == "set_chaos_gate_probability" then
      runtimeState.roomGeneration.setChaosProbability(params.probability)
      if runtimeState.preferenceReplayDepth == 0 then synchronize() end
      return state(params.includeCatalogs)
    end
    if command == "set_gathering_probabilities" then
      runtimeState.roomGeneration.setProbabilities(params.probabilities)
      if runtimeState.preferenceReplayDepth == 0 then synchronize() end
      return state(params.includeCatalogs)
    end
    if command == "cleanup" or command == "disable_all" then
      M.metricOwnerScope.retire()
      local hadPriming = owns("GetHeroMaxAvailableMana")
      local hadMana = M.infiniteMana or hadPriming
      runtimeState.markMutation()
      disable()
      if hadPriming and not M.terminalActionUnknown and M.runtimeOwners.manaAvailable() then
        local available = GetHeroMaxAvailableMana()
        if finite(available) then CurrentRun.Hero.Mana = math.min(CurrentRun.Hero.Mana, available) end
      end
      if not M.terminalActionUnknown and hadMana and M.runtimeOwners.manaAvailable()
          and type(UpdateWeaponMana) == "function" and type(UpdateManaMeterUI) == "function" then refreshMana() end
      return state(params.includeCatalogs)
    end
    if command == "set_vital" then
      -- A Workbench value is an exact target, not a request to clamp it. The
      -- actual capacity may have changed after the maximum edit's receipt.
      -- Legacy direct commands retain the original native clamp semantics.
      editVital(params.vital, params.field, params.value, params.expectedMetricOwner ~= nil)
      return state(params.includeCatalogs)
    end
    if command == "set_counter" then
      if not M.runtimeOwners.heroAvailable() then error("Current Hero owner is unavailable for counter editing") end
      if params.counter == "biomeTime" then
        if not (type(CurrentRun) == "table" and CurrentRun.ActiveBiomeTimer and finite(CurrentRun.BiomeTime)) then
          error("Vow of Time is inactive or unavailable")
        end
        if not finite(params.value) or params.value < 0 or params.value > 999999 or params.value % 1 ~= 0 then
          error("Biome time must be an integer number of seconds between 0 and 999999")
        end
        if M.biomeTimerFrozen and params.value <= 0 then
          error("Restore a positive balance before freezing the biome timer")
        end
        runtimeState.markMutation()
        CurrentRun.BiomeTime = params.value
        return state(params.includeCatalogs)
      end
      if params.counter ~= "spellCharge" then error("Unknown counter") end
      if not finite(params.value) or params.value < 0 or params.value > 999999 then error("Counter value must be 0..999999") end
      runtimeState.markMutation()
      CurrentRun.SpellCharge = params.value
      if type(UpdateSpellActiveStatus) == "function" then runtimeState.nativeMutation(UpdateSpellActiveStatus) end
      -- If the always-ready feature is desired, its invariant wins on the next
      -- guard pass; setting a lower value while it is enabled is therefore
      -- intentionally temporary.
      return state(params.includeCatalogs)
    end
    if command == "lock_biome_time" then
      if type(params.locked) ~= "boolean" then error("locked must be boolean") end
      -- Desired intent can replay before a timed run; a nonpositive balance
      -- remains expired until a positive value is explicitly restored.
      runtimeState.markMutation()
      M.biomeTimerFrozen = params.locked
      if params.locked then installGuard()
      elseif not anyDesired() and not anyRuntimeActive() then releaseGuard() end
      return state(params.includeCatalogs)
    end
    if command == "lock_vital" then
      if params.vital ~= "health" and params.vital ~= "mana" and params.vital ~= "armor" and params.vital ~= "primedMana" then error("Unknown vital") end
      if not M.runtimeOwners.vitalAvailable(params.vital) then error("Vital owner is unavailable for locking") end
      if type(params.locked) ~= "boolean" then error("locked must be boolean") end
      runtimeState.markMutation()
      if params.locked then
        local hero = CurrentRun.Hero
        if params.vital == "health" then M.vitalLocks.health = { current = number(hero.Health), max = number(hero.MaxHealth) }
        elseif params.vital == "mana" then M.vitalLocks.mana = { current = number(hero.Mana), max = number(hero.MaxMana) }
        elseif params.vital == "primedMana" then
          M.vitalLocks.primedMana = { current = math.max(0, hero.MaxMana - GetHeroMaxAvailableMana()) }
        else M.vitalLocks.armor = { current = number(hero.HealthBuffer) } end
        enforceVital(params.vital)
        installGuard()
      elseif params.vital == "primedMana" and M.vitalLocks.primedMana then
        local current = M.vitalLocks.primedMana.current
        M.vitalLocks.primedMana = nil
        M.setPrimedMana(current)
      else M.vitalLocks[params.vital] = nil end
      if not anyDesired() and not anyRuntimeActive() then releaseGuard() end
      return state(params.includeCatalogs)
    end
    if command == "set_element" or command == "lock_element" then
      if not M.runtimeOwners.elementsAvailable() then error("Elements are unavailable") end
      local element = params.element
      if type(element) ~= "string" or (type(TraitElementData) == "table" and TraitElementData[element] == nil) then error("Unknown element") end
      if command == "set_element" then
        integer(params.amount, 0)
        runtimeState.markMutation()
        CurrentRun.Hero.Elements[element] = params.amount
        if M.elementLocks[element] ~= nil then M.elementLocks[element] = params.amount end
        refreshHighestElementCount()
        if type(CheckActivatedTraits) == "function" then runtimeState.nativeMutation(CheckActivatedTraits, CurrentRun.Hero, { SkipPresentation = true }) end
      else
        if type(params.locked) ~= "boolean" then error("locked must be boolean") end
        runtimeState.markMutation()
        if params.locked then M.elementLocks[element] = number(CurrentRun.Hero.Elements[element]); installGuard()
        else M.elementLocks[element] = nil end
      end
      if not anyDesired() and not anyRuntimeActive() then releaseGuard() end
      return state(params.includeCatalogs)
    end
    if command == "set_stat" then
      local stat, locked, value = params.stat, params.locked, params.value
      local entry = statRegistry[stat]
      if entry == nil then error("Unknown stat") end
      if locked ~= nil and type(locked) ~= "boolean" then error("locked must be boolean") end
      local preserveValue = params.preserveValue
      if preserveValue ~= nil and type(preserveValue) ~= "boolean"
          or preserveValue and locked ~= false then error("Invalid preserveValue for stat") end
      local previousTarget, previousLock = M.statTargets[stat], M.statLocks[stat]
      local hadActiveRuntime = locked ~= false and previousTarget ~= nil and M.statRuntime[stat] ~= nil
      if locked ~= false then
        local support = statSupport()
        if not support[stat] then error("Stat is unavailable in this game build") end
        local available = statAvailableMap(support)
        if not available[stat] then error("Stat owner is unavailable") end
        if locked and value == nil then
          value = statState(stat, M.runtimeOwners.hero(), support).value
          if value == nil then error("Stat reading is unavailable") end
        end
        if not finite(value) then error("Stat value must be finite") end
        if entry.integer and value % 1 ~= 0 then error("Stat value must be an integer") end
        if value < entry.min or value > entry.max then error("Stat value is outside the supported range") end
        M.statTargets[stat] = value
        if locked == true or M.statLocks[stat] ~= nil then M.statLocks[stat] = value end
      else
        M.statLocks[stat] = nil
      end
      M.featureErrors["stat:" .. stat] = nil
      local ok, message = pcall(function()
        if locked == false and not preserveValue then
          M.statTargets[stat] = nil
          entry.release()
        end
        reconcileDesired(true, "stat:" .. stat, hadActiveRuntime)
      end)
      if not ok then
        if M.terminalActionUnknown then error(message) end
        M.statTargets[stat] = previousTarget
        M.statLocks[stat] = previousLock
        M.featureErrors["stat:" .. stat] = nil
        if not hadActiveRuntime then reconcileDesired(false, "stat:" .. stat) end
        error(message)
      end
      if anyDesired() then installGuard() elseif not anyRuntimeActive() then releaseGuard() end
      runtimeState.markMutation()
      return state(params.includeCatalogs)
    end
    if command == "apply_world_exit" then
      return actionLedger.run(
        command, params,
        function() worldActions.apply(params); return nil, "completed" end,
        function() worldActions.preflightApply(params); return nil end
      )
    end
    if command == "cancel_world_exit" then
      return actionLedger.run(
        command, params,
        function() worldActions.cancel(params); return nil, "completed" end,
        function() worldActions.preflightCancel(params); return nil end
      )
    end
    if command == "apply_world_occurrence" then
      return actionLedger.run(
        command, params,
        function() worldActions.applyOccurrence(params); return nil, "completed" end,
        function() worldActions.preflightOccurrenceApply(params); return nil end
      )
    end
    if command == "cancel_world_occurrence" then
      return actionLedger.run(
        command, params,
        function() worldActions.cancelOccurrence(params); return nil, "completed" end,
        function() worldActions.preflightOccurrenceCancel(params); return nil end
      )
    end
    if command == "set_boon_rarity" then
      local target = params.target or M.boonRarityTarget
      if target ~= "Common" and target ~= "Rare" and target ~= "Epic" and target ~= "Heroic" then error("Unknown boon rarity target") end
      if params.forceLegendary ~= nil and type(params.forceLegendary) ~= "boolean" then error("forceLegendary must be boolean") end
      if params.forceDuo ~= nil and type(params.forceDuo) ~= "boolean" then error("forceDuo must be boolean") end
      runtimeState.markMutation()
      M.boonRarityTarget = target
      if params.forceLegendary ~= nil then M.boonForceLegendary = params.forceLegendary end
      if params.forceDuo ~= nil then M.boonForceDuo = params.forceDuo end
      if M.desiredFeatures.boonRarityEnabled then reconcileDesired(true, "boonRarityEnabled") end
      return state(params.includeCatalogs)
    end
    if command == "set_feature" then
      local feature, value = params.feature, params.value
      local spec = runtimeConfig.residentMultipliers[feature]
      if spec then
        if not finite(value) or value < spec.min or value > spec.max then
          error("Multiplier must be " .. spec.min .. ".." .. spec.max)
        end
        if feature == "damageMultiplier" then
          local locked = params.locked
          if locked == nil then locked = value ~= 1 end
          if type(locked) ~= "boolean" then error("Feature value must be boolean") end
          local previous, wasLocked = M.damageMultiplier, M.damageMultiplierLocked
          M.damageMultiplier, M.damageMultiplierLocked = value, locked
          M.featureErrors.damageMultiplier = nil
          local ok, message = pcall(function() reconcileDesired(true, "damageMultiplier") end)
          if not ok then
            if M.terminalActionUnknown then error(message) end
            M.damageMultiplier, M.damageMultiplierLocked = previous, wasLocked
            M.featureErrors.damageMultiplier = nil
            reconcileDesired(false, "damageMultiplier")
            error("Feature unavailable: " .. tostring(message))
          end
          if anyDesired() then installGuard()
          elseif not anyRuntimeActive() then releaseGuard() end
          runtimeState.markMutation()
        else
          runtimeState.markMutation()
          M[feature] = value
        end
        return state(params.includeCatalogs)
      end
      if type(value) ~= "boolean" then error("Feature value must be boolean") end
      if M.desiredFeatures[feature] == nil then error("Unknown feature") end
      local previous = M.desiredFeatures[feature]
      local previousMoneyLock, previousRerollsLock = M.resourceLocks.Money, M.rerollsLock
      M.desiredFeatures[feature] = value
      if feature == "infiniteMoney" and value then M.resourceLocks.Money = nil end
      if feature == "infiniteRerolls" and value then M.rerollsLock = nil end
      M.featureErrors[feature] = nil
      if feature == "moneyMultiplierEnabled" or feature == "resourceMultiplierEnabled" then M.featureErrors.economy = nil end
      if not value then
        local entry = featureRegistry[feature]
        if entry ~= nil then entry.release()
        elseif feature == "infiniteMoney" then M.infiniteMoney = false
        elseif feature == "infiniteRerolls" then M.infiniteRerolls = false
        elseif feature == "moneyMultiplierEnabled" then M.moneyMultiplierEnabled = false
        elseif feature == "resourceMultiplierEnabled" then M.resourceMultiplierEnabled = false end
      end
      local ok, message = pcall(function() reconcileDesired(true, feature) end)
      if not ok then
        if M.terminalActionUnknown then error(message) end
        M.desiredFeatures[feature] = previous
        if feature == "infiniteMoney" then M.resourceLocks.Money = previousMoneyLock end
        if feature == "infiniteRerolls" then M.rerollsLock = previousRerollsLock end
        M.featureErrors[feature] = nil
        if feature == "moneyMultiplierEnabled" or feature == "resourceMultiplierEnabled" then M.featureErrors.economy = nil end
        reconcileDesired(false, feature)
        error("Feature unavailable: " .. tostring(message))
      end
      if anyDesired() then installGuard()
      elseif not anyRuntimeActive() then releaseGuard() end
      runtimeState.markMutation()
      return state(params.includeCatalogs)
    end
    if command == "lock_resource" then
      if not resourceReady() then error("Resource inventory owner is unavailable") end
      validateResource(params.resource)
      if type(params.locked) ~= "boolean" then error("locked must be boolean") end
      if params.resource == "Money" and params.locked and M.desiredFeatures.infiniteMoney then
        error("Disable Infinite Gold before selecting a fixed-value gold lock")
      end
      -- An inventory owner can accept an exact lock without AddResource or
      -- SpendResource. The frame guard enforces it now; the existing economy
      -- reconciler mounts the native spend/gain hooks when their owner appears.
      local previous = M.resourceLocks[params.resource]
      M.resourceLocks[params.resource] = params.locked
        and number(GameState.Resources[params.resource]) or nil
      local ok, message = pcall(reconcileDesired, true, "economy")
      if not ok then
        if M.terminalActionUnknown then error(message) end
        M.resourceLocks[params.resource] = previous
        M.featureErrors.economy = nil
        reconcileDesired(false, "economy")
        error(message)
      end
      runtimeState.markMutation()
      return state(params.includeCatalogs)
    end
    if command == "lock_rerolls" then
      if not M.runtimeOwners.rerollsAvailable() then error("Reroll owner is unavailable") end
      if type(params.locked) ~= "boolean" then error("locked must be boolean") end
      if params.locked and M.desiredFeatures.infiniteRerolls then
        error("Disable Infinite Rerolls before selecting a fixed-value reroll lock")
      end
      if params.locked then
        if not finite(CurrentRun.NumRerolls) then error("Unsupported rerolls: counter unavailable") end
        requireFunctions("reroll lock", { "UpdateRerollUI" })
        runtimeState.markMutation()
        M.rerollsLock = CurrentRun.NumRerolls
        M.rerollCurrency.install()
        installGuard()
      else runtimeState.markMutation(); M.rerollsLock = nil; reconcileDesired(false, "rerolls") end
      if not anyDesired() and not anyRuntimeActive() then releaseGuard() end
      return state(params.includeCatalogs)
    end
    if command == "set_resource" then
      if not resourceReady() then error("Resource inventory owner is unavailable") end
      validateResource(params.resource)
      integer(params.amount, 0)
      return actionLedger.run(command, params, function() editResource(params.resource, params.amount) end)
    end
    if command == "set_rerolls" then
      if not M.runtimeOwners.rerollsAvailable() then error("Reroll owner is unavailable") end
      integer(params.amount, 0)
      requireFunctions("reroll editing", { "UpdateRerollUI", "ShowRerollUI" })
      if not finite(CurrentRun.NumRerolls) then error("Unsupported rerolls: counter unavailable") end
      return actionLedger.run(command, params, function()
        if M.rerollsLock ~= nil then M.rerollsLock = params.amount end
        CurrentRun.NumRerolls = params.amount
        ShowRerollUI()
        UpdateRerollUI(params.amount)
      end)
    end
    if command == "set_trait_level" or command == "set_trait_rarity"
        or command == "set_trait_remaining_uses" or command == "expire_trait"
        or command == "remove_trait" or command == "advance_trait_lifecycle" then
      return traitManagement.mutate(command, params)
    end
    if command == "open_sell_traits" then
      if M.runtimeOwners.traitInventory() == nil then error("Boon selling requires a live trait owner") end
      requireFunctions("native boon sell screen", {
        "OpenSellTraitMenu", "AreScreensActive", "HandleScreenInput", "thread", "DeepCopyTable",
        "AltAspectRatioFramesHide", "OnScreenCloseStarted", "SetAnimation", "UseableOff",
        "CloseScreen", "GetAllIds", "OnScreenCloseFinished", "ShowCombatUI", "SetPlayerVulnerable",
      })
      if type(ScreenData) ~= "table" or type(ScreenData.SellTraits) ~= "table" then
        error("Native boon sell screen data is unavailable")
      end
      return actionLedger.run(command, params, function(record)
        local function runSell()
          runtimeState.modalReceipts.run(record, function(operation, open)
            local originalScreen = ScreenData.SellTraits
            local trainerScreen = nil
            local ok, message = pcall(function()
              trainerScreen = DeepCopyTable(ScreenData.SellTraits)
              local closeButton = trainerScreen.ComponentData
                and trainerScreen.ComponentData.ActionBar
                and trainerScreen.ComponentData.ActionBar.Children
                and trainerScreen.ComponentData.ActionBar.Children.CloseButton
              if type(closeButton) ~= "table" or type(closeButton.Data) ~= "table" then
                error("Native boon sell screen missing close button data")
              end
              closeButton.Data.OnPressedFunctionName = "MacGamingTrainerCloseSellTraitScreen"
              -- Native Sell copies this definition; the transient marker
              -- follows that copy, not ordinary shop screens.
              trainerScreen.MacGamingTrainerOpenRequestId = record.requestId
              ScreenData.SellTraits = trainerScreen
              operation.enter()
              local opened, openMessage = open(function(screen)
                return type(ActiveScreens) == "table" and ActiveScreens.SellTraits == screen
                  and screen.MacGamingTrainerOpenRequestId == record.requestId
              end, OpenSellTraitMenu, {})
              if not opened then error(openMessage) end
            end)
            if trainerScreen ~= nil and ScreenData.SellTraits == trainerScreen then ScreenData.SellTraits = originalScreen end
            if not ok then error(message) end
          end)
        end
        thread(runSell)
        return nil, "accepted"
      end, function()
        if AreScreensActive() then error("Cannot open boon sell screen while another screen is active") end
      end)
    end
    if command == "open_special_choice" then
      if M.runtimeOwners.runHero() == nil then error("Special blessing choice requires a live Hero/run owner") end
      if type(ScreenState) == "table" and ScreenState.InTransition then error("Cannot open special blessing choice during a transition") end
      requireFunctions("native special blessing choice", {
        "AreScreensActive", "HandleScreenInput", "OpenUpgradeChoiceMenu", "ShallowCopyTable", "DeepCopyTable",
        "IsGameStateEligible", "RemoveRandomValue", "RandomSynchronize", "thread",
      })
      local definition = catalogs.nativeSpecialChoiceDefinitions[params.source]
      if type(definition) ~= "table" then error("Special blessing source has no audited native choice flow") end
      if type(EnemyData) ~= "table" or type(PresetEventArgs) ~= "table" or type(TraitData) ~= "table" then
        error("Special blessing source data is unavailable")
      end
      local npcData = EnemyData[definition.npc]
      if type(npcData) ~= "table" then error("Special blessing source data is unavailable") end
      local choiceData = definition.choices ~= nil and PresetEventArgs[definition.choices] or nil
      if definition.mode ~= "loot"
          and (type(choiceData) ~= "table" or type(choiceData.UpgradeOptions) ~= "table") then
        error("Special blessing choice data is unavailable")
      end
      if definition.mode == "loot" then
        requireFunctions("native special blessing loot choice", { "SetTraitsOnLoot" })
      else
        requireFunctions("native special blessing fixed choice", { "PassRarityCheck", "HeroHasTrait" })
      end
      if definition.post == "costume" then
        requireFunctions("Arachne costume application", { "SetupCostume" })
      end
      if definition.circe then
        requireFunctions("Circe familiar choice", { "GetProcessedTraitData", "SetTraitTextData" })
      end

      local source, drawFixedPlan
      local function prepareChoice()
        if AreScreensActive() then error("Cannot open special blessing choice while another screen is active") end
        source = DeepCopyTable(npcData)
        source.ObjectId = -1
        source.CanDuplicate = false
        source.DestroyOnPickup = false
        source.LastRewardEligible = false
        source.BanUnpickedBoonsEligible = false
        source.UpgradeScreenOpenFunctionName = nil
        source.UpgradeMenuOpenVoiceLines = nil
        source.UseNarrativeContextArt = false
        source.LightingColor = source.LightingColor or source.LootColor or { 255, 255, 255, 255 }
        source.LootColor = source.LootColor or source.LightingColor
        source.BoonGetColor = source.BoonGetColor or source.LootColor
        if definition.mode ~= "loot" then
          source.BlockReroll = true
          drawFixedPlan = runtimeState.forceRerolls.prepareFixedPlan(source, definition)
        end
      end

      return actionLedger.run(command, params, function(record)
        local syntheticName = "MacGamingTrainerSpecial_" .. params.source
        local args = {}
        if M.specialChoiceRun ~= CurrentRun then
          M.specialChoiceRun = CurrentRun
          M.specialChoiceOpens = {}
        end
        M.specialChoiceOpens[params.source] = (M.specialChoiceOpens[params.source] or 0) + 1
        RandomSynchronize(8 + M.specialChoiceOpens[params.source])
        if definition.mode == "loot" then
          source.UpgradeOptions = nil
          SetTraitsOnLoot(source)
          if type(source.UpgradeOptions) ~= "table" or #source.UpgradeOptions == 0 then
            error("No eligible special blessings are available")
          end
        else
          args = ShallowCopyTable(choiceData)
          args.PortraitShift = nil

          local preview
          source.UpgradeOptions, preview = drawFixedPlan()
          if preview ~= nil then
            SessionMapState.OldFamiliarTrait, SessionMapState.NewFamiliarTrait, SessionMapState.StatLine = preview.old, preview.new, preview.statLine
          end
        end

        source.Name = syntheticName
        if type(GameState.LootPickups) ~= "table" then
          error("Special blessing choice requires loot pickup state")
        end
        local lootPickups = GameState.LootPickups
        local previousPickup = lootPickups[source.Name]
        local hadLootChoiceHistory = type(CurrentRun.LootChoiceHistory) == "table"
        local history = hadLootChoiceHistory and CurrentRun.LootChoiceHistory or nil
        local historyCount = history and #history or 0
        local ownerRun = CurrentRun

        local function runChoice()
          runtimeState.modalReceipts.run(record, function(operation, open)
            operation.enter()
            local previousLastReward = ownerRun.LastReward
            local injectedLastReward = definition.echoLastReward and previousLastReward == nil
            if injectedLastReward then
              ownerRun.LastReward = { Type = "Consumable", Name = "MaxHealthDrop", DisplayName = "MaxHealthDrop" }
            end
            local ok, message = open(function(screen)
              return type(ScreenAnchors) == "table" and ScreenAnchors.ChoiceScreen == screen
                and type(ActiveScreens) == "table" and ActiveScreens.UpgradeChoice == screen
                and screen.Name == "UpgradeChoice" and screen.Source == source
            end, OpenUpgradeChoiceMenu, source, args)
            if ok and definition.post == "costume" then ok, message = pcall(SetupCostume) end
            local cleanupOk, cleanupMessage = pcall(function()
              if injectedLastReward then ownerRun.LastReward = previousLastReward end
              lootPickups[source.Name] = previousPickup
              if hadLootChoiceHistory then
                while #history > historyCount do table.remove(history) end
              elseif ownerRun == CurrentRun and type(CurrentRun.LootChoiceHistory) == "table" then
                CurrentRun.LootChoiceHistory = nil
              end
            end)
            if not cleanupOk then ok, message = false, cleanupMessage end
            if not ok then error(message) end
          end)
        end
        thread(runChoice)
        return nil, "accepted"
      end, prepareChoice)
    end
    error("Unknown command")
  end

  runtimeConfig.preferenceReplayCommands = {
    stage_desired_locks = true,
    set_feature = true,
    set_boon_rarity = true,
    set_gathering_probabilities = true,
    set_chaos_gate_probability = true,
    set_stat = true,
    set_vital = true,
    lock_vital = true,
    lock_biome_time = true,
    set_resource = true,
    lock_resource = true,
    set_rerolls = true,
    lock_rerolls = true,
    set_element = true,
    lock_element = true,
  }
  function runtimeState.dispatchBatch(calls, includeCatalogs)
    if type(calls) ~= "table" then error("Preference replay batch must be a table") end
    if runtimeState.preferenceReplayDepth ~= 0 then error("Nested preference replay is unsupported") end
    if M.terminalActionUnknown then
      error("MGT_OUTCOME_UNKNOWN: Previous action outcome is unknown; do not retry")
    end
    runtimeState.preferenceReplayDepth = 1
    local ok, message = pcall(function()
      for index = 1, #calls do
        local call = calls[index]
        if type(call) ~= "table" or not runtimeConfig.preferenceReplayCommands[call.command] then
          error("Unsupported preference replay command at index " .. tostring(index))
        end
        local params = call.params or {}
        if type(params) ~= "table" then error("Preference replay params must be a table") end
        M.dispatch(call.command, params)
      end
    end)
    runtimeState.preferenceReplayDepth = 0
    if not ok then error(message) end
    synchronize()
    return state(includeCatalogs == true)
  end
  runtimeConfig.directMutationOwners = {
    status = { "session", "gameState", "resources", "run", "hero" },
    set_vital = { "session", "run", "hero" },
    lock_vital = { "session", "run", "hero" },
    set_counter = { "session", "run", "hero" },
    lock_biome_time = { "session", "run" },
    set_element = { "session", "run", "hero" },
    lock_element = { "session", "run", "hero" },
    lock_resource = { "session", "gameState", "resources" },
    lock_rerolls = { "session", "run" },
    set_stat = { "session", "gameState", "run", "hero" },
    set_feature = { "session", "gameState", "run", "hero" },
    set_boon_rarity = { "session" },
    set_chaos_gate_probability = { "session" },
    set_gathering_probabilities = { "session" },
    stage_desired_locks = { "session", "gameState", "run", "hero" },
    cleanup = { "session", "gameState", "run", "hero" },
    disable_all = { "session", "gameState", "run", "hero" },
  }
  function M.dispatch(command, params)
    if not M.terminalActionUnknown then M.metricOwnerScope.requireCurrent(command, params) end
    -- A completed lifecycle reconciliation owns its result independently of a
    -- command's later preflight refusal. Failures within reconciliation still
    -- retain their own first-effect evidence.
    local before = runtimeState.mutationRevision()
    -- Explicit teardown must never remount desired effects or attempt a
    -- broken owner's restoration before the independent release pass.
    if command ~= "cleanup" and command ~= "disable_all" and not M.terminalActionUnknown
        and runtimeState.preferenceReplayDepth == 0 then synchronize() end
    local prepared = runtimeState.mutationRevision() ~= before
    local result = runtimeState.protectMutation(function()
      return runtimeState.dispatch(command, params)
    end, runtimeConfig.directMutationOwners[command])
    if prepared and type(result) == "table" then runtimeState.mutationResults[result] = true end
    return result
  end
  function M.dispatchBatch(calls, includeCatalogs)
    local before = runtimeState.mutationRevision()
    if not M.terminalActionUnknown and runtimeState.preferenceReplayDepth == 0 then synchronize() end
    local prepared = runtimeState.mutationRevision() ~= before
    local result = runtimeState.protectMutation(function()
      return runtimeState.dispatchBatch(calls, includeCatalogs)
    end, { "session", "gameState", "resources", "run", "hero" })
    if prepared and type(result) == "table" then runtimeState.mutationResults[result] = true end
    return result
  end
end
