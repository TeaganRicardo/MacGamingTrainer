local residentRevision = "__MGT_RESIDENT_SOURCE_SHA256__"
local existing = rawget(_G, "MacGamingTrainerHades")
if existing then
  if existing.revision ~= residentRevision then error("hades.error.restartRequired") end
  return existing
end

local trainerFlag = "MacGamingTrainer.Hades"
local defaults = {
  invincibility = false, moneyNoDecrease = false, rerollsNoDecrease = false,
  fullGodGauge = false, fullHealth = false, infiniteAmmo = false, infiniteCast = false, forceRerolls = false,
  autoFishing = false, freezeTightDeadline = false,
  boonRarityEnabled = false, moneyMultiplierEnabled = false, resourceMultiplierEnabled = false,
  damageMultiplier = 1, incomingDamageMultiplier = 1, moveSpeedMultiplier = 1,
  attackSpeedMultiplier = 1, dashBonus = 0, dodgeBonus = 0, dashIntervalMultiplier = 1,
  moneyMultiplier = 2, resourceMultiplier = 2,
  criticalBonus = 0, enemyProjectileSpeedMultiplier = 1, enemyHealthMultiplier = 1,
  attackHitboxMultiplier = 1, specialHitboxMultiplier = 1, castDurationMultiplier = 1,
  chargeSpeedMultiplier = 1, castHitboxMultiplier = 1, dashSpeedMultiplier = 1,
}
-- A metric's configured coefficient is distinct from its native override
-- gate. Releasing the gate withdraws only the trainer contribution.
local metricGates = {}
for _, name in ipairs({
  "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
  "dashBonus", "dodgeBonus", "criticalBonus", "dashIntervalMultiplier",
  "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier",
  "attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
  "chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier",
}) do
  local gate = name .. "Locked"
  metricGates[name], defaults[gate] = gate, false
end
local resourceNames = {
  "MetaPoints", "Gems", "SuperGems", "LockKeys", "SuperLockKeys", "GiftPoints", "SuperGiftPoints",
}
local function knownResource(name)
  if type(name) ~= "string" then return false end
  for _, resource in ipairs(resourceNames) do
    if resource == name then return true end
  end
  return false
end
-- Shipped LootData.lua: only normal Olympian and Hermes offer pools.
-- TrialUpgrade/Chaos, Hammer, Pom and forced-Common rooms use other native rules.
local rarityLootNames = {
  ZeusUpgrade = true, PoseidonUpgrade = true, AthenaUpgrade = true, AresUpgrade = true,
  AphroditeUpgrade = true, ArtemisUpgrade = true, DionysusUpgrade = true,
  DemeterUpgrade = true, HermesUpgrade = true,
}
local runtime = {
  version = 1, revision = residentRevision,
  features = {}, hooks = {}, instanceIds = setmetatable({}, { __mode = "k" }),
  nextInstanceId = 0, propertyDepth = 0,
  movementOwners = setmetatable({}, { __mode = "k" }),
  rerollDoors = setmetatable({}, { __mode = "k" }),
  boonRarityTarget = "Heroic",
  boonForceLegendary = false, boonForceDuo = false,
  fishingChance = nil, chaosGateChance = nil,
  resourceLocks = {},
}
runtime.generationId = tostring(runtime)
for name, value in pairs(defaults) do runtime.features[name] = value end
local function metricValue(name)
  return runtime.features[metricGates[name]] and runtime.features[name] or defaults[name]
