"""Reconcile only missing durable locks after a verified Hades configure."""

import copy
import json
import os
from pathlib import Path
import tempfile
from unittest.mock import patch

from hades_connected_vectors import defaults, host_state, observation, receipt
from portable_worker_fixture import launch_worker_fixture


def scenarios():
    cases, expected = {}, {}
    for scene in ("house", "run"):
        start = observation(scene)
        resources = {"Gems": 3} if scene == "house" else {}
        restored = dict(start, health=28, healthLock={"current": 28, "max": 50}, healthLocked=True,
                        money=75, moneyLock=75, moneyLocked=True, rerolls=0, rerollsLock=0, rerollsLocked=True,
                        resourceLocks=resources, resources=start["resources"] | resources)
        cleared = dict(start, health=28, money=75, rerolls=0, resources=restored["resources"])
        prefs = defaults(healthLock={"current": 28, "max": 50}, moneyLock=75, rerollsLock=0, resourceLocks=resources)
        apply = {"health": {"current": 28, "max": 50}, "money": 75, "rerolls": 0}
        clear = dict.fromkeys(("health", "money", "rerolls"))
        if scene == "house":
            apply["resourceLocks"], clear["resourceLocks"] = resources, {}
        for step, initial, result, desired, sent in (
            ("restore", start, restored, prefs, [apply]),
            ("retained", restored, restored, prefs, []),
            ("clear", restored, cleared, defaults(), [clear]),
        ):
            name = scene + step
            cases[name] = {"desired": desired, "initial": receipt("configure", initial),
                           "reply": receipt("configure_locks", result)}
            expected[name] = (host_state(result), sent)
    return cases, expected


def run(binary):
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
        root = Path(tmp)
        cases, expected = scenarios()
        # Change the returned observation, not the saved document. A partial
        # handshake, stale owner or lost ACK must not retire the pending row.
        failures = {"lost": "outcome_unknown", "lostAck": "restart_required", "wrongHero": "outcome_unknown",
                    "malformed": "outcome_unknown", "stale": "outcome_unknown", "loading": "not_connected",
                    "replaced": "outcome_unknown", "equivalent": "outcome_unknown",
                    "cancelled": "runtime_not_ready", "staleOwner": "runtime_not_ready",
                    "refused": "runtime_not_ready", "wrongRefusal": "outcome_unknown", "untyped": "outcome_unknown",
                    "badReadback": "outcome_unknown", "staleResources": "outcome_unknown",
                    "missingResources": "not_connected", "conflict": "invalid_value",
                    "different": "outcome_unknown", "rawValueDrift": "outcome_unknown",
                    "materialValueDrift": "outcome_unknown"}
        for name in failures:
            cases[name] = copy.deepcopy(cases["houserestore"])
        cases["equivalent"]["initial"]["result"]["heroId"] = "H\u00e9ro"
        cases["equivalent"]["reply"]["result"]["heroId"] = "He\u0301ro"
        cases["wrongHero"]["reply"]["result"]["heroId"] = "replacement"
        cases["malformed"]["reply"]["result"].pop("healthLock")
        cases["stale"]["reply"]["__mgtReceipt"]["method"] = "status"
        cases["loading"]["initial"]["result"].update(scene="loading", status="waiting")
        cases["missingResources"]["initial"]["result"]["resourcesReady"] = False
        cases["conflict"]["initial"]["result"]["features"]["rerollsNoDecrease"] = True
        cases["badReadback"]["reply"]["result"]["features"]["moneyNoDecrease"] = True
        cases["staleResources"]["reply"]["result"]["resourcesReady"] = False
        cases["different"]["reply"]["result"].update(moneyLock=73, money=73)
        cases["rawValueDrift"]["reply"]["result"]["money"] = 74
        cases["materialValueDrift"]["reply"]["result"]["resources"]["Gems"] = 2
        # A saved target that is already marked armed is not enough: a fresh
        # actual drift still needs the ordinary one-time restoration.
        cases["retainedDrift"] = copy.deepcopy(cases["houseretained"])
        cases["retainedDrift"]["initial"]["result"]["money"] = 74
        expected["retainedDrift"] = expected["houserestore"]
        cases["dormantMoney"] = copy.deepcopy(cases["houserestore"])
        del cases["dormantMoney"]["reply"]["result"]["money"]
        (root / "locks.json").write_text(json.dumps(cases))

        result = launch_worker_fixture([str(binary), str(root), "locks"], journey="hades.connected_locks",
                                       budgets={"hades.connected_locks": 15}, capture_output=True, text=True)
        assert result.returncode == 0, result.stderr
        outputs = {row["name"]: row for row in map(json.loads, result.stdout.splitlines())}
        assert outputs.keys() == cases.keys()
        for name, row in outputs.items():
            marker_file = root / name
            marker = json.loads(marker_file.read_bytes()) if marker_file.exists() else None
            assert row["error"] == failures.get(name), row
            if name in expected:
                state, sent = expected[name]
                assert row["sent"] == sent and row["ack"] == bool(sent), row
                for key in ("health", "maxHealth", "healthLock", "money", "moneyLock", "rerolls", "rerollsLock",
                            "resourceLocks", "healthLocked", "moneyLocked", "rerollsLocked", "scene", "heroId"):
                    assert row["state"][key] == state[key], (name, key)
            elif name == "dormantMoney":
                assert row["state"]["moneyLock"] == 75 and row["state"]["moneyLocked"]
                assert "money" not in row["state"] and row["ack"] and len(row["sent"]) == 1
            elif name in ("cancelled", "refused"):
                assert not row["ack"] and len(row["sent"]) == 1 and row["state"]["moneyLock"] is None
            elif name == "staleOwner":
                assert not row["ack"] and marker is None and len(row["sent"]) == 1
                assert row["state"]["connected"] and row["state"]["status"] == "waiting"
                assert not row["state"]["heroReady"] and row["state"]["target"] == {"heroId": ""}
                assert "money" not in row["state"] and row["state"]["moneyLock"] is None
            elif row["error"] in ("not_connected", "invalid_value"):
                assert not row["sent"] and not row["ack"] and row["state"]["moneyLock"] is None
            else:
                unconfirmed = name in ("wrongHero", "malformed", "equivalent", "badReadback", "staleResources",
                                       "different", "rawValueDrift", "materialValueDrift")
                assert row["ack"] is unconfirmed and row["state"] is None and len(row["sent"]) == 1
                assert marker["schemaVersion"] == 5 and len(marker["requests"]) == 1
                record = marker["requests"][0]
                assert record["method"] == "configure_locks" and record["requestId"] is None and record["id"]
                assert record["outcome"] == ("confirmed" if name == "lostAck" else "unconfirmed" if unconfirmed else "unknown")
                if name == "lostAck" or unconfirmed:
                    assert record["receipt"]["ackId"] and record["receipt"]["ackSequence"] == 23
                else:
                    assert record["receipt"] is None
                continue
            assert marker is None
        print("hades_connected_locks_ok", len(outputs))
