-- Minimal target-build-shaped room/encounter routing model for #459.
-- Loaded after the shared gathering fixture prefix has established the generic
-- resident globals, but before the production resident source.

CurrentRun.CurrentRoom = {
  Name = "F_Start",
  RoomSetName = "F",
  RoomCreations = {},
  ChosenRewardType = "RoomMoneyDrop",
  LegalEncounters = { "CombatNormal" },
  OfferedRewards = {},
  ExitDoorRooms = {},
}
CurrentRun.RoomCreations = {}
CurrentRun.RoomCountCache = {}
CurrentRun.BiomeRoomCountCache = {}
CurrentRun.EncountersOccurredCache = {}
CurrentRun.EncountersOccurredBiomeCache = {}
CurrentRun.EncountersDepthCache = {}
CurrentRun.BlockedEncounters = {}
CurrentRun.RunDepthCache = 1
CurrentRun.BiomeDepthCache = 1
CurrentRun.RewardPriorities = {}
CurrentRun.RewardStores = {
  RunProgress = {
    { Name = "RoomMoneyDrop", AllowDuplicates = true },
    { Name = "MaxHealthDrop", AllowDuplicates = true },
    { Name = "MaxManaDrop", AllowDuplicates = true },
    { Name = "StackUpgrade", AllowDuplicates = true },
    { Name = "WeaponUpgrade", AllowDuplicates = true },
  },
}

RoomData = {
  F_Combat01 = { Name = "F_Combat01", RoomSetName = "F", ChosenRewardType = "RoomMoneyDrop" },
  F_Forced01 = { Name = "F_Forced01", RoomSetName = "F" },
  F_Story01 = { Name = "F_Story01", RoomSetName = "F", ForcedReward = "Story", MaxCreationsThisRun = 1 },
  F_Shop01 = { Name = "F_Shop01", RoomSetName = "F", MaxCreationsThisRun = 1 },
  G_Combat01 = { Name = "G_Combat01", RoomSetName = "G" },
  G_Story01 = { Name = "G_Story01", RoomSetName = "G", MaxCreationsThisRun = 1 },
  G_Shop01 = { Name = "G_Shop01", RoomSetName = "G", MaxCreationsThisRun = 1 },
  H_Bridge01 = { Name = "H_Bridge01", RoomSetName = "H",
    ForcedRewards = { { Name = "Story" }, { Name = "Shop" } },
  },
  I_Shop01 = { Name = "I_Shop01", RoomSetName = "I" },
  I_Story01 = { Name = "I_Story01", RoomSetName = "I", MaxCreationsThisRun = 1 },
  N_Story01 = { Name = "N_Story01", RoomSetName = "N", MaxCreationsThisRun = 1 },
  N_Shop01 = { Name = "N_Shop01", RoomSetName = "N", MaxCreationsThisRun = 1 },
  O_Story01 = { Name = "O_Story01", RoomSetName = "O", MaxCreationsThisRun = 1 },
  O_Shop01 = { Name = "O_Shop01", RoomSetName = "O", MaxCreationsThisRun = 1 },
  P_Story01 = { Name = "P_Story01", RoomSetName = "P", MaxCreationsThisRun = 1 },
  P_Shop01 = { Name = "P_Shop01", RoomSetName = "P", MaxCreationsThisRun = 1 },
}
RoomSets = {
  F = { "F_Combat01", "F_Forced01", "F_Story01", "F_Shop01" },
  G = { "G_Combat01", "G_Story01", "G_Shop01" },
  H = { "H_Bridge01" },
  I = { "I_Story01", "I_Shop01" },
  N = { "N_Story01", "N_Shop01" },
  O = { "O_Story01", "O_Shop01" },
  P = { "P_Story01", "P_Shop01" },
}

