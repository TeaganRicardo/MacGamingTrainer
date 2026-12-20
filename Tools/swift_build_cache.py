"""Cache build.sh's compiled Swift libraries and worker executables by their exact inputs."""

from __future__ import annotations

import argparse
from collections.abc import Callable
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading

FORMAT_VERSION = 2
EXECUTABLE_ARTIFACT = "executable"
KEY_FILE = ".swift-build-key"
MANIFEST = "manifest.json"
CACHE_DIR_ENV = "MGT_BUILD_SWIFT_CACHE_DIR"
_STATUS_LOG_LOCK = threading.Lock()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def normalized_flags(flags: list[str]) -> list:
    """Replace build-local dependency paths with the keys of their libraries."""
    normalized = []
    arguments = iter(flags)
    for flag in arguments:
        if flag in {"-j", "-o", "-emit-module-path"}:
            next(arguments)
        elif flag == "-I":
            directory = Path(next(arguments))
            normalized.append((flag, directory.name, (directory / KEY_FILE).read_text().strip()))
        else:
            normalized.append(flag)
    return normalized


def compile_sources(sources: list[str], generated: Path) -> list[str]:
    # Swift uses the spelling of a source argument for #filePath. Give generated
    # sources stable, relative spellings and preserve repository source paths.
    return [
        str(Path(source).relative_to(generated)) if Path(source).is_relative_to(generated) else source
        for source in sources
    ]


def cache_key(
    name: str, mode: str, toolchain: dict, flags: list, sources: list[str], generated: Path
) -> str:
    records = []
    for source in sources:
        path = Path(source)
        if path.is_absolute():
            identity = ("source", source, str(path.resolve()))
        else:
            identity = ("generated", source)
            path = generated / path
        records.append((identity, sha256_file(path)))
    inputs = (FORMAT_VERSION, name, mode, toolchain, flags, records)
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def artifact_manifest(directory: Path, name: str, mode: str, key: str) -> dict:
    if mode == "executable":
        required = artifacts = {name}
    else:
        required = {f"{name}.{suffix}" for suffix in ("swiftmodule", "swiftdoc", "swiftsourceinfo")}
        if mode == "optimized":
            required.add(f"lib{name}.a")
        # Newer Swift toolchains can also emit an ABI descriptor.
        artifacts = required | {f"{name}.abi.json"}
    files = {path.name for path in directory.iterdir()} - {MANIFEST}
    if not required <= files <= artifacts:
        raise ValueError(f"Unexpected Swift {mode} artifacts for {name}: {sorted(files)}")
    digests = {}
    for filename in sorted(files):
        path = directory / filename
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Invalid Swift cache artifact: {path}")
        digests[filename] = sha256_file(path)
    return {"version": FORMAT_VERSION, "key": key, "artifacts": digests}


def restore(entry: Path, output: Path, name: str, mode: str, key: str, *, touch: bool = True) -> bool:
    try:
        if entry.is_symlink() or (entry / MANIFEST).is_symlink():
            return False
        manifest = json.loads((entry / MANIFEST).read_text(encoding="utf-8"))
        if manifest != artifact_manifest(entry, name, mode, key):
            return False
    except (OSError, ValueError):
        return False
    for filename in manifest["artifacts"]:
        shutil.copyfile(entry / filename, output / filename)
    # CI saves only the entries that its build used, by modification time.
    if touch:
        os.utime(entry)
    return True


def toolchain_identity(compiler: str, sdk: str) -> dict:
    """The compiler, SDK and environment of this build; build.sh exports both versions."""
    return {
        "compiler": str(Path(compiler).resolve()),
        "version": os.environ["MGT_SWIFT_BUILD_COMPILER_VERSION"],
        "sdk": str(Path(sdk).resolve()),
        "sdk_build": os.environ["MGT_SWIFT_BUILD_SDK_VERSION"],
        "environment": {
            variable: os.environ.get(variable)
            for variable in (
                "DEVELOPER_DIR", "TOOLCHAINS", "SWIFT_EXEC", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
                "CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH", "LIBRARY_PATH",
            )
        },
    }


