"""Compare room choices and generation actions with the shipping, synthetic Lua journey."""

from copy import deepcopy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

from hades_chamber_journey import CHAMBER_EFFECTS, chamber_journey, chamber_faults
from hades_exit_choices import exit_fixture, exit_journey
from hades_room_generation import COUNTERS, generate_journey, generation_faults
from hades_reward_journey import REWARD_EFFECTS, reward_journey, reward_faults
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
        self.effects = None
        instrumented = getattr(self, "mailbox_mode", None) == "mailbox"
        if instrumented:
            # PersistentGameLua replays *successful* history. Observe the failing
            # call inside its own pcall, before that temporary state disappears.
            source = """
                local run, hero, room = CurrentRun, CurrentRun.Hero, CurrentRun.CurrentRoom
                local hub = CurrentDeathAreaRoom
                local before = exitCounts()
                local ok, result = pcall(function()
            """ + source + """
                end)
                if not ok then
                    local same = CurrentRun == run and run.Hero == hero and run.CurrentRoom == room
                    local after = same and CurrentDeathAreaRoom == hub and exitCounts() or "owner-lost"
                    error(before .. ">" .. after .. ";" .. tostring(result), 0)
                end
                return result
            """
        try:
            raw = super().execute(source, mutating=mutating)
        except AdapterError as error:
            if instrumented:
                counts, _, diagnostic = error.diagnostic.partition(";")
                before, _, after = counts.partition(">")
                if not after:
                    raise
                self.effects = [before, after]
                if before != after:
                    self.failure = diagnostic
                    raise
            # The Lua fixture normally maps any assertion to unknown. Use the
            # real module classifier for explicit, non-mutating refusals.
            result = HadesCommandMailbox._classify_error(None, SimpleNamespace(status=0), error.diagnostic, mutating=mutating)
            assert isinstance(result, Refusal), error
            raise result.error from error
        self.raw = deepcopy(raw)
        return raw


