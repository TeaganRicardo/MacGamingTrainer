"""Hades II Vow of Time: native balance, lock scope and durable replay."""

import sys
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from games.hades2.adapter import Hades2Adapter, clear_active
from games.hades2.command_contract import Hades2CommandContract
from games.hades2.desired_reconciliation import Hades2DesiredStateReconciler
from games.hades2.preferences import Hades2PreferenceStore
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
from lua_runtime_support import require_lua52

class Probe:
    def execute(self, command, params):
        return command, params

contract = Hades2CommandContract(Probe())
for seconds in (0, 1, 300, 999999):
    command, params = contract.dispatch(
        "set_counter", {"counter": "biomeTime", "value": seconds}, "biome-time-test"
    )
    assert command == "set_counter"
    assert params == {"counter": "biomeTime", "value": seconds}
for invalid in (-1, 0.25, 1000000, True, float("inf"), "360"):
    try:
        contract.dispatch("set_counter", {"counter": "biomeTime", "value": invalid}, "biome-invalid")
    except Exception:
        pass
    else:
        raise AssertionError(("invalid seconds accepted", invalid))
for locked in (True, False):
    command, params = contract.dispatch("lock_biome_time", {"locked": locked}, "lock-biome-test")
    assert command == "lock_biome_time" and params == {"locked": locked}
for invalid in (0, 1, None, "true"):
    try:
        contract.dispatch("lock_biome_time", {"locked": invalid}, "bad-lock")
    except Exception:
        pass
    else:
        raise AssertionError(("invalid lock accepted", invalid))

assert Hades2PreferenceStore.defaults()["biomeTimerFrozen"] is False
assert Hades2PreferenceStore.normalize({"biomeTimerFrozen": True})["biomeTimerFrozen"] is True
assert Hades2PreferenceStore.normalize({"biomeTimerFrozen": 1})["biomeTimerFrozen"] is False

with tempfile.TemporaryDirectory(prefix="mgt-biome-timer-projection-") as temporary:
    adapter = Hades2Adapter(
        context=hades2_adapter_context(temporary),
        resident_session=FakeResidentSession(),
        time_warp_controller=FakeTimeWarpController(),
    )
    adapter.state.update(biomeTime=150, biomeTimeLocked=False)
    adapter.preferences = Hades2PreferenceStore.normalize({"biomeTimerFrozen": True})
    adapter._overlay_preferences()
    assert adapter.state["biomeTimeLocked"] is False and adapter.state["biomeTime"] == 150
    assert adapter.state["desiredLocks"]["biomeTime"] is True
    clear_active(adapter.state, preserve_desired=True)
    assert adapter.state["biomeTime"] is None and adapter.state["biomeTimeLocked"] is False
    adapter._overlay_preferences()
    assert adapter.state["biomeTimeLocked"] is False and adapter.state["biomeTime"] is None
    assert adapter.state["desiredLocks"]["biomeTime"] is True
    adapter.preferences["biomeTimerFrozen"] = False
    adapter._overlay_preferences()
    assert adapter.state["biomeTimeLocked"] is False
    assert adapter.state["desiredLocks"]["biomeTime"] is False

diff = Hades2DesiredStateReconciler(None)
def biome_actions(desired, observed):
    return [
        action for action in diff._diff(desired, observed, force_full=False)
        if action.command == "lock_biome_time"
    ]
assert not biome_actions({"biomeTimerFrozen": False}, {})
assert [(a.params, a.mismatch) for a in biome_actions({"biomeTimerFrozen": True}, {"biomeTimeLocked": False})] == [
    ({"locked": True}, "biomeTimer")
]
assert [a.params for a in biome_actions({"biomeTimerFrozen": False}, {"biomeTimeLocked": True})] == [
    {"locked": False}
]
assert diff._owner_available(
    biome_actions({"biomeTimerFrozen": True}, {"biomeTimeLocked": False})[0],
    {"capabilities": {"setFeature": True}},
)

