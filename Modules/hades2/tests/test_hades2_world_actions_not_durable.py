"""Retain fake-dispatch checks for one-shot Hades II world actions."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2.command_contract import Hades2CommandContract, command_metadata


def check_live_world_routing():
    class RuntimeProbe:
        def alive(self):
            return True

    class AdapterProbe:
        def __init__(self):
            self.runtime = RuntimeProbe()
            self.calls = []

        def execute(self, command, params):
            self.calls.append((command, dict(params)))
            return {"worldActions": {"exits": []}}

    probe = AdapterProbe()
    contract = Hades2CommandContract(probe)

    contract.dispatch(
        "apply_world_exit",
        {"doorToken": "exit:1:2:3:4:5", "room": "combat", "reward": "WeaponUpgrade"},
        "world-exit-apply",
    )
    contract.dispatch(
        "cancel_world_exit",
        {"doorToken": "exit:1:2:3:4:5", "leaseToken": "lease-1"},
        "world-exit-cancel",
    )
    contract.dispatch(
        "apply_world_occurrence",
        {"target": "npc:Nemesis"},
        "world-occurrence-request",
    )
    contract.dispatch(
        "cancel_world_occurrence",
        {"leaseToken": "world-occurrence-request"},
        "world-occurrence-cancel",
    )
    assert probe.calls == [
        ("apply_world_exit", {
            "doorToken": "exit:1:2:3:4:5", "room": "combat",
            "reward": "WeaponUpgrade", "requestId": "world-exit-apply",
        }),
        ("cancel_world_exit", {
            "doorToken": "exit:1:2:3:4:5", "leaseToken": "lease-1",
            "requestId": "world-exit-cancel",
        }),
        ("apply_world_occurrence", {
            "target": "npc:Nemesis", "requestId": "world-occurrence-request",
        }),
        ("cancel_world_occurrence", {
            "leaseToken": "world-occurrence-request",
            "requestId": "world-occurrence-cancel",
        }),
    ]

    for retired in (
        "set_next_room_reward_desired", "set_next_room_reward_once",
        "set_next_occurrence_desired", "set_next_occurrence_once",
    ):
        try:
            contract.dispatch(retired, {}, "retired-request")
        except Exception:
            pass
        else:
            raise AssertionError(retired + " remained a public Host command")

    runtime = (ROOT / "Modules/hades2/runtime/hades.lua").read_text(encoding="utf-8")
    replay = runtime[runtime.index("runtimeConfig.preferenceReplayCommands = {"):runtime.index(
        "function M.dispatchBatch", runtime.index("runtimeConfig.preferenceReplayCommands = {")
    )]
    assert "set_next_room_reward" not in runtime
    assert 'command == "set_next_occurrence"' not in runtime
    assert "set_next_occurrence" not in replay
    assert "M.nextRoomReward" not in runtime
    assert "nextRoomRewardToken" not in runtime
    assert 'command == "apply_world_exit"' in runtime
    assert 'command == "cancel_world_exit"' in runtime

    commands = {row["name"] for row in command_metadata()}
    assert "set_next_room_reward_desired" not in commands
    assert "set_next_room_reward_once" not in commands
    assert {"apply_world_exit", "cancel_world_exit"} <= commands


if __name__ == "__main__":
    check_live_world_routing()
    print("check_live_world_routing_ok")
