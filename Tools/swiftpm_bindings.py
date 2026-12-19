"""Generate SwiftPM bindings from the product's normal manifests and command contracts."""

from pathlib import Path
import sys

from build_inputs import runtime_source_files
from build_swift_worker import worker_binding
from command_metadata import parse_command_contract
from generate_game_binding import binding_source, catalog_source
from generate_module_commands import render_manifest_commands
from manifest_contract import GameModuleManifest, read_module_manifest
from module_support import ROOT, load_manifest


def generated(name: str, target: Path, games: list[str]) -> dict[str, bytes]:
    runtime = ROOT / "Sources/Core/Runtime"
    if name == "TrainerBackendCore":
        return {"TrainerJSON.swift": (runtime / "TrainerJSON.swift").read_bytes()}
    if name == "TrainerApp":
        return {"TrainerGameCatalog.generated.swift": catalog_source([load_manifest(game) for game in games]).encode()}
    if target.name != "worker":
        module = load_manifest(target.parent.name)
        return {"GameBinding.generated.swift": binding_source(module, swift_worker=True).encode()}

    path = target.parent / "module.json"
    raw = read_module_manifest(path)
    manifest = GameModuleManifest.from_declaration(path, raw, layout="source")
    spec = parse_command_contract(raw)
    commands = render_manifest_commands(path, raw, spec, worker=True)
    binding = worker_binding(manifest, spec.enum_name, commands)
    # The transport and Save layer use each executable's concrete configuration.
    # Share the portable storage API without exposing the selected game to Core.
    binding += """
import TrainerBackendCore
typealias BackendFiles = TrainerBackendCore.BackendFiles
typealias BackendStorageError = TrainerBackendCore.BackendStorageError
typealias TrainerJSON = TrainerBackendCore.TrainerJSON
typealias BackendDiagnostic = TrainerBackendCore.BackendDiagnostic
"""
    backend = ROOT / "Sources/Backend"
    shared = [runtime / "BackendWire.swift", runtime / "TrainerTargetExecutable.swift"]
    shared.extend(source for source in runtime_source_files(ROOT, backend)
                  if source.suffix == ".swift" and source != backend / "State/BackendFiles.swift")
    return {"WorkerBinding.swift": binding.encode(), **{source.name: source.read_bytes() for source in shared}}


def main() -> None:
    _, destination, name, target, *games = sys.argv
    output = Path(destination)
    output.mkdir(parents=True, exist_ok=True)
    sources = generated(name, Path(target), games)
    # A prebuild command runs on every invocation. Leave unchanged inputs alone
    # so an incremental build can reuse its objects. Retire stale outputs, too.
    for previous in output.glob("*.swift"):
        if previous.name not in sources:
            previous.unlink()
    for filename, contents in sources.items():
        path = output / filename
        if not path.exists() or path.read_bytes() != contents:
            path.write_bytes(contents)


if __name__ == "__main__":
    main()
