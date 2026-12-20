"""Build one isolated Swift worker from the same manifest and commands as its Host."""

from __future__ import annotations

import argparse
from collections.abc import Mapping
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from build_inputs import runtime_source_files
from generate_module_commands import render_commands
from module_support import HOST_PROTOCOL_VERSION, ROOT, load_manifest, swift_string
from manifest_contract import GameModuleManifest, product_version
from swift_build_cache import compile_executable, toolchain_identity


def shared_worker_sources() -> list[Path]:
    """Runtime and backend inputs shared by direct and SwiftPM workers."""
    runtime = ROOT / "Sources/Core/Runtime"
    sources = [runtime / "TrainerJSON.swift", runtime / "BackendWire.swift", runtime / "TrainerTargetExecutable.swift"]
    sources.append(ROOT / "Sources/Core/Save/TrainerSaveRequest.swift")
    sources.extend(path for path in runtime_source_files(ROOT, ROOT / "Sources/Backend") if path.suffix == ".swift")
    return sources


def worker_inputs(game_id: str) -> tuple[list[Path], str]:
    manifest = load_manifest(game_id)
    adapter = ROOT / manifest.module_directory / "worker"
    if not adapter.is_dir():
        raise ValueError(f"{game_id} has no Swift worker")
    sources = shared_worker_sources()
    sources.extend(path for path in runtime_source_files(ROOT, adapter) if path.suffix == ".swift")
    return sources, worker_binding(manifest.runtime, manifest.command_contract.enum_name,
                                   render_commands(game_id, worker=True))


def worker_binding(manifest: GameModuleManifest, enum_name: str, commands: str) -> str:
    metadata = json.dumps(manifest.public_metadata(), ensure_ascii=False)
    return commands + f"""
typealias SelectedWorkerCommand = {enum_name}
enum WorkerConfiguration {{
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
    static let identity = BackendProtocolExpectation(
        gameID: {swift_string(manifest.id)}, hostProtocolVersion: {HOST_PROTOCOL_VERSION},
        moduleProtocolVersion: {manifest.module_protocol_version})
    static let backendVersion = {swift_string(product_version(ROOT / 'Info.plist'))}
    static let gameJSON = {swift_string(metadata)}
    static let displayName = {swift_string(manifest.display_name)}
}}
"""


NATIVE = ROOT / ("Native/LinuxWorker" if sys.platform == "linux" else "Native/CommandMailbox/SwiftClient")
# SwiftClient's headers include their neighbours in Native/CommandMailbox.
NATIVE_ROOT = NATIVE if sys.platform == "linux" else NATIVE.parent
FLAGS = ["-package-name", "MacGamingTrainer", "-parse-as-library", "-I", str(NATIVE)]


def trusted_diagnostic_worker_cache(game_id: str, env: Mapping[str, str]) -> Path | None:
    """The build workflow exposes this fallback only on its main-push App job."""
    path = env.get("MGT_MAIN_DIAGNOSTIC_SWIFT_CACHE")
    if (game_id == "deadcells" and path and env.get("GITHUB_ACTIONS") == "true"
            and env.get("GITHUB_EVENT_NAME") == "push" and env.get("GITHUB_REF") == "refs/heads/main"):
        return Path(path)
    return None


def build_worker(game_id: str, output: Path, *, optimize: bool = True, target: str | None = None,
                 typecheck: bool = False, compiler: str = "swiftc", cache: Path | None = None,
                 source_overrides: Mapping[str, str] | None = None) -> None:
    """Compile one worker. With ``cache``, reuse the executable that the same inputs already produced."""
    sources, binding = worker_inputs(game_id)
    with TemporaryDirectory(prefix="mgt-worker-") as directory:
        generated_dir = Path(directory)
        generated = generated_dir / "WorkerBinding.swift"
        generated.write_text(binding)
        cached_sources = [str(path) for path in sources]
        direct_sources = list(sources)
        if source_overrides:
            for name, content in source_overrides.items():
                matches = [index for index, path in enumerate(sources) if path.name == name]
                if len(matches) != 1:
                    raise ValueError(f"Expected one worker source named {name!r}, found {len(matches)}")
                override = generated_dir / name
                override.write_text(content)
                index = matches[0]
                cached_sources[index] = name
                direct_sources[index] = override
        flags = [*FLAGS, "-module-name", "MGTWorker"]
        if target:
            flags.extend(["-target", target])
        if typecheck:
            flags.append("-typecheck")
        else:
            if optimize:
                flags.extend(["-O", "-whole-module-optimization"])
            else:
                # Compile the test worker in one frontend pass without enabling -O.
                flags.extend(["-whole-module-optimization", "-num-threads", "4"])
            # Only hosted test lanes opt into this cache. Packaged workers use
            # their explicit build cache; releases and normal local builds stay cold.
            test_cache = os.environ.get("MGT_SWIFT_TEST_WORKER_CACHE_DIR")
            if cache is None and target is None and compiler == "swiftc" and test_cache:
                cache = Path(test_cache)
            if cache is not None:
                headers = [path for path in runtime_source_files(ROOT, NATIVE_ROOT) if path.suffix in {".h", ".modulemap"}]
                sdk = os.environ.get("SDKROOT") or os.environ["MGT_SWIFT_TEST_WORKER_SDK"]
                toolchain = toolchain_identity(shutil.which(compiler) or compiler, sdk)
                compile_executable(
                    cache, output, toolchain, [compiler, *flags],
                    [*cached_sources, generated.name], [str(path) for path in headers], generated_dir,
                    fallback_cache=trusted_diagnostic_worker_cache(game_id, os.environ) if target and optimize else None,
                )
                return
            flags.extend(["-o", output])
        subprocess.run([compiler, *flags, *direct_sources, generated], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game_id")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--target", help="Compile for the packaged Host target triple")
    parser.add_argument("--compiler", default="swiftc")
    parser.add_argument("--typecheck", action="store_true")
    parser.add_argument("--development", action="store_true", help="Reuse per-file objects and print a JSON build report")
    parser.add_argument("--clean", action="store_true", help="Rebuild this development worker from scratch")
    parser.add_argument("--snapshot-runtime", action="store_true",
                        help="Stage private development worker data in a fresh runtime/ beside the output")
    args = parser.parse_args()
    if args.snapshot_runtime and not args.development:
        parser.error("--snapshot-runtime requires --development")
    if args.development:
        if args.target or args.typecheck or args.compiler != "swiftc":
            parser.error("packaged compiler options cannot be combined with --development")
        from swift_worker_development import build_incrementally

        build_incrementally(args.game_id, args.output, args.clean, worker_inputs, FLAGS, NATIVE_ROOT,
                            snapshot_runtime=args.snapshot_runtime)
    elif args.clean:
        parser.error("--clean requires --development; optimized builds are always clean")
    else:
        build_worker(args.game_id, args.output, target=args.target, typecheck=args.typecheck, compiler=args.compiler)
