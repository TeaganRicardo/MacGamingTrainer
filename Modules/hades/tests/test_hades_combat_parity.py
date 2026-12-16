"""Source-shaped combat, reroll permission and selected effect lifecycle journeys."""

import ast
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tests'))
sys.path.insert(0, str(ROOT / 'Backend'))
from lua_runtime_support import require_lua52
from core.adapter import AdapterError
from games.hades.adapter import HadesAdapter
from games.hades.preferences import HadesPreferenceStore
from games.hades.schema import DEFAULT_PREFERENCES

# Reuse the native-shaped engine fixture without importing/executing its tests.
module = ast.parse((ROOT / 'Modules/hades/tests/test_hades_runtime.py').read_text())
fixture = next(ast.literal_eval(node.value) for node in module.body
               if isinstance(node, ast.Assign) and any(
                   isinstance(target, ast.Name) and target.id == 'harness' for target in node.targets))
fixture = fixture.split('\nlocal runtime = assert(load(SOURCE))()', 1)[0]
journey = r'''
local ammo = { RangedWeapon = 0, GunWeapon = 0 }
local ammoCalls = 0
CurrentRun.Hero.Weapons.RangedWeapon = true
CurrentRun.Hero.Weapons.GunWeapon = true
CurrentRun.CurrentRoom.LoadedAmmo = 2
CurrentRun.CurrentRoom.ValidVolleys = { native = true }
CurrentRun.Hero.StoredAmmo = { native = true }
function RunWeaponMethod(args)
  assert(args.Id == CurrentRun.Hero.ObjectId and args.Method == "RefillAmmo")
  ammoCalls = ammoCalls + 1
  ammo[args.Weapon] = 3
end
function UpdateAmmoUI(args) updates.castAmmo = args and args.Ammo or ammo.RangedWeapon end
function UpdateGunUI(args) updates.gunAmmo = args and args.Ammo or ammo.GunWeapon end
function AddIncomingDamageModifier(unit, modifier)
  unit.IncomingDamageModifiers = unit.IncomingDamageModifiers or {}
  table.insert(unit.IncomingDamageModifiers, modifier)
end
function Damage(victim, args)
  victim.Health = math.max(args.MinHealth or 0, victim.Health - args.DamageAmount)
  updates.damageRecorded = args.DamageAmount
end
function IncrementTraitCooldown(trait, increment)
  trait.CurrentCooldown = math.min(trait.CurrentCooldown + increment, trait.RoomCooldown or trait.TimeCooldown)
  if trait.ReactivateFunction then updates.reactivated = trait.Name end
end
local selected = { RerollMetaUpgrade = false, RerollPanelMetaUpgrade = false }
function IsMetaUpgradeSelected(name) return selected[name] or false end
function CreateBoonLootButtons(loot)
  local allowed = IsMetaUpgradeSelected("RerollPanelMetaUpgrade") and not loot.BlockReroll
  if loot.fail then error("native menu failure") end
  return allowed
end
-- StoreScripts.lua:724 and SellTraitScripts.lua:294 query inside an if.
-- A tail-call return would erase the native owner frame in Lua 5.2.
function CreateStoreButtons()
  if IsMetaUpgradeSelected("RerollPanelMetaUpgrade") then return true end
  return false
end
function CreateSellButtons()
  if IsMetaUpgradeSelected("RerollPanelMetaUpgrade") then return true end
  return false
end
function RefreshUseButton(id, door) updates.door = door.CanBeRerolled end
function AssignRoomToExitDoor(door, room)
  door.Room = room
  if door.AllowReroll and not room.NoReroll and not room.Special and room.ChosenRewardType ~= "Shop"
      and IsMetaUpgradeSelected("RerollMetaUpgrade") then door.CanBeRerolled = true end
end
local runtime = assert(load(SOURCE))()
local unit = CurrentRun.Hero
runtime.set_feature("fullHealth", true)
assert(unit.Health == unit.MaxHealth and runtime.status().activeFeatures.fullHealth)
local args = { DamageAmount = 1000, MinHealth = 0 }
Damage(unit, args)
assert(unit.Health == unit.MaxHealth and updates.damageRecorded == 1000 and args.MinHealth == 0)
local enemy = { Health = 20 }
Damage(enemy, { DamageAmount = 5 })
assert(enemy.Health == 15, "life lock leaked to another unit")
runtime.set_feature("fullHealth", false)
Damage(unit, { DamageAmount = 10 })
assert(unit.Health == unit.MaxHealth - 10)
unit.IncomingDamageModifiers = { { Name = "NativeProtection", GlobalMultiplier = 0.7 } }
runtime.set_feature("incomingDamageMultiplier", 0.2)
assert(#unit.IncomingDamageModifiers == 2 and unit.IncomingDamageModifiers[2].GlobalMultiplier == 0.2)
Save()
assert(#savedState.run.Hero.IncomingDamageModifiers == 1 and #unit.IncomingDamageModifiers == 2,
  "temporary damage projection entered native save or was lost after saving")
runtime.set_feature("incomingDamageMultiplier", 1)
assert(unit.IncomingDamageModifiers[2] == nil and unit.IncomingDamageModifiers[1].Name == "NativeProtection")
runtime.set_feature("infiniteAmmo", true)
ammo.RangedWeapon, ammo.GunWeapon = 0, 0
UpdateAmmoUI({ Ammo = 0 }); UpdateGunUI({ Ammo = 0 })
assert(updates.castAmmo == 3 and updates.gunAmmo == 3)
assert(CurrentRun.CurrentRoom.LoadedAmmo == 2 and CurrentRun.CurrentRoom.ValidVolleys.native
  and unit.StoredAmmo.native, "ammo refill erased native projectile/load bookkeeping")
runtime.set_feature("infiniteAmmo", false)
local calls = ammoCalls
ammo.RangedWeapon = 0
UpdateAmmoUI({ Ammo = 0 })
assert(ammoCalls == calls and updates.castAmmo == 0)

assert(not CreateBoonLootButtons({}), "default boon permission ignored native Mirror selection")
assert(not CreateStoreButtons(), "default store permission ignored native Mirror selection")
assert(not CreateSellButtons(), "default purge permission ignored native Mirror selection")
assert(not IsMetaUpgradeSelected("RerollPanelMetaUpgrade"))
selected.RerollPanelMetaUpgrade = true
assert(CreateBoonLootButtons({}), "native boon permission was lost")
assert(CreateStoreButtons(), "native store permission was lost")
assert(CreateSellButtons(), "native purge permission was lost")
selected.RerollPanelMetaUpgrade = false
runtime.set_feature("forceRerolls", true)
assert(CreateBoonLootButtons({}), "forced boon permission was not visible to its native owner")
assert(CreateStoreButtons(), "forced store permission was not visible to its native owner")
assert(CreateSellButtons(), "forced purge permission was not visible to its native owner")
assert(not CreateBoonLootButtons({ BlockReroll = true }))
assert(not IsMetaUpgradeSelected("RerollPanelMetaUpgrade"), "permission changed Mirror selection")
local ok = pcall(CreateBoonLootButtons, { fail = true })
assert(not ok and not IsMetaUpgradeSelected("RerollPanelMetaUpgrade"), "native failure leaked permission")
local door = { ObjectId = 70, AllowReroll = true }
local room = { ChosenRewardType = "Boon" }
AssignRoomToExitDoor(door, room)
assert(door.CanBeRerolled)
local blocked = { ObjectId = 71, AllowReroll = true }
AssignRoomToExitDoor(blocked, { NoReroll = true })
assert(not blocked.CanBeRerolled)
Save()
assert(door.CanBeRerolled and not selected.RerollMetaUpgrade)
runtime.set_feature("forceRerolls", false)
assert(not door.CanBeRerolled and not CreateBoonLootButtons({}), "disable retained forced permissions")
assert(not CreateStoreButtons() and not CreateSellButtons(), "disable retained forced panel permissions")
runtime.set_feature("forceRerolls", true)
AssignRoomToExitDoor(door, room)
local replacement = { ChosenRewardType = "Boon" }
door.CanBeRerolled = false
AssignRoomToExitDoor(door, replacement)
assert(door.CanBeRerolled)
runtime.disable_all()
assert(not door.CanBeRerolled and door.Room == replacement, "door cleanup restored an old target")
selected.RerollMetaUpgrade = true
selected.RerollPanelMetaUpgrade = true
AssignRoomToExitDoor(door, room)
runtime.set_feature("forceRerolls", true)
runtime.disable_all()
assert(door.CanBeRerolled, "disable removed native Mirror permission")
assert(CreateBoonLootButtons({}) and CreateStoreButtons() and CreateSellButtons(),
  "disable removed native Mirror panel permissions")
assert(IsMetaUpgradeSelected("RerollPanelMetaUpgrade"), "disable changed native Mirror selection")
selected.RerollPanelMetaUpgrade = false

TraitData.NativeCurse = { Name = "NativeCurse", RemainingUses = 3, UsesAsEncounters = true }
LootData.TrialUpgrade.PermanentTraits = { "ChaosTrait" }
LootData.TrialUpgrade.TemporaryTraits = { "NativeCurse" }
runtime.add_chaos_pair("ChaosTrait", "NativeCurse", "Epic", 4)
local curse = runtime.status().traits[1]
assert(curse.curse == "NativeCurse" and curse.blessing == "ChaosTrait"
  and curse.remainingUses == 4 and curse.canExpire and curse.canSetUses)
runtime.set_trait_uses(curse.instanceId, 2)
assert(runtime.status().traits[1].remainingUses == 2 and updates.trait == 2)
-- Losing the room or actor must not turn an old selection into a fresh edit.
local room, identical = CurrentRun.CurrentRoom, AreTraitsIdentical
local function queueUses(id, row, uses)
  _threads = {}
  local pending = runtime.submit_trait_command(id, "set_trait_uses", table.pack(row.instanceId, uses))
  assert(pending.state == "pending" and #_threads == 1)
  return _threads[1].thread
end
for _, uses in ipairs({ 4, 0 }) do
  local function edit() runtime.set_trait_uses(curse.instanceId, uses) end
  CurrentRun.CurrentRoom = nil
  assert(runtime.status().status == "waiting")
  expectError("staleTarget", edit)
  CurrentRun.CurrentRoom = room

  local id = "dying-" .. uses
  local task = queueUses(id, curse, uses)
  unit.IsDead = true
  assert(coroutine.resume(task))
  local refused = runtime.trait_command_result(id)
  assert(refused.state == "error" and not refused.mutationStarted and refused.error:find("staleTarget"))
  assert(#unit.Traits == 1 and unit.Traits[1].RemainingUses == 2)
  unit.IsDead = nil
end

-- Even a synchronous tray close can invalidate the exact room, Hero or use
-- field. The old curse must not grant a blessing on the replacement Hero.
local function interruptedClose(reason, change)
  ScreenAnchors = { TraitTrayScreen = { CanClose = true } }
  function CloseAdvancedTooltipScreen()
    ScreenAnchors.TraitTrayScreen = nil
    change()
  end
  expectError(reason, function() runtime.set_trait_uses(curse.instanceId, 0) end)
  assert(#unit.Traits == 1 and unit.Traits[1].Name == "NativeCurse")
end
interruptedClose("staleTarget", function()
  CurrentRun.Hero = copy(unit)
  CurrentRun.Hero.Traits = {}
end)
assert(#CurrentRun.Hero.Traits == 0)
CurrentRun.Hero = unit
interruptedClose("staleTarget", function() CurrentRun.CurrentRoom = copy(room) end)
CurrentRun.CurrentRoom = room
interruptedClose("staleTrait", function() unit.Traits[1].RemainingUses = nil end)
unit.Traits[1].RemainingUses = 2
local expiration = unit.Traits[1].OnExpire
local grant = expiration.TraitData
interruptedClose("staleTrait", function() expiration.TraitData = { Name = "PoseidonTrait" } end)
expiration.TraitData = grant
interruptedClose("staleTrait", function() grant.Name = "PoseidonTrait" end)
grant.Name = "ChaosTrait"
interruptedClose("staleTrait", function() grant.LastCurseName = "OtherCurse" end)
grant.LastCurseName = "NativeCurse"
runtime.expire_trait(curse.instanceId)
local blessing = runtime.status().traits[1]
assert(blessing.name == "ChaosTrait" and blessing.rarity == "Epic" and blessing.canEdit)
expectError("staleTrait", function() runtime.expire_trait(curse.instanceId) end)
runtime.remove_trait(blessing.instanceId)
runtime.add_chaos_pair("ChaosTrait", "NativeCurse", "Rare", 3)
runtime.remove_trait(runtime.status().traits[1].instanceId)
assert(#unit.Traits == 0, "cancel granted the pending blessing")
local first = { Name = "TemporaryTrait", Id = "native-a", RemainingUses = 3 }
local second = { Name = "TemporaryTrait", Id = "native-b", RemainingUses = 2 }
unit.Traits = { first, second }
local effect = runtime.status().traits[1]
for _, uses in ipairs({ 4, 0 }) do
  function AreTraitsIdentical(a, b)
    CurrentRun.Hero = copy(unit)
    CurrentRun.Hero.Traits = {}
    return identical(a, b)
  end
  expectError("staleTarget", function() runtime.set_trait_uses(effect.instanceId, uses) end)
  AreTraitsIdentical = identical
  assert(#CurrentRun.Hero.Traits == 0 and #unit.Traits == 2 and first.RemainingUses == 3 and second.RemainingUses == 2)
  CurrentRun.Hero = unit
end
-- IsDead persists throughout the playable House and Courtyard.
unit.IsDead = true
for _, name in ipairs({ "DeathArea", "RoomPreRun" }) do
  CurrentDeathAreaRoom = { Name = name }
  runtime.set_trait_uses(effect.instanceId, 4)
  assert(first.RemainingUses == 4 and second.RemainingUses == 2)
end
CurrentDeathAreaRoom = nil
unit.IsDead = nil
runtime.set_trait_uses(effect.instanceId, 5)
assert(first.RemainingUses == 5 and second.RemainingUses == 2)
runtime.remove_trait(effect.instanceId)
assert(#unit.Traits == 1 and unit.Traits[1] == second, "selected temporary effect removal crossed owners")
runtime.set_trait_uses(runtime.status().traits[1].instanceId, 0)
assert(#unit.Traits == 0)
TraitData.NativeCharge = { Name = "NativeCharge", Uses = 1, RoomCooldown = 3 }
local charged = { Name = "NativeCharge", Uses = 0, CurrentCooldown = 0, RoomCooldown = 3,
  ReactivateFunction = "NativeReactivate" }
unit.Traits = { charged }
effect = runtime.status().traits[1]
assert(effect.canSetUses and effect.canRefresh and not effect.canExpire and effect.remainingUses == 0)
runtime.set_trait_uses(effect.instanceId, 2)
assert(charged.Uses == 2)
runtime.set_trait_uses(effect.instanceId, 0)
assert(#unit.Traits == 1 and charged.Uses == 0, "zero native Uses removed the equipped effect")
runtime.refresh_trait(effect.instanceId)
assert(charged.CurrentCooldown == 3 and updates.reactivated == "NativeCharge")
runtime.remove_trait(effect.instanceId)

runtime.add_trait("ReincarnationTrait", "Rare", 1)
local equipped = runtime.status().traits[1]
assert(equipped.canEdit and equipped.canRemove)
runtime.update_trait(equipped.instanceId, "Epic", 1)
assert(GameState.KeepsakeChambers.ReincarnationTrait == 75)
runtime.remove_trait(runtime.status().traits[1].instanceId)
assert(GameState.LastAwardTrait == nil and GameState.KeepsakeChambers.ReincarnationTrait == 75)
assert(unit.MaxLastStands == 1 and #unit.LastStands == 1, "unequip lost native revival ownership")
-- Native teardown can yield and has its own effects. Even if no trait changed,
-- a failed continuation must not be reclassified as safe to replay.
runtime.add_chaos_pair("ChaosTrait", "NativeCurse", "Epic", 2)
curse = runtime.status().traits[1]
ScreenAnchors.TraitTrayScreen = { CanClose = true }
function CloseAdvancedTooltipScreen()
  coroutine.yield(0.2)
  ScreenAnchors.TraitTrayScreen = nil
end
local closing = queueUses("closing", curse, 0)
assert(coroutine.resume(closing) and runtime.trait_command_result("closing").state == "running")
unit.HandlingDeath = true
assert(coroutine.resume(closing))
local refused = runtime.trait_command_result("closing")
assert(refused.state == "error" and refused.mutationStarted and refused.error:find("staleTarget"))
assert(#unit.Traits == 1 and unit.Traits[1].Name == "NativeCurse" and unit.Traits[1].RemainingUses == 2)
unit.HandlingDeath = nil
local function resubmit(id)
  return runtime.submit_trait_command(id, "set_trait_uses", table.pack(curse.instanceId, 0))
end
assert(resubmit("closing").state == "error" and #_threads == 1)
expectError("restartRequired", function() resubmit("fresh") end)
-- ShoutScripts.lua:1-17 requires an AddShout trait before meter edits apply.
-- The shared fixture represents that native eligibility with hasCall.
unit.hasCall, unit.SuperActive, unit.SuperMeter = nil, false, 10
local gauge = runtime.set_value("godGauge", 50)
assert(unit.SuperMeter == 10 and gauge.godGauge == 10, "a direct edit fabricated an unavailable Aid")
runtime.set_feature("fullGodGauge", true)
assert(unit.SuperMeter == 10 and runtime.status().features.fullGodGauge
  and not runtime.status().activeFeatures.fullGodGauge, "unavailable Aid intent was not dormant")
-- The resident reports why the intent is inactive: it waits for an Aid.
assert(runtime.status().dormantFeatures.fullGodGauge, "unavailable Aid intent was not observed as dormant")
unit.hasCall = true
runtime.configure({ fullGodGauge = true })
assert(unit.SuperMeter == 100 and runtime.status().activeFeatures.fullGodGauge,
  "reconciling eligible Aid intent did not fill the native meter")
assert(not runtime.status().dormantFeatures.fullGodGauge, "an active Aid intent stayed dormant")
unit.SuperActive = true
assert(not runtime.status().activeFeatures.fullGodGauge and runtime.status().dormantFeatures.fullGodGauge,
  "an Aid in use was not observed as the gauge intent's dormant environment")
unit.SuperActive = false
runtime.set_feature("fullGodGauge", false)
gauge = runtime.set_value("godGauge", 50)
assert(unit.SuperMeter == 50 and gauge.godGauge == 50 and updates.gauge == 50)
runtime.set_value("godGauge", 20)
assert(unit.SuperMeter == 20, "direct meter reduction was lost")
unit.superCap = 25
runtime.set_value("godGauge", 50)
assert(unit.SuperMeter == 25, "direct meter edit discarded the native Aid cap")
unit.superCap = nil
expectError("invalidValue", function() runtime.set_value("godGauge", 101) end)
runtime.set_feature("fullGodGauge", true)
gauge = runtime.set_value("godGauge", 50)
assert(unit.SuperMeter == 100 and gauge.features.fullGodGauge and gauge.activeFeatures.fullGodGauge,
  "a direct edit removed durable full-gauge intent")
unit.SuperActive = true
expectError("invalidValue", function() runtime.set_value("godGauge", 50) end)
assert(unit.SuperMeter == 100, "rejected active-Aid edit mutated its meter")
unit.SuperActive = false
runtime.disable_all()
runtime.set_value("godGauge", 50)
assert(unit.SuperMeter == 50 and not runtime.status().features.fullGodGauge,
  "disable retained full-gauge intent")
CurrentRun = nil
runtime.configure({ fullHealth = true, forceRerolls = true, infiniteAmmo = true })
local dormant = runtime.status()
assert(dormant.features.fullHealth and not dormant.activeFeatures.fullHealth and not dormant.heroReady)
assert(dormant.dormantFeatures.fullHealth and dormant.dormantFeatures.infiniteAmmo
  and not dormant.dormantFeatures.invincibility, "heroless intent was not observed as dormant, or off intent was")
runtime.disable_all()
assert(not runtime.status().features.fullHealth and not runtime.status().features.infiniteAmmo
  and not runtime.status().features.forceRerolls, "disable retained dormant combat intent")
print("hades_combat_parity_journeys_ok")
'''
source = (ROOT / 'Modules/hades/backend/runtime.lua').read_text()
# The whole resident Lua grows as game-owned features are integrated.
# -e passes it through execve's bounded argv; stdin runs the same fixture
# without conflating script length with a native contract failure.
result = subprocess.run([require_lua52('Hades combat parity'), '-'],
                        input='local SOURCE=' + json.dumps(source) + '\n' + fixture + journey,
                        capture_output=True, text=True)