EncounterData = {
  CombatNormal = { Name = "CombatNormal" },
  ArachneCombatF = { Name = "ArachneCombatF" },
  ArachneCombatG = { Name = "ArachneCombatG" },
  ArtemisCombatF = { Name = "ArtemisCombatF" },
  ArtemisCombatF2 = { Name = "ArtemisCombatF2" },
  ArtemisCombatIntro = { Name = "ArtemisCombatIntro" },
  ArtemisCombatN = { Name = "ArtemisCombatN" },
  AthenaCombatP = { Name = "AthenaCombatP" },
  AthenaCombatP02 = { Name = "AthenaCombatP02" },
  AthenaCombatIntro = { Name = "AthenaCombatIntro" },
  IcarusCombatO = { Name = "IcarusCombatO" },
  IcarusCombatO2 = { Name = "IcarusCombatO2" },
  IcarusCombatIntro = { Name = "IcarusCombatIntro" },
  IcarusCombatP = { Name = "IcarusCombatP" },
  IcarusCombatP2 = { Name = "IcarusCombatP2" },
  NemesisCombatF = { Name = "NemesisCombatF" },
  NemesisCombatG = { Name = "NemesisCombatG" },
  NemesisCombatH = { Name = "NemesisCombatH" },
  NemesisCombatI = { Name = "NemesisCombatI" },
  NemesisCombatIntro = { Name = "NemesisCombatIntro" },
  NemesisRandomEvent = { Name = "NemesisRandomEvent" },
  HeraclesCombatN = { Name = "HeraclesCombatN" },
  HeraclesCombatN2 = { Name = "HeraclesCombatN2" },
  HeraclesCombatIntro = { Name = "HeraclesCombatIntro" },
  HeraclesCombatO = { Name = "HeraclesCombatO" },
  HeraclesCombatO2 = { Name = "HeraclesCombatO2" },
  HeraclesCombatP = { Name = "HeraclesCombatP" },
  HeraclesCombatP2 = { Name = "HeraclesCombatP2" },
  Story_Echo_01 = { Name = "Story_Echo_01", RequireRoomReward = "Story" },
  BridgeNemesisRandomEvent = { Name = "BridgeNemesisRandomEvent", RequireRoomReward = "Story" },
  BridgeShop = { Name = "BridgeShop", RequireRoomReward = "Shop" },
}
EnemyData = {}

Contains = function(values, wanted)
  if type(values) ~= "table" then return false end
  for _, value in pairs(values) do if value == wanted then return true end end
  return false
end
ContainsAll = function(values, required)
  if type(values) ~= "table" or type(required) ~= "table" then return false end
  for _, wanted in ipairs(required) do if not Contains(values, wanted) then return false end end
  return true
end

roomEligible = {}
encounterEligible = {}
nativeRoomForced = {}
nativeEncounterForced = {}
ForceNextRoom = nil
ForceNextEncounter = nil

