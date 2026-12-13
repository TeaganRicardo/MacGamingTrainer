"""Reconcile only missing durable locks after a verified Hades configure."""

import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

from hades_lua_fixture import PersistentGameLua, adapter_for
from games.hades.recovery import HadesRecoveryJournal
from games.hades.schema import default_preferences
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs  # noqa: E402

MGT_PLATFORM = "both"
MODULE = ROOT / "Modules/hades"


class Recorded(PersistentGameLua):
    def execute(self, source, *, mutating=False):
        reply = super().execute(source, mutating=mutating)
        self.rows.append(copy.deepcopy(reply))
        return reply


def baseline(home, scene):
    game = Recorded()
    game.native("RoomSetData = {}; " + ("CurrentDeathAreaRoom = { Name = 'DeathArea' }" if scene == "house"
                                       else "CurrentRun.CurrentRoom = { Name = 'RoomOpening' }"))
    adapter, runtime, _, store = adapter_for(home, game)
    desired = dict(default_preferences(), healthLock=dict(current=28, max=50), moneyLock=75,
                   rerollsLock=0, resourceLocks={"Gems": 3} if scene == "house" else {})
    try:
        for step, values in (("restore", desired), ("retained", desired), ("clear", default_preferences())):
            store.save(values)
            game.rows = []
            with patch.object(runtime, "command", wraps=runtime.command) as commands:
                state = adapter.dispatch("connect", {}, step)
            assert state["scene"] == scene and store.load() == values
            assert [c.args[0] for c in commands.call_args_list] == ([] if step == "retained" else ["configure_locks"])
            cases[scene + step] = dict(desired=values, initial=game.rows[0], reply=game.rows[-1])
            expected[scene + step] = (state, [c.args[1] for c in commands.call_args_list])
            adapter.dispatch("disconnect", {}, "detach")
    finally:
        adapter.close()


cases, expected = {}, {}
with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    for scene in ("house", "run"):
        baseline(root / scene, scene)
    # Change the returned observation, not the saved document. A partial
    # handshake, stale owner or lost ACK must not retire the pending row.
    failures = {"lost": "outcome_unknown", "lostAck": "restart_required", "wrongHero": "outcome_unknown",
                "malformed": "outcome_unknown", "stale": "outcome_unknown", "loading": "not_connected",
                "replaced": "outcome_unknown", "equivalent": "outcome_unknown",
                "cancelled": "runtime_not_ready", "staleOwner": "runtime_not_ready",
                "refused": "runtime_not_ready", "wrongRefusal": "outcome_unknown", "untyped": "outcome_unknown",
                "badReadback": "outcome_unknown", "staleResources": "outcome_unknown",
                "missingResources": "not_connected", "conflict": "invalid_value"}
    for name in [*failures, "different"]:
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
    (root / "locks.json").write_text(json.dumps(cases))

    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "ConnectedLocks"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", *sorted((backend / "State").glob("*.swift")), binding,
        MODULE / "frontend/HadesScenePolicy.swift", MODULE / "worker/HadesPreferences.swift",
        MODULE / "worker/HadesColdConnect.swift", MODULE / "worker/HadesResidentScene.swift",
        MODULE / "worker/HadesLockRestoration.swift", MODULE / "tests/fixtures/ConnectedLocks.swift", "-o", binary,
    ], check=True, timeout=90)
    result = launch_worker_fixture([str(binary), str(root)], journey="hades.connected_locks",
                                   budgets={"hades.connected_locks": 15}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    outputs = {row["name"]: row for row in map(json.loads, result.stdout.splitlines())}
    assert outputs.keys() == cases.keys()
    for name, row in outputs.items():
        marker = HadesRecoveryJournal(root / name).describe()
        assert row["error"] == failures.get(name), row
        if name in expected:
            state, sent = expected[name]
            assert row["sent"] == sent and row["ack"] == bool(sent), row
            for key in ("health", "maxHealth", "healthLock", "money", "moneyLock", "rerolls", "rerollsLock",
                        "resourceLocks", "healthLocked", "moneyLocked", "rerollsLocked", "scene", "heroId"):
                assert row["state"][key] == state[key], (name, key)
        elif name == "different":
            assert row["state"]["moneyLock"] == 73 and row["ack"] and row["sent"][0]["money"] == 75
        elif name in ("cancelled", "refused"):
            assert not row["ack"] and len(row["sent"]) == 1 and row["state"]["moneyLock"] is None
        elif name == "staleOwner":
            assert not row["ack"] and row["state"] is None and len(row["sent"]) == 1
        elif row["error"] in ("not_connected", "invalid_value"):
            assert not row["sent"] and not row["ack"] and row["state"]["moneyLock"] is None
        else:
            assert not row["ack"] and row["state"] is None and len(row["sent"]) == 1
            assert marker["method"] == "configure_locks"
            assert marker["outcome"] == ("confirmed" if name == "lostAck" else "unknown")
            continue
        assert marker is None
    print("hades_connected_locks_ok", len(outputs))
