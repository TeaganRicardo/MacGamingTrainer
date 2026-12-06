"""Native-shaped room shop generation, one-shot ownership and interactions (#729)."""

import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
LUA = require_lua52("Hades II native room shops")
GATHERING = (FIXTURES / "gathering_room_model.lua").read_text().split(
    "local nativeCreate = CreateRoom"
)[0]
CHAOS = (FIXTURES / "chaos_gate_room_model.lua").read_text().split(
    "dofile(assert(arg[1]))"
)[0]
SHOPS = (FIXTURES / "chamber_facility_room_model.lua").read_text()
PREFIX = GATHERING + CHAOS + SHOPS + """
dofile(assert(arg[1])); dofile(assert(arg[2]))
local M = __MacGamingTrainerV1
local function room(fields, roll)
  draw = roll or .95
  fields.Name = fields.Name or 'F_Combat01'
  fields.RoomSetName = fields.RoomSetName or 'F'
  CurrentRun.CurrentRoom = CreateRoom(fields, {})
  return CurrentRun.CurrentRoom
end
local function options()
  return M.dispatch('status', {includeCatalogs=false}).facilityOptions
end
local function option(kind)
  for _, row in ipairs(options()) do
    if row.id == kind then return row end
  end
end
local function generate(kind, id)
  local row = assert(option(kind), 'no available native facility: '..kind)
  return M.dispatch('generate_chamber_facility', {
    facility=kind, scopeToken=row.scopeToken, requestId=id or 'facility-1', includeCatalogs=false,
  }), row
end
"""


def run(code):
    with tempfile.TemporaryDirectory(prefix="mgt-facility-") as directory:
        script = Path(directory) / "room.lua"
        script.write_text(PREFIX + code)
        result = subprocess.run(
            [LUA, str(script), str(ROOT / "Modules/hades2/backend/runtime/hades.lua"),
             str(RESIDENT_DISPATCH_CONTRACT)],
            capture_output=True, text=True, timeout=30,
        )
        if result.returncode:
            print(result.stdout, result.stderr)
            raise SystemExit(result.returncode)
        assert "chamber_facility_ok" in result.stdout


