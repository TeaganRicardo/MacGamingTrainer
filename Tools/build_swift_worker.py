"""Build and instrument disposable Workers through the native production graph."""

from __future__ import annotations

from collections.abc import Mapping
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from fixture_worker_build import ROOT, BUILD_TOOL, build_fixture_worker


def worker_inputs(game_id: str) -> tuple[list[Path], str]:
    with TemporaryDirectory(prefix="mgt-worker-inputs-") as directory:
        binding = Path(directory) / "WorkerBinding.swift"
        sources = subprocess.check_output(
            ["bash", BUILD_TOOL, "prepare-worker-inputs", ROOT, game_id, binding], cwd=ROOT)
        return list(map(Path, json.loads(sources))), binding.read_text()


def build_worker(game_id: str, output: Path, *, optimize: bool = True, target: str | None = None,
                 typecheck: bool = False, compiler: str = "swiftc", direct: bool = False,
                 source_overrides: Mapping[str, str] | None = None) -> None:
    """Use cached native builds unless explicit direct/release instrumentation is requested."""
    if not (direct or target or typecheck or compiler != "swiftc") and (not source_overrides or not optimize):
        if source_overrides:
            build_fixture_worker(ROOT, game_id, output, optimize=optimize, source_overrides=source_overrides)
        else:
            build_fixture_worker(ROOT, game_id, output, optimize=optimize)
        return
    command = ["bash", BUILD_TOOL, "build-swift-worker", ROOT, game_id, output, "--compiler", compiler]
    if not optimize:
        command.append("--debug")
    if target:
        command += ["--target", target]
    if typecheck:
        command.append("--typecheck")
    with TemporaryDirectory(prefix="mgt-worker-overrides-") as directory:
        for index, (name, content) in enumerate((source_overrides or {}).items()):
            override = Path(directory) / f"override-{index}.swift"
            override.write_text(content)
            command += ["--source-override", name, override]
        subprocess.run(command, cwd=ROOT, check=True)
