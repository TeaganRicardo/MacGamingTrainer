"""Verify Hades II resident Lua vital-lock ordering, clamping, and reservation bounds."""

from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from fixtures.reroll_base import HARNESS
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

SCRIPT = r"""
UpdateHealthUI = function() end
UpdateWeaponMana = function() end
UpdateManaMeterUI = function() end
GetHeroMaxAvailableMana = function()
  return math.max(0, CurrentRun.Hero.MaxMana - (CurrentRun.Hero.ReservedMana or 0))
end
GetWeaponData = function() return {} end
GetManaSpendCost = function() return 20 end
Damage = function(hero, args)
  hero.Health = math.max(args.MinHealth or 0, hero.Health - args.DamageAmount)
end
SacrificeHealth = function() end
ManaDelta = function(delta) CurrentRun.Hero.Mana = CurrentRun.Hero.Mana + delta end

local M = __MacGamingTrainerV1
local function send(command, params)
  return M.dispatch(command, params or {})
end
local function observe()
  return send("status", { includeCatalogs = false })
end

observe()
for _, pair in ipairs({ { "health", "infiniteHealth" }, { "mana", "infiniteMana" } }) do
  local vital, feature = pair[1], pair[2]
  for _, lock_first in ipairs({ true, false }) do
    send("set_vital", { vital = vital, field = "current", value = 31 })
    local state
    if lock_first then
      send("lock_vital", { vital = vital, locked = true })
      state = send("set_feature", { feature = feature, value = true })
    else
      send("set_feature", { feature = feature, value = true })
      state = send("lock_vital", { vital = vital, locked = true })
    end
    assert(state[vital .. "Locked"] and state.activeFeatures[feature])
    UpdateTimers(0)
    local captured = observe()[vital]
    local expected = (vital == "mana" and not lock_first) and 50 or 31
    assert(captured == expected, vital .. " lock_first=" .. tostring(lock_first) .. " got " .. tostring(captured))

    state = send("set_vital", { vital = vital, field = "current", value = 19 })
    assert(state[vital] == 19)
    if vital == "health" then
      Damage(CurrentRun.Hero, { DamageAmount = 8 })
      assert(CurrentRun.Hero.Health == 19)
    else
      ManaDelta(-8)
      assert(CurrentRun.Hero.Mana == 50)
    end
    UpdateTimers(0)
    assert(observe()[vital] == 19, "timer did not reapply the fixed target")

    if lock_first then
      state = send("set_feature", { feature = feature, value = false })
      assert(state[vital .. "Locked"] and not state.activeFeatures[feature] and state[vital] == 19)
      send("lock_vital", { vital = vital, locked = false })
    else
      state = send("lock_vital", { vital = vital, locked = false })
      assert(not state[vital .. "Locked"] and state.activeFeatures[feature])
      send("set_feature", { feature = feature, value = false })
    end
  end
end

-- Clamping against native maxHealth and updating maxHealth clamps the target.
send("lock_vital", { vital = "health", locked = true })
local clamped = send("set_vital", { vital = "health", field = "current", value = 200 })
assert(clamped.health == 100, "requested 200 overwrote native clamped health 100")
clamped = send("set_vital", { vital = "health", field = "max", value = 40 })
assert(clamped.health == 40 and clamped.maxHealth == 40)
UpdateTimers(0)
assert(observe().health == 40)

-- Clamping against available mana when ReservedMana is active, including dynamic changes.
CurrentRun.Hero.Mana = 30
CurrentRun.Hero.ReservedMana = 20
send("lock_vital", { vital = "mana", locked = true })
local mana = send("set_vital", { vital = "mana", field = "current", value = 100 })
assert(mana.mana == 30 and mana.availableMana == 30)
mana = send("set_vital", { vital = "mana", field = "max", value = 25 })
assert(mana.mana == 5 and mana.availableMana == 5)

CurrentRun.Hero.ReservedMana = 24
UpdateTimers(0)
assert(observe().mana == 1, "increasing ReservedMana did not lower attainable mana lock")
"""

fixture = HARNESS[:HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]
subprocess.run(
    [require_lua52("vital lock observation"), "-", ROOT / "Modules/hades2/runtime/hades.lua",
     RESIDENT_DISPATCH_CONTRACT],
    input=fixture + "\n" + SCRIPT,
    text=True,
    check=True,
    timeout=10,
)
print("hades2_vital_lock_observation_ok")