CASES = [
r"""
local source=room({WellShopSpawnChance=0}, .95)
local entry=assert(option('well'))
assert(entry.scopeToken and entry.labelKey=='hades2.facility.well')
assert(not option('shrine') and not option('purging'))
assert(not source.WellShopChanceSuccess and source.Store==nil)
local reply=M.dispatch('generate_chamber_facility',{
 facility='well',scopeToken=entry.scopeToken,requestId='well-1',includeCatalogs=false,
})
assert(reply.applied and reply.actionOutcome=='completed' and nativeSpawns==1)
assert(nativeShopStock==1 and #source.Store.StoreOptions==2)
assert(source.Store.StoreOptions[1].Name=='charonPotion')
assert(source.WellShop.ObjectId==211 and IsUseable({Id=211}))
assert(source.WellShop.ReadyToUse and source.WellShop.UseText==source.WellShop.AvailableUseText)
assert(MapState.ActiveObstacles[211]==source.WellShop)
assert(source.WellShop.ChallengeSwitchUseFunctionName=='UseWellShop')
assert(source.ForceWellShop and CurrentRun.LastWellShopDepth==CurrentRun.RunDepthCache)
assert(source.WellShopChanceSuccess==false and not source.AnomalyDoorChanceSuccess)
assert(unrelatedChallenges==0 and setupHarvestCalls==0)
CurrentRun.Hero.Money=100
UseWellShop(source.Store.StoreOptions[1])
assert(CurrentRun.Hero.Money==70 and nativePurchases==1)
assert(not option('well'))
local duplicate=M.dispatch('generate_chamber_facility',{
 facility='well',scopeToken=entry.scopeToken,requestId='well-1',includeCatalogs=false,
})
assert(duplicate.duplicate and duplicate.applied and nativeSpawns==1 and nativeShopStock==1)
assert(not pcall(M.dispatch,'generate_chamber_facility',{
 facility='well',scopeToken=entry.scopeToken,requestId='well-2',
}))
print('chamber_facility_ok')
""",
r"""
local source=room({Name='N_Combat01',RoomSetName='N',
 WellShopSpawnChance=0,SurfaceShopSpawnChance=.4},.95)
assert(option('shrine') and not option('purging'))
local reply=generate('shrine','shrine-1')
assert(reply.applied and nativeSpawns==1 and nativeShopStock==1)
assert(source.SurfaceShop.ObjectId==211 and IsUseable({Id=211}))
assert(source.SurfaceShop.ReadyToUse and source.SurfaceShop.UseText==source.SurfaceShop.AvailableUseText)
assert(source.SurfaceShop.ChallengeSwitchUseFunctionName=='ShowSurfaceShopScreen')
assert(source.Store.StoreOptions[1].Name=='hermesPotion')
CurrentRun.Hero.Money=100
ShowSurfaceShopScreen(source.Store.StoreOptions[1])
assert(CurrentRun.Hero.Money==70 and nativePurchases==1)
assert(source.SurfaceShopChanceSuccess==false and source.WellShopChanceSuccess==false)
print('chamber_facility_ok')
""",
r"""
CurrentRun.Hero.Traits={{Name='ZeusBoon',Rarity='Rare'}}
GameState.WorldUpgradesAdded = {}
GameState.ScreensViewed = {}
local source=room({Name='F_PostBoss01',SellShopSpawnChance=0,WellShopSpawnChance=0},.95)
source.SellShopRequirements = {allow=false}
assert(option('purging') and not option('shrine'))
local reply=generate('purging','purge-1')
assert(reply.applied and nativeSpawns==1 and nativeSellMenus==0)
assert(source.SellTraitShop.ObjectId==211 and IsUseable({Id=211}))
assert(source.SellTraitShop.ReadyToUse and source.SellTraitShop.UseText==source.SellTraitShop.AvailableUseText)
assert(source.SellTraitShop.ChallengeSwitchUseFunctionName=='OpenSellTraitMenu')
assert(#source.SellOptions==1 and source.SellOptions[1].Name=='ZeusBoon')
OpenSellTraitMenu()
assert(nativeSellMenus==1)
assert(not source.SellShopChanceSuccess and source.ForceSellShop)
assert(not GameState.WorldUpgradesAdded.WorldUpgradeRestoreSellTraitShop and not GameState.ScreensViewed.SellTraits)
print('chamber_facility_ok')
""",
r"""
local source=room({WellShopSpawnChance=.5},.95)
local before=assert(option('well'))
source.ExitsUnlocked=false
assert(not option('well'))
assert(not pcall(M.dispatch,'generate_chamber_facility',{
 facility='well',scopeToken=before.scopeToken,requestId='early-unlock',
}))
assert(nativeSpawns==0 and nativeShopStock==0)
source.ExitsUnlocked=true
source.BlockExits=true
assert(not option('well'))
source.BlockExits=false
local reply=generate('well','after-clear')
assert(reply.applied and source.WellShop.ReadyToUse)
print('chamber_facility_ok')
""",
r"""
local source=room({WellShopSpawnChance=.5},.95)
facilityPoints={}
assert(#options()==0)
facilityPoints={211}
MapState.ActiveObstacles[211]={Name='ChallengeSwitchBase',ObjectId=211,
 OnUsedFunctionName='AttemptUseChallengeSwitch'}
assert(#options()==0 and nativeShopStock==0)
MapState.ActiveObstacles[211]={Name='ChallengeSwitchBase',ObjectId=211}
source.WellShopRequirements={allow=false}
assert(option('well'))
source.WellShopRequirements={allow=true}
source.Store={StoreOptions={{Name='existing'}}}
assert(#options()==0)
assert(nativeSpawns==0)
print('chamber_facility_ok')
""",
r"""
local source=room({WellShopSpawnChance=.5},.95)
local target=assert(option('well'))
CurrentRun.CurrentRoom=CreateRoom({Name='F_Second',RoomSetName='F',WellShopSpawnChance=.5},{})
assert(not pcall(M.dispatch,'generate_chamber_facility',{
  facility='well',scopeToken=target.scopeToken,requestId='wrong-room',
}))
assert(nativeSpawns==0 and nativeShopStock==0 and not source.ForceWellShop)
CurrentRun.CurrentRoom=source
CurrentRun.Hero={ObjectId=4,Health=100,Mana=50,Traits={},TraitDictionary={},
 Elements={},BoonData={}}
assert(not pcall(M.dispatch,'generate_chamber_facility',{
  facility='well',scopeToken=target.scopeToken,requestId='wrong-hero',
}))
assert(nativeSpawns==0 and nativeShopStock==0)
print('chamber_facility_ok')
""",
r"""
CurrentRun.Hero.Traits={{Name='Unknown',Rarity='Epic'}}
room({Name='F_PostBoss01',SellShopSpawnChance=1,WellShopSpawnChance=0},.95)
assert(not option('purging') and nativeSpawns==0)
print('chamber_facility_ok')
""",
r"""
-- The status preflight permits this room. Simulate the game's own shop
-- eligibility rejecting the target only once the native owner executes.
-- The room also has an unrelated challenge and Gift ready to spawn; neither
-- may steal the borrowed pedestal or change a future-room force effect.
local source=room({
 WellShopSpawnChance=.5,
 FixtureUnrelatedChallenge=true,
 FixtureUnrelatedMeta=true,
 FixtureForceChallenge=true,
}, .95)
source.ChallengeChanceSuccess=true
local wanted=assert(option('well'))
local beforeChance=source.ChallengeChanceSuccess
local beforeTime,beforePerfect,beforeElite,beforeMeta=
  IsTimeChallengeForced,IsPerfectClearChallengeForced,IsEliteChallengeForced,IsMetaRewardStandEligible
local deny=function() return false end
IsWellShopEligible=deny
local result=M.dispatch('generate_chamber_facility',{
 facility='well',scopeToken=wanted.scopeToken,requestId='native-denied',includeCatalogs=false,
})
assert(source.ChallengeChanceSuccess==beforeChance)
assert(not source.ChallengeSwitch and not source.MetaRewardStand)
assert(result.applied and source.WellShop and source.Store)
assert(nativeSpawns==1 and unrelatedChallenges==0 and nativeShopStock==1)
assert(IsWellShopEligible==deny)
assert(IsTimeChallengeForced==beforeTime and IsPerfectClearChallengeForced==beforePerfect)
assert(IsEliteChallengeForced==beforeElite and IsMetaRewardStandEligible==beforeMeta)
print('chamber_facility_ok')
""",
r"""
local source=room({WellShopSpawnChance=.5,AnomalyDoorChanceSuccess=true},.95)
source.AnomalyDoorChanceSuccess=true
local target=assert(option('well'))
local originalSetup=SetupObstacle
local originalEligible=IsWellShopEligible
local originalIds=GetIdsByType
local originalHarvest=SetupHarvestPoints
SetupObstacle=function(object)
 originalSetup(object)
 error('simulated native stock-to-obstacle failure')
end
assert(not pcall(M.dispatch,'generate_chamber_facility',{
 facility='well',scopeToken=target.scopeToken,requestId='uncertain',
}))
assert(M.terminalActionUnknown and source.WellShopChanceSuccess==false)
assert(source.AnomalyDoorChanceSuccess and not source.DoAnomalies)
assert(GetIdsByType==originalIds and SetupHarvestPoints==originalHarvest)
assert(IsWellShopEligible==originalEligible)
assert(nativeSpawns==1)
assert(not pcall(M.dispatch,'generate_chamber_facility',{
 facility='well',scopeToken=target.scopeToken,requestId='uncertain',
}))
print('chamber_facility_ok')
""",
r"""
-- Pacing, depth, cooldown, Biome H passive encounters, Template pedestals,
-- Ephyra shrines, and combat-room Purging Pool are all accepted when native
-- permanent unlocks hold; facilityReason summarizes empty options.
CurrentRun.BiomeDepthCache = 1
CurrentRun.RunDepthCache = 2
CurrentRun.LastWellShopDepth = 1
RequiredMinRoomsSinceEvent = function() return false end
local originalIsGameStateEligible = IsGameStateEligible
IsGameStateEligible = function(src, reqs, args)
  if type(reqs) == 'table' then
    for _, clause in ipairs(reqs) do
      if type(clause) == 'table' and clause.FunctionName == 'RequiredMinRoomsSinceEvent' then
        return false
      end
      if type(clause) == 'table' and clause.SumPrevRooms ~= nil then
        return false
      end
      if type(clause) == 'table' and type(clause.Path) == 'table'
          and clause.Path[#clause.Path] == 'BiomeDepthCache' then
        return false
      end
    end
  end
  return originalIsGameStateEligible(src, reqs, args)
end
local passiveRoom = room({
  Name = 'H_Combat01',
  RoomSetName = 'H',
  WellShopSpawnChance = 0.35,
  WellShopRequirements = {
    { PathTrue = { 'GameState', 'WorldUpgrades', 'WorldUpgradeWellShops' } },
    { Path = { 'CurrentRun', 'BiomeDepthCache' }, Comparison = '>=', Value = 3 },
    { FunctionName = 'RequiredMinRoomsSinceEvent', FunctionArgs = { Event = 'WellShop', Count = 4 } },
  },
  Encounter = { Name = 'GeneratedH_Passive', InProgress = true, ExitsDontRequireCompleted = true },
}, .95)
GameState.WorldUpgrades = { WorldUpgradeWellShops = true, WorldUpgradeSurfaceShops = true }
MapState.ActiveObstacles[211] = { Template = 'ChallengeSwitchBase', ObjectId = 211 }
local prevEligible = IsGameStateEligible
IsGameStateEligible = function(src, reqs, args)
  if type(reqs) == 'table' then
    for _, clause in ipairs(reqs) do
      if type(clause) == 'table' and clause.PathTrue
          and clause.PathTrue[#clause.PathTrue] == 'WorldUpgradeWellShops' then
        return GameState.WorldUpgrades.WorldUpgradeWellShops == true
      end
    end
  end
  return prevEligible(src, reqs, args)
end
local wellOpt = assert(option('well'))
local wellReply = generate('well', 'passive-well')
assert(wellReply.applied and passiveRoom.WellShop.ObjectId == 211)
IsGameStateEligible = originalIsGameStateEligible
RequiredMinRoomsSinceEvent = nil

-- Ephyra combat room without explicit SurfaceShopSpawnChance offers shrine; N_Shop01 does not.
MapState.ActiveObstacles[211] = { Template = 'ChallengeSwitchBase', ObjectId = 211 }
room({ Name = 'N_Combat01', RoomSetName = 'N', WellShopSpawnChance = 0 }, .95)
assert(option('shrine') and option('well'))
for _, roomSet in ipairs({ 'O', 'P', 'Q' }) do
  room({ Name = roomSet .. '_Combat01', RoomSetName = roomSet, SurfaceShopSpawnChance = .125 }, .95)
  MapState.ActiveObstacles[211] = { Template = 'ChallengeSwitchBase', ObjectId = 211 }
  assert(option('shrine'), 'Surface shrine is missing in ' .. roomSet)
  local reply = generate('shrine', 'surface-shrine-' .. roomSet)
  assert(reply.applied and CurrentRun.CurrentRoom.SurfaceShop.ObjectId == 211,
    'Surface shrine did not register in ' .. roomSet)
end
room({ Name = 'N_Shop01', RoomSetName = 'N', StoreDataName = 'WorldShop' }, .95)
assert(not option('shrine'))

-- Combat room with unlocked Purging Pool and sellable God Trait offers purging;
-- empty options emit facilityReason.
CurrentRun.Hero.Traits = { { Name = 'ZeusBoon', Rarity = 'Rare' } }
GameState.WorldUpgradesAdded = { WorldUpgradePostBossSellTraitShops = true }
room({ Name = 'F_Combat01', RoomSetName = 'F', WellShopSpawnChance = 0 }, .95)
MapState.ActiveObstacles[211] = { Template = 'ChallengeSwitchBase', ObjectId = 211 }
assert(option('purging'))
facilityPoints = {}
local emptyStatus = M.dispatch('status', { includeCatalogs = false })
assert(#emptyStatus.facilityOptions == 0 and emptyStatus.facilityReason == 'hades2.facility.unavailable.placement')
local wellReason
for _, blocked in ipairs(emptyStatus.facilityChoices) do
 if blocked.id == 'well' then wellReason = blocked.reason end
end
assert(wellReason == 'hades2.facility.unavailable.placement')
passiveRoom.ExitsUnlocked = false
CurrentRun.CurrentRoom = passiveRoom
local sceneStatus = M.dispatch('status', { includeCatalogs = false })
assert(#sceneStatus.facilityOptions == 0 and sceneStatus.facilityReason == 'hades2.facility.unavailable.scene')
print('chamber_facility_ok')
""",
]

for scenario in CASES:
    run(scenario)
print("hades2_chamber_facility_generation_ok")
