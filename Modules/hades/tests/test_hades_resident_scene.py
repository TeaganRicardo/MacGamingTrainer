"""Verify actual resident Lua scene observations through the portable Swift route."""

import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(FIXTURES)]
from build_swift_worker import worker_inputs  # noqa: E402
from hades_catalog_contract import ordered_catalog_labels  # noqa: E402
from hades_connected_vectors import host_state  # noqa: E402
from hades_native_lua_fixture import LUA, resident_asset  # noqa: E402
from portable_worker_fixture import WORKER_PROBE_COMPILER, launch_worker_fixture  # noqa: E402


# Handwritten scene, owner, room, purse and permanent balance expectations.
# Different owners in this table must get distinct IDs, even if native ObjectId
# is reused. Waiting at death retains the run Hero; waiting before spawn does not.
SCENES = (
    ("house", "house", "old", "DeathArea", 100, 5),
    ("edit", "house", "old", "DeathArea", 71, 5),
    ("court", "courtyard", "court", "RoomPreRun", 71, 5),
    ("start", "loading", None, None, 0, 5),
    ("permanent", "loading", None, None, 0, 23),
    ("unowned", "loading", None, None, 0, 23),
    ("run", "run", "runner", "RoomOpening", 0, 23),
    ("repeat_poll", "run", "runner", "RoomOpening", 0, 23),
    ("readback", "run", "runner", "RoomOpening", 0, 23),
    ("death", "loading", "runner", "RoomOpening", 0, 23),
    ("return", "house", "returned", "DeathArea", 0, 23),
    ("unnamed_hub", "house", "returned", None, 0, 23),
    ("main_menu", "main_menu", None, None, 0, 0),
    ("other_slot", "house", "other", "DeathArea", 2, 73),
)


def read_observations():
    result = subprocess.check_output([LUA, FIXTURES / "resident_scene.lua",
                                      resident_asset()], text=True, timeout=15)
    return [json.loads(line) for line in result.splitlines()]


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    shutil.copytree(MODULE / "data", root / "data")
    for language in ("en", "zh-CN"):
        name = f"hades.{language}.json"
        shutil.copy2(MODULE / "presentation/Localization" / name, root / name)
    (root / "backend").mkdir()
    shutil.copyfile(resident_asset(), root / "backend/runtime.lua")
    observed = read_observations()
    raw = [row["receipt"] for row in observed]
    # A stale configure reply is not a fresh status, even with a current request ID.
    (root / "scenes.json").write_text(json.dumps([*raw, raw[0]]))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "ResidentScene"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        *WORKER_PROBE_COMPILER,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        runtime / "WorkbenchState.swift", backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        backend / "Mailbox/LuaLiteral.swift", backend / "Save/SaveFiles.swift",
        binding, MODULE / "worker/HadesPackReadings.swift", MODULE / "worker/HadesPreferences.swift",
        MODULE / "worker/HadesCatalog.swift", MODULE / "worker/HadesColdConnect.swift",
        MODULE / "worker/HadesResidentScene.swift", MODULE / "worker/HadesTraitEdit.swift",
        MODULE / "worker/HadesEquipment.swift", MODULE / "worker/HadesResidentProgram.swift",
        FIXTURES / "ResidentScene.swift", "-o", binary,
    ], check=True, timeout=90)
    # The same binary also accepts independent fixtures, without any legacy Python imports.
    subprocess.run([sys.executable, "-I", "-S", Path(__file__).with_name("hades_scene_contract.py"), binary], check=True)
    result = launch_worker_fixture([str(binary), str(root), str(root / "data"), "--trait-contracts"],
                                    journey="hades.resident_scene",
                                   budgets={"hades.resident_scene": 15}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    for language in ("en", "zh-CN"):
        ordered = ordered_catalog_labels(MODULE / "data", language)
        assert rows.pop(0) == {"language": language, "ordered": ordered}
        terms = json.loads((MODULE / f"presentation/Localization/hades.{language}.json").read_text())["entries"]
        for key in ("hades.warning.runOwnedReset", "hades.warning.spawnedRewardReset"):
            assert terms[key].strip()
    summary = rows.pop()
    stale = rows.pop()
    assert not stale["ok"] and stale["error"]["code"] == "outcome_unknown"
    marker = root / "runtime-request.json"
    assert marker.read_bytes() == b'{"identity":"scene-fixture","method":"status","pid":42}'
    assert summary["houseEditReplayed"] is True
    assert summary["trace"] == ["configure", "set_value"] + ["status"] * (len(SCENES) - 2) + ["configure"]
    assert summary["restart"]["error"]["code"] == "not_connected" and "state" not in summary["restart"]
    owners = {}
    for index, (row, recorded, (label, scene, owner, room, money, points)) in enumerate(zip(rows, observed, SCENES, strict=True)):
        reply = row["reply"]
        assert reply["ok"] is True and reply["id"] == f"step-{index}"
        assert reply["targetScope"] == {"kind": "process", "pid": 42}
        payload = reply["result"]
        expected = host_state(recorded["receipt"]["result"])
        assert payload == expected, (label, {key for key in payload.keys() | expected.keys()
                                             if payload.get(key) != expected.get(key)})
        assert recorded["label"] == label and payload["scene"] == scene and payload.get("roomName") == room
        hero = payload["heroId"]
        assert bool(hero) == payload["heroReady"] == bool(owner) and payload["target"] == {"heroId": hero}
        if owner:
            assert owners.setdefault(hero, owner) == owner, (label, hero)
        assert payload["money"] == money and payload["resources"]["MetaPoints"] == points
        assert payload["resourcesReady"] is (scene != "main_menu")
        assert payload["features"]["infiniteMoney"] is True
        assert payload["activeFeatures"]["infiniteMoney"] is (scene == "run")
        assert payload["dormantFeatures"]["infiniteMoney"] is (scene != "run")
        assert ("world" in payload) is (room == "RoomOpening"), label
        if label == "unnamed_hub":
            assert "roomName" not in payload, label

        hub = scene in ("house", "courtyard")
        ready = bool(owner) and (hub or scene == "run")
        assert payload["status"] == ("ready" if ready else "waiting") and row["ready"] is ready
        assert row["reward"] is (ready and (hub or "world" in payload)), label
        warns = hub and bool(owner)
        assert row["temporaryWarning"] == ("hades.warning.runOwnedReset" if warns else None)
        assert row["rewardWarning"] == ("hades.warning.spawnedRewardReset" if warns else None)

        location, hero_check = row["checks"]
        scene_key = f"hades.scene.{scene}"
        assert location["id"] == "currentScene" and location["ok"] is True and "status" not in location
        if room is not None:
            assert location["detail"] == "hades.diagnostics.detail.sceneWithRoom"
            assert location["detailArguments"] == [scene_key, room]
        else:
            assert location["detail"] == scene_key and "detailArguments" not in location
        assert hero_check["id"] == "hero" and hero_check["ok"] is bool(hero)
        assert hero_check["detail"] == (hero or "host.diagnostics.detail.unavailable")
        if not hero:
            assert hero_check["status"] == "unknown"
        if label == "other_slot":
            assert row["traitWarnings"] == [None, None, "hades.warning.runOwnedReset"]
    assert set(owners.values()) == {"old", "court", "runner", "returned", "other"} and len(owners) == 5
    print("hades_resident_scene_ok", len(rows))