def capture(root, *, journey="occurrence", post_effect=False):
    game = Capture()
    room = "CurrentRun.CurrentRoom = { Name = 'RoomOpening' }"
    if journey in ("exit", "generation", "reward", "chamber"):
        game.mailbox_mode = "mailbox"
        counters = "\nfunction exitCounts() return table.concat({assigned, previews, roomGenerationCalls}, ':') end"
        effects = {"generation": COUNTERS, "exit": counters, "reward": REWARD_EFFECTS, "chamber": CHAMBER_EFFECTS}
        game.native(exit_fixture() + effects[journey])
    else:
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

    def step(command, identifier, params=None, *, swift_send=True, error=None, race=False, detach=False):
        if detach:
            adapter.dispatch("disconnect", {}, "disconnect-" + identifier)
        request = dict(command=command, id=identifier, params=params or {})
        with patch.object(runtime, "command", wraps=runtime.command) as calls, patch("logging.exception"):
            reply = router.handle(request)
            count = calls.call_count
            assert reply == router.handle(request) and count == calls.call_count
        row = dict(request=request)
        if detach:
            row["detach"] = True
        if count:
            assert count == 1
            python_attempts.append(identifier)
        if swift_send:
            if race:
                if journey != "occurrence":
                    row["effects"] = game.effects
                if journey == "exit":
                    assert game.effects == (["0:0:0", "1:1:0"] if post_effect else ["2:4:0", "2:4:0"])
                reason = error
                if post_effect:
                    reason = {"exit": "hades.error.staleDoor", "chamber": "hades.error.chamberObjectExists"}.get(
                        journey, "hades.error.worldUnavailable")
                    assert reason in game.failure
                row["fault"] = {"hades.error.staleDoor": "reroll", "hades.error.staleRoom": "refused",
                                "hades.error.worldUnavailable": "unavailable"}.get(reason, reason.removeprefix("hades.error."))
            else:
                row["raw"] = game.raw
            values = calls.call_args.args[1] if command not in ("connect", "status") else {}
            sends.append(dict(method=command, values=values))
        assert reply["ok"] == (error is None), reply
        if error:
            assert reply["error"]["presentation"] == error, reply
        steps.append(row)
        expected.append((reply, len(sends), not race))
        return reply.get("result")

    try:
        if journey in ("generation", "reward", "chamber"):
            run = {"generation": generate_journey, "reward": reward_journey, "chamber": chamber_journey}[journey]
            run(game, step, post_effect=post_effect)
            return steps, expected, sends
        if journey == "exit":
            exit_journey(game, adapter, step, post_effect=post_effect)
            if post_effect:
                assert python_attempts == ["reward"]
                return steps, expected, sends
            assert python_attempts == ["reward", "route", "crossed", "undo-route", "undo-reward", "rerolled", "old-door",
                                       "moved", "old-cancel"]
            return steps, expected, sends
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
    doors, door_results, door_sends = capture(root / "exit-oracle", journey="exit")
    generated, results, generation_sends = capture(root / "generation-oracle", journey="generation")
    cases = {"normal": steps, "exits": doors, "generate": generated}
    baselines = {"normal": (sends, expected), "exits": (door_sends, door_results), "generate": (generation_sends, results)}
    rewards, reward_results, reward_sends = capture(root / "reward-oracle", journey="reward")
    cases["rewards"] = rewards
    baselines["rewards"] = (reward_sends, reward_results)
    chambers, chamber_results, chamber_sends = capture(root / "chamber-oracle", journey="chamber")
    cases["chambers"] = chambers
    baselines["chambers"] = (chamber_sends, chamber_results)
    faults = {}
    for name, paths in (("generate", generation_faults(generated)), ("rewards", reward_faults(rewards)),
                        ("chambers", chamber_faults(chambers))):
        for key, path in paths:
            faults[key] = baselines[name]
            cases[key] = path
    failed, _, attempts = capture(root / "failed-exit", journey="exit", post_effect=True)
    assert len(attempts) == 2
    cases["effectBeforeError"] = failed
    failed_generations = {}
    for fault in ("gate", "fish", "owner", "reward", "chamber"):
        key = "failed-" + fault
        journey = fault if fault in ("reward", "chamber") else "generation"
        failed_steps, _, failed_sends = capture(root / (key + "-oracle"), journey=journey, post_effect=fault)
        assert len(failed_sends) == 2
        cases[key] = failed_steps
        failed_generations[key] = failed_sends
    undo = next(i for i, step in enumerate(doors) if step["request"]["id"] == "undo-route")
    route = next(i for i, step in enumerate(doors) if step["request"]["id"] == "route")
    for fault in ("droppedOnApply", "materializedReservation"):
        path = deepcopy(doors[:route + 1])
        changed = path[-1]["raw"]["result"]["world"]["doors"]
        if fault == "droppedOnApply":
            del changed[0]["activeLease"]
        else:
            changed[1]["reward"] = "Shop"
        cases[fault] = path
    for fault in ("retainedExit", "missingExit", "movedExit", "replacedExit", "droppedSibling", "changedSibling",
                  "materializedOnCancel"):
        path = deepcopy(doors[:undo + 1])
        changed = path[-1]["raw"]["result"]["world"]["doors"]
        prior = path[route]["raw"]["result"]["world"]["doors"]
        if fault == "missingExit":
            changed.pop(1)
        elif fault == "materializedOnCancel":
            changed[1]["reward"] = "Shop"
        elif fault == "droppedSibling":
            del changed[0]["activeLease"]
        elif fault == "changedSibling":
            changed[0]["activeLease"]["reward"] = "ZeusUpgrade"
        else:
            if fault == "replacedExit":
                changed[0]["doorToken"] = changed[0]["id"] = "native-reroll"
            changed[1 if fault == "retainedExit" else 0]["activeLease"] = prior[1]["activeLease"]
        cases[fault] = path
    for fault in ("staleReroll", "wrongDoor", "duplicateExit", "inventedSibling", "wrongReward", "wrongRoute",
                  "wrongReadback", "lostDoorAck"):
        path = deepcopy(doors[:2])
        observed = path[-1]["raw"]["result"]["world"]["doors"]
        if fault in ("staleReroll", "lostDoorAck"):
            path[-1]["fault"] = "ack" if fault == "lostDoorAck" else fault
        elif fault == "wrongDoor":
            observed[1]["activeLease"] = observed[0].pop("activeLease")
        elif fault == "duplicateExit":
            observed[1]["activeLease"] = observed[0]["activeLease"]
        elif fault == "inventedSibling":
            observed[1]["activeLease"] = dict(room="shop", leaseToken="exit:not-selected")
        elif fault == "wrongReward":
            observed[0]["activeLease"]["reward"] = "ZeusUpgrade"
        elif fault == "wrongReadback":
            observed[0]["reward"] = "RoomRewardMoneyDrop"
        else:
            observed[0]["activeLease"]["room"] = "shop"
        cases[fault] = path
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
        MODULE / "worker/HadesResidentScene.swift", MODULE / "worker/HadesRoomChoice.swift",
        MODULE / "worker/HadesExitChoice.swift", MODULE / "worker/HadesCatalog.swift",
        MODULE / "tests/fixtures/Occurrence.swift", "-o", binary,
    ], check=True, timeout=90)
    subprocess.run([sys.executable, "-I", "-S", Path(__file__).with_name("hades_reward_contract.py"), binary], check=True)
    result = launch_worker_fixture([str(binary), str(root), str(MODULE / "backend")], journey="hades.occurrence",
                                   budgets={"hades.occurrence": 15}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    for name, path in cases.items():
        selected = [row for row in rows if row["case"] == name]
        trace = selected.pop()["trace"]
        assert len(selected) == len(path)
        if name in baselines:
            normal_trace, baseline = baselines[name]
            assert trace == normal_trace, (name, [x["method"] for x in trace], [x["method"] for x in normal_trace])
            assert not (root / name / "runtime-request.json").exists()
            for row, (wanted, count, ready) in zip(selected, baseline, strict=True):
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
        if name in faults:
            lost_poll = path[-1]["request"]["command"] == "status"
            index = len(path) - (2 if lost_poll else 1)
            expected_sends, expected_rows = faults[name]
            expected_trace = expected_sends[:expected_rows[index][1]]
            if lost_poll:
                expected_trace.append(dict(method="status", values={}))
            assert trace == expected_trace
        elif name in failed_generations:
            assert trace == failed_generations[name]
        elif name == "effectBeforeError":
            assert trace == attempts
        elif path[-1]["request"]["id"] == "route":
            assert trace == door_sends[:3]
        elif path[-1]["request"]["command"] == "cancel_world_exit":
            assert trace == door_sends[:4]
        elif path[1]["request"]["command"] == "apply_world_exit":
            assert trace == door_sends[:2]
        elif name == "retainedLease":
            assert trace == sends[:4]
        else:
            assert trace[:2] == sends[:2] and len(trace) == len(path)
        if name in faults:
            assert [row["ready"] for row in selected[:-1]] == [ready for _, _, ready in faults[name][1][:len(path) - 1]]
        else:
            assert all(row["ready"] for row in selected[:-1])
        assert not selected[-1]["ready"], name
        marker = HadesRecoveryJournal(root / name / "runtime-request.json").describe()
        assert marker["method"] == path[-1]["request"]["command"]
        lost_ack = path[-1].get("fault") == "ack"
        if lost_ack:
            assert marker["receipt"]["requestId"] == path[-1]["request"]["id"]
        assert marker["outcome"] == ("confirmed" if lost_ack else "unknown")
        assert selected[-1]["reply"]["error"]["code"] == ("restart_required" if lost_ack else "outcome_unknown")
    print("hades_occurrence_ok", len(steps), "exit_steps", len(doors), "generated", len(generated), "rewards", len(rewards),
          "chambers", len(chambers), "cases", len(cases))
