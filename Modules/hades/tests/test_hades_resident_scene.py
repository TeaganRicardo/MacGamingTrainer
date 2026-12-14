"""Differential status reads from a single disposable #1473 resident journey."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

from hades_lua_fixture import PersistentGameLua
from hades_scene_replay import run
from games.hades import config
from games.hades.diagnostics import build_diagnostics
from games.hades.recovery import HadesRecoveryJournal
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs  # noqa: E402

MGT_PLATFORM = "both"
MODULE = ROOT / "Modules/hades"
raw, expected, catalogs = [], [], {}
execute = PersistentGameLua.execute


def record(game, source, *, mutating=False):
    reply = execute(game, source, mutating=mutating)
    game.receipt = json.loads(json.dumps(reply))
    return reply


def observe(label, adapter, game, commands, reply):
    def capture(step, state=None):
        before = list(commands.call_args_list)
        effects = game.value("table.concat(effects, '|')")
        if state is None:
            state = adapter.dispatch("status", {}, step)
        assert game.receipt["__mgtReceipt"]["method"] == ("configure" if step == "house" else "status")
        raw.append(game.receipt)
        checks = build_diagnostics(adapter, state)["checks"]
        expected.append((step, state, [c for c in checks if c["id"] in ("currentScene", "hero")]))
        assert list(commands.call_args_list) == before and game.value("table.concat(effects, '|')") == effects

    if label == "house":
        for language in ("en", "zh-CN"):
            catalogs[language] = adapter.dispatch("catalog", {"language": language}, language)
    # The repeated House edit returns an old frozen receipt: poll the actual
    # current scene after it and after each one-shot, never replay a command.
    capture(label, reply["result"] if label in ("house", "court", "start", "run", "readback", "death", "return") else None)
    if label == "return":
        game.native("CurrentDeathAreaRoom = {}")
        capture("unnamed_hub")
        game.native("CurrentRun = nil; CurrentDeathAreaRoom = nil; GameState = {Resources = {}}")
        capture("main_menu")
        game.native("""
            GameState = { Resources = { MetaPoints = 73 } }
            CurrentRun = { Hero = { ObjectId = 40000, Health = 45, MaxHealth = 50, Traits = {
                { Name = 'ReincarnationTrait', Rarity = 'Common' }, { Name = 'FuryAssistTrait', Rarity = 'Common' },
                { Name = 'TemporaryImprovedWeaponTrait', Rarity = 'Common' } } }, Money = 2, NumRerolls = 1,
                CurrentRoom = { Name = 'B_Boss01' } }
            CurrentDeathAreaRoom = { Name = 'DeathArea' }
        """)
        capture("other_slot")


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    with patch.object(PersistentGameLua, "execute", record), patch.multiple(
        config, probe_native_mailbox=lambda: (False, "fixture", "unavailable"),
        probe_lldb=lambda: (False, "n/a"), probe_lldb_python=lambda: (False, "n/a"), probe_rosetta=lambda: (False, "n/a"),
    ):
        assert run(root, observe=observe)["ok"]
    assert len(expected) == 14
    # A stale configure reply is not a fresh status, even with a current request ID.
    (root / "scenes.json").write_text(json.dumps([*raw, raw[0]]))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "ResidentScene"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, MODULE / "frontend/HadesScenePolicy.swift", MODULE / "worker/HadesPreferences.swift",
        MODULE / "worker/HadesCatalog.swift", MODULE / "worker/HadesColdConnect.swift",
        MODULE / "worker/HadesResidentScene.swift", MODULE / "tests/fixtures/ResidentScene.swift", "-o", binary,
    ], check=True, timeout=90)
    # The same binary also accepts independent fixtures, without any legacy Python imports.
    subprocess.run([sys.executable, "-I", "-S", Path(__file__).with_name("hades_scene_contract.py"), binary], check=True)
    result = launch_worker_fixture([str(binary), str(root), str(MODULE / "backend")], journey="hades.resident_scene",
                                   budgets={"hades.resident_scene": 15}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    for language in ("en", "zh-CN"):
        ordered = {kind: [[item["id"], item["name"]] for item in catalogs[language][kind]]
                   for kind in ("catalog", "resourceCatalog")}
        assert rows.pop(0) == {"language": language, "ordered": ordered}
        terms = json.loads((MODULE / f"frontend/Presentation/Localization/hades.{language}.json").read_text())["entries"]
        for key in ("hades.warning.runOwnedReset", "hades.warning.spawnedRewardReset"):
            assert terms[key].strip()
    summary = rows.pop()
    stale = rows.pop()
    assert not stale["ok"] and stale["error"]["code"] == "outcome_unknown"
    marker = HadesRecoveryJournal(root / "runtime-request.json").describe()
    assert marker["method"] == "status" and marker["outcome"] == "unknown"
    assert summary["trace"] == ["configure"] + ["status"] * (len(expected) - 1) + ["configure"]
    assert summary["restart"]["error"]["code"] == "not_connected" and "state" not in summary["restart"]
    for row, (label, state, checks) in zip(rows, expected, strict=True):
        payload = row["reply"]["result"]
        assert row["reply"]["targetScope"] == {"kind": "process", "pid": 42}
        # Build, speed and recovery have separate owners; this reader supplies
        # the resident facet only, not a complete live Connected response.
        wanted = {k: v for k, v in state.items() if k not in ("version", "runtimeRevision", "releaseMetadataWarnings", "recovery")}
        wanted["features"] = {k: v for k, v in wanted["features"].items() if k != "gameSpeed"}
        assert json.dumps(payload, sort_keys=True) == json.dumps(wanted, sort_keys=True), (
            label, {key for key in payload.keys() | wanted.keys() if payload.get(key) != wanted.get(key)})
        assert row["checks"] == checks and row["ready"] == (state["status"] == "ready"), label
        hub = state["scene"] in ("house", "courtyard")
        assert row["reward"] == (state["status"] == "ready" and (hub or "world" in state)), label
        warns = hub and state["heroReady"]
        assert row["temporaryWarning"] == ("hades.warning.runOwnedReset" if warns else None)
        assert row["rewardWarning"] == ("hades.warning.spawnedRewardReset" if warns else None)
        if label == "unnamed_hub":
            assert hub and "roomName" not in payload and "world" not in payload
            assert row["checks"][0]["detail"] == "hades.scene.house"
        elif hub:
            assert payload["roomName"] in ("DeathArea", "RoomPreRun") and "world" not in payload
        if label == "other_slot":
            assert payload["resources"]["MetaPoints"] == 73 and row["traitWarnings"] == [None, None, "hades.warning.runOwnedReset"]
            assert payload["target"] != expected[0][1]["target"]
    print("hades_resident_scene_ok", len(rows))
