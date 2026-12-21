"""Verify one-shot world actions through the shipping Swift mutation builder and Lua replay policy."""

from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from generate_module_commands import render_commands
from swiftpm_offline_fixture import build_offline_fixture


HARNESS = r"""
import Foundation

@main struct WorldActions {
    static func main() throws {
        let door = "exit:1:2:3:4:5"
        let actions: [(String, String, [String: String])] = [
            ("apply_world_exit", "world-exit-apply", ["doorToken": door, "room": "combat", "reward": "WeaponUpgrade"]),
            ("cancel_world_exit", "world-exit-cancel", ["doorToken": door, "leaseToken": "lease-1"]),
            ("apply_world_occurrence", "world-occurrence-request", ["target": "npc:Nemesis"]),
            ("cancel_world_occurrence", "world-occurrence-cancel", ["leaseToken": "world-occurrence-request"]),
        ]
        for (name, id, params) in actions {
            let action = SelectedWorkerCommand(rawValue: name)!
            precondition(!action.supportsOfflineIntent && action.requiresTrustedTarget(connected: false))
            var input = params
            input["requestId"] = "stale"
            let mutation = try Hades2CommandValidation.valueMutation(action, params: input, requestID: id)
            precondition(mutation.params as? [String: String] == params)
            precondition(mutation.requestID == id)
            input["requestId"] = id
            precondition(mutation.wireParams as? [String: String] == input)
        }
        for retired in [
            "set_next_room_reward_desired", "set_next_room_reward_once",
            "set_next_occurrence_desired", "set_next_occurrence_once",
        ] {
            precondition(SelectedWorkerCommand(rawValue: retired) == nil)
        }
    }
}
"""


def check_live_world_routing():
    with tempfile.TemporaryDirectory(prefix="h2-world-routing-") as directory:
        work = Path(directory)
        binding = work / "SelectedCommand.swift"
        binding.write_text(render_commands("hades2", worker=True) + "\ntypealias SelectedWorkerCommand = Hades2Command\n")
        main = work / "main.swift"
        main.write_text(HARNESS)
        binary = work / "world"
        core = ROOT / "Sources/Core/Runtime"
        backend = ROOT / "Sources/Backend"
        build_offline_fixture("hades2_world_actions_not_durable", modules=[], output=binary, harness_sources=[
            core / "BackendWire.swift", core / "TrainerJSON.swift", backend / "WorkerAdapter.swift",
            backend / "State/BackendFiles.swift", ROOT / "Modules/hades2/worker/Hades2CommandValidation.swift",
            binding, main,
        ])
        subprocess.run([str(binary)], check=True)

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


if __name__ == "__main__":
    check_live_world_routing()
    print("check_live_world_routing_ok")
