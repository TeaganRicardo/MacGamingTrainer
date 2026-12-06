
import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
LUA = require_lua52('gathering probability room owner')

HARNESS = (Path(__file__).resolve().parent / 'fixtures/gathering_room_model.lua').read_text() + r'''set({ mining = 0 })
local result = CreateRoom({ Name = 'Zero', HasPickaxePoint = true }, {})
assert(not result.PickaxePointSuccess, 'controlled zero leaked through native inclusive draw==0')
print('gathering_probability_ok')
'''


def run(code):
    with tempfile.TemporaryDirectory(prefix='mgt-gathering-probability-') as temporary:
        harness = Path(temporary) / 'room.lua'
        harness.write_text(code)
        result = subprocess.run([LUA, str(harness), str(ROOT / 'Modules/hades2/backend/runtime/hades.lua'),
                                 str(RESIDENT_DISPATCH_CONTRACT)], text=True, capture_output=True, timeout=30)
        if result.returncode:
            print(result.stdout, result.stderr)
            raise SystemExit(result.returncode)
        assert 'gathering_probability_ok' in result.stdout


CASES = {'controlled_zero': HARNESS}
PREFIX = HARNESS.split('set({ mining = 0 })')[0]
CASES['all_boundaries_and_biome_cap_override'] = PREFIX + r'''
for family, definition in pairs(families) do
  for _, case in ipairs({ { 0, 0, false }, { 0, 100, true }, { 1, 100, true }, { .25, 25, true }, { .250001, 25, false } }) do
    draw, familiar, bonus = case[1], definition.tool or definition.data.ToolName, .2
    set({ [family] = case[2] })
    local room = { Name = family, [definition.has] = true }
    local before = draws
    assert(successful(CreateRoom(room, {}), family) == case[3], family .. ' conditional probability mismatch')
    assert(draws - before == (family == 'flora' and 2 or 1), 'native RNG trial count changed')
  end
  if definition.data then
    draw, familiar, bonus = 0, nil, 0
    set({ [family] = 100 })
    CurrentRun.BiomeHarvestPointsSeen[definition.data.HarvestPointName] = 1
    local room = { Name = family, [definition.has] = true }
    draw = .5
    assert(successful(CreateRoom(room, {}), family), 'biome cap blocked an explicit 100% roll')
    set({})
    draw = .1
    assert(not successful(CreateRoom(room, {}), family), 'Default ignored the native biome cap')
    set({ [family] = 100 })
    room[definition.data.RoomChanceName] = 0
    assert(not successful(CreateRoom(room, {}), family), 'structural room exclusion overwritten')
    CurrentRun.BiomeHarvestPointsSeen = {}
  end
end
print('gathering_probability_ok')
'''
CASES['default_forces_exclusions_arbitration_and_private_inputs'] = PREFIX + r'''
set({})
assert(CreateRoom == nativeCreate and GetHarvestPointSpawnChance == nativeChance, 'Native defaults installed a needless hook')
local default = { Name = 'Default', HasHarvestPoint = true, HasPickaxePoint = true, PickaxePointChance = 0 }
assert(CreateRoom(default, {}).PickaxePointSuccess == true, 'default changed native inclusive-zero behavior')
set({ flora = 0, mining = 0, digging = 0 })
local forced = { Name = 'Forced', HasHarvestPoint = true, HasPickaxePoint = true, HasShovelPoint = true,
 HarvestPointForceRequirements = {}, PickaxePointForceRequirements = {}, ShovelPointForceRequirements = {} }
local result = CreateRoom(forced, {})
assert(result.HarvestPointsAllowed == 1 and result.PickaxePointSuccess and result.ShovelPointSuccess, 'native force lost')
set({ flora = 100, mining = 100, digging = 100, shades = 100, fishing = 100 })
for family, definition in pairs(families) do
  local input = { Name = family, [definition.has] = true }
  CurrentRun.ActiveBounty = 'Bounty'; assert(not successful(CreateRoom(input, {}), family)); CurrentRun.ActiveBounty = nil
  CurrentRun.IsDreamRun = true; assert(not successful(CreateRoom(input, {}), family)); CurrentRun.IsDreamRun = nil
  local key = family == 'flora' and 'HarvestPointRequirements' or definition.data.HarvestPointName .. 'Requirements'
  input[key] = { allow = false }; assert(not successful(CreateRoom(input, {}), family))
end
local all = { Name = 'Arbitration', HasShovelPoint = true, HasPickaxePoint = true, HasExorcismPoint = true, HasFishingPoint = true, AllowOnlyOneToolHarvestableResource = true }
local result = CreateRoom(all, {}); local count = 0
for _, data in ipairs(tools) do if result[data.HarvestPointName .. 'Success'] then count = count + 1 end end
assert(count == 4, 'explicit rolls still competed for one slot')
set({ mining = 100 })
result = CreateRoom(all, {})
assert(result.PickaxePointSuccess and result.ShovelPointSuccess
  and not result.ExorcismPointSuccess and not result.FishingPointSuccess,
  'the explicit candidate displaced a Default candidate or disabled native arbitration')
set({})
result = CreateRoom(all, {})
assert(result.ShovelPointSuccess and not result.PickaxePointSuccess
  and not result.ExorcismPointSuccess and not result.FishingPointSuccess,
  'Default no longer uses native arbitration')
all.AllowOnlyOneToolHarvestableResource = false
set({ mining = 100, digging = 100, fishing = 100, shades = 100 })
result = CreateRoom(all, {})
assert(result.PickaxePointSuccess and result.ShovelPointSuccess
  and result.ExorcismPointSuccess and result.FishingPointSuccess,
  'explicit simple or complex pair did not coexist')
set({ flora = 100 })
familiar, bonus = 'ToolHarvest', .2
local input = { Name = 'Overrides', HasHarvestPoint = true, HarvestPointChances = { .3, .1 } }
local overrides = { HarvestPointChances = { .4, .2, .1 } }; local args = { RoomOverrides = overrides }
assert(CreateRoom(input, args).HarvestPointsAllowed == 3)
assert(input.HarvestPointChances[1] == .3 and overrides.HarvestPointChances[1] == .4 and args.RoomOverrides == overrides)
assert(CurrentRun.CurrentRoom.Name == 'Existing', 'room-generation owner changed authoritative current room')
for key in pairs(result) do assert(not tostring(key):find('Trainer') and key ~= 'probabilities') end
fault = true; assert(not pcall(CreateRoom, input, args)); fault = false
assert(GetHarvestPointSpawnChance(PickaxePointData, { Name = 'OutsideFrame' }) == .2, 'exception leaked private probability frame')
local foreign = function() return 'foreign' end; CreateRoom = foreign
M.dispatch('cleanup', {})
assert(CreateRoom == foreign and GetHarvestPointSpawnChance == nativeChance and RandomChance == nativeRandomChance,
  'cleanup overwrote a foreign hook or kept a gathering hook')
print('gathering_probability_ok')
'''
CASES['early_native_owner_and_args_output'] = PREFIX + r'''
set({ flora = 50 })
familiar = 'ToolHarvest'
local getterCalls = 0
GetTotalHeroTraitValue = function()
  getterCalls = getterCalls + 1
  assert(type(CurrentRun.Hero.Traits) == 'table', 'extra early familiar getter without native Hero traits')
  return .2
end
CurrentRun.Hero.Traits = nil
for _, input in ipairs({ { Name = 'NoHarvest' },
 { Name = 'Forced', HasHarvestPoint = true, HarvestPointForceRequirements = {} },
 { Name = 'Ineligible', HasHarvestPoint = true, HarvestPointRequirements = { allow = false } } }) do
  assert(pcall(CreateRoom, input, {}), 'controlled flora broke a native early-return owner')
end
CurrentRun.ActiveBounty = 'Bounty'; assert(pcall(CreateRoom, { Name = 'Bounty', HasHarvestPoint = true }, {})); CurrentRun.ActiveBounty = nil
CurrentRun.IsDreamRun = true; assert(pcall(CreateRoom, { Name = 'Dream', HasHarvestPoint = true }, {})); CurrentRun.IsDreamRun = nil
assert(getterCalls == 0)
CurrentRun.Hero.Traits = {}; familiar = nil
local args = { RoomOverrides = { HarvestPointChances = { .1 } } }
CreateRoom({ Name = 'Output', ForcedRewardStore = 'NativeStore', HasHarvestPoint = true }, args)
assert(args.RewardStoreName == 'NativeStore' and args.RoomOverrides.HarvestPointChances[1] == .1,
  'private args lost the native RewardStoreName output or rewrote overrides')
print('gathering_probability_ok')
'''
CASES['session_new_run_and_terminal_native_pass'] = PREFIX + r'''
set({ mining = 0 })
local oldRun = CurrentRun
CurrentRun = { Hero = { Traits = {} }, BiomeHarvestPointsSeen = {} }
assert(not CreateRoom({ Name = 'FirstNewRun', HasPickaxePoint = true }, {}).PickaxePointSuccess, 'first room lost accepted durable probability')
assert(M.run == oldRun, 'room hook adopted a run without synchronization')
local ownedSession = SessionState
SessionState = {}
assert(CreateRoom({ Name = 'ForeignSession', HasPickaxePoint = true }, {}).PickaxePointSuccess, 'foreign session was controlled')
SessionState = ownedSession
M.terminalActionUnknown = true
assert(CreateRoom({ Name = 'Unknown', HasPickaxePoint = true }, {}).PickaxePointSuccess, 'unknown action still controlled new room')
assert(M.run == oldRun, 'unknown action adopted another run')
print('gathering_probability_ok')
'''
CASES['native_random_eligibility_decides_once'] = PREFIX + r'''
local eligibilityChecks = 0
IsGameStateEligible = function(_, requirements)
 eligibilityChecks = eligibilityChecks + 1
 if requirements and requirements.ChanceToPlay then return RandomChance(requirements.ChanceToPlay) end
 return not requirements or requirements.allow ~= false
end
set({ flora = 50 }); familiar, bonus, draw = 'ToolHarvest', .2, .4
local before = draws
local room = CreateRoom({ Name = 'NativeRandomRequirements', HasHarvestPoint = true, HarvestPointRequirements = { ChanceToPlay = .5 } }, {})
assert(room.HarvestPointsAllowed == 2 and eligibilityChecks == 1, 'Flora evaluated native random eligibility twice')
assert(draws - before == 3, 'probability override added a native eligibility RNG draw')
print('gathering_probability_ok')
'''
CASES['frequency_requirements_use_room_local_copies'] = PREFIX + r'''
local function eligible(room, requirements)
  if not requirements then return true end
  if requirements.ChanceToPlay and not RandomChance(requirements.ChanceToPlay) then return false end
  for _, rule in ipairs(requirements) do
    if rule.SumPrevRooms and CurrentRun.CurrentRoom[rule.Path[1]] > rule.Value then return false end
    if rule.requiresUnlock and not room.unlocked then return false end
  end
  if requirements.OrRequirements then
    for _, branch in ipairs(requirements.OrRequirements) do
      if eligible(room, branch) then return true end
    end
    return false
  end
  return requirements.allow ~= false
end
IsGameStateEligible = eligible
CurrentRun.CurrentRoom.NumFishingPoints = 1
CurrentRun.CurrentRoom.NumExorcismPoints = 1
local requirements = {
  { requiresUnlock = true },
  { SumPrevRooms = 5, Path = { 'NumFishingPoints' }, Comparison = '<=', Value = 0 },
  OrRequirements = {
    { allow = false },
    { ChanceToPlay = .5, { SumPrevRooms = 2, Path = { 'NumExorcismPoints' }, Comparison = '<=', Value = 0 } },
  },
}
FishingData.DefaultGameStateRequirements = requirements
local data = { Name = 'RestrictedFishing', HasFishingPoint = true, unlocked = true }
draw = .8
set({ fishing = 100 })
local before = draws
local room = CreateRoom(data, {})
assert(room.FishingPointSuccess and draws - before == 1, 'regional frequency checks defeated the explicit probability')
assert(room.FishingPointRequirements == nil and requirements.OrRequirements[2].ChanceToPlay == .5,
  'filtered eligibility leaked into room data')
local args = { RoomOverrides = { FishingPointRequirements = requirements, unlocked = false } }
assert(not CreateRoom(data, args).FishingPointSuccess, 'explicit probability waived a hard requirement')
args.RoomOverrides.unlocked = true
room = CreateRoom(data, args)
assert(room.FishingPointSuccess and room.FishingPointRequirements.OrRequirements[2].ChanceToPlay == .5)
assert(#requirements == 2 and #requirements.OrRequirements[2] == 1, 'original requirements were modified')
set({})
assert(not CreateRoom(data, {}).FishingPointSuccess, 'Default waived the native frequency checks')
print('gathering_probability_ok')
'''
for code in CASES.values():
    run(code)
print('hades2_gathering_probability_ok')