assert result.returncode == 0, result.stdout + '\n' + result.stderr
print(result.stdout.strip())

for params in ({'blessing': 'ChaosBlessingMeleeTrait', 'curse': 'ChaosCurseNoMoneyTrait',
                'rarity': 'Rare', 'encounters': 3},):
    assert HadesAdapter._mutation_params('add_chaos_pair', params) == params
for command, params in (
    ('add_chaos_pair', {'blessing': 'ZeusWeaponTrait', 'curse': 'ChaosCurseNoMoneyTrait', 'rarity': 'Rare', 'encounters': 3}),
    ('add_trait', {'trait': 'ChaosCurseNoMoneyTrait', 'rarity': 'Common', 'level': 1}),
    ('set_trait_uses', {'instanceId': 'effect:1', 'uses': -1}),
):
    try:
        HadesAdapter._mutation_params(command, params)
    except AdapterError:
        pass
    else:
        raise AssertionError((command, params))
with tempfile.TemporaryDirectory(prefix='hades-combat-preferences-') as directory:
    store = HadesPreferenceStore(Path(directory) / 'preferences.json')
    historical = {
        {'infiniteHealth': 'fullHealth', 'infiniteMoney': 'moneyNoDecrease',
         'infiniteRerolls': 'rerollsNoDecrease', 'forceEnableRerolls': 'forceRerolls'}.get(name, name): value
        for name, value in DEFAULT_PREFERENCES.items()
        if name not in {'infiniteHealth', 'infiniteAmmo', 'forceEnableRerolls',
                        'incomingDamageMultiplier', 'boonRarityTarget',
                        'boonForceLegendary', 'boonForceDuo',
                        'fishingChance', 'chaosGateChance',
                        'healthLock', 'moneyLock', 'rerollsLock',
                        'autoFishing', 'freezeTightDeadline', 'moneyMultiplierEnabled', 'resourceMultiplierEnabled',
                        'moneyMultiplier', 'resourceMultiplier', 'resourceLocks'}
    }
    store.path.write_text(json.dumps({'schemaVersion': 1, 'features': historical}))
    assert store.load() == DEFAULT_PREFERENCES
    historical['unexpectedSetting'] = False
    store.path.write_text(json.dumps({'schemaVersion': 1, 'features': historical}))
    try:
        store.load()
    except AdapterError as error:
        assert error.code == 'preferences_failed'
    else:
        raise AssertionError('unknown preference field was silently accepted')
print('hades_combat_parity_contracts_ok')
