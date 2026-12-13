"""Run opt-in C++ vs Python LLDB fixture comparisons, never installed games."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import plistlib
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / "Tools"))
import bundled_lldb_runtime as runtime  # noqa: E402
import native_lldb_candidate as candidate  # noqa: E402
from native_lldb_candidate import digest, verify_artifact  # noqa: E402

WORKER_ARCH = runtime.RUNTIME_ID.rsplit("-", 1)[1]


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def command(*args):
    subprocess.run(args, check=True)


def image_id(path):
    return output("xcrun", "dwarfdump", "--uuid", path).split()[1]


def size(path):
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file() and not f.is_symlink())


def check_rejections(root, worker, library):
    # Deliberately mispair worker and runtime without launching either.
    for expected, other in ((worker, library), (library, worker)):
        sha = digest(expected)
        for path in (root / "missing" / expected.name, other):
            try:
                verify_artifact(path, sha)
            except ValueError:
                continue
            raise AssertionError(f"preflight accepted {path}")


def prepare(root, build, python, native_build, *, worker_source=HERE / "worker.cpp", extra_flags=(),
            include_clang_notice=False):
    source = python / runtime.APP_DIR
    runtime.validate(source)
    name, (_, original) = next((n, spec) for n, spec in runtime.LIBRARIES.items() if n.startswith("liblldb."))
    sdk = (build / "CMakeCache.txt").read_text().split("CMAKE_HOME_DIRECTORY:INTERNAL=")[1].splitlines()[0]
    library = source / "lib" / name
    if image_id(library) != image_id(build / original):
        raise RuntimeError("App and LLDB build have different image UUIDs")
    if native_build:
        build = native_build.resolve()
        other_sdk = (build / "CMakeCache.txt").read_text().split("CMAKE_HOME_DIRECTORY:INTERNAL=")[1].splitlines()[0]
        if Path(other_sdk).resolve() != Path(sdk).resolve():
            raise RuntimeError("native rebuild must use the original patched source tree")
        if "#define LLDB_ENABLE_PYTHON 0" not in (build / "include/lldb/Host/Config.h").read_text():
            raise RuntimeError("native rebuild has Python enabled")
    version = runtime.RUNTIME_ID.split("-")[1]
    if f'#define LLDB_VERSION_STRING "{version}"' not in (build / "include/lldb/Version/Version.inc").read_text():
        raise RuntimeError("wrong LLDB SDK")
    stage = root / "stage"
    shutil.copytree(
        source,
        stage,
        symlinks=True,
        ignore=shutil.ignore_patterns("liblldbPluginScriptInterpreterPython*", "python*", "lldb-argdumper"),
    )
    library = stage / "lib" / name
    if native_build:
        library.unlink()
        runtime.relocated_library(build / original, library)
    if include_clang_notice:
        # The original Python staging has LLVM and LLDB notices, not Clang's distinct license.
        clang_notice = stage / "licenses/clang/LICENSE.TXT"
        clang_notice.parent.mkdir(exist_ok=True)
        shutil.copyfile(Path(sdk).parent / "clang/LICENSE.TXT", clang_notice)
    binary = stage / "bin/worker"
    command(
        "xcrun",
        "clang++",
        "-arch",
        WORKER_ARCH,
        "-std=c++20",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-Os",
        "-I",
        build / "include",
        "-I",
        Path(sdk) / "include",
        f'-DPINNED_LLDB_VERSION="{version}"',
        worker_source,
        library,
        *extra_flags,
        "-Wl,-rpath,@executable_path/../lib",
        "-o",
        binary,
    )
    command("codesign", "-f", "-s", "-", "--timestamp=none", binary)
    identities = {file.relative_to(stage): digest(file) for file in [binary, *(stage / "lib").glob("*.dylib")]}
    archive = root / "worker.zip"
    command("ditto", "-c", "-k", stage, archive)
    shutil.rmtree(stage)
    moved = root / "extracted elsewhere"
    command("ditto", "-x", "-k", archive, moved)
    worker = moved / "bin/worker"
    library = moved / "lib" / name
    check_rejections(root, worker, library)
    loader = "PythonRuntimeLoader" in output("nm", "-j", library)
    if native_build and loader:
        raise RuntimeError("rebuilt LLDB still contains PythonRuntimeLoader")
    for relative, sha in identities.items():
        path = moved / relative
        verify_artifact(path, sha)
        paths = re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.+) \(offset", output("otool", "-l", path))
        if any(p.startswith("/") for p in paths):
            raise RuntimeError(f"absolute RPATH: {path}")
        command("codesign", "--verify", "--strict", path)
        for line in output("otool", "-L", path).splitlines()[1:]:
            dep = line.strip().split(" (compatibility")[0]
            if not dep.startswith(("/System/Library/", "/usr/lib/", "@rpath/", "@loader_path/")):
                raise RuntimeError(f"unrelocated dependency: {dep}")
            if "python" in dep.lower():
                raise RuntimeError(f"Python dependency: {dep}")
        if any(symbol.split()[-1].startswith(("_Py", "__Py")) for symbol in output("nm", "-u", path).splitlines()):
            raise RuntimeError(f"unresolved CPython symbol: {path}")
    print(
        json.dumps(
            dict(
                runtime=runtime.RUNTIME_ID,
                lldbUUID=image_id(library),
                pythonRuntimeLoader=loader,
                lldbSHA256=digest(library),
                pythonDebuggerBytes=size(source),
                nativeDebuggerBytes=size(moved),
                nativeArchiveBytes=archive.stat().st_size,
                workerBytes=worker.stat().st_size,
            )
        ),
        flush=True,
    )
    return worker


def check_deployment(worker, minimum):
    """Check the moved worker and libraries, not the machine running the probe."""
    from verify_module_build import macos_build_version, version_components

    payload = worker.parents[1]
    images = [worker, *sorted((payload / "lib").glob("*.dylib"))]
    linked = {
        path.relative_to(payload).as_posix(): macos_build_version(path, WORKER_ARCH)
        for path in images
    }
    versions = {name: fields[0] for name, fields in linked.items()}
    incompatible = [name for name, value in versions.items() if version_components(value) > version_components(minimum)]
    print(json.dumps(dict(
        architecture=WORKER_ARCH, minimumMacOS=minimum, imageMinimumMacOS=versions, incompatibleImages=incompatible,
    )), flush=True)
    if incompatible:
        raise SystemExit(f"Debugger images require newer than macOS {minimum}: {', '.join(incompatible)}")
    return linked


def compiler_record(native_build):
    cache = native_build / "CMakeCache.txt"
    compiler = Path(output("xcrun", "--find", "clang++"))
    configured = re.search(r"^CMAKE_CXX_COMPILER:[^=]+=(.+)$", cache.read_text(), re.MULTILINE)
    if not configured or not compiler.samefile(configured[1]):
        raise ValueError("native LLDB and worker need the same C++ compiler")
    return dict(
        clangVersion=output("xcrun", "clang++", "--version").splitlines()[0],
        clangSHA256=digest(compiler),
        xcode=output("xcodebuild", "-version"),
        sdkBuild=output("xcrun", "--sdk", "macosx", "--show-sdk-build-version"),
        nativeCacheSHA256=digest(cache),
    )


def beats(path):
    if not path.exists():
        return []
    return [int(value) for value in path.read_bytes().split(b"\n")[:-1]]


def wait_for_beats(path, count):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        values = beats(path)
        if len(values) >= count:
            return values
        time.sleep(0.01)
    raise TimeoutError("heartbeat stopped")


def read(worker):
    if not select.select([worker.stdout], [], [], 30)[0]:
        raise TimeoutError("worker response")
    line = worker.stdout.readline()
    if not line:
        raise RuntimeError("worker died")
    return line.split()


def trial(directory, arch, kind, argv, env, expected, *, interrupt=False):
    ticks = directory / "ticks"
    ticks.unlink(missing_ok=True)
    start = time.monotonic()
    with subprocess.Popen(
        [*argv, arch], cwd=directory, env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE
    ) as worker:
        try:
            greeting = read(worker)
            ready = time.monotonic() - start
            if greeting not in (["ready", "0"], ["ready", "1"]):
                raise RuntimeError(greeting)
            if kind == "native" and greeting[1] != "0":
                raise RuntimeError("native worker mapped Python")
            wait_for_beats(ticks, 6)
            rows = []
            for uuid in (expected, expected, "wrong-uuid"):
                index = len(beats(ticks)) - 1
                sent = time.monotonic()
                worker.stdin.write(uuid + "\n")
                worker.stdin.flush()
                status, attach, modules, rss = read(worker)
                duration = time.monotonic() - sent
                if status != ("released" if uuid == expected else "incompatible"):
                    raise RuntimeError(status)
                values = wait_for_beats(ticks, len(beats(ticks)) + 6)[index:]
                gap = max(b - a for a, b in zip(values, values[1:]))
                rows.append(
                    dict(
                        status=status,
                        modules=int(modules),
                        rss=int(rss),
                        attach=float(attach),
                        roundtrip=duration,
                        maxGap=gap / 1e9,
                    )
                )
            if interrupt:
                worker.kill()
                if worker.wait(timeout=10) >= 0:
                    raise RuntimeError("expected a terminated worker")
                print(json.dumps(dict(arch=arch, interruptedAfterRelease=True)), flush=True)
                return
            end = time.monotonic()
            worker.stdin.close()
            if worker.wait(timeout=10) != 0:
                raise RuntimeError("shutdown failed")
            print(
                json.dumps(
                    dict(
                        arch=arch,
                        kind=kind,
                        pythonMapped=greeting[1] == "1",
                        ready=ready,
                        shutdown=time.monotonic() - end,
                        cold=rows[0],
                        warm=rows[1],
                        mismatch=rows[2],
                    )
                ),
                flush=True,
            )
        finally:
            if worker.poll() is None:
                worker.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("build", type=Path)
    parser.add_argument("--native-build", type=Path, help="Second build of the same sources with Python disabled")
    parser.add_argument("--samples", type=int, default=3)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check-deployment", action="store_true", help="Check the moved native payload without running it")
    mode.add_argument("--survival", action="store_true", help="Check same-target recovery across a worker exit")
    parser.add_argument("--export-candidate", type=Path, help="Keep the checked ZIP and its receipt in a new directory")
    parser.add_argument("--source-archives", type=Path, help="Directory containing the pinned source archives")
    args = parser.parse_args()
    if args.export_candidate or args.source_archives:
        if not (args.check_deployment and args.export_candidate and args.source_archives):
            parser.error("export requires --check-deployment, --export-candidate and --source-archives together")
    if args.check_deployment and not args.native_build:
        parser.error("deployment verification needs the Python-disabled build")
    if args.survival and not args.native_build:
        parser.error("the survival journey needs the Python-disabled build")
    if args.samples < 1:
        parser.error("at least one sample is required")
    command("codesign", "--verify", "--deep", "--strict", args.app)
    python = args.app.resolve() / "Contents/Resources/Python" / WORKER_ARCH
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch).resolve()
        if args.check_deployment:
            from module_support import load_product_declaration

            minimum = load_product_declaration()["minimumMacOS"]
            if args.export_candidate:
                verified_inputs = candidate.inputs(args.source_archives)
                compiler = compiler_record(args.native_build)
            worker = prepare(
                root, args.build.resolve(), python, args.native_build,
                extra_flags=(f"-mmacosx-version-min={minimum}",), include_clang_notice=bool(args.export_candidate),
            )
            versions = check_deployment(worker, minimum)
            if args.export_candidate:
                selector = candidate.export_candidate(
                    args.export_candidate, root / "worker.zip", worker.parents[1],
                    verified_inputs, versions, compiler,
                )
                print(json.dumps(dict(receiptSHA256=selector)))
            return
        server = (
            Path(output("xcrun", "--find", "lldb")).resolve().parents[3]
            / "SharedFrameworks/LLDB.framework/Resources/debugserver"
        )
        env = dict(
            PATH="/usr/bin:/bin",
            HOME=str(root),
            CFFIXED_USER_HOME=str(root),
            TMPDIR=str(root),
            LLDB_DEBUGSERVER_PATH=str(server),
        )
        worker = prepare(root, args.build.resolve(), python, args.native_build)
        routes = [
            ("native" if args.native_build else "cpp-control", [worker]),
            (
                "python",
                [
                    python / "bin/python3",
                    "-I",
                    "-B",
                    HERE / "baseline.py",
                    python / runtime.APP_DIR / runtime.PYTHON_ABI,
                ],
            ),
        ]
        entitlement = root / "fixture.plist"
        entitlement.write_bytes(plistlib.dumps({"com.apple.security.get-task-allow": True}))
        for arch in ("arm64", "x86_64"):
            directory = root / arch
            directory.mkdir()
            fixture = directory / "heartbeat"
            command(
                "xcrun",
                "clang",
                "-arch",
                arch,
                "-framework",
                "Cocoa",
                "-framework",
                "Metal",
                "-framework",
                "AudioToolbox",
                "-framework",
                "QuartzCore",
                HERE / "heartbeat.c",
                "-o",
                fixture,
            )
            command("codesign", "-f", "-s", "-", "--timestamp=none", "--entitlements", entitlement, fixture)
            expected = image_id(fixture)
            if args.survival:
                command("codesign", "--verify", "--strict", fixture)
                subprocess.run(
                    [
                        python / "bin/python3",
                        "-I",
                        "-B",
                        HERE / "survival.py",
                        python / runtime.APP_DIR / runtime.PYTHON_ABI,
                        worker,
                        arch,
                        expected,
                    ],
                    cwd=directory,
                    env=env,
                    check=True,
                    timeout=90,
                )
                continue
            # A lost idle native worker must not take down the supervisor. Restart on
            # fresh processes and run the original binding in alternating order.
            trial(directory, arch, routes[0][0], [worker], env, expected, interrupt=True)
            for i in range(args.samples):
                for kind, argv in routes if i % 2 == 0 else reversed(routes):
                    trial(directory, arch, kind, argv, env, expected)


if __name__ == "__main__":
    main()
