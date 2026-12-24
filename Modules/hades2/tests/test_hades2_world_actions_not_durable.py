# mgt-test: both
"""Verify one-shot world actions through the shipping Swift mutation builder and Lua replay policy."""


from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from generate_module_commands import render_commands
from offline_xctest import run_offline_xctest


HARNESS = (Path(__file__).parent / "fixtures/Hades2WorldRouteTests.swift").read_text(encoding="utf-8")


def check_live_world_routing():
    with tempfile.TemporaryDirectory(prefix="h2-world-routing-") as directory:
        work = Path(directory)
        binding = work / "SelectedCommand.swift"
        binding.write_text(render_commands("hades2", worker=True) + "\ntypealias SelectedWorkerCommand = Hades2Command\n")
        main = work / "WorldRouteTests.swift"
        main.write_text(HARNESS)
        core = ROOT / "Sources/Core/Runtime"
        backend = ROOT / "Sources/Backend"
        run_offline_xctest("hades2_world_actions_not_durable", methods=["testOneShotWorldRouteFlags"], test_sources=[
            core / "BackendWire.swift", core / "TrainerJSON.swift", backend / "WorkerAdapter.swift",
            backend / "State/BackendFiles.swift", ROOT / "Modules/hades2/worker/Hades2CommandValidation.swift",
            binding, main,
        ])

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
