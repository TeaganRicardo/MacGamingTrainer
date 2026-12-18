"""Replay durable Hades settings, locks and hero values with one portable Swift build."""

import subprocess
import sys
import tempfile
import traceback
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(FIXTURES), str(ROOT / "tests"), str(ROOT / "Tools")]

from build_swift_worker import worker_inputs
from hades_connected_locks_case import run as run_locks
from hades_connected_preferences_case import run as run_preferences
from hades_hero_values_case import run as run_hero_values
from hades_preference_versions_case import run as run_preference_versions
from portable_worker_fixture import LINUX_FLAGS


with tempfile.TemporaryDirectory(prefix="hades-connected-state-") as temporary:
    root = Path(temporary)
    runtime, backend, worker = ROOT / "Sources/Core/Runtime", ROOT / "Sources/Backend", MODULE / "worker"
    binding = root / "WorkerBinding.swift"
    binding.write_text(worker_inputs("hades")[1])
    binary = root / "ConnectedState"
    subprocess.run([
        "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library", *LINUX_FLAGS,
        runtime / "TrainerTargetExecutable.swift", runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        backend / "WorkerAdapter.swift", backend / "WorkerRouter.swift", *sorted((backend / "State").glob("*.swift")),
        binding, MODULE / "frontend/HadesScenePolicy.swift",
        *(worker / f"{name}.swift" for name in (
            "HadesPreferences", "HadesColdConnect", "HadesResidentScene", "HadesLockRestoration",
            "HadesConnectedPreferences", "HadesHeroValues", "HadesPermanentResource",
        )),
        *(FIXTURES / f"{name}.swift" for name in (
            "ConnectedState", "ConnectedPreferences", "ConnectedLocks", "HeroValues", "PreferenceVersions",
        )),
        "-o", binary,
    ], check=True, timeout=90)
    failures = []
    for name, run in (("preferences", run_preferences), ("locks", run_locks), ("hero-values", run_hero_values),
                      ("preference-versions", run_preference_versions)):
        try:
            run(binary)
        except Exception:
            traceback.print_exc()
            failures.append(name)
    if failures:
        raise SystemExit("Failed Hades connected-state cases: " + ", ".join(failures))
