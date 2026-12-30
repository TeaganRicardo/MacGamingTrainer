# mgt-portable: isolated
"""Verify Hades II resident action ledger, catalog projection, and paging semantics."""

import json
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from lua_runtime_support import require_lua52

OFFLINE_RESIDENT = ROOT / "Modules/hades2/tests/fixtures/offline_resident.lua"
RUNTIME_LUA = ROOT / "Modules/hades2/runtime/hades.lua"


def run_lua(script, *, catalog_count="2"):
    prelude = f"""
do
  local orig_arg = arg
  arg = {{ {json.dumps(str(RUNTIME_LUA))}, "1", "1", {json.dumps(catalog_count)}, "2", "load" }}
  dofile({json.dumps(str(OFFLINE_RESIDENT))})
  arg = orig_arg
end
local spawn = SpawnObstacle
fixtureEffects = 0
SpawnObstacle = function(...)
  fixtureEffects = fixtureEffects + 1
  CurrentRun.Hero.Health = CurrentRun.Hero.Health - 10
  return spawn(...)
end
local M = __MacGamingTrainerV1
local function emit(label, value)
  print(label .. "\\t" .. M.json(value))
end
local function readAllCatalogPages(gen, limit)
  local firstRaw = M.encodeCatalogSnapshot(gen, limit)
  local first = firstRaw
  if not first:find('"__trainerStatusPage"', 1, true) then
    return first, 1
  end
  local parts = {{}}
  local offset = 0
  local pages = 0
  local raw = first
  while true do
    pages = pages + 1
    print("page\\t" .. raw)
    -- Stop once the caller decodes and reassembles; Lua helper tracks offset via totalBytes check.
    local chunk = raw:match('"__trainerStatusPage":"(.-)","offset"')
    assert(chunk ~= nil, "missing __trainerStatusPage")
    -- Reassemble in Python for full JSON unescaping.
    return nil, pages
  end
end
"""
    proc = subprocess.run(
        [require_lua52("action observation"), "-"],
        input=prelude + "\n" + script,
        text=True,
        capture_output=True,
        check=True,
        timeout=15,
    )
    out = {}
    pages = []
    for line in proc.stdout.splitlines():
        if "\t" in line:
            label, payload = line.split("\t", 1)
            if label == "page":
                pages.append(json.loads(payload))
            else:
                out[label] = json.loads(payload)
    if pages:
        out["pages"] = pages
    return out