source = (ROOT / "Modules/hades2/backend/runtime/hades.lua").read_text(encoding="utf-8")
assert "setBiomeTime = " in source and "biomeTimeLocked = M.biomeTimerFrozen" in source
assert 'if command == "set_counter" then' in source
assert 'if command == "lock_biome_time" then' in source
assert 'lock_biome_time = true' in source
assert source.count("result = M.updateWithBiomeTimerLock(original, elapsed)") == 2
begin = source.index("  function M.updateWithBiomeTimerLock(original, elapsed)")
end = source.index("  local function synchronize()", begin)
helper = source[begin:end]

# Run the *production helper* against a tiny native UpdateTimers model. This
# tests IGT independence, carried region grants, failure cleanup and unfreeze.
lua = require_lua52("Vow of Time ownership test")
script = """
local M = { biomeTimerFrozen = true }
local CurrentRun = { ActiveBiomeTimer = true, BiomeTime = 120, GameplayTime = 5 }
local function finite(n)
  return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end
""" + helper + """
local function native(elapsed)
  CurrentRun.GameplayTime = CurrentRun.GameplayTime + elapsed
  if CurrentRun.ActiveBiomeTimer then CurrentRun.BiomeTime = CurrentRun.BiomeTime - elapsed end
end
M.updateWithBiomeTimerLock(native, 10)
assert(CurrentRun.BiomeTime == 120 and CurrentRun.GameplayTime == 15)
assert(CurrentRun.ActiveBiomeTimer == true)
CurrentRun.BiomeTime = math.max(CurrentRun.BiomeTime, 0) + 300
M.updateWithBiomeTimerLock(native, 20)
assert(CurrentRun.BiomeTime == 420 and CurrentRun.GameplayTime == 35)
M.biomeTimerFrozen = false
M.updateWithBiomeTimerLock(native, 20)
assert(CurrentRun.BiomeTime == 400 and CurrentRun.GameplayTime == 55)
M.biomeTimerFrozen = true
local ok = pcall(function()
  M.updateWithBiomeTimerLock(function(_) error("native failure") end, 1)
end)
assert(not ok and CurrentRun.ActiveBiomeTimer == true)
CurrentRun.BiomeTime = -2
M.updateWithBiomeTimerLock(native, 1)
assert(CurrentRun.BiomeTime == -3)
CurrentRun = { ActiveBiomeTimer = true, BiomeTime = 300, GameplayTime = 0 }
M.updateWithBiomeTimerLock(native, 5)
assert(CurrentRun.BiomeTime == 300 and CurrentRun.GameplayTime == 5)
print("biome_timer_lua_ok")
"""
with tempfile.TemporaryDirectory(prefix="mgt-biome-timer-") as temp:
    path = Path(temp) / "biome_timer.lua"
    path.write_text(script, encoding="utf-8")
    proc = subprocess.run([lua, str(path)], capture_output=True, text=True, timeout=15)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "biome_timer_lua_ok" in proc.stdout

view = (ROOT / "Modules/hades2/frontend/Views/Hades2ValuesSection.swift").read_text(encoding="utf-8")
model = (ROOT / "Modules/hades2/frontend/Hades2Model.swift").read_text(encoding="utf-8")
navigation = (ROOT / "Modules/hades2/frontend/Services/Hades2WorkbenchNavigation.swift").read_text(encoding="utf-8")
assert r'ForEach(Hades2ExpandedMetric.order, id: \.self)' in view
assert ".biomeTime," in navigation
assert "text(metric.titleKey)" in view
assert 'case .biomeTime: "hades2.metric.biomeTime"' in navigation
assert "locked: model.biomeTimeLocked" in view
assert "enabled: model.canEditBiomeTime" in view
assert "lockEditable: model.canChangeBiomeTimeLock(!model.biomeTimeLocked)" in view
assert 'case .biomeTime = edit' in model
assert 'static func parseBiomeTime(_ text: String)' in model
print("hades2_biome_timer_contract_ok")
