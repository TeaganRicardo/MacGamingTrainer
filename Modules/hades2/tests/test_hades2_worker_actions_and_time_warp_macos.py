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

    review_checks = _run_review_regressions(worker, root, env2, ctrl_file, tw_state_file)

    return {"parityCommands": len(requests), "lifecycleChecks": 10, "reviewRegressions": review_checks}


def _run_review_regressions(
    worker: Path,
    root: Path,
    base_env: dict[str, str],
    ctrl_file: Path,
    tw_state_file: Path,
) -> int:
    """Regression coverage for the 9 Important post-cutover review findings on #1648."""
    checks = 0

    def make_env(home_name: str, state_path: Path) -> tuple[Path, dict[str, str]]:
        home = root / home_name
        home.mkdir(parents=True, exist_ok=True)
        env = dict(
            base_env,
            HOME=str(home),
            CFFIXED_USER_HOME=str(home),
            MGT_LIVE_CONNECT_MODE="1",
            MGT_LIVE_FIXTURE_STATE=str(state_path),
        )
        return home, env

    # 1. Settings chosen on a fresh install before first Connect must reach the game.
    tw_state_file.write_text(json.dumps({"speed": 1.0, "calls": []}), encoding="utf-8")
    state1 = root / "rev-state-1.json"
    state1.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False}), encoding="utf-8")
    home1, env1 = make_env("rev-home-1", state1)
    assert not (hades2_adapter_context(home1).data_dir / "desired-state.json").exists()
    with _SwiftWorkerClient(worker, root, env1) as client:
        set_before = client.call(
            {"id": "r1-01", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )
        assert set_before["ok"] is True, set_before
        conn = client.call({"id": "r1-02", "command": "connect", "params": {}})
        assert conn["ok"] is True and conn["result"]["activeFeatures"]["infiniteHealth"] is True, conn
        st = client.call({"id": "r1-03", "command": "status", "params": {}})
        assert st["ok"] is True and st["result"]["activeFeatures"]["infiniteHealth"] is True, st
    checks += 1

    # 2. Failed disable_all with an ordinary Lua error keeps the live game connected.
    # 3. disable_all right after runtime_reset (including attachedPid) recovers generation and succeeds.
    # 4. diagnostics after an unnoticed Lua generation reset marks preferences dirty so next status restores them.
    # 5. Direct connect after a game restart (new PID/identity, no scan/status first) reconciles saved settings.
    tw_state_file.write_text(json.dumps({"speed": 1.0, "calls": []}), encoding="utf-8")
    state2 = root / "rev-state-2.json"
    state2.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False}), encoding="utf-8")
    _, env2 = make_env("rev-home-2", state2)
    with _SwiftWorkerClient(worker, root, env2) as client:
        assert client.call({"id": "r2-01", "command": "connect", "params": {}})["ok"]
        assert client.call(
            {"id": "r2-02", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )["ok"]
        state2.write_text(
            json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False, "failNextCommand": "disable_all"}),
            encoding="utf-8",
        )
        da_err = client.call({"id": "r2-03", "command": "disable_all", "params": {}})
        assert da_err["ok"] is False and da_err["error"]["code"] == "lua_error", da_err
        assert da_err["state"]["connected"] is True and da_err["state"]["status"] == "ready", da_err
        checks += 1

        # Re-enable infiniteHealth, send runtime_reset, then disable_all with attachedPid.
        assert client.call(
            {"id": "r2-04", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )["ok"]
        assert client.call({"id": "r2-05", "command": "runtime_reset", "params": {}})["ok"]
        da_after_reset = client.call({"id": "r2-06", "command": "disable_all", "params": {"attachedPid": 4242}})
        assert da_after_reset["ok"] is True and da_after_reset["result"]["status"] == "ready", da_after_reset
        assert da_after_reset["result"]["activeFeatures"]["infiniteHealth"] is False, da_after_reset
        checks += 1

        # Turn infiniteHealth on, silently reset resident Lua generation, run diagnostics, then status.
        assert client.call(
            {"id": "r2-07", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )["ok"]
        ctrl_file.write_text("reset-gen", encoding="utf-8")
        diag = client.call({"id": "r2-08", "command": "diagnostics", "params": {}})
        assert diag["ok"] is True, diag
        st_restored = client.call({"id": "r2-09", "command": "status", "params": {}})
        assert st_restored["ok"] is True and st_restored["result"]["activeFeatures"]["infiniteHealth"] is True, (
            st_restored
        )
        checks += 1

        # Game restarts to PID 5353 / live-lua-B (fresh Lua VM); direct connect without scan/status must restore settings.
        state2.write_text(json.dumps({"pid": 5353, "identity": "live-lua-B", "booting": False}), encoding="utf-8")
        reconn = client.call({"id": "r2-10", "command": "connect", "params": {}})
        assert reconn["ok"] is True and reconn["result"]["pid"] == 5353, reconn
        assert reconn["result"]["activeFeatures"]["infiniteHealth"] is True, reconn
        checks += 1

    # 6. load_profile while game is loading (.waiting) keeps connected=true/waiting and applies when ready.
    # 7. disable_all while game is loading (.waiting, with and without attachedPid) reuses the waiting candidate
    #    without fighting its own mailbox, and promotes cleanly once ready before any status ran.
    tw_state_file.write_text(json.dumps({"speed": 1.0, "calls": []}), encoding="utf-8")
    state3 = root / "rev-state-3.json"
    state3.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": True}), encoding="utf-8")
    _, env3 = make_env("rev-home-3", state3)
    with _SwiftWorkerClient(worker, root, env3) as client:
        assert client.call(
            {"id": "r3-01", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )["ok"]
        assert client.call({"id": "r3-02", "command": "save_profile", "params": {"name": "BootPreset"}})["ok"]
        assert client.call({"id": "r3-03", "command": "reset_desired", "params": {}})["ok"]
        conn_wait = client.call({"id": "r3-04", "command": "connect", "params": {}})
        assert conn_wait["ok"] is True and conn_wait["result"]["connected"] is True, conn_wait
        assert conn_wait["result"]["status"] == "waiting", conn_wait

        loaded = client.call({"id": "r3-05", "command": "load_profile", "params": {"name": "BootPreset"}})
        assert loaded["ok"] is True and loaded["result"]["connected"] is True, loaded
        assert loaded["result"]["status"] == "waiting" and loaded["result"]["loadedProfile"] == "BootPreset", loaded
        assert loaded["result"]["desiredFeatures"]["infiniteHealth"] is True, loaded
        checks += 1

        # disable_all with attachedPid while still booting keeps the waiting session alive and saves reset.
        da_wait = client.call({"id": "r3-06", "command": "disable_all", "params": {"attachedPid": 4242}})
        assert da_wait["ok"] is True and da_wait["result"]["connected"] is True, da_wait
        assert da_wait["result"]["status"] == "waiting", da_wait
        assert da_wait["result"]["desiredFeatures"]["infiniteHealth"] is False, da_wait

        # Reload profile while still waiting, flip booting=False, and confirm status applies it.
        assert client.call({"id": "r3-07", "command": "load_profile", "params": {"name": "BootPreset"}})["ok"]
        state3.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False}), encoding="utf-8")
        st_ready = client.call({"id": "r3-08", "command": "status", "params": {}})
        assert st_ready["ok"] is True and st_ready["result"]["activeFeatures"]["infiniteHealth"] is True, st_ready
        checks += 1

    # Also test disable_all promoting .waiting -> .observed directly when ready before any status ran.
    state3b = root / "rev-state-3b.json"
    state3b.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": True}), encoding="utf-8")
    _, env3b = make_env("rev-home-3b", state3b)
    with _SwiftWorkerClient(worker, root, env3b) as client:
        conn_wait2 = client.call({"id": "r3b-01", "command": "connect", "params": {}})
        assert conn_wait2["ok"] is True and conn_wait2["result"]["status"] == "waiting", conn_wait2
        state3b.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False}), encoding="utf-8")
        da_promote = client.call({"id": "r3b-02", "command": "disable_all", "params": {}})
        assert da_promote["ok"] is True and da_promote["result"]["status"] == "ready", da_promote

    # 8. Confirmed lock_vital whose acknowledgement fails (restart_required) still persists vitalLocks.health.
    tw_state_file.write_text(json.dumps({"speed": 1.0, "calls": []}), encoding="utf-8")
    state4 = root / "rev-state-4.json"
    state4.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False}), encoding="utf-8")
    home4, env4 = make_env("rev-home-4", state4)
    with _SwiftWorkerClient(worker, root, env4) as client:
        assert client.call({"id": "r4-01", "command": "connect", "params": {}})["ok"]
        assert client.call(
            {"id": "r4-02", "command": "set_vital", "params": {"vital": "health", "field": "current", "value": 90}}
        )["ok"]
        state4.write_text(
            json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False, "failNextAck": True}),
            encoding="utf-8",
        )
        lock_ack_fail = client.call(
            {"id": "r4-03", "command": "lock_vital", "params": {"vital": "health", "locked": True}}
        )
        assert lock_ack_fail["ok"] is False and lock_ack_fail["error"]["code"] == "restart_required", lock_ack_fail
        assert lock_ack_fail["state"]["healthLocked"] is True, lock_ack_fail
    desired4 = json.loads((hades2_adapter_context(home4).data_dir / "desired-state.json").read_text(encoding="utf-8"))
    assert desired4["vitalLocks"]["health"] == {"current": 90, "max": 100}, desired4
    checks += 1

    # 9. observe_status after a lost reply keeps saved desired settings overlaid (infiniteMana=True).
    tw_state_file.write_text(json.dumps({"speed": 1.0, "calls": []}), encoding="utf-8")
    state5 = root / "rev-state-5.json"
    state5.write_text(json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False}), encoding="utf-8")
    home5, env5 = make_env("rev-home-5", state5)
    with _SwiftWorkerClient(worker, root, env5) as client:
        assert client.call({"id": "r5-01", "command": "connect", "params": {}})["ok"]
        state5.write_text(
            json.dumps({"pid": 4242, "identity": "live-lua-A", "booting": False, "loseNextReply": True}),
            encoding="utf-8",
        )
        lost = client.call(
            {"id": "r5-02", "command": "set_desired", "params": {"feature": "infiniteMana", "value": True}}
        )
        assert lost["ok"] is True and lost["result"]["infiniteMana"] is True, lost
        assert lost["result"]["status"] == "restart_required", lost
        obs = client.call({"id": "r5-03", "command": "observe_status", "params": {}})
        assert obs["ok"] is True and obs["result"]["status"] == "restart_required", obs
        assert obs["result"]["infiniteMana"] is True, obs
        assert obs["result"]["desiredFeatures"]["infiniteMana"] is True, obs
        assert "receipt" not in (obs["result"].get("recovery") or {}), obs
    desired5 = json.loads((hades2_adapter_context(home5).data_dir / "desired-state.json").read_text(encoding="utf-8"))
    assert desired5["infiniteMana"] is True, desired5
    checks += 1

    return checks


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
