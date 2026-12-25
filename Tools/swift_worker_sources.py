"""Shared Worker source and binding generation for direct and SwiftPM builds."""

from __future__ import annotations

import json
from pathlib import Path

from build_inputs import runtime_source_files
from manifest_contract import HOST_PROTOCOL_VERSION, MINIMUM_HOST_PROTOCOL_VERSION, GameModuleManifest
from module_support import ROOT, swift_string


def shared_worker_sources(source_files=runtime_source_files) -> list[Path]:
    """Runtime and backend inputs shared by direct and SwiftPM workers."""
    runtime = ROOT / "Sources/Core/Runtime"
    sources = [runtime / "TrainerJSON.swift", runtime / "BackendWire.swift", runtime / "WorkbenchState.swift",
               runtime / "TrainerTargetExecutable.swift"]
    sources.append(ROOT / "Sources/Core/Save/TrainerSaveRequest.swift")
    sources.extend(path for path in source_files(ROOT, ROOT / "Sources/Backend") if path.suffix == ".swift")
    return sources


def worker_binding(manifest: GameModuleManifest, enum_name: str, commands: str) -> str:
    metadata = json.dumps(manifest.public_metadata(), ensure_ascii=False)
    return commands + f"""
typealias SelectedWorkerCommand = {enum_name}
enum WorkerConfiguration {{
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
    static let identity = BackendProtocolExpectation(
        gameID: {swift_string(manifest.id)}, hostProtocolVersion: {HOST_PROTOCOL_VERSION},
        moduleProtocolVersion: {manifest.module_protocol_version},
        hostProtocolRange: BackendHostProtocolRange(minimum: {MINIMUM_HOST_PROTOCOL_VERSION}, maximum: {HOST_PROTOCOL_VERSION}))
    static let backendVersion = {swift_string(manifest.pack_version)}
    static let gameJSON = {swift_string(metadata)}
    static let displayName = {swift_string(manifest.display_name)}
}}
"""
