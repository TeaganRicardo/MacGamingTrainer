-- Native-shaped, disposable Hades scene observations. This interpreter has
-- no game process or debugger; UI callbacks record effects in memory.
SaveIgnores = {}
RoomSetData = {}
MapState = {}
GameState = { Resources = { MetaPoints = 5 } }
CurrentRun = {
  Hero = { ObjectId = 40000, Health = 50, MaxHealth = 50, Traits = {}, InvulnerableFlags = {}, IsDead = true },
  CurrentRoom = { Name = "B_Boss01" }, Money = 100, NumRerolls = 3,
}
CurrentDeathAreaRoom = { Name = "DeathArea" }

local effects = {}
function UpdateMoneyUI(value) effects[#effects + 1] = "money:" .. value end
function UpdateResourceUI(name, value) effects[#effects + 1] = name .. ":" .. value end

local runtime = assert(loadfile(arg[1]))()
local function snapshot(label, expectedEffects, state, method)
  local before = table.concat(effects, "|")
  local observed = state or runtime.status()
  assert(table.concat(effects, "|") == before, "Reading the scene produced an effect: " .. label)
  assert(before == expectedEffects, "Unexpected native effects: " .. label .. " -> " .. before)
  print(runtime.json({ label = label, receipt = { __mgtReceipt = { method = method or "status", id = label }, result = observed } }))
end

local houseObjectId = CurrentRun.Hero.ObjectId
snapshot("house", "", runtime.configure({ moneyNoDecrease = true }), "configure")
local gold = "money:71"
snapshot("edit", gold, runtime.set_value("money", 71), "set_value")
CurrentDeathAreaRoom.Name = "RoomPreRun"
CurrentRun.Hero.ObjectId = 40001
snapshot("court", gold)

CurrentDeathAreaRoom = nil
CurrentRun = { Hero = { Health = 50, MaxHealth = 50, Traits = {} }, Money = 0, NumRerolls = 0 }
snapshot("start", gold)
runtime.set_resource("MetaPoints", 23)
local both = gold .. "|MetaPoints:23"
snapshot("permanent", both)
-- Native rejection while the new run has no bound Hero. The worker/router
-- independently verifies refusal and duplicate request ownership.
local ok, message = pcall(runtime.set_value, "money", 11)
assert(not ok and tostring(message):find("hades.error.heroNotReady", 1, true), tostring(message))
snapshot("unowned", both)
CurrentRun.CurrentRoom = { Name = "RoomOpening" }
CurrentRun.Hero.ObjectId = houseObjectId
snapshot("run", both)
snapshot("repeat_poll", both)
snapshot("readback", both)

CurrentRun.Hero.IsDead = true
CurrentRun.Hero.HandlingDeath = true
snapshot("death", both)
CurrentDeathAreaRoom = { Name = "DeathArea" }
CurrentRun.Hero.HandlingDeath = nil
CurrentRun.Hero.ObjectId = 40002
snapshot("return", both)
CurrentDeathAreaRoom = {}
snapshot("unnamed_hub", both)
CurrentRun, CurrentDeathAreaRoom = nil, nil
GameState = { Resources = {} }
snapshot("main_menu", both)
GameState = { Resources = { MetaPoints = 73 } }
CurrentRun = {
  Hero = { ObjectId = 40000, Health = 45, MaxHealth = 50, Traits = {
    { Name = "ReincarnationTrait", Rarity = "Common" },
    { Name = "FuryAssistTrait", Rarity = "Common" },
    { Name = "TemporaryImprovedWeaponTrait", Rarity = "Common" },
  } },
  Money = 2, NumRerolls = 1, CurrentRoom = { Name = "B_Boss01" },
}
CurrentDeathAreaRoom = { Name = "DeathArea" }
snapshot("other_slot", both)
