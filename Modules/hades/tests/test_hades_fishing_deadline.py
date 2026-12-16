"""Exercise Hades I's native fishing listener and independent Pact countdown offline."""

from pathlib import Path
import subprocess

from hades_lua_fixture import LUA, NATIVE

RUNTIME = Path(__file__).resolve().parents[1] / "backend/runtime.lua"
JOURNEY = r'''
local run = CurrentRun
local unit = run.Hero
run.CurrentRoom = {}
run.BiomeTime, run.GameplayTime = 31, 7
local runtime = assert(loadfile("backend/runtime.lua"))()
local status = runtime.configure({autoFishing = true, freezeTightDeadline = true})
assert(status.dormantFeatures.autoFishing and status.dormantFeatures.freezeTightDeadline)

-- The native waiter stays registered for manual presses and cancellation.
-- Only the waiter advances presentation and records the game's outcome.
local listener, result, signals = nil, nil, 0
function WaitForFishingInput(point)
  assert(not listener)
  listener = function()
    unit.FishingInput = true
    result = {point, unit.FishingState}
    listener = nil
  end
  return point
end
function notifyExistingWaiters(name)
  assert(name == "FishingInput" and listener)
  signals = signals + 1
  listener()
end
function IsBiomeTimerPaused() return run.CurrentRoom.nativePause == true end
function UpdateTimers(elapsed)
  run.GameplayTime = run.GameplayTime + elapsed
  if run.ActiveBiomeTimer and not IsBiomeTimerPaused() then
    run.BiomeTime = run.BiomeTime - elapsed
  end
end
-- Main.lua runs the timer callback before resuming any ready threads,
-- including the cast whose Perfect wait expires at 0.34 s.
local function frame(elapsed)
  UpdateTimers(elapsed)
  if elapsed > 0.34 and not unit.FishingInput and unit.FishingState == "Perfect" then
    unit.FishingState = "Good"
  end
end
local function cast()
  unit.FishingStarted, unit.FishingInput, unit.FishingState = true, false, "TooEarly"
  result = nil
  assert(WaitForFishingInput(23) == 23 and listener)
end
status = runtime.status()
assert(status.activeFeatures.autoFishing and status.dormantFeatures.freezeTightDeadline)
cast()
for i = 1, 3 do frame(0.1); assert(not result and signals == 0) end
unit.FishingState = "Perfect"
frame(0.8)
assert(result[1] == 23 and result[2] == "Perfect" and signals == 1)
frame(0.8)
assert(signals == 1, "catch was not consumed")
cast()
listener()
frame(0.8)
assert(result[2] == "TooEarly" and signals == 1)
cast()
unit.FishingStarted = false
unit.FishingState = "Perfect"
frame(0.8)
assert(not result and signals == 1)
listener()
cast()
run.CurrentRoom = {}
unit.FishingState = "Perfect"
frame(0.8)
assert(not result and signals == 1)
listener()
cast()
runtime.set_feature("autoFishing", false)
unit.FishingState = "Perfect"
frame(0.8)
assert(not result and unit.FishingState == "Good")
listener()
cast()
runtime.set_feature("autoFishing", true)
unit.FishingState = "Perfect"
frame(0.8)
assert(result[2] == "Perfect" and signals == 2)
run.GameplayTime = 7

assert(not IsBiomeTimerPaused())
run.ActiveBiomeTimer = true
assert(runtime.status().activeFeatures.freezeTightDeadline)
UpdateTimers(5)
assert(run.BiomeTime == 31 and run.GameplayTime == 12)
run.BiomeTime = run.BiomeTime + 300
UpdateTimers(1)
assert(run.BiomeTime == 331 and run.GameplayTime == 13)
CurrentDeathAreaRoom = {}
status = runtime.set_feature("autoFishing", true)
assert(status.dormantFeatures.autoFishing and status.dormantFeatures.freezeTightDeadline)
assert(not IsBiomeTimerPaused())
CurrentDeathAreaRoom = nil
cast()
run.CurrentRoom.nativePause = true
status = runtime.disable_all()
assert(not status.features.autoFishing and not status.features.freezeTightDeadline)
assert(IsBiomeTimerPaused())
unit.FishingState = "Perfect"
frame(0)
assert(not result and signals == 2)
run.CurrentRoom.nativePause = false
UpdateTimers(2)
assert(run.BiomeTime == 329 and run.GameplayTime == 15)
'''

subprocess.run([LUA, "-"], input=NATIVE + JOURNEY, text=True, check=True, cwd=RUNTIME.parents[1])
print("hades_auto_fishing_tight_deadline_ok")
