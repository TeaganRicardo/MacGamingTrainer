"""Verify Hades II resident Lua nullable runtime observation semantics over real JSON."""

import json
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

local M = __MacGamingTrainerV1
local function emit(label)
  print(label .. "\t" .. M.json(M.dispatch("status", { includeCatalogs = false })))
end

CurrentRun.Hero.Traits = { { Slot = "Spell", PreEquipWeapons = { "HexWeapon" } } }
emit("first")

CurrentRun.Hero.Traits = {}
emit("raw")

local observedRun = CurrentRun
CurrentRun.Hero.Health = 77
CurrentRun.Hero.HealthBuffer = 12
CurrentRun.SpellCharge = 19
GameState.Resources.Money = 21
emit("live")

CurrentRun.Hero.ObjectId = nil
emit("unbound")

CurrentRun = nil
CurrentHubRoom = {}
emit("hub")

CurrentHubRoom = nil
emit("menu")

CurrentRun = observedRun
CurrentRun.Hero.ObjectId = 2
CurrentRun.Hero.Health = 0
CurrentRun.Hero.Mana = 0
CurrentRun.Hero.HealthBuffer = nil
CurrentRun.SpellCharge = 0
CurrentRun.NumRerolls = 0
GameState.Resources.Money = nil
emit("zero")

CurrentRun.Hero.Mana = nil
CurrentRun.Hero.MaxMana = nil
CurrentRun.SpellCharge = nil
emit("sparse")
"""

fixture = HARNESS[:HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]
proc = subprocess.run(
    [require_lua52("nullable runtime observation"), "-", ROOT / "Modules/hades2/runtime/hades.lua",
     RESIDENT_DISPATCH_CONTRACT],
    input=fixture + "\n" + SCRIPT,
    text=True,
    capture_output=True,
    check=True,
    timeout=10,
)
snapshots = {}
for line in proc.stdout.splitlines():
    if "\t" in line:
        label, payload = line.split("\t", 1)
        snapshots[label] = json.loads(payload)

hero_metrics = ("health", "maxHealth", "mana", "maxMana", "availableMana", "totalMaxMana",
                "armor", "spellCharge", "spellChargeCost")

first = snapshots["first"]
assert first["spellChargeCost"] == 20
assert "boons" not in first and "rewards" not in first

raw = snapshots["raw"]
assert "spellChargeCost" in raw and raw["spellChargeCost"] is None, "absent Hex omitted its nullable cost"
assert "boons" not in raw and "rewards" not in raw
assert "nextRoomReward" not in raw and "nextOccurrenceTarget" not in raw
assert isinstance(raw["worldActions"], dict) and isinstance(raw["worldActions"].get("exits"), list)
assert "lastAction" in raw and raw["lastAction"] is None
assert "currentRunTraitsReason" in raw

live = snapshots["live"]
assert live["health"] == 77 and live["armor"] == 12 and live["spellCharge"] == 19

unbound = snapshots["unbound"]
assert {key: unbound[key] for key in hero_metrics} == dict.fromkeys(hero_metrics)
assert not unbound["capabilities"]["setHealth"] and not unbound["capabilities"]["setSpellCharge"]
assert unbound["rerolls"] == live["rerolls"] and unbound["money"] == 21, (
    "retiring Hero must not invalidate independently owned run/inventory values"
)

hub = snapshots["hub"]
assert all(hub[key] is None for key in (*hero_metrics, "rerolls"))
assert hub["money"] == 21 and hub["capabilities"]["setResource"]

menu = snapshots["menu"]
assert menu["money"] is None and not menu["capabilities"]["setResource"]

zero = snapshots["zero"]
assert all(zero[key] == 0 for key in ("health", "mana", "armor", "spellCharge", "rerolls", "money"))
assert zero["maxHealth"] == 100 and zero["availableMana"] == 50

sparse = snapshots["sparse"]
assert all(sparse[key] is None for key in ("mana", "maxMana", "availableMana", "totalMaxMana", "spellCharge"))
assert sparse["health"] == 0 and sparse["armor"] == 0 and sparse["rerolls"] == 0

print("hades2_nullable_runtime_observation_ok")
