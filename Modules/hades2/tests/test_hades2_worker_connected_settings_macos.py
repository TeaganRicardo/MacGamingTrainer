"""Swift-vs-Python live Lua 5.2 parity suite for connected settings, profiles, values, locks, and reconciliation (#1503)."""

from __future__ import annotations

import copy
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Any
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend"), str(ROOT / "tests"), str(MODULE / "tests")]

import build_swift_worker  # noqa: E402
from build_inputs import runtime_source_files  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from core.resident_source import resident_source  # noqa: E402
from games.hades2 import config  # noqa: E402
from games.hades2.adapter import Hades2Adapter  # noqa: E402
from games.hades2.resident_session import lua_value  # noqa: E402
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context  # noqa: E402
from lua_runtime_support import require_lua52  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402


class _PythonLiveLuaTransport:
    """Drives offline_resident.lua in serve-mailbox mode for exact Python-vs-Swift parity."""

    def __init__(self, lua_bin: str, fixture_script: Path, runtime_script: Path, pid: int = 4242) -> None:
        self.pid: int | None = pid
        self.tainted = False
        self.last_duration = 0.0
        self.last_expression_duration = 0.0
        self.last_attach_profile: dict[str, Any] = {}
        self.speed = FakeTimeWarpController()
        self._serial = 0
        env = dict(os.environ, MGT_PROFILE_OPERATIONS="0")
        self._proc = subprocess.Popen(
            [lua_bin, str(fixture_script), str(runtime_script), "1", "4", "6", "4", "serve-mailbox"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
            env=env,
        )

    def alive(self) -> bool:
        return self.pid is not None and self._proc.poll() is None

    def attach(self, pid: int) -> None:
        self.pid = pid

    def detach(self) -> None:
        self.pid = None

    def close(self) -> None:
        self.pid = None
        if self._proc.stdin:
            self._proc.stdin.close()
        try:
            self._proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self._proc.kill()
            self._proc.wait(timeout=3)
        if self._proc.stdout:
            self._proc.stdout.close()

    def execute(self, source: str, **kwargs: Any) -> str:
        assert self._proc.stdin is not None and self._proc.stdout is not None
        self._serial += 1
        started = time.perf_counter()
        self._proc.stdin.write(f"py-{self._serial}\texec\t{lua_value(source)}\n")
        self._proc.stdin.flush()
        raw = self._proc.stdout.readline()
        if not raw:
            raise AdapterError("disconnected", "hades2.error.notAttached", diagnostic="Python Lua fixture exited")
        self.last_duration = time.perf_counter() - started
        envelope = json.loads(raw)
        if not envelope["ok"]:
            text = str(envelope["text"])
            if "MGT_OUTCOME_UNKNOWN:" in text:
                self.tainted = True
                raise AdapterError("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic=text)
            if "MGT_RESIDENT_RESTART_REQUIRED:" in text:
                raise AdapterError("restart_required", "hades2.error.residentCleanupFailed", diagnostic=text)
            if text == "Hades II generation changed" or ("__MacGamingTrainerV1" in text and "nil value" in text):
                raise AdapterError(
                    "resident_generation_missing",
                    "Lua runtime generation changed before command execution",
                    diagnostic=text,
                )
            raise AdapterError("lua_error", text, diagnostic=text)
        return str(envelope["text"])

    def acknowledge_result(self) -> None:
        pass

    def create_time_warp_controller(self, *args: Any) -> FakeTimeWarpController:
        return self.speed


def _build_worker(root: Path) -> Path:
    def files(checkout: Path, directory: Path) -> Any:
        for path in runtime_source_files(checkout, directory):
            yield FIXTURES / "Hades2LiveLuaFixture.swift" if path.name == "Hades2WorkerEntry.swift" else path

    worker = root / "worker"
    with patch.object(build_swift_worker, "runtime_source_files", files):
        build_swift_worker.build_worker("hades2", worker, optimize=False)
    shutil.copyfile(MODULE / "module.json", root / "module.json")
    shutil.copyfile(config.supported_reference_path("ui_terminology.json"), root / "ui_terminology.json")
    for lang, title in (("en", "Root"), ("zh-CN", "树根")):
        text_dir = root / "Fixture.app/Contents/Resources/Content/Game/Text" / lang
        text_dir.mkdir(parents=True, exist_ok=True)
        (text_dir / "HelpText.sjson").write_text(f'Id="MetaCurrency" DisplayName="{title}"', encoding="utf-8")
    return worker


class _SwiftWorkerClient:
    def __init__(self, worker: Path, root: Path, env: dict[str, str]) -> None:
        self._ipc_dir = root / "sw-ipc"
        self._ipc_dir.mkdir(parents=True, exist_ok=True)
        (self._ipc_dir / "session.json").write_text(
            json.dumps({"version": 1, "inlineBytes": 65536, "hostPID": os.getpid()}),
            encoding="utf-8",
        )
        run_env = dict(env, MGT_JSONL_SESSION_V1=str(self._ipc_dir))
        self._proc = subprocess.Popen(
            [str(worker), str(root / "module.json"), "--game", "hades2"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            env=run_env,
        )

    def __enter__(self) -> _SwiftWorkerClient:
        reply = self.call({"id": "hello", "command": "hello", "params": {}})
        assert reply.get("ok") is True, reply
        return self

    def __exit__(self, *args: object) -> None:
        if self._proc.stdin:
            self._proc.stdin.close()
        try:
            self._proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self._proc.kill()
            self._proc.wait(timeout=5)
        if self._proc.stderr:
            self._proc.stderr.close()
        if self._proc.stdout:
            self._proc.stdout.close()

    def call(self, request: dict[str, Any]) -> dict[str, Any]:
        assert self._proc.stdin is not None and self._proc.stdout is not None
        self._proc.stdin.write(json.dumps(request) + "\n")
        self._proc.stdin.flush()
        line = self._proc.stdout.readline()
        if not line:
            stderr = self._proc.stderr.read() if self._proc.stderr else ""
            raise RuntimeError(f"Swift worker exited early: {stderr}")
        row = json.loads(line)
        if row.get("type") == "file":
            spilled = Path(row["path"])
            row = json.loads(spilled.read_bytes())
        return row


def _normalize_reply(reply: dict[str, Any]) -> dict[str, Any]:
    """Strip nondeterministic generation tokens and timestamps before structural comparison."""
    cleaned = copy.deepcopy(reply)
    for container_key in ("result", "state"):
        block = cleaned.get(container_key)
        if not isinstance(block, dict):
            continue
        if isinstance(block.get("catalogGeneration"), str):
            block["catalogGeneration"] = "<gen>"
        diag = block.get("runtimeDiagnostics")
        if isinstance(diag, dict):
            diag.pop("gameSpeedAppliedValue", None)
            diag.pop("gameSpeedMethod", None)
        # Active gameSpeed comes from Time Warp (#1506), covered separately.
        active = block.get("activeFeatures")
        if isinstance(active, dict):
            active.pop("gameSpeed", None)
        # Version/warnings/steamBuild depend on scan metadata; compare separately.
        for key in ("version", "warnings", "warningArguments", "steamBuild"):
            block.pop(key, None)
        if isinstance(block.get("requestId"), str) and block["requestId"].startswith("replay-"):
            block["requestId"] = "replay-<uuid>"
        last_action = block.get("lastAction")
        if isinstance(last_action, dict):
            req_id = last_action.get("requestId")
            if isinstance(req_id, str) and req_id.startswith("replay-"):
                last_action["requestId"] = "replay-<uuid>"
        # LastAction/profile updatedAt timestamps differ by wall-clock.
        profiles = block.get("profiles")
        if isinstance(profiles, list):
            for entry in profiles:
                if isinstance(entry, dict) and "updatedAt" in entry:
                    entry["updatedAt"] = "<ts>"
        traits = block.get("currentRunTraits")
        if isinstance(traits, list):
            for row in traits:
                if isinstance(row, dict):
                    if isinstance(row.get("generationId"), str):
                        row["generationId"] = "<gen>"
                    if isinstance(row.get("runId"), str):
                        row["runId"] = "<run>"
    err = cleaned.get("error")
    if isinstance(err, dict):
        # Diagnostic wording is informational; presentation key + arguments + code are the contract.
        err.pop("diagnostic", None)
    return cleaned


def _run_python_sequence(
    root: Path, lua_bin: str, fixture_script: Path, runtime_script: Path, requests: list[dict[str, Any]]
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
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
        replies = [router.handle(copy.deepcopy(req)) for req in requests]
        desired_path = adapter.preference_store.path
        persisted = json.loads(desired_path.read_text(encoding="utf-8")) if desired_path.is_file() else {}
        return replies, persisted
    finally:
        transport.close()


def _run_swift_sequence(
    worker: Path, root: Path, lua_bin: str, fixture_script: Path, runtime_script: Path, requests: list[dict[str, Any]]
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    sw_home = root / "sw-home"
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
    replies: list[dict[str, Any]] = []
    with _SwiftWorkerClient(worker, root, env) as client:
        for req in requests:
            replies.append(client.call(req))
    desired_path = sw_home / "Library/Application Support/MacGamingTrainer/hades2/desired-state.json"
    persisted = json.loads(desired_path.read_text(encoding="utf-8")) if desired_path.is_file() else {}
    return replies, persisted


def _run_suite(root: Path) -> dict[str, Any]:
    lua_bin = require_lua52("Hades II connected settings parity")
    worker = _build_worker(root)
    runtime_script = root / "runtime.lua"
    runtime_script.write_text(
        resident_source((MODULE / "backend/runtime/hades.lua").read_text(encoding="utf-8")),
        encoding="utf-8",
    )
    fixture_script = FIXTURES / "offline_resident.lua"

    # Build a rich end-to-end connected scenario covering every #1503 acceptance criterion.
    requests: list[dict[str, Any]] = [
        {"id": "01-status-init", "command": "status", "params": {}},
        # Features & multipliers
        {"id": "02-invincibility", "command": "set_desired", "params": {"feature": "invincibility", "value": True}},
        {"id": "03-damage-mult", "command": "set_desired", "params": {"feature": "damageMultiplier", "value": 3.5}},
        {
            "id": "04-boon-rarity",
            "command": "set_boon_rarity_desired",
            "params": {"target": "Epic", "forceLegendary": True, "forceDuo": False},
        },
        {"id": "05-gathering", "command": "set_gathering_desired", "params": {"family": "fishing", "probability": 85}},
        {"id": "06-chaos-prob", "command": "set_chaos_gate_desired", "params": {"probability": 60}},
        # Vitals (valid + invalid)
        {"id": "07-health-max", "command": "set_vital", "params": {"vital": "health", "field": "max", "value": 250}},
        {
            "id": "08-health-cur",
            "command": "set_vital",
            "params": {"vital": "health", "field": "current", "value": 200},
        },
        {"id": "09-health-lock", "command": "lock_vital", "params": {"vital": "health", "locked": True}},
        {"id": "10-armor-cur", "command": "set_vital", "params": {"vital": "armor", "field": "current", "value": 40}},
        {"id": "11-armor-max-err", "command": "set_vital", "params": {"vital": "armor", "field": "max", "value": 40}},
        {
            "id": "12-health-zero-err",
            "command": "set_vital",
            "params": {"vital": "health", "field": "current", "value": 0},
        },
        # Counters & biome time lock
        {"id": "13-spell-charge", "command": "set_counter", "params": {"counter": "spellCharge", "value": 75}},
        {"id": "14-biome-frac-err", "command": "set_counter", "params": {"counter": "biomeTime", "value": 12.5}},
        {"id": "15-biome-lock", "command": "lock_biome_time", "params": {"locked": True}},
        # Resources & Money lock + infiniteMoney conflict exclusion
        {"id": "16-resource-set", "command": "set_resource", "params": {"resource": "MetaCurrency", "amount": 555}},
        {"id": "17-resource-lock", "command": "lock_resource", "params": {"resource": "MetaCurrency", "locked": True}},
        {
            "id": "18-resource-relock-val",
            "command": "set_resource",
            "params": {"resource": "MetaCurrency", "amount": 777},
        },
        {"id": "19-money-lock", "command": "lock_resource", "params": {"resource": "Money", "locked": True}},
        {"id": "20-inf-money", "command": "set_desired", "params": {"feature": "infiniteMoney", "value": True}},
        {"id": "21-money-conflict", "command": "lock_resource", "params": {"resource": "Money", "locked": True}},
        # Rerolls
        {"id": "22-rerolls-set", "command": "set_rerolls", "params": {"amount": 25}},
        {"id": "23-rerolls-lock", "command": "lock_rerolls", "params": {"locked": True}},
        {"id": "24-rerolls-update", "command": "set_rerolls", "params": {"amount": 30}},
        # Stats (value, lock, unlock, invalid unlock with value, out-of-range)
        {"id": "25-stat-grasp", "command": "set_stat", "params": {"stat": "grasp", "value": 40, "locked": True}},
        {"id": "26-stat-move", "command": "set_stat", "params": {"stat": "moveSpeed", "value": 150, "locked": True}},
        {
            "id": "27-stat-unlock-bad",
            "command": "set_stat",
            "params": {"stat": "moveSpeed", "locked": False, "value": 100},
        },
        {"id": "28-stat-unlock", "command": "set_stat", "params": {"stat": "moveSpeed", "locked": False}},
        {
            "id": "29-stat-grasp-float-err",
            "command": "set_stat",
            "params": {"stat": "grasp", "value": 12.5, "locked": True},
        },
        # Elements
        {"id": "30-elem-set", "command": "set_element", "params": {"element": "Fire", "amount": 12}},
        {"id": "31-elem-lock", "command": "lock_element", "params": {"element": "Fire", "locked": True}},
        {"id": "32-elem-unknown", "command": "set_element", "params": {"element": "Plasma", "amount": 5}},
        # Full refresh verification
        {"id": "33-status-full", "command": "status", "params": {}},
        # Save profile, disable_all, then load_profile to verify full reconciliation + shortcuts
        {
            "id": "34-save-profile",
            "command": "save_profile",
            "params": {
                "name": "RunBuild",
                "shortcuts": {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}},
            },
        },
        {"id": "35-disable-all", "command": "disable_all", "params": {}},
        {"id": "36-status-after-disable", "command": "status", "params": {}},
        {"id": "37-load-profile", "command": "load_profile", "params": {"name": "RunBuild"}},
        {"id": "38-status-after-load", "command": "status", "params": {}},
        # Quit-guard attachedPid mismatch refuses cleanly
        {"id": "39-disable-wrong-pid", "command": "disable_all", "params": {"attachedPid": 99999}},
        # Transport-free reset_desired followed by explicit status reconciliation
        {"id": "40-reset-desired", "command": "reset_desired", "params": {}},
        {"id": "41-status-reconcile-reset", "command": "status", "params": {}},
    ]

    py_replies, py_desired = _run_python_sequence(root, lua_bin, fixture_script, runtime_script, requests)
    sw_replies, sw_desired = _run_swift_sequence(worker, root, lua_bin, fixture_script, runtime_script, requests)

    assert len(py_replies) == len(sw_replies) == len(requests)
    for req, py_row, sw_row in zip(requests, py_replies, sw_replies, strict=True):
        left = _normalize_reply(py_row)
        right = _normalize_reply(sw_row)
        assert left["ok"] == right["ok"], (req["id"], left, right)
        assert left.get("targetScope") == right.get("targetScope"), (
            req["id"],
            left.get("targetScope"),
            right.get("targetScope"),
        )
        if not left["ok"]:
            assert left["error"] == right["error"], (req["id"], left["error"], right["error"])
        else:
            # Verify every key present in Python result matches Swift result
            py_res = left["result"]
            sw_res = right["result"]
            diffs = {
                k: (py_res.get(k), sw_res.get(k))
                for k in sorted(py_res.keys() | sw_res.keys())
                if py_res.get(k) != sw_res.get(k)
            }
            assert not diffs, (req["id"], diffs)

    assert py_desired == sw_desired, (py_desired, sw_desired)

    # Scenario 2: Unavailable Hero owners, staged locks, run-transition generation
    # reset restoring only durable choices, transport-free reload_preferences,
    # and connected load_profile failure preserving shortcuts in error.state.
    ctrl_file = root / "lua-control.txt"
    controlled_lua = root / "controlled_resident.lua"
    controlled_lua.write_text(
        f"""
local runtimePath = assert(arg[1])
arg[6] = "load"
dofile({lua_value(str(fixture_script))})
local savedHero = CurrentRun.Hero
local controlPath = assert(os.getenv("MGT_LIVE_LUA_CONTROL"))
local originalJSON = assert(__MacGamingTrainerV1.json)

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

for line in io.lines() do
  local _, _, literal = line:match("^([^\\t]+)\\t([^\\t]+)\\t(.*)$")
  local source = assert(load("return " .. literal, "fixture source literal", "t", _G))()
  local ctrl = takeControl()
  if ctrl == "hero-absent" then
    CurrentRun.Hero = nil
  elseif ctrl == "hero-present" then
    CurrentRun.Hero = savedHero
  elseif ctrl == "reset-gen" then
    __MacGamingTrainerV1 = nil
    GameState.Resources.MetaCurrency = 100
  end
  local ok, value
  if ctrl == "fail-once" then
    ok, value = false, "simulated transient lua failure"
  else
    local chunk, err = load(source, "controlled resident operation", "t", _G)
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

    sw_home2 = root / "sw-home-2"
    sw_home2.mkdir(parents=True, exist_ok=True)
    env2 = dict(
        os.environ,
        HOME=str(sw_home2),
        CFFIXED_USER_HOME=str(sw_home2),
        MGT_LIVE_LUA_BIN=lua_bin,
        MGT_LIVE_LUA_FIXTURE=str(controlled_lua),
        MGT_LIVE_LUA_RUNTIME=str(runtime_script),
        MGT_LIVE_LUA_CONTROL=str(ctrl_file),
        MGT_LIVE_MODULE_DIR=str(MODULE),
        MGT_LIVE_PID="4242",
    )
    shortcuts = {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}}
    with _SwiftWorkerClient(worker, root, env2) as client:
        r = client.call({"id": "s2-01", "command": "status", "params": {}})
        assert r["ok"] is True and r["result"]["status"] == "ready", r

        # Set durable features (Hero-owned infiniteMana + session-owned infiniteHealth) + locks, plus transient resource
        assert client.call(
            {"id": "s2-02", "command": "set_desired", "params": {"feature": "infiniteMana", "value": True}}
        )["ok"]
        assert client.call(
            {"id": "s2-03", "command": "set_vital", "params": {"vital": "health", "field": "current", "value": 90}}
        )["ok"]
        assert client.call({"id": "s2-04", "command": "lock_vital", "params": {"vital": "health", "locked": True}})[
            "ok"
        ]
        assert client.call(
            {"id": "s2-05", "command": "set_stat", "params": {"stat": "grasp", "value": 45, "locked": True}}
        )["ok"]
        assert client.call(
            {"id": "s2-06", "command": "set_resource", "params": {"resource": "MetaCurrency", "amount": 333}}
        )["ok"]
        assert client.call(
            {"id": "s2-07", "command": "save_profile", "params": {"name": "TransitionProfile", "shortcuts": shortcuts}}
        )["ok"]

        # Hero becomes absent -> unavailable owners must not invent active effects
        ctrl_file.write_text("hero-absent", encoding="utf-8")
        absent = client.call({"id": "s2-08", "command": "status", "params": {}})
        assert absent["ok"] is True, absent
        assert absent["result"]["capabilities"]["setHealth"] is False, absent
        assert absent["result"]["capabilities"]["setMana"] is False, absent
        assert absent["result"]["statAvailable"]["moveSpeed"] is False, absent
        assert absent["result"]["activeFeatures"]["infiniteMana"] is False, absent
        assert absent["result"]["desiredFeatures"]["infiniteMana"] is True, absent

        # Queue another durable feature while Hero is absent -> stored durably
        queued = client.call(
            {"id": "s2-09", "command": "set_desired", "params": {"feature": "infiniteHealth", "value": True}}
        )
        assert queued["ok"] is True, queued
        absent2 = client.call({"id": "s2-10", "command": "status", "params": {}})
        assert absent2["ok"] is True and absent2["result"]["desiredFeatures"]["infiniteHealth"] is True, absent2
        assert absent2["result"]["activeFeatures"]["infiniteMana"] is False, absent2

        # Hero returns -> next status reconciles Hero-owned feature + locks
        ctrl_file.write_text("hero-present", encoding="utf-8")
        restored = client.call({"id": "s2-11", "command": "status", "params": {}})
        assert restored["ok"] is True, restored
        assert restored["result"]["activeFeatures"]["infiniteMana"] is True, restored
        assert restored["result"]["activeFeatures"]["infiniteHealth"] is True, restored
        assert restored["result"]["healthLocked"] is True, restored
        assert restored["result"]["stats"]["grasp"]["locked"] is True, restored

        # Generation reset (run transition) -> re-bootstrap & restore ONLY durable choices
        ctrl_file.write_text("reset-gen", encoding="utf-8")
        after_reset = client.call({"id": "s2-12", "command": "status", "params": {}})
        assert after_reset["ok"] is True, after_reset
        assert after_reset["result"]["activeFeatures"]["infiniteMana"] is True, after_reset
        assert after_reset["result"]["activeFeatures"]["infiniteHealth"] is True, after_reset
        assert after_reset["result"]["healthLocked"] is True, after_reset
        assert after_reset["result"]["stats"]["grasp"]["locked"] is True, after_reset
        meta = next(row for row in after_reset["result"]["resources"] if row["id"] == "MetaCurrency")
        assert meta["count"] == 100, ("Transient unlocked resource edit was unexpectedly replayed", meta)

        # Transport-free reload_preferences reflects new durable intent and reconciles on next status
        desired_file = sw_home2 / "Library/Application Support/MacGamingTrainer/hades2/desired-state.json"
        doc = json.loads(desired_file.read_text(encoding="utf-8"))
        doc["forceEnableRerolls"] = True
        desired_file.write_text(json.dumps(doc), encoding="utf-8")
        reloaded = client.call({"id": "s2-13", "command": "reload_preferences", "params": {}})
        assert reloaded["ok"] is True and reloaded["result"]["desiredFeatures"]["forceEnableRerolls"] is True, reloaded
        assert reloaded["result"]["activeFeatures"]["forceEnableRerolls"] is False, reloaded
        reconciled = client.call({"id": "s2-14", "command": "status", "params": {}})
        assert reconciled["ok"] is True and reconciled["result"]["activeFeatures"]["forceEnableRerolls"] is True, (
            reconciled
        )

        # Connected load_profile failure still delivers committed shortcuts in error.state
        ctrl_file.write_text("fail-once", encoding="utf-8")
        failed_load = client.call({"id": "s2-15", "command": "load_profile", "params": {"name": "TransitionProfile"}})
        assert failed_load["ok"] is False, failed_load
        assert failed_load.get("state", {}).get("shortcuts") == shortcuts, failed_load

    return {"commandsCompared": len(requests), "edgeCaseSteps": 15}


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="h2-1503-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        launch_fixture(
            [sys.executable, __file__, "--owned", str(root)],
            journey="hades2.worker.connected_settings",
            provisional=True,
            check=True,
        )


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        summary = _run_suite(Path(sys.argv[2]))
        print("hades2_worker_connected_settings_macos_ok", json.dumps(summary, sort_keys=True))
    else:
        main()
