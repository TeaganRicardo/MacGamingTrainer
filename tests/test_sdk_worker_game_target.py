# mgt-test: both
"""One Steam launch, one target explanation and one install lookup for every Worker."""

from pathlib import Path
import subprocess
import tempfile

from portable_worker_fixture import WORKER_PROBE_COMPILER, launch_worker_fixture

ROOT = Path(__file__).resolve().parents[1]

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-worker-target-") as temporary:
        root = Path(temporary).resolve()
        runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
        binary = root / "WorkerGameTarget"
        subprocess.run([
            *WORKER_PROBE_COMPILER,
            runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
            backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", backend / "WorkerSteamLaunch.swift",
            backend / "Direct/Arm64BootstrapHeader.swift",
            *sorted((backend / "State").glob("*.swift")),
            ROOT / "tests/fixtures/swift/WorkerGameTarget.swift", ROOT / "tests/fixtures/swift/ProfileStoreContract.swift",
            ROOT / "tests/fixtures/swift/DebugSignatureContract.swift", "-o", binary,
        ], check=True, timeout=120)
        launch_worker_fixture([str(binary), str(root / "home")], journey="native.worker_game_target",
                              budgets={"native.worker_game_target": 45.0}, check=True)