-- Deterministically pick the last candidate so a mixed forced pool exposes
-- accidental Trainer/native priority changes rather than favoring index one.
nativeRandomCalls = 0
GetRandomValue = function(pool)
  assert(type(pool) == "table" and #pool > 0, "fixture expected a non-empty native random pool")
  nativeRandomCalls = nativeRandomCalls + 1
  return pool[#pool]
end
local nativeGetRandomValue = GetRandomValue

probeEligibilityUsesRandom = false
probeForceUsesRandom = false
IsRoomEligible = function(run, currentRoom, nextRoomData, args)
  if probeEligibilityUsesRandom then GetRandomValue({ true, false }) end
  if type(nextRoomData) ~= "table" then return false end
  args = args or {}
  if nextRoomData.DebugOnly then return false end
  if roomEligible[nextRoomData.Name] == false then return false end
  if type(args.ExcludedNames) == "table" and args.ExcludedNames[nextRoomData.Name] then return false end
  if type(args.ExcludedTypes) == "table" and args.ExcludedTypes[nextRoomData.Type] then return false end
  if type(args.ExcludedRewards) == "table" and type(nextRoomData.RewardTypes) == "table"
      and #nextRoomData.RewardTypes > 0 then
    local allExcluded = true
    for _, reward in ipairs(nextRoomData.RewardTypes) do
      local found = false
      for _, excluded in ipairs(args.ExcludedRewards) do if excluded == reward then found = true end end
      if not found then allExcluded = false end
    end
    if allExcluded then return false end
  end
  if type(args.RequireTags) == "table" then
    for _, required in ipairs(args.RequireTags) do
      local found = false
      for _, tag in ipairs(nextRoomData.Tags or {}) do if tag == required then found = true end end
      if not found then return false end
    end
  end
  if nextRoomData.Name == currentRoom.Name then return false end
  if nextRoomData.RequiresLinked and currentRoom.LinkedRoom ~= nextRoomData.Name
      and not (type(currentRoom.LinkedRooms) == "table"
        and (function()
          for _, name in ipairs(currentRoom.LinkedRooms) do
            if name == nextRoomData.Name then return true end
          end
          return false
        end)()) then return false end
  if currentRoom.RequireWingEndMiniBoss and nextRoomData.WingEndRoom
      and not nextRoomData.WingEndMiniBoss and not nextRoomData.AllowAsAnyWingEnd then return false end
  if not currentRoom.RequireWingEndMiniBoss and nextRoomData.WingEndRoom
      and nextRoomData.WingEndMiniBoss and not nextRoomData.AllowAsAnyWingEnd then return false end
  if args.OutdoorRequiresIndoorTag and type(currentRoom.Tags) == "table"
      and type(nextRoomData.Tags) == "table" then
    local outdoor = false
    for _, tag in ipairs(currentRoom.Tags) do if tag == "Outdoor" then outdoor = true end end
    local indoor = false
    for _, tag in ipairs(nextRoomData.Tags) do if tag == "Indoor" then indoor = true end end
    if outdoor and not indoor then return false end
  end
  if nextRoomData.MaxCreationsPerRoom ~= nil
      and type(currentRoom.RoomCreations) == "table"
      and currentRoom.RoomCreations[nextRoomData.Name] ~= nil
      and currentRoom.RoomCreations[nextRoomData.Name] >= nextRoomData.MaxCreationsPerRoom then
    return false
  end
  if nextRoomData.MaxAppearancesThisRun ~= nil
      and run.RoomCountCache[nextRoomData.Name] ~= nil
      and run.RoomCountCache[nextRoomData.Name] >= nextRoomData.MaxAppearancesThisRun then
    return false
  end
  if nextRoomData.MaxAppearancesThisBiome ~= nil
      and run.BiomeRoomCountCache[nextRoomData.Name] ~= nil
      and run.BiomeRoomCountCache[nextRoomData.Name] >= nextRoomData.MaxAppearancesThisBiome then
    return false
  end
  if nextRoomData.MaxCreationsThisRun ~= nil
      and run.RoomCreations[nextRoomData.Name] ~= nil
      and run.RoomCreations[nextRoomData.Name] >= nextRoomData.MaxCreationsThisRun then
    return false
  end
  return true
end

IsRoomForced = function(run, currentRoom, nextRoomData, args, otherDoors)
  if nextRoomData.AlwaysForceOncePerRoom and type(otherDoors) == "table" then
    for _, door in ipairs(otherDoors) do
      if door.Room ~= nil and door.Room.Name == nextRoomData.Name then return false end
    end
    return true
  end
  if probeForceUsesRandom and nextRoomData.RandomForced then
    return GetRandomValue({ false, true })
  end
  return nativeRoomForced[nextRoomData.Name] == true
end
local nativeIsRoomForced = IsRoomForced

ChooseNextRoomData = function(run, args, otherDoors)
  args = args or {}
  if ForceNextRoom ~= nil and RoomData[ForceNextRoom] ~= nil then return RoomData[ForceNextRoom] end
  if args.ForceNextRoom ~= nil and RoomData[args.ForceNextRoom] ~= nil then return RoomData[args.ForceNextRoom] end
  local current = run.CurrentRoom
  local currentData = RoomData[current.Name] or current
  if args.ForceNextRoomSet == nil and currentData.LinkedRoom ~= nil then
    return RoomData[currentData.LinkedRoom]
  end
  if args.ForceNextRoomSet == nil and currentData.LinkedRooms ~= nil then
    local eligible, forced = {}, {}
    for _, name in ipairs(currentData.LinkedRooms) do
      local data = RoomData[name]
      if IsRoomEligible(run, currentData, data, args) then
        eligible[#eligible + 1] = name
        if IsRoomForced(run, currentData, data, args, otherDoors) then
          forced[#forced + 1] = name
        end
      end
    end
    local chosen = GetRandomValue(#forced > 0 and forced or eligible)
    return RoomData[chosen]
  end
  local eligible, forced = {}, {}
  for _, name in ipairs(RoomSets[args.RoomSetName or current.RoomSetName] or {}) do
    local data = RoomData[name]
    if IsRoomEligible(run, current, data, args) then
      eligible[#eligible + 1] = data
      if IsRoomForced(run, current, data, args, otherDoors) then
        forced[#forced + 1] = data
      end
    end
  end
  return GetRandomValue(#forced > 0 and forced or eligible)
end
local nativeChooseNextRoomData = ChooseNextRoomData

CreateRoom = function(roomData, args)
  assert(type(roomData) == "table", "fixture CreateRoom requires room data")
  local room = DeepCopyTable(roomData)
  CurrentRun.RoomCreations[room.Name] = (CurrentRun.RoomCreations[room.Name] or 0) + 1
  CurrentRun.CurrentRoom.RoomCreations = CurrentRun.CurrentRoom.RoomCreations or {}
  CurrentRun.CurrentRoom.RoomCreations[room.Name] =
    (CurrentRun.CurrentRoom.RoomCreations[room.Name] or 0) + 1
  return room
end

previewCalls = 0
CreateDoorRewardPreview = function(door)
  previewCalls = previewCalls + 1
  door.PreviewCreated = true
  door.PreviewRoomName = door.Room and door.Room.Name or ""
  door.PreviewOverride = door.Room and door.Room.RewardPreviewOverride or nil
  door.PreviewReward = door.Room and (
    door.Room.ForceLootName or door.Room.ChosenRewardType or ""
  ) or ""
end
local nativeCreateDoorRewardPreview = CreateDoorRewardPreview
AssignRoomToExitDoor = function(door, chosen)
  door.Room = chosen
  MapState.OfferedExitDoors[door.ObjectId] = door
  CurrentRun.CurrentRoom.ExitDoorRooms =
    CurrentRun.CurrentRoom.ExitDoorRooms or {}
  CurrentRun.CurrentRoom.OfferedRewards =
    CurrentRun.CurrentRoom.OfferedRewards or {}
  CurrentRun.CurrentRoom.ExitDoorRooms[door.ObjectId] = chosen.Name
  CurrentRun.CurrentRoom.OfferedRewards[door.ObjectId] = {
    Type = chosen.ChosenRewardType,
    ForceLootName = chosen.ForceLootName,
  }
end

DoUnlockRoomExits = function(run, room)
  if type(MapState.OfferedExitDoors) ~= "table" then MapState.OfferedExitDoors = {} end
  if next(MapState.OfferedExitDoors) == nil then
    for index = 1, 2 do
      MapState.OfferedExitDoors[index] = { ObjectId = index, ChooseRoomArgs = {} }
    end
  end
  local ordered = {}
  for _, door in pairs(MapState.OfferedExitDoors) do ordered[#ordered + 1] = door end
  table.sort(ordered, function(a, b) return a.ObjectId < b.ObjectId end)
  -- Real RoomLogic excludes unavailable slots *before* room selection/preview,
  -- and may retain preassigned doors in the global OfferedExitDoors map.
  for _, index in pairs(room.UnavailableDoorIds or {}) do ordered[index] = nil end
  for _, door in ipairs(ordered) do
    if door.Room == nil then
      local data = door.ForceRoomName and RoomData[door.ForceRoomName]
        or ChooseNextRoomData(run, door.ChooseRoomArgs, ordered)
      door.Room = CreateRoom(data, { SkipChooseReward = true, SkipChooseEncounter = true })
      door.Room.NeedsReward = true
    end
    if door.Room.NeedsReward then
      door.Room.RewardStoreName = door.Room.RewardStoreName or "RunProgress"
      door.Room.ChosenRewardType = ChooseRoomReward(
        run, door.Room, door.Room.RewardStoreName, {}, { Door = door }
      )
      SetupRoomReward(run, door.Room, {}, { Door = door })
      AssignRoomToExitDoor(door, door.Room)
      door.Room.NeedsReward = false
    end
    if not door.SkipUnlock then
      CreateDoorRewardPreview(door)
      door.ReadyToUse = true
    end
  end
end
local nativeDoUnlockRoomExits = DoUnlockRoomExits

-- Game-owned room admission. An exit being displayed in
-- MapState.OfferedExitDoors is still a choice; entering it calls StartRoom.
StartRoom = function(run, room)
  assert(run == CurrentRun and run.CurrentRoom == room)
  if room.pausePresentation then coroutine.yield("presenting") end
  return room
end
local nativeStartRoom = StartRoom
local function enterRoom(run, room)
  -- RoomLogic starts the room after the new owner has been assigned.
  run.CurrentRoom = room
  return StartRoom(run, room)
end
-- Preserve the old next-room reward's separate native selection path so
-- shared StartRoom-hook ownership can be tested in both installation orders.
IsRoomRewardEligible = function(run, room, reward, previously, args)
  return type(reward) == "table" and type(reward.Name) == "string"
end
ChooseRoomReward = function(run, room, storeName, previously, args)
  local roomData = RoomData[room.Name] or room
  for _, reward in ipairs(args and args.ForcedRewards or roomData.ForcedRewards or {}) do
    if reward.GameStateRequirements == nil or IsGameStateEligible(reward, reward.GameStateRequirements) then
      room.Reward = reward
      return reward.Name
    end
  end
  return room.ChosenRewardType or "RoomMoneyDrop"
end
ChooseNextRewardStore = function(run)
  assert(run == CurrentRun)
  return "RunProgress"
end
SetupRoomReward = function(run, room, previously, args)
  assert(run == CurrentRun and type(room) == "table")
  room.Reward = room.Reward or { Name = room.ChosenRewardType }
  if room.ForceLootName ~= nil then room.Reward.ForceLootName = room.ForceLootName end
  return room
end
nativeLeaveCalls = 0
LeaveRoom = function(run, door)
  assert(run == CurrentRun and type(door) == "table" and door.Room)
  nativeLeaveCalls = nativeLeaveCalls + 1
  return enterRoom(run, door.Room)
end
local nativeLeaveRoom = LeaveRoom

AttemptUseDoor = function(door)
  if not door.ReadyToUse or door.SkipUnlock or door.Blocked or not door.Room
      or MapState.OfferedExitDoors[door.ObjectId] ~= door then return false end
  return LeaveRoom(CurrentRun, door)
end
local nativeAttemptUseDoor = AttemptUseDoor

local fieldNPCCooldown = false
IsGameStateEligible = function(_, requirements)
  for _, key in ipairs(requirements.NamedRequirements or {}) do
    if key == "NoRecentFieldNPCEncounter" and fieldNPCCooldown then return false end
  end
  return not requirements.HardBlock
end

IsEncounterEligible = function(run, room, data, args)
  if type(data) ~= "table" then return false end
  if encounterEligible[data.Name] == false then return false end
  local legal = args and args.LegalEncounters or room.LegalEncounters
  if type(legal) == "table" then
    local found = false
    for _, name in pairs(legal) do if name == data.Name then found = true; break end end
    if not found then return false end
  end
  if data.RequireRoomReward and data.RequireRoomReward ~= room.ChosenRewardType then return false end
  for _, reward in ipairs(data.RequireNotRoomReward or {}) do
    if reward == room.ChosenRewardType then return false end
  end
  return data.GameStateRequirements == nil or IsGameStateEligible(data, data.GameStateRequirements)
end

IsEncounterForced = function(run, room, data)
  return nativeEncounterForced[data.Name] == true
end
local nativeIsEncounterForced = IsEncounterForced

SetupEncounter = function(data, room)
  return DeepCopyTable(data)
end

ChooseEncounter = function(run, room, args)
  args = args or {}
  local data = nil
  if ForceNextEncounter ~= nil then
    data = EncounterData[ForceNextEncounter]
    ForceNextEncounter = nil
  elseif run.ForceNextEncounterData ~= nil then
    data = run.ForceNextEncounterData
  end
  if data == nil then
    local eligible, forced = {}, {}
    local legal = args.LegalEncounters or room.LegalEncounters or {}
    for _, name in pairs(legal) do
      local candidate = EncounterData[name]
      if IsEncounterEligible(run, room, candidate, args) then
        eligible[#eligible + 1] = candidate
        if IsEncounterForced(run, room, candidate) then forced[#forced + 1] = candidate end
      end
    end
    data = GetRandomValue(#forced > 0 and forced or eligible)
  end
  assert(type(data) == "table", "fixture ChooseEncounter found no encounter")
  return SetupEncounter(data, room)
end
local nativeChooseEncounter = ChooseEncounter

RecordEncounter = function(run, encounter)
  assert(run == CurrentRun and type(encounter) == "table" and type(encounter.Name) == "string")
  run.EncountersOccurredCache = run.EncountersOccurredCache or {}
  run.EncountersOccurredBiomeCache = run.EncountersOccurredBiomeCache or {}
  run.EncountersDepthCache = run.EncountersDepthCache or {}
  GameState.EncountersOccurredCache = GameState.EncountersOccurredCache or {}
  run.EncountersOccurredCache[encounter.Name] = (run.EncountersOccurredCache[encounter.Name] or 0) + 1
  GameState.EncountersOccurredCache[encounter.Name] =
    (GameState.EncountersOccurredCache[encounter.Name] or 0) + 1
  run.EncountersOccurredBiomeCache[encounter.Name] =
    (run.EncountersOccurredBiomeCache[encounter.Name] or 0) + 1
  run.EncountersDepthCache[encounter.Name] = run.RunDepthCache
  return encounter
end
local nativeRecordEncounter = RecordEncounter

local athenaAppearances, consumedAthenaKeepsake = 0, 0
local athenaKeepsake, afterAthenaSpawn, beforeEnemySpawnsComplete
SpawnUnit = function(args) return 101 end
LoadPackages = function() end
AthenaSpawnPresentation = function(encounter)
  local id = SpawnUnit({ Name = "NPC_Athena_01" })
  assert(id == 101)
  athenaAppearances = athenaAppearances + 1
  if afterAthenaSpawn then afterAthenaSpawn() end
end
HandleEnemySpawns = function(encounter)
  if beforeEnemySpawnsComplete then beforeEnemySpawnsComplete() end
  encounter.SpawnsComplete = true
end
HandleAthenaSpawn = function(encounter, args)
  if encounter.SpawnsSkipped or (encounter.BlockAthenaEncounterKeepsake and not args.Force) then return end
  if args.FromTrait then consumedAthenaKeepsake = consumedAthenaKeepsake + 1 end
  AthenaSpawnPresentation(encounter, args)
end
GetHeroTrait = function(name) if name == "AthenaEncounterKeepsake" then return athenaKeepsake end end
IsTraitActive = function(trait) return trait.Active end
thread = function(callback, ...) callback(...) end
StartEncounterEffects = function(encounter)
  if athenaKeepsake and athenaKeepsake.Active and not encounter.BlockAthenaEncounterKeepsake then
    HandleAthenaSpawn(encounter, { FromTrait = "AthenaEncounterKeepsake" })
  end
end
HandleArtemisSpawn = function(encounter) if not encounter.SpawnsSkipped then encounter.ArtemisId = 101 end end
HandleIcarusSpawn = function(encounter) if not encounter.SpawnsSkipped then encounter.IcarusId = 102 end end
HandleHeraclesSpawn = function(encounter) if not encounter.SpawnsSkipped then encounter.HeraclesId = 103 end end
HandleNemesisCombatSpawn = function(encounter) if not encounter.SpawnsSkipped then encounter.NemesisId = 104 end end
SpawnNemesisForRandomEvents = function()
  SessionMapState = SessionMapState or {}
  SessionMapState.Nemesis = { ObjectId = 105 }
end
SetupArachneCombatEncounter = function(encounter)
  if not encounter.SpawnsSkipped then CurrentRun.CurrentRoom.SpawnRewardOnId = 106 end
end

local function setRoomSet(name)
  CurrentRun.CurrentRoom = {
    Name = name .. "_Start",
    RoomSetName = name,
    RoomCreations = {},
    ChosenRewardType = "RoomMoneyDrop",
    LegalEncounters = { "CombatNormal" },
  }
  CurrentRun.RoomCreations = {}
  MapState.OfferedExitDoors = {}
end

dofile(assert(arg[1]))
dofile(assert(arg[2]))
local M = assert(__MacGamingTrainerV1)

local function setOccurrence(target, token)
  return M.dispatch("apply_world_occurrence", {
    target = target,
    requestId = token,
    includeCatalogs = false,
  })
end
