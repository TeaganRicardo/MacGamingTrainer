"""Link disposable probes to the development product. SwiftPM owns the macOS Core.

Each invocation runs the real compiler. A probe may explicitly request a private
instrumented copy, but it still uses the complete production target's inputs.
"""
from __future__ import annotations

from collections.abc import Sequence
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import signal
import socket
import subprocess
import sys
import tempfile
import time
import textwrap

from swift_test_toolchain import resolve_swiftc

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
SCRATCH = ROOT / ".build/verify"
BUILD = ["--build-system", "native", "--package-path", str(ROOT), "--scratch-path", str(SCRATCH),
         "--jobs", "6", "--disable-index-store"]


def fixture_minimum_macos() -> str:
    return json.loads((ROOT / "app.json").read_bytes())["minimumMacOS"]


def compiler(swiftc: str | None = None, minimum: str | None = None) -> list[str]:
    command = [resolve_swiftc(swiftc), "-whole-module-optimization", "-num-threads", "4"]
    if sys.platform == "darwin":
        sdk = os.environ.get("SDKROOT", "")
        if not sdk or sdk.startswith("/Library/Developer/CommandLineTools/"):
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        command += ["-target", f"{platform.machine()}-apple-macosx{minimum or fixture_minimum_macos()}", "-sdk", sdk]
    return command


def compile_swift(args: Sequence[str | Path], *, cwd: Path = ROOT, timeout: float | None = None) -> None:
    if timeout is None:
        subprocess.run(args, cwd=cwd, check=True)
        return
    # A deadline must retire just this compiler group. Closing the owner's
    # endpoint also retires it if the test is cancelled from another thread.
    guard = Path(__file__).with_name("swift_compile_guard.py")
    owner, watcher = socket.socketpair()
    command = [sys.executable, "-I", "-S", guard, str(watcher.fileno()), *args]
    with owner, watcher, subprocess.Popen(
        command, cwd=cwd, pass_fds=(watcher.fileno(),), start_new_session=True
    ) as process:
        watcher.close()
        try:
            process.wait(timeout=timeout)
        except BaseException as error:
            if process.returncode is None:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
            if isinstance(error, subprocess.TimeoutExpired):
                raise subprocess.TimeoutExpired(args, timeout) from None
            raise
        if process.returncode:
            raise subprocess.CalledProcessError(process.returncode, args)
        with owner.makefile("rb") as result:
            code, failure = json.load(result)
    if failure is not None:
        raise OSError(failure, os.strerror(failure), args[0])
    if code != 0:
        raise subprocess.CalledProcessError(code, args)


def _generation(command: list[str], plan: dict, *, started_ns: int | None = None,
                hash_products: bool = False) -> str | None:
    """Bind the lane's link plan to this checkout, compiler and compiled outputs."""
    toolchain = [os.environ.get(key) for key in ("DEVELOPER_DIR", "SDKROOT", "TOOLCHAINS", "SWIFT_EXEC")]
    digest = hashlib.sha256(json.dumps([command, toolchain, plan["target"]], sort_keys=True).encode())
    try:
        # The old plan cannot name new implicit sources in Core or its selected dependencies.
        files = {ROOT / "Package.swift", *map(Path, plan["sources"])}
        roots = {p.parent for p in files if p.parent != ROOT and p.is_relative_to(ROOT) and not p.is_relative_to(SCRATCH)}
        roots.add(ROOT / "Sources/Core")
        for root in roots:
            if roots.isdisjoint(root.parents):
                files.update(path for path in root.rglob("*.swift") if path.is_file())
        for path in sorted(files):
            digest.update(os.fsencode(path) + b"\0")
            digest.update(hashlib.sha256(path.read_bytes()).digest())
            # An edit after compilation cannot describe the just-built objects.
            if started_ns is not None and not path.is_relative_to(SCRATCH):
                info = path.stat()
                if max(info.st_mtime_ns, info.st_ctime_ns) >= started_ns:
                    return None
        compiler_path = Path(command[0])
        for path in [*map(Path, plan["products"]), compiler_path]:
            info = path.stat()
            if started_ns is not None and path == compiler_path and max(info.st_mtime_ns, info.st_ctime_ns) >= started_ns:
                return None
            # The large Pack archive can acquire metadata after the linker
            # exits. Check both fixture products by content without hashing
            # the entire SwiftPM object graph for every standalone probe.
            identity: str | int = info.st_ctime_ns
            if hash_products and path != compiler_path:
                with path.open("rb") as binary:
                    identity = hashlib.file_digest(binary, "sha256").hexdigest()
            digest.update(json.dumps([str(path), info.st_dev, info.st_ino, info.st_size,
                                      info.st_mtime_ns, identity]).encode())
    except FileNotFoundError:
        return None
    return digest.hexdigest()


