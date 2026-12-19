"""Hades I trove eligibility and native pre/post-effect Lua outcomes."""

from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tests'))

from hades_native_lua_fixture import lua_literal, resident_asset, world_definitions
from lua_runtime_support import require_lua52

lua = require_lua52('Hades trove eligibility regression')
harness = r'''
local handleSecretSpawnCalls = 0
local forceNilSpawn = false
local forceRaiseUnsupported = false
local function clone(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for k, v in pairs(value) do result[k] = clone(v) end
  return result
end
DeepCopyTable = clone
SaveIgnores = {}
GameState = { Resources = {}, LifetimeResourcesGained = {}, Cosmetics = {} }
CurrentRun = {
  Hero = { ObjectId = 10, Health = 50, MaxHealth = 50, Traits = {} },
  Money = 0,
  BiomeDepthCache = 1,
  RoomCreations = {},
  CurrentRoom = {
    Name = "A_Combat01",
    RoomSetName = "Tartarus",
    ChallengeEncounterName = "TimeChallengeTartarus",
    ChallengeChanceSuccess = false,
  },
}
RoomSetData = { Tartarus = {} }
EncounterSets = {
  ChallengeOptions = { "MoneyChallengeSwitch" },
}
ObstacleData = {
  MoneyChallengeSwitch = {
    Name = "MoneyChallengeSwitch",
    UnlockedAnimationName = "TroveReady",
    ChallengeAvailableUseText = "UseTrove",
    Requirements = { RequiredCosmetics = { "ChallengeSwitches1" } },
  },
}
EncounterData = {
  TimeChallengeTartarus = { Name = "TimeChallengeTartarus" },
}
function IsGameStateEligible(run, source, requirements)
  local req = requirements or source
  if type(req) ~= "table" then return true end
  if req.RequiredCosmetics then
    for _, name in ipairs(req.RequiredCosmetics) do
      if not (GameState.Cosmetics and GameState.Cosmetics[name]) then return false end
    end
  end
  return true
end
function ChooseChallengeEncounter(room)
  assert(room.ChallengeEncounterName and EncounterData[room.ChallengeEncounterName])
  return clone(EncounterData[room.ChallengeEncounterName])
end
function IsChallengeSwitchEligible() return false end
function IsWellShopEligible() return false end
function IsSellTraitShopEligible() return false end
function IsSecretDoorEligible() return false end
function IsShrinePointDoorEligible() return false end
function IsFishingEligible() return false end
function HasHeroTraitValue() return false end
function UseHeroTraitsWithValue() end
function CheckRoomExitsReady() return true end
function RefreshUseButton() end
function SetAnimation() end
OfferedExitDoors = {}
function GetIdsByType(args)
  if args.Name == "ChallengeSwitchBase" then return CurrentRun.CurrentRoom._pedestals or { 801 } end
  return {}
end
function GetInactiveIdsByType() return {} end
function GetRandomValue(values) return values[1] end
function HandleSecretSpawns(run)
  handleSecretSpawnCalls = handleSecretSpawnCalls + 1
  local room = run.CurrentRoom
  local points = GetIdsByType({ Name = "ChallengeSwitchBase" })
  if #points > 0 and IsChallengeSwitchEligible(run, #points) then
    room.ForceChallengeSwitch = true
    if forceRaiseUnsupported then error("hades.error.unsupportedRuntime") end
    local options = {}
    for _, name in pairs(EncounterSets.ChallengeOptions) do
      local data = ObstacleData[name]
      if data.Requirements == nil or IsGameStateEligible(CurrentRun, data, data.Requirements) then
        options[#options + 1] = name
      end
    end
    if #options > 0 and not forceNilSpawn then
      local encounter = ChooseChallengeEncounter(room)
      room.ChallengeEncounter = encounter
      room.ChallengeSwitch = clone(ObstacleData[options[1]])
      room.ChallengeSwitch.ObjectId = points[1]
    end
  end
end

local runtime = assert(loadfile(RUNTIME))()
runtime.worldDefinitions = DEFINITIONS
local status = runtime.status()
local world = function() return runtime.status().world end
local function contains(list, target)
  for _, value in ipairs(list or {}) do if value == target then return true end end
  return false
end
local function fails(needle, fn)
  local ok, err = pcall(fn)
  assert(not ok, "expected failure containing " .. needle)
  assert(tostring(err):find(needle, 1, true), "unexpected error: " .. tostring(err))
end

-- A locked trove remains available for manual generation on a usable pedestal.
local room = CurrentRun.CurrentRoom
local template = ObstacleData.MoneyChallengeSwitch
local roomId = world().roomId
local function generateTrove()
  return runtime.generate_chamber_object({ roomId = roomId, object = "trove" })
end
assert(contains(world().objects, "trove"), "manual trove unavailable before the unlock")
room.ForceWellShop = true
local result = generateTrove()
assert(handleSecretSpawnCalls == 1 and room.ChallengeSwitch.ObjectId == 801 and room.ChallengeSwitch.ReadyToUse)
assert(room.ChallengeEncounter.Name == "TimeChallengeTartarus" and room.WellShop == nil)
assert(not contains(result.world.objects, "trove"), "spawned trove was still offered")
assert(not room.ChallengeChanceSuccess and not GameState.Cosmetics.ChallengeSwitches1)
assert(not IsChallengeSwitchEligible(CurrentRun, 1) and not IsGameStateEligible(CurrentRun, template, template.Requirements),
  "manual spawning changed ordinary native eligibility")

room.ForceChallengeSwitch, room.ChallengeSwitch = nil, nil
room.ChallengeEncounterName = nil
assert(not contains(world().objects, "trove"), "trove offered without ChallengeEncounterName")
fails("hades.error.chamberObjectData", generateTrove)
room.ChallengeEncounterName = "TimeChallengeTartarus"
ObstacleData.MoneyChallengeSwitch = nil
fails("hades.error.chamberObjectData", generateTrove)
ObstacleData.MoneyChallengeSwitch = template

room._pedestals = { 801 }
room.WellShop = { ObjectId = 801 }
assert(not contains(world().objects, "trove"), "trove offered on an occupied pedestal")
fails("hades.error.chamberObjectPlacement", generateTrove)
assert(handleSecretSpawnCalls == 1 and room.ForceChallengeSwitch == nil)
room._pedestals = { 801, 802 }
assert(contains(world().objects, "trove"), "occupied well blocked the second free pedestal")
generateTrove()
assert(room.ChallengeSwitch.ObjectId == 802 and room.WellShop.ObjectId == 801)
fails("hades.error.chamberObjectExists", generateTrove)

-- A failure after the native spawn started remains an unknown outcome.
room.ForceChallengeSwitch, room.ChallengeSwitch = nil, nil
forceNilSpawn = true
fails("hades.error.outcomeUnknown", generateTrove)
assert(handleSecretSpawnCalls == 3)
assert(not IsGameStateEligible(CurrentRun, template, template.Requirements),
  "failed spawn left challenge requirements overridden")
forceNilSpawn = false

-- Pre-mutation native refusals stay distinct from post-mutation failures.
-- Without a resource table nothing owns the save's resources (#1174).
local savedResources = GameState.Resources
GameState.Resources = nil
fails("hades.error.resourcesNotReady", function()
  runtime.set_resource("MetaPoints", 10)
end)
GameState.Resources = savedResources

room.ForceChallengeSwitch = nil
forceRaiseUnsupported = true
fails("hades.error.outcomeUnknown", generateTrove)
forceRaiseUnsupported = false

local savedInvulnerable = SetPlayerInvulnerable
SetPlayerInvulnerable = nil
fails("hades.error.outcomeUnknown", function()
  runtime.set_feature("invincibility", true)
end)
SetPlayerInvulnerable = savedInvulnerable
print("hades_trove_eligibility_lua_ok")
'''
harness = harness.replace('RUNTIME', lua_literal(str(resident_asset())))
harness = harness.replace('DEFINITIONS', lua_literal(world_definitions()))
result = subprocess.run([lua, '-'], input=harness, text=True, capture_output=True)
assert result.returncode == 0, result.stdout + result.stderr
assert 'hades_trove_eligibility_lua_ok' in result.stdout
print(result.stdout.strip())
