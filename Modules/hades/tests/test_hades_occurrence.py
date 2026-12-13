"""Compare room-owned occurrence choices with the shipping, synthetic Lua journey."""

from copy import deepcopy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

from hades_lua_fixture import HadesAdapter, HadesLLDBWorker, PersistentGameLua, WorkerRuntime
from core.adapter import AdapterError, GameAdapterContext
from core.protocol import JsonlRequestRouter
from games.hades import config
from games.hades.mailbox import HadesCommandMailbox, Refusal
from games.hades.recovery import HadesRecoveryJournal
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs  # noqa: E402

MGT_PLATFORM = "both"
MODULE = ROOT / "Modules/hades"
APPLY, CANCEL = "apply_world_occurrence", "cancel_world_occurrence"


class Capture(PersistentGameLua):
    def execute(self, source, *, mutating=False):
        try:
            raw = super().execute(source, mutating=mutating)
        except AdapterError as error:
            # The Lua fixture normally maps any assertion to unknown. Use the
            # real module classifier for explicit, non-mutating refusals.
            result = HadesCommandMailbox._classify_error(None, SimpleNamespace(status=0), error.diagnostic, mutating=mutating)
            assert isinstance(result, Refusal), error
            raise result.error from error
        self.raw = deepcopy(raw)
        return raw


