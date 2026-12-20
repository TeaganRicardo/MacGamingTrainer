"""Verify Hades runtime/hades.lua boon edit lifecycle, menu teardown, and deferred revalidation."""

import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from lua_runtime_support import require_lua52

LUA = require_lua52("Hades boon edit lifecycle")
RUNTIME_LUA = ROOT / "Modules/hades/runtime/hades.lua"

def lua_literal(value):
    return json.dumps(value, ensure_ascii=False)

FIXTURE = r"""
local runtime = assert(dofile(assert(os.getenv("MGT_HADES_LUA"))))
MacGamingTrainerHades = runtime
local fixture = { removals = 0, additions = 0, closes = 0, ticks = 0 }
local closeYieldEvent
_threads, _workingThreads = {}, {}
_worldTime, _screenTime = 0, 0
SaveIgnores = {}
for _, name in ipairs({ "_G", "coroutine", "table", "string", "math", "io", "os",
    "debug", "package", "bit32", "SaveIgnores", "TraitData", "PresetEventArgs",
    "ScreenAnchors", "LootData", "_saveData", "_threads", "_workingThreads" }) do SaveIgnores[name] = true end
local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = copy(item) end
  return result
end
local function assertSerializable(value, seen)
  local kind = type(value)
  assert(kind ~= "function" and kind ~= "thread" and kind ~= "userdata",
    "transient native or Trainer closure entered the save")
  if kind ~= "table" then return end
  assert(not seen[value], "cyclic runtime state entered the save")
  seen[value] = true
  for key, item in pairs(value) do assertSerializable(key, seen); assertSerializable(item, seen) end
  seen[value] = nil
end
function Save()
  local selected = {}
  for key, value in pairs(_G) do
    local kind = type(value)
    if value ~= nil and not SaveIgnores[key] and kind ~= "function"
        and kind ~= "userdata" and kind ~= "thread" then selected[key] = value end
  end
  assertSerializable(selected, {})
  assert(selected.MacGamingTrainerHades == nil, "resident owner leaked into native save")
  _saveData = copy(selected)
end
GameState = { Resources = {}, RunHistory = {}, KeepsakeChambers = {}, AssistUnlocks = {} }
CurrentRun = { Hero = { ObjectId = 42, Health = 50, MaxHealth = 50,
  Traits = {}, TraitDictionary = {}, IncomingDamageModifiers = {}, OutgoingDamageModifiers = {}, Weapons = {} },
  Money = 25, NumRerolls = 3, CurrentRoom = { Name = "A_Shop01" } }
PresetEventArgs = { PatroclusBenefitChoices = {} }
TraitData = {
  TrapDamageTrait = { Name = "TrapDamageTrait",
    RarityLevels = { Common = {}, Rare = {}, Epic = {}, Heroic = {} },
    AddIncomingDamageModifiers = { TrapDamageTakenMultiplier = 0.4 } },
  SiblingTrait = { Name = "SiblingTrait", RarityLevels = { Common = {}, Heroic = {} } },
  ZeusWeaponTrait = { Name = "ZeusWeaponTrait", Slot = "Melee", RarityLevels = { Common = {} } },
  OtherWeaponTrait = { Name = "OtherWeaponTrait", Slot = "Melee", RarityLevels = { Common = {} } },
  SwordDoubleDashAttackTrait = { Name = "SwordDoubleDashAttackTrait", RequiredWeapon = "SwordWeapon",
    AddOutgoingDamageModifiers = { ValidWeaponMultiplier = 1.2 } },
}
LootData = { TrialUpgrade = { PermanentTraits = { "ChaosBlessingTrapDamageTrait" },
  TemporaryTraits = { "ChaosCurseTrapDamageTrait" } } }
ScreenAnchors = {}
function wait(duration) coroutine.yield({ wait = duration }) end
function waitScreenTime(duration) coroutine.yield({ wait = duration, screenTime = true }) end
local function resumeNative(co, destination)
  local ok, value = coroutine.resume(co)
  assert(ok, value)
  if coroutine.status(co) ~= "dead" and value and value.wait then
    table.insert(destination, { thread = co, screenTime = value.screenTime,
      resumeTime = (value.screenTime and _screenTime or _worldTime) + value.wait })
  end
end
function thread(fn, ...)
  local args = table.pack(...)
  resumeNative(coroutine.create(function() fn(table.unpack(args, 1, args.n)) end), _threads)
end
local function tick()
  fixture.ticks = fixture.ticks + 1
  if fixture.paused then return end
  local command = runtime.traitCommand
  if fixture.stopAfterStart and command and command.state == "running" then return end
  _worldTime, _screenTime = _worldTime + 0.1, _screenTime + 0.1
  for _, info in pairs(_threads) do
    local now = info.screenTime and _screenTime or _worldTime
    if coroutine.status(info.thread) ~= "dead" and info.resumeTime < now then
      resumeNative(info.thread, _workingThreads)
    else table.insert(_workingThreads, info) end
  end
  _threads, _workingThreads = _workingThreads, {}
  if closeYieldEvent and command and command.state == "running" then
    assert(ScreenAnchors.TraitTrayScreen and not ScreenAnchors.TraitTrayScreen.CanClose)
    assert(not command.mutationStarted)
    local event = closeYieldEvent
    closeYieldEvent = nil
    event()
    fixture.nativeEvents = (fixture.nativeEvents or 0) + 1
  end
  if fixture.saveEachTick and command then
    Save()
    fixture.saveSnapshots = fixture.saveSnapshots or {}
    table.insert(fixture.saveSnapshots, { menuOpen = ScreenAnchors.TraitTrayScreen ~= nil,
      state = command.state, snapshot = copy(_saveData) })
  end
end
function CloseScreen(componentIds, delay)
  if delay ~= nil and delay > 0 then wait(delay) end
  waitScreenTime(0.2)
end
function CloseAdvancedTooltipScreen()
  if not ScreenAnchors.TraitTrayScreen or not ScreenAnchors.TraitTrayScreen.CanClose then return end
  ScreenAnchors.TraitTrayScreen.CanClose = false
  fixture.closes = fixture.closes + 1
  CloseScreen({}, 0.05)
  ScreenAnchors.TraitTrayScreen = nil
end
function AreTraitsIdentical(left, right) return left.Name == right.Name end
function UpdateHeroTraitDictionary()
  local cache = {}
  for _, trait in pairs(CurrentRun.Hero.Traits) do
    cache[trait.Name] = cache[trait.Name] or {}
    table.insert(cache[trait.Name], trait)
  end
  CurrentRun.Hero.TraitDictionary = cache
end
function GetTraitNameCount(unit, name)
  local group = unit.TraitDictionary[name]
  return group and #group or 0
end
function HeroHasTrait(name) return CurrentRun.Hero.TraitDictionary[name] ~= nil end
function GetProcessedTraitData(args)
  local trait = copy(TraitData[args.TraitName])
  trait.Rarity = args.Rarity
  if trait.AddIncomingDamageModifiers then
    trait.AddIncomingDamageModifiers.TrapDamageTakenMultiplier = args.Rarity == "Heroic" and 0.049 or 0.4
  end
  return trait
end
function RemoveTraitData(unit, selected, args)
  for index, trait in pairs(unit.Traits) do
    if trait == selected then unit.Traits[index] = nil; break end
  end
  if not (args and args.SkipUIUpdate) then UpdateHeroTraitDictionary() end
  if selected.AddIncomingDamageModifiers then
    for index, data in pairs(unit.IncomingDamageModifiers) do
      if data.Name == selected.Name then table.remove(unit.IncomingDamageModifiers, index); break end
    end
  end
  if selected.AddOutgoingDamageModifiers then
    for index, data in pairs(unit.OutgoingDamageModifiers) do
      if data.Name == selected.Name then table.remove(unit.OutgoingDamageModifiers, index); break end
    end
  end
end
function RemoveWeaponTrait(name)
  fixture.removals = fixture.removals + 1
  while HeroHasTrait(name) do RemoveTraitData(CurrentRun.Hero, CurrentRun.Hero.TraitDictionary[name][1]) end
  if TraitData[name].Slot == "Melee" then
    local dependents = {}
    for _, trait in pairs(CurrentRun.Hero.Traits) do
      if trait.RequiredWeapon == "SwordWeapon" then table.insert(dependents, trait) end
    end
    for _, trait in ipairs(dependents) do RemoveTraitData(CurrentRun.Hero, trait, { SkipUIUpdate = true }) end
    for _, trait in ipairs(dependents) do AddTraitToHero({ TraitData = trait, SkipPriorityTray = true }) end
    UpdateHeroTraitDictionary()
  end
end
function AddTraitData(unit, data)
  local trait = copy(data)
  local nextIndex = 1
  while unit.Traits[nextIndex] do nextIndex = nextIndex + 1 end
  unit.Traits[nextIndex] = trait
  if ScreenAnchors.TraitTrayScreen then CloseAdvancedTooltipScreen() end
  UpdateHeroTraitDictionary()
  if trait.AddIncomingDamageModifiers then
    local modifier = copy(trait.AddIncomingDamageModifiers)
    modifier.Name = trait.Name
    table.insert(unit.IncomingDamageModifiers, modifier)
  end
  if trait.AddOutgoingDamageModifiers then
    local modifier = copy(trait.AddOutgoingDamageModifiers)
    modifier.Name = trait.Name
    table.insert(unit.OutgoingDamageModifiers, modifier)
  end
  fixture.additions = fixture.additions + 1
end
function AddTraitToHero(args)
  AddTraitData(CurrentRun.Hero, args.TraitData or GetProcessedTraitData({
    Unit = CurrentRun.Hero, TraitName = args.TraitName, Rarity = args.Rarity }))
end
function TraitUIUpdateText(trait) end
function UpdateTraitNumber(trait) end
function UpdateMoneyUI() end
AddTraitToHero({ TraitName = "TrapDamageTrait", Rarity = "Common" })
AddTraitToHero({ TraitName = "SiblingTrait", Rarity = "Common" })
fixture.additions = 0
function FixtureInspect()
  return runtime.json({ fixture = fixture, saved = _saveData,
    run = CurrentRun, menuOpen = ScreenAnchors.TraitTrayScreen ~= nil,
    propertyDepth = runtime.propertyDepth, queued = #_threads,
    receipt = runtime.traitCommand and runtime.trait_command_result(runtime.traitCommand.id) })
end
function FixtureControl(name, value) fixture[name] = value end
function FixtureDuringClose(source) closeYieldEvent = assert(load(source, "fixture-native-event")) end
while true do
  local line = io.read("*l")
  if not line then break end
  local source = assert(load("return " .. line))()
  local ok, value = pcall(assert(load(source, "fixture-expression")))
  if ok then io.write("OK\t", value, "\n")
  else io.write("ERROR\t", tostring(value):gsub("[\r\n]", " "), "\n") end
  io.flush()
  if ok then tick() end
end
"""


