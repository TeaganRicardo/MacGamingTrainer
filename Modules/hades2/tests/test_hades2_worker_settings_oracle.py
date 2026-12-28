# mgt-test: macos
"""Check detached Hades II settings and recovery through the Swift worker, without a Python oracle."""

import argparse
from datetime import datetime
import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(Path(__file__).resolve().parent), str(ROOT / "tests")]
from portable_worker_fixture import worker_exchange  # noqa: E402
from hades2_worker_namespace import check_namespace  # noqa: E402
from hades2_worker_schema import check_historical_profiles, check_schema  # noqa: E402

DATA = "Library/Application Support/MacGamingTrainer/hades2"
PRESET = "月相"
SHORTCUTS = {"infiniteMoney": {"keyCode": 2, "modifiers": 256, "keyLabel": "D"}}
EPIC = {"target": "Epic", "forceDuo": False, "forceLegendary": True, "multiplier": 100}


def request(id, command, **params):
    return {"id": id, "command": command, "params": params}


def setting(id, feature, value):
    return request(id, "set_desired", feature=feature, value=value)


def replies(worker, manifest, home, *requests):
    rows = worker_exchange(worker, manifest, home, list(requests))
    assert [row["id"] for row in rows] == [item["id"] for item in requests]
    return rows


def result(row, scope="observation"):
    assert row["ok"] is True and row["targetScope"] == {"kind": scope}, row
    return row["result"]


def detached(state, recovery=None):
    assert state["connected"] is False and state["pid"] is None and state["scene"] == "unknown", state
    assert state["status"] == ("restart_required" if recovery else "disconnected"), state
    assert state["recovery"] == recovery and state["lastAction"] is None, state
    assert state["activeFeatures"] and all(value is False for value in state["activeFeatures"].values()), state
    assert all(state[key] is None for key in ("health", "money", "rerolls")), state
    assert all(state[key] is False for key in ("healthLocked", "moneyLocked", "rerollsLocked")), state


