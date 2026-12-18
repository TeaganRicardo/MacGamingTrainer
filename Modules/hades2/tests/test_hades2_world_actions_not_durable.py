"""Check one-shot Hades II protocol separately from the historical fake dispatch."""

from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from generate_module_commands import render_commands
from swift_test_compiler import compile_swift_test


def check_static_routes():
    worker = (MODULE / "worker/Hades2Worker.swift").read_text(encoding="utf-8")
    dispatch_group, = re.findall(
        r"(?m)^        case ([^:]+):\n +return try dispatchConnectedValueCommand"
        r"\(action, params: params, requestID: requestID\)$",
        worker,
    )
    calls = set(re.findall(r"\.(\w+)", dispatch_group))
    bindings = {
        "applyWorldExit": "validateWorldExitApply", "cancelWorldExit": "validateWorldExitCancel",
        "applyWorldOccurrence": "validateWorldOccurrenceApply",
        "cancelWorldOccurrence": "validateWorldOccurrenceCancel",
    }
    assert bindings.keys() <= calls
    routing = worker.split("private func dispatchConnectedValueCommand(", 1)[1].split("\n    private func ", 1)[0]
    for command, validator in bindings.items():
        assert re.search(
            rf"case \.{command}:\s+validated = try Hades2CommandValidation\.{validator}\(params\)"
            r"\s+requiresRequestID = true\b",
            routing,
        ), command
    assert re.search(r'var wireParams = validated\s+if requiresRequestID \{ wireParams\["requestId"\] = requestID \}', routing)
    assert re.search(r'params: wireParams,\s*requestID: requiresRequestID \? requestID : nil,', routing)

    runtime = (MODULE / "runtime/hades.lua").read_text(encoding="utf-8")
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


def check_protocol():
    check_static_routes()
    core = ROOT / "Sources/Core/Runtime"
    backend = ROOT / "Sources/Backend"
    with tempfile.TemporaryDirectory(prefix="h2-world-protocol-") as temporary:
        work = Path(temporary)
        binding = work / "Hades2Command.swift"
        binding.write_text(render_commands("hades2", worker=True), encoding="utf-8")
        binary = work / "world-protocol"
        compile_swift_test(modules=[], output=binary, harness_sources=[
            core / "BackendWire.swift", core / "TrainerJSON.swift", backend / "WorkerAdapter.swift",
            backend / "State/BackendFiles.swift", MODULE / "worker/Hades2CommandValidation.swift",
            binding, MODULE / "tests/fixtures/Hades2WorldCommandProtocol.swift",
        ])
        subprocess.run([str(binary)], cwd=work, check=True)


def check_legacy_dispatch_receipts():
    # The validator and source checks above do not execute dispatch. Keep the
    # four original receipts against an inert adapter, never an actual target.
    sys.path.insert(0, str(ROOT / "Backend"))
    from games.hades2.command_contract import Hades2CommandContract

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


if __name__ == "__main__":
    check_protocol()
    check_legacy_dispatch_receipts()
    print("check_live_world_routing_ok")