def restore_or_compile(
    cache: Path, output: Path, name: str, mode: str, key_inputs: Callable[[], str], compiler: Callable[[], None],
    *, log_name: str | None = None, fallback_cache: Path | None = None,
) -> str:
    """Fill the output directory from the cache, or compile into it and cache the result. Return the key."""
    key = key_inputs()
    locks = cache / ".locks"
    locks.mkdir(parents=True, exist_ok=True)
    entry = cache / key

    with (locks / key).open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        hit = restore(entry, output, name, mode, key)
        promoted = False
        if not hit:
            if fallback_cache is not None and not fallback_cache.is_symlink():
                promoted = restore(fallback_cache / key, output, name, mode, key, touch=False)
            if not promoted:
                compiler()
            if key != key_inputs():
                raise ValueError(f"Swift sources for {name} changed during compilation")
            with tempfile.TemporaryDirectory(prefix=".staging-", dir=cache) as temporary:
                staged = Path(temporary) / "entry"
                shutil.copytree(output, staged)
                manifest = artifact_manifest(staged, name, mode, key)
                (staged / MANIFEST).write_text(json.dumps(manifest) + "\n", encoding="utf-8")
                if entry.is_symlink() or entry.is_file():
                    entry.unlink()
                elif entry.exists():
                    shutil.rmtree(entry)
                staged.rename(entry)
    status = "hit" if hit or promoted else "miss"
    source = " source=main-diagnostic" if promoted else ""
    # CI consumes complete lines to decide whether to save the updated cache.
    with _STATUS_LOG_LOCK:
        print(f"MGT_SWIFT_BUILD_CACHE {status} mode={mode} module={log_name or name}{source}", flush=True)
    return key


def compile_library(
    cache: Path, output: Path, name: str, mode: str, toolchain: dict,
    command: list[str], source_count: int, generated: Path,
) -> None:
    compiler_and_flags = command[:-source_count]
    sources = compile_sources(command[-source_count:], generated)
    flags = normalized_flags(compiler_and_flags[1:])
    key = restore_or_compile(
        cache, output, name, mode,
        lambda: cache_key(name, mode, toolchain, flags, sources, generated),
        lambda: subprocess.run([*compiler_and_flags, *sources], cwd=generated, check=True),
    )
    (output / KEY_FILE).write_text(key + "\n", encoding="utf-8")


def compile_executable(
    cache: Path, output: Path, toolchain: dict, command: list[str],
    sources: list[str], headers: list[str], generated: Path, *, label: str | None = None,
    fallback_cache: Path | None = None,
) -> None:
    """Link one executable. The key covers only the sources and C headers named here."""
    with tempfile.TemporaryDirectory(prefix="mgt-executable-") as temporary:
        directory = Path(temporary)
        restore_or_compile(
            cache, directory, EXECUTABLE_ARTIFACT, "executable",
            lambda: cache_key(EXECUTABLE_ARTIFACT, "executable", toolchain, command[1:], [*sources, *headers], generated),
            lambda: subprocess.run([*command, "-o", str(directory / EXECUTABLE_ARTIFACT), *sources], cwd=generated, check=True),
            log_name=label or output.name,
            fallback_cache=fallback_cache,
        )
        shutil.copyfile(directory / EXECUTABLE_ARTIFACT, output)
    output.chmod(0o755)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    parser.add_argument("mode", choices=("typecheck", "optimized"))
    parser.add_argument("output", type=Path)
    parser.add_argument("generated", type=Path)
    parser.add_argument("source_count", type=int)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command
    cache = os.environ.get(CACHE_DIR_ENV)
    try:
        if not cache:
            subprocess.run(command, check=True)
            return 0
        toolchain = toolchain_identity(command[0], command[command.index("-sdk") + 1])
        compile_library(
            Path(cache), args.output, args.name, args.mode, toolchain,
            command, args.source_count, args.generated,
        )
    except subprocess.CalledProcessError as error:
        return error.returncode if error.returncode > 0 else 128 - error.returncode
    except (OSError, ValueError) as error:
        print(f"Swift library cache: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
