"""Build the shipping Hades II offline Save stack without any live worker commands."""
from pathlib import Path

from swift_test_compiler import compile_swift_test


MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]


def compile_save_fixture(output, harness, *, jsonl=False):
    backend = ROOT / "Sources/Backend"
    runtime = ROOT / "Sources/Core/Runtime"
    worker = MODULE / "worker"
    harness_sources = [
        *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
        backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
        *(backend / "State" / f"{name}.swift" for name in (
            "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
        )),
        ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
        *sorted((backend / "Save").glob("*.swift")),
        *(worker / f"{name}.swift" for name in (
            "Hades2Installation", "Hades2InstalledText", "Hades2TextIndex", "Hades2TextRendering",
        )),
        *sorted(worker.glob("Hades2Save*.swift")),
        *([backend / "WorkerMain.swift", backend / "WorkerRouter.swift"] if jsonl else []),
        *harness,
    ]
    compile_swift_test(modules=[], flags=(), output=output, harness_sources=harness_sources)
