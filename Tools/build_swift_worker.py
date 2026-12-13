"""Build one isolated Swift worker from the same manifest and commands as its Host."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from build_inputs import runtime_source_files
from generate_module_commands import render_commands
from module_support import HOST_PROTOCOL_VERSION, ROOT, load_manifest, swift_string
from core.protocol import APP_BACKEND_VERSION


def build_worker(game_id: str, output: Path, *, optimize: bool = True) -> None:
    manifest = load_manifest(game_id)
    adapter = ROOT / manifest.module_directory / "worker"
    if not adapter.is_dir():
        raise ValueError(f"{game_id} has no Swift worker")
    runtime = ROOT / "Sources/Core/Runtime"
    sources = [runtime / "TrainerJSON.swift", runtime / "BackendWire.swift", runtime / "TrainerTargetExecutable.swift"]
    for directory in (ROOT / "Sources/Backend", adapter):
        sources.extend(path for path in runtime_source_files(ROOT, directory) if path.suffix == ".swift")
    metadata = json.dumps(manifest.runtime.public_metadata(), ensure_ascii=False)
    binding = render_commands(game_id, worker=True) + f"""
typealias SelectedWorkerCommand = {manifest.command_contract.enum_name}
enum WorkerConfiguration {{
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
    static let identity = BackendProtocolExpectation(
        gameID: {swift_string(game_id)}, hostProtocolVersion: {HOST_PROTOCOL_VERSION},
        moduleProtocolVersion: {manifest.module_protocol_version})
    static let backendVersion = {swift_string(APP_BACKEND_VERSION)}
    static let gameJSON = {swift_string(metadata)}
    static let displayName = {swift_string(manifest.display_name)}
}}
"""
    with TemporaryDirectory(prefix="mgt-worker-") as directory:
        generated = Path(directory) / "WorkerBinding.swift"
        generated.write_text(binding)
        subprocess.run([
            "swiftc", "-package-name", "MacGamingTrainer", "-parse-as-library",
            *(["-O", "-whole-module-optimization"] if optimize else []),
            "-I", ROOT / ("Native/LinuxWorker" if sys.platform == "linux" else "Native/CommandMailbox/SwiftClient"),
            *sources, generated, "-o", output,
        ], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game_id")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    build_worker(args.game_id, args.output)