class LuaSession:
    def __init__(self):
        env = dict(os.environ, MGT_HADES_LUA=str(RUNTIME_LUA))
        self.process = subprocess.Popen(
            [LUA, "-e", FIXTURE], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, env=env,
        )
        self.counter = 0

    def exchange(self, source):
        self.process.stdin.write(lua_literal(source) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        assert line, self.process.stderr.read()
        status, text = line.rstrip("\n").split("\t", 1)
        if status == "ERROR":
            raise RuntimeError(text)
        return json.loads(text)

    def inspect(self, prefix=""):
        return self.exchange((prefix + "; " if prefix else "") + "return FixtureInspect()")

    def traits(self):
        return self.exchange("return MacGamingTrainerHades.json(MacGamingTrainerHades.status().traits)")

    def submit_and_wait(self, method, args, *, max_ticks=20):
        self.counter += 1
        cid = f"cmd-{self.counter}"
        packed = ", ".join(lua_literal(a) for a in args)
        receipt = self.exchange(
            f"return MacGamingTrainerHades.json(MacGamingTrainerHades.submit_trait_command("
            f"{lua_literal(cid)}, {lua_literal(method)}, table.pack({packed})))"
        )
        for _ in range(max_ticks):
            if receipt["state"] in ("complete", "error", "cancelled", "unknown"):
                return cid, receipt
            receipt = self.exchange(
                f"return MacGamingTrainerHades.json(MacGamingTrainerHades.trait_command_result({lua_literal(cid)}))"
            )
        return cid, receipt

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=5)
        assert self.process.returncode == 0, self.process.stderr.read()
        self.process.stdout.close()
        self.process.stderr.close()


