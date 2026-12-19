"""Exercise durable Hades II preference rules and files using only Swift."""

from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
TESTS = Path(__file__).resolve().parent
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from generate_module_commands import render_commands  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402


def main():
    with tempfile.TemporaryDirectory(prefix="h2-durable-rules-") as directory:
        work = Path(directory)
        binding = work / "SelectedCommand.swift"
        binding.write_text(render_commands("hades2", worker=True) + "\ntypealias SelectedWorkerCommand = Hades2Command\n")
        core = ROOT / "Sources/Core/Runtime"
        backend = ROOT / "Sources/Backend"
        worker = ROOT / "Modules/hades2/worker"
        binary = work / "preferences"
        flags = ["-parse-as-library"]
        if sys.platform == "linux":
            flags += ["-I", str(ROOT / "Native/LinuxWorker")]
        compile_swift_test(modules=[], flags=flags, output=binary, harness_sources=[
            core / "BackendWire.swift", core / "TrainerJSON.swift", backend / "WorkerAdapter.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256",
            )),
            *(worker / f"{name}.swift" for name in ("Hades2Preferences", "Hades2DesiredReconciler", "Hades2CommandValidation")),
            binding, TESTS / "fixtures/Hades2PreferenceRules.swift",
        ])
        subprocess.run([str(binary), str(work)], check=True)


if __name__ == "__main__":
    main()
