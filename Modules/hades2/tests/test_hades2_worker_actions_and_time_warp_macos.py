"""Swift-vs-Python live Lua 5.2 parity for #1504/#1505 actions and #1506 Time Warp lifecycle."""

from __future__ import annotations

import copy
import json
import os
from pathlib import Path
import sys
import tempfile
from typing import Any

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend"), str(ROOT / "tests"), str(MODULE / "tests")]

from core.protocol import JsonlRequestRouter  # noqa: E402
from core.resident_source import resident_source  # noqa: E402
from games.hades2.adapter import Hades2Adapter  # noqa: E402
from hades2_adapter_fixture import hades2_adapter_context  # noqa: E402
from lua_runtime_support import require_lua52  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from test_hades2_worker_connected_settings_macos import (  # noqa: E402
    _build_worker,
    _normalize_reply as _normalize,
    _PythonLiveLuaTransport,
    _SwiftWorkerClient,
)


def _run_python(
    root: Path, lua_bin: str, fixture_script: Path, runtime_script: Path, requests: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    py_data = root / "py-data"
    py_data.mkdir(parents=True, exist_ok=True)
    transport = _PythonLiveLuaTransport(lua_bin, fixture_script, runtime_script)
    try:
        context = hades2_adapter_context(py_data)
        adapter = Hades2Adapter(
            context=context,
            transport=transport,
            time_warp_controller=transport.speed,
            game_path=root / "Fixture.app",
            identity=lambda pid: "live-lua-A",
        )
        adapter.runtime.set_game_path(root / "Fixture.app")
        router = JsonlRequestRouter(adapter, save_data_root=root / "py-save", target_running_probe=lambda: True)
        return [router.handle(copy.deepcopy(req)) for req in requests]
    finally:
        transport.close()


def _run_swift(
    worker: Path,
    root: Path,
    lua_bin: str,
    fixture_script: Path,
    runtime_script: Path,
    requests: list[dict[str, Any]],
    *,
    home_name: str = "sw-home",
    extra_env: dict[str, str] | None = None,
) -> list[dict[str, Any]]:
    sw_home = root / home_name
    sw_home.mkdir(parents=True, exist_ok=True)
    env = dict(
        os.environ,
        HOME=str(sw_home),
        CFFIXED_USER_HOME=str(sw_home),
        MGT_LIVE_LUA_BIN=lua_bin,
        MGT_LIVE_LUA_FIXTURE=str(fixture_script),
        MGT_LIVE_LUA_RUNTIME=str(runtime_script),
        MGT_LIVE_MODULE_DIR=str(MODULE),
        MGT_LIVE_PID="4242",
    )
    if extra_env:
        env.update(extra_env)
    replies: list[dict[str, Any]] = []
    with _SwiftWorkerClient(worker, root, env) as client:
        for req in requests:
            replies.append(client.call(req))
    return replies


def _run_suite(root: Path) -> dict[str, Any]:
    lua_bin = require_lua52("Hades II actions and Time Warp parity")
    worker = _build_worker(root)
    runtime_script = root / "runtime.lua"
    runtime_script.write_text(
        resident_source((MODULE / "backend/runtime/hades.lua").read_text(encoding="utf-8")),
        encoding="utf-8",
    )
    fixture_script = FIXTURES / "offline_resident.lua"

    # Part 1: Swift-vs-Python live Lua 5.2 parity across all 18 #1504/#1505 commands
    # (validation errors + live Lua execution/refusals + duplicate requestId).
    init_py = _run_python(
        root / "probe", lua_bin, fixture_script, runtime_script, [{"id": "00", "command": "status", "params": {}}]
    )
    sample_trait = init_py[0]["result"]["currentRunTraits"][0]
    stale_trait = {
        "generationId": "stale-gen",
        "runId": sample_trait["runId"],
        "instanceId": sample_trait["instanceId"],
        "trait": sample_trait["name"],
        "family": sample_trait["family"],
        "expectedLevel": sample_trait["level"],
        "expectedSameNameCount": sample_trait["sameNameCount"],
        "expectedRarity": sample_trait["rarity"],
    }

    requests: list[dict[str, Any]] = [
        {"id": "01-status", "command": "status", "params": {}},
        # #1504 Rewards & Chaos pair & special choices & sell traits
        {"id": "02-spawn-empty", "command": "spawn_reward", "params": {"reward": ""}},
        {
            "id": "03-spawn-bad-force",
            "command": "spawn_reward",
            "params": {"reward": "MetaCurrencyDrop", "force": "yes"},
        },
        {
            "id": "04-spawn-bad-rarity",
            "command": "spawn_reward",
            "params": {"reward": "MetaCurrencyDrop", "rarity": ""},
        },
        {"id": "05-spawn-bad-level", "command": "spawn_reward", "params": {"reward": "MetaCurrencyDrop", "level": 0}},
        {"id": "06-spawn-live", "command": "spawn_reward", "params": {"reward": "MetaCurrencyDrop"}},
        {"id": "07-chaos-missing", "command": "acquire_chaos_pair", "params": {"blessing": "B", "curse": ""}},
        {
            "id": "08-chaos-bad-enc",
            "command": "acquire_chaos_pair",
            "params": {"blessing": "B", "curse": "C", "encounters": 101},
        },
        {"id": "09-chaos-live", "command": "acquire_chaos_pair", "params": {"blessing": "ChaosB", "curse": "ChaosC"}},
        {"id": "10-sell-traits", "command": "open_sell_traits", "params": {}},
        {"id": "11-special-empty", "command": "open_special_choice", "params": {"source": ""}},
        {"id": "12-special-live", "command": "open_special_choice", "params": {"source": "Echo"}},
        # #1504 Trait mutations
        {"id": "13-trait-lvl-bad", "command": "set_trait_level", "params": dict(stale_trait, targetLevel=1)},
        {"id": "14-trait-lvl-stale", "command": "set_trait_level", "params": dict(stale_trait, targetLevel=3)},
        {"id": "15-trait-rar-bad", "command": "set_trait_rarity", "params": dict(stale_trait, rarity="Mythic")},
        {"id": "16-trait-rar-stale", "command": "set_trait_rarity", "params": dict(stale_trait, rarity="Epic")},
        {
            "id": "17-trait-uses-missing",
            "command": "set_trait_remaining_uses",
            "params": dict(stale_trait, targetRemainingUses=5),
        },
        {
            "id": "18-trait-uses-bad",
            "command": "set_trait_remaining_uses",
            "params": dict(stale_trait, expectedRemainingUses=3, targetRemainingUses=0),
        },
        {
            "id": "19-trait-uses-stale",
            "command": "set_trait_remaining_uses",
            "params": dict(stale_trait, expectedRemainingUses=3, targetRemainingUses=5),
        },
        {"id": "20-trait-expire-missing", "command": "expire_trait", "params": dict(stale_trait)},
        {
            "id": "21-trait-expire-stale",
            "command": "expire_trait",
            "params": dict(stale_trait, expectedRemainingUses=2),
        },
        {"id": "22-trait-remove-missing", "command": "remove_trait", "params": {"trait": "Foo"}},
        {"id": "23-trait-remove-stale", "command": "remove_trait", "params": dict(stale_trait)},
        {"id": "24-trait-advance-stale", "command": "advance_trait_lifecycle", "params": dict(stale_trait)},
        # #1505 Room activities, garden, and world choices
        {
            "id": "25-gather-bad-fam",
            "command": "generate_gathering",
            "params": {"family": "bogus", "scopeToken": "tok"},
        },
        {"id": "26-gather-bad-tok", "command": "generate_gathering", "params": {"family": "fishing", "scopeToken": ""}},
        {
            "id": "27-gather-stale",
            "command": "generate_gathering",
            "params": {"family": "fishing", "scopeToken": "tok-1"},
        },
        {"id": "28-chaos-gate-bad", "command": "generate_chaos_gate", "params": {"scopeToken": ""}},
        {"id": "29-chaos-gate-stale", "command": "generate_chaos_gate", "params": {"scopeToken": "tok-1"}},
        {
            "id": "30-facility-bad-id",
            "command": "generate_chamber_facility",
            "params": {"facility": "123-bad", "scopeToken": "tok-1"},
        },
        {
            "id": "31-facility-stale",
            "command": "generate_chamber_facility",
            "params": {"facility": "WellShop", "scopeToken": "tok-1"},
        },
        {"id": "32-garden-bad", "command": "mature_garden", "params": {"scopeToken": ""}},
        {"id": "33-garden-stale", "command": "mature_garden", "params": {"scopeToken": "tok-1"}},
        {"id": "34-occ-apply-bad", "command": "apply_world_occurrence", "params": {"target": ""}},
        {"id": "35-occ-apply-live", "command": "apply_world_occurrence", "params": {"target": "npc:Nemesis"}},
        {"id": "36-occ-cancel-bad", "command": "cancel_world_occurrence", "params": {"leaseToken": ""}},
        {"id": "37-occ-cancel-stale", "command": "cancel_world_occurrence", "params": {"leaseToken": "lease-1"}},
        {"id": "38-exit-apply-bad-door", "command": "apply_world_exit", "params": {"doorToken": "", "room": "combat"}},
        {"id": "39-exit-apply-bad-room", "command": "apply_world_exit", "params": {"doorToken": "d1", "room": ""}},
        {
            "id": "40-exit-apply-bad-rew",
            "command": "apply_world_exit",
            "params": {"doorToken": "d1", "room": "combat", "reward": ""},
        },
        {
            "id": "41-exit-apply-stale",
            "command": "apply_world_exit",
            "params": {"doorToken": "d1", "room": "combat", "reward": "WeaponUpgrade"},
        },
        {"id": "42-exit-cancel-bad", "command": "cancel_world_exit", "params": {"doorToken": "d1", "leaseToken": ""}},
        {
            "id": "43-exit-cancel-stale",
            "command": "cancel_world_exit",
            "params": {"doorToken": "d1", "leaseToken": "lease-1"},
        },
        # Exact duplicate replay on Router
        {"id": "06-spawn-live", "command": "spawn_reward", "params": {"reward": "MetaCurrencyDrop"}},
    ]

    py_replies = _run_python(root, lua_bin, fixture_script, runtime_script, requests)
    sw_replies = _run_swift(worker, root, lua_bin, fixture_script, runtime_script, requests)

    assert len(py_replies) == len(sw_replies) == len(requests)
    for req, py_reply, sw_reply in zip(requests, py_replies, sw_replies, strict=True):
        left = _normalize(py_reply)
        right = _normalize(sw_reply)
        assert left["ok"] == right["ok"], (req["id"], left, right)
        assert left.get("targetScope") == right.get("targetScope"), (
            req["id"],
            left.get("targetScope"),
            right.get("targetScope"),
        )
        if not left["ok"]:
            assert left["error"] == right["error"], (req["id"], left["error"], right["error"])
        else:
            py_res = left["result"]
            sw_res = right["result"]
            diffs = {
                k: (py_res.get(k), sw_res.get(k))
                for k in sorted(py_res.keys() | sw_res.keys())
                if py_res.get(k) != sw_res.get(k)
            }
            assert not diffs, (req["id"], req["command"], diffs)

    # Part 2: Controlled live Lua tests for Trait Tray handoff, action_observation_failed,
    # live trait level mutation, and outcome_unknown tainting (#1504/#1505) + Time Warp (#1506).
    ctrl_file = root / "ctrl.txt"
    ctrl_file.write_text("", encoding="utf-8")
    controlled_lua = root / "controlled_actions_fixture.lua"
    controlled_lua.write_text(
        f"""
local base = assert(loadfile({json.dumps(str(fixture_script))}))
local _orig_lines = io.lines
io.lines = function() return function() return nil end end
base()
io.lines = _orig_lines

local controlPath = {json.dumps(str(ctrl_file))}
local function takeControl()
  local f = io.open(controlPath, "r")
  if not f then return nil end
  local cmd = f:read("*a")
  f:close()
  if cmd and cmd ~= "" then
    local w = io.open(controlPath, "w")
    if w then w:close() end
    return cmd:gsub("^%s+", ""):gsub("%s+$", "")
  end
  return nil
end

local closeRequests = 0
local closeAfter = 0
thread = function(work, screen) work(screen) end
TraitTrayScreenClose = function(screen)
  closeRequests = closeRequests + 1
  screen.Closing = true
  closeAfter = 1
end

local originalJSON = function(v) return "{{}}" end
local obsErrorOnce = false
local unknownOnce = false
local realTraitHookInstalled = false

for line in io.lines() do
  local _, _, literal = line:match("^([^\\t]+)\\t([^\\t]+)\\t(.*)$")
  local source = assert(load("return " .. literal, "fixture literal", "t", _G))()
  if closeAfter > 0 then
    closeAfter = closeAfter - 1
    if closeAfter == 0 then ActiveScreens.TraitTrayScreen = nil end
  end
  local ctrl = takeControl()
  if ctrl == "open-tray" then
    ActiveScreens.TraitTrayScreen = {{ Closing = false }}
  elseif ctrl == "obs-error-once" then
    obsErrorOnce = true
  elseif ctrl == "unknown-once" then
    unknownOnce = true
  elseif ctrl == "enable-trait-level" then
    -- Provide native IncreaseTraitLevel hook so set_trait_level succeeds on live trait.
    IncreaseTraitLevel = function(trait, stacks)
      trait.StackNum = (trait.StackNum or 1) + (stacks or 1)
      return trait
    end
  end

  local ok, value
  if obsErrorOnce then
    obsErrorOnce = false
    local reqId = source:match('%["requestId"%]="([^"]+)"') or "req"
    local payload = {{
      __trainerActionObservationError = "synthetic post-action observation error",
      requestId = reqId,
      actionOutcome = "completed",
      applied = true,
      duplicate = false,
      lastAction = {{ requestId = reqId, command = "spawn_reward", outcome = "completed", duplicate = false }},
      runtimeOutcomeUnknown = false,
    }}
    ok, value = true, originalJSON(payload)
  elseif unknownOnce then
    unknownOnce = false
    local reqId = source:match('%["requestId"%]="([^"]+)"') or "req"
    local payload = {{
      requestId = reqId,
      actionOutcome = "outcome_unknown",
      applied = false,
      duplicate = false,
      lastAction = {{ requestId = reqId, command = "spawn_reward", outcome = "outcome_unknown", duplicate = false }},
      runtimeOutcomeUnknown = true,
      status = "ready",
      scene = "run",
      capabilities = {{ setFeature = true }},
      __trainerObservation = {{ generation = __MacGamingTrainerV1.traitInventoryGeneration, revision = 9999, retained = {{}} }},
    }}
    ok, value = true, originalJSON(payload)
  else
    local chunk, err = load(source, "controlled", "t", _G)
    if not chunk then
      ok, value = false, tostring(err)
    else
      ok, value = pcall(chunk)
    end
  end
  if __MacGamingTrainerV1 and __MacGamingTrainerV1.json then
    originalJSON = __MacGamingTrainerV1.json
  end
  io.write(originalJSON({{ ok = ok, text = ok and value or tostring(value) }}) .. "\\n")
  io.flush()
end
""",
        encoding="utf-8",
    )

    tw_state_file = root / "tw-state.json"
    tw_state_file.write_text(json.dumps({"speed": 1.0, "calls": []}), encoding="utf-8")
    sw_home2 = root / "sw-home-2"
    sw_home2.mkdir(parents=True, exist_ok=True)
    env2 = dict(
        os.environ,
        HOME=str(sw_home2),
        CFFIXED_USER_HOME=str(sw_home2),
        MGT_LIVE_LUA_BIN=lua_bin,
        MGT_LIVE_LUA_FIXTURE=str(controlled_lua),
        MGT_LIVE_LUA_RUNTIME=str(runtime_script),
        MGT_LIVE_MODULE_DIR=str(MODULE),
        MGT_LIVE_PID="4242",
        MGT_LIVE_TIME_WARP_STATE=str(tw_state_file),
    )

    with _SwiftWorkerClient(worker, root, env2) as client:
        # 1. Initial status observes Time Warp speed (1.0)
        st = client.call({"id": "tw-01", "command": "status", "params": {}})
        assert st["ok"] is True, st
        assert st["result"]["featureSupport"]["gameSpeed"] is True, st
        assert st["result"]["activeFeatures"]["gameSpeed"] is False, st
        assert st["result"]["runtimeDiagnostics"]["gameSpeedMethod"] == "processTimeWarp", st
        assert st["result"]["runtimeDiagnostics"]["gameSpeedAppliedValue"] == 1.0, st

        # 2. Live set_desired("gameSpeed") applies via Time Warp (0.0 freeze & 2.5x)
        r_freeze = client.call(
            {"id": "tw-02", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 0.0}}
        )
        assert r_freeze["ok"] is True and r_freeze["result"]["activeFeatures"]["gameSpeed"] is True, r_freeze
        assert json.loads(tw_state_file.read_text(encoding="utf-8"))["speed"] == 0.0

        r_bad = client.call(
            {"id": "tw-03", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 10.1}}
        )
        assert r_bad["ok"] is False and r_bad["error"]["presentation"] == "hades2.error.gameSpeedRange", r_bad

        r_fast = client.call(
            {"id": "tw-04", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 2.5}}
        )
        assert r_fast["ok"] is True and r_fast["result"]["runtimeDiagnostics"]["gameSpeedAppliedValue"] == 2.5, r_fast
        assert json.loads(tw_state_file.read_text(encoding="utf-8"))["speed"] == 2.5

        # 3. runtime_reset invalidates generation -> set_desired stores without calling Time Warp until next status
        rr = client.call({"id": "tw-05", "command": "runtime_reset", "params": {}})
        assert rr["ok"] is True, rr
        r_pending = client.call(
            {"id": "tw-06", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 3.0}}
        )
        assert r_pending["ok"] is True, r_pending
        assert json.loads(tw_state_file.read_text(encoding="utf-8"))["speed"] == 2.5, (
            "Time Warp applied before generation verified"
        )
        st_after = client.call({"id": "tw-07", "command": "status", "params": {}})
        assert st_after["ok"] is True and st_after["result"]["activeFeatures"]["gameSpeed"] is True, st_after
        assert st_after["result"]["runtimeDiagnostics"]["gameSpeedAppliedValue"] == 3.0, st_after
        assert json.loads(tw_state_file.read_text(encoding="utf-8"))["speed"] == 3.0

        # 4. Trait Tray handoff on a #1504 mutation closes the tray and executes cleanly
        ctrl_file.write_text("enable-trait-level", encoding="utf-8")
        st_live = client.call({"id": "tr-01", "command": "status", "params": {}})
        live_trait = st_live["result"]["currentRunTraits"][0]
        ctrl_file.write_text("open-tray", encoding="utf-8")
        tr_up = client.call(
            {
                "id": "tr-02",
                "command": "set_trait_level",
                "params": {
                    "generationId": live_trait["generationId"],
                    "runId": live_trait["runId"],
                    "instanceId": live_trait["instanceId"],
                    "trait": live_trait["name"],
                    "family": live_trait["family"],
                    "expectedLevel": live_trait["level"],
                    "expectedSameNameCount": live_trait["sameNameCount"],
                    "expectedRarity": live_trait["rarity"],
                    "targetLevel": live_trait["level"] + 1,
                },
            }
        )
        assert tr_up["ok"] is True, tr_up
        assert tr_up["result"]["actionOutcome"] == "completed", tr_up
        updated_trait = next(
            t for t in tr_up["result"]["currentRunTraits"] if t["instanceId"] == live_trait["instanceId"]
        )
        assert updated_trait["level"] == live_trait["level"] + 1, updated_trait

        # 5. Confirmed action with failed observation -> action_observation_failed carrying receipt, next status succeeds
        ctrl_file.write_text("obs-error-once", encoding="utf-8")
        obs_fail = client.call({"id": "ac-01", "command": "spawn_reward", "params": {"reward": "MetaCurrencyDrop"}})
        assert obs_fail["ok"] is False and obs_fail["error"]["code"] == "action_observation_failed", obs_fail
        assert obs_fail["state"]["actionOutcome"] == "completed" and obs_fail["state"]["applied"] is True, obs_fail
        st_recover = client.call({"id": "ac-02", "command": "status", "params": {}})
        assert st_recover["ok"] is True, st_recover

        # 6. time_warp_set_failed on set_desired preserves pending desired & reports structured presentation
        tw_doc = json.loads(tw_state_file.read_text(encoding="utf-8"))
        tw_doc["nextSetError"] = {
            "code": "time_warp_set_failed",
            "presentation": "host.timeWarp.error.setFailed",
            "arguments": ["-7"],
            "diagnostic": "synthetic driver failure",
        }
        tw_state_file.write_text(json.dumps(tw_doc), encoding="utf-8")
        r_tw_err = client.call(
            {"id": "tw-08", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 4.0}}
        )
        assert r_tw_err["ok"] is True, r_tw_err
        assert r_tw_err["result"]["featureErrorPresentations"]["gameSpeed"] == {
            "presentation": "host.timeWarp.error.setFailed",
            "arguments": ["-7"],
        }, r_tw_err

        # 7. time_warp_unsupported during reconciliation keeps session alive and replays Lua features
        assert client.call(
            {"id": "tw-09", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )["ok"]
        tw_doc = json.loads(tw_state_file.read_text(encoding="utf-8"))
        tw_doc["nextSetError"] = {
            "code": "time_warp_unsupported",
            "presentation": "host.timeWarp.error.noClockBindings",
            "arguments": [],
        }
        tw_state_file.write_text(json.dumps(tw_doc), encoding="utf-8")
        st_unsup = client.call({"id": "tw-10", "command": "status", "params": {}})
        assert st_unsup["ok"] is True, st_unsup
        assert st_unsup["result"]["activeFeatures"]["infiniteHealth"] is True, st_unsup
        assert st_unsup["result"]["featureErrorPresentations"]["gameSpeed"]["presentation"] == (
            "host.timeWarp.error.noClockBindings"
        ), st_unsup

        # 8. disable_all resets Time Warp to 1.0 and cleans up Lua features
        da = client.call({"id": "tw-11", "command": "disable_all", "params": {}})
        assert da["ok"] is True, da
        assert da["result"]["activeFeatures"]["gameSpeed"] is False, da
        assert da["result"]["activeFeatures"]["infiniteHealth"] is False, da
        assert json.loads(tw_state_file.read_text(encoding="utf-8"))["speed"] == 1.0

        # 9. Set non-1.0 speed then exit cleanly (worker EOF) -> automatically resets speed to 1.0!
        assert client.call({"id": "tw-12", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 2.0}})[
            "ok"
        ]
        assert json.loads(tw_state_file.read_text(encoding="utf-8"))["speed"] == 2.0

    # After graceful worker EOF, speed was reset to 1.0!
    after_eof = json.loads(tw_state_file.read_text(encoding="utf-8"))
    assert after_eof["speed"] == 1.0, after_eof
    assert "reset-on-close:1.0" in after_eof["calls"], after_eof

    # 10. Tainted (outcome_unknown) action blocks further writes AND skips speed reset on EOF!
    tw_state_file.write_text(json.dumps({"speed": 2.0, "calls": []}), encoding="utf-8")
    sw_home3 = root / "sw-home-3"
    sw_home3.mkdir(parents=True, exist_ok=True)
    env3 = dict(env2, HOME=str(sw_home3), CFFIXED_USER_HOME=str(sw_home3))
    with _SwiftWorkerClient(worker, root, env3) as client:
        assert client.call({"id": "u-01", "command": "status", "params": {}})["ok"]
        assert client.call({"id": "u-02", "command": "set_desired", "params": {"feature": "gameSpeed", "value": 2.0}})[
            "ok"
        ]
        ctrl_file.write_text("unknown-once", encoding="utf-8")
        unk = client.call({"id": "u-03", "command": "spawn_reward", "params": {"reward": "MetaCurrencyDrop"}})
        assert unk["ok"] is False and unk["error"]["code"] == "outcome_unknown", unk
        blocked = client.call({"id": "u-04", "command": "spawn_reward", "params": {"reward": "MetaCurrencyDrop"}})
        assert blocked["ok"] is False and blocked["error"]["code"] in ("outcome_unknown", "restart_required"), blocked

    after_tainted = json.loads(tw_state_file.read_text(encoding="utf-8"))
    assert after_tainted["speed"] == 2.0, after_tainted
    assert "close:no-reset" in after_tainted["calls"], after_tainted

    return {"parityCommands": len(requests), "lifecycleChecks": 10}


def main() -> None:
    if len(sys.argv) == 3 and sys.argv[1] == "--owned":
        summary = _run_suite(Path(sys.argv[2]))
        print("hades2_worker_actions_and_time_warp_macos_ok", json.dumps(summary, sort_keys=True))
        return
    with tempfile.TemporaryDirectory(prefix="h2-1504-1506-") as td:
        root = Path(td).resolve()
        launch_fixture(
            [sys.executable, __file__, "--owned", str(root)],
            journey="hades2.worker.actions_and_time_warp",
            provisional=True,
            check=True,
        )


if __name__ == "__main__":
    main()
