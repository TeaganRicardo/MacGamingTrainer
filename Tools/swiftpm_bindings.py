"""Independent binding oracle for the native SwiftPM generator tests."""

from pathlib import Path

from swift_worker_sources import shared_worker_sources, worker_binding
from command_metadata import parse_command_contract
from generate_module_commands import render_manifest_commands
from manifest_contract import GameModuleManifest, read_module_manifest
from module_support import ROOT


def generated(target: Path) -> dict[str, bytes]:
    if target.name != "worker":
        raise ValueError("Binding generation requires a Worker directory.")
    runtime = ROOT / "Sources/Core/Runtime"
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
typealias LosslessJSONScalars = TrainerBackendCore.LosslessJSONScalars
typealias BackendDiagnostic = TrainerBackendCore.BackendDiagnostic
"""
    storage = {runtime / "TrainerJSON.swift", ROOT / "Sources/Backend/State/BackendFiles.swift"}
    sources = {"WorkerBinding.swift": binding.encode()}
    for source in shared_worker_sources():
        if source in storage:
            continue
        if source.name in sources:
            raise ValueError(f"Duplicate Swift worker filename: {source.name}")
        sources[source.name] = source.read_bytes()
    return sources
