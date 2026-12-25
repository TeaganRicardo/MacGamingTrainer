"""Retained test compiler oracle and source-instrumentation helper.

Development and product builds use Tools/build_swift_worker.sh.
"""

from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from build_inputs import runtime_source_files
from generate_module_commands import render_commands
from module_support import ROOT, load_manifest
from swift_worker_sources import shared_worker_sources, worker_binding
from fixture_worker_build import build_fixture_worker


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
FLAGS = ["-package-name", "MacGamingTrainer", "-parse-as-library", "-I", str(NATIVE),
         "-strict-concurrency=targeted", "-warnings-as-errors"]


def build_worker(game_id: str, output: Path, *, optimize: bool = True, target: str | None = None,
                 typecheck: bool = False, compiler: str = "swiftc", direct: bool = False,
                 source_overrides: Mapping[str, str] | None = None) -> None:
    """Build a disposable Worker or run an explicitly instrumented compiler."""
    if not (direct or target or typecheck or compiler != "swiftc" or source_overrides):
        build_fixture_worker(ROOT, game_id, output, optimize=optimize)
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
