"""Hades II named encounter one-shot commits only when the native NPC appears."""

import subprocess
import tempfile
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
LUA = require_lua52("Hades II named encounter native commit")
BASE = (
    (FIXTURES / "gathering_room_model.lua")
    .read_text(encoding="utf-8")
    .split("local nativeCreate = CreateRoom")[0]
)
MODEL = (FIXTURES / "occurrence_routing_model.lua").read_text(encoding="utf-8")

scenario = r"""
setRoomSet("F")
CurrentRun.CurrentRoom.LegalEncounters = { "CombatNormal", "NemesisCombatF" }
setOccurrence("npc:Nemesis", "record-commit")

local selected = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(selected.Name == "NemesisCombatF", "requested eligible encounter was not selected")
assert(M.nextOccurrenceTarget == "npc:Nemesis"
    and M.nextOccurrenceToken == "record-commit"
    and M.lastConsumedNextOccurrenceToken == nil,
  "ChooseEncounter consumed the one-shot before the native NPC appearance")

RecordEncounter(CurrentRun, { Name = "CombatNormal" })
assert(M.nextOccurrenceTarget == "npc:Nemesis"
    and M.lastConsumedNextOccurrenceToken == nil,
  "an unrelated native encounter record consumed the pending target")

RecordEncounter(CurrentRun, selected)
assert(CurrentRun.EncountersOccurredCache.NemesisCombatF == 1,
  "fixture did not execute the native occurrence record")
assert(M.nextOccurrenceToken == "record-commit", "native RecordEncounter consumed before spawn")
selected.SpawnsSkipped = true
HandleNemesisCombatSpawn(selected)
assert(M.nextOccurrenceToken == "record-commit", "skipped spawn consumed the occurrence")
selected.SpawnsSkipped = false
HandleNemesisCombatSpawn(selected)
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil
    and M.lastConsumedNextOccurrenceToken == "record-commit",
  "matching native reinforcement did not consume the exact request")
M.dispatch("cancel_world_occurrence", {
  leaseToken = "record-commit", requestId = "cancel-after-spawn", includeCatalogs = false,
})

-- Cancellation after selection but before native appearance must remain authoritative.
setOccurrence("npc:Nemesis", "cancel-before-record")
local cancelled = ChooseEncounter(CurrentRun, CurrentRun.CurrentRoom)
assert(cancelled.Name == "NemesisCombatF"
    and M.nextOccurrenceTarget == "npc:Nemesis"
    and M.lastConsumedNextOccurrenceToken == "record-commit")
M.dispatch("cancel_world_occurrence", {
  leaseToken = M.nextOccurrenceToken,
  requestId = "cancel-before-record-action",
  includeCatalogs = false,
})
RecordEncounter(CurrentRun, cancelled)
HandleNemesisCombatSpawn(cancelled)
assert(M.nextOccurrenceTarget == nil and M.nextOccurrenceToken == nil
    and M.lastConsumedNextOccurrenceToken == "record-commit",
  "recording an encounter after explicit cancellation synthesized a receipt")

print("hades2_occurrence_record_commit_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-occurrence-record-") as directory:
    script = Path(directory) / "occurrence_record_commit.lua"
    script.write_text(BASE + MODEL + scenario, encoding="utf-8")
    result = subprocess.run(
        [
            LUA,
            str(script),
            str(ROOT / "Modules/hades2/backend/runtime/hades.lua"),
            str(RESIDENT_DISPATCH_CONTRACT),
        ],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "hades2_occurrence_record_commit_ok" in result.stdout

print("hades2_occurrence_record_commit_ok")
