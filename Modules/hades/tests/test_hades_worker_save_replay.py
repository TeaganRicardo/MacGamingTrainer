"""Compile one hades offline Swift Save probe and run each corpus in isolation."""

from pathlib import Path
import shutil
import sys
import tempfile
import traceback

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]

from hades_save_deep_details import exercise as deep
from hades_save_workspace_native import exercise as workspace
from hades_worker_save_codec import exercise as codec
from hades_worker_save_progress import exercise as progress
from hades_worker_save_reward import exercise as reward
from swift_test_compiler import compile_swift_test


def main():
    from hades_save_readonly_scope import exercise as readonly_scope

    backend, runtime, worker = ROOT / "Sources/Backend", ROOT / "Sources/Core/Runtime", ROOT / "Modules/hades/worker"
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-replay-") as temporary:
        root = Path(temporary)
        harness, binary = root / "main.swift", root / "save-replay"
        shutil.copyfile(fixtures / "SaveReplayMain.swift", harness)
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
            backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
            )),
            ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
            *sorted((backend / "Save").glob("*.swift")),
            worker / "HadesLuaBrowser.swift", worker / "HadesCatalog.swift",
            *sorted(worker.glob("HadesSave*.swift")),
            fixtures / "SaveDocumentProbe.swift",
            fixtures / "SaveDeepProbe.swift",
            fixtures / "SaveProgressProbe.swift",
            fixtures / "SaveRewardProbe.swift",
            fixtures / "SaveReadonlyScopeProbe.swift",
            fixtures / "SaveWorkspaceProbe.swift",
            harness,
        ])
        failures = []
        for case in (progress, reward, codec, deep, workspace, readonly_scope):
            try:
                case(binary)
            except Exception:
                traceback.print_exc()
                failures.append(case.__module__)
        if failures:
            raise SystemExit("Offline Save replay failed: " + ", ".join(failures))


if __name__ == "__main__":
    main()
