"""Build one isolated Swift worker from the same manifest and commands as its Host."""

from __future__ import annotations

import argparse
from collections.abc import Mapping
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from build_inputs import runtime_source_files
from generate_module_commands import render_commands
from module_support import ROOT, load_manifest
from swift_worker_sources import shared_worker_sources, worker_binding
from swiftpm_worker_build import build_swiftpm_worker


def worker_inputs(game_id: str) -> tuple[list[Path], str]:
    manifest = load_manifest(game_id)
    adapter = ROOT / manifest.module_directory / "worker"
    if not adapter.is_dir():
        raise ValueError(f"{game_id} has no Swift worker")
    sources = shared_worker_sources(runtime_source_files)
    sources.extend(path for path in runtime_source_files(ROOT, adapter) if path.suffix == ".swift")
    return sources, worker_binding(manifest.runtime, manifest.command_contract.enum_name,
                                   render_commands(game_id, worker=True))

NATIVE = ROOT / ("Native/LinuxWorker" if sys.platform == "linux" else "Native/CommandMailbox/SwiftClient")
# SwiftClient's headers include their neighbours in Native/CommandMailbox.
NATIVE_ROOT = NATIVE if sys.platform == "linux" else NATIVE.parent
FLAGS = ["-package-name", "MacGamingTrainer", "-parse-as-library", "-I", str(NATIVE)]


def build_worker(game_id: str, output: Path, *, optimize: bool = True, target: str | None = None,
                 typecheck: bool = False, compiler: str = "swiftc", direct: bool = False,
                 source_overrides: Mapping[str, str] | None = None) -> None:
    """Build the normal SwiftPM worker or the explicitly requested direct variant."""
    # The documented module-only export has neither a package nor a product
    # declaration. Keep its existing direct CLI without retrying package failures.
    module_only = not (ROOT / "Package.swift").exists() and not (ROOT / "app.json").exists()
    if not (direct or module_only or target or typecheck or compiler != "swiftc" or source_overrides):
        manifest = load_manifest(game_id)
        build_swiftpm_worker(ROOT, Path(manifest.module_directory) / "worker", game_id, output,
                             optimize=optimize)
        return

    sources, binding = worker_inputs(game_id)
    with TemporaryDirectory(prefix="mgt-worker-") as directory:
        generated = Path(directory) / "WorkerBinding.swift"
        generated.write_text(binding)
        if source_overrides:
            for name, content in source_overrides.items():
                matches = [index for index, path in enumerate(sources) if path.name == name]
                if len(matches) != 1:
                    raise ValueError(f"Expected one worker source named {name!r}, found {len(matches)}")
                override = generated.with_name(name)
                override.write_text(content)
                sources[matches[0]] = override
        flags = [*FLAGS, "-module-name", "MGTWorker"]
        if target:
            flags.extend(["-target", target])
        if typecheck:
            flags.append("-typecheck")
        else:
            if optimize:
                flags.extend(["-O", "-whole-module-optimization"])
            else:
                # Retain the explicitly direct test build's original flags.
                flags.extend(["-whole-module-optimization", "-num-threads", "4"])
            flags.extend(["-o", output])
        subprocess.run([compiler, *flags, *sources, generated], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game_id")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--target", help="Compile for the packaged Host target triple")
    parser.add_argument("--compiler", default="swiftc")
    parser.add_argument("--typecheck", action="store_true")
    parser.add_argument("--direct", action="store_true", help="Compile directly with swiftc")
    parser.add_argument("--development", action="store_true", help="Reuse per-file objects and print a JSON build report")
    parser.add_argument("--clean", action="store_true", help="Rebuild this development worker from scratch")
    parser.add_argument("--snapshot-runtime", action="store_true",
                        help="Stage private development worker data in a fresh runtime/ beside the output")
    args = parser.parse_args()
    if args.snapshot_runtime and not args.development:
        parser.error("--snapshot-runtime requires --development")
    if args.development:
        if args.target or args.typecheck or args.direct or args.compiler != "swiftc":
            parser.error("packaged compiler options cannot be combined with --development")
        from swift_worker_development import build_incrementally

        build_incrementally(args.game_id, args.output, args.clean, worker_inputs, FLAGS, NATIVE_ROOT,
                            snapshot_runtime=args.snapshot_runtime)
    elif args.clean:
        parser.error("--clean requires --development")
    else:
        build_worker(args.game_id, args.output, target=args.target, typecheck=args.typecheck,
                     compiler=args.compiler, direct=args.direct)
