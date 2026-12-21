"""Exercise the App build cache without needing an Apple SDK."""

import concurrent.futures
import contextlib
import io
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

import build_swift_worker
import swift_test_toolchain
from swift_build_cache import CACHE_DIR_ENV, KEY_FILE, compile_executable, restore_or_compile, toolchain_identity

HELPER = ROOT / "Tools/swift_build_cache.py"
FAKE_COMPILER = """
import os
from pathlib import Path
import sys

args = sys.argv
module = Path(args[args.index("-emit-module-path") + 1])
with open(os.environ["COMPILE_LOG"], "a") as journal:
    journal.write(module.stem + "\\n")
module.write_bytes(b"compiled module")
if os.environ.get("FAIL_COMPILE"):
    sys.exit(42)
module.with_suffix(".swiftdoc").write_bytes(b"compiled docs")
module.with_suffix(".swiftsourceinfo").write_bytes(b"compiled source info")
if "-o" in args:
    Path(args[args.index("-o") + 1]).write_bytes(b"compiled library")
"""

FAKE_LINKER = """
import os
from pathlib import Path
import sys

binary = Path(sys.argv[sys.argv.index("-o") + 1])
with open(os.environ["COMPILE_LOG"], "a") as journal:
    journal.write(binary.name + "\\n")
binary.write_bytes(Path(sys.argv[-1]).read_bytes())
"""


class SwiftBuildCacheTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.cache = self.root / "cache"
        self.journal = self.root / "journal"
        self.compiler = self.root / "swiftc.py"
        self.compiler.write_text(FAKE_COMPILER, encoding="utf-8")
        self.repo_source = self.root / "Core.swift"
        self.repo_source.write_text("let core = 1\n", encoding="utf-8")
        self.env = dict(
            os.environ,
            MGT_BUILD_SWIFT_CACHE_DIR=str(self.cache),
            MGT_SWIFT_BUILD_COMPILER_VERSION="swift-version-a",
            MGT_SWIFT_BUILD_SDK_VERSION="sdk-version-a",
            COMPILE_LOG=str(self.journal),
        )

    def compile(
        self, run, *, name="Core", mode="optimized", jobs="8", generated_value="1",
        dependencies=(), arch="arm64", minimum="26.0", package="Package", extra=(),
        sdk="/example/SDK", source=None, env=None, check=True,
    ):
        generated = self.root / run / "generated"
        generated.mkdir(parents=True)
        binding = generated / "Binding.swift"
        binding.write_text(f"let binding = {generated_value}\n", encoding="utf-8")
        output = self.root / run / name
        output.mkdir()
        flags = [
            "-j", jobs, "-sdk", sdk, "-target", f"{arch}-apple-macosx{minimum}",
            "-package-name", package, "-module-name", name, *extra,
            "-emit-module", "-emit-module-path", str(output / f"{name}.swiftmodule"),
        ]
        if mode == "optimized":
            flags += ["-O", "-emit-library", "-static", "-o", str(output / f"lib{name}.a")]
        for dependency in dependencies:
            flags += ["-I", str(dependency)]
        result = subprocess.run(
            [sys.executable, str(HELPER), name, mode, str(output), str(generated), "2",
             sys.executable, str(self.compiler), *flags, str(source or self.repo_source), str(binding)],
            env=self.env if env is None else env, text=True, capture_output=True, check=check,
        )
        return result, output

    def test_key_includes_sources_target_toolchain_and_flags(self):
        _, original = self.compile("original")
        reused, restored = self.compile("reused", jobs="2")
        self.assertIn(" hit ", reused.stdout)
        self.assertEqual((original / KEY_FILE).read_bytes(), (restored / KEY_FILE).read_bytes())
        self.assertEqual(self.journal.read_text().splitlines(), ["Core"])

        other_source = self.root / "Copied.swift"
        other_source.write_bytes(self.repo_source.read_bytes())
        variations = [
            {"source": other_source},
            {"generated_value": "2"},
            {"mode": "typecheck"},
            {"arch": "x86_64"},
            {"minimum": "27.0"},
            {"package": "OtherPackage"},
            {"extra": ["-warnings-as-errors"]},
            {"sdk": "/different/SDK"},
        ]
        for variable in ("MGT_SWIFT_BUILD_COMPILER_VERSION", "MGT_SWIFT_BUILD_SDK_VERSION", "DEVELOPER_DIR"):
            variations.append({"env": dict(self.env, **{variable: "/different/value"})})
        for index, variation in enumerate(variations):
            with self.subTest(variation=tuple(variation)):
                result, _ = self.compile(f"variation-{index}", **variation)
                self.assertIn(" miss ", result.stdout)
        self.repo_source.write_text("let core = 2\n", encoding="utf-8")
        result, _ = self.compile("source-edit")
        self.assertIn(" miss ", result.stdout)

    def test_dependency_key_propagates(self):
        _, core = self.compile("core")
        self.compile("game", name="Game", dependencies=(core,))
        _, same_core = self.compile("same-core")
        result, _ = self.compile("same-game", name="Game", dependencies=(same_core,))
        self.assertIn(" hit ", result.stdout)

        _, changed_core = self.compile("changed-core", generated_value="2")
        result, _ = self.compile("changed-game", name="Game", dependencies=(changed_core,))
        self.assertIn(" miss ", result.stdout)

    def test_missing_and_corrupted_artifacts_are_rebuilt(self):
        _, output = self.compile("original")
        entry = self.cache / (output / KEY_FILE).read_text().strip()
        (entry / "libCore.a").unlink()
        result, _ = self.compile("missing")
        self.assertIn(" miss ", result.stdout)
        (entry / "Core.swiftdoc").write_bytes(b"corrupt")
        result, restored = self.compile("corrupt")
        self.assertIn(" miss ", result.stdout)
        self.assertEqual((restored / "Core.swiftdoc").read_bytes(), b"compiled docs")
        (entry / "manifest.json").write_bytes(b"\xff")
        result, _ = self.compile("bad-manifest")
        self.assertIn(" miss ", result.stdout)
        result, _ = self.compile("recovered")
        self.assertIn(" hit ", result.stdout)

    def test_failed_and_concurrent_builds(self):
        failed, output = self.compile("failed", env=dict(self.env, FAIL_COMPILE="1"), check=False)
        self.assertEqual(failed.returncode, 42)
        self.assertFalse((output / KEY_FILE).exists())
        self.assertEqual({path.name for path in self.cache.iterdir()}, {".locks"})

        with concurrent.futures.ThreadPoolExecutor(2) as executor:
            first = executor.submit(self.compile, "parallel-a")
            second = executor.submit(self.compile, "parallel-b")
            results = [first.result()[0].stdout, second.result()[0].stdout]
        self.assertEqual(sum(" miss " in line for line in results), 1)
        self.assertEqual(sum(" hit " in line for line in results), 1)
        self.assertEqual(self.journal.read_text().splitlines(), ["Core", "Core"])

    def test_worker_threads_emit_complete_cache_status_lines(self):
        class CollisionDetectingLog(io.StringIO):
            def __init__(self):
                super().__init__()
                self.active = threading.Lock()

            def write(self, value):
                if not self.active.acquire(blocking=False):
                    raise AssertionError("simultaneous write to the cache-status log")
                try:
                    time.sleep(0.02)
                    return super().write(value)
                finally:
                    self.active.release()

        ready = threading.Barrier(2, timeout=5)

        def compile_one(label):
            output = self.root / label
            output.mkdir()

            def fake_compile():
                (output / "executable").write_bytes(label.encode())
                ready.wait()

            restore_or_compile(self.cache, output, "executable", "executable", lambda: label,
                               fake_compile, log_name=label)

        log = CollisionDetectingLog()
        with contextlib.redirect_stdout(log), concurrent.futures.ThreadPoolExecutor(2) as executor:
            list(executor.map(compile_one, ("first", "second")))
        self.assertEqual(sorted(log.getvalue().splitlines()), [
            "MGT_SWIFT_BUILD_CACHE miss mode=executable module=first",
            "MGT_SWIFT_BUILD_CACHE miss mode=executable module=second",
        ])

    def test_diagnostic_executable_promotion_requires_exact_verified_bytes(self):
        linker = self.root / "linker.py"
        linker.write_text(FAKE_LINKER, encoding="utf-8")
        header = self.root / "Native.h"
        header.write_text("int native(void);\n", encoding="utf-8")
        diagnostic = self.root / "diagnostic"

        def link(run, destination, *, fallback=None, source="baseline", flags=("-O",), sdk="sdk-version-a"):
            generated = self.root / run
            generated.mkdir()
            (generated / "Binding.swift").write_text(source, encoding="utf-8")
            output = generated / "worker.arm64"
            with mock.patch.dict(os.environ, self.env, MGT_SWIFT_BUILD_SDK_VERSION=sdk), contextlib.redirect_stdout(io.StringIO()) as log:
                compile_executable(
                    destination, output, toolchain_identity(sys.executable, "/example/SDK"),
                    [sys.executable, str(linker), *flags], ["Binding.swift"], [str(header)], generated,
                    fallback_cache=fallback,
                )
            self.assertEqual(output.read_text(), source)
            return log.getvalue()

        self.assertIn(" miss ", link("seed-diagnostic", diagnostic))
        artifact, = (p for p in diagnostic.iterdir() if p.name != ".locks")
        before = artifact.stat().st_mtime_ns
        self.assertIn("source=main-diagnostic", link("promote", self.cache, fallback=diagnostic))
        self.assertEqual(artifact.stat().st_mtime_ns, before)
        self.assertEqual((self.cache / artifact.name / "executable").read_bytes(), b"baseline")
        self.assertNotIn("source=main-diagnostic", link("subsequent", self.cache))
        self.assertEqual(self.journal.read_text().splitlines(), ["executable"])

        for name, kwargs in (
            ("different-source", {"source": "new source"}),
            ("different-flags", {"flags": ("-Onone",)}),
            ("different-sdk", {"sdk": "sdk-version-b"}),
        ):
            self.assertIn(" miss ", link(name, self.root / (name + "-cache"), fallback=diagnostic, **kwargs))
        manifest = artifact / "manifest.json"
        valid = manifest.read_bytes()
        doc = json.loads(valid)
        doc["key"] = "0" * 64
        manifest.write_text(json.dumps(doc), encoding="utf-8")
        self.assertIn(" miss ", link("wrong-manifest-key", self.root / "wrong-key-cache", fallback=diagnostic))
        manifest.write_bytes(valid)
        (artifact / "executable").write_bytes(b"corrupted")
        self.assertIn(" miss ", link("corrupt-bin", self.root / "corrupt-bin-cache", fallback=diagnostic))
        (artifact / "executable").write_bytes(b"baseline")
        symlink = self.root / "untrusted-symlink"
        symlink.symlink_to(diagnostic, target_is_directory=True)
        self.assertIn(" miss ", link("symlinked-cache", self.root / "symlinked-cache-output", fallback=symlink))

    def test_executable_is_reused_until_an_input_changes(self):
        linker = self.root / "linker.py"
        linker.write_text(FAKE_LINKER, encoding="utf-8")
        header = self.root / "Native.h"
        header.write_text("int native(void);\n", encoding="utf-8")

        def link(run, *, binding="1", flags=("-O",), sdk="sdk-version-a"):
            generated = self.root / run
            generated.mkdir()
            (generated / "Binding.swift").write_text(f"let binding = {binding}\n", encoding="utf-8")
            output = generated / "worker.arm64"
            environment = mock.patch.dict(os.environ, self.env, MGT_SWIFT_BUILD_SDK_VERSION=sdk)
            with environment, contextlib.redirect_stdout(io.StringIO()):
                compile_executable(
                    self.cache, output, toolchain_identity(sys.executable, "/example/SDK"),
                    [sys.executable, str(linker), *flags],
                    [str(self.repo_source), "Binding.swift"], [str(header)], generated,
                )
            return output, len(self.journal.read_text().splitlines())

        original, count = link("original")
        self.assertEqual(count, 1)
        reused, count = link("reused")
        self.assertEqual(count, 1)
        self.assertEqual(reused.read_bytes(), original.read_bytes())
        self.assertTrue(os.access(reused, os.X_OK))

        self.assertEqual(link("binding", binding="2")[1], 2)
        self.assertEqual(link("flags", flags=("-Onone",))[1], 3)
        self.assertEqual(link("sdk", sdk="sdk-version-b")[1], 4)
        self.repo_source.write_text("let core = 2\n", encoding="utf-8")
        self.assertEqual(link("source")[1], 5)
        header.write_text("int native(int);\n", encoding="utf-8")
        self.assertEqual(link("header")[1], 6)
        self.assertEqual(link("unchanged")[1], 6)

    def test_executable_reuses_cache_across_output_names(self):
        linker = self.root / "linker.py"
        linker.write_text(FAKE_LINKER, encoding="utf-8")
        header = self.root / "Native.h"
        header.write_text("int native(void);\n", encoding="utf-8")

        def link(run, output_name):
            generated = self.root / run
            generated.mkdir()
            (generated / "Binding.swift").write_text("let binding = 1\n", encoding="utf-8")
            output = generated / output_name
            stdout = io.StringIO()
            with mock.patch.dict(os.environ, self.env), contextlib.redirect_stdout(stdout):
                compile_executable(
                    self.cache, output, toolchain_identity(sys.executable, "/example/SDK"),
                    [sys.executable, str(linker), "-O"],
                    [str(self.repo_source), "Binding.swift"], [str(header)], generated,
                )
            return output, stdout.getvalue(), len(self.journal.read_text().splitlines())

        first, first_out, first_count = link("run-a", "example-worker-unsigned")
        second, second_out, second_count = link("run-b", "worker")
        self.assertIn(" miss ", first_out)
        self.assertIn("module=example-worker-unsigned", first_out)
        self.assertIn(" hit ", second_out)
        self.assertIn("module=worker", second_out)
        self.assertEqual((first_count, second_count), (1, 1))
        self.assertEqual(second.read_bytes(), first.read_bytes())

    def test_worker_source_overrides_share_cache_and_validate_names(self):
        native = self.root / "Native"
        native.mkdir()
        (native / "module.modulemap").write_text("module Native {}\n", encoding="utf-8")
        compiler = self.root / "swiftc"
        compiler.write_text(f"#!{sys.executable}\n{FAKE_LINKER}", encoding="utf-8")
        compiler.chmod(0o755)

        def build(output_name, overrides):
            stdout = io.StringIO()
            with (
                mock.patch.dict(os.environ, self.env, SDKROOT="/example/SDK"),
                mock.patch.multiple(build_swift_worker, ROOT=self.root, NATIVE_ROOT=native),
                mock.patch.object(build_swift_worker, "worker_inputs", lambda _: ([self.repo_source], "binding")),
                contextlib.redirect_stdout(stdout),
            ):
                build_swift_worker.build_worker(
                    "example", self.root / output_name, compiler=str(compiler),
                    cache=self.cache, source_overrides=overrides,
                )
            return stdout.getvalue(), len(self.journal.read_text().splitlines())

        first_out, first_count = build("unavailable", {"Core.swift": "let core = 10\n"})
        second_out, second_count = build("unavailable-copy", {"Core.swift": "let core = 10\n"})
        changed_out, changed_count = build("variant", {"Core.swift": "let core = 20\n"})
        self.assertIn(" miss ", first_out)
        self.assertIn(" hit ", second_out)
        self.assertIn(" miss ", changed_out)
        self.assertEqual((first_count, second_count, changed_count), (1, 1, 2))
        with self.assertRaises(ValueError):
            build("invalid", {"Missing.swift": "let missing = 1\n"})

    def test_worker_is_rebuilt_when_an_imported_header_changes(self):
        native = self.root / "Native"
        client = native / "SwiftClient"
        client.mkdir(parents=True)
        # Like MailboxClient.h, the imported header includes one from the parent directory.
        (client / "Client.h").write_text('#include "../Protocol.h"\n', encoding="utf-8")
        (client / "module.modulemap").write_text('module Client { header "Client.h" }\n', encoding="utf-8")
        protocol = native / "Protocol.h"
        protocol.write_text("#define PROTOCOL 1\n", encoding="utf-8")
        compiler = self.root / "swiftc"
        compiler.write_text(f"#!{sys.executable}\n{FAKE_LINKER}", encoding="utf-8")
        compiler.chmod(0o755)

        def build(run):
            with (
                mock.patch.dict(os.environ, self.env, SDKROOT="/example/SDK"),
                mock.patch.multiple(build_swift_worker, ROOT=self.root, NATIVE_ROOT=native),
                mock.patch.object(build_swift_worker, "worker_inputs", lambda _: ([self.repo_source], "binding")),
                contextlib.redirect_stdout(io.StringIO()),
            ):
                build_swift_worker.build_worker("example", self.root / run, compiler=str(compiler), cache=self.cache)
            return len(self.journal.read_text().splitlines())

        self.assertEqual(build("worker"), 1)
        self.assertEqual(build("worker"), 1)
        for count, header in enumerate((protocol, client / "Client.h", client / "module.modulemap"), start=2):
            with self.subTest(header=header.name):
                header.write_text(header.read_text() + "// changed\n", encoding="utf-8")
                self.assertEqual(build("worker"), count)

    def test_worker_cli_reuses_ci_test_cache_without_enabling_release_cache(self):
        swiftc = self.root / "swiftc"
        swiftc.write_text(f"#!{sys.executable}\n{FAKE_LINKER}", encoding="utf-8")
        swiftc.chmod(0o755)
        env = dict(self.env, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}",
                   MGT_SWIFT_TEST_WORKER_CACHE_DIR=str(self.cache),
                   MGT_SWIFT_TEST_WORKER_SDK="/example/MacOSX.sdk")
        env.pop("SDKROOT", None)
        env.pop(CACHE_DIR_ENV, None)
        from module_inventory import discover_module_ids
        game = discover_module_ids(ROOT)[0]

        def build(directory, *flags):
            destination = self.root / directory / "worker"
            destination.parent.mkdir()
            result = subprocess.run([sys.executable, ROOT / "Tools/build_swift_worker.py", game,
                                     "--output", destination, *flags],
                                    cwd=ROOT, env=env, text=True, capture_output=True, check=True)
            return result.stdout, destination.read_bytes()

        cold, original = build("cold")
        self.assertIn(" miss ", cold)
        warm, restored = build("warm")
        self.assertIn(" hit ", warm)
        self.assertEqual(restored, original)
        self.assertEqual(len(self.journal.read_text().splitlines()), 1)
        # An explicit packaging target does not implicitly consume the test cache.
        output, _ = build("packaged", "--target", "arm64-apple-macosx26.0")
        self.assertNotIn("MGT_SWIFT_BUILD_CACHE", output)
        self.assertEqual(len(self.journal.read_text().splitlines()), 2)

    def test_unset_cache_runs_compiler_without_creating_entries(self):
        env = dict(self.env)
        del env[CACHE_DIR_ENV]
        result, output = self.compile("uncached", env=env)
        self.assertEqual(result.stdout, "")
        self.assertTrue((output / "Core.swiftmodule").is_file())
        self.assertFalse((output / KEY_FILE).exists())
        self.assertFalse(self.cache.exists())