def settings(worker, manifest, home):
    directory = home / DATA
    directory.mkdir(parents=True)
    preferences = directory / "desired-state.json"
    preferences.write_text('{"schemaVersion":14,"gameSpeed":1.5,"resourceLocks":{"Money":7,"Ashes":9},"rerollsLock":6}')
    enable = setting("enable", "infiniteMoney", True)
    batch = replies(
        worker,
        manifest,
        home,
        request("initial", "reload_preferences"),
        enable,
        setting("same-value", "infiniteMoney", True),
        setting("rerolls", "infiniteRerolls", True),
        request("rarity", "set_boon_rarity_desired", target="Epic", forceDuo=False, forceLegendary=True),
        request("gather", "set_gathering_desired", family="fishing", probability=75),
        request("chaos", "set_chaos_gate_desired", probability=40),
        request("clear-chaos", "set_chaos_gate_desired", probability=None),
        request("save", "save_profile", name=PRESET, shortcuts=SHORTCUTS),
        setting("off", "infiniteMoney", False),
        enable,
        setting("enable", "infiniteMoney", False),
        request("invalid", "set_gathering_desired", family="fishing"),
        request("invalid-rarity", "set_boon_rarity_desired", **EPIC),
        request("refresh", "reload_preferences"),
    )
    initial, enabled, same, rerolls, rarity, gather, chaos, cleared, saved, off, replay, conflict, invalid, invalid_rarity, refresh = (
        batch
    )
    baseline = result(initial)
    detached(baseline)
    locks = {
        "damageMultiplier": False,
        "stats": {},
        "vitals": {},
        "resources": {"Money": 7, "Ashes": 9},
        "elements": {},
        "rerolls": 6,
        "biomeTime": False,
    }
    assert baseline["desiredLocks"] == locks and baseline["gameSpeed"] == 1.5
    assert baseline["desiredFeatures"]["infiniteMoney"] is False
    after_money = dict(locks, resources={"Ashes": 9})
    assert result(enabled) == {
        "infiniteMoney": True,
        "desiredFeatures": dict(baseline["desiredFeatures"], infiniteMoney=True),
        "desiredLocks": after_money,
    }
    assert result(same) == {}
    after_rerolls = dict(after_money, rerolls=None)
    assert result(rerolls) == {
        "infiniteRerolls": True,
        "desiredFeatures": dict(baseline["desiredFeatures"], infiniteMoney=True, infiniteRerolls=True),
        "desiredLocks": after_rerolls,
    }
    assert result(rarity) == {"boonRarity": EPIC}
    assert result(gather) == {"gatheringProbabilities": {"fishing": 75}}
    assert result(chaos) == {"chaosGateProbability": 40} and result(cleared) == {"chaosGateProbability": None}

    (profile,) = result(saved, "independent")["profiles"]
    assert profile["name"] == PRESET and profile["shortcuts"] == SHORTCUTS
    assert datetime.fromisoformat(profile["updatedAt"]).tzinfo is not None
    (profile_path,) = (directory / "profiles").glob("*.json")
    preset = json.loads(profile_path.read_bytes())
    assert preset["name"] == PRESET and preset["shortcuts"] == SHORTCUTS
    wanted = {
        "infiniteMoney": True,
        "infiniteRerolls": True,
        "gameSpeed": 1.5,
        "boonRarity": EPIC,
        "gatheringProbabilities": {"fishing": 75},
        "chaosGateProbability": None,
    }
    assert {key: preset["desired"][key] for key in wanted} == wanted

    assert replay == enabled and conflict["ok"] is False and conflict["error"]["code"] == "duplicate_conflict"
    assert invalid["ok"] is False and invalid["error"] == {
        "code": "invalid_request",
        "presentation": "hades2.error.percentRange",
    }
    assert invalid_rarity["ok"] is False and invalid_rarity["error"] == {
        "code": "invalid_request",
        "presentation": "hades2.error.invalidRarityMultiplier",
    }
    unchanged = result(refresh)
    assert unchanged == result(off) and unchanged["desiredFeatures"]["infiniteMoney"] is False
    detached(unchanged)
    assert unchanged["desiredLocks"] == after_rerolls
    assert json.loads(preferences.read_bytes())["infiniteMoney"] is False  # A cached receipt did not reapply the edit.

    before, explicit, legacy, other = replies(
        worker, manifest, home,
        request("speed-baseline", "reload_preferences"),
        request("speed-receipt", "set_desired", feature="gameSpeed", value=1.5, includeSpeedReceipt=True),
        setting("speed-legacy", "gameSpeed", 1.5),
        request("other-setting", "set_desired", feature="infiniteMoney", value=False, includeSpeedReceipt=True),
    )
    assert result(before)["gameSpeed"] == 1.5
    assert result(explicit) == {
        "connected": False, "gameSpeed": 1.5, "featureErrorPresentations": {}, "runtimeDiagnostics": None,
    }
    assert result(legacy) == result(other) == {}
    print("hades2_detached_speed_receipt_opt_in_ok")

    reopened, loaded, restored = replies(
        worker,
        manifest,
        home,
        request("reopen", "reload_preferences"),
        request("profile", "load_profile", name=PRESET),
        request("refresh", "reload_preferences"),
    )
    assert result(reopened) == unchanged
    loaded_state = result(loaded)
    assert loaded_state["loadedProfile"] == PRESET and loaded_state["shortcuts"] == SHORTCUTS
    restored_state = result(restored)
    detached(restored_state)
    assert restored_state["desiredLocks"] == after_rerolls
    assert {key: restored_state[key] for key in wanted} == wanted
    disk = preferences.read_bytes()
    assert {key: json.loads(disk)[key] for key in wanted} == wanted

    lock = preferences.with_suffix(".json.lock")
    lock.unlink()
    lock.mkdir()  # Make an ordinary filesystem save fail without changing the stored document.
    refused, reset_refused = replies(
        worker,
        manifest,
        home,
        setting("failed-write", "gameSpeed", 4),
        request("failed-reset", "reset_desired"),
    )
    for row in (refused, reset_refused):
        assert row["ok"] is False and row["error"]["code"] == "persistence_failed", row
        assert row["state"] == restored_state, row
    assert preferences.read_bytes() == disk
    lock.rmdir()

    (reset,) = replies(worker, manifest, home, request("reset", "reset_desired"))
    reset_state = result(reset)
    detached(reset_state)
    assert reset_state["gameSpeed"] == 1 and reset_state["desiredFeatures"]["infiniteMoney"] is False
    assert reset_state["desiredFeatures"]["infiniteRerolls"] is False
    assert reset_state["desiredLocks"] == dict(locks, resources={}, rerolls=None)
    assert json.loads(preferences.read_bytes())["gameSpeed"] == 1
    assert json.loads(profile_path.read_bytes()) == preset

    # Quit uses the same durable reset even for a never-attached Worker.
    # Its command is not the executable-signature restore operation.
    enabled, refusal, finished = replies(
        worker, manifest, home,
        setting("quit-enable", "infiniteMoney", True),
        request("quit-invalid", "finish_session", unexpected=True),
        request("quit", "finish_session"),
    )
    assert result(enabled)["desiredFeatures"]["infiniteMoney"] is True
    assert refusal["ok"] is False and refusal["error"]["code"] == "invalid_request"
    final = result(finished)
    detached(final)
    assert final["gameSpeed"] == 1 and final["desiredFeatures"]["infiniteMoney"] is False
    assert json.loads(preferences.read_bytes())["infiniteMoney"] is False
    assert json.loads(profile_path.read_bytes()) == preset  # A profile is not session intent.
    return len(batch) + 13


