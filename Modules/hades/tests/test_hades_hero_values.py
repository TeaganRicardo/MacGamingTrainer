"""Hero numbers, gains and permanent edits: compare generated Lua receipts, ACKs and on-disk locks."""

import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

from hades_lua_fixture import PersistentGameLua, adapter_for
from core.protocol import JsonlRequestRouter
from games.hades.schema import default_preferences
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs  # noqa: E402

MGT_PLATFORM = "both"
MODULE = ROOT / "Modules/hades"


class Recorded(PersistentGameLua):
    mailbox_mode = "mailbox"

    def execute(self, source, *, mutating=False):
        raw = super().execute(source, mutating=mutating)
        self.rows.append(copy.deepcopy(raw))
        return raw


def baseline(home, locked, permanent=False):
    game = Recorded()
    game.native("""
        RoomSetData = {}
        CurrentRun.CurrentRoom = { Name = "RoomOpening" }
        CurrentRun.Hero.SuperMeter = 0
        CurrentRun.Hero.SuperMeterLimit = 100
        function BuildSuperMeter(run, delta) run.Hero.SuperMeter = run.Hero.SuperMeter + delta end
        function UpdateSuperMeterUI() end
        function AddResource(name, amount)
          GameState.Resources[name] = (GameState.Resources[name] or 0) + amount
          UpdateResourceUI(name, GameState.Resources[name])
        end
        gainCalls = 0
        function AddMoney(amount)
          gainCalls = gainCalls + 1
          CurrentRun.Money = CurrentRun.Money + (block and 0 or amount)
          UpdateMoneyUI(CurrentRun.Money)
        end
    """)
    if permanent:
        game.native("""
            function UpdateResourceUI(name, value)
              if name == 'MetaPoints' and value == 14 then GameState.Resources[name] = 12 end
            end
        """)
    adapter, runtime, _, store = adapter_for(home, game)
    router = JsonlRequestRouter(adapter, target_running_probe=lambda: False)
    desired = default_preferences()
    if locked:
        desired.update(healthLock=dict(current=45, max=50), moneyLock=75, rerollsLock=2, resourceLocks={"Gems": 8})
    store.save(desired)
    steps, expected = [], []

    def step(name, command, **params):
        game.rows = []
        request = dict(id=name, command=command, params=params)
        with patch.object(runtime, "command", wraps=runtime.command) as calls, patch("logging.exception"):
            response = router.handle(request)
            sent = list(calls.call_args_list)
            assert router.handle(request) == response and sent == calls.call_args_list
        steps.append(dict(request=request, rows=game.rows))
        expected.append((response, [dict(method=c.args[0], params=c.args[1]) for c in sent], store.load()))
        return response

    try:
        target = step("start", "connect")["result"]["target"]
        if permanent:
            game.native("CurrentRun.CurrentRoom = nil; CurrentRun.Hero.ObjectId = nil")
            loading = step("loading", "status")["result"]
            assert loading["scene"] == "loading" and loading["resourcesReady"] and not loading["heroReady"]
            edit = step("gems", "set_resource", resource="Gems", value=0, target=target)
            assert edit["result"]["resources"]["Gems"] == 0
            assert store.load()["resourceLocks"] == ({"Gems": 0} if locked else {})
            game.native("CurrentRun = nil; CurrentDeathAreaRoom = { Name = 'DeathArea' }")
            house = step("hub", "status")["result"]
            assert house["resourcesReady"] and not house["heroReady"]
            for key in ("MetaPoints", "SuperGems", "LockKeys", "SuperLockKeys", "GiftPoints", "SuperGiftPoints"):
                observed = step(key, "set_resource", resource=key, value=14)["result"]["resources"][key]
                assert observed == (12 if key == "MetaPoints" else 14)
            for rid, key, value in (("gold", "Money", 1), ("invalid", "Other", 1), ("negative", "Gems", -1),
                                    ("high", "Gems", 1_000_000_001), ("bool", "Gems", True), ("float", "Gems", 1.5)):
                assert step(rid, "set_resource", resource=key, value=value)["error"]["code"] == "invalid_value"
            game.native("CurrentDeathAreaRoom = nil")
            assert not step("menu", "status")["result"]["resourcesReady"]
            return dict(desired=desired, steps=steps), expected
        for field, value in (("rerolls", 0), ("health", 38), ("money", 107), ("godGauge", 22)):
            assert step(field, "set_value", target=target, field=field, value=value)["ok"]
        if locked:
            assert step("max", "set_value", target=target, field="maxHealth", value=26)["ok"]
            assert store.load()["healthLock"] == {"current": 26, "max": 26}
        for resource in ("Money", "Gems"):
            reply = step("gain-" + resource, "gain_resource", target=target, resource=resource, amount=7)
            if locked:
                assert reply["error"]["presentation"] == "hades.error.gainLocked"
            else:
                assert reply["ok"] and "gained" not in reply["result"]
        if not locked:
            game.native("block = true")
            reply = step("blocked", "gain_resource", target=target, resource="Money", amount=5)
            assert reply["error"]["presentation"] == "hades.error.gainBlocked"
            assert game.value("gainCalls") == "2"
        assert step("no-owner", "set_value", field="rerolls", value=3)["error"]["code"] == "stale_target"
        for name, command, params in (
            ("negative", "set_value", dict(field="rerolls", value=-1)),
            ("bool", "set_value", dict(field="money", value=True)),
            ("unknown", "set_value", dict(field="other", value=1)),
            ("fraction", "gain_resource", dict(resource="Gems", amount=1.5)),
            ("limit", "gain_resource", dict(resource="Money", amount=1_000_001)),
        ):
            assert step(name, command, target=target, **params)["error"]["code"] == "invalid_value"
        conflict = step("rerolls", "set_value", target=target, field="rerolls", value=2)
        assert conflict["error"]["code"] == "duplicate_conflict"
        return dict(desired=desired, steps=steps), expected
    finally:
        adapter.close()


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    cases, expected = {}, {}
    for name in ("plain", "locked"):
        cases[name], expected[name] = baseline(root / ("python-" + name), name == "locked")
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
        cases[name], expected[name] = baseline(root / ("python-" + name), name == "fixed", permanent=True)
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
                           params=dict(resource="MetaPoints", locked=locked))
            step = dict(request=request, rows=[receipt], fault=fault)
            if locked:
                step["pendingProfile"] = pending
            data["steps"].append(step)
            if fault != "ok":
                break
        cases["pending-" + fault] = data
    (root / "cases.json").write_text(json.dumps(cases))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "HeroValues"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, MODULE / "frontend/HadesScenePolicy.swift", MODULE / "worker/HadesPreferences.swift",
        MODULE / "worker/HadesColdConnect.swift", MODULE / "worker/HadesResidentScene.swift",
        MODULE / "worker/HadesLockRestoration.swift", MODULE / "worker/HadesHeroValues.swift",
        MODULE / "worker/HadesPermanentResource.swift",
        MODULE / "tests/fixtures/HeroValues.swift", "-o", binary,
    ], check=True, timeout=90)
    result = launch_worker_fixture([str(binary), str(root)], journey="hades.hero_values",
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
            if reply["ok"] or reply["error"]["code"] == "gain_unchanged":
                field = "result" if reply["ok"] else "state"
                actual = reply[field]
                wanted = {k: v for k, v in reference[field].items() if k not in (
                    "version", "runtimeRevision", "releaseMetadataWarnings", "recovery")}
                wanted["features"] = {k: v for k, v in wanted["features"].items() if k != "gameSpeed"}
                assert actual == wanted, (name, reply["id"], actual.keys() ^ wanted.keys())
                assert reply["targetScope"] == reference["targetScope"]
    for name in sorted(set(cases) - set(expected)):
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
                    assert not reply["ok"] and row["acks"] == int(confirmed)
                    assert row["stored"]["features"] == pending
                    assert reply["error"]["code"] == ("restart_required" if confirmed else "outcome_unknown")
                    assert row["recovery"]["outcome"] == ("confirmed" if confirmed else "unknown")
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
                    assert "state" not in row["reply"] and row["reply"]["error"]["presentation"] == "hades.error.resourcesNotReady"
            else:
                assert len(row["trace"]) == 1 and "state" not in row["reply"]
                assert row["reply"]["error"]["code"] == ("restart_required" if fault == "ack" else "outcome_unknown")
                assert row["recovery"]["outcome"] == ("confirmed" if fault == "ack" else "unknown")
                assert row["acks"] == int(fault == "ack"), name
            continue
        _, row = outputs[name]
        if name in ("storage", "rollbackLost"):
            assert row["stored"] == {"schemaVersion": 99}
            assert [c["method"] for c in row["trace"]] == ["set_value", "configure_locks"]
            assert row["trace"][1]["params"]["rerolls"] == 2
            if name == "storage":
                assert row["reply"]["error"]["code"] == "preferences_unsupported_schema"
                assert row["reply"]["state"]["rerolls"] == 2 and row["recovery"] is None
            else:
                assert row["reply"]["error"]["code"] == "outcome_unknown" and "state" not in row["reply"]
                assert row["recovery"]["method"] == "configure_locks" and row["recovery"]["outcome"] == "unknown"
            continue
        if name == "lockedReadback":
            assert row["stored"]["features"] == dict(cases[name]["desired"], rerollsLock=4)
            assert row["reply"]["result"]["rerolls"] == 4 and row["trace"][0]["params"]["value"] == 0
            continue
        assert row["stored"]["features"] == cases[name]["desired"], name
        if name == "actual":
            assert row["reply"]["result"]["rerolls"] == 4 and row["trace"][0]["params"]["value"] == 0
        elif name in ("old", "refused"):
            assert row["reply"]["error"]["code"] == "runtime_not_ready" and row["recovery"] is None
            assert len(row["trace"]) == int(name == "refused")
        else:
            assert len(row["trace"]) == 1 and "state" not in row["reply"], name
            confirmed = name in ("ack", "lockedAck")
            assert row["reply"]["error"]["code"] == ("restart_required" if confirmed else "outcome_unknown"), name
            assert row["recovery"]["outcome"] == ("confirmed" if confirmed else "unknown")
            assert row["acks"] == int(confirmed), name
    print("hades_hero_values_ok", sum(map(len, outputs.values())))
