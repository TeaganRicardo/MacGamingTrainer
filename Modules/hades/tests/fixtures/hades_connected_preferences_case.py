"""Connected profile, reconnect and disable on one generated resident per scene."""

import copy
import json
import os
from pathlib import Path
import tempfile
from unittest.mock import patch

from hades_connected_vectors import defaults, host_state, observation, receipt, resident_features
from portable_worker_fixture import launch_worker_fixture


def scenario(scene):
    profile = defaults(infiniteMoney=True, rerollsLock=2, resourceLocks={"Gems": 3},
                       boonRarityTarget="Epic", boonForceDuo=True, fishingChance=0, chaosGateChance=12.5)
    shortcuts = {"fullGodGauge": {"keyCode": 9, "modifiers": 256, "keyLabel": "V"}}
    blank = observation(scene)
    feature_state = copy.deepcopy(blank)
    feature_state["features"]["moneyNoDecrease"] = True
    feature_state["activeFeatures" if scene == "run" else "dormantFeatures"]["moneyNoDecrease"] = True
    locked = dict(feature_state, rerolls=2, rerollsLock=2, rerollsLocked=True, resourceLocks={"Gems": 3},
                  resources=dict(blank["resources"], Gems=3))
    rarity = dict(locked, boonRarityTarget="Epic", boonForceDuo=True)
    fishing = dict(rarity, fishingChance=0)
    complete = dict(fishing, chaosGateChance=12.5)
    disabled = dict(blank, rerolls=2, resources=locked["resources"])

    configure = {"features": resident_features()}
    configured = {"features": resident_features(money=True)}
    locks = {"health": None, "money": None, "rerolls": 2, "resourceLocks": {"Gems": 3}}
    tail = [("set_boon_rarity", {"target": "Epic", "forceLegendary": False, "forceDuo": True}, rarity),
            ("set_fishing_chance", {"chance": 0}, fishing),
            ("set_chaos_gate_chance", {"chance": 12.5}, complete)]
    sequences = [
        ("connect", defaults(), None, [("configure", configure, blank)]),
        ("load_profile", profile, shortcuts, [("configure", configured, feature_state),
                                                ("configure_locks", locks, locked), *tail]),
        ("connect", profile, None, [("configure", configured, locked), *tail]),
        ("disable_all", defaults(), None, [("disable_all", {}, disabled)]),
        ("connect", defaults(), None, [("configure", configure, disabled)]),
    ]
    steps, expected = [], []
    for command, desired, bindings, rows in sequences:
        steps.append({"command": command, "rows": [receipt(method, state) for method, _, state in rows]})
        expected.append({"error": None, "recovery": None, "desired": desired, "shortcuts": bindings,
                         "trace": [{"method": method, "params": params, "desired": desired}
                                   for method, params, _ in rows], "state": host_state(rows[-1][2])})
    return {"profile": profile, "shortcuts": shortcuts, "steps": steps}, expected


def run(binary):
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
        root = Path(tmp)
        cases, expected = {}, {}
        for scene in ("house", "run"):
            cases[scene], expected[scene] = scenario(scene)
        faults = {"refused": "runtime_not_ready", "lost": "outcome_unknown", "lostAck": "restart_required",
                  "malformed": "outcome_unknown", "changedHero": "outcome_unknown"}
        for name in faults:
            cases[name] = copy.deepcopy(cases["house"])
        faults.update(metricTarget="outcome_unknown", metricGateMissing="outcome_unknown")
        for name in ("metricTarget", "metricGateMissing"):
            cases[name] = copy.deepcopy(cases["house"])
            bad = cases[name]["steps"][1]["rows"][0]["result"]
            if name == "metricTarget":
                bad["features"]["damageMultiplier"] = 2
            else:
                del bad["activeFeatures"]["damageMultiplierLocked"]
        cases["malformed"]["steps"][1]["rows"][1]["result"]["features"].pop("moneyNoDecrease")
        cases["changedHero"]["steps"][1]["rows"][3]["result"]["heroId"] = "other"
        cleanup_faults = ("cleanup-raw-lock", "cleanup-material-lock", "cleanup-feature")
        for name in cleanup_faults:
            data = copy.deepcopy(cases["house"])
            start, disable = data["steps"][0], data["steps"][3]
            state = disable["rows"][0]["result"]
            if name == "cleanup-raw-lock":
                state.update(moneyLocked=True, moneyLock=75, money=75)
            elif name == "cleanup-material-lock":
                state["resourceLocks"] = {"Gems": 3}
            else:
                state["features"]["invincibility"] = True
                state["activeFeatures"]["invincibility"] = True
                state["invincible"] = True
            data["steps"] = [start, disable]
            cases[name] = data
        (root / "input.json").write_text(json.dumps(cases))

        result = launch_worker_fixture([str(binary), str(root), "preferences"], journey="hades.connected_preferences",
                                       budgets={"hades.connected_preferences": 15}, capture_output=True, text=True)
        assert result.returncode == 0, result.stderr
        outputs = {row["name"]: row["steps"] for row in map(json.loads, result.stdout.splitlines())}
        assert outputs.keys() == cases.keys()
        for scene, wanted in expected.items():
            assert outputs[scene] == wanted, scene
        for name in cleanup_faults:
            first, row = outputs[name]
            assert first == expected["house"][0]
            assert row["error"] == "effects_unconfirmed" and row["recovery"] is None
            assert row["desired"] == defaults() and row["state"] is not None
            assert [c["method"] for c in row["trace"]] == ["disable_all"]
        for name, error in faults.items():
            first, row = outputs[name]
            assert first["error"] is None and row["error"] == error
            assert row["desired"] == cases[name]["profile"] and row["shortcuts"] == cases[name]["shortcuts"]
            assert first == expected["house"][0]
            count = 1 if name.startswith("metric") else 2 if name == "malformed" else 4
            assert row["trace"] == expected["house"][1]["trace"][:count]
            if name == "refused":
                assert row["recovery"] is None and row["state"]["boonForceDuo"] is True
                assert row["state"]["fishingChance"] is None and row["state"]["chaosGateChance"] is None
            else:
                assert row["state"] is None and row["recovery"]["method"] == row["trace"][-1]["method"]
                assert row["recovery"]["outcome"] == ("confirmed" if name == "lostAck" else
                                                       "unconfirmed" if name in ("malformed", "changedHero", "metricTarget", "metricGateMissing") else "unknown")
        print("hades_connected_preferences_ok", len(outputs))