def prepare_core(swiftc: str | None = None, *, tests: bool = False) -> dict:
    """Build once per isolated lane, including the test product when selected.

    The two process groups have separate HOME and TMPDIR, but share SwiftPM's
    build database. Serialize writers even for simultaneous standalone probes.
    Even 'swift test --skip-build' can replan. Keep the completed TrainerCore
    link inputs in the current runner's disposable directory for concurrent readers.
    """
    if sys.platform != "darwin":
        raise RuntimeError("TrainerCore requires macOS")
    swift = Path(resolve_swiftc(swiftc)).absolute().with_name("swift")
    session = os.environ.get("MGT_SWIFT_TEST_SESSION")
    include_tests = tests or bool(session and os.environ.get("MGT_MACOS_TEST_SCOPE") in ("core", "all"))
    selection = ["--product", "MacGamingTrainerPackageTests"] if include_tests else ["--target", "TrainerCore"]
    command = [str(swift), "build", *BUILD, *selection]
    ready = Path(session) / (selection[1] + ".json") if session else None
    SCRATCH.mkdir(parents=True, exist_ok=True)
    with (SCRATCH / "swiftpm.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if ready and ready.is_file():
            try:
                cached = json.loads(ready.read_bytes())
                stamp = cached["generation"]
                if isinstance(stamp, str) and stamp == _generation(command, cached):
                    return cached["target"]
            except (OSError, ValueError, TypeError, KeyError):
                # A lost or malformed marker cannot authorize a retained object list.
                pass
            ready.unlink(missing_ok=True)
        started_ns = time.time_ns()
        subprocess.run(command, cwd=ROOT, check=True)
        plan = json.loads((SCRATCH / "debug/description.json").read_bytes())
        target, = [c for c in plan["swiftCommands"].values() if c["moduleName"] == "TrainerCore"]
        if ready:
            modules = {selection[1], "TrainerCore", *plan["targetDependencyMap"][selection[1]]}
            sources = sorted({source for entry in plan["swiftCommands"].values() if entry["moduleName"] in modules
                              for source in entry["sources"]})
            products = [*target["objects"], target["moduleOutputPath"]]
            if include_tests:
                products.extend(item["binaryPath"] for item in plan["builtTestProducts"])
            snapshot = dict(target=target, sources=sources, products=products)
            generation = _generation(command, snapshot, started_ns=started_ns)
            if generation is not None:
                temporary = ready.with_suffix(".tmp")
                temporary.write_text(json.dumps(dict(snapshot, generation=generation)))
                temporary.replace(ready)
        return target


def core_inputs(swiftc: str | None = None) -> tuple[list[str], list[str]]:
    """Use the active package's object list, never a glob over stale products."""
    target = prepare_core(swiftc)
    flags = target["otherArguments"]
    package = flags[flags.index("-package-name") + 1]
    objects = target["objects"]
    if not package or not objects or not all(Path(obj).is_file() for obj in objects):
        raise RuntimeError("Incomplete TrainerCore build")
    return ["-package-name", package, "-I", target["importPath"]], objects


def instrument_core(directory: Path, compiler_args: list[str], defines: Sequence[str],
                    *, fixture_session: bool) -> tuple[list[str], list[str]]:
    """Keep private test constructors and development switches out of the product graph."""
    if sys.platform != "darwin":
        raise RuntimeError("TrainerCore requires macOS")
    from build_inputs import runtime_source_files
    sources = [path for path in runtime_source_files(ROOT, ROOT / "Sources/Core") if path.suffix == ".swift"]
    # No reuse outside an explicit, fresh Pack job. The development variant
    # has different code and must always compile in its private directory.
    shared = os.environ.get("MGT_PACK_FIXTURE_CORE") if fixture_session and not defines else None
    output = Path(shared) if shared else directory
    archive = output / "libTrainerCore.a"
    module = output / "TrainerCore.swiftmodule"
    flags = ["-package-name", "MacGamingTrainer", "-I", str(output)]
    session = ROOT / "Sources/Core/Runtime/TrainerBackendSession.swift"
    extension = ROOT / "tests/fixtures/swift/pack_parity/FixturePackSession.swift"
    inputs = [*sources, extension] if fixture_session else sources
    if fixture_session:
        sources[sources.index(session)] = output / session.name
    command = [*compiler_args, *flags, "-module-name", "TrainerCore", "-parse-as-library",
               "-enable-testing", "-strict-concurrency=targeted", "-warnings-as-errors",
               "-emit-library", "-static", "-emit-module", "-emit-module-path", str(module),
               *defines, *map(str, sources), "-o", str(archive)]
    plan = dict(target=os.environ.get("MGT_SWIFT_TEST_JOB_TOOLCHAIN"), sources=inputs, products=[archive, module])
    ready = output / "session.generation"
    with (output / "session.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if shared and ready.exists():
            current = _generation(command, plan, hash_products=True)
            if current and ready.read_bytes() == current.encode():
                print("Reusing job-local Pack fixture Core", flush=True)
                return flags, [str(archive)]
            ready.unlink()
        started = time.time_ns()
        if fixture_session:
            (output / session.name).write_bytes(session.read_bytes() + b"\n" + extension.read_bytes())
        compile_swift(command)
        if shared and (stamp := _generation(command, plan, started_ns=started, hash_products=True)):
            ready.write_bytes(stamp.encode())
    return flags, [str(archive)]


def importing(directory: Path, sources: Sequence[Path], module: str) -> list[Path]:
    """Keep package/internal access in test code. Leave product visibility unchanged."""
    result = []
    for index, source in enumerate(sources):
        name = source.name
        if (directory / name).exists():
            name = f"{index}_{name}"
        target = directory / name
        target.write_bytes(f"@testable import {module}\n".encode() + source.read_bytes())
        result.append(target)
    return result


def build_probe(
    profile: str, *, harness_sources: Sequence[Path], output: Path, core: bool = False,
    fixture_session: bool = False, core_defines: Sequence[str] = (),
    minimum: str | None = None, diagnostic_fixture: Path | None = None, flags: Sequence[str | Path] = ("-parse-as-library",),
    swiftc: str | None = None, cwd: Path = ROOT, timeout: float | None = None,
) -> Path:
    started = time.monotonic()
    command = compiler(swiftc, minimum)
    objects: list[str] = []
    with tempfile.TemporaryDirectory(prefix="mgt-probe-") as temporary:
        folder = Path(temporary)
        if core or fixture_session or core_defines:
            if fixture_session or core_defines:
                imports, objects = instrument_core(folder, command, core_defines, fixture_session=fixture_session)
            else:
                imports, objects = core_inputs(swiftc)
            command += imports
            harness_sources = importing(folder, harness_sources, "TrainerCore")
        else:
            command += ["-package-name", "MacGamingTrainer"]
        if diagnostic_fixture:
            compile_swift([*command, "-typecheck", "-Xfrontend", "-verify", "-Xfrontend", "-verify-ignore-unrelated",
                           diagnostic_fixture], cwd=cwd)
        compile_swift([*command, *flags, *harness_sources, *objects, "-o", output], cwd=cwd, timeout=timeout)
    print(f"Swift probe build {profile} {time.monotonic() - started:.2f}s", flush=True)
    return output


def workbench_sources() -> list[Path]:
    """The Core declarations compiled into the actual packaging/validation tool."""
    return [path.resolve() for path in sorted((ROOT / "Tools/BuildSupport").glob("*.swift"))
            if path.is_symlink() and path.resolve().is_relative_to(ROOT / "Sources/Core")]


def worker_contract_sources(game: str, directory: Path, adapters: Sequence[str]) -> list[Path]:
    """Bind the portable model to the same wire, metadata and commands as its Worker.

    Require every adapter to be an actual compiler input. The Mach transport and
    process entry point are exercised by the native Worker in the macOS suite.
    """
    binding = directory / "WorkerBinding.swift"
    files = json.loads(subprocess.check_output([
        "bash", ROOT / "Tools/BuildSupport/run.sh", "prepare-worker-inputs", ROOT, game, binding,
    ]))
    # Foundation and Python can spell the same checkout differently
    # (notably /tmp and /private/tmp). Match actual compiler inputs to ROOT.
    inputs = {Path(file).resolve(strict=True) for file in files}
    wire = sorted(path for path in inputs if path.is_relative_to(ROOT / "Sources/Core"))
    backend = ROOT / "Sources/Backend"
    state = [backend / "WorkerAdapter.swift",
             *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "LinuxSHA256", "AtomicFilePublication", "PrivateSettingsSnapshot",
                "OpaqueProfile", "ProfileStore", "VersionedDocumentStore", "WorkerObservation",
             ))]
    selected = [*state, *(ROOT / "Modules" / game / "worker" / f"{name}.swift" for name in adapters)]
    if missing := set(selected) - inputs:
        raise ValueError(f"Not compiled by the {game} Worker: {missing}")
    return [*wire, *selected, binding, *(path for path in workbench_sources() if path not in inputs)]


def worker_headers() -> list[str]:
    return ["-I", str(ROOT / ("Native/LinuxWorker" if sys.platform == "linux" else "Native/CommandMailbox/SwiftClient"))]


def main_actor_entrypoint(body: str) -> str:
    """Run synchronous Swift fixture statements from an explicit MainActor entry point."""
    return (
        "\n@main struct Main {\n"
        "    @MainActor static func main() throws {\n"
        + textwrap.indent(body.strip("\n"), "        ")
        + "\n    }\n}\n"
    )