class SwiftTestJobToolchainTest(unittest.TestCase):
    def test_reuse_is_limited_to_the_same_hosted_compiler_context(self):
        compiler = "/toolchains/swiftc"
        base = {"SDKROOT": "/sdk", "DEVELOPER_DIR": "/xcode", "PATH": "/toolchains"}
        identity = {"resolved_swiftc": str(Path(compiler).resolve()), "arch": platform.machine()}
        with (
            mock.patch.dict(os.environ, base, clear=True),
            mock.patch.object(swift_test_toolchain, "resolve_swiftc", return_value=compiler),
            mock.patch.object(swift_test_toolchain, "_probe_toolchain_cached", return_value=identity) as probe,
        ):
            snapshot = swift_test_toolchain.job_toolchain_snapshot()
        probe.assert_called_once_with(compiler, "/sdk", "/xcode", "/toolchains")
        env = dict(base, **{swift_test_toolchain.JOB_TOOLCHAIN_ENV_VAR: json.dumps(snapshot)})

        with mock.patch.object(swift_test_toolchain, "_probe_toolchain_cached", return_value={}) as probe:
            self.assertEqual(swift_test_toolchain.probe_toolchain(compiler, environ=env), identity)
            probe.assert_not_called()
            for different in (
                dict(env, PATH="/other-toolchain"),
                dict(env, SDKROOT="/other-sdk"),
                dict(env, DEVELOPER_DIR="/other-xcode"),
            ):
                self.assertEqual(swift_test_toolchain.probe_toolchain(compiler, environ=different), {})
            self.assertEqual(swift_test_toolchain.probe_toolchain("/alternate/swiftc", environ=env), {})
            for key, value in (("resolved_swiftc", "/replaced/swiftc"), ("arch", "alternate")):
                changed_snapshot = dict(snapshot, identity={**identity, key: value})
                different = dict(base, **{swift_test_toolchain.JOB_TOOLCHAIN_ENV_VAR: json.dumps(changed_snapshot)})
                self.assertEqual(swift_test_toolchain.probe_toolchain(compiler, environ=different), {})
            self.assertEqual(probe.call_count, 6)


if __name__ == "__main__":
    unittest.main()
