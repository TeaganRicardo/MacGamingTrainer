"""Stage the existing portable preference inputs without linking a product worker."""

from pathlib import Path
import sys


def main(root, output):
    sys.path.insert(0, str(root / "Tools"))
    from generate_module_commands import render_commands

    paths = [
        "Sources/Core/Runtime/BackendWire.swift",
        "Sources/Core/Runtime/TrainerJSON.swift",
        "Sources/Backend/WorkerAdapter.swift",
        *[f"Sources/Backend/State/{name}.swift" for name in (
            "BackendFiles", "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256",
        )],
        *[f"Modules/hades2/worker/{name}.swift" for name in (
            "Hades2Preferences", "Hades2DesiredReconciler", "Hades2CommandValidation",
        )],
    ]
    sources = {Path(path).name: (root / path).read_bytes() for path in paths}
    sources["SelectedCommand.swift"] = (render_commands("hades2", worker=True)
        + "\ntypealias SelectedWorkerCommand = Hades2Command\n").encode("utf-8")
    output.mkdir(parents=True, exist_ok=True)
    for previous in output.glob("*.swift"):
        if previous.name not in sources:
            previous.unlink()
    # A prebuild command may run with every invocation. Only touch changed outputs.
    for name, data in sources.items():
        path = output / name
        if not path.exists() or path.read_bytes() != data:
            path.write_bytes(data)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