end
local arrayType = {}
local function array() return setmetatable({}, arrayType) end
local function finite(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end
local function hero()
  local value = type(CurrentRun) == "table" and CurrentRun.Hero or nil
  if type(value) == "table" and type(value.ObjectId) == "number" then return value end
end
-- The game keeps CurrentRun.Hero.IsDead true for the whole House stay:
-- HandleDeath sets it, nothing clears it, and RoomManager sets it again on
-- every DeathArea map load. DeathAreaRoomTransition publishes
-- CurrentDeathAreaRoom in the same call whose SetupHeroObject binds the
-- playable _PlayerUnit, and StartOver clears it before StartNewRun. So a
-- Hero marked dead is playable in the House, never while it dies in a run.
local function playable(unit)
  return unit ~= nil and (unit.IsDead ~= true
    or (type(CurrentDeathAreaRoom) == "table" and unit.HandlingDeath ~= true))
end
-- CurrentRun survives the end of a run, and in the House and the Courtyard its
-- CurrentRoom still names the ended run's last chamber. That room is current
-- only while no death-area room is published.
local function activeRunRoom()
  if type(CurrentDeathAreaRoom) == "table" or hero() == nil then return nil end
  local room = CurrentRun.CurrentRoom
  if type(room) == "table" then return room end
end
-- The Pact's Tight Deadline carries one balance between regions. It has a
-- reading only while the native countdown belongs to the current run room.
local function tightDeadline()
  if activeRunRoom() and CurrentRun.ActiveBiomeTimer == true and finite(CurrentRun.BiomeTime) then
    return CurrentRun.BiomeTime
  end
end
-- The lock holds a positive balance only. An expired countdown stays expired
-- until time is restored, so its native penalty never looks prevented.
local function deadlineHeld()
  return runtime.features.freezeTightDeadline and (tightDeadline() or 0) > 0
end
-- In the House and the Courtyard these toggles wait for the next run.
local runOnlyFeatures = {
  autoFishing = true, freezeTightDeadline = true,
  enemyProjectileSpeedMultiplier = true, enemyHealthMultiplier = true,
  moneyNoDecrease = true, rerollsNoDecrease = true, forceRerolls = true,
  boonRarityEnabled = true, moneyMultiplierEnabled = true,
}
local function requireHero()
  local value = hero()
  assert(value, "hades.error.heroNotReady")
  return value
end
-- Permanent resources belong to GameState, not to the Hero. A run or a
-- death-area room proves that GameState is a loaded save rather than an empty
-- profile container; neither needs a bound Hero.
local function resourceOwner()
  if type(GameState) ~= "table" or type(GameState.Resources) ~= "table" then return nil end
  if type(CurrentRun) ~= "table" and type(CurrentDeathAreaRoom) ~= "table" then return nil end
  return GameState.Resources
end
local function requireResources()
  local resources = resourceOwner()
  assert(resources, "hades.error.resourcesNotReady")
  return resources
end
local function sameOwner(run, unit)
  return CurrentRun == run and hero() == unit
end
local function enforceResource(name)
  local target = runtime.resourceLocks and runtime.resourceLocks[name]
  local resources = resourceOwner()
  if not finite(target) or not resources then return end
  resources[name] = target
  if type(UpdateResourceUI) == "function" then UpdateResourceUI(name, target) end
end
local function enforceResourceLocks()
  for name in pairs(runtime.resourceLocks or {}) do enforceResource(name) end
end
local function healthLockValid(lock)
  return type(lock) == "table" and finite(lock.current) and finite(lock.max)
    and lock.current >= 1 and lock.max >= 1 and lock.current <= lock.max
end
local function enforceHealthLock(unit)
  local lock = runtime.healthLock
  if not unit or not healthLockValid(lock) then return end
  unit.MaxHealth = lock.max
  unit.Health = math.min(lock.current, lock.max)
end
local function releaseHealthLock(unit)
  runtime.healthLock = nil
  if not unit then return end
  assert(type(ValidateMaxHealth) == "function" and type(UpdateHealthUI) == "function",
    "hades.error.outcomeUnknown")
  ValidateMaxHealth(true)
  unit.Health = math.max(1, math.min(unit.Health, unit.MaxHealth))
  UpdateHealthUI()
end
local function instanceId(trait)
  if not runtime.instanceIds[trait] then
    runtime.nextInstanceId = runtime.nextInstanceId + 1
    runtime.instanceIds[trait] = tostring(runtime.nextInstanceId)
  end
  return runtime.instanceIds[trait]
end
local function traitGroups(unit)
  local groups, names = {}, {}
  for _, trait in pairs(unit.Traits or {}) do
    local group
    for _, candidate in ipairs(groups) do
      if candidate.name == trait.Name and AreTraitsIdentical(candidate.trait, trait) then
        group = candidate
        break
      end
    end
    if not group then
      group = { name = trait.Name, trait = trait, members = {} }
      groups[#groups + 1] = group
      names[trait.Name] = (names[trait.Name] or 0) + 1
    end
    group.members[#group.members + 1] = trait
    if trait.Rarity then
      if group.rarity and group.rarity ~= trait.Rarity then group.mixedRarity = true end
      group.rarity = group.rarity or trait.Rarity
      if not group.trait.Rarity then group.trait = trait end
    end
  end
  for _, group in ipairs(groups) do
    local ids = {}
    for _, trait in ipairs(group.members) do ids[#ids + 1] = instanceId(trait) end
    table.sort(ids)
    group.instanceId = "trait:" .. group.name .. ":" .. table.concat(ids, ",")
    group.rarity = group.rarity or "Common"
    local source = type(TraitData) == "table" and TraitData[group.name]
    group.canEdit, group.canRemove = true, true
    if group.mixedRarity or (names[group.name] > 1 and source and
        (source.Slot or group.trait.AddIncomingDamageModifiers or group.trait.AddOutgoingDamageModifiers
          or group.trait.AddOutgoingLifestealModifiers or group.trait.WeaponDataOverride)) then
      group.limitation = "duplicateName"
      group.canEdit, group.canRemove = false, false
    elseif not source then
      group.limitation = "unknownTrait"
      group.canEdit, group.canRemove = false, false
    elseif source.Slot == "Keepsake" or source.Slot == "Assist" then
      group.canEdit = true
    elseif group.trait.OnExpire or group.trait.SetupFunction or group.trait.IsWeaponEnchantment then
      group.limitation = "specialLifecycle"
      group.canEdit = false
    end
    group.useField = finite(group.trait.RemainingUses) and "RemainingUses" or "Uses"
    group.remainingUses = group.trait[group.useField]
    group.canExpire = group.trait.OnExpire ~= nil or (finite(group.trait.RemainingUses) and not group.trait.AddAssist)
    group.canSetUses = finite(group.remainingUses) and #group.members == 1
    group.cooldownLimit = group.trait.RoomCooldown or group.trait.TimeCooldown
    group.canRefresh = finite(group.trait.CurrentCooldown) and finite(group.cooldownLimit) and #group.members == 1
    if group.limitation == "duplicateName" or group.limitation == "unknownTrait" then
      group.canExpire, group.canSetUses, group.canRefresh = false, false, false
    end

  end
  return groups
end
local function damageModifier(unit, field)
  local modifiers = unit[field] or {}
  for _, modifier in pairs(modifiers) do
    if modifier.Name == trainerFlag then return modifier end
  end
end
local function removeDamageModifier(unit)
  local modifiers = unit.OutgoingDamageModifiers or {}
  for index, modifier in pairs(modifiers) do
    if modifier.Name == trainerFlag then modifiers[index] = nil; return end
  end
end
local function mountIncomingDamage(unit)
  local found
  for index, modifier in pairs(unit.IncomingDamageModifiers or {}) do
    if modifier.Name == trainerFlag then
      found = modifier
      if metricValue("incomingDamageMultiplier") == 1 then
        unit.IncomingDamageModifiers[index] = nil
      else modifier.GlobalMultiplier = metricValue("incomingDamageMultiplier") end
      break
    end
  end
  if not found and metricValue("incomingDamageMultiplier") ~= 1 then
    AddIncomingDamageModifier(unit, { Name = trainerFlag,
      GlobalMultiplier = metricValue("incomingDamageMultiplier"), Multiplicative = true })
  end
end
local suspendProperties
local function nativeChange(unit, change)
  assert(type(ApplyUnitPropertyChanges) == "function", "hades.error.outcomeUnknown")
  ApplyUnitPropertyChanges(unit, { change }, false)
end
-- GunWeapon natively supports non-consuming ammo via MaxAmmo = -1 (matching
-- GunInfiniteAmmoTrait). RangedWeapon (Cast) ammo debit is engine-internal
-- and coupled to bloodstone drop/recovery (#230), so infiniteAmmo scopes to
-- GunWeapon. infiniteCast answers the Cast through its own native events.
local function mountInfiniteAmmo(unit, mounted, enabled)
  if mounted.ammoMap ~= MapState then
    mounted.ammoMap, mounted.gunMaxAmmo = MapState, nil
  end
  local hasGun = enabled and playable(unit) and type(unit.Weapons) == "table" and unit.Weapons.GunWeapon == true
  if hasGun then
    local nativeMax = GetWeaponDataValue({ Id = unit.ObjectId, WeaponName = "GunWeapon", Property = "MaxAmmo" })
    if not finite(nativeMax) then return end
    if mounted.gunMaxAmmo == nil or nativeMax ~= -1 then
      mounted.gunMaxAmmo = nativeMax
      if nativeMax ~= -1 then
        nativeChange(unit, { WeaponName = "GunWeapon", WeaponProperty = "MaxAmmo",
          ChangeValue = -1, ChangeType = "Absolute" })
      end
    end
  elseif mounted.gunMaxAmmo ~= nil then
    local restore = mounted.gunMaxAmmo
    mounted.gunMaxAmmo = nil
    if restore ~= -1 and type(unit.Weapons) == "table" and unit.Weapons.GunWeapon
        and GetWeaponDataValue({ Id = unit.ObjectId, WeaponName = "GunWeapon", Property = "MaxAmmo" }) == -1 then
      nativeChange(unit, { WeaponName = "GunWeapon", WeaponProperty = "MaxAmmo",
        ChangeValue = restore, ChangeType = "Absolute" })
    end
  end
end
-- Infinite Cast gives one Bloodstone back when the last one is fired, with the
-- call LoadAmmo itself uses to refund a Cast. Firing, lodging, drops and
-- pickups stay native. Drops beyond the hero's capacity are withheld, or free
-- Casts would leave Bloodstones that nobody can pick up (#230). A switch does
-- not recall Casts already fired, so this holds for the rest of the map.
local infiniteCast = { hooks = { "RangedLastAmmoPresentation", "UpdateAmmoUI", "CheckAmmoDrop", "ReloadRangedAmmo" } }
function infiniteCast.caster()
  local unit = hero()
  if playable(unit) and type(unit.Weapons) == "table" and unit.Weapons.RangedWeapon then return unit end
end
-- No new stone may be created without every required settlement hook.
function infiniteCast.unit()
  return runtime.features.infiniteCast and infiniteCast.owned() and infiniteCast.caster() or nil
end
-- Only a map where a Bloodstone was given can hold more than the game's own.
function infiniteCast.surplus() return infiniteCast.map ~= nil and infiniteCast.map == MapState and infiniteCast.caster() or nil end
function infiniteCast.ammo(unit)
  return GetWeaponProperty({ Id = unit.ObjectId, WeaponName = "RangedWeapon", Property = "Ammo" })
end
-- Bloodstones loaded into the Aspect of Hera's bow or Beowulf's shield come
-- back by themselves when the next Attack or Bull Rush releases them.
function infiniteCast.loaded()
  local room = CurrentRun.CurrentRoom
  return type(room) == "table" and finite(room.LoadedAmmo) and room.LoadedAmmo or 0
end
function infiniteCast.refill(unit)
  if infiniteCast.ammo(unit) ~= 0 or infiniteCast.loaded() > 0 then return false end
  local capacity = GetWeaponMaxAmmo({ Id = unit.ObjectId, WeaponName = "RangedWeapon" })
  if not finite(capacity) or capacity < 1 then return false end
  RunWeaponMethod({ Id = unit.ObjectId, Weapon = "RangedWeapon", Method = "AddAmmo", Parameters = { 1 } })
  local actual = infiniteCast.ammo(unit)
  -- Settlement must still cover a possible addition, but only a confirmed
  -- one-stone refill may suppress the native empty warning.
  if actual ~= 0 then infiniteCast.map = MapState end
  if actual ~= 1 then return false end
  thread(UpdateAmmoUI)
  return true
end
function infiniteCast.space(unit)
  local current = infiniteCast.ammo(unit)
  local capacity = GetWeaponMaxAmmo({ Id = unit.ObjectId, WeaponName = "RangedWeapon" })
  if not finite(current) or not finite(capacity) then return nil end
  local dropped = 0
  for _ in pairs(GetIdsByType({ Name = "AmmoPack" }) or {}) do dropped = dropped + 1 end
  return math.max(0, capacity - current - dropped - infiniteCast.loaded())
end
function infiniteCast.owned(hooks)
  for _, name in ipairs(hooks or infiniteCast.hooks) do
    if runtime.hooks[name] == nil or runtime.hooks[name] ~= rawget(_G, name) then return false end
  end
  return true
end
function infiniteCast.settlementOwned()
  return infiniteCast.owned({ "CheckAmmoDrop", "ReloadRangedAmmo" })
end
local function attackChanges(factor)
  assert(type(TraitData) == "table" and type(TraitData.HermesWeaponTrait) == "table",
    "hades.error.outcomeUnknown")
  local changes = {}
  for _, source in ipairs(TraitData.HermesWeaponTrait.PropertyChanges or {}) do
    if source.ChangeType == "Multiply" then
      local change = {}
      for key, value in pairs(source) do change[key] = value end
      change.ChangeValue = factor
      changes[#changes + 1] = change
    end
  end
  return changes
end
local function applyAttack(unit, factor)
  if factor == 1 then return end
  assert(type(ApplyUnitPropertyChanges) == "function", "hades.error.outcomeUnknown")
  ApplyUnitPropertyChanges(unit, attackChanges(factor), false)
end
local function immuneToForce(unit)
  return GetThingDataValue({ Id = unit.ObjectId, Property = "ImmuneToForce" }) == true
end
local function forceImmunityOwner(id)
  -- SetupHeroObject can rebind the same Thing; Combat.lua creates a fresh
  -- MapState on map load, even if the next _PlayerUnit reuses the numeric ID.
  local owner = runtime.forceImmunity
  if owner and owner.map == MapState and owner.id == id then return owner end
end
local function mountForceImmunity(unit, enabled)
  local id = unit.ObjectId
  local owner = forceImmunityOwner(id)
  if enabled or owner then
    local current = immuneToForce(unit)
    if not owner then
      owner = { map = MapState, id = id, native = current }
      runtime.forceImmunity = owner
    end
    local desired = enabled or owner.native
    if current ~= desired then
      runtime.nativeSetThingProperty({ DestinationId = id, Property = "ImmuneToForce", Value = desired })
    end
  end
  if not enabled then runtime.forceImmunity = nil end
end
local function setCombatProperties(unit, mounted, dodge, crit, dashInterval, dashSpeed)
  -- A fresh map can reuse both CurrentRun.Hero and its numeric ObjectId.
  -- Never subtract modifiers owned by the previous map from the new Thing.
  if mounted.combatMap ~= MapState then
    mounted.combatMap, mounted.dodge, mounted.crit, mounted.dashInterval = MapState, 0, 0, 1
    mounted.dashSpeed = 1
  end
  if mounted.dodge ~= dodge then
    nativeChange(unit, { LifeProperty = "DodgeChance", DataValue = false,
      ChangeValue = (dodge - mounted.dodge) / 100, ChangeType = "Add" })
    mounted.dodge = dodge
  end
  if mounted.crit ~= crit then
    nativeChange(unit, { UnitProperty = "CritAddition",
      ChangeValue = (crit - mounted.crit) / 100, ChangeType = "Add" })
    mounted.crit = crit
  end
  if mounted.dashInterval ~= dashInterval then
    nativeChange(unit, { WeaponNames = { "RushWeapon" }, WeaponProperty = "ClipRegenInterval",
      ChangeValue = dashInterval / mounted.dashInterval, ChangeType = "Multiply" })
    mounted.dashInterval = dashInterval
  end
  -- RushWeapon blinks a fixed distance in BlinkDuration, as in RapidRushTrait.
  -- A shorter blink is a faster Dash over the same distance.
  if mounted.dashSpeed ~= dashSpeed then
    nativeChange(unit, { WeaponNames = { "RushWeapon" }, WeaponProperty = "BlinkDuration",
      ChangeValue = mounted.dashSpeed / dashSpeed, ChangeType = "Multiply" })
    mounted.dashSpeed = dashSpeed
  end
end
-- Do not substitute travel Range, an effect's tick Fuse, or a visual scale
-- for the native damage radius or total lifetime. Each named target is scoped;
-- automatically traversing links would multiply some charge stages twice.
-- A weaponProperty is a duration, so a speed factor divides it.
local projectileTuning = {
  -- Only moves that fire on release are charged; a wind-up is Attack Speed.
  chargeSpeedMultiplier = {
    weaponProperty = "ChargeTime",
    routes = {
      { owner = "BowWeapon", weapon = "BowWeapon" },
      { owner = "BowWeapon", weapon = "BowWeaponDash", excludes = "BowDashFanTrait" },
      { owner = "BowWeapon", weapon = "BowSplitShot", traits = { "BowSecondaryFocusedFireTrait" } },
      { owner = "ShieldWeapon", weapon = "ShieldWeaponRush" },
      { owner = "ShieldWeapon", weapon = "ShieldThrow", traits = { "ShieldThrowElectiveCharge" } },
      { owner = "ShieldWeapon", weapon = "ShieldThrowDash", traits = { "ShieldThrowElectiveCharge" } },
      -- The hook times its two later stages.
      { owner = "SpearWeapon", weapon = "SpearWeaponSpin", excludes = "SpearAutoAttack", hook = "NotifyOnWeaponCharge" },
      { owner = "SpearWeapon", weapon = "SpearWeaponThrow",
        traits = { "SpearThrowElectiveCharge", "SpearTeleportTrait" } },
      { owner = "FistWeapon", weapon = "FistWeaponSpecial",
        traits = { "FistChargeSpecialTrait", "FistSpecialFireballTrait" } },
    },
  },
  attackHitboxMultiplier = {
    property = "DamageRadius",
    routes = {
      { owner = "ShieldWeapon", weapon = "ShieldWeapon" },
      { owner = "ShieldWeapon", weapon = "ShieldWeaponDash" },
      { owner = "SpearWeapon", weapon = "SpearWeaponSpin", excludes = "SpearAutoAttack" },
      { owner = "SpearWeapon", weapon = "SpearWeaponSpin2", excludes = "SpearAutoAttack" },
      { owner = "SpearWeapon", weapon = "SpearWeaponSpin3", excludes = "SpearAutoAttack" },
    },
  },
  specialHitboxMultiplier = {
    property = "DamageRadius",
    routes = {
      { owner = "SwordWeapon", weapon = "SwordParry" },
      { owner = "GunWeapon", weapon = "GunGrenadeToss", excludes = "GunLoadedGrenadeTrait" },
      { owner = "GunWeapon", weapon = "GunBombWeapon", traits = { "GunLoadedGrenadeTrait" } },
      { owner = "GunWeapon", weapon = "GunBombImmolation", traits = { "GunLoadedGrenadeTrait" } },
      { owner = "ShieldWeapon", weapon = "ShieldThrow", traits = { "ShieldThrowExplode" } },
      { owner = "ShieldWeapon", weapon = "ChaosShieldThrow", traits = { "ShieldThrowExplode" } },
      { owner = "ShieldWeapon", weapon = "ShieldThrowDash", traits = { "ShieldThrowExplode" } },
      { owner = "FistWeapon", weapon = "FistWeaponLandAreaAttack", traits = { "FistSpecialLandTrait" } },
    },
  },
  -- Crush Shot's cone follows its travel Range, so it is not listed.
  castHitboxMultiplier = {
    property = "DamageRadius",
    routes = {
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "AresProjectile",
        traits = { "AresRangedTrait", "ShieldLoadAmmo_AresRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "DionysusLobProjectile",
        traits = { "DionysusRangedTrait", "ShieldLoadAmmo_DionysusRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "DionysusField",
        traits = { "DionysusRangedTrait", "ShieldLoadAmmo_DionysusRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "PoseidonProjectile",
        traits = { "PoseidonRangedTrait", "ShieldLoadAmmo_PoseidonRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "AthenaDeflectingProjectile",
        traits = { "AthenaRangedTrait" }, excludes = "ReboundingAthenaCastTrait" },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "AthenaDeflectingBeowulfProjectile",
        traits = { "ShieldLoadAmmo_AthenaRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "AphroditeBeowulfProjectile",
        traits = { "ShieldLoadAmmo_AphroditeRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "ArtemisProjectile",
        traits = { "ShieldLoadAmmo_ArtemisRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "DemeterProjectile",
        traits = { "ShieldLoadAmmo_DemeterRangedTrait" } },
      { owner = "RangedWeapon", weapon = "ZeusShieldLoadAmmoStrike",
        traits = { "ShieldLoadAmmo_ZeusRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", traits = { "ShieldLoadAmmoTrait" } },
    },
  },
  castDurationMultiplier = {
    property = "TotalFuse",
    routes = {
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "AresProjectile",
        traits = { "AresRangedTrait", "ShieldLoadAmmo_AresRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "DionysusField",
        traits = { "DionysusRangedTrait", "ShieldLoadAmmo_DionysusRangedTrait" } },
      { owner = "RangedWeapon", weapon = "RangedWeapon", projectile = "DemeterProjectile",
        traits = { "DemeterRangedTrait" } },
    },
  },
}
local function supportsProjectileRoute(unit, route)
  if not playable(unit) or not unit.Weapons or not unit.Weapons[route.owner] then return false end
  if not route.excludes and not route.traits then return true end
  local traits = unit.TraitDictionary
  local function has(name)
    if traits then return traits[name] ~= nil end
    for _, trait in pairs(unit.Traits or {}) do
      if trait.Name == name then return true end
    end
    return false
  end
  if route.excludes and has(route.excludes) then return false end
  if not route.traits then return true end
  for _, name in ipairs(route.traits) do
    if has(name) then return true end
  end
  return false
end
local function mountProjectileTuning(unit, mounted, desired)
  if mounted.projectileMap ~= MapState then
    mounted.projectileMap, mounted.projectiles = MapState, {}
  end
  local needed = next(mounted.projectiles) ~= nil
  for feature in pairs(projectileTuning) do needed = needed or (desired and metricValue(feature) ~= 1) end
  if not needed then return end
  for feature, control in pairs(projectileTuning) do
    local requested = desired and metricValue(feature) or 1
    for _, route in ipairs(control.routes) do
      local mountedFactor = mounted.projectiles[route] or 1
      local factor = requested ~= 1 and supportsProjectileRoute(unit, route) and requested or 1
      if factor ~= mountedFactor then
        local change = { WeaponName = route.weapon, ExcludeLinked = true, ChangeType = "Multiply" }
        if control.weaponProperty then
          change.WeaponProperty, change.ChangeValue = control.weaponProperty, mountedFactor / factor
        else
          change.ProjectileName = route.projectile or route.weapon
          change.ProjectileProperty, change.ChangeValue = control.property, factor / mountedFactor
        end
        nativeChange(unit, change)
        mounted.projectiles[route] = factor ~= 1 and factor or nil
      end
    end
  end
end
local function mount(unit, rebuilt)
  local mounted = runtime.mounted
  if rebuilt or not mounted or mounted.unit ~= unit or mounted.objectId ~= unit.ObjectId then
    mounted = { unit = unit, objectId = unit.ObjectId, move = 1, attack = 1, dash = 0,
      combatMap = MapState, dodge = 0, crit = 0, dashInterval = 1, dashSpeed = 1, projectileMap = MapState, projectiles = {},
      ammoMap = MapState, gunMaxAmmo = nil }
    runtime.mounted = mounted
  end
  local desired = runtime.features
  if desired.invincibility then
    assert(type(unit.InvulnerableFlags) == "table" and type(CurrentRun.InvulnerableFlags) == "table"
      and type(SetPlayerInvulnerable) == "function" and type(GetThingDataValue) == "function"
      and type(runtime.nativeSetThingProperty) == "function", "hades.error.outcomeUnknown")
    if not unit.InvulnerableFlags[trainerFlag] then SetPlayerInvulnerable(trainerFlag) end
  elseif type(unit.InvulnerableFlags) == "table" and unit.InvulnerableFlags[trainerFlag] then
    assert(type(SetPlayerVulnerable) == "function", "hades.error.outcomeUnknown")
    SetPlayerVulnerable(trainerFlag)
  end
  mountForceImmunity(unit, desired.invincibility)
  mountIncomingDamage(unit)
  mountInfiniteAmmo(unit, mounted, desired.infiniteAmmo)
  -- A rebuilt hero gets its Bloodstones from the game after this.
  if not rebuilt and infiniteCast.unit() == unit then
    infiniteCast.refill(unit)
  end
  if healthLockValid(runtime.healthLock) and playable(unit) then
    enforceHealthLock(unit)
    UpdateHealthUI()
  end
  local damage = damageModifier(unit, "OutgoingDamageModifiers")
  if metricValue("damageMultiplier") == 1 then
    if damage then removeDamageModifier(unit) end
  elseif damage then
    damage.GlobalMultiplier = metricValue("damageMultiplier")
  else
    assert(type(AddOutgoingDamageModifier) == "function", "hades.error.outcomeUnknown")
    AddOutgoingDamageModifier(unit, { Name = trainerFlag, GlobalMultiplier = metricValue("damageMultiplier"), Multiplicative = true })
  end
  mounted.damageMultiplier = damageModifier(unit, "OutgoingDamageModifiers")
  mounted.incomingDamageMultiplier = damageModifier(unit, "IncomingDamageModifiers")
  local movement = runtime.movementOwners[unit]
  local scriptedMovement = movement and movement.run == CurrentRun and movement.objectId == unit.ObjectId
  scriptedMovement = scriptedMovement or (CurrentRun.BlockTimerFlags and CurrentRun.BlockTimerFlags.MoveHeroToRoomPosition)
  if not scriptedMovement and mounted.move ~= metricValue("moveSpeedMultiplier") then
    nativeChange(unit, { UnitProperty = "Speed", ChangeValue = metricValue("moveSpeedMultiplier") / mounted.move, ChangeType = "Multiply" })
    mounted.move = metricValue("moveSpeedMultiplier")
  end
  if mounted.attack ~= metricValue("attackSpeedMultiplier") then
    applyAttack(unit, mounted.attack / metricValue("attackSpeedMultiplier"))
    mounted.attack = metricValue("attackSpeedMultiplier")
  end
  if mounted.dash ~= metricValue("dashBonus") then
    assert(type(WeaponSets) == "table" and type(WeaponSets.HeroRushWeapons) == "table", "hades.error.outcomeUnknown")
    nativeChange(unit, { WeaponNames = WeaponSets.HeroRushWeapons, WeaponProperty = "ClipSize",
      ChangeValue = metricValue("dashBonus") - mounted.dash, ChangeType = "Add" })
    mounted.dash = metricValue("dashBonus")
  end
  local canDash = playable(unit) and unit.Weapons and unit.Weapons.RushWeapon
  local readyForCombat = playable(unit)
  setCombatProperties(unit, mounted, readyForCombat and metricValue("dodgeBonus") or 0,
    readyForCombat and metricValue("criticalBonus") or 0, canDash and metricValue("dashIntervalMultiplier") or 1,
    canDash and metricValue("dashSpeedMultiplier") or 1)
  mountProjectileTuning(unit, mounted, desired)
  if finite(runtime.moneyLock) and finite(CurrentRun.Money) then
    CurrentRun.Money = runtime.moneyLock
    if type(UpdateMoneyUI) == "function" then UpdateMoneyUI(runtime.moneyLock) end
  end
  if finite(runtime.rerollsLock) and finite(CurrentRun.NumRerolls) then
    CurrentRun.NumRerolls = runtime.rerollsLock
    if type(UpdateRerollUI) == "function" then UpdateRerollUI(runtime.rerollsLock) end
  end
  enforceResourceLocks()
end
suspendProperties = function(unit)
  local mounted = runtime.mounted
  if not mounted or mounted.unit ~= unit or mounted.objectId ~= unit.ObjectId then return end
  setCombatProperties(unit, mounted, 0, 0, 1, 1)
  mountProjectileTuning(unit, mounted)
  mountInfiniteAmmo(unit, mounted, false)
  if mounted.move ~= 1 then
    nativeChange(unit, { UnitProperty = "Speed", ChangeValue = 1 / mounted.move, ChangeType = "Multiply" })
    mounted.move = 1
  end
  if mounted.attack ~= 1 then
    applyAttack(unit, mounted.attack)
    mounted.attack = 1
  end
  if mounted.dash ~= 0 then
    nativeChange(unit, { WeaponNames = WeaponSets.HeroRushWeapons, WeaponProperty = "ClipSize",
      ChangeValue = -mounted.dash, ChangeType = "Add" })
    mounted.dash = 0
  end
end
-- Native enemy setup owns spawn health and boon modifiers. Layer ratios over
-- its result, tracking the map, Lua unit and native ID independently.
local enemyTuning = {}
function enemyTuning.isTracked(enemy)
  return type(enemy) == "table" and enemy.ObjectId ~= nil and type(ActiveEnemies) == "table"
    and ActiveEnemies[enemy.ObjectId] == enemy and not enemy.IsDead
end
function enemyTuning.eligible(enemy)
  return enemyTuning.isTracked(enemy) and enemy ~= hero()
    and (enemy.RequiredKill or enemy.IsBoss or enemy.UseShrineUpgrades)
    and not (enemy.IsClone or enemy.AlwaysTraitor or enemy.SkipModifiers
      or HeroData.DefaultHero.HeroAlliedUnits[enemy.Name])
end
function enemyTuning.apply(enemy, speed, health)
  if not enemyTuning.isTracked(enemy) then return end
  if not enemyTuning.records or enemyTuning.map ~= MapState then
    enemyTuning.map = MapState
    enemyTuning.records = setmetatable({}, { __mode = "k" })
  end
  local record = enemyTuning.records[enemy]
  if not record or record.id ~= enemy.ObjectId then
    record = { id = enemy.ObjectId, speed = 1, health = 1 }
  end
  if record.speed ~= speed then
    nativeChange(enemy, { UnitProperty = "ProjectileSpeedMultiplier", ChangeType = "Multiply",
      ChangeValue = speed / record.speed })
    record.speed = speed
  end
  -- An absolute native MaxHealth replacement retires the previous factor.
  if enemy.MaxHealth ~= record.max then record.health = 1 end
  if record.health ~= health and finite(enemy.MaxHealth) and enemy.MaxHealth > 0
      and finite(enemy.Health) and enemy.Health > 0 then
    local ratio = health / record.health
    enemy.Health, enemy.MaxHealth = enemy.Health * ratio, enemy.MaxHealth * ratio
    record.max, record.health = enemy.MaxHealth, health
  end
  enemyTuning.records[enemy] = (record.speed ~= 1 or record.health ~= 1) and record or nil
end
function enemyTuning.mount(enemy)
  if metricValue("enemyProjectileSpeedMultiplier") == 1 and metricValue("enemyHealthMultiplier") == 1
      and not (enemyTuning.records and enemyTuning.records[enemy]) then return end
  if enemyTuning.eligible(enemy) then
    enemyTuning.apply(enemy, metricValue("enemyProjectileSpeedMultiplier"), metricValue("enemyHealthMultiplier"))
  elseif enemyTuning.records and enemyTuning.records[enemy] then
    enemyTuning.apply(enemy, 1, 1)
  end
end
function enemyTuning.sync()
  if not activeRunRoom() or type(ActiveEnemies) ~= "table" then return end
  if metricValue("enemyProjectileSpeedMultiplier") == 1 and metricValue("enemyHealthMultiplier") == 1
      and not enemyTuning.records then return end
  for _, enemy in pairs(ActiveEnemies) do enemyTuning.mount(enemy) end
end
local function beginMovement(unit)
  local owner = runtime.movementOwners[unit]
  if not owner or owner.run ~= CurrentRun or owner.objectId ~= unit.ObjectId then
    local mounted = runtime.mounted
    if mounted and mounted.unit == unit and mounted.objectId == unit.ObjectId and mounted.move ~= 1 then
      nativeChange(unit, { UnitProperty = "Speed", ChangeValue = 1 / mounted.move, ChangeType = "Multiply" })
      mounted.move = 1
    end
    owner = { run = CurrentRun, unit = unit, objectId = unit.ObjectId, depth = 0 }
    runtime.movementOwners[unit] = owner
  end
  owner.depth = owner.depth + 1
  return owner
end
local function finishMovement(owner)
  if runtime.movementOwners[owner.unit] ~= owner then return end
  owner.depth = owner.depth - 1
  if owner.depth == 0 then
    runtime.movementOwners[owner.unit] = nil
    if sameOwner(owner.run, owner.unit) and owner.unit.ObjectId == owner.objectId then
      mount(owner.unit, false)
    end
  end
end
local nativeMovementFunctions = {}
local adoptedMovement = setmetatable({}, { __mode = "k" })
local movementAdoptionPending = false
local function movementFrame(thread, original)
  local level = 1
  while true do
    local info = debug.getinfo(thread, level, "f")
    if not info then return end
    if info.func == original then return level end
    level = level + 1
  end
end
local function adoptScheduledMovement()
  local unit = hero()
  if not movementAdoptionPending or not unit then return end
  movementAdoptionPending = false
  local seen = {}
  local function adopt(thread)
    if seen[thread] then return end
    seen[thread] = true
    for original, name in pairs(nativeMovementFunctions) do
      local level = movementFrame(thread, original)
      if level and not movementFrame(thread, runtime.hooks[name]) then
        -- Bedroom's native body always addresses CurrentRun.Hero; the other
        -- owners retain their run or object id in the suspended Lua frame.
        local matches = name == "BedroomIntermissionApproach"
        local index = 1
        while not matches do
          local key, value = debug.getlocal(thread, level, index)
          if not key then break end
          matches = ((name == "MoveHeroToRoomPosition" or name == "DropHeroToRoomPosition")
              and key == "heroId" and value == unit.ObjectId)
            or (key == "currentRun" and value == CurrentRun)
          index = index + 1
        end
        if matches then
          local owner = beginMovement(unit)
          if name == "RoomEntranceE_Intro" or name == "RoomEntranceSurface" then owner.held = true end
          adoptedMovement[thread] = { original = original, name = name, owner = owner }
          return
        end
      end
    end
  end
  -- Main.lua registers timed waits with .thread and event waits with .Thread.
  for _, queue in ipairs({ _threads or {}, _workingThreads or {} }) do
    for _, record in pairs(queue) do adopt(record.thread) end
  end
  for _, listeners in pairs(_eventListeners or {}) do
    for _, record in pairs(listeners) do adopt(record.Thread) end
  end
end
local function hook(name, wrap)
  local current = rawget(_G, name)
  if type(current) == "function" and not runtime.hooks[name] then
    local replacement = wrap(current)
    runtime.hooks[name] = replacement
    _G[name] = replacement
  end
end
local function restoreRerollDoors()
  for door, lease in pairs(runtime.rerollDoors) do
    if CurrentRun == lease.run and CurrentRun.CurrentRoom == lease.room and door.Room == lease.targetRoom and door.CanBeRerolled
        and not runtime.nativeMetaSelected("RerollMetaUpgrade") then
      door.CanBeRerolled = lease.native
      RefreshUseButton(door.ObjectId, door)
    end
    runtime.rerollDoors[door] = nil
  end
end
local fishingOwner
local function reelAtBite()
  local owner = fishingOwner
  if not owner then return end
  local unit = owner.unit
  if not sameOwner(owner.run, unit) or activeRunRoom() ~= owner.room
      or unit.IsDead or not unit.FishingStarted or unit.FishingInput then
    fishingOwner = nil
  elseif runtime.features.autoFishing and unit.FishingState == "Perfect" then
    -- Keep the native listener and catch settlement. Unlike notify(), this
    -- cannot leave a queued press for a later cast.
    fishingOwner = nil
    notifyExistingWaiters("FishingInput")
  end
end
local world
local function installHooks()
  if type(SaveIgnores) == "table" then SaveIgnores.MacGamingTrainerHades = true end
  hook("WaitForFishingInput", function(original)
    return function(...)
      local room = activeRunRoom()
      if room then fishingOwner = { run = CurrentRun, unit = hero(), room = room } end
      return original(...)
    end
  end)
  -- Main.lua calls UpdateTimers before resuming any ready threads. At that
  -- boundary the Perfect state is still readable even after a frame stall
  -- longer than its native window; a separate watcher could run too late.
  hook("UpdateTimers", function(original)
    return function(elapsed)
      original(elapsed)
      reelAtBite()
    end
  end)
  -- Both the countdown and its penalty loop use this predicate. The run clock
  -- and native additions of time on region changes do not.
  hook("IsBiomeTimerPaused", function(original)
    return function(...)
      if deadlineHeld() then return true end
      return original(...)
    end
  end)
  -- The native Cast event calls this exactly when no Bloodstone is left.
  hook("RangedLastAmmoPresentation", function(original)
    return function(...)
      local unit = infiniteCast.unit()
      if unit and infiniteCast.refill(unit) then return end
      return original(...)
    end
  end)
  -- That event then draws the count from before the refill.
  hook("UpdateAmmoUI", function(original)
    return function(args, ...)
      if type(args) == "table" and args.Ammo == 0 and infiniteCast.unit() then
        return original({ MaxAmmo = args.MaxAmmo }, ...)
      end
      return original(args, ...)
    end
  end)
  hook("CheckAmmoDrop", function(original)
    return function(run, targetId, data, numDrops, ...)
      local unit = infiniteCast.surplus()
      local count = type(data) == "table" and (numDrops or data.Count)
      if unit and finite(count) and count > 0 and finite(data.Count) and data.Count > 0 then
        local space = infiniteCast.space(unit)
        if space and space < count then
          -- The native function also settles the count when nothing spawns.
          data.Count = data.Count - (count - space)
          if space == 0 then return end
          numDrops = space
        end
      end
      return original(run, targetId, data, numDrops, ...)
    end
  end)
  -- With Stygian Soul every Cast also schedules its own Bloodstone. One that
  -- the refill already replaced must not exceed the hero's capacity, whether
  -- the switch was on when its native delay began or not.
  hook("ReloadRangedAmmo", function(original)
    return function(delay, ...)
      wait(delay, RoomThreadName)
      local unit = infiniteCast.surplus()
      if unit and IsWeaponAmmoFull({ Id = unit.ObjectId, WeaponName = "RangedWeapon" }) then
        if IsMetaUpgradeActive("ReloadAmmoMetaUpgrade") then EndAmmoReloadPresentation() end
        return
      end
      return original(0, ...)
    end
  end)
  -- DoSpearCharge times the two later Spin Attack stages in Lua, not through
  -- the weapon's ChargeTime. Scale them with the first one.
  hook("NotifyOnWeaponCharge", function(original)
    return function(args, ...)
      local unit, factor = hero(), metricValue("chargeSpeedMultiplier")
      if factor ~= 1 and unit and type(args) == "table" and args.WeaponName == "SpearWeaponSpin"
          and args.Id == unit.ObjectId and finite(args.Timeout) then
        local scaled = {}
        for key, value in pairs(args) do scaled[key] = value end
        scaled.Timeout = args.Timeout / factor
        return original(scaled, ...)
      end
      return original(args, ...)
    end
  end)
  hook("Save", function(original)
    return function(...)
      SaveIgnores.MacGamingTrainerHades = true
      local removed = {}
      local function removeField(owner, key)
        if owner and owner[key] ~= nil then
          removed[#removed + 1] = { owner = owner, key = key, value = owner[key] }
          owner[key] = nil
        end
      end
      local function strip(run)
        if type(run) ~= "table" then return end
        removeField(run.InvulnerableFlags, trainerFlag)
        local unit = run.Hero
        if type(unit) ~= "table" then return end
        removeField(unit.InvulnerableFlags, trainerFlag)
        for _, key in ipairs({ "OutgoingDamageModifiers", "IncomingDamageModifiers" }) do
          for index, modifier in pairs(unit[key] or {}) do
            if modifier.Name == trainerFlag then removeField(unit[key], index) end
          end
        end
      end
      strip(CurrentRun)
      for door, lease in pairs(runtime.rerollDoors) do
        if CurrentRun == lease.run and CurrentRun.CurrentRoom == lease.room and door.Room == lease.targetRoom then
          removeField(door, "CanBeRerolled")
          door.CanBeRerolled = lease.native
        end
      end
      for _, run in pairs(type(GameState) == "table" and GameState.RunHistory or {}) do strip(run) end
      -- Main.lua Save is synchronous; restore projections even when luabins.save raises.
      local result = table.pack(pcall(original, ...))
      for _, field in ipairs(removed) do field.owner[field.key] = field.value end
      if not result[1] then error(result[2], 0) end
      return table.unpack(result, 2, result.n)
    end
  end)
  -- Hades I has a single force-immunity bit. Remember the game's latest
  -- value (including the end of a surge) while the Trainer holds it on.
  hook("SetThingProperty", function(original)
    runtime.nativeSetThingProperty = original
    return function(args, ...)
      if args.Property == "ImmuneToForce" and runtime.features.invincibility then
        local owner = forceImmunityOwner(args.DestinationId)
        if owner then
          owner.native = args.Value
          if not args.Value then return end
        end
      end
      return original(args, ...)
    end
  end)
  hook("SetupEnemyObject", function(original)
    return function(enemy, run, ...)
      local room = activeRunRoom()
      if room and CurrentRun == run and enemyTuning.records and enemyTuning.records[enemy] then
        enemyTuning.apply(enemy, 1, 1)
      end
      local result = table.pack(original(enemy, run, ...))
      if room and CurrentRun == run and activeRunRoom() == room then enemyTuning.mount(enemy) end
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("SetupHeroObject", function(original)
    return function(...)
      local unit = hero()
      if unit then
        runtime.movementOwners[unit] = nil
        local mounted = runtime.mounted
        if mounted and mounted.unit == unit and mounted.objectId == unit.ObjectId then
          setCombatProperties(unit, mounted, 0, 0, 1, 1)
          mountProjectileTuning(unit, mounted)
          mountInfiniteAmmo(unit, mounted, false)
        end
      end
      runtime.propertyDepth = runtime.propertyDepth + 1
      local result = table.pack(original(...))
      runtime.propertyDepth = runtime.propertyDepth - 1
      unit = hero()
      if unit then mount(unit, true) end
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("RemoveTimerBlock", function(original)
    return function(run, flag, ...)
      local unit = hero()
      local result = table.pack(original(run, flag, ...))
      if flag == "MoveHeroToRoomPosition" and unit and sameOwner(run, unit) then mount(unit, false) end
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("resume", function(original)
    return function(thread, ...)
      local result = table.pack(original(thread, ...))
      local adopted = adoptedMovement[thread]
      if adopted and not movementFrame(thread, adopted.original) then
        adoptedMovement[thread] = nil
        local owner = adopted.owner
        if adopted.name == "RoomEntranceSurface" then
          if not owner.resetPending then owner.held = nil; finishMovement(owner) end
        elseif adopted.name ~= "RoomEntranceE_Intro" then
          finishMovement(owner)
        end
      end
      return table.unpack(result, 1, result.n)
    end
  end)
  for _, name in ipairs({ "DropHeroToRoomPosition", "MoveHeroToRoomPosition", "RoomEntranceHades",
      "StartDeathLoopPresentation", "BedroomIntermissionApproach" }) do
    hook(name, function(original)
      nativeMovementFunctions[original] = name
      movementAdoptionPending = true
      return function(...)
        local unit = hero()
        local first = ...
        if name == "DropHeroToRoomPosition" and unit and first ~= unit.ObjectId then unit = nil end
        if (name == "RoomEntranceHades" or name == "StartDeathLoopPresentation")
            and first ~= CurrentRun then unit = nil end
        local owner = unit and beginMovement(unit)
        local result = table.pack(original(...))
        if owner then finishMovement(owner) end
        return table.unpack(result, 1, result.n)
      end
    end)
  end
  -- Scripted walks can outlive their entry function until a native reset or
  -- SetupHeroObject. Surface's post-meeting branch has no deferred reset.
  for _, name in ipairs({ "RoomEntranceE_Intro", "RoomEntranceSurface", "ExitToHadesPresentation",
      "GardenScenePan", "SetupPlayerUnitInFlashback" }) do
    hook(name, function(original)
      if name == "RoomEntranceE_Intro" or name == "RoomEntranceSurface" then
        nativeMovementFunctions[original] = name
        movementAdoptionPending = true
      end
      return function(...)
        local unit = hero()
        local first = ...
        if (name == "RoomEntranceE_Intro" or name == "RoomEntranceSurface" or name == "ExitToHadesPresentation")
            and first ~= CurrentRun then unit = nil end
        local owner, acquired
        if unit then
          owner = runtime.movementOwners[unit]
          if not owner or owner.run ~= CurrentRun or owner.objectId ~= unit.ObjectId or not owner.held then
            owner = beginMovement(unit)
            owner.held = true
            acquired = true
          end
        end
        local result = table.pack(original(...))
        if name == "RoomEntranceSurface" and acquired and not owner.resetPending then
          owner.held = nil
          finishMovement(owner)
        end
        return table.unpack(result, 1, result.n)
      end
    end)
  end
  for _, name in ipairs({ "ResetPlayerMoveData", "RestorePlayerUnitAfterFlashback" }) do
    hook(name, function(original)
      if name == "ResetPlayerMoveData" then
        nativeMovementFunctions[original] = name
        movementAdoptionPending = true
      end
      return function(...)
        local unit = hero()
        local first = ...
        if name == "ResetPlayerMoveData" and first ~= CurrentRun then unit = nil end
        local owner = unit and runtime.movementOwners[unit]
        if owner and (owner.run ~= CurrentRun or owner.objectId ~= unit.ObjectId) then owner = nil end
        if owner and name == "ResetPlayerMoveData" then owner.resetPending = true end
        local result = table.pack(original(...))
        if owner and name == "ResetPlayerMoveData" then owner.resetPending = nil end
        if owner and owner.held then owner.held = nil; finishMovement(owner) end
        return table.unpack(result, 1, result.n)
      end
    end)
  end
  for _, name in ipairs({ "AddTraitToHero", "RemoveWeaponTrait", "RemoveTraitData", "EquipPlayerWeapon" }) do
    hook(name, function(original)
      return function(...)
        local run, unit = CurrentRun, hero()
        if name == "RemoveTraitData" and (...) ~= unit then return original(...) end
        if runtime.propertyDepth == 0 and unit then suspendProperties(unit) end
        runtime.propertyDepth = runtime.propertyDepth + 1
        local result = table.pack(original(...))
        runtime.propertyDepth = runtime.propertyDepth - 1
        if runtime.propertyDepth == 0 and unit and sameOwner(run, unit) then mount(unit, false) end
        return table.unpack(result, 1, result.n)
      end
    end)
  end
  hook("Damage", function(original)
    return function(victim, args, ...)
      local run, unit = CurrentRun, hero()
      if unit and victim == unit and playable(unit)
          and (healthLockValid(runtime.healthLock) or runtime.features.fullHealth) then
        -- Preserve native damage bookkeeping while preventing the locked/full
        -- health owner from crossing its requested floor.
        local parameters = {}
        for key, value in pairs(args) do parameters[key] = value end
        parameters.MinHealth = healthLockValid(runtime.healthLock)
          and runtime.healthLock.current
          or math.max(tonumber(args and args.MinHealth) or 0, tonumber(unit.Health) or 0)
        local result = table.pack(original(victim, parameters, ...))
        if sameOwner(run, unit) and healthLockValid(runtime.healthLock) then
          enforceHealthLock(unit)
        end
        return table.unpack(result, 1, result.n)
      end
      return original(victim, args, ...)
    end
  end)
  hook("Heal", function(original)
    return function(unit, args, ...)
      local run, owner = CurrentRun, hero()
      local result = table.pack(original(unit, args, ...))
      if owner and unit == owner and sameOwner(run, owner) and healthLockValid(runtime.healthLock) then
        enforceHealthLock(owner)
      end
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("ValidateMaxHealth", function(original)
    return function(blockHealing, ...)
      local run, unit = CurrentRun, hero()
      local locked = unit and healthLockValid(runtime.healthLock)
      local result = table.pack(original(locked and true or blockHealing, ...))
      if locked and sameOwner(run, unit) then enforceHealthLock(unit) end
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("UpdateHealthUI", function(original)
    return function(...)
      local unit = hero()
      if unit and healthLockValid(runtime.healthLock) then enforceHealthLock(unit) end
      return original(...)
    end
  end)
  hook("IsMetaUpgradeSelected", function(original)
    runtime.nativeMetaSelected = original
    return function(name, ...)
      if runtime.features.forceRerolls and activeRunRoom()
          and (name == "RerollPanelMetaUpgrade" or name == "RerollMetaUpgrade") then
        local caller = debug.getinfo(2, "f").func
        -- Query-local permission: Mirror selection, ranks and saved state are
        -- untouched, and native blocked/cost/door eligibility remains in force.
        if caller == CreateBoonLootButtons or caller == CreateStoreButtons
            or caller == CreateSellButtons or caller == runtime.nativeAssignRoom
            or caller == SpawnStoreItemInWorld then return true end
      end
      return original(name, ...)
    end
  end)
  hook("AssignRoomToExitDoor", function(original)
    runtime.nativeAssignRoom = original
    return function(door, room, ...)
      local previous = door.Room
      local lease = runtime.rerollDoors[door]
      if lease then
        if lease.run == CurrentRun and lease.room == CurrentRun.CurrentRoom and lease.targetRoom == room then
          door.CanBeRerolled = lease.native
        end
        runtime.rerollDoors[door] = nil
      end
      local native = door.CanBeRerolled
      local result = table.pack(original(door, room, ...))
      if runtime.features.forceRerolls and door.CanBeRerolled and not native
          and not runtime.nativeMetaSelected("RerollMetaUpgrade") then
        runtime.rerollDoors[door] = { run = CurrentRun, room = CurrentRun.CurrentRoom, targetRoom = room, native = native }
      end
      world.didAssignDoor(door, previous, room)
      return table.unpack(result, 1, result.n)
    end
  end)
  local function traitSpecialRarity(traitName)
    local data = type(TraitData) == "table" and TraitData[traitName] or nil
    if type(data) ~= "table" then return nil end
    if data.IsDuoBoon or data.Frame == "Duo" then return "Duo" end
    local inherited = data.InheritFrom
    if type(inherited) == "string" then inherited = { inherited } end
    if type(inherited) == "table" then
      for _, parent in pairs(inherited) do
        if parent == "SynergyTrait" then return "Duo" end
        if parent == "ShopTier3Trait" then return "Legendary" end
      end
    end
    local levels = data.RarityLevels
    if type(levels) == "table" and type(levels.Legendary) == "table"
        and levels.Common == nil and levels.Rare == nil
        and levels.Epic == nil and levels.Heroic == nil then
      return "Legendary"
    end
    return nil
  end
  local function specialOptionKind(option)
    if type(option) ~= "table" then return nil end
    local kind = traitSpecialRarity(option.ItemName)
    if kind ~= nil then return kind end
    if option.Rarity == "Legendary" then return "Legendary" end
    return nil
  end
  local function hasSpecialBoonOption(loot, wanted)
    if type(loot) ~= "table" or type(loot.UpgradeOptions) ~= "table" then return false end
    for _, option in ipairs(loot.UpgradeOptions) do
      if specialOptionKind(option) == wanted then return true end
    end
    return false
  end
  local function forceSpecialBoonOption(loot, args, wanted)
    if wanted == "Legendary" and not runtime.boonForceLegendary then return false end
    if wanted == "Duo" and not runtime.boonForceDuo then return false end
    if type(loot) ~= "table" or type(loot.UpgradeOptions) ~= "table" then return false end
    if not rarityLootNames[loot.Name] or loot.ForceCommon then return false end
    if type(args) == "table" and args.ForceCommon then return false end
    if hasSpecialBoonOption(loot, wanted) then return true end
    if type(GetEligibleUpgrades) ~= "function" then return false end
    local choiceData = type(LootData) == "table" and LootData[loot.Name] or loot
    local ok, eligible = pcall(GetEligibleUpgrades, loot.UpgradeOptions, loot, choiceData)
    if not ok or type(eligible) ~= "table" then return false end
    local selected, excluded = {}, {}
    for _, option in ipairs(loot.UpgradeOptions) do
      if type(option) == "table" and type(option.ItemName) == "string" then selected[option.ItemName] = true end
    end
    if type(args) == "table" and type(args.ExclusionNames) == "table" then
      for _, excludedName in pairs(args.ExclusionNames) do
        if type(excludedName) == "string" then excluded[excludedName] = true end
      end
    end
    local candidate = nil
    for _, option in ipairs(eligible) do
      if type(option) == "table" and type(option.ItemName) == "string"
          and not selected[option.ItemName] and not excluded[option.ItemName]
          and traitSpecialRarity(option.ItemName) == wanted then
        -- In Hades I both Legendary and Duo boons share Rarity = "Legendary";
        -- Duo presentation/frame comes from TraitData[ItemName].IsDuoBoon.
        candidate = { ItemName = option.ItemName, Type = option.Type or "Trait", Rarity = "Legendary" }
        break
      end
    end
    if candidate == nil then return false end
    local replacement = nil
    for index = #loot.UpgradeOptions, 1, -1 do
      if specialOptionKind(loot.UpgradeOptions[index]) == nil then replacement = index; break end
    end
    if replacement ~= nil then
      loot.UpgradeOptions[replacement] = candidate
    elseif #loot.UpgradeOptions < 3 then
      loot.UpgradeOptions[#loot.UpgradeOptions + 1] = candidate
    else
      return false
    end
    return true
  end
  hook("SetTraitsOnLoot", function(original)
    return function(loot, args, ...)
      local active = runtime.features.boonRarityEnabled and activeRunRoom() ~= nil
        and type(loot) == "table" and rarityLootNames[loot.Name] and not loot.ForceCommon
        and not (type(args) == "table" and args.ForceCommon)
      if active then
        local odds = type(loot.RarityChances) == "table" and loot.RarityChances or nil
        local boosted = nil
        if odds and runtime.boonRarityTarget ~= "Common" then
          -- Native TraitScripts.lua selects the highest legal rarity whose chance
          -- succeeds. Raise only tiers at or below the configured minimum, leaving
          -- higher native odds (especially Legendary) untouched.
          boosted = {}
          for key, value in pairs(odds) do boosted[key] = value end
          boosted.Rare = 1
          if runtime.boonRarityTarget == "Epic" or runtime.boonRarityTarget == "Heroic" then
            boosted.Epic = 1
          end
          if runtime.boonRarityTarget == "Heroic" then boosted.Heroic = 1 end
          loot.RarityChances = boosted
        end
        -- The native selection path is synchronous; restore the exact native
        -- odds on both success and a rejected/failed native offer generation.
        local result = table.pack(pcall(original, loot, args, ...))
        if boosted then loot.RarityChances = odds end
        if not result[1] then error(result[2], 0) end
        forceSpecialBoonOption(loot, args, "Legendary")
        forceSpecialBoonOption(loot, args, "Duo")
        return table.unpack(result, 2, result.n)
      end
      return original(loot, args, ...)
    end
  end)
  hook("AddMoney", function(original)
    return function(amount, source, ...)
      if runtime.features.moneyMultiplierEnabled and activeRunRoom() and source ~= trainerFlag
          and finite(amount) and amount > 0 then
        amount = math.floor(amount * runtime.features.moneyMultiplier + 0.5)
      end
      local result = table.pack(original(amount, source, ...))
      if hero() and finite(runtime.moneyLock) and type(CurrentRun) == "table" and finite(CurrentRun.Money) then
        CurrentRun.Money = runtime.moneyLock
        if type(UpdateMoneyUI) == "function" then UpdateMoneyUI(runtime.moneyLock) end
      end
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("UpdateMoneyUI", function(original)
    return function(value, ...)
      local run, unit = CurrentRun, hero()
      if unit and finite(runtime.moneyLock) and finite(run and run.Money) then
        run.Money = runtime.moneyLock
        value = runtime.moneyLock
      end
      return original(value, ...)
    end
  end)
  -- RoomManager.lua: spending history, presentation and HUD are separate from
  -- the balance debit. The protected branch records the original cost once.
  hook("SpendMoney", function(original)
    return function(amount, source, ...)
      local run, unit = CurrentRun, hero()
      if not (runtime.features.moneyNoDecrease and activeRunRoom() and playable(unit)
          and finite(amount) and amount > 0) then
        return original(amount, source, ...)
      end
      run.MoneySpent = run.MoneySpent + amount
      run.MoneyRecord[source] = (run.MoneyRecord[source] or 0) - amount
      local lifetime = GameState.LifetimeResourcesSpent
      lifetime.Money = (lifetime.Money or 0) + amount
      CreateAnimation({ DestinationId = unit.ObjectId, Name = "SpendMoneyFx" })
      thread(UpdateMoneyUI, run.Money)
    end
  end)
  hook("AddResource", function(original)
    return function(name, amount, source, ...)
      if resourceOwner() and runtime.features.resourceMultiplierEnabled and knownResource(name)
          and source ~= trainerFlag and finite(amount) and amount > 0 then
        amount = math.floor(amount * runtime.features.resourceMultiplier + 0.5)
      end
      local result = table.pack(original(name, amount, source, ...))
      enforceResource(name)
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("SpendResource", function(original)
    return function(name, amount, source, ...)
      if resourceOwner() and finite(runtime.resourceLocks[name]) and finite(amount) and amount > 0 then
        local result = table.pack(original(name, 0, source, ...))
        enforceResource(name)
        return table.unpack(result, 1, result.n)
      end
      local result = table.pack(original(name, amount, source, ...))
      enforceResource(name)
      return table.unpack(result, 1, result.n)
    end
  end)
  hook("UpdateResourceUI", function(original)
    return function(name, value, ...)
      local resources = resourceOwner()
      local target = runtime.resourceLocks[name]
      if finite(target) and resources then
        resources[name] = target
        value = target
      end
      return original(name, value, ...)
    end
  end)
  local function panelRerollsAllowed()
    return runtime.features.forceRerolls or runtime.nativeMetaSelected("RerollPanelMetaUpgrade")
  end
  local function ownedReroll(run, unit)
    return runtime.features.rerollsNoDecrease and playable(unit) and sameOwner(run, unit)
      and activeRunRoom() ~= nil
  end
  -- UpgradeChoice.lua and Interactables.lua each debit at admission. Keep the
  -- protected route's actual balance unchanged, but synchronize native RNG at
  -- the logical post-cost value; retain each route's presentation and costs.
  hook("AttemptBoonLootReroll", function(original)
    return function(...)
      if not panelRerollsAllowed() then return end
      local run, unit = CurrentRun, hero()
      if not ownedReroll(run, unit) then return original(...) end
      if run.NumRerolls <= 0 then return end
      local afterCost = run.NumRerolls - 1
      UpdateRerollUI(run.NumRerolls)
      RandomSynchronize(afterCost)
      InvalidateCheckpoint()
      RerollBoonLoot()
    end
  end)
  hook("AttemptPanelReroll", function(original)
    return function(screen, button, ...)
      if not panelRerollsAllowed() then return end
      local run, unit = CurrentRun, hero()
      if not ownedReroll(run, unit) then return original(screen, button, ...) end
      local cost, room, map = button.Cost, run.CurrentRoom, MapState
      if cost < 0 or run.NumRerolls < cost then
        CannotRerollPanelPresentation(button)
        return
      end
      local block = { Name = "AttemptPanelReroll" }
      AddInputBlock(block)
      HideTopMenuScreenTooltips({ Id = button.Id })
      local afterCost = run.NumRerolls - cost
      room.SpentRerolls = room.SpentRerolls or {}
      IncrementTableValue(room.SpentRerolls, button.RerollId, RerollCosts.ReuseIncrement)
      UpdateRerollUI(run.NumRerolls)
      RandomSynchronize(afterCost)
      InvalidateCheckpoint()
      local callback = button.RerollFunctionName and _G[button.RerollFunctionName]
      if callback then
        RerollPanelPresentation(screen, button)
        if sameOwner(run, unit) and activeRunRoom() == room and MapState == map then callback() end
      end
      RemoveInputBlock(block)
    end
  end)
  hook("AttemptReroll", function(original)
    return function(run, target, ...)
      local unit = hero()
      if not ownedReroll(run, unit) then return original(run, target, ...) end
      if run.NumRerolls <= 0 or not target or not target.CanBeRerolled then return end
      local callback = _G[target.RerollFunctionName]
      if not callback then return end
      local room, map = run.CurrentRoom, MapState
      local afterCost = run.NumRerolls - 1
      UpdateRerollUI(run.NumRerolls)
      RandomSynchronize(afterCost)
      local block = { Name = "AttemptReroll" }
      AddInputBlock(block)
      PreRerollPresentation(run, target)
      if sameOwner(run, unit) and activeRunRoom() == room and MapState == map then
        callback(run, target)
        PostRerollPresentation(run, target)
        InvalidateCheckpoint()
      end
      RemoveInputBlock(block)
    end
  end)
  hook("UpdateRerollUI", function(original)
    return function(value, ...)
      local unit = hero()
      if unit and finite(runtime.rerollsLock) and type(CurrentRun) == "table" then
        CurrentRun.NumRerolls = runtime.rerollsLock
        value = runtime.rerollsLock
      end
      return original(value, ...)
    end
  end)
  -- ShoutScripts.lua: a Call and encounter drain may span many RoomThread
  -- waits. Own only those native debit steps (including when the toggle changes
  -- midway); leave no proxy or cleanup obligation on a canceled coroutine.
  hook("DecrementSuperMeter", function(original)
    return function(run, decrement, duration, full, ...)
      local unit = hero()
      if not (playable(unit) and sameOwner(run, unit)) then
        return original(run, decrement, duration, full, ...)
      end
      local room, map, objectId = run.CurrentRoom, MapState, unit.ObjectId
      local function current()
        return sameOwner(run, unit) and run.CurrentRoom == room and MapState == map and unit.ObjectId == objectId
      end
      unit.CurrentSuperMeterDecrement, unit.SuperMeterDecrement = 0, decrement
      local interval = duration / decrement
      local soundInterval = SuperUI.ExpiringSoundInterval
      local soundCount = full and SuperUI.ExpiringSoundCount or SuperUI.ExpiringShortCount
      local warningStart = duration - soundInterval * (soundCount + 1)
      local elapsed = 0
      SuperMeterFull = nil
      while current() and unit.CurrentSuperMeterDecrement < unit.SuperMeterDecrement do
        unit.CurrentSuperMeterDecrement = unit.CurrentSuperMeterDecrement + 1
        if not runtime.features.fullGodGauge then unit.SuperMeter = math.max(0, unit.SuperMeter - 1) end
        UpdateSuperMeterUI()
        elapsed = elapsed + interval
        wait(interval, RoomThreadName)
        if not current() then return end
        local warningElapsed = elapsed - warningStart
        if warningStart > 0 and warningElapsed > 0
            and unit.CurrentSuperMeterDecrement + 1 < unit.SuperMeterDecrement
            and warningElapsed % soundInterval > (warningElapsed + interval) % soundInterval then
          SuperWarnPresentation(unit, full)
        end
      end
    end
  end)
  hook("PostEncounterDrainSuper", function(original)
    return function(...)
      if runtime.features.fullGodGauge then return end
      local run, unit = CurrentRun, hero()
      local room = activeRunRoom()
      if not (room and playable(unit)) then return original(...) end
      local map, objectId = MapState, unit.ObjectId
      local function current()
        return sameOwner(run, unit) and activeRunRoom() == room and MapState == map and unit.ObjectId == objectId
      end
      local elapsed, rates = 0, SuperUI.PostEncounterDrainRates
      thread(PostEncounterDrainSuperPresentation, IsSuperAvailable(unit))
      while current() and not runtime.features.fullGodGauge and unit.SuperMeter > 0
          and not (room.ChallengeEncounter and room.ChallengeEncounter.InProgress) do
        local interval = 1
        for i, rate in ipairs(rates) do
          if elapsed >= rate.Threshold and (not rates[i + 1] or elapsed < rates[i + 1].Threshold) then
            interval = 1 / rate.Rate
            break
          end
        end
        unit.SuperMeter = unit.SuperMeter - 1
        UpdateSuperMeterUI()
        elapsed = elapsed + interval
        wait(interval, RoomThreadName)
      end
      if current() and unit.SuperMeter < 0 then
        unit.SuperMeter = 0
        UpdateSuperMeterUI()
      end
    end
  end)
  adoptScheduledMovement()
end

local function sceneName()
  -- CurrentRun.CurrentRoom stays non-nil in the House of Hades and IsDead stays
  -- true there; inspect CurrentDeathAreaRoom before CurrentRun.CurrentRoom.
  if type(CurrentDeathAreaRoom) == "table" then
    return CurrentDeathAreaRoom.Name == "RoomPreRun" and "courtyard" or "house"
  end
  local unit = hero()
  if unit ~= nil then
    if unit.HandlingDeath == true or unit.IsDead == true then return "loading" end
    if type(CurrentRun.CurrentRoom) == "table" then return "run" end
    return "loading"
  end
  if type(CurrentRun) == "table" then return "loading" end
  return "main_menu"
end

function runtime.status()
  installHooks()
  world.install()
  local unit = hero()
  local ready = unit ~= nil
  local resources, traits, features, activeFeatures, dormantFeatures = {}, array(), {}, {}, {}
  local alive = playable(unit)
  local runRoom = activeRunRoom() ~= nil
  local resourcesReady = resourceOwner() ~= nil
  for name, value in pairs(runtime.features) do
    features[name] = value
    local requested = (metricGates[name] and metricValue(name) or value) ~= defaults[name]
    -- Desired intent waits for its native owner: no hero, one dying in a run,
    -- or, for a run-only toggle, no run room. The resource multiplier's owner
    -- is the loaded save's resources.
    local owned = alive and (runRoom or not runOnlyFeatures[name])
    if name == "resourceMultiplierEnabled" or name == "resourceMultiplier" then owned = resourcesReady end
    if name == "autoFishing" then
      owned = owned and runtime.hooks.WaitForFishingInput ~= nil and runtime.hooks.WaitForFishingInput == WaitForFishingInput
        and runtime.hooks.UpdateTimers ~= nil and runtime.hooks.UpdateTimers == UpdateTimers
    elseif name == "enemyProjectileSpeedMultiplier" or name == "enemyHealthMultiplier" then
      owned = owned and runtime.hooks.SetupEnemyObject ~= nil and runtime.hooks.SetupEnemyObject == SetupEnemyObject
    elseif name == "freezeTightDeadline" then
      owned = owned and (tightDeadline() or 0) > 0 and runtime.hooks.IsBiomeTimerPaused ~= nil
        and runtime.hooks.IsBiomeTimerPaused == IsBiomeTimerPaused
    end
    activeFeatures[name] = requested and owned
    dormantFeatures[name] = requested and not owned
  end
  local invincible = ready and type(unit.InvulnerableFlags) == "table"
    and unit.InvulnerableFlags[trainerFlag] == true and forceImmunityOwner(unit.ObjectId) ~= nil and immuneToForce(unit)
  activeFeatures.invincibility = activeFeatures.invincibility and invincible
  activeFeatures.fullHealth = activeFeatures.fullHealth and runtime.hooks.Damage ~= nil or false
  local mounted = ready and runtime.mounted
  activeFeatures.infiniteAmmo = activeFeatures.infiniteAmmo and type(unit.Weapons) == "table"
    and unit.Weapons.GunWeapon == true and mounted and mounted.unit == unit
    and mounted.objectId == unit.ObjectId and mounted.ammoMap == MapState
    and mounted.gunMaxAmmo ~= nil
    and GetWeaponDataValue({ Id = unit.ObjectId, WeaponName = "GunWeapon", Property = "MaxAmmo" }) == -1 or false
  activeFeatures.infiniteCast = activeFeatures.infiniteCast and infiniteCast.unit() ~= nil
  activeFeatures.fullGodGauge = activeFeatures.fullGodGauge and runtime.hooks.DecrementSuperMeter ~= nil and runtime.hooks.DecrementSuperMeter == DecrementSuperMeter
    and runtime.hooks.PostEncounterDrainSuper ~= nil and runtime.hooks.PostEncounterDrainSuper == PostEncounterDrainSuper and type(IsSuperValid) == "function" and IsSuperValid() or false
  activeFeatures.moneyMultiplierEnabled = activeFeatures.moneyMultiplierEnabled and runtime.hooks.AddMoney ~= nil or false
  activeFeatures.resourceMultiplierEnabled = activeFeatures.resourceMultiplierEnabled and runtime.hooks.AddResource ~= nil or false
  -- A neutral target can still have an enabled native override gate. The
  -- configured number or saved intent alone is not evidence of its effect.
  local sameMounted = alive and mounted and mounted.unit == unit and mounted.objectId == unit.ObjectId
    and runtime.hooks.SetupHeroObject ~= nil and runtime.hooks.SetupHeroObject == SetupHeroObject
  local metricApplied = {}
  local function metricStatus(name, applied)
    local gate = metricGates[name]
    local enabled = runtime.features[gate] == true
    local confirmed = enabled and applied == true
    local nonNeutral = enabled and runtime.features[name] ~= defaults[name]
    -- This is the observed trainer contribution through the current native
    -- route, not a final aggregate property or an unobserved saved setting.
    if applied == true then metricApplied[name] = metricValue(name) end
    activeFeatures[gate], dormantFeatures[gate] = confirmed, enabled and not confirmed
    activeFeatures[name], dormantFeatures[name] = nonNeutral and confirmed, nonNeutral and not confirmed
  end
  for feature, field in pairs({ damageMultiplier = "OutgoingDamageModifiers", incomingDamageMultiplier = "IncomingDamageModifiers" }) do
    local modifier = ready and damageModifier(unit, field)
    local wanted = metricValue(feature)
    local applied = sameMounted and (wanted == 1 and modifier == nil
      or wanted ~= 1 and modifier ~= nil and mounted[feature] == modifier
        and modifier.GlobalMultiplier == wanted and modifier.Multiplicative == true)
    metricStatus(feature, applied)
  end
  local movement = ready and runtime.movementOwners[unit]
  local scriptedMovement = movement or (ready and CurrentRun.BlockTimerFlags and CurrentRun.BlockTimerFlags.MoveHeroToRoomPosition)
  for feature, property in pairs({ moveSpeedMultiplier = "move", attackSpeedMultiplier = "attack", dashBonus = "dash",
    dodgeBonus = "dodge", criticalBonus = "crit", dashIntervalMultiplier = "dashInterval",
    dashSpeedMultiplier = "dashSpeed" }) do
    local applied = sameMounted and mounted.combatMap == MapState
      and mounted[property] == metricValue(feature)
    if feature == "moveSpeedMultiplier" and scriptedMovement then applied = false end
    if (property == "dashInterval" or property == "dashSpeed")
        and not (alive and unit.Weapons and unit.Weapons.RushWeapon) then applied = false end
    metricStatus(feature, applied)
  end
  for feature, control in pairs(projectileTuning) do
    local applied = false
    if sameMounted and mounted.projectileMap == MapState then
      for _, route in ipairs(control.routes) do
        if (mounted.projectiles[route] or 1) == metricValue(feature) and supportsProjectileRoute(unit, route) then
          applied = true
          -- Without its hook the move keeps part of its native timing.
          if route.hook and metricValue(feature) ~= 1
              and (runtime.hooks[route.hook] == nil or runtime.hooks[route.hook] ~= rawget(_G, route.hook)) then
            applied = false
            break
          end
        end
      end
    end
    metricStatus(feature, applied)
  end
  local enemyGateReady = alive and runRoom and runtime.hooks.SetupEnemyObject ~= nil
    and runtime.hooks.SetupEnemyObject == SetupEnemyObject
  metricStatus("enemyProjectileSpeedMultiplier", enemyGateReady)
  metricStatus("enemyHealthMultiplier", enemyGateReady)
  if alive then
    -- These intents also wait for their native environment: an available Aid,
    -- an equipped GunWeapon for native MaxAmmo = -1, and a Cast.
    dormantFeatures.fullGodGauge = runtime.features.fullGodGauge and not activeFeatures.fullGodGauge or false
    dormantFeatures.infiniteAmmo = runtime.features.infiniteAmmo and not activeFeatures.infiniteAmmo or false
    dormantFeatures.infiniteCast = runtime.features.infiniteCast and not activeFeatures.infiniteCast or false
  end
  for _, name in ipairs(resourceNames) do
    resources[name] = type(GameState) == "table" and type(GameState.Resources) == "table" and tonumber(GameState.Resources[name]) or 0
  end
  local resourceLocks = {}
  for name, target in pairs(runtime.resourceLocks or {}) do
    resourceLocks[name] = target
  end
  if ready then
    for _, group in ipairs(traitGroups(unit)) do
      -- The displayed rarity belongs to one representative, not necessarily
      -- the last grant. Level-only members have no explicit rarity.
      local memberRarities, rarityOwner
      if #group.members > 1 then
        -- traitGroups selects the first explicit rank before sorting the ID tokens.
        if group.trait.Rarity then rarityOwner = instanceId(group.trait) end
        memberRarities = {}
        for _, member in ipairs(group.members) do memberRarities[instanceId(member)] = member.Rarity or "" end
      end
      traits[#traits + 1] = {
        instanceId = group.instanceId, name = group.name, rarity = group.rarity,
        level = #group.members, canEdit = group.canEdit, canRemove = group.canRemove,
        remainingUses = group.remainingUses, canSetUses = group.canSetUses,
        canExpire = group.canExpire, canRefresh = group.canRefresh,
        cooldown = group.trait.CurrentCooldown, cooldownLimit = group.cooldownLimit,
        blessing = group.trait.LastBlessingName,
        curse = group.trait.LastCurseName, limitation = group.limitation or "",
        memberRarities = memberRarities, rarityOwner = rarityOwner,
      }
    end
  end
  local scene = sceneName()
  -- Select the owner before the name. An unnamed hub still supersedes the
  -- ended run's chamber while its new map is being populated.
  local room = type(CurrentDeathAreaRoom) == "table" and CurrentDeathAreaRoom
    or (type(CurrentRun) == "table" and CurrentRun.CurrentRoom or nil)
  local roomName = type(room) == "table" and room.Name or nil
  local status = (ready and (scene == "house" or scene == "courtyard" or scene == "run")) and "ready" or "waiting"
  local heroId = ready and (runtime.generationId .. ":" .. instanceId(CurrentRun) .. ":" .. instanceId(unit) .. ":" .. tostring(unit.ObjectId)) or ""
  -- A raw numeric edit belongs to this resident, loaded save, run, Hero,
  -- room and physical map. The same Hero/ObjectId can survive a map load.
  local resourceOwnerToken, metricContext
  if resourcesReady then
    resourceOwnerToken = runtime.generationId .. ":save:" .. instanceId(GameState) .. ":" .. instanceId(resourceOwner())
    metricContext = resourceOwnerToken .. (type(CurrentRun) == "table" and (":run:" .. instanceId(CurrentRun)) or "")
  end
  local metricOwner
  if status == "ready" and alive and metricContext and type(room) == "table" and type(MapState) == "table" then
    metricOwner = metricContext .. ":" .. heroId .. ":" .. scene .. ":" .. instanceId(room) .. ":" .. instanceId(MapState)
  end
  local function heroNumber(value)
    if not ready then return 0 end -- detached placeholder, never a bound reading
    return tonumber(value)
  end
  return {
    status = status, scene = scene, roomName = roomName,
    heroReady = ready, resourcesReady = resourcesReady, heroId = heroId,
    metricGeneration = runtime.generationId, metricContext = metricContext, metricOwner = metricOwner,
    resourceOwnerToken = resourceOwnerToken,
    metricGaugeReady = ready and not unit.SuperActive and finite(unit.SuperMeterLimit) and unit.SuperMeterLimit >= 0 or false,
    invincible = invincible,
    health = heroNumber(ready and unit.Health), maxHealth = heroNumber(ready and unit.MaxHealth),
    money = heroNumber(ready and CurrentRun.Money), rerolls = heroNumber(ready and CurrentRun.NumRerolls),
    biomeTime = alive and tightDeadline() or nil,
    godGauge = heroNumber(ready and unit.SuperMeter), maxGodGauge = heroNumber(ready and unit.SuperMeterLimit),
    healthLocked = healthLockValid(runtime.healthLock), healthLock = runtime.healthLock,
    moneyLocked = runtime.moneyLock ~= nil, moneyLock = runtime.moneyLock,
    rerollsLocked = runtime.rerollsLock ~= nil, rerollsLock = runtime.rerollsLock,
    resourceLocks = resourceLocks,
    features = features, activeFeatures = activeFeatures, dormantFeatures = dormantFeatures, metricApplied = metricApplied,
    boonRarityTarget = runtime.boonRarityTarget,
    boonForceLegendary = runtime.boonForceLegendary, boonForceDuo = runtime.boonForceDuo,
    fishingChance = runtime.fishingChance, chaosGateChance = runtime.chaosGateChance,
    canOpenSellTraits = world and world.canOpenSellTraits and world.canOpenSellTraits() or false,
    resources = resources, traits = traits, world = world.observation(),
  }
end
local function validateFeature(name, value)
  assert(defaults[name] ~= nil, "hades.error.invalidValue")
  local default = defaults[name]
  if type(default) == "boolean" then
    assert(type(value) == "boolean", "hades.error.invalidValue")
  elseif name == "dodgeBonus" or name == "criticalBonus" then
    assert(finite(value) and value >= 0 and value <= 100, "hades.error.invalidValue")
  elseif name == "dashBonus" then
    assert(finite(value) and value == math.floor(value) and value >= 0 and value <= 20, "hades.error.invalidValue")
  elseif name == "moneyMultiplier" or name == "resourceMultiplier" then
    assert(finite(value) and value >= 1 and value <= 100, "hades.error.invalidValue")
  else
    assert(finite(value) and value >= 0.1 and value <= 100, "hades.error.invalidValue")
  end
end
function runtime.configure(features)
  assert(type(features) == "table", "hades.error.invalidValue")
  for name, value in pairs(features) do validateFeature(name, value) end
  installHooks()
  for name, value in pairs(features) do runtime.features[name] = value end
  -- Partial resident fixture calls may omit a gate; full Worker configure
  -- always includes it explicitly. A legacy edit of a non-neutral target
  -- requests the native effect exactly as before.
  for name, gate in pairs(metricGates) do
    if features[name] ~= nil and features[gate] == nil and features[name] ~= defaults[name] then
      runtime.features[gate] = true
    end
  end
  runtime.boonRarityTarget = "Heroic"
  runtime.boonForceLegendary, runtime.boonForceDuo = false, false
  runtime.fishingChance, runtime.chaosGateChance = nil, nil
  if runtime.features.moneyNoDecrease then runtime.moneyLock = nil end
  if runtime.features.rerollsNoDecrease then runtime.rerollsLock = nil end
  if not runtime.features.forceRerolls then restoreRerollDoors() end
  local unit = hero()
  if unit then mount(unit, false) end
  enemyTuning.sync()
  return runtime.status()
end
function runtime.set_feature(name, value, metricEnabled)
  validateFeature(name, value)
  local gate = metricGates[name]
  if metricEnabled ~= nil then assert(gate and type(metricEnabled) == "boolean", "hades.error.invalidValue") end
  installHooks()
  runtime.features[name] = value
  if gate then
    if metricEnabled ~= nil then runtime.features[gate] = metricEnabled
    elseif value ~= defaults[name] then runtime.features[gate] = true end
  end
  if name == "moneyNoDecrease" and value then runtime.moneyLock = nil end
  if name == "rerollsNoDecrease" and value then runtime.rerollsLock = nil end
  if name == "forceRerolls" and not value then restoreRerollDoors() end
  local unit = hero()
  if unit then mount(unit, false) end
  if name == "enemyProjectileSpeedMultiplier" or name == "enemyHealthMultiplier"
      or name == metricGates.enemyProjectileSpeedMultiplier or name == metricGates.enemyHealthMultiplier then
    enemyTuning.sync()
  end
  return runtime.status()
end
function runtime.set_boon_rarity(target, forceLegendary, forceDuo)
  assert(target == "Common" or target == "Rare" or target == "Epic" or target == "Heroic",
    "hades.error.invalidValue")
  if forceLegendary ~= nil then assert(type(forceLegendary) == "boolean", "hades.error.invalidValue") end
  if forceDuo ~= nil then assert(type(forceDuo) == "boolean", "hades.error.invalidValue") end
  installHooks()
  runtime.boonRarityTarget = target
  runtime.boonForceLegendary = forceLegendary == true
  runtime.boonForceDuo = forceDuo == true
  return runtime.status()
end
local function validateSpawnChance(value)
  if value == nil then return nil end
  assert(finite(value) and value >= 0 and value <= 100, "hades.error.invalidValue")
  return value
end
function runtime.set_fishing_chance(chance)
  chance = validateSpawnChance(chance)
  installHooks()
  world.install()
  runtime.fishingChance = chance
  return runtime.status()
end
function runtime.set_chaos_gate_chance(chance)
  chance = validateSpawnChance(chance)
  installHooks()
  world.install()
  runtime.chaosGateChance = chance
  return runtime.status()
end
function runtime.configure_locks(health, money, rerolls, resourceLocks)
  if health ~= nil then
    assert(healthLockValid(health), "hades.error.invalidValue")
  end
  if money ~= nil then
    assert(finite(money) and money == math.floor(money) and money >= 0 and money <= 1000000000,
      "hades.error.invalidValue")
    assert(not runtime.features.moneyNoDecrease, "hades.error.invalidValue")
  end
  if rerolls ~= nil then
    assert(finite(rerolls) and rerolls == math.floor(rerolls) and rerolls >= 0 and rerolls <= 1000000000,
      "hades.error.invalidValue")
    assert(not runtime.features.rerollsNoDecrease, "hades.error.invalidValue")
  end
  local nextResourceLocks = {}
  if resourceLocks ~= nil then
    assert(type(resourceLocks) == "table", "hades.error.invalidValue")
    for resourceName, resourceValue in pairs(resourceLocks) do
      assert(knownResource(resourceName) and finite(resourceValue)
        and resourceValue == math.floor(resourceValue)
        and resourceValue >= 0 and resourceValue <= 1000000000, "hades.error.invalidValue")
      nextResourceLocks[resourceName] = resourceValue
    end
  end
  installHooks()
  local unit = hero()
  local releasingHealth = health == nil and healthLockValid(runtime.healthLock)
  if releasingHealth then
    releaseHealthLock(unit)
  else
    runtime.healthLock = health and { current = health.current, max = health.max } or nil
  end
  runtime.moneyLock, runtime.rerollsLock = money, rerolls
  runtime.resourceLocks = nextResourceLocks
  if unit then
    mount(unit, false)
  else
    enforceResourceLocks()
  end
  return runtime.status()
end
function runtime.lock_vital(name, locked)
  local unit = requireHero()
  assert(name == "health" and type(locked) == "boolean", "hades.error.invalidValue")
  if locked then
    assert(finite(unit.Health) and finite(unit.MaxHealth) and unit.Health >= 1
      and unit.MaxHealth >= 1 and unit.Health <= unit.MaxHealth, "hades.error.invalidValue")
    runtime.healthLock = { current = unit.Health, max = unit.MaxHealth }
    enforceHealthLock(unit)
    UpdateHealthUI()
  else
    -- Restore the game's trait/mirror-owned maximum without retroactively
    -- healing damage that was suppressed while the lock was active.
    releaseHealthLock(unit)
  end
  return runtime.status()
end
function runtime.lock_resource(name, locked)
  assert(type(locked) == "boolean", "hades.error.invalidValue")
  if name == "Money" then
    local unit = requireHero()
    if locked then
      assert(not runtime.features.moneyNoDecrease and finite(CurrentRun.Money),
        "hades.error.invalidValue")
      runtime.moneyLock = CurrentRun.Money
    else
      runtime.moneyLock = nil
    end
    installHooks()
    mount(unit, false)
  elseif knownResource(name) then
    local resources = requireResources()
    if locked then
      local current = tonumber(resources[name]) or 0
      assert(finite(current) and current >= 0 and current <= 1000000000, "hades.error.invalidValue")
      runtime.resourceLocks[name] = math.floor(current)
    else
      runtime.resourceLocks[name] = nil
    end
    installHooks()
    enforceResource(name)
  else
    error("hades.error.invalidValue")
  end
  return runtime.status()
end
function runtime.lock_rerolls(locked)
  local unit = requireHero()
  assert(type(locked) == "boolean", "hades.error.invalidValue")
  if locked then
    assert(not runtime.features.rerollsNoDecrease and finite(CurrentRun.NumRerolls),
      "hades.error.invalidValue")
    runtime.rerollsLock = CurrentRun.NumRerolls
  else
    runtime.rerollsLock = nil
  end
  mount(unit, false)
  return runtime.status()
end
function runtime.disable_all()
  world.clearPending()
  for name, value in pairs(defaults) do runtime.features[name] = value end
  runtime.boonRarityTarget = "Heroic"
  runtime.boonForceLegendary, runtime.boonForceDuo = false, false
  runtime.fishingChance, runtime.chaosGateChance = nil, nil
  local unit = hero()
  if healthLockValid(runtime.healthLock) then releaseHealthLock(unit)
  else runtime.healthLock = nil end
  runtime.moneyLock, runtime.rerollsLock = nil, nil
  runtime.resourceLocks = {}
  restoreRerollDoors()
  if unit then mount(unit, false) end
  enemyTuning.sync()
  return runtime.status()
end
function runtime.set_value(field, value)
  local unit = requireHero()
  assert(finite(value) and value == math.floor(value) and value >= 0 and value <= 1000000000, "hades.error.invalidValue")
  if field == "health" then
    assert(value >= 1 and value <= unit.MaxHealth, "hades.error.invalidValue")
    unit.Health = value
    if healthLockValid(runtime.healthLock) then runtime.healthLock.current = value end
    UpdateHealthUI()
  elseif field == "maxHealth" then
    assert(value >= 1, "hades.error.invalidValue")
    local activeLock = healthLockValid(runtime.healthLock) and runtime.healthLock or nil
    if activeLock then
      -- A fixed vital lock owns only its visible current/max pair. Do not
      -- rewrite the native run contribution underneath it: Hearts, Mirror,
      -- curses and trait multipliers keep evolving there and resume on unlock.
      activeLock.max = value
      activeLock.current = math.min(activeLock.current, value)
      enforceHealthLock(unit)
    else
      local multiplier = GetTotalHeroTraitValue("MaxHealthMultiplier", { IsMultiplier = true })
      assert(finite(multiplier) and multiplier > 0, "hades.error.unsupportedRuntime")
      local change = (value - unit.MaxHealth - GetMaxHealthUpgradeIncrement(0)) / multiplier
      if change ~= 0 then
        local trait = GetProcessedTraitData({ Unit = unit, TraitName = "RoomRewardEmptyMaxHealthTrait" })
        trait.PropertyChanges[1].ChangeValue = change
        -- ApplyUnitPropertyChange clamps health before its multiplier-aware
        -- validation. Keep that intermediate maximum positive on large decreases.
        unit.MaxHealth = math.max(unit.MaxHealth, value - change)
        AddTraitToHero({ TraitData = trait })
      else
        ValidateMaxHealth(true)
      end
      unit.Health = math.max(1, math.min(unit.Health, unit.MaxHealth))
    end
    UpdateHealthUI()
  elseif field == "godGauge" then
    assert(not unit.SuperActive and finite(unit.SuperMeterLimit) and value <= unit.SuperMeterLimit,
      "hades.error.invalidValue")
    BuildSuperMeter(CurrentRun, value - (unit.SuperMeter or 0))
    UpdateSuperMeterUI()
  elseif field == "money" then
    CurrentRun.Money = value
    if runtime.moneyLock ~= nil then runtime.moneyLock = value end
    UpdateMoneyUI(value)
  elseif field == "rerolls" then
    CurrentRun.NumRerolls = value
    if runtime.rerollsLock ~= nil then runtime.rerollsLock = value end
    UpdateRerollUI(value)
  elseif field == "biomeTime" then
    assert(tightDeadline() and value <= 999999
      and (value > 0 or not runtime.features.freezeTightDeadline), "hades.error.invalidValue")
    CurrentRun.BiomeTime = value
  else error("hades.error.invalidValue") end
  return runtime.status()
end
function runtime.set_resource(name, value)
  assert(knownResource(name) and finite(value) and value == math.floor(value) and value >= 0 and value <= 1000000000,
    "hades.error.invalidValue")
  local resources = requireResources()
  resources[name] = value
  if runtime.resourceLocks[name] ~= nil then runtime.resourceLocks[name] = value end
  if type(UpdateResourceUI) == "function" then UpdateResourceUI(name, value) end
  return runtime.status()
end
local function validateTrait(unit, name, rarity, level)
  assert(type(name) == "string" and type(TraitData) == "table" and type(TraitData[name]) == "table",
    "hades.error.invalidValue")
  local source = TraitData[name]
  assert(type(rarity) == "string" and ((source.RarityLevels and source.RarityLevels[rarity])
    or (not source.RarityLevels and rarity == "Common")), "hades.error.invalidValue")
  assert(finite(level) and level == math.floor(level) and level >= 1 and level <= 100, "hades.error.invalidValue")
  if source.RequiredWeapon then
    assert(unit.Weapons and unit.Weapons[source.RequiredWeapon], "hades.error.traitWeaponRequired")
  end
  if source.RequiredWeapons then
    local equipped = false
    for _, name in ipairs(source.RequiredWeapons) do if unit.Weapons and unit.Weapons[name] then equipped = true end end
    assert(equipped, "hades.error.traitWeaponRequired")
  end
  return source
end
local function validateTraitSlot(unit, source, name)
  if not source.Slot then return end
  for _, trait in pairs(unit.Traits or {}) do
    assert(trait.Slot ~= source.Slot or trait.Name == name, "hades.error.traitSlotOccupied")
  end
end
local function addTraits(unit, name, rarity, level, preserved)
  local processed = GetProcessedTraitData({ Unit = unit, TraitName = name, Rarity = rarity })
  if preserved then
    for _, key in ipairs({ "AccumulatedFountainDamageBonus", "RemainingUses", "Uses", "CurrentCooldown", "LastCurseName", "LastBlessingName", "TraitTitle" }) do
      if preserved[key] ~= nil then processed[key] = preserved[key] end
    end
  end
  AddTraitToHero({ TraitData = processed })
  for _ = 2, level do AddTraitToHero({ TraitName = name }) end
end
local function beginTraitMutation()
  local command = runtime.traitCommand
  if command and command.executionThread == coroutine.running() then command.mutationStarted = true end
end
local function closeTraitMenu(beforeClose)
  local menu = type(ScreenAnchors) == "table" and ScreenAnchors.TraitTrayScreen
  if not menu then return end
  assert(menu.CanClose and type(CloseAdvancedTooltipScreen) == "function", "hades.error.runtimeNotReady")
  -- Zero-use edits must not advertise a replayable pre-effect refusal
  -- after entering native tray teardown, even if the trait is untouched.
  if beforeClose then beforeClose() end
  CloseAdvancedTooltipScreen()
  assert(ScreenAnchors.TraitTrayScreen == nil, "hades.error.runtimeNotReady")
  local command = runtime.traitCommand
  if command and command.executionThread == coroutine.running() then command.menu = nil end
  return true
end
local function selectedTrait(unit, id)
  for _, group in ipairs(traitGroups(unit)) do
    if group.instanceId == id then
      return group
    end
  end
  error("hades.error.staleTrait")
end
local function equipOwnedTrait(unit, name, source, rarity, level, expectedId)
  assert(level == 1, "hades.error.invalidValue")
  local assist = source.Slot == "Assist"
  local ownerKey = assist and "LastAssistTrait" or "LastAwardTrait"
  local equip = assist and EquipAssist or EquipKeepsake
  local unequip = assist and UnequipAssist or UnequipKeepsake
  assert(type(equip) == "function" and type(unequip) == "function", "hades.error.unsupportedRuntime")
  local function currentSlotTrait()
    local previous
    for _, trait in pairs(unit.Traits or {}) do
      if trait.Slot == source.Slot then
        assert(not previous, "hades.error.unsupportedTrait")
        previous = trait
      end
    end
    return previous
  end
  local function currentProgress()
    local rank = GetRarityValue(rarity)
    local currentRank = GetKeepsakeLevel(name)
    local progressOwner, progressValue
    if source.KeepsakeRarityGameStateRequirements then
      local requirements = source.KeepsakeRarityGameStateRequirements[rank]
      local requirement = requirements and requirements.AssistUpgradeLevel
      if assist and requirement and requirement.Name == name then
        for key in pairs(requirements) do assert(key == "AssistUpgradeLevel", "hades.error.unsupportedTrait") end
        progressOwner, progressValue = GameState.AssistUnlocks, requirement.Level
      else
        assert(rank == currentRank, "hades.error.unsupportedTrait")
      end
    elseif rank ~= currentRank then
      assert(source.ChamberThresholds, "hades.error.unsupportedTrait")
      progressOwner, progressValue = GameState.KeepsakeChambers, 0
      for index = 1, rank - 1 do
        assert(finite(source.ChamberThresholds[index]), "hades.error.unsupportedTrait")
        progressValue = progressValue + source.ChamberThresholds[index]
      end
    end
    return rank, currentRank, progressOwner, progressValue
  end
  local previous = currentSlotTrait()
  local selectionOwner, selectedName = GameState, GameState[ownerKey]
  local rank, currentRank, progressOwner, progressValue = currentProgress()
  if previous and previous.Name == name and previous.Rarity == rarity
      and GameState[ownerKey] == name and rank == currentRank then return end
  if closeTraitMenu() then
    source = validateTrait(unit, name, rarity, level)
    assert(GameState == selectionOwner and GameState[ownerKey] == selectedName
      and currentSlotTrait() == previous, "hades.error.staleTrait")
    if expectedId then
      local group = selectedTrait(unit, expectedId)
      assert(group.canEdit, "hades.error.unsupportedTrait")
      assert(group.trait == previous, "hades.error.staleTrait")
    end
    -- Native progression can replace its ledger or advance rank while close
    -- yields. Only the current ledger/rank may receive the requested edit.
    rank, currentRank, progressOwner, progressValue = currentProgress()
  end
  beginTraitMutation()
  suspendProperties(unit)
  runtime.propertyDepth = runtime.propertyDepth + 1
  if previous then unequip(unit, previous.Name) end
  if progressOwner then progressOwner[name] = progressValue end
  GameState[ownerKey] = name
  if assist then EquipReferencedWeapons(source) end
  equip(unit, name)
  for _, trait in pairs(unit.Traits or {}) do
    if trait.Name == name then
      if assist then
        AddAssistWeapons(unit, trait)
        if previous and previous.Name == name and finite(previous.RemainingUses) then
          -- AwardMenuScripts UpgradeAssistKeepsake grants one use per added rank.
          trait.RemainingUses = math.max(0, previous.RemainingUses + rank - currentRank)
          UpdateTraitNumber(trait)
        end
      elseif previous and previous.Name == name then
        -- AdvanceKeepsake restores earned effects after native unequip/equip.
        if previous.AccumulatedDodgeBonus then
          trait.AccumulatedDodgeBonus = previous.AccumulatedDodgeBonus
          SetLifeProperty({ Property = "DodgeChance", Value = trait.AccumulatedDodgeBonus,
            ValueChangeType = "Add", DestinationId = unit.ObjectId, DataValue = false })
          SetUnitProperty({ Property = "Speed", Value = 1 + trait.AccumulatedDodgeBonus,
            ValueChangeType = "Multiply", DestinationId = unit.ObjectId })
        end
        trait.AccumulatedDamageBonus, trait.Uses, trait.CurrentRoom =
          previous.AccumulatedDamageBonus, previous.Uses, previous.CurrentRoom
        if name == "ReincarnationTrait" then RecreateLifePips() end
        UpdateTraitNumber(trait)
      end
      break
    end
  end
  runtime.propertyDepth = runtime.propertyDepth - 1
  mount(unit, false)
end
function runtime.add_trait(name, rarity, level)
  local unit = requireHero()
  local source = validateTrait(unit, name, rarity, level)
  if source.Slot == "Keepsake" or source.Slot == "Assist" then
    equipOwnedTrait(unit, name, source, rarity, level)
    return runtime.status()
  end
  validateTraitSlot(unit, source, name)
  local patroclus = false
  for _, choice in ipairs(PresetEventArgs.PatroclusBenefitChoices) do
    for _, action in ipairs(choice) do
      if action.PostLineThreadedFunctionName == "PatroclusBuff"
          and action.PostLineFunctionArgs.TraitName == name then patroclus = true end
    end
  end
  assert(not patroclus or level == 1, "hades.error.invalidValue")
  if closeTraitMenu() then
    source = validateTrait(unit, name, rarity, level)
    validateTraitSlot(unit, source, name)
  end
  beginTraitMutation()
  suspendProperties(unit)
  if patroclus then
    -- PatroclusBuff's synchronous trait owner; its presentation yields first.
    AddTraitToHero({ TraitData = source })
  else addTraits(unit, name, rarity, level) end
  mount(unit, false)
  return runtime.status()
end
-- WeaponUpgradeData lists each weapon's Aspects. Only the first entry, the
-- weapon's own Aspect, is named by RequiredInvestmentTraitName.
local aspects = {}
function aspects.entry(weapon, name)
  for _, entry in ipairs(type(WeaponUpgradeData) == "table" and WeaponUpgradeData[weapon] or {}) do
    if (entry.TraitName or entry.RequiredInvestmentTraitName) == name then return entry end
  end
end
function aspects.mounted(unit, weapon)
  local found = {}
  for key, trait in pairs(unit.Traits or {}) do
    local entry = aspects.entry(weapon, trait.Name)
    if entry then found[#found + 1] = { key = key, trait = trait, entry = entry } end
  end
  return found
end
-- Hero.Traits order decides which Absolute change wins on the next map load.
function aspects.place(unit, trait, position)
  local keys, ordered = {}, {}
  for key, value in pairs(unit.Traits) do if value ~= trait then keys[#keys + 1] = key end end
  table.sort(keys)
  for _, key in ipairs(keys) do ordered[#ordered + 1] = unit.Traits[key] end
  table.insert(ordered, math.min(position, #ordered + 1), trait)
  for key in pairs(unit.Traits) do unit.Traits[key] = nil end
  for index, value in ipairs(ordered) do unit.Traits[index] = value end
end
-- Determine the same affected set before mutation and before rebuilding.
function aspects.touched(unit, weapon, changed)
  local affected, order, own = {}, {}, { weapon }
  local function add(name)
    if type(name) ~= "string" or affected[name] then return end
    affected[name] = true
    order[#order + 1] = name
    for _, linked in ipairs(WeaponSets.LinkedWeaponUpgrades[name] or {}) do add(linked) end
  end
  local function addChange(change)
    add(change.WeaponName)
    for _, name in pairs(change.WeaponNames or {}) do add(name) end
  end
  for _, name in ipairs(WeaponSets.HeroWeaponSets[weapon] or {}) do own[#own + 1] = name end
  local names = {}
  for _, aspect in ipairs(changed) do
    names[aspect.Name] = true
    for _, key in ipairs({ "PreEquipWeapons", "AddOnFireWeapons" }) do
      for _, name in pairs(aspect[key] or {}) do add(name) end
    end
  end
  for _, name in ipairs(own) do add(name) end
  for _, aspect in ipairs(changed) do
    for _, change in pairs(aspect.PropertyChanges or {}) do addChange(change) end
  end
  for _, trait in pairs(unit.Traits) do
    for _, change in pairs(trait.PropertyChanges or {}) do
      if names[change.TraitName] then addChange(change) end
    end
  end
  return affected, order, own
end
-- RemoveTraitData cannot reverse Absolute changes. Equip the weapons that the
-- old and new Aspect touch afresh, then run SetupHeroObject's own upgrade
-- passes for those weapons only. Unit and Lua properties are already applied.
function aspects.rebuild(unit, weapon, changed, refills)
  local affected, order, own = aspects.touched(unit, weapon, changed)
  -- The processed trait may expose different weapon targets than its source.
  assert(not affected.RangedWeapon or (refills and infiniteCast.settlementOwned()), "hades.error.outcomeUnknown")
  -- ApplyWeaponPropertyChange ends a charge in progress the same way.
  RunWeaponMethod({ Id = unit.ObjectId, Weapon = "All", Method = "cancelCharge" })
  for _, name in ipairs(order) do UnequipWeapon({ DestinationId = unit.ObjectId, Name = name }) end
  local equipped = {}
  for _, name in ipairs(own) do
    equipped[name] = true
    EquipWeapon({ DestinationId = unit.ObjectId, Name = name })
  end
  for _, name in ipairs(order) do
    if unit.Weapons[name] and not equipped[name] then EquipWeapon({ DestinationId = unit.ObjectId, Name = name }) end
  end
  local original = ApplyUnitPropertyChange
  _G.ApplyUnitPropertyChange = function(target, change, _, reverse)
    local selected, weaponOnly = {}, {}
    if affected[change.WeaponName] then selected[1] = change.WeaponName end
    for _, name in pairs(change.WeaponNames or {}) do
      if affected[name] then selected[#selected + 1] = name end
    end
    if #selected == 0 then return end
    for key, value in pairs(change) do weaponOnly[key] = value end
    weaponOnly.WeaponName, weaponOnly.WeaponNames = nil, selected
    weaponOnly.ThingProperty, weaponOnly.LifeProperty = nil, nil
    weaponOnly.UnitProperty, weaponOnly.LuaProperty = nil, nil
    return original(target, weaponOnly, false, reverse)
  end
  local ok, problem = pcall(function()
    ApplyMetaUpgrades(unit, false)
    ApplyTraitUpgrade(unit, false)
    ApplyMetaModifierHeroUpgrades(unit, false)
  end)
  _G.ApplyUnitPropertyChange = original
  if not ok then error(problem, 0) end
  -- RemoveOnFireWeapons also clears other traits' entries for the same weapon.
  ApplyAllTraitWeapons(unit)
  return affected
end
-- The run keeps its Aspect in Hero.Traits. GameState.LastWeaponUpgradeData,
-- which the next run equips, and WeaponUnlocks are left alone.
function runtime.apply_aspect(name, rarity)
  local unit = requireHero()
  local function validate()
    assert(activeRunRoom(), "hades.error.forceEquipmentUnavailable")
    local weapon = GetEquippedWeapon()
    assert(weapon and aspects.entry(weapon, name), "hades.error.traitWeaponRequired")
    validateTrait(unit, name, rarity, 1)
    return weapon, aspects.mounted(unit, weapon)
  end
  local weapon, mounted = validate()
  if #mounted == 1 and mounted[1].trait.Name == name and mounted[1].trait.Rarity == rarity then
    return runtime.status()
  end
  if closeTraitMenu() then weapon, mounted = validate() end
  local position, changed = 1, {}
  if mounted[1] then
    for key in pairs(unit.Traits) do if key < mounted[1].key then position = position + 1 end end
  end
  for _, old in ipairs(mounted) do changed[#changed + 1] = old.trait end
  -- Read declared weapon geometry without processing the trait against
  -- the still-mounted old Aspect. Keep native grant processing in its place.
  local proposed = {}
  for key, value in pairs(TraitData[name]) do proposed[key] = value end
  proposed.Name = name
  changed[#changed + 1] = proposed
  local refills = aspects.touched(unit, weapon, changed).RangedWeapon
  -- Native loaded-Cast teardown can refill even before the weapon rebuild.
  for _, aspect in ipairs(changed) do
    if aspect.Name == "BowLoadAmmoTrait" or aspect.Name == "ShieldLoadAmmoTrait" then refills = true end
  end
  assert(not refills or infiniteCast.settlementOwned(), "hades.error.unsupportedTrait")
  beginTraitMutation()
  suspendProperties(unit)
  runtime.propertyDepth = runtime.propertyDepth + 1
  -- Native unequip may already refill the Cast. Track possible surplus before
  -- the first native change, even if a later call fails.
  if refills then infiniteCast.map = MapState end
  for _, old in ipairs(mounted) do RemoveTraitData(unit, old.trait) end
  -- SelectWeaponUpgrade uses entry 1 when no Aspect is mounted.
  for _, entry in ipairs(mounted[1] and { mounted[1].entry } or { WeaponUpgradeData[weapon][1] }) do
    local unequip = entry.UnequipFunctionName and rawget(_G, entry.UnequipFunctionName)
    if unequip then unequip(unit) end
  end
  -- A permanent quest counts every Aspect ever taken; this one was not earned.
  local progress = GameState.TraitsTaken
  local taken = progress[name]
  local ok, problem = pcall(AddTraitToHero, { TraitName = name, Rarity = rarity, SkipNewTraitHighlight = true })
  progress[name] = taken
  -- Do not report a rollback of the run itself after a partial native error.
  if not ok then error(problem, 0) end
  local current = assert(aspects.mounted(unit, weapon)[1], "hades.error.outcomeUnknown").trait
  changed[#changed] = current
  aspects.place(unit, current, position)
  local affected = aspects.rebuild(unit, weapon, changed, refills)
  local room = CurrentRun.CurrentRoom
  if affected.RushWeapon then CheckDashOverride(room) end
  if affected.RangedWeapon then
    -- The rebuilding calls must not have replaced either settlement hook.
    assert(infiniteCast.settlementOwned(), "hades.error.outcomeUnknown")
    -- RemoveWeaponTrait resets loaded Bloodstones the same way.
    Destroy({ Ids = GetIdsByType({ Name = "AmmoPack" }) })
    if room.LoadedAmmo then
      room.ValidVolleys, room.LoadedAmmo, unit.StoredAmmo = {}, 0, {}
      Destroy({ Ids = ScreenAnchors.SelfStoredAmmo })
      ScreenAnchors.SelfStoredAmmo = {}
    end
    RunWeaponMethod({ Id = unit.ObjectId, Weapon = "RangedWeapon", Method = "RefillAmmo" })
    -- Bloodstones lodged in foes and Stygian Soul reloads still come back to
    -- this full Cast; the map's settlement hooks hold them to its capacity.
  end
  -- Equipping afresh drops weapon swaps: the Cast of the Aspects of Hera and
  -- Beowulf, and the blade that the World Splitter Hammer puts in place.
  for _, trait in pairs(unit.Traits) do
    local setup = trait.SetupFunction
    if setup and (trait == current or setup.Name == "PermanentSwitchWeapon") then
      _G[setup.Name](unit, setup.Args)
    end
  end
  -- Charging a Bull Rush disables the dash until it is fired or cancelled.
  if weapon == "ShieldWeapon" then
    for _, rush in pairs(WeaponSets.HeroRushWeapons) do
      SetWeaponProperty({ WeaponName = rush, DestinationId = unit.ObjectId, Property = "Enabled", Value = true })
    end
  end
  if affected.RangedWeapon then thread(UpdateAmmoUI) end
  if weapon == "GunWeapon" then thread(UpdateGunUI) end
  local animations = GetWeaponData(unit, weapon)
  if animations and animations.WeaponBinks and unit.WeaponBinks then
    PreLoadBinks({ Names = CombineTables(animations.WeaponBinks, unit.WeaponBinks), Cache = "WeaponCache", Reset = true })
  end
  runtime.propertyDepth = runtime.propertyDepth - 1
  mount(unit, false)
  return runtime.status()
end
local function cancelGroup(unit, group, expire)
  if group.trait.Slot == "Keepsake" or group.trait.Slot == "Assist" then
    local assist = group.trait.Slot == "Assist"
    local owner = assist and "LastAssistTrait" or "LastAwardTrait"
    if assist then UnequipAssist(unit, group.name) else UnequipKeepsake(unit, group.name) end
    if GameState[owner] == group.name then GameState[owner] = nil end
  elseif #group.members == GetTraitNameCount(unit, group.name) and not group.trait.OnExpire
      and not group.trait.RemainingUses and not group.trait.LastCurseName then
    RemoveWeaponTrait(group.name)
  else
    for _, trait in ipairs(group.members) do
      if not expire then trait.OnExpire = nil end
      RemoveTraitData(unit, trait)
    end
  end
end
function runtime.remove_trait(id)
  local unit = requireHero()
  local group = selectedTrait(unit, id)
  assert(group.canRemove, "hades.error.unsupportedTrait")
  if closeTraitMenu() then
    group = selectedTrait(unit, id)
    assert(group.canRemove, "hades.error.unsupportedTrait")
  end
  beginTraitMutation()
  suspendProperties(unit)
  cancelGroup(unit, group, false)
  mount(unit, false)
  return runtime.status()
end
function runtime.update_trait(id, rarity, level)
  local unit = requireHero()
  local group = selectedTrait(unit, id)
  assert(group.canEdit, "hades.error.unsupportedTrait")
  local trait = group.trait
  local source = validateTrait(unit, trait.Name, rarity, level)
  if source.Slot == "Keepsake" or source.Slot == "Assist" then
    equipOwnedTrait(unit, trait.Name, source, rarity, level, id)
  else
    validateTraitSlot(unit, source, trait.Name)
    if closeTraitMenu() then
      group = selectedTrait(unit, id)
      assert(group.canEdit, "hades.error.unsupportedTrait")
      trait = group.trait
      source = validateTrait(unit, trait.Name, rarity, level)
      validateTraitSlot(unit, source, trait.Name)
    end
    beginTraitMutation()
    suspendProperties(unit)
    cancelGroup(unit, group, false)
    addTraits(unit, trait.Name, rarity, level, trait)
    mount(unit, false)
  end
  return runtime.status()
end
local function usesScene(unit)
  if unit.HandlingDeath == true then return end
  local scene = sceneName()
  if scene == "run" then return scene, activeRunRoom() end
  if scene == "house" or scene == "courtyard" then return scene, CurrentDeathAreaRoom end
end
local function captureUsesOwner(unit)
  local run, objectId = CurrentRun, unit.ObjectId
  local scene, room = usesScene(unit)
  return function(group)
    -- Native comparisons can replace the actor or retire the selected row
    -- while traitGroups is still iterating the previous list.
    local present = false
    for _, trait in pairs(unit.Traits or {}) do
      if trait == group.trait then present = true; break end
    end
    assert(present and group.trait.Name == group.name, "hades.error.staleTrait")
    local currentScene, currentRoom = usesScene(unit)
    assert(scene and sameOwner(run, unit) and unit.ObjectId == objectId
      and currentScene == scene and currentRoom == room, "hades.error.staleTarget")
  end
end
-- Tray teardown can change the grant inside the same OnExpire table. Pin
-- identity and pair fields, not incidental display data or the whole trait.
local function captureUsesExpiry(source)
  local function target(value)
    if type(value) ~= "table" then return function(other) return other == value end end
    local name, id, rarity = value.Name, value.Id, value.Rarity
    local curse, blessing = value.LastCurseName, value.LastBlessingName
    return function(other)
      return other == value and other.Name == name and other.Id == id and other.Rarity == rarity
        and other.LastCurseName == curse and other.LastBlessingName == blessing
    end
  end
  local expiration = source.OnExpire
  local selected, grant = target(source), target(expiration.TraitData)
  local traits, entries = expiration.Traits, {}
  if type(traits) == "table" then
    for key, item in pairs(traits) do entries[key] = target(item) end
  end
  return function(row)
    if not selected(row) or row.OnExpire ~= expiration or not grant(expiration.TraitData)
        or expiration.Traits ~= traits then return false end
    if type(traits) == "table" then
      for key, matches in pairs(entries) do if not matches(traits[key]) then return false end end
      for key in pairs(traits) do if not entries[key] then return false end end
    end
    return true
  end
end
local function expireSelectedTrait(unit, group, checkUses)
  assert(group.canRemove and group.canExpire, "hades.error.unsupportedTrait")
  local expiration = group.trait.OnExpire
  local matchesExpiry
  local function beginUsesClose()
    matchesExpiry = captureUsesExpiry(group.trait)
    beginTraitMutation()
  end
  if expiration and (expiration.Traits or expiration.TraitData) and closeTraitMenu(checkUses and beginUsesClose) then
    local previous = group
    group = selectedTrait(unit, previous.instanceId)
    if checkUses then
      assert(group.canSetUses and group.useField == "RemainingUses"
        and group.remainingUses == previous.remainingUses and matchesExpiry(group.trait),
        "hades.error.staleTrait")
      checkUses(group)
    end
    assert(group.canRemove and group.canExpire, "hades.error.unsupportedTrait")
  end
  beginTraitMutation()
  suspendProperties(unit)
  cancelGroup(unit, group, true)
  mount(unit, false)
  return runtime.status()
end
function runtime.set_trait_uses(id, uses)
  local unit = requireHero()
  local command = runtime.traitCommand
  local checkUses = command and command.executionThread == coroutine.running() and command.checkUses
    or captureUsesOwner(unit)
  local group = selectedTrait(unit, id)
  assert(group.canSetUses and finite(uses) and uses == math.floor(uses) and uses >= 0 and uses <= 1000,
    "hades.error.invalidValue")
  checkUses(group)
  if uses == 0 and group.useField == "RemainingUses" and group.canExpire then
    return expireSelectedTrait(unit, group, checkUses)
  end
  beginTraitMutation()
  group.trait[group.useField] = uses
  TraitUIUpdateText(group.trait)
  return runtime.status()
end
function runtime.refresh_trait(id)
  local unit = requireHero()
  local group = selectedTrait(unit, id)
  assert(group.canRefresh, "hades.error.unsupportedTrait")
  beginTraitMutation()
  IncrementTraitCooldown(group.trait, group.cooldownLimit)
  TraitUIUpdateText(group.trait)
  return runtime.status()
end
function runtime.expire_trait(id)
  local unit = requireHero()
  return expireSelectedTrait(unit, selectedTrait(unit, id))
end
function runtime.add_chaos_pair(blessingName, curseName, rarity, encounters)
  local unit = requireHero()
  local function includes(values, name)
    for _, value in ipairs(values or {}) do if value == name then return true end end
    return false
  end
  local trial = type(LootData) == "table" and LootData.TrialUpgrade
  assert(trial and includes(trial.PermanentTraits, blessingName) and includes(trial.TemporaryTraits, curseName),
    "hades.error.invalidValue")
  validateTrait(unit, blessingName, rarity, 1)
  assert(finite(encounters) and encounters == math.floor(encounters) and encounters >= 1 and encounters <= 100,
    "hades.error.invalidValue")
  closeTraitMenu()
  beginTraitMutation()
  local blessing = GetProcessedTraitData({ Unit = unit, TraitName = blessingName, Rarity = rarity })
  local curse = GetProcessedTraitData({ Unit = unit, TraitName = curseName, Rarity = rarity })
  local title = "ChaosCombo_" .. curseName .. "_" .. blessingName
  blessing.LastCurseName, blessing.LastBlessingName = curseName, blessingName
  blessing.TraitTitle = "Blank"
  curse.OnExpire = { TraitData = blessing }
  curse.CurseName, curse.LastCurseName = curseName, curseName
  curse.BlessingName, curse.LastBlessingName = blessingName, blessingName
  curse.TraitTitle, curse.RemainingUses = title, encounters
  suspendProperties(unit)
  AddTraitToHero({ TraitData = curse })
  mount(unit, false)
  return runtime.status()
end
function runtime.trait_command_result(id)
  local command = runtime.traitCommand
  assert(command and command.id == id, "hades.error.staleTarget")
  return { id = id, state = command.state, mutationStarted = command.mutationStarted,
    result = command.result, error = command.error }
end
function runtime.submit_trait_command(id, name, arguments)
  local previous = runtime.traitCommand
  if previous and previous.id == id then return runtime.trait_command_result(id) end
  assert(not previous or (previous.state ~= "unknown"
    and not (previous.state == "error" and previous.mutationStarted)), "hades.error.restartRequired")
  assert(not previous or (previous.state ~= "pending" and previous.state ~= "running"),
    "hades.error.runtimeNotReady")
  assert(name == "add_trait" or name == "update_trait" or name == "remove_trait"
    or name == "set_trait_uses" or name == "expire_trait" or name == "refresh_trait"
    or name == "add_chaos_pair" or name == "apply_aspect", "hades.error.invalidValue")
  assert(type(_threads) == "table", "hades.error.runtimeNotReady")
  local unit = requireHero()
  local command = { id = id, state = "pending", mutationStarted = false, run = CurrentRun,
    unit = unit, objectId = unit.ObjectId, room = activeRunRoom(),
    menu = type(ScreenAnchors) == "table" and ScreenAnchors.TraitTrayScreen or nil }
  if name == "set_trait_uses" then command.checkUses = captureUsesOwner(unit) end
  runtime.traitCommand = command
  local function ownsContext()
    return CurrentRun == command.run and hero() == command.unit
      and command.unit.ObjectId == command.objectId and activeRunRoom() == command.room
      and (type(ScreenAnchors) == "table" and ScreenAnchors.TraitTrayScreen or nil) == command.menu
  end
  local function failOwner()
    command.state = command.state == "running" and "unknown" or "error"
    command.error = "hades.error.staleTarget"
    if command.propertyDepth ~= nil then runtime.propertyDepth = command.propertyDepth end
  end
  local scheduled = coroutine.create(function()
    if command.state ~= "pending" then return end
    if not ownsContext() then failOwner(); return end
    command.state = "running"
    command.propertyDepth = runtime.propertyDepth
    command.executionThread = coroutine.create(function()
      local ok, value = xpcall(function()
        return runtime[name](table.unpack(arguments, 1, arguments.n))
      end, tostring)
      if ok then
        command.result, command.state = value, "complete"
      else
        command.error, command.state = value, "error"
        runtime.propertyDepth = command.propertyDepth
      end
    end)
    while command.state == "running" do
      if not ownsContext() then failOwner(); return end
      local ok, waiting = coroutine.resume(command.executionThread)
      if not ok then
        command.error, command.state = tostring(waiting), "error"
        runtime.propertyDepth = command.propertyDepth
        return
      end
      if coroutine.status(command.executionThread) == "dead" then return end
      coroutine.yield(waiting)
    end
  end)
  -- Main.lua update owns the first resume. Calling native thread() here would
  -- run the first native side effects inside the debugger expression again.
  table.insert(_threads, { thread = scheduled, resumeTime = -1 })
  return runtime.trait_command_result(id)
end
world = (function()
  local edits = setmetatable({}, { __mode = "k" })
  local doorEpochs = setmetatable({}, { __mode = "k" })
  local doorObservations = setmetatable({}, { __mode = "k" })
  local occurrenceRequest
  local occurrenceSelection
  local occurrenceGeneration
  local occurrencePendingRoom
  local occurrenceSelectedRooms = setmetatable({}, { __mode = "k" })
  local chaosRooms = setmetatable({}, { __mode = "k" })
  local directBypassQuery = nil
  local occurrenceTargetOrder = {
    "npc:Sisyphus", "npc:Eurydice", "npc:Patroclus", "npc:Thanatos", "shop:Charon",
  }
  local occurrenceTargets = {
    ["npc:Sisyphus"] = { kind = "character", sourceId = "Sisyphus", nativeEncounter = "Story_Sisyphus_01", rooms = { A_Story01 = true } },
    ["npc:Eurydice"] = { kind = "character", sourceId = "Eurydice", nativeEncounter = "Story_Eurydice_01", rooms = { B_Story01 = true } },
    ["npc:Patroclus"] = { kind = "character", sourceId = "Patroclus", nativeEncounter = "Story_Patroclus_01", rooms = { C_Story01 = true } },
    ["npc:Thanatos"] = {
      kind = "character", sourceId = "Thanatos", encounterSet = "ThanatosEncounters",
      encounters = { ThanatosElysiumIntro = true },
    },
    ["shop:Charon"] = { kind = "shop", sourceId = "Charon", rooms = {
      A_Shop01 = true, B_Shop01 = true, C_Shop01 = true,
      A_PreBoss01 = true, B_PreBoss01 = true, C_PreBoss01 = true, D_Hub = true,
    } },
  }
  local spawnContext
  local objectOwners = {
    trove = { field = "ChallengeSwitch", query = "IsChallengeSwitchEligible" },
    well = { field = "WellShop", query = "IsWellShopEligible" },
    purge = { field = "SellTraitShop", query = "IsSellTraitShopEligible" },
  }
  local function roomId(room)
    return runtime.generationId .. ":" .. instanceId(CurrentRun) .. ":room:" .. instanceId(room)
  end
  local function currentRoom()
    local room = activeRunRoom()
    if type(room) == "table" and type(room.Name) == "string" and type(RoomSetData) == "table" then return room end
  end
  local function requireRoom(params)
    requireHero()
    local room = currentRoom()
    assert(room and roomId(room) == params.roomId, "hades.error.staleRoom")
    return room
  end
  -- Physical owner and mutable reward fields have separate identities.
  -- A Trainer reward Apply preserves the original observed token; a native
  -- reroll or target-room replacement invalidates that token and its lease.
  local function physicalDoorId(door)
    return table.concat({
      runtime.generationId, instanceId(CurrentRun), instanceId(currentRoom()),
      instanceId(door), tostring(door.ObjectId), instanceId(door.Room),
      tostring(doorEpochs[door] or 0),
    }, ":")
  end
  local function rewardSignature(room)
    local overrides = type(room.RewardOverrides) == "table" and instanceId(room.RewardOverrides) or ""
    local reward = type(room.Reward) == "table" and instanceId(room.Reward) or ""
    return table.concat({
      tostring(room.ChosenRewardType), tostring(room.ForceLootName), overrides, reward,
    }, ":")
  end
  local activeEdit
  local function doorId(door)
    -- Native in-place mutation can return to an earlier reward signature (ABA)
    -- even when no Trainer lease exists. Record every observed identity change,
    -- while keeping a confirmed Trainer Apply/Cancel on its exact original token.
    local edit = activeEdit(door)
    if edit and edit.kind == "reward" then return edit.doorToken end
    local physical = physicalDoorId(door)
    local signature = rewardSignature(door.Room)
    local observed = doorObservations[door]
    if observed and observed.physical == physical and observed.signature ~= signature then
      doorEpochs[door] = (doorEpochs[door] or 0) + 1
      physical = physicalDoorId(door)
    end
    doorObservations[door] = { physical = physical, signature = signature }
    return physical .. ":" .. signature
  end
  local function ordinaryDoor(door)
    return door.Room and door.ReadyToUse and door.Name ~= "SecretDoor" and door.Name ~= "ShrinePointDoor"
  end
  -- Stale retained Room tables must never select a future occurrence.
  local function liveEncounterRoom(run, room)
    if run ~= CurrentRun or type(room) ~= "table" then return false end
    if room == currentRoom() then return true end
    if occurrenceRequest and occurrenceRequest.departureRoom == room then return true end
    local generation = occurrenceGeneration
    if generation and generation.run == run and generation.hero == hero()
        and generation.sourceRoom ~= nil and generation.sourceRoom == currentRoom()
        and generation.roomName == room.Name then return true end
    for _, door in pairs(OfferedExitDoors or {}) do
      if ordinaryDoor(door) and door.Room == room then return true end
    end
    return false
  end
  local function requireDoor(params)
    requireRoom(params)
    local token = params.doorToken or params.doorId
    for _, door in pairs(OfferedExitDoors or {}) do
      if ordinaryDoor(door) and doorId(door) == token then return door end
    end
    error("hades.error.staleDoor")
  end
  local function clearOccurrenceRoomSelections()
    occurrencePendingRoom = nil
    occurrenceSelectedRooms = setmetatable({}, { __mode = "k" })
  end
  local function validOccurrence()
    local request = occurrenceRequest
    if type(request) ~= "table" or request.run ~= CurrentRun or request.hero ~= hero()
        or occurrenceTargets[request.target] == nil then
      occurrenceRequest = nil
      clearOccurrenceRoomSelections()
      return nil
    end
    return request
  end
  local function occurrenceRoomMatches(definition, room)
    if type(definition) ~= "table" or type(definition.rooms) ~= "table"
        or type(room) ~= "table" or definition.rooms[room.Name] ~= true then return false end
    local native = definition.nativeEncounter
    if type(native) == "string" then
      -- Story room eligibility alone does not prove the named NPC's presence.
      local legal = false
      for _, name in pairs(type(room.LegalEncounters) == "table" and room.LegalEncounters or {}) do
        if name == native then legal = true; break end
      end
      if not legal then return false end
      if type(room.Encounter) == "table" and room.Encounter.Name ~= native then return false end
    end
    return true
  end
  local function occurrenceRoomCandidateEligible(definition, room)
    if not occurrenceRoomMatches(definition, room) then return false end
    local name = definition.nativeEncounter
    if type(name) ~= "string" then return true end
    local encounter = type(EncounterData) == "table" and EncounterData[name] or nil
    if type(encounter) ~= "table" or type(IsEncounterEligible) ~= "function" then return false end
    -- Native predicate is given a shallow copy so normalization cannot mutate
    -- its source RoomData owner during this non-destructive selection probe.
    local probe = {}
    for key, value in pairs(room) do probe[key] = value end
    if type(room.LegalEncounters) == "table" then
      probe.LegalEncountersDictionary = {}
      for _, id in pairs(room.LegalEncounters) do probe.LegalEncountersDictionary[id] = true end
    end
    if type(room.IllegalEncounters) == "table" then
      probe.IllegalEncountersDictionary = {}
      for _, id in pairs(room.IllegalEncounters) do probe.IllegalEncountersDictionary[id] = true end
    end
    local ok, eligible = pcall(IsEncounterEligible, CurrentRun, probe, encounter)
    if not ok then error(eligible, 0) end
    return eligible == true
  end
  local function occurrenceEncounterMatches(definition, encounter)
    if type(definition) ~= "table" or type(encounter) ~= "table" then return false end
    if type(definition.encounters) == "table" and definition.encounters[encounter.Name] then return true end
    local set = definition.encounterSet and type(EncounterSets) == "table"
      and EncounterSets[definition.encounterSet] or nil
    for _, name in pairs(set or {}) do if name == encounter.Name then return true end end
    return false
  end
  local function consumeOccurrence(target, token)
    local request = validOccurrence()
    if not request or request.target ~= target or request.leaseToken ~= token then return false end
    occurrenceRequest = nil
    clearOccurrenceRoomSelections()
    return true
  end
  local function occurrenceRoomReserved(request)
    local pending = occurrencePendingRoom
    if pending and (pending.leaseToken ~= request.leaseToken
        or pending.run ~= CurrentRun or pending.hero ~= hero()
        or pending.sourceRoom ~= currentRoom()) then
      occurrencePendingRoom = nil
      pending = nil
    end
    if pending then return true end
    for room, selected in pairs(occurrenceSelectedRooms) do
      if selected.leaseToken ~= request.leaseToken or selected.run ~= CurrentRun
          or selected.hero ~= hero() or selected.sourceRoom ~= currentRoom()
          or (selected.door and (selected.door.Room ~= room
            or type(OfferedExitDoors) ~= "table" or OfferedExitDoors[selected.door.ObjectId] ~= selected.door)) then
        occurrenceSelectedRooms[room] = nil
      else
        return true
      end
    end
    return false
  end
  local function occurrenceChoose(kind, original, ...)
    local request = validOccurrence()
    local definition = request and occurrenceTargets[request.target] or nil
    local hasTarget = kind == "room" and type(definition and definition.rooms) == "table"
      or kind == "encounter" and definition ~= nil
        and (type(definition.encounters) == "table" or definition.encounterSet ~= nil)
    if not hasTarget then return original(...) end
    if kind == "room" and (select(1, ...) ~= CurrentRun or occurrenceRoomReserved(request)) then
      return original(...)
    end
    local previous = occurrenceSelection
    occurrenceSelection = {
      kind = kind, target = request.target, leaseToken = request.leaseToken,
      eligible = {}, nativeForced = false,
    }
    local packed = table.pack(pcall(original, ...))
    occurrenceSelection = previous
    if not packed[1] then error(packed[2], 0) end
    return table.unpack(packed, 2, packed.n)
  end
  local function occurrenceObserveForced(kind, original, run, room, candidate, ...)
    local native = original(run, room, candidate, ...)
    local selection = occurrenceSelection
    local request = validOccurrence()
    if selection and request and selection.kind == kind
        and selection.target == request.target and selection.leaseToken == request.leaseToken then
      if native then selection.nativeForced = true end
      if type(candidate) == "table" then selection.eligible[candidate] = true end
    end
    return native
  end
  local function occurrenceRandom(original, pool, ...)
    local selection = occurrenceSelection
    local request = validOccurrence()
    if selection and request and not selection.nativeForced
        and selection.target == request.target and selection.leaseToken == request.leaseToken
        and type(pool) == "table" then
      local definition = occurrenceTargets[selection.target]
      local choices = {}
      for _, candidate in pairs(pool) do
        local data = candidate
        if selection.kind == "room" and type(candidate) == "string" then
          data = type(RoomData) == "table" and RoomData[candidate] or nil
        end
        if selection.eligible[data] then
          local matched = selection.kind == "room" and occurrenceRoomCandidateEligible(definition, data)
            or selection.kind == "encounter" and occurrenceEncounterMatches(definition, data)
          if matched then choices[#choices + 1] = candidate end
        end
      end
      if #choices > 0 then
        local chosen = original(choices, ...)
        if selection.kind == "room" then
          occurrencePendingRoom = {
            run = CurrentRun, hero = hero(), sourceRoom = currentRoom(),
            leaseToken = request.leaseToken, chosen = chosen,
          }
        end
        return chosen
      end
    end
    return original(pool, ...)
  end
  local routeOrder = { "combat", "miniboss", "story", "shop", "reprieve" }
  local function routeKind(name)
    if type(name) ~= "string" then return nil end
    if name:find("_Story", 1, true) then return "story" end
    if name:find("_Shop", 1, true) then return "shop" end
    if name:find("_Reprieve", 1, true) then return "reprieve" end
    if name:find("_MiniBoss", 1, true) then return "miniboss" end
    if name:find("_Combat", 1, true) then return "combat" end
  end
  local function copyTbl(t)
    local c = {}
    if type(t) == "table" then for k, v in pairs(t) do c[k] = v end end
    return c
  end
  local function hasVal(list, w)
    if type(list) ~= "table" then return false end
    for _, v in pairs(list) do if v == w then return true end end
    return false
  end
  local function hasAll(list, req)
    if type(ContainsAll) == "function" then return ContainsAll(list, req) end
    if type(list) ~= "table" or type(req) ~= "table" then return false end
    for _, v in pairs(req) do if not hasVal(list, v) then return false end end
    return true
  end
  local function nativeEligibilityProbe(cb, posForced, ...)
    local rc, rv, ri, rf, src = RandomChance, GetRandomValue, RandomInt, RandomFloat, SessionMapState
    local used = false
    if type(src) == "table" then SessionMapState = copyTbl(src) end
    RandomChance = function(ch) if type(ch) == "number" and ch > 0 then used = true; return posForced end return false end
    GetRandomValue = function(vals) used = true; return type(vals) == "table" and vals[1] or vals end
    if type(ri) == "function" then RandomInt = function(m) used = true; return m end end
    if type(rf) == "function" then RandomFloat = function(m) used = true; return m end end
    local ok, res = pcall(cb, ...)
    SessionMapState, RandomChance, GetRandomValue = src, rc, rv
    if type(ri) == "function" then RandomInt = ri end
    if type(rf) == "function" then RandomFloat = rf end
    if not ok then error(res, 0) end
    return res, used
  end
  local function routeSourceSafe(door)
    local src = currentRoom()
    if type(src) ~= "table" then return false, "source_unavailable" end
    if type(door) ~= "table" then return false, "door_unavailable" end
    local a = type(door.ChooseRoomArgs) == "table" and door.ChooseRoomArgs or {}
    if ForceNextRoom ~= nil then return false, "global_forced_destination" end
    if door.ForceRoomName ~= nil or a.ForceNextRoom ~= nil or src.ForceNextRoom ~= nil then return false, "door_forced_destination" end
    if a.ForceNextRoomSet ~= nil or a.RoomDataSet ~= nil then return false, "door_forced_room_set" end
    if src.ForceNextRoomSet ~= nil then return false, "source_forced_room_set" end
    if src.NextRoomSet or src.NextRoomSetNoGenerate or a.NextRoomSet or a.NextRoomSetNoGenerate or src.NextRoomSetName then
      return false, "source_next_room_set"
    end
    if src.UsePreviousRoomSet or a.UsePreviousRoomSet or door.UsePreviousRoomSet then return false, "source_uses_previous_room_set" end
    if src.LinkedRoom or src.LinkedRooms or src.LinkedRoomByPactLevel then return false, "source_linked_destination" end
    if src.PersistentExitDoorRewards then return false, "source_persistent_door_rooms" end
    if door.ReturnToPreviousRoom or door.ReturnToPreviousRoomName then return false, "door_returns_to_previous_room" end
    return true, "safe"
  end
  local function regionFor(door, src, args)
    if type(args.RoomSetName) == "string" and type(RoomSetData[args.RoomSetName]) == "table" then return args.RoomSetName end
    local own = type(door.Room) == "table" and door.Room.RoomSetName or nil
    if type(own) == "string" and type(RoomSetData[own]) == "table" then return own end
    return src.RoomSetName or "Tartarus"
  end
  local function couldBeForced(data, args)
    if type(IsRoomForced) ~= "function" then return true, false end
    local forced, stoch = nativeEligibilityProbe(IsRoomForced, true, CurrentRun, currentRoom(), data, copyTbl(args))
    return not not forced, stoch
  end
  local function routeCandidatesWithDiagnostics(door, diag)
    diag = diag or {}
    local src = currentRoom()
    if type(src) ~= "table" or type(RoomSetData) ~= "table" then return nil end
    local args = type(door) == "table" and type(door.ChooseRoomArgs) == "table" and door.ChooseRoomArgs or {}
    local _, safety = routeSourceSafe(door)
    diag.sourceSafety = safety
    local roomSet = RoomSetData[regionFor(door, src, args)]
    if type(roomSet) ~= "table" then return nil end
    diag.eligibilityUnavailable = type(IsRoomEligible) ~= "function" or nil
    local res = {}
    for key, data in pairs(roomSet) do
      if type(data) == "table" and not data.DebugOnly then
        local name = type(data.Name) == "string" and data.Name or tostring(key)
        local kind = routeKind(name)
        local probe = copyTbl(data); if probe.Name == nil then probe.Name = name end
        local eligible, failed, forced = false, false, false
        if not diag.eligibilityUnavailable then
          local ok, val, rnd = pcall(nativeEligibilityProbe, IsRoomEligible, false, CurrentRun, src, probe, copyTbl(args))
          if not ok then failed = true
          elseif rnd then diag.randomEligibilityRooms = diag.randomEligibilityRooms or {}; diag.randomEligibilityRooms[name] = true
          else eligible = val and true or false end
        end
        if eligible then
          local fOk, fVal, fRnd = pcall(couldBeForced, probe, args)
          if not fOk then failed = true
          elseif fRnd then diag.randomForceRoom = diag.randomForceRoom or name
          elseif fVal then forced = true; diag.forcedRoom = diag.forcedRoom or name end
        end
        if kind then
          local b = res[kind] or { all = {}, eligible = {}, forced = {}, probeErrors = 0 }; res[kind] = b
          if failed then b.probeErrors = b.probeErrors + 1
          else
            b.all[#b.all + 1] = data
            if eligible then b.eligible[#b.eligible + 1] = data end
            if forced then b.forced[#b.forced + 1] = data end
          end
        end
      end
    end
    local function byName(a, b) return tostring(a.Name) < tostring(b.Name) end
    for _, b in pairs(res) do table.sort(b.all, byName); table.sort(b.eligible, byName); table.sort(b.forced, byName) end
    return res
  end
  local function routeRooms(b)
    if type(b) ~= "table" then return nil end
    return #b.forced > 0 and b.forced or (#b.eligible > 0 and b.eligible or b.all)
  end
  local function roomUnavailableReason(data, door, rDiag)
    rDiag = rDiag or {}
    if type(data) ~= "table" then return "native_ineligible" end
    local name = tostring(data.Name or "")
    if rDiag.randomEligibilityRooms and rDiag.randomEligibilityRooms[name] then return "room_eligibility_requires_rng" end
    local run, src = type(CurrentRun) == "table" and CurrentRun or {}, currentRoom() or {}
    local a = type(door) == "table" and type(door.ChooseRoomArgs) == "table" and door.ChooseRoomArgs or {}
    if (type(a.ExcludedNames) == "table" and a.ExcludedNames[name])
        or (type(a.ExcludedTypes) == "table" and a.ExcludedTypes[data.Type])
        or (type(a.ExcludedRewards) == "table" and type(data.RewardTypes) == "table"
          and #data.RewardTypes > 0 and hasAll(a.ExcludedRewards, data.RewardTypes)) then
      return "room_excluded_by_exit_rules"
    end
    local depth = finite(run.BiomeDepthCache) and run.BiomeDepthCache or 0
    if data.ForceAtBiomeDepth ~= nil and depth ~= data.ForceAtBiomeDepth then
      return depth < data.ForceAtBiomeDepth and "biome_depth_too_low" or "biome_depth_too_high"
    end
    if data.ForceAtBiomeDepthMin ~= nil and depth < data.ForceAtBiomeDepthMin then return "biome_depth_too_low" end
    if src.Name == name then return "room_same_as_source" end
    if data.Starting and not src.AllowNextRoomStarting then return "room_starting_not_allowed" end
    if data.RequiresLinked and src.LinkedRoom ~= name and not hasVal(src.LinkedRooms, name) then return "room_linked_route_required" end
    if src.RequireWingEndMiniBoss and data.WingEndRoom and not data.WingEndMiniBoss and not data.AllowAsAnyWingEnd then return "room_wrong_wing_end" end
    if not src.RequireWingEndMiniBoss and data.WingEndRoom and data.WingEndMiniBoss and not data.AllowAsAnyWingEnd then return "room_miniboss_wing_required" end
    if data.MaxAppearancesThisRun and type(run.RoomCountCache) == "table" and finite(run.RoomCountCache[name]) and run.RoomCountCache[name] >= data.MaxAppearancesThisRun then return "room_max_appearances_this_run" end
    if data.MaxAppearancesThisBiome and type(run.BiomeRoomCountCache) == "table" and finite(run.BiomeRoomCountCache[name]) and run.BiomeRoomCountCache[name] >= data.MaxAppearancesThisBiome then return "max_appearances_this_biome" end
    if data.MaxCreationsThisRun and type(run.RoomCreations) == "table" and finite(run.RoomCreations[name]) and run.RoomCreations[name] >= data.MaxCreationsThisRun then return "max_creations_this_run" end
    if data.GameStateRequirements ~= nil then
      if type(IsGameStateEligible) ~= "function" then return "game_state_requirements" end
      local ok, el, rnd = pcall(nativeEligibilityProbe, IsGameStateEligible, false, CurrentRun, copyTbl(data), data.GameStateRequirements, copyTbl(a))
      if not ok then return "room_eligibility_probe_error" end
      if rnd then return "room_eligibility_requires_rng" end
      if not el then return "game_state_requirements" end
    end
    return "native_ineligible"
  end
  local function routeWarning(b, door, rDiag)
    if rDiag.sourceSafety ~= nil and rDiag.sourceSafety ~= "safe" then return rDiag.sourceSafety end
    if #b.eligible == 0 then return rDiag.eligibilityUnavailable and "room_eligibility_unavailable" or roomUnavailableReason(b.all[1], door, rDiag) end
    if rDiag.forcedRoom ~= nil and #b.forced == 0 then return "native_forced_room_present" end
    return nil
  end
  local function chanceEligible(room, key, callback, bypassQuery)
    local previous = room[key]
    local previousBypass = directBypassQuery
    room[key] = true
    if bypassQuery then directBypassQuery = bypassQuery end
    local ok, result = pcall(callback, CurrentRun, room)
    room[key] = previous
    directBypassQuery = previousBypass
    if not ok then error(result, 0) end
    return result
  end
  local function isHubScene()
    local unit = hero()
    return type(CurrentDeathAreaRoom) == "table" or (unit ~= nil and unit.IsDead == true)
  end
  local function containsValue(list, target)
    if type(list) ~= "table" then return false end
    for _, value in pairs(list) do if value == target then return true end end
    return false
  end
  local function hasEligibleSecretDestination()
    if type(RoomSetData) ~= "table" or type(RoomSetData.Secrets) ~= "table" then return false end
    for _, entry in pairs(RoomSetData.Secrets) do
      if type(entry) == "table" and not entry.DebugOnly then return true end
    end
    return false
  end
  local function inspectFishing(room)
    if type(room) ~= "table" or isHubScene() then return false, "scene" end
    if type(GetInactiveIdsByType) ~= "function" or type(IsFishingEligible) ~= "function"
        or type(Activate) ~= "function" or type(GetRandomValue) ~= "function"
        or type(GetRunDepth) ~= "function" or type(UseHeroTraitsWithValue) ~= "function"
        or type(CheckRoomExitsReady) ~= "function" then
      return false, "native"
    end
    if room.CompletedFishing or room.FishingPointId ~= nil or room.ForceFishing then
      return false, "existing"
    end
    if room.PersistentFishing and type(CurrentRun.RoomCreations) == "table" and CurrentRun.RoomCreations[room.Name] then
      for _, past in pairs(CurrentRun.RoomHistory or {}) do
        if type(past) == "table" and past.Name == room.Name and past.CompletedFishing then
          return false, "existing"
        end
      end
    end
    if #GetInactiveIdsByType({ Name = "FishingPoint" }) == 0 then return false, "placement" end
    if chanceEligible(room, "FishingPointChanceSuccess", IsFishingEligible, "IsFishingEligible") then
      return true, nil
    end
    local req = type(room.FishingPointRequirements) == "table" and room.FishingPointRequirements or nil
    if req then
      if containsValue(req.RequiredCosmetics, "FishingUnlockItem")
          and type(GameState) == "table" and type(GameState.Cosmetics) == "table"
          and not GameState.Cosmetics.FishingUnlockItem then
        return false, "rod"
      end
      if type(req.RequiredMinRoomsSinceFishingPoint) == "number"
          and CurrentRun.LastFishingPointDepth ~= nil and type(CurrentRun.RunDepthCache) == "number"
          and CurrentRun.LastFishingPointDepth ~= CurrentRun.RunDepthCache
          and CurrentRun.RunDepthCache - req.RequiredMinRoomsSinceFishingPoint < CurrentRun.LastFishingPointDepth then
        return false, "spacing"
      end
    end
    return false, "progression"
  end
  local function canFish(room)
    local ok = inspectFishing(room)
    return ok
  end
  local function availableSecretPoints(allPoints)
    local points = allPoints or GetIdsByType({ Name = "SecretPoint" })
    local occupied, available = {}, {}
    for _, door in pairs(OfferedExitDoors or {}) do
      if door.Name == "SecretDoor" or door.Name == "ShrinePointDoor" then
        local point = GetClosest({ Id = door.ObjectId, DestinationIds = points })
        if point then occupied[point] = true end
      end
    end
    for _, point in ipairs(points) do
      if not occupied[point] then available[#available + 1] = point end
    end
    return available
  end
  local function inspectChaos(room, points)
    if type(room) ~= "table" or isHubScene() then return false, "scene" end
    if type(GetIdsByType) ~= "function" or type(IsSecretDoorEligible) ~= "function"
        or type(ChooseNextRoomData) ~= "function" or type(CreateRoom) ~= "function"
        or type(SpawnObstacle) ~= "function" or type(SetupObstacle) ~= "function"
        or type(AssignRoomToExitDoor) ~= "function" or type(GetSecretDoorCost) ~= "function"
        or type(UseHeroTraitsWithValue) ~= "function" or type(GetRunDepth) ~= "function"
        or type(CheckRoomExitsReady) ~= "function"
        or type(ObstacleData) ~= "table" or type(ObstacleData.SecretDoor) ~= "table"
        or type(RoomSetData) ~= "table" or type(RoomSetData.Secrets) ~= "table" then
      return false, "native"
    end
    if room.ForceSecretDoor then return false, "existing" end
    for _, door in pairs(OfferedExitDoors or {}) do
      if door.Name == "SecretDoor" then return false, "existing" end
    end
    if room.RoomSetName == "Secrets" or room.UsePreviousRoomSet or not hasEligibleSecretDestination() then
      return false, "route"
    end
    local allPoints = GetIdsByType({ Name = "SecretPoint" })
    if #allPoints == 0 then return false, "placement" end
    local free = points or availableSecretPoints(allPoints)
    if #free == 0 then return false, "occupied" end
    local forcedByHero = type(HasHeroTraitValue) == "function" and HasHeroTraitValue("ForceSecretDoor")
    if type(room.SecretSpawnChance) == "number" and room.SecretSpawnChance == 0 and not forcedByHero then
      return false, "room"
    end
    if chanceEligible(room, "SecretChanceSuccess", IsSecretDoorEligible, "IsSecretDoorEligible") then
      return true, nil
    end
    local req = type(room.SecretDoorRequirements) == "table" and room.SecretDoorRequirements or nil
    if req and not forcedByHero and type(req.RequiredMinRoomsSinceSecretDoor) == "number"
        and CurrentRun.LastSecretDepth ~= nil and type(CurrentRun.RunDepthCache) == "number"
        and CurrentRun.LastSecretDepth ~= CurrentRun.RunDepthCache
        and CurrentRun.RunDepthCache - req.RequiredMinRoomsSinceSecretDoor < CurrentRun.LastSecretDepth then
      return false, "spacing"
    end
    return false, "progression"
  end
  local function canChaos(room, points)
    local ok = inspectChaos(room, points)
    return ok
  end
  local function freePedestals(room, ids)
    local free = {}
    for _, id in ipairs(ids) do
      local used = false
      for _, owner in pairs(objectOwners) do
        if room[owner.field] and room[owner.field].ObjectId == id then used = true end
      end
      if not used then free[#free + 1] = id end
    end
    return free
  end
  local function inspectChamberObject(room, kind)
    local owner = objectOwners[kind]
    if not owner then return nil, "hades.error.invalidValue" end
    if isHubScene() then return nil, "hades.error.worldUnavailable" end
    if room[owner.field] then return nil, "hades.error.chamberObjectExists" end
    local dataUnavailable = "hades.error.chamberObjectData"
    if type(HandleSecretSpawns) ~= "function" or type(GetIdsByType) ~= "function"
        or type(_G[owner.query]) ~= "function" or type(ObstacleData) ~= "table" then
      return nil, dataUnavailable
    end
    if #freePedestals(room, GetIdsByType({ Name = "ChallengeSwitchBase" })) == 0 then
      return nil, "hades.error.chamberObjectPlacement"
    end
    if kind ~= "trove" then
      if type(ObstacleData[owner.field]) ~= "table" then return nil, dataUnavailable end
      return owner
    end
    if type(ChooseChallengeEncounter) ~= "function" or type(EncounterData) ~= "table"
        or type(EncounterData[room.ChallengeEncounterName]) ~= "table"
        or type(EncounterSets) ~= "table" or type(EncounterSets.ChallengeOptions) ~= "table" then
      return nil, dataUnavailable
    end
    local challengeOptions = {}
    for _, name in pairs(EncounterSets.ChallengeOptions) do
      local data = ObstacleData[name]
      if type(data) ~= "table" or (data.Requirements ~= nil and type(IsGameStateEligible) ~= "function") then
        return nil, dataUnavailable
      end
      challengeOptions[data] = true
    end
    if next(challengeOptions) == nil then return nil, dataUnavailable end
    return owner, nil, challengeOptions
  end
  local function clearDoorPreview(door)
    local ids, seen = {}, {}
    local function include(id)
      if id and not seen[id] then ids[#ids + 1] = id; seen[id] = true end
    end
    include(door.DoorIconId); include(door.DoorIconFront); include(door.DoorIconBackingId)
    for _, id in pairs(door.AdditionalIcons or {}) do include(id) end
    for _, id in pairs(door.AdditionalAttractIds or {}) do include(id) end
    if #ids > 0 then Destroy({ Ids = ids }) end
    door.AdditionalIcons = {}; door.AdditionalAttractIds = {}
  end
  local function drawDoorPreview(door, room)
    local actual = door.Room
    clearDoorPreview(door)
    door.Room = room
    local ok, result = pcall(CreateDoorRewardPreview, door)
    door.Room = actual
    if not ok then
      clearDoorPreview(door)
      pcall(CreateDoorRewardPreview, door)
      error(result, 0)
    end
  end
  local function refreshDoor(door, room)
    clearDoorPreview(door)
    AssignRoomToExitDoor(door, room)
    CreateDoorRewardPreview(door)
  end
  activeEdit = function(door)
    local edit = edits[door]
    if type(edit) ~= "table" then return nil end
    if edit.run ~= CurrentRun or edit.hero ~= hero()
        or edit.sourceRoom ~= currentRoom()
        or type(OfferedExitDoors) ~= "table" or OfferedExitDoors[door.ObjectId] ~= door
        or type(door.Room) ~= "table" then
      edits[door] = nil
      return nil
    end
    local identityChanged = edit.physicalToken ~= physicalDoorId(door)
    local rewardChanged = edit.signature ~= rewardSignature(door.Room)
    if edit.kind == "route" then
      identityChanged = identityChanged or edit.original ~= door.Room
    elseif edit.kind == "reward" then
      identityChanged = identityChanged or edit.applied ~= door.Room
      rewardChanged = edit.appliedSignature ~= rewardSignature(door.Room)
    else
      identityChanged = true
    end
    if identityChanged or rewardChanged then
      edits[door] = nil
      -- A native mutation can restore the exact old reward fields. Never
      -- allow its previously issued token to become valid again.
      doorEpochs[door] = (doorEpochs[door] or 0) + 1
      return nil
    end
    return edit
  end
  local rewardFields = {
    "Reward", "ChosenRewardType", "ForceLootName", "RewardStoreName",
    "RewardOverrides", "Encounter", "OriginalChosenRewardType", "OriginalForceLootName",
    "DeferReward", "NoReward", "ForcedReward", "ForcedFirstReward",
  }
  local function snapshotReward(door, roomID, target, leaseToken)
    local source = currentRoom()
    local offered = type(source.OfferedRewards) == "table" and source.OfferedRewards or nil
    local room = door.Room
    local edit = {
      kind = "reward", original = room, applied = room, room = roomID, rewardID = target, target = target,
      leaseToken = leaseToken, doorToken = doorId(door),
      physicalToken = physicalDoorId(door),
      originalOfferedRewardsPresent = offered ~= nil,
      originalOfferedReward = offered and offered[door.ObjectId] or nil,
      fields = {}, run = CurrentRun, hero = hero(), sourceRoom = source,
    }
    for _, field in ipairs(rewardFields) do
      edit.fields[field] = { value = room[field] }
    end
    return edit
  end
  local function restoreReward(door, edit)
    local room = door.Room
    for _, field in ipairs(rewardFields) do
      room[field] = edit.fields[field].value
    end
    -- Native assignment and the current force-reroll lease own permission.
    refreshDoor(door, room)
    if type(RefreshUseButton) == "function" then RefreshUseButton(door.ObjectId, door) end
    local source = edit.sourceRoom
    local offered = type(source.OfferedRewards) == "table" and source.OfferedRewards or nil
    if edit.originalOfferedRewardsPresent and not offered then
      offered = {}
      source.OfferedRewards = offered
    end
    if offered then
      offered[door.ObjectId] = edit.originalOfferedReward
      if not edit.originalOfferedRewardsPresent and next(offered) == nil then
        source.OfferedRewards = nil
      end
    end
  end
  -- A reserved category has no concrete room/reward until native door use.
  -- When a specific reward was chosen with the room type, project that reward;
  -- otherwise render a supported generic native preview without drawing RNG.
  local function routePreviewDescriptor(door, route, reward)
    local proxy = DeepCopyTable(door.Room)
    proxy.Reward = nil
    proxy.ChosenRewardType = nil
    proxy.ForceLootName = nil
    proxy.RewardStoreName = nil
    proxy.RewardOverrides = nil
    proxy.RewardPreviewIcon = nil
    proxy.RewardPreviewFx = nil
    proxy.RewardPreviewOverride = nil
    proxy.Encounter = nil
    proxy.OriginalChosenRewardType = nil
    proxy.OriginalForceLootName = nil
    proxy.NextRoomSet = nil
    if type(reward) == "table" then
      proxy.ChosenRewardType = reward.rewardType
      proxy.ForceLootName = reward.forceLoot
      proxy.RewardStoreName = reward.store
      proxy.RewardOverrides = reward.overrides and DeepCopyTable(reward.overrides) or nil
      return proxy
    end
    if route == "shop" then
      proxy.ChosenRewardType = "Shop"
    elseif route ~= "story" then
      -- The native preview treats a truthy NextRoomSet as a neutral ExitPreview.
      -- This is a presentation-only proxy, never written to the exit graph.
      proxy.NextRoomSet = {}
    end
    return proxy
  end
  local function reserveRoute(door, route, reward, leaseToken)
    assert(activeEdit(door) == nil, "hades.error.staleDoor")
    local routes = routeCandidatesWithDiagnostics(door)
    local candidates = routeRooms(routes and routes[route])
    assert(candidates and #candidates > 0, "hades.error.worldUnavailable")
    -- Only present the chosen reward or native generic category icon; candidate
    -- selection and room generation are reserved for authorized native departure.
    drawDoorPreview(door, routePreviewDescriptor(door, route, reward))
    edits[door] = {
      kind = "route", route = route, room = route,
      reward = reward, rewardID = reward and reward.id or nil,
      target = route, leaseToken = leaseToken,
      original = door.Room, run = CurrentRun, hero = hero(), sourceRoom = currentRoom(),
      physicalToken = physicalDoorId(door), signature = rewardSignature(door.Room),
    }
  end
  local function clearSourceEdits(source, selectedDoor)
    for door, edit in pairs(edits) do
      if type(edit) == "table" and edit.sourceRoom == source then
        -- Native departure has already accepted the door, sometimes paying
        -- a cost. Revoke each lease before restoring unused sibling previews;
        -- an icon or button callback failure cannot strand the transition.
        local restore = door ~= selectedDoor and activeEdit(door) == edit
        edits[door] = nil
        if restore then
          local ok, err = pcall(function()
            if edit.kind == "reward" then
              restoreReward(door, edit)
            elseif edit.kind == "route" then
              drawDoorPreview(door, door.Room)
            end
          end)
          if not ok then runtime.worldRouteFailure = tostring(err) end
        end
      end
    end
  end
  local function definition(name)
    local data = runtime.worldDefinitions and runtime.worldDefinitions[name]
    assert(data, "hades.error.invalidValue")
    return data
  end
  local function rewardSourceEligible(data)
    if data.kind ~= "loot" then return true end
    if type(LootData) ~= "table" or type(IsGameStateEligible) ~= "function" then return true end
    local ok, eligible, usedRandom = pcall(nativeEligibilityProbe, IsGameStateEligible, false, CurrentRun, LootData[data.id])
    if not ok or usedRandom then return false end
    return eligible == true
  end
  local function rewardDataPresent(data)
    if data.kind == "loot" then
      return type(LootData) == "table" and type(LootData[data.id]) == "table"
    end
    return type(ConsumableData) ~= "table"
      or type(ConsumableData[data.id]) == "table"
      or type(ConsumableData[data.rewardType .. "RunProgress"]) == "table"
  end
  local function rewardCandidatesWithDiagnostics(door, diagnostics)
    diagnostics = diagnostics or {}
    local room = type(door) == "table" and door.Room or nil
    if type(room) ~= "table" then
      diagnostics.reason = "exit_room_unavailable"
      return {}
    end
    local src = currentRoom() or {}
    local locked = room.NoReward and "room_no_reward"
      or ((src.DeferReward or room.DeferReward) and "room_reward_deferred")
      or ((room.ForcedReward ~= nil or room.ForcedFirstReward ~= nil) and "room_has_forced_reward")
      or ((room.ChosenRewardType == "Story" or room.ChosenRewardType == "Shop"
        or room.ChosenRewardType == "Empty" or room.ChosenRewardType == "Devotion")
        and "room_has_fixed_reward_category") or nil
    local sName = room.RewardStoreName
    local live = type(CurrentRun) == "table" and type(CurrentRun.RewardStores) == "table" and CurrentRun.RewardStores or nil
    local curStore = (live and type(sName) == "string" and sName ~= "") and live[sName] or nil
    if locked == nil and live ~= nil then
      if type(sName) ~= "string" or sName == "" then locked = "reward_store_name_missing"
      elseif type(curStore) ~= "table" then locked = "reward_store_unavailable" end
    end
    diagnostics.roomWarning = locked

    local prev, exclGods, sibGods = {}, {}, {}
    if type(src.OfferedRewards) == "table" then
      for objId, off in pairs(src.OfferedRewards) do
        if objId ~= door.ObjectId and type(off) == "table" and type(off.Type) == "string" then
          prev[#prev + 1] = { RewardType = off.Type, ForceLootName = off.ForceLootName }
          if off.Type == "Boon" and type(off.ForceLootName) == "string" then
            exclGods[#exclGods + 1] = off.ForceLootName; sibGods[off.ForceLootName] = true
          end
        end
      end
    end

    local godKnown, godReason, eligGods, godLimit = false, nil, {}, false
    if type(GetEligibleLootNames) == "function" then
      local ok, names, rnd = pcall(nativeEligibilityProbe, GetEligibleLootNames, false, exclGods)
      if ok and type(names) == "table" and not rnd then
        godKnown = true; for _, n in pairs(names) do eligGods[n] = true end
      else godReason = rnd and "god_eligibility_requires_rng" or "god_eligibility_unavailable" end
    end
    if type(ReachedMaxGods) == "function" then
      local ok, lim, rnd = pcall(nativeEligibilityProbe, ReachedMaxGods, false, exclGods)
      godLimit = ok and not rnd and lim == true
    end

    local tiers, seen = {}, {}
    local function addTier(st, n, sk)
      if type(st) == "table" and not seen[st] then seen[st] = true; tiers[#tiers + 1] = { store = st, name = n, sk = sk } end
    end
    if type(curStore) == "table" then addTier(curStore, sName, "current") end
    if type(RewardStoreData) == "table" then
      if type(sName) == "string" and sName ~= "" then addTier(RewardStoreData[sName], sName, "reference") end
      local names = {}
      for n, st in pairs(RewardStoreData) do
        if type(n) == "string" and type(st) == "table" and n ~= "InvalidOverrides" and n ~= sName then names[#names + 1] = n end
      end
      table.sort(names)
      for _, n in ipairs(names) do addTier(RewardStoreData[n], n, "other") end
    end

    local roomProbe, cache = copyTbl(room), {}
    local function probeEntry(e)
      if cache[e] then return cache[e] end
      local r
      if type(IsRoomRewardEligible) ~= "function" then r = { ok = true, eligible = true, usedRandom = false, unavailable = true }
      else
        local ok, el, rnd = pcall(nativeEligibilityProbe, IsRoomRewardEligible, false, CurrentRun, roomProbe, copyTbl(e), prev, { Door = door })
        r = { ok = ok, eligible = el == true, usedRandom = rnd == true }
      end
      cache[e] = r; return r
    end
    local curElig = 0
    if type(curStore) == "table" then
      for _, e in ipairs(curStore) do
        if type(e) == "table" then local p = probeEntry(e); if p.ok and not p.usedRandom and p.eligible then curElig = curElig + 1 end end
      end
    end

    local ids = {}
    for rid, d in pairs(runtime.worldDefinitions or {}) do if d.doorAllowed and rewardDataPresent(d) then ids[#ids + 1] = rid end end
    table.sort(ids)
    local out = {}
    for _, rid in ipairs(ids) do
      local d = runtime.worldDefinitions[rid]
      local upg = d.rewardType .. "RunProgress"
      local prefUpg = type(GameState) == "table" and type(GameState.Cosmetics) == "table" and GameState.Cosmetics[upg] == true
      local best, bestScore, sawErr = nil, 99, false
      for _, t in ipairs(tiers) do
        for _, e in ipairs(t.store) do
          if type(e) == "table" and (e.Name == d.rewardType or e.Name == upg) then
            local p = probeEntry(e)
            if not p.ok then sawErr = true
            else
              local w = nil
              if p.unavailable then w = "reward_eligibility_unavailable"
              elseif p.usedRandom then w = "reward_eligibility_requires_rng"
              elseif not p.eligible then
                if rid == "HermesUpgrade" then w = "god_not_eligible"
                elseif d.rewardType == "Boon" then
                  if sibGods[rid] then w = "reward_not_available"
                  elseif type(GetEligibleLootNames) == "function" then
                    w = not godKnown and (godReason or "god_eligibility_unavailable")
                      or (not eligGods[rid] and (godLimit and "god_limit" or "god_not_eligible") or "reward_not_eligible")
                  else w = not rewardSourceEligible(d) and "god_not_eligible" or "reward_not_eligible" end
                else w = "reward_not_eligible" end
              elseif d.rewardType == "Boon" then
                if sibGods[rid] then w = "reward_not_available"
                elseif type(GetEligibleLootNames) == "function" then
                  if not godKnown then w = godReason or "god_eligibility_unavailable"
                  elseif not eligGods[rid] then w = godLimit and "god_limit" or "god_not_eligible" end
                elseif not rewardSourceEligible(d) then w = "god_not_eligible" end
              elseif rid == "HermesUpgrade" and not rewardSourceEligible(d) then w = "god_not_eligible" end
              if w == nil and ((t.sk == "other" and (type(curStore) == "table" or (type(sName) == "string" and sName ~= "")))
                  or (t.sk == "reference" and curElig > 0)) then w = "reward_not_in_current_store" end
              local pref = (prefUpg and e.Name == upg) or (not prefUpg and e.Name == d.rewardType)
              local score = (w == nil and 0 or 2) + (pref and 0 or 1)
              if score < bestScore then
                bestScore = score
                best = { id = rid, rewardType = e.Name or d.rewardType, forceLoot = d.rewardType == "Boon" and rid or nil,
                  store = t.name, overrides = e.Overrides, reward = e, enabled = true, warning = w }
              end
            end
          end
        end
      end
      if best then out[#out + 1] = best
      elseif sawErr then out[#out + 1] = { id = rid, enabled = false, reason = "reward_eligibility_probe_error" } end
    end
    return out
  end
  local function rewardCandidate(door, target)
    for _, candidate in ipairs(rewardCandidatesWithDiagnostics(door)) do
      if candidate.id == target and candidate.enabled then return candidate end
    end
    return nil
  end
  local function applyRewardEdit(door, roomID, candidate, leaseToken)
    -- Prepare the native reward on a descriptor clone first. Committing the
    -- reward fields in-place preserves the exact physical target-room owner.
    local room = door.Room
    local prepared = DeepCopyTable(room)
    prepared.ChosenRewardType = candidate.rewardType
    prepared.ForceLootName = candidate.forceLoot
    prepared.RewardStoreName = candidate.store
    prepared.RewardOverrides = candidate.overrides and DeepCopyTable(candidate.overrides) or nil
    prepared.Encounter = nil
    prepared.OriginalChosenRewardType = nil; prepared.OriginalForceLootName = nil
    prepared.DeferReward = nil; prepared.NoReward = nil
    prepared.ForcedReward = nil; prepared.ForcedFirstReward = nil
    SetupRoomReward(CurrentRun, prepared, nil, { IgnoreForceLootName = true })
    local edit = snapshotReward(door, roomID, candidate.id, leaseToken)
    for _, field in ipairs(rewardFields) do room[field] = prepared[field] end
    edit.appliedSignature = rewardSignature(room)
    edits[door] = edit
    refreshDoor(door, room)
  end
  local function materializeRoute(door, edit)
    assert(edit == activeEdit(door) and edit.kind == "route", "hades.error.staleDoor")
    local routes = routeCandidatesWithDiagnostics(door)
    local candidates = routeRooms(routes and routes[edit.route])
    assert(candidates and #candidates > 0, "hades.error.worldUnavailable")
    local room = CreateRoom(GetRandomValue(candidates), {
      SkipChooseEncounter = true,
      SkipChooseReward = edit.reward ~= nil,
    })
    assert(type(room) == "table", "hades.error.outcomeUnknown")
    if type(edit.reward) == "table" then
      room.ChosenRewardType = edit.reward.rewardType
      room.ForceLootName = edit.reward.forceLoot
      room.RewardStoreName = edit.reward.store
      room.RewardOverrides = edit.reward.overrides and DeepCopyTable(edit.reward.overrides) or nil
      room.DeferReward = nil
      room.NoReward = nil
      room.ForcedReward = nil
      room.ForcedFirstReward = nil
      if type(SetupRoomReward) == "function" then
        SetupRoomReward(CurrentRun, room, nil, { IgnoreForceLootName = true })
      end
    end
    edits[door] = nil
    AssignRoomToExitDoor(door, room)
    return room
  end
  local api = {}
  function api.didAssignDoor(door, previous, room)
    if type(previous) == "table" and previous ~= room then
      occurrenceSelectedRooms[previous] = nil
    end
    local selected = occurrenceSelectedRooms[room]
    if selected then selected.door = door end
  end
  function api.install()
    for _, name in ipairs({ "IsSecretDoorEligible", "IsShrinePointDoorEligible", "IsChallengeSwitchEligible",
        "IsWellShopEligible", "IsSellTraitShopEligible", "IsFishingEligible" }) do
      local queryName = name
      hook(name, function(original)
        return function(...)
          if spawnContext then return queryName == spawnContext.query end
          if directBypassQuery ~= queryName and queryName == "IsSecretDoorEligible" then
            local run, room = ...
            local captured = type(room) == "table" and chaosRooms[room] or nil
            if captured and captured.run == CurrentRun and run == CurrentRun
                and room == CurrentRun.CurrentRoom and captured.hero == hero()
                and not room.ForceSecretDoor then
              if captured.probability == 0 then return false end
              if (captured.probability or 0) > 0 then
                if not hasEligibleSecretDestination() or #availableSecretPoints() == 0 then return false end
              end
            end
          end
          return original(...)
        end
      end)
    end
    hook("IsGameStateEligible", function(original)
      return function(...)
        local run, data, requirements = ...
        if spawnContext and spawnContext.challengeOptions and run == CurrentRun and requirements ~= nil
            and spawnContext.challengeOptions[data] and requirements == data.Requirements then
          return true
        end
        return original(...)
      end
    end)
    hook("GetIdsByType", function(original)
      return function(args, ...)
        local ids = original(args, ...)
        if spawnContext and args.Name == "ChallengeSwitchBase" then
          return freePedestals(spawnContext.room, ids)
        end
        return ids
      end
    end)
    hook("CreateRoom", function(original)
      return function(data, args, ...)
        local pending = occurrencePendingRoom
        local matching = pending and pending.run == CurrentRun and pending.hero == hero()
          and pending.sourceRoom == currentRoom()
          and (pending.chosen == data or type(pending.chosen) == "string"
            and type(data) == "table" and pending.chosen == data.Name)
        if matching then occurrencePendingRoom = nil end
        local previous = occurrenceGeneration
        occurrenceGeneration = {
          run = CurrentRun, hero = hero(), sourceRoom = currentRoom(),
          roomName = type(data) == "table" and data.Name or nil,
        }
        local fishingPct = type(CurrentRun) == "table" and type(data) == "table" and runtime.fishingChance or nil
        local chaosPct = type(CurrentRun) == "table" and type(data) == "table" and runtime.chaosGateChance or nil
        local overrides = type(args) == "table" and type(args.RoomOverrides) == "table" and args.RoomOverrides or nil
        local baseData = type(RoomData) == "table" and RoomData.BaseRoom or nil
        local origSecret = overrides and overrides.SecretSpawnChance
        if origSecret == nil and type(data) == "table" then origSecret = data.SecretSpawnChance end
        local origFishing = overrides and overrides.FishingPointChance
        if origFishing == nil and type(data) == "table" then origFishing = data.FishingPointChance end
        local baseSecret = origSecret ~= nil and origSecret or (baseData and baseData.SecretSpawnChance)
        local baseFishing = origFishing ~= nil and origFishing or (baseData and baseData.FishingPointChance)
        local applyChaos = chaosPct ~= nil and data.RoomSetName ~= "Secrets" and not data.UsePreviousRoomSet
          and (baseSecret == nil or baseSecret > 0)
        local applyFishing = fishingPct ~= nil and (baseFishing == nil or baseFishing > 0)
        local callArgs = args
        if applyChaos or applyFishing then
          callArgs = type(args) == "table" and copyTbl(args) or {}
          local callOverrides = type(callArgs.RoomOverrides) == "table" and copyTbl(callArgs.RoomOverrides) or {}
          local secretMult, fishingMult = 1, 1
          for _, mutator in pairs(type(GameState) == "table" and GameState.ActiveMutators or {}) do
            if type(mutator) == "table" then
              if finite(mutator.SecretSpawnChanceMultiplier) then secretMult = secretMult * mutator.SecretSpawnChanceMultiplier end
              if finite(mutator.FishingPointChanceMultiplier) then fishingMult = fishingMult * mutator.FishingPointChanceMultiplier end
            end
          end
          local fishingBonus = type(GetTotalHeroTraitValue) == "function" and (GetTotalHeroTraitValue("FishingPointChanceBonus") or 0) or 0
          if applyChaos and secretMult > 0 then
            callOverrides.SecretSpawnChance = (chaosPct == 0 and -1 or (chaosPct / 100)) / secretMult
          end
          if applyFishing and fishingMult > 0 then
            callOverrides.FishingPointChance = ((fishingPct == 0 and -1 or (fishingPct / 100)) - fishingBonus) / fishingMult
          end
          callArgs.RoomOverrides = callOverrides
        end
        local result = table.pack(pcall(original, data, callArgs, ...))
        if type(args) == "table" and type(callArgs) == "table" then
          args.RewardStoreName = callArgs.RewardStoreName
        end
        occurrenceGeneration = previous
        if not result[1] then error(result[2], 0) end
        if type(result[2]) == "table" then
          local created = result[2]
          if applyChaos then
            created.SecretSpawnChance = origSecret
            if chaosPct == 0 then created.SecretChanceSuccess = false end
          end
          if applyFishing then
            created.FishingPointChance = origFishing
            if fishingPct == 0 then created.FishingPointChanceSuccess = false end
          end
          if chaosPct ~= nil then
            chaosRooms[created] = { probability = chaosPct, run = CurrentRun, hero = hero() }
          end
          if matching then
            occurrenceSelectedRooms[created] = {
              run = pending.run, hero = pending.hero, sourceRoom = pending.sourceRoom,
              leaseToken = pending.leaseToken,
            }
          end
        end
        return table.unpack(result, 2, result.n)
      end
    end)
    hook("ChooseNextRoomData", function(original)
      return function(...)
        return occurrenceChoose("room", original, ...)
      end
    end)
    hook("IsRoomForced", function(original)
      return function(...)
        return occurrenceObserveForced("room", original, ...)
      end
    end)
    hook("ChooseEncounter", function(original)
      return function(run, room, ...)
        if not liveEncounterRoom(run, room) then return original(run, room, ...) end
        return occurrenceChoose("encounter", original, run, room, ...)
      end
    end)
    hook("IsEncounterForced", function(original)
      return function(...)
        return occurrenceObserveForced("encounter", original, ...)
      end
    end)
    hook("GetRandomValue", function(original)
      return function(...)
        return occurrenceRandom(original, ...)
      end
    end)
    hook("RecordEncounter", function(original)
      return function(run, encounter, ...)
        local request = validOccurrence()
        local target = request and request.target
        local token = request and request.leaseToken
        local definition = target and occurrenceTargets[target]
        local result = table.pack(original(run, encounter, ...))
        if run == CurrentRun and token and occurrenceEncounterMatches(definition, encounter) then
          consumeOccurrence(target, token)
        end
        return table.unpack(result, 1, result.n)
      end
    end)
    hook("LeaveRoom", function(original)
      return function(run, door, ...)
        local source = currentRoom()
        local edit = activeEdit(door)
        if edit and edit.kind == "route" then
          -- Native AttemptUseDoor can already have spent money or health. A
          -- failed late CreateRoom/Assign must therefore leave via the original
          -- game-generated destination instead of aborting the transition.
          -- Native RNG/creation counts are deliberately never rewound.
          local originalRoom = door.Room
          local graph = {}
          for _, field in ipairs({ "OfferedRewards", "ExitDoorRooms" }) do
            local map = type(source[field]) == "table" and source[field] or nil
            graph[field] = { existed = map ~= nil, owner = map,
              value = map and map[door.ObjectId] or nil }
          end
          local ok, err = pcall(function()
            assert(run == CurrentRun and edit.run == run and edit.sourceRoom == source,
              "hades.error.staleDoor")
            materializeRoute(door, edit)
          end)
          if not ok then
            door.Room = originalRoom
            for field, snapshot in pairs(graph) do
              local map = type(source[field]) == "table" and source[field] or nil
              if map == nil and snapshot.existed then
                map = snapshot.owner
                source[field] = map
              end
              if map ~= nil then
                map[door.ObjectId] = snapshot.value
                if not snapshot.existed and next(map) == nil then source[field] = nil end
              end
            end
            edits[door] = nil
            runtime.worldRouteFailure = tostring(err)
            if type(DebugPrint) == "function" then
              pcall(DebugPrint, { Text = "MGT Hades route fallback: " .. tostring(err) })
            end
          else
            runtime.worldRouteFailure = nil
          end
        end
        clearSourceEdits(source, door)
        local request = validOccurrence()
        local target = request and request.target
        local token = request and request.leaseToken
        local definition = target and occurrenceTargets[target]
        -- LeaveRoom retires OfferedExitDoors before ChooseEncounter and
        -- updates CurrentRoom afterwards. Bind only this exact destination.
        local destination = door.Room
        if request and run == CurrentRun then request.departureRoom = destination end
        local result = table.pack(pcall(original, run, door, ...))
        if request then request.departureRoom = nil end
        if not result[1] then error(result[2], 0) end
        if run == CurrentRun and token and run.CurrentRoom == destination
            and occurrenceRoomMatches(definition, destination) then
          consumeOccurrence(target, token)
        end
        if occurrencePendingRoom and occurrencePendingRoom.sourceRoom == source then
          occurrencePendingRoom = nil
        end
        for room, selected in pairs(occurrenceSelectedRooms) do
          if selected.sourceRoom == source then occurrenceSelectedRooms[room] = nil end
        end
        return table.unpack(result, 2, result.n)
      end
    end)
  end
  function api.clearPending()
    occurrenceRequest = nil
    occurrenceSelection = nil
    occurrenceGeneration = nil
    clearOccurrenceRoomSelections()
    local source = currentRoom()
    local unit = hero()
    local failure
    for door, edit in pairs(edits) do
      local owned = type(edit) == "table" and edit.run == CurrentRun
        and edit.hero == unit and edit.sourceRoom == source
      local valid = owned and activeEdit(door) == edit
      if valid then
        local ok, err = pcall(function()
          if edit.kind == "reward" then
            restoreReward(door, edit)
          elseif edit.kind == "route" then
            drawDoorPreview(door, door.Room)
          end
        end)
        if not ok and failure == nil then failure = err end
      end
      edits[door] = nil
    end
    if failure ~= nil then error(failure, 0) end
  end
  function api.observation()
    local room = currentRoom()
    if not room then return nil end
    local doors = array()
    for _, door in pairs(OfferedExitDoors or {}) do
      if ordinaryDoor(door) then
        local routeDiagnostics = {}
        local routes = routeCandidatesWithDiagnostics(door, routeDiagnostics)
        local edit = activeEdit(door)
        local targets = array()
        local rewardDiagnostics = {}
        for _, candidate in ipairs(rewardCandidatesWithDiagnostics(door, rewardDiagnostics)) do
          local target = {
            kind = "reward",
            id = candidate.id,
            enabled = candidate.enabled,
          }
          if candidate.reason then target.reason = candidate.reason end
          if candidate.warning then target.warning = candidate.warning end
          targets[#targets + 1] = target
        end
        local currentKind = routeKind(door.Room.Name)
        local currentListed = false
        for _, kind in ipairs(type(routes) == "table" and routeOrder or {}) do
          local bucket = routes[kind]
          if bucket ~= nil then
            local rooms = routeRooms(bucket)
            local enabled = type(rooms) == "table" and #rooms > 0
            local acceptsReward = kind == "combat" or kind == "miniboss"
            local target = {
              kind = "roomCategory",
              id = kind,
              enabled = enabled,
              acceptsReward = acceptsReward,
            }
            if not enabled then
              target.reason = bucket.probeErrors > 0 and "room_eligibility_probe_error" or "no_room_route"
            else
              local warning = routeWarning(bucket, door, routeDiagnostics)
              if warning then target.warning = warning end
            end
            targets[#targets + 1] = target
            if enabled and acceptsReward and (kind == currentKind or kind == door.Room.Name) then
              currentListed = true
            end
          end
        end
        if not currentListed then
          targets[#targets + 1] = {
            kind = "roomCategory",
            id = "current",
            enabled = true,
            acceptsReward = true,
          }
        end
        local lease
        if edit and edit.leaseToken then
          lease = {
            room = edit.room,
            reward = edit.rewardID,
            leaseToken = edit.leaseToken,
          }
        end
        doors[#doors + 1] = {
          id = doorId(door),
          doorToken = doorId(door),
          number = door.ObjectId,
          roomName = door.Room.Name or "",
          roomKind = currentKind or "",
          reward = door.Room.ForceLootName or door.Room.ChosenRewardType or "",
          rewardWarning = rewardDiagnostics.roomWarning,
          targets = targets,
          activeLease = lease,
        }
      end
    end
    table.sort(doors, function(a, b) return a.number < b.number end)
    local objects = array()
    local objectReasons = {}
    for _, kind in ipairs({ "trove", "well", "purge" }) do
      local owner, reason = inspectChamberObject(room, kind)
      if owner then
        objects[#objects + 1] = kind
      else
        objectReasons[kind] = reason
      end
    end
    local occurrenceList = array()
    for _, id in ipairs(occurrenceTargetOrder) do
      local definition = occurrenceTargets[id]
      occurrenceList[#occurrenceList + 1] = {
        id = id, kind = definition.kind, sourceId = definition.sourceId,
      }
    end
    local request = validOccurrence()
    local occurrence = request and {
      target = request.target, leaseToken = request.leaseToken,
    } or nil
    local fishOk, fishReason = inspectFishing(room)
    local chaosOk, chaosReason = inspectChaos(room)
    return {
      roomId = roomId(room), doors = doors,
      canFish = fishOk, fishingReason = fishReason,
      canChaos = chaosOk, chaosReason = chaosReason,
      objects = objects, objectReasons = objectReasons,
      occurrenceTargets = occurrenceList, occurrence = occurrence,
    }
  end
  function runtime.gain_resource(params)
    requireHero()
    assert(finite(params.amount) and params.amount >= 1 and params.amount <= 1000000
      and params.amount == math.floor(params.amount), "hades.error.invalidValue")
    local function count()
      if params.resource == "Money" then return CurrentRun.Money or 0 end
      return GameState.Resources[params.resource] or 0
    end
    local before
    if params.resource == "Money" then
      before = count()
      AddMoney(params.amount, trainerFlag)
    else
      local allowed = false
      for _, name in ipairs(resourceNames) do if name == params.resource then allowed = true end end
      assert(allowed, "hades.error.invalidValue")
      before = count()
      AddResource(params.resource, params.amount, trainerFlag)
    end
    -- The game's own effects (BlockMoney) and the trainer's locks can keep the
    -- count unchanged. Report what the game added, not what was asked for.
    local result = runtime.status()
    result.gained = count() - before
    return result
  end
  function runtime.spawn_reward(params)
    local unit = requireHero()
    local room = currentRoom()
    if room ~= nil or params.roomId ~= nil then
      requireRoom(params)
      -- Death can leave both the Hero and the room token intact until the House loads.
      assert(sceneName() == "run", "hades.error.worldUnavailable")
    else
      -- The House and the Courtyard have no run room: the reward is Hero-owned,
      -- with no room token, room-source eligibility or room resource multiplier.
      local scene = sceneName()
      assert(scene == "house" or scene == "courtyard", "hades.error.worldUnavailable")
    end
    local data = definition(params.reward)
    if data.kind == "loot" then
      if room ~= nil then
        local objectId = unit.ObjectId
        local eligible = rewardSourceEligible(data)
        -- The native eligibility callback can outlive the original scene.
        assert(hero() == unit and unit.ObjectId == objectId, "hades.error.staleTarget")
        requireRoom(params)
        assert(eligible and sceneName() == "run", "hades.error.worldUnavailable")
      end
      if params.reward == "WeaponUpgrade" then
        CreateWeaponLoot({ SpawnPoint = unit.ObjectId, OffsetX = 100 })
      elseif params.reward == "StackUpgrade" then
        CreateStackLoot({ SpawnPoint = unit.ObjectId, OffsetX = 100 })
      else
        GiveLoot({ ForceLootName = params.reward, SpawnPoint = unit.ObjectId, OffsetX = 100 })
      end
    else
      assert(ConsumableData[params.reward], "hades.error.worldUnavailable")
      local id = SpawnObstacle({ Name = params.reward, DestinationId = unit.ObjectId, Group = "Standing", OffsetX = 100 })
      local reward = CreateConsumableItem(id, params.reward, 0)
      if room ~= nil then ApplyConsumableItemResourceMultiplier(room, reward) end
      ExtractValues(unit, reward, reward)
      ActivatedObjects[id] = reward
    end
    return runtime.status()
  end
  function runtime.generate_fishing(params)
    local room = requireRoom(params)
    assert(canFish(room), "hades.error.worldUnavailable")
    local points = GetInactiveIdsByType({ Name = "FishingPoint" })
    room.ForceFishing = true
    UseHeroTraitsWithValue("ForceFishingPoint", true)
    room.FishingPointId = GetRandomValue(points)
    Activate({ Id = room.FishingPointId })
    CurrentRun.LastFishingPointDepth = GetRunDepth(CurrentRun)
    if CheckRoomExitsReady(room) then thread(FishingPointAvailablePresentation, room) end
    return runtime.status()
  end
  function runtime.generate_chaos_gate(params)
    local room = requireRoom(params)
    local points = availableSecretPoints()
    assert(canChaos(room, points), "hades.error.worldUnavailable")
    local data = ChooseNextRoomData(CurrentRun, { RoomDataSet = RoomSetData.Secrets })
    assert(data, "hades.error.worldUnavailable")
    local point = GetRandomValue(points)
    local door = DeepCopyTable(ObstacleData.SecretDoor)
    door.ObjectId = SpawnObstacle({ Name = "SecretDoor", Group = "FX_Terrain", DestinationId = point, AttachedTable = door })
    SetupObstacle(door)
    door.HealthCost = GetSecretDoorCost()
    local target = CreateRoom(data)
    AssignRoomToExitDoor(door, target)
    door.OnUsedPresentationFunctionName = "SecretDoorUsedPresentation"
    room.ForceSecretDoor = true
    UseHeroTraitsWithValue("ForceSecretDoor", true)
    CurrentRun.LastSecretDepth = GetRunDepth(CurrentRun)
    if CheckRoomExitsReady(room) then
      CreateDoorRewardPreview(door)
      thread(ExitDoorUnlockedPresentation, door)
      door.ReadyToUse = true
    end
    return runtime.status()
  end
  function runtime.generate_chamber_object(params)
    local room = requireRoom(params)
    local owner, refusal, challengeOptions = inspectChamberObject(room, params.object)
    assert(owner, refusal)
    spawnContext = { room = room, query = owner.query, challengeOptions = challengeOptions }
    local ok, result = pcall(HandleSecretSpawns, CurrentRun)
    spawnContext = nil
    if not ok then error("hades.error.outcomeUnknown: " .. tostring(result), 0) end
    local object = room[owner.field]
    assert(object, "hades.error.outcomeUnknown")
    if CheckRoomExitsReady(room) then
      object.ReadyToUse = true
      object.UseText = object.ChallengeAvailableUseText or object.AvailableUseText
      RefreshUseButton(object.ObjectId, object)
      local animation = object.UnlockedAnimationName
        or (params.object == "well" and "WellShopUnlocked" or "SellTraitShopUnlocked")
      SetAnimation({ Name = animation, DestinationId = object.ObjectId })
    end
    return runtime.status()
  end
  function runtime.apply_world_exit(params)
    local door = requireDoor(params)
    assert(activeEdit(door) == nil and type(params.requestId) == "string",
      "hades.error.staleDoor")
    local roomID, rewardID = params.room, params.reward
    assert(type(roomID) == "string" and roomID ~= "", "hades.error.invalidValue")
    local rewardCandidateObj = nil
    if rewardID ~= nil then
      assert(type(rewardID) == "string" and rewardID ~= "", "hades.error.invalidValue")
      rewardCandidateObj = rewardCandidate(door, rewardID)
      assert(rewardCandidateObj, "hades.error.worldUnavailable")
    end
    local leaseToken = "exit:" .. params.requestId
    if rewardCandidateObj ~= nil and (roomID == "current" or roomID == door.Room.Name
        or roomID == routeKind(door.Room.Name)) then
      applyRewardEdit(door, roomID, rewardCandidateObj, leaseToken)
    else
      assert(roomID ~= "current", "hades.error.invalidValue")
      local routes = routeCandidatesWithDiagnostics(door)
      local candidates = routeRooms(routes and routes[roomID])
      assert(candidates and #candidates > 0, "hades.error.worldUnavailable")
      reserveRoute(door, roomID, rewardCandidateObj, leaseToken)
    end
    return runtime.status()
  end
  function runtime.cancel_world_exit(params)
    local door = requireDoor(params)
    local edit = activeEdit(door)
    assert(edit and edit.leaseToken == params.leaseToken, "hades.error.staleDoor")
    if edit.kind == "reward" then
      restoreReward(door, edit)
    elseif edit.kind == "route" then
      drawDoorPreview(door, door.Room)
    end
    edits[door] = nil
    return runtime.status()
  end
  function runtime.apply_world_occurrence(params)
    requireRoom(params)
    assert(type(params.targetID) == "string" and occurrenceTargets[params.targetID],
      "hades.error.invalidValue")
    assert(validOccurrence() == nil and type(params.requestId) == "string",
      "hades.error.worldUnavailable")
    occurrenceRequest = {
      target = params.targetID,
      leaseToken = "occurrence:" .. params.requestId,
      run = CurrentRun,
      hero = requireHero(),
    }
    return runtime.status()
  end
  function runtime.cancel_world_occurrence(params)
    requireRoom(params)
    local request = validOccurrence()
    assert(request and request.leaseToken == params.leaseToken, "hades.error.staleTarget")
    occurrenceRequest = nil
    occurrenceSelection = nil
    clearOccurrenceRoomSelections()
    return runtime.status()
  end

  local function hasNativeSellMenu()
    return type(OpenSellTraitMenu) == "function" and type(thread) == "function" and type(IsScreenOpen) == "function"
  end

  function api.canOpenSellTraits()
    local unit = hero()
    if unit == nil or unit.IsDead == true or isHubScene() or currentRoom() == nil then
      return false
    end
    if not hasNativeSellMenu() then
      return false
    end
    if type(ActiveScreens) == "table" and next(ActiveScreens) ~= nil then
      return false
    end
    return not IsScreenOpen("SellTraitMenu")
  end
  function runtime.open_sell_traits()
    requireHero()
    assert(not isHubScene() and currentRoom() ~= nil, "hades.error.worldUnavailable")
    assert(hasNativeSellMenu(), "hades.error.sellDataUnavailable")
    local openMenu, isScreenOpen = OpenSellTraitMenu, IsScreenOpen
    if (type(ActiveScreens) == "table" and next(ActiveScreens) ~= nil) or isScreenOpen("SellTraitMenu") then
      error("hades.error.sellScreenBusy", 0)
    end
    local finished = false
    thread(function()
      openMenu()
      finished = true
    end)
    -- The native menu marks itself open before its first wait. If the flag is
    -- absent and the callback is still pending, the outcome is unknown.
    if not isScreenOpen("SellTraitMenu") then
      error(finished and "hades.error.sellScreenNotOpened" or "hades.error.outcomeUnknown", 0)
    end
    return runtime.status()
  end

  return api
end)()

local function escape(value)
  return '"' .. value:gsub('[%z\1-\31\\"]', function(character)
    if character == '"' then return '\\"' end
    if character == '\\' then return '\\\\' end
    return string.format('\\u%04x', string.byte(character))
  end) .. '"'
end
function runtime.json(value)
  local kind = type(value)
  if kind == "string" then return escape(value) end
  if kind == "boolean" then return tostring(value) end
  if kind == "number" then return finite(value) and string.format("%.17g", value) or "null" end
  if kind == "nil" then return "null" end
  assert(kind == "table", "hades.error.outcomeUnknown")
  local values = {}
  if getmetatable(value) == arrayType then
    for _, item in ipairs(value) do values[#values + 1] = runtime.json(item) end
    return "[" .. table.concat(values, ",") .. "]"
  end
  for key, item in pairs(value) do values[#values + 1] = escape(tostring(key)) .. ":" .. runtime.json(item) end
  table.sort(values)
  return "{" .. table.concat(values, ",") .. "}"
end
_G.MacGamingTrainerHades = runtime
installHooks()
return runtime