def boon(rows, name):
    return next(row for row in rows if row["name"] == name)


# 1. Menu-open update waits for CloseScreen yields, preserves save cleanliness, and is idempotent.
for menu_open in (False, True):
    s = LuaSession()
    try:
        before = s.traits()
        if menu_open:
            s.inspect("ScreenAnchors.TraitTrayScreen={CanClose=true}; FixtureControl(\"saveEachTick\",true)")
        cid, receipt = s.submit_and_wait("update_trait", [boon(before, "TrapDamageTrait")["instanceId"], "Heroic", 1])
        assert receipt["state"] == "complete", receipt
        after = s.traits()
        assert boon(after, "TrapDamageTrait")["rarity"] == "Heroic"
        assert boon(after, "SiblingTrait")["rarity"] == "Common"
        obs = s.inspect("Save()")
        assert not obs["menuOpen"] and obs["propertyDepth"] == 0
        assert obs["fixture"]["removals"] == 1 and obs["fixture"]["additions"] == 1
        if menu_open:
            during = [r for r in obs["fixture"]["saveSnapshots"].values() if r["menuOpen"]]
            assert len(during) >= 2, "save did not observe menu-close yields"
        dup = s.exchange(
            f"return MacGamingTrainerHades.json(MacGamingTrainerHades.submit_trait_command({lua_literal(cid)}, \"update_trait\", {{}}))"
        )
        assert dup["state"] == "complete" and s.inspect()["fixture"]["removals"] == 1
    finally:
        s.close()

