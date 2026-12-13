"""Developer-only Swift driver incremental builds, isolated by checkout and worker."""

from __future__ import annotations

import fcntl
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

from build_inputs import runtime_source_files
from module_inventory import find_module_manifest
from module_support import ROOT, load_manifest
from swift_build_cache import sha256_file


def write_changed(path: Path, content: str) -> None:
    if not path.is_file() or path.read_text() != content:
        path.write_text(content)


def configuration(flags: list[str], native: Path) -> dict:
    headers = {str(p): sha256_file(p) for p in runtime_source_files(ROOT, native) if p.suffix in {".h", ".modulemap"}}
    return {
        "compiler": shutil.which("swiftc"),
        "target": json.loads(subprocess.check_output(["swiftc", "-print-target-info"])),
        "sdk": subprocess.check_output(["xcrun", "--show-sdk-build-version"], text=True) if sys.platform == "darwin" else None,
        "flags": flags,
        "native": headers,
        "environment": {name: os.environ.get(name) for name in (
            "DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
            "CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH", "LIBRARY_PATH",
        )},
    }


def compile_objects(command: list) -> list[str]:
    # Object mtimes can stay unchanged after a real recompile. Report the
    # driver's jobs, not predictions based on which input was edited.
    result = subprocess.run([*command, "-parseable-output"], stderr=subprocess.PIPE)
    messages = io.BytesIO(result.stderr)
    compiled = []
    for line in messages:
        if not line.strip():
            continue
        if not line.strip().isdigit():
            sys.stderr.buffer.write(line)
            continue
        job = json.loads(messages.read(int(line)))
        if job["kind"] == "began" and job["name"] == "compile":
            compiled.extend(job["inputs"])
        if job.get("output"):
            sys.stderr.write(job["output"])
    result.check_returncode()
    return sorted(compiled)


def runtime_snapshot(game_id: str) -> dict[Path, bytes]:
    """Keep the Swift worker's JSON inputs in their validated module layout."""
    module = load_manifest(game_id)
    backend = Path(module.backend_source_directory)
    relative = backend.relative_to(module.module_directory)
    files = {Path("module.json"): Path(module.manifest_relative_path)}
    files.update((relative / name, backend / name) for name in module.backend_files if name.endswith(".json"))
    files.update((Path(item.destination), Path(item.source)) for item in module.app_resources
                 if item.destination.endswith(".json"))
    return {path: (ROOT / source).read_bytes() for path, source in files.items()}


def build_incrementally(game_id: str, output: Path, clean: bool, worker_inputs, flags: list[str], native: Path,
                        *, snapshot_runtime: bool = False) -> None:
    start = perf_counter()
    # Validate the ID before using it as a directory name. Keep the lock
    # outside objects/ so a clean build cannot detach another writer's lock.
    find_module_manifest(game_id)
    cache = ROOT / ".build" / "swift-worker" / game_id
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / "lock").open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        runtime = runtime_snapshot(game_id) if snapshot_runtime else None
        sources, binding = worker_inputs(game_id)
        generated = cache / "WorkerBinding.swift"
        write_changed(generated, binding)
        inputs = [*sources, generated]
        flags = [*flags, "-module-name", "MGTWorker", "-incremental", "-enable-batch-mode", "-j", "4", "-c"]
        config = configuration(flags, native)
        hashes = {str(p): sha256_file(p) for p in inputs}
        record = cache / "build.json"
        try:
            previous = json.loads(record.read_text())
            if not isinstance(previous, dict):
                previous = {}
        except (OSError, ValueError):
            previous = {}
        objects = cache / "objects"
        changed = {p for p in hashes if hashes[p] != previous.get("hashes", {}).get(p)}
        cold = clean or config != previous.get("config") or list(hashes) != list(previous.get("hashes", {}))
        if output.resolve().is_relative_to(cache.resolve()):
            raise ValueError("Choose a worker output outside the compiler cache.")
        if cold and objects.exists():
            shutil.rmtree(objects)
        objects.mkdir(exist_ok=True)
        paths = {p: objects / f"{p.stem}.o" for p in inputs}
        mapping = {"": {"swift-dependencies": str(objects / "master.swiftdeps")}}
        for path, obj in paths.items():
            mapping[str(path)] = {"object": str(obj), "swift-dependencies": str(obj.with_suffix(".swiftdeps"))}
        output_map = cache / "outputs.json"
        write_changed(output_map, json.dumps(mapping))
        # Never trust partial outputs after a compiler or linker failure.
        record.unlink(missing_ok=True)
        # Swift can skip a rapid edit or an edit preserving mtime. Remove
        # only these objects; keep the driver graph to schedule dependants.
        for path in changed:
            paths[Path(path)].unlink(missing_ok=True)
        compiled = compile_objects(["swiftc", *flags, "-output-file-map", output_map, *inputs])
        compile_time = perf_counter() - start
        if not changed.issubset(compiled):
            raise ValueError(f"Swift skipped changed inputs: {sorted(changed.difference(compiled))}")
        linked = bool(compiled or not os.access(output, os.X_OK) or sha256_file(output) != previous.get("binary"))
        output.parent.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(dir=output.parent) as temporary:
            link_time = 0.0
            if linked:
                staged = Path(temporary) / "worker"
                link_start = perf_counter()
                subprocess.run(["swiftc", *paths.values(), "-o", staged], check=True)
                link_time = perf_counter() - link_start
            binary = sha256_file(staged if linked else output)
            # A no-op also certifies the previous executable for these inputs.
            if (
                worker_inputs(game_id) != (sources, binding)
                or (runtime is not None and runtime != runtime_snapshot(game_id))
                or configuration(flags, native) != config
                or any(sha256_file(p) != hashes[str(p)] for p in inputs)
            ):
                raise ValueError("Worker inputs changed during the build; run it again.")
            if runtime is not None:
                destination = output.parent / "runtime"
                destination.mkdir()
                for relative, data in runtime.items():
                    path = destination / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(data)
            record.write_text(json.dumps({
                "config": config, "hashes": hashes, "binary": binary,
            }))
            if linked:
                staged.replace(output)
        print(json.dumps({
            "worker": str(output.absolute()), "cache": str(cache),
            "action": "cold" if cold else "incremental" if compiled else "relink" if linked else "no-op",
            "compiled": compiled, "linked": linked, "compile_seconds": compile_time,
            "link_seconds": link_time, "runnable_seconds": perf_counter() - start,
        }))
