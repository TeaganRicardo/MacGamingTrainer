"""Manual Swift-only recovery and bootstrap-pipe contracts on disposable children."""

from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
from portable_worker_fixture import LINUX_FLAGS, launch_worker_fixture  # noqa: E402


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-bootstrap-pipes-") as temporary:
        root = Path(temporary).resolve()
        binary = root / "BootstrapPipes"
        runtime = ROOT / "Sources/Core/Runtime"
        fixtures = ROOT / "tests/fixtures/swift"
        subprocess.run([
            "swiftc", "-swift-version", "6", "-parse-as-library", "-package-name", "MacGamingTrainer", *LINUX_FLAGS,
            runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
            *sorted((ROOT / "Sources/Backend/State").glob("*.swift")),
            fixtures / "RuntimeLifecycle.swift", fixtures / "BootstrapPipeProbe.swift", Path(__file__).with_name("BootstrapPipeMain.swift"),
            "-o", binary,
        ], check=True, timeout=90)
        launch_worker_fixture([str(binary), str(root)], journey="native.bootstrap_pipe_contract",
                              budgets={"native.bootstrap_pipe_contract": 30.0}, check=True)