# 2. Eligibility change during CloseScreen yield refuses before mutating.
s = LuaSession()
try:
    s.inspect("CurrentRun.Hero.Weapons={SwordWeapon=true,BowWeapon=true}")
    cid, receipt = s.submit_and_wait("add_trait", ["SwordDoubleDashAttackTrait", "Common", 1])
    assert receipt["state"] == "complete", receipt
    s.inspect("ScreenAnchors.TraitTrayScreen={CanClose=true}; FixtureDuringClose(\"CurrentRun.Hero.Weapons={}\")")
    cid, receipt = s.submit_and_wait("update_trait", [boon(s.traits(), "SwordDoubleDashAttackTrait")["instanceId"], "Common", 1])
    assert receipt["state"] == "error" and receipt["mutationStarted"] is False, receipt
    assert "traitWeaponRequired" in receipt.get("error", ""), receipt
    obs = s.inspect()
    assert obs["fixture"]["nativeEvents"] == 1 and obs["propertyDepth"] == 0
finally:
    s.close()

# 3. Weapon removal rebuilds dependent Hammer after menu teardown completes.
s = LuaSession()
try:
    s.inspect("CurrentRun.Hero.Weapons.SwordWeapon=true")
    for name in ("ZeusWeaponTrait", "SwordDoubleDashAttackTrait"):
        _, r = s.submit_and_wait("add_trait", [name, "Common", 1])
        assert r["state"] == "complete", r
    s.inspect("ScreenAnchors.TraitTrayScreen={CanClose=true}; FixtureControl(\"saveEachTick\",true)")
    _, r = s.submit_and_wait("remove_trait", [boon(s.traits(), "ZeusWeaponTrait")["instanceId"]])
    assert r["state"] == "complete", r
    obs = s.inspect()
    snaps = list(obs["fixture"]["saveSnapshots"].values())
    assert any(row["menuOpen"] and row["state"] == "running" for row in snaps)
    for row in snaps:
        hero = row["snapshot"]["CurrentRun"]["Hero"]
        names = {t["Name"] for t in hero["Traits"].values()}
        assert names == set(hero["TraitDictionary"])
        expected = {"TrapDamageTrait", "SiblingTrait", "SwordDoubleDashAttackTrait"}
        if row["menuOpen"]:
            expected.add("ZeusWeaponTrait")
        assert names == expected
    assert not obs["menuOpen"] and obs["propertyDepth"] == 0
finally:
    s.close()

print("hades_boon_edit_lifecycle_ok")