def capture(root):
    game = Capture()
    room = "CurrentRun.CurrentRoom = { Name = 'RoomOpening' }"
    game.native("RoomSetData = {}; " + room)
    runtime = WorkerRuntime(HadesLLDBWorker(game))
    context = GameAdapterContext.from_manifest(config.MODULE_MANIFEST, home=root)
    adapter = HadesAdapter(context, runtime=runtime, locate_process=lambda: (game.pid, str(root / "fixture")))
    router = JsonlRequestRouter(adapter, target_running_probe=lambda: False)
    steps = []
    expected = []
    sends = []
    python_attempts = []

    # The current Swift observation can prefilter choices that Python sends
    # to the resident for a definite refusal. Count those paths separately.

    def step(command, identifier, params=None, *, swift_send=True, error=None, race=False):
        request = dict(command=command, id=identifier, params=params or {})
        with patch.object(runtime, "command", wraps=runtime.command) as calls, patch("logging.exception"):
            reply = router.handle(request)
            count = calls.call_count
            assert reply == router.handle(request) and count == calls.call_count
        row = dict(request=request)
        if count:
            assert count == 1
            python_attempts.append(identifier)
        if swift_send:
            if race:
                row["fault"] = "refused"
            else:
                row["raw"] = game.raw
            values = calls.call_args.args[1] if command in (APPLY, CANCEL) else {}
            sends.append(dict(method=command, values=values))
        assert reply["ok"] == (error is None), reply
        if error:
            assert reply["error"]["presentation"] == error, reply
        steps.append(row)
        expected.append((reply, len(sends), not race))
        return reply.get("result")

    try:
        state = step("connect", "open")
        selected = dict(roomId=state["world"]["roomId"], target=state["target"], targetID="npc:Sisyphus", requestId="spoof")
        state = step(APPLY, "reserve", selected)
        lease = state["world"]["occurrence"]
        assert lease == dict(leaseToken="occurrence:reserve", target="npc:Sisyphus")
        step(APPLY, "reserve", selected, swift_send=False)
        step(APPLY, "reserve", dict(selected, targetID="shop:Charon"), swift_send=False, error="host.backend.error.invalidRequest")
        step(APPLY, "occupied", selected, swift_send=False, error="hades.error.worldUnavailable")
        cancel = dict(roomId=selected["roomId"], target=state["target"], leaseToken=lease["leaseToken"])
        step(CANCEL, "wrong-lease", dict(cancel, leaseToken="obsolete"), swift_send=False, error="hades.error.staleTarget")
        # The run retains its pending choice; the room that requested it was
        # replaced by a distinct room with the same name and the same Hero.
        game.native(room)
        moved = step("status", "refresh")
        assert moved["target"] == state["target"] and moved["roomName"] == state["roomName"]
        new_room = moved["world"]["roomId"]
        assert new_room != selected["roomId"] and moved["world"]["occurrence"] == lease
        step(CANCEL, "old-room", cancel, swift_send=False, error="hades.error.staleRoom")
        result = step(CANCEL, "clear", dict(cancel, roomId=new_room))
        assert "occurrence" not in result["world"]
        step(APPLY, "old-apply", selected, swift_send=False, error="hades.error.staleRoom")
        step(APPLY, "invalid", dict(selected, roomId=new_room, targetID="npc:Unknown"), swift_send=False,
             error="hades.error.invalidValue")
        step(APPLY, "wrong-hero", dict(selected, roomId=new_room, target={"heroId": "previous"}), swift_send=False,
             error="hades.error.staleTarget")
        # No poll between selection and execution. Only the resident knows
        # the room changed. Its matched refusal has no effect and no lock.
        game.native(room)
        stale = dict(selected, roomId=new_room)
        step(APPLY, "race", stale, error="hades.error.staleRoom", race=True)
        adapter.dispatch("disconnect", {}, "disconnect")
        current = step("connect", "reconnect")
        assert current["world"]["roomId"] != new_room and "occurrence" not in current["world"]
        step(APPLY, "race", stale, swift_send=False, error="hades.error.staleRoom")
        step(APPLY, "next", dict(selected, roomId=current["world"]["roomId"], targetID="shop:Charon"))
        for hub, name in (("house", "DeathArea"), ("courtyard", "RoomPreRun")):
            game.native("CurrentDeathAreaRoom = { Name = '" + name + "' }")
            observed = step("status", hub)
            assert observed["scene"] == hub and "world" not in observed
            step(APPLY, hub + "-attempt", dict(selected, target=observed["target"]), swift_send=False,
                 error="hades.error.staleRoom")
        assert python_attempts == ["reserve", "occupied", "wrong-lease", "old-room", "clear", "old-apply",
                                   "wrong-hero", "race", "next", "house-attempt", "courtyard-attempt"]
        assert [row["values"]["requestId"] for row in sends if row["values"]] == ["reserve", "clear", "race", "next"]
        return steps, expected, sends
    finally:
        adapter.close()


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp):
    root = Path(tmp)
    steps, expected, sends = capture(root)
    cases = {"normal": steps}
    for kind in ("lost", "ack", "wrongRoom", "wrongLease", "wrongTarget", "lostPoll", "retainedLease", "staleRefusal"):
        path = deepcopy(steps[:2])
        if kind == "retainedLease":
            path = deepcopy(steps[:1 + next(i for i, s in enumerate(steps) if s["request"]["id"] == "clear")])
            assert path[-1]["request"]["command"] == CANCEL
            path[-1]["raw"]["result"]["world"]["occurrence"] = path[1]["raw"]["result"]["world"]["occurrence"]
        elif kind == "lostPoll":
            path.append(dict(request=dict(command="status", id="lost-poll"), fault="lost"))
        elif kind in ("lost", "ack", "staleRefusal"):
            path[-1]["fault"] = kind
        else:
            world = path[-1]["raw"]["result"]["world"]
            if kind == "wrongRoom":
                world["roomId"] = "unrelated"
            elif kind == "wrongTarget":
                world["occurrence"]["target"] = "shop:Charon"
            else:
                world["occurrence"]["leaseToken"] = "occurrence:other"
        cases[kind] = path
    (root / "cases.json").write_text(json.dumps(cases))
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "Occurrence"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, MODULE / "worker/HadesPreferences.swift", MODULE / "worker/HadesColdConnect.swift",
        MODULE / "worker/HadesResidentScene.swift", MODULE / "worker/HadesOccurrence.swift",
        MODULE / "tests/fixtures/Occurrence.swift", "-o", binary,
    ], check=True, timeout=90)
    result = launch_worker_fixture([str(binary), str(root)], journey="hades.occurrence",
                                   budgets={"hades.occurrence": 15}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    for name, path in cases.items():
        selected = [row for row in rows if row["case"] == name]
        trace = selected.pop()["trace"]
        assert len(selected) == len(path)
        if name == "normal":
            assert trace == sends and not (root / name / "runtime-request.json").exists()
            for row, (wanted, count, ready) in zip(selected, expected, strict=True):
                reply = row["reply"]
                assert row["sends"] == count and row["ready"] == ready and reply["ok"] == wanted["ok"]
                if reply["ok"]:
                    assert reply["targetScope"] == wanted["targetScope"]
                    for key in ("world", "scene", "heroId", "target", "roomName"):
                        assert (key in reply["result"]) == (key in wanted["result"])
                        assert reply["result"].get(key) == wanted["result"].get(key), key
                else:
                    for key in ("code", "presentation"):
                        assert reply["error"][key] == wanted["error"][key], (reply, wanted)
            continue
        if name == "retainedLease":
            assert trace == sends[:4]
        else:
            assert trace[:2] == sends[:2] and len(trace) == len(path)
        assert all(row["ready"] for row in selected[:-1])
        assert not selected[-1]["ready"]
        marker = HadesRecoveryJournal(root / name / "runtime-request.json").describe()
        assert marker["method"] == path[-1]["request"]["command"]
        if name == "ack":
            assert marker["receipt"]["requestId"] == "reserve"
        assert marker["outcome"] == ("confirmed" if name == "ack" else "unknown")
        assert selected[-1]["reply"]["error"]["code"] == ("restart_required" if name == "ack" else "outcome_unknown")
    print("hades_occurrence_ok", len(steps), len(cases))
