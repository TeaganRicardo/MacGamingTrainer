"""Hero numbers, gains and permanent edits through independent receipts and on-disk locks."""

import copy
import json
import os
from pathlib import Path
import tempfile
from unittest.mock import patch

from hades_connected_vectors import OWNER, PROCESS, defaults, host_state, observation, receipt
from portable_worker_fixture import launch_worker_fixture


def scenario(locked, permanent=False):
    state = observation("run", max_gauge=100)
    metric_target = dict(OWNER, metricOwner="map-A")
    state["metricOwner"] = metric_target["metricOwner"]
    state["resourceOwnerToken"] = "save-A"
    desired = defaults(healthLock={"current": 45, "max": 50}, moneyLock=75, rerollsLock=2,
                       resourceLocks={"Gems": 8}) if locked else defaults()
    durable = dict(desired)
    steps, expected = [], []

    def step(name, command, params=None, rows=(), error=None, sent=None):
        request = {"id": name, "command": command, "params": params or {}}
        steps.append({"request": request, "rows": list(rows)})
        response = {"ok": error is None, "targetScope": PROCESS}
        if error is None:
            response["result"] = host_state(rows[-1]["result"])
        else:
            response["error"] = dict(zip(("code", "presentation"), error, strict=True))
            if error[0] in ("gain_unchanged", "value_adjusted"):
                response["state"] = host_state(rows[-1]["result"])
        expected.append((response, sent or [], copy.deepcopy(durable)))

    def command(name, operation, params, *, unbound=False, error=None):
        if operation in ("set_resource", "lock_resource", "gain_resource") and params.get("resource") != "Money":
            params = dict(params, expectedResourceOwner="save-A")
        sent = dict(params, requestId=name)
        if unbound:
            sent.pop("target", None)
        step(name, operation, params, [receipt(operation, state)], error, [{"method": operation, "params": sent}])

    def invalid(name, operation, params, error=("invalid_value", "hades.error.invalidValue")):
        step(name, operation, params, error=error)

    start = [receipt("configure", state)]
    if locked:
        state = dict(state, health=45, healthLock={"current": 45, "max": 50}, healthLocked=True,
                     money=75, moneyLock=75, moneyLocked=True, rerolls=2, rerollsLock=2, rerollsLocked=True,
                     resourceLocks={"Gems": 8}, resources=dict(state["resources"], Gems=8))
        start.append(receipt("configure_locks", state))
    step("start", "connect", rows=start)
    if permanent:
        state.update(scene="loading", status="waiting", heroId="", heroReady=False,
                     health=0, maxHealth=0, money=0, rerolls=0, maxGodGauge=0)
        del state["roomName"], state["world"]
        step("loading", "status", rows=[receipt("status", state)])

        state["resources"] = dict(state["resources"], Gems=0)
        if locked:
            state["resourceLocks"] = durable["resourceLocks"] = {"Gems": 0}
        command("gems", "set_resource", {"resource": "Gems", "value": 0, "target": OWNER}, unbound=True)
        state.update(scene="house", roomName="DeathArea")
        step("hub", "status", rows=[receipt("status", state)])
        for key in ("MetaPoints", "SuperGems", "LockKeys", "SuperLockKeys", "GiftPoints", "SuperGiftPoints"):
            state["resources"][key] = 12 if key == "MetaPoints" else 14
            command(key, "set_resource", {"resource": key, "value": 14}, unbound=True,
                    error=("value_adjusted", "hades.error.valueAdjusted") if key == "MetaPoints" else None)
        for name, key, value in (("gold", "Money", 1), ("invalid", "Other", 1), ("negative", "Gems", -1),
                                 ("high", "Gems", 1_000_000_001), ("bool", "Gems", True), ("float", "Gems", 1.5)):
            invalid(name, "set_resource", {"resource": key, "value": value})
        state.update(scene="main_menu", resourcesReady=False)
        del state["roomName"]
        step("menu", "status", rows=[receipt("status", state)])
        return {"desired": desired, "steps": steps}, expected

    for field, value in (("rerolls", 0), ("health", 38), ("money", 107), ("godGauge", 22)):
        state[field] = value
        if locked and field != "godGauge":
            lock = {"current": 38, "max": 50} if field == "health" else value
            state[field + "Lock"] = durable[field + "Lock"] = lock
        command(field, "set_value", {"field": field, "value": value, "target": metric_target})
    if locked:
        lock = {"current": 26, "max": 26}
        state.update(maxHealth=26, health=26, healthLock=lock)
        durable["healthLock"] = lock
        command("max", "set_value", {"field": "maxHealth", "value": 26, "target": metric_target})
    for resource in ("Money", "Gems"):
        state["gained"] = 0 if locked else 7
        if not locked:
            if resource == "Money":
                state["money"] = 114
            else:
                state["resources"]["Gems"] = 7
        command("gain-" + resource, "gain_resource", {"resource": resource, "amount": 7, "target": OWNER},
                error=("gain_unchanged", "hades.error.gainLocked") if locked else None)
    if not locked:
        state["gained"] = 0
        command("blocked", "gain_resource", {"resource": "Money", "amount": 5, "target": OWNER},
                error=("gain_unchanged", "hades.error.gainBlocked"))
    invalid("no-owner", "set_value", {"field": "rerolls", "value": 3}, ("stale_target", "hades.error.staleTarget"))
    for name, operation, params in (
        ("negative", "set_value", {"field": "rerolls", "value": -1}),
        ("bool", "set_value", {"field": "money", "value": True}),
        ("unknown", "set_value", {"field": "other", "value": 1}),
        ("fraction", "gain_resource", {"resource": "Gems", "amount": 1.5}),
        ("limit", "gain_resource", {"resource": "Money", "amount": 1_000_001}),
    ):
        invalid(name, operation, dict(params, target=metric_target if operation == "set_value" else OWNER))
    invalid("rerolls", "set_value", {"field": "rerolls", "value": 2, "target": metric_target},
            ("duplicate_conflict", "host.backend.error.invalidRequest"))

    # The Pact countdown has a reading only while it runs. It keeps counting
    # below zero, where it can be refilled, and cannot expire while frozen.
    def countdown(name, seconds, error=None):
        params = {"field": "biomeTime", "value": seconds, "target": metric_target}
        if error is None:
            state["biomeTime"] = seconds
            command(name, "set_value", params)
        else:
            invalid(name, "set_value", params, error)

    def observed(name, seconds, frozen=False):
        state["biomeTime"] = seconds
        state["features"]["freezeTightDeadline"] = frozen
        step(name, "status", rows=[receipt("status", state)], sent=[{"method": "status", "params": {}}])

    countdown("time-inactive", 60, ("runtime_not_ready", "hades.biomeTime.inactive"))
    observed("time-expired", -3.5)
    countdown("time-refilled", 300)
    observed("time-running", 288.25)
    for name, seconds in (("time-fraction", 60.5), ("time-high", 1_000_000), ("time-negative", -1)):
        countdown(name, seconds, ("invalid_value", "hades.error.invalidValue"))
    countdown("time-zero", 0)
    observed("time-frozen", 31, frozen=True)
    countdown("time-frozen-zero", 0, ("invalid_value", "hades.error.biomeTimeFrozenZero"))
    countdown("time-frozen-edit", 999_999)
    return {"desired": desired, "steps": steps}, expected