class ActionObservationTests(unittest.TestCase):
    def test_catalog_projection_has_no_live_state_or_receipt(self):
        out = run_lua(r"""
local projection = M.catalogProjection.snapshot()
emit("projection", projection)
emit("effects_before", { count = fixtureEffects })
local status = M.dispatch("status", { includeCatalogs = false })
emit("status", status)
emit("gen", { value = M.traitInventoryGeneration })
""")
        projection = out["projection"]
        self.assertEqual(set(projection), {"boons", "rewards", "nativeRarityOrder", "occurrenceTargets"})
        self.assertTrue(projection["rewards"])
        self.assertEqual(out["effects_before"]["count"], 0)

        status = out["status"]
        self.assertIn("worldActions", status)
        self.assertNotIn("rewards", status)
        self.assertIsInstance(out["gen"]["value"], str)

    def test_separate_catalog_read_pages_utf8_and_rejects_stale_generation(self):
        out = run_lua(r"""
local gen = M.traitInventoryGeneration
local snapshot = M.catalogProjection.snapshot
M.catalogProjection.snapshot = function()
  local result = snapshot()
  result.fixtureText = string.rep('祝福🌙"\n', 25000)
  return result
end
print("stale\t" .. M.encodeCatalogSnapshot("old-generation", 16384))
local limit = 16384
local raw = M.encodeCatalogSnapshot(gen, limit)
local offset = 0
local count = 0
while true do
  count = count + 1
  print("page\t" .. raw)
  local total = tonumber(raw:match('"totalBytes":(%d+)'))
  if not total then break end
  local body = raw:match('"__trainerStatusPage":"(.-)"')
  -- Advance using Python-side check; Lua just emits raw pages from readCatalogPage.
  break
end
emit("meta", { generation = gen })
""")
        self.assertEqual(out["stale"], {"catalogUnavailable": True})
        first = out["pages"][0]
        self.assertIn("__trainerStatusPage", first)
        gen = out["meta"]["generation"]
        total_bytes = first["totalBytes"]
        assembled = first["__trainerStatusPage"]
        # Read remaining pages in a fresh Lua run via offset stepping.
        chunks = [assembled]
        offset = len(assembled.encode("utf-8"))
        while offset < total_bytes:
            step = run_lua(rf"""
local gen = M.traitInventoryGeneration
local snapshot = M.catalogProjection.snapshot
M.catalogProjection.snapshot = function()
  local result = snapshot()
  result.fixtureText = string.rep('祝福🌙"\n', 25000)
  return result
end
M.encodeCatalogSnapshot(gen, 16384)
print("page\t" .. M.readCatalogPage(gen, {offset}, 16384))
""")
            page = step["pages"][0]
            self.assertEqual(page["offset"], offset)
            chunks.append(page["__trainerStatusPage"])
            offset += len(page["__trainerStatusPage"].encode("utf-8"))
        catalog = json.loads("".join(chunks))
        self.assertGreater(len(chunks), 1)
        self.assertEqual(catalog["fixtureText"], '祝福🌙"\n' * 25_000)
        self.assertEqual(catalog["catalogGeneration"], gen)

    def test_large_catalog_loads_separately_without_status_payload(self):
        out = run_lua(
            r"""
local gen = M.traitInventoryGeneration
local status = M.dispatch("status", { includeCatalogs = false })
emit("status_meta", { gen = gen, hasRewards = status.rewards ~= nil })
local raw = M.encodeCatalogSnapshot(gen, 1024 * 1024)
print("catalog_raw\t" .. raw)
""",
            catalog_count="768",
        )
        native_rewards = [
            row for row in out["catalog_raw"]["rewards"] if row.get("acquisitionMode") == "ordinaryNative"
        ]
        self.assertEqual(len(native_rewards), 768)
        self.assertEqual(out["status_meta"]["gen"], out["catalog_raw"]["catalogGeneration"])
        self.assertFalse(out["status_meta"]["hasRewards"])

    def test_preflight_refusal_and_normal_action(self):
        out = run_lua(r"""
local badOk, badErr = pcall(M.dispatch, "spawn_reward", { reward = "not-a-reward", requestId = "bad" })
assert(not badOk and badErr)
emit("after_bad", { effects = fixtureEffects })
local reply = M.dispatch("spawn_reward", { reward = "MetaCurrencyDrop", requestId = "first" })
emit("reply", { outcome = reply.lastAction.outcome, health = reply.health, effects = fixtureEffects })
""")
        self.assertEqual(out["after_bad"]["effects"], 0)
        self.assertEqual(out["reply"]["outcome"], "completed")
        self.assertEqual(out["reply"]["health"], 90)
        self.assertEqual(out["reply"]["effects"], 1)

    def test_receipt_survives_state_build_and_serialization_errors(self):
        for fault in ("state", "json"):
            with self.subTest(fault=fault):
                out = run_lua(rf"""
assert(M.dispatch("status", {{ includeCatalogs = false }}).health == 100)
local fingerprint, jsonFn = M.observationRetention.resourceFingerprint, M.json
M.observationRetention.resourceFingerprint = function(...)
  if fixtureEffects > 0 and "{fault}" == "state" then
    M.observationRetention.resourceFingerprint = fingerprint
    error("instrumented post-action state failure")
  end
  return fingerprint(...)
end
M.json = function(value)
  if value.requestId and value.health ~= nil and "{fault}" == "json" then
    error("instrumented action observation encode failure")
  end
  return jsonFn(value)
end
local reply = M.dispatch("spawn_reward", {{ reward = "MetaCurrencyDrop", requestId = "first" }})
local encoded = M.encodeObservation(reply)
print("encoded\t" .. encoded)
emit("after_fault", {{ effects = fixtureEffects, health = CurrentRun.Hero.Health }})
M.json = jsonFn
M.observationRetention.resourceFingerprint = fingerprint
local dup = M.dispatch("spawn_reward", {{ reward = "MetaCurrencyDrop", requestId = "first" }})
emit("dup", {{ duplicate = dup.duplicate, outcome = dup.actionOutcome, effects = fixtureEffects }})
""")
                self.assertIn("instrumented", out["encoded"]["__trainerActionObservationError"])
                self.assertEqual(out["encoded"]["lastAction"]["outcome"], "completed")
                self.assertEqual(out["encoded"]["lastAction"]["requestId"], "first")
                self.assertFalse(out["encoded"]["runtimeOutcomeUnknown"])
                self.assertEqual(out["after_fault"]["effects"], 1)
                self.assertEqual(out["after_fault"]["health"], 90)
                self.assertTrue(out["dup"]["duplicate"])
                self.assertEqual(out["dup"]["outcome"], "completed")
                self.assertEqual(out["dup"]["effects"], 1)

    def test_large_action_preserves_a_single_terminal_receipt(self):
        out = run_lua(r"""
local limit, id = 262144, "奖励🌙"
local params = { reward = "MetaCurrencyDrop", requestId = id, includeCatalogs = false }
local first = M.observe("spawn_reward", params, "generation", nil)
first.extra = string.rep('祝福🌙"\n', 30000)
local encoded = M.encodeObservation(first, limit)
emit("size", { bytes = #encoded, original = #M.json(first) })
print("encoded\t" .. encoded)
local duplicate = M.observe("spawn_reward", params, "generation", nil)
emit("again", { effects = fixtureEffects, duplicate = duplicate.duplicate, outcome = duplicate.actionOutcome })
""")
        self.assertGreater(out["size"]["original"], 262144)
        self.assertLessEqual(out["size"]["bytes"], 262144)
        receipt = out["encoded"]
        self.assertNotIn("__trainerStatusPage", receipt)
        self.assertIn("__trainerActionObservationError", receipt)
        self.assertEqual(receipt["requestId"], "奖励🌙")
        self.assertEqual(receipt["lastAction"]["requestId"], receipt["requestId"])
        self.assertEqual(receipt["lastAction"]["command"], "spawn_reward")
        self.assertEqual(receipt["lastAction"]["outcome"], "completed")
        self.assertTrue(receipt["applied"])
        self.assertFalse(receipt["runtimeOutcomeUnknown"])
        self.assertEqual(out["again"], {"effects": 1, "duplicate": True, "outcome": "completed"})

    def test_oversized_non_action_mutations_page_the_original_observation(self):
        for kind in ("direct", "batch", "lock_resource", "lock_rerolls"):
            with self.subTest(kind=kind):
                script = r"""
local limit, generation = 262144, "generation"
local call = { command = "set_vital", params = { vital = "health", field = "current", value = 81, includeCatalogs = false } }
local reply
if "KIND" == "batch" then
  reply = M.observeBatch({ call }, false, generation, nil)
elseif "KIND" == "direct" then
  reply = M.observe(call.command, call.params, generation, nil)
else
  ShowRerollUI = function() end
  reply = M.observe("KIND", { resource = "MetaCurrency", locked = true, includeCatalogs = false,
                              requestId = "lock" }, generation, nil)
end
reply.extra = string.rep('祝福🌙"\n', 30000)
local expected = M.json(reply)
local pageFragment
local json = M.json
M.json = function(row)
  if type(row) == "table" and row.__trainerStatusPage then pageFragment = row.__trainerStatusPage end
  return json(row)
end
local bytes, offset, count = {}, 0, 0
local page = M.encodeObservation(reply, limit)
CurrentRun.Hero.Health = 54
repeat
  assert(#page <= limit and pageFragment and #pageFragment > 0)
  print("page\t" .. page)
  count, offset = count + 1, offset + #pageFragment
  bytes[count] = pageFragment
  if offset < #expected then page = M.readStatusPage(offset, limit) end
until offset >= #expected
local repeatFinal = pcall(M.readStatusPage, 0, limit)
emit("meta", { identical = table.concat(bytes) == expected, repeatFinal = repeatFinal,
               current = CurrentRun.Hero.Health, count = count })
"""
                out = run_lua(script.replace("KIND", kind))
                self.assertTrue(out["meta"]["identical"])
                self.assertFalse(out["meta"]["repeatFinal"])
                self.assertEqual(out["meta"]["current"], 54)
                self.assertGreater(out["meta"]["count"], 1)
                payload = "".join(page["__trainerStatusPage"] for page in out["pages"])
                state = json.loads(payload)
                if kind == "lock_resource":
                    self.assertEqual(state["residentDesiredLocks"]["resourceLocks"]["MetaCurrency"], 100)
                elif kind == "lock_rerolls":
                    self.assertEqual(state["residentDesiredLocks"]["rerollsLock"], 10)
                else:
                    self.assertEqual(state["health"], 81)
                self.assertEqual(len(payload.encode()), out["pages"][0]["totalBytes"])

    def test_unencodable_receipt_marks_terminal_action_unknown(self):
        out = run_lua(r"""
M.dispatch("status", { includeCatalogs = false })
local jsonFn = M.json
M.json = function(value)
  if value.requestId then error("instrumented action receipt encode failure") end
  return jsonFn(value)
end
local ok = pcall(function()
  local reply = M.dispatch("spawn_reward", { reward = "MetaCurrencyDrop", requestId = "first" })
  return M.encodeObservation(reply)
end)
M.json = jsonFn
emit("result", {
  ok = ok,
  effects = fixtureEffects,
  terminalActionUnknown = M.terminalActionUnknown == true,
})
""")
        self.assertEqual(out["result"]["effects"], 1)
        self.assertTrue(out["result"]["terminalActionUnknown"])


if __name__ == "__main__":
    unittest.main()
