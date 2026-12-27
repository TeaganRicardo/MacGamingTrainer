"""Compile Hades Occurrence.swift against the current worker sources and run its reward contract."""

from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path[:0] = [str(Path(__file__).parent), str(ROOT / "Tools"), str(ROOT / "tests")]

from build_swift_worker import worker_inputs  # noqa: E402
from portable_worker_fixture import LINUX_FLAGS  # noqa: E402

with tempfile.TemporaryDirectory(prefix="mgt-hades-occurrence-") as tmp:
    root = Path(tmp)
    runtime, backend = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend"
    binary = root / "Occurrence"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, MODULE / "worker/HadesPreferences.swift", MODULE / "worker/HadesColdConnect.swift", MODULE / "worker/HadesRecoveryJournal.swift",
        MODULE / "worker/HadesResidentScene.swift", MODULE / "worker/HadesRoomChoice.swift",
        MODULE / "worker/HadesExitChoice.swift", MODULE / "worker/HadesCatalog.swift",
        MODULE / "tests/fixtures/Occurrence.swift", "-o", binary,
    ], check=True, timeout=90)
    subprocess.run([sys.executable, "-I", "-S", Path(__file__).with_name("hades_reward_contract.py"), binary], check=True)
    print("hades_occurrence_swift_reward_contract_ok")