def run(binary):
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
        root = Path(tmp)
        cases, expected = {}, {}
        for name in ("plain", "locked"):
            cases[name], expected[name] = scenario(name == "locked")
        for name in ("lost", "ack", "changed", "badCount", "badGain", "refused", "old", "actual"):
            data = copy.deepcopy(cases["plain"])
            action = data["steps"][5 if name == "badGain" else 1]
            action["fault"] = name
            data["steps"] = [data["steps"][0], action]
            cases[name] = data
        cases["old"]["steps"][1]["request"]["params"]["target"] = {"heroId": "old"}
        cases["badGain"]["steps"][1]["rows"][0]["result"]["gained"] = True
        cases["badCount"]["steps"][1]["rows"][0]["result"]["rerolls"] = False
        cases["changed"]["steps"][1]["rows"][0]["result"]["heroId"] = "other"
        cases["actual"]["steps"][1]["rows"][0]["result"]["rerolls"] = 4
        for name in ("metric-exact", "metric-stale", "metric-retired-receipt",
                     "metric-missing", "metric-empty", "metric-missing-target"):
            data = copy.deepcopy(cases["plain"])
            start, edit = data["steps"][:2]
            start["rows"][0]["result"]["metricOwner"] = "map-A"
            edit["request"]["params"]["target"]["metricOwner"] = "map-B" if name == "metric-stale" else "map-A"
            edit["rows"][0]["result"]["metricOwner"] = "map-B" if name == "metric-retired-receipt" else "map-A"
            if name == "metric-missing":
                # A ready Hero before map/save ownership must not dispatch.
                start["rows"][0]["result"].pop("metricOwner")
                edit["request"]["params"]["target"].pop("metricOwner")
            elif name == "metric-empty":
                start["rows"][0]["result"]["metricOwner"] = ""
                edit["request"]["params"]["target"]["metricOwner"] = ""
            elif name == "metric-missing-target":
                edit["request"]["params"]["target"].pop("metricOwner")
            data["steps"] = [start, edit]
            cases[name] = data
        for name, field, requested, actual in (("gauge-adjusted", "godGauge", 50, 25),
                                                ("gauge-unchanged", "godGauge", 50, 0),
                                                ("max-adjusted", "maxHealth", 75, 74)):
            data = copy.deepcopy(cases["plain"])
            start, edit = data["steps"][:2]
            edit["request"]["params"].update(field=field, value=requested)
            edit["rows"][0]["result"] = copy.deepcopy(start["rows"][0]["result"])
            edit["rows"][0]["result"][field] = actual
            # A known adjusted outcome does not retire the owner or fence the
            # next exact request. It keeps the native readback in error state.
            follow = copy.deepcopy(data["steps"][2])
            follow["rows"][0]["result"] = copy.deepcopy(edit["rows"][0]["result"])
            follow["rows"][0]["result"]["health"] = follow["request"]["params"]["value"]
            data["steps"] = [start, edit, follow]
            cases[name] = data
        for name in ("storage", "rollbackLost", "inconsistent", "lockedReadback", "lockedAck"):
            data = copy.deepcopy(cases["locked"])
            data["steps"] = data["steps"][:2]
            start, action = data["steps"]
            action["fault"] = "ack" if name == "lockedAck" else name
            if name in ("storage", "rollbackLost"):
                action["rows"].append(start["rows"][-1])
            elif name == "inconsistent":
                action["rows"][0]["result"]["rerollsLock"] = 3
            elif name == "lockedReadback":
                action["rows"][0]["result"].update(rerollsLock=4, rerolls=4)
            cases[name] = data
        for name, index, flag in (
            ("rerollsConflict", 1, "rerollsNoDecrease"),
            ("rerollsMissing", 1, "rerollsNoDecrease"),
            ("moneyConflict", 3, "moneyNoDecrease"),
            ("gainConflict", 6, "moneyNoDecrease"),
            ("gainMissing", 6, "moneyNoDecrease"),
            ("gainFraction", 6, "moneyNoDecrease"),
        ):
            data = copy.deepcopy(cases["locked"])
            action = data["steps"][index]
            data["steps"] = [data["steps"][0], action]
            result = action["rows"][0]["result"]
            if name.endswith("Missing"):
                del result["features"][flag]
            elif name == "gainFraction":
                result.update(money=1.1, moneyLock=1.1)
            else:
                result["features"][flag] = True
            cases[name] = data
        for name in ("permanent", "fixed"):
            cases[name], expected[name] = scenario(name == "fixed", permanent=True)
        for fault in ("noSave", "notReady", "replacement", "oldReceipt", "wrongMethod", "lost", "ack", "refused",
                      "balance", "missingLock", "wrongLock", "storage", "hero", "unloaded", "menuBefore", "menuAfter", "staleLock"):
            data = copy.deepcopy(cases["fixed"])
            data["steps"] = data["steps"][:3]
            loading, action = data["steps"][-2:]
            action["fault"] = fault
            result = action["rows"][0]["result"]
            if fault == "noSave":
                loading["rows"][0]["result"]["resourcesReady"] = False
            elif fault == "staleLock":
                loading["rows"][0]["result"]["resources"]["Gems"] = 3
            elif fault == "menuBefore":
                loading["rows"][0]["result"]["scene"] = "main_menu"
            elif fault == "menuAfter":
                result["scene"] = "main_menu"
            elif fault == "notReady":
                result["resourcesReady"] = False
            elif fault == "wrongMethod":
                action["rows"][0]["__mgtReceipt"]["method"] = "set_value"
            elif fault == "balance":
                result["resources"]["Gems"] = False
            elif fault == "missingLock":
                del result["resourceLocks"]["Gems"]
            elif fault == "wrongLock":
                result["resourceLocks"]["Gems"] = 8
            elif fault == "hero":
                action["request"] = cases["locked"]["steps"][1]["request"]
            cases["save-" + fault] = data
        for fault in ("storage", "rollbackStaleSave", "missingMetricOwner"):
            data = copy.deepcopy(cases["fixed"])
            start, _loading, action = data["steps"][:3]
            # A locked permanent edit succeeded with a real, still-bound Hero
            # and save. Only persistence failed; compensation must carry that
            # exact acknowledged scope and never enter a replacement save.
            before = copy.deepcopy(start["rows"][-1]["result"])
            action["rows"][0]["result"] = copy.deepcopy(before)
            action["rows"][0]["result"]["resources"]["Gems"] = 0
            action["rows"][0]["result"]["resourceLocks"]["Gems"] = 0
            action["rows"].append(copy.deepcopy(start["rows"][-1]))
            action["fault"] = "storage" if fault == "missingMetricOwner" else fault
            if fault == "missingMetricOwner":
                action["rows"][0]["result"].pop("metricOwner")
            data["steps"] = [start, action]
            cases["material-rollback-" + fault] = data
        for name in ("missing-owner", "stale-owner", "replacement-owner"):
            data = copy.deepcopy(cases["permanent"])
            data["steps"] = data["steps"][:3]
            loading, action = data["steps"][-2:]
            if name == "missing-owner":
                loading["rows"][0]["result"].pop("resourceOwnerToken")
                action["request"]["params"].pop("expectedResourceOwner")
            elif name == "stale-owner":
                action["request"]["params"]["expectedResourceOwner"] = "save-old"
            else:
                action["rows"][0]["result"]["resourceOwnerToken"] = "save-B"
            cases["material-" + name] = data
        data = copy.deepcopy(cases["plain"])
        gain = copy.deepcopy(next(step for step in data["steps"] if step["request"]["id"] == "gain-Gems"))
        gain["request"]["params"]["expectedResourceOwner"] = "save-old"
        data["steps"] = [data["steps"][0], gain]
        cases["material-gain-stale"] = data
        # Waiting for a Hero: a committed profile wants Gems, but only LockKeys
        # is currently observed. Editing MetaPoints must not adopt or lose either sibling.
        pending = dict(cases["permanent"]["desired"], resourceLocks={"Gems": 3})
        for fault in ("ok", "sibling", "balance", "replacement", "lost", "ack", "storage"):
            data = copy.deepcopy(cases["permanent"])
            data["steps"] = data["steps"][:2]
            loading = data["steps"][-1]["rows"][0]
            loading["result"]["resourceLocks"] = {"LockKeys": 2}
            loading["result"]["resources"].update(LockKeys=2, MetaPoints=5)
            for locked in (True, False):
                receipt = copy.deepcopy(loading)
                receipt["__mgtReceipt"]["method"] = "lock_resource"
                if locked:
                    receipt["result"]["resourceLocks"]["MetaPoints"] = 5
                if fault == "sibling":
                    del receipt["result"]["resourceLocks"]["LockKeys"]
                elif fault == "balance":
                    receipt["result"]["resources"]["MetaPoints"] = 4
                request = dict(id="add" if locked else "remove", command="lock_resource",
                               params=dict(resource="MetaPoints", locked=locked, expectedResourceOwner="save-A"))
                step = dict(request=request, rows=[receipt], fault=fault)
                if locked:
                    step["pendingProfile"] = pending
                data["steps"].append(step)
                if fault != "ok":
                    break
            cases["pending-" + fault] = data
        (root / "cases.json").write_text(json.dumps(cases))
        result = launch_worker_fixture([str(binary), str(root), "hero-values"], journey="hades.hero_values",
                                       budgets={"hades.hero_values": 15}, capture_output=True, text=True)
        assert result.returncode == 0, result.stderr
        outputs = {name: [] for name in cases}
        for row in map(json.loads, result.stdout.splitlines()):
            outputs[row["case"]].append(row)
        for name, originals in expected.items():
            for row, (reference, trace, desired) in zip(outputs[name], originals, strict=True):
                reply = row["reply"]
                assert row["stored"]["features"] == desired and row["recovery"] is None
                if reply["id"] in ("loading", "hub", "menu"):
                    assert row["trace"] == [dict(method="status", params={})] and not row["ready"]
                elif reply["id"] != "start":
                    assert row["trace"] == trace, (name, reply["id"], row["trace"], trace)
                assert reply["ok"] == reference["ok"], (name, reply["id"], reply.get("error"))
                if not reply["ok"]:
                    for key in ("code", "presentation"):
                        assert reply["error"][key] == reference["error"][key]
                if reply["ok"] or reply["error"]["code"] in ("gain_unchanged", "value_adjusted"):
                    field = "result" if reply["ok"] else "state"
                    actual = reply[field]
                    wanted = reference[field]
                    assert actual == wanted, (name, reply["id"], actual.keys() ^ wanted.keys())
                    assert reply["targetScope"] == reference["targetScope"]
        for name in sorted(set(cases) - set(expected)):
            if name.startswith("material-rollback-"):
                row = outputs[name][-1]
                assert not row["reply"]["ok"] and row["stored"] == {"schemaVersion": 99}
                if name.endswith("missingMetricOwner"):
                    assert [c["method"] for c in row["trace"]] == ["set_resource"]
                    assert row["reply"]["error"]["code"] == "preferences_unsupported_schema"
                    assert not row["ready"] and row["recovery"] is None and row["acks"] == 1
                    continue
                assert [c["method"] for c in row["trace"]] == ["set_resource", "configure_locks"]
                rollback = row["trace"][1]["params"]
                assert rollback["expectedResourceOwner"] == "save-A"
                assert rollback["target"] == dict(OWNER, metricOwner="map-A")
                assert rollback["resourceLocks"] == {"Gems": 8}
                assert row["recovery"] is None
                if name.endswith("storage"):
                    assert row["reply"]["error"]["code"] == "preferences_unsupported_schema" and row["acks"] == 2
                else:
                    assert row["reply"]["error"]["code"] == "runtime_not_ready" and row["acks"] == 1
                    assert not row["ready"]
                continue
            if name.startswith("material-"):
                row = outputs[name][-1]
                assert not row["reply"]["ok"] and row["stored"]["features"] == cases[name]["desired"]
                if name == "material-replacement-owner":
                    assert row["reply"]["error"]["completedUnconfirmed"] is True
                    assert row["recovery"]["outcome"] == "unconfirmed" and row["acks"] == 1
                    assert len(row["trace"]) == 1
                else:
                    assert row["reply"]["error"]["code"] == "stale_target"
                    assert row["recovery"] is None and row["acks"] == 0 and not row["trace"]
                continue
            if name.startswith("pending-"):
                for row in outputs[name][2:]:
                    assert not row["ready"] and len(row["trace"]) == 1
                    reply = row["reply"]
                    if name == "pending-ok":
                        live, durable = {"LockKeys": 2}, {"Gems": 3}
                        if reply["id"] == "add":
                            live["MetaPoints"] = durable["MetaPoints"] = 5
                        assert reply["ok"] and row["acks"] == 1 and row["recovery"] is None
                        assert reply["result"]["resourceLocks"] == live
                        assert row["stored"]["features"] == dict(pending, resourceLocks=durable)
                    elif name == "pending-storage":
                        assert not reply["ok"] and reply["error"]["code"] == "preferences_unsupported_schema"
                        assert row["acks"] == 1 and row["recovery"] is None and row["stored"] == {"schemaVersion": 99}
                        assert reply["state"]["resourceLocks"] == {"LockKeys": 2, "MetaPoints": 5}
                    else:
                        confirmed = name == "pending-ack"
                        unconfirmed = name in ("pending-sibling", "pending-balance")
                        assert not reply["ok"] and row["acks"] == int(confirmed or unconfirmed)
                        assert reply["error"].get("completedUnconfirmed", False) is unconfirmed
                        assert row["stored"]["features"] == pending
                        assert reply["error"]["code"] == ("restart_required" if confirmed else "outcome_unknown")
                        assert row["recovery"]["outcome"] == ("confirmed" if confirmed else "unconfirmed" if unconfirmed else "unknown")
                continue
            if name.startswith("save-"):
                _, _, row = outputs[name]
                fault = name[5:]
                assert not row["ready"] and not row["reply"]["ok"], name
                if fault == "storage":
                    assert row["stored"] == {"schemaVersion": 99} and len(row["trace"]) == row["acks"] == 1
                    assert row["reply"]["error"]["code"] == "preferences_unsupported_schema"
                    assert row["recovery"] is None and "state" not in row["reply"]
                    continue
                assert row["stored"]["features"] == cases[name]["desired"]
                if fault == "staleLock":
                    assert row["reply"]["error"]["code"] == "debugger_protocol" and row["recovery"] is None
                    assert not row["trace"] and not row["acks"]
                elif fault in ("noSave", "hero", "refused", "unloaded", "menuBefore"):
                    code = "not_connected" if fault == "hero" else "runtime_not_ready"
                    assert row["reply"]["error"]["code"] == code and row["recovery"] is None
                    assert len(row["trace"]) == int(fault in ("refused", "unloaded")) and not row["acks"]
                    if fault == "unloaded":
                        assert row["reply"]["error"]["presentation"] == "hades.error.resourcesNotReady"
                        state = row["reply"]["state"]
                        assert state["connected"] and state["status"] == "waiting"
                        assert not state["resourcesReady"] and "resourceOwnerToken" not in state
                else:
                    assert len(row["trace"]) == 1 and "state" not in row["reply"]
                    assert row["reply"]["error"]["code"] == ("restart_required" if fault == "ack" else "outcome_unknown")
                    unconfirmed = fault in ("notReady", "balance", "missingLock", "wrongLock", "menuAfter")
                    assert row["reply"]["error"].get("completedUnconfirmed", False) is unconfirmed
                    assert row["recovery"]["outcome"] == ("confirmed" if fault == "ack" else
                                                           "unconfirmed" if unconfirmed else "unknown")
                    assert row["acks"] == int(fault == "ack" or unconfirmed), name
                continue
            if name in ("gauge-adjusted", "gauge-unchanged", "max-adjusted"):
                _, row, follow = outputs[name]
                actual = cases[name]["steps"][1]["rows"][0]["result"]
                params = cases[name]["steps"][1]["request"]["params"]
                assert not row["reply"]["ok"] and row["reply"]["error"]["code"] == "value_adjusted"
                assert row["reply"]["error"]["presentation"] == "hades.error.valueAdjusted"
                assert row["reply"]["state"][params["field"]] == actual[params["field"]]
                assert row["ready"] and row["recovery"] is None and row["acks"] == 1
                assert row["stored"]["features"] == cases[name]["desired"]
                assert follow["reply"]["ok"] and follow["ready"] and follow["acks"] == 1 and follow["recovery"] is None
                continue
            _, row = outputs[name]
            if name.startswith("metric-"):
                assert row["stored"]["features"] == cases[name]["desired"]
                if name == "metric-exact":
                    assert row["reply"]["ok"] and row["reply"]["result"]["metricOwner"] == "map-A"
                    assert row["trace"][0]["params"]["target"]["metricOwner"] == "map-A" and row["acks"] == 1
                elif name in ("metric-stale", "metric-missing", "metric-empty", "metric-missing-target"):
                    assert row["reply"]["error"]["code"] == "stale_target" and not row["trace"] and not row["acks"]
                    assert row["recovery"] is None
                else:
                    assert row["reply"]["error"]["completedUnconfirmed"] is True and row["acks"] == 1
                    assert row["recovery"]["outcome"] == "unconfirmed" and len(row["trace"]) == 1
                continue
            if name in ("storage", "rollbackLost"):
                assert row["stored"] == {"schemaVersion": 99}
                assert [c["method"] for c in row["trace"]] == ["set_value", "configure_locks"]
                assert row["trace"][1]["params"]["rerolls"] == 2
                assert row["trace"][1]["params"]["target"] == dict(OWNER, metricOwner="map-A")
                if name == "storage":
                    assert row["reply"]["error"]["code"] == "preferences_unsupported_schema"
                    assert row["reply"]["state"]["rerolls"] == 2 and row["recovery"] is None
                else:
                    assert row["reply"]["error"]["code"] == "outcome_unknown" and "state" not in row["reply"]
                    assert row["recovery"]["method"] == "configure_locks" and row["recovery"]["outcome"] == "unknown"
                continue
            assert row["stored"]["features"] == cases[name]["desired"], name
            if name in ("old", "refused"):
                assert row["reply"]["error"]["code"] == "runtime_not_ready" and row["recovery"] is None
                assert len(row["trace"]) == int(name == "refused")
            else:
                assert len(row["trace"]) == 1 and "state" not in row["reply"], name
                confirmed = name in ("ack", "lockedAck")
                unconfirmed = name not in ("lost", "ack", "lockedAck")
                assert row["reply"]["error"]["code"] == ("restart_required" if confirmed else "outcome_unknown"), name
                assert row["reply"]["error"].get("completedUnconfirmed", False) is unconfirmed
                assert row["recovery"]["outcome"] == ("confirmed" if confirmed else "unconfirmed" if unconfirmed else "unknown")
                assert row["acks"] == int(confirmed or unconfirmed), name
        print("hades_hero_values_ok", sum(map(len, outputs.values())))
