"""Hero-owned numbers and gains: compare generated Lua receipts, ACKs and on-disk locks."""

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


def baseline(home, locked):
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
            if reply["id"] != "start":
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
