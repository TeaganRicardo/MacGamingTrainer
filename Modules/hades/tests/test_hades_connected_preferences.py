"""Connected profile, reconnect and disable on one generated resident per scene."""

import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

from hades_lua_fixture import PersistentGameLua, adapter_for
from core.adapter import AdapterError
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
    profile = dict(default_preferences(), infiniteMoney=True, rerollsLock=2, resourceLocks={"Gems": 3},
                   boonRarityTarget="Epic", boonForceDuo=True, fishingChance=0, chaosGateChance=12.5)
    shortcuts = {"fullGodGauge": dict(keyCode=9, modifiers=256, keyLabel="V")}
    adapter.profiles.save("Case", profile, shortcuts)
    inputs, expected = [], []
    try:
        for index, command in enumerate(("connect", "load_profile", "connect", "disable_all", "connect")):
            if command == "connect" and index:
                adapter.dispatch("disconnect", {}, "detach")
            game.rows = []
            with patch.object(runtime, "command", wraps=runtime.command) as calls, \
                    patch.object(runtime, "connect", wraps=runtime.connect) as connects:
                reply = adapter.dispatch(command, {"name": "Case"}, str(index))
            trace = [(call.args[0], call.args[1]) for call in calls.call_args_list]
            if command == "connect":
                trace.insert(0, ("configure", {"features": connects.call_args.kwargs["features"]}))
            assert reply["scene"] == scene and [r["__mgtReceipt"]["method"] for r in game.rows] == [m for m, _ in trace]
            inputs.append(dict(command=command, rows=game.rows))
            expected.append((reply, trace, store.load()))
        assert [m for m, _ in expected[1][1]] == [
            "configure", "configure_locks", "set_boon_rarity", "set_fishing_chance", "set_chaos_gate_chance"]
        assert [m for m, _ in expected[2][1]] == [
            "configure", "set_boon_rarity", "set_fishing_chance", "set_chaos_gate_chance"]
        assert [m for m, _ in expected[3][1]] == ["disable_all"]
        assert [m for m, _ in expected[4][1]] == ["configure"]
        return dict(profile=profile, shortcuts=shortcuts, steps=inputs), expected
    finally:
        adapter.close()


def failed_load(home, case, profile, shortcuts):
    """Interrupt the shipping adapter at the matching point in its command sequence."""
    adapter, runtime, game, store = adapter_for(home)
    game.native("RoomSetData = {}; CurrentDeathAreaRoom = { Name = 'DeathArea' }")
    adapter.profiles.save("Case", profile, shortcuts)
    actual = runtime.command

    def interrupt(method, params):
        if method != "set_fishing_chance":
            return actual(method, params)
        if case == "refused":
            raise AdapterError("runtime_not_ready", "hades.error.invalidValue")
        actual(method, params)
        if case == "lostAck":
            raise AdapterError("restart_required", "hades.error.commandResultConnectionLost")
        raise AdapterError("outcome_unknown", "hades.error.outcomeUnknown")

    try:
        adapter.dispatch("connect", {}, "connect")
        with patch.object(runtime, "command", side_effect=interrupt) as calls:
            try:
                adapter.dispatch("load_profile", {"name": "Case"}, "load")
            except AdapterError as failure:
                return (failure.code, failure.durable_state["shortcuts"], store.load(),
                        [(c.args[0], c.args[1]) for c in calls.call_args_list])
            raise AssertionError("interrupted profile load unexpectedly succeeded")
    finally:
        adapter.close()


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    cases, expected = {}, {}
    for scene in ("house", "run"):
        cases[scene], expected[scene] = baseline(root / ("python-" + scene), scene)
    faults = {"refused": "runtime_not_ready", "lost": "outcome_unknown", "lostAck": "restart_required",
              "malformed": "outcome_unknown", "changedHero": "outcome_unknown"}
    for name in faults:
        cases[name] = copy.deepcopy(cases["house"])
    cases["malformed"]["steps"][1]["rows"][1]["result"]["features"].pop("moneyNoDecrease")
    cases["changedHero"]["steps"][1]["rows"][3]["result"]["heroId"] = "other"
    (root / "input.json").write_text(json.dumps(cases))

    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "ConnectedPreferences"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", *sorted((backend / "State").glob("*.swift")), binding,
        MODULE / "frontend/HadesScenePolicy.swift", MODULE / "worker/HadesPreferences.swift",
        MODULE / "worker/HadesColdConnect.swift", MODULE / "worker/HadesResidentScene.swift",
        MODULE / "worker/HadesLockRestoration.swift", MODULE / "worker/HadesConnectedPreferences.swift",
        MODULE / "tests/fixtures/ConnectedPreferences.swift", "-o", binary,
    ], check=True, timeout=90)
    result = launch_worker_fixture([str(binary), str(root)], journey="hades.connected_preferences",
                                   budgets={"hades.connected_preferences": 15}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    outputs = {row["name"]: row["steps"] for row in map(json.loads, result.stdout.splitlines())}
    assert outputs.keys() == cases.keys()
    for scene, wanted in expected.items():
        for row, (reply, trace, desired) in zip(outputs[scene], wanted, strict=True):
            assert not row["error"] and row["recovery"] is None and row["desired"] == desired
            assert row["trace"] == [dict(method=m, params=p, desired=desired) for m, p in trace]
            assert row["shortcuts"] == reply.get("shortcuts")
            saved = {k: v for k, v in reply.items() if k not in (
                "version", "runtimeRevision", "releaseMetadataWarnings", "recovery", "shortcuts")}
            saved["features"] = {k: v for k, v in saved["features"].items() if k != "gameSpeed"}
            assert row["state"] == saved, (scene, row["state"].keys() ^ saved.keys())
    for name, error in faults.items():
        first, row = outputs[name]
        assert first["error"] is None and row["error"] == error
        assert row["desired"] == cases[name]["profile"] and row["shortcuts"] == cases[name]["shortcuts"]
        assert len(row["trace"]) == (2 if name == "malformed" else 4)
        assert all(t["desired"] == row["desired"] for t in row["trace"])
        if name in ("refused", "lost", "lostAck"):
            reference = failed_load(root / ("python-" + name), name, cases[name]["profile"], cases[name]["shortcuts"])
            assert reference == (row["error"], row["shortcuts"], row["desired"],
                                 [(step["method"], step["params"]) for step in row["trace"]])
        if name == "refused":
            assert row["recovery"] is None and row["state"]["boonForceDuo"] is True
            assert row["state"]["fishingChance"] is None and row["state"]["chaosGateChance"] is None
        else:
            assert row["state"] is None and row["recovery"]["method"] == row["trace"][-1]["method"]
            assert row["recovery"]["outcome"] == ("confirmed" if name == "lostAck" else "unknown")
    print("hades_connected_preferences_ok", len(outputs))