def receipt(worker, manifest, home, outcome):
    directory = home / DATA
    directory.mkdir(parents=True)
    file = directory / "runtime-recovery.json"
    data = {"applied": True, "requestId": "old", "actionOutcome": "completed"} if outcome == "confirmed" else None
    row = {"method": "set_resource", "requestId": "old", "outcome": outcome, "receipt": data}
    journal = {"schemaVersion": 1, "pid": 4242, "identity": "birth-A", "requests": [dict(row, id="event")]}
    original = (json.dumps(journal, indent=2) + "\n").encode()
    file.write_bytes(original)
    recovery = dict(row, pid=4242)

    waiting, edited = replies(
        worker,
        manifest,
        home,
        request("inspect", "reload_preferences"),
        setting("local-intent", "invincibility", True),
    )
    detached(result(waiting), recovery)
    assert result(edited)["invincibility"] is True
    assert file.read_bytes() == original
    (restarted,) = replies(worker, manifest, home, request("reopen", "reload_preferences"))
    state = result(restarted)
    detached(state, recovery)
    assert state["desiredFeatures"]["invincibility"] is True
    assert state["resources"] == [] and "actionOutcome" not in state and "requestId" not in state
    assert file.read_bytes() == original
    return 3


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker", type=Path, help="use a prebuilt Swift worker without any backend build inputs")
    parser.add_argument("--manifest", type=Path, default=ROOT / "Modules/hades2/module.json")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="h2-settings-oracle-") as temporary:
        root = Path(temporary)
        worker = args.worker
        if worker is None:
            # Build preparation still uses the repository's shared build tooling.
            # The oracle can run from only the prebuilt Worker, its manifest and the test helper.
            sys.path[:0] = [str(ROOT / "Tools")]
            from fixture_worker_build import build_fixture_worker

            worker = root / "worker"
            build_fixture_worker(ROOT, "hades2", worker, optimize=False)
        manifest = args.manifest.resolve()
        check_namespace(root / "namespace", worker.resolve(), manifest)
        check_schema(root / "schema", worker.resolve(), manifest)
        check_historical_profiles(root / "historical-profiles", worker.resolve(), manifest)
        total = settings(worker.resolve(), manifest, root / "settings")
        for outcome in ("unknown", "confirmed"):
            total += receipt(worker.resolve(), manifest, root / outcome, outcome)
    print(f"Hades II independent offline settings: {total} Swift Worker replies and persisted bytes verified")


if __name__ == "__main__":
    main()
