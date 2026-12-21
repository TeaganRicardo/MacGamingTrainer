"""Exercise native Worker caching and explicit Swift compiler compatibility."""

import concurrent.futures
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

import build_swift_worker
import swift_test_toolchain
from swiftpm_worker_build import WORKER_SCRATCH_ENV, build_swiftpm_worker


MGT_PLATFORM = "both"
GAME = "cache_fixture"
WORKER = Path("Modules") / GAME / "worker"
PRODUCT = f"{GAME}-worker"
PACKAGE = """
// swift-tools-version: 6.1
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let config = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: root.appendingPathComponent("app.json")))
let useAlternate = config["alternate"] ?? false
let env = ProcessInfo.processInfo.environment
precondition(env["MGT_SWIFTPM_MODULES"] == "cache_fixture")
let selected = try JSONDecoder().decode([String: [String]].self, from: Data(env["MGT_SWIFTPM_SOURCES"]!.utf8))
let workerSource = "Modules/cache_fixture/worker"
#if os(macOS)
let nativeSource = "Native/CommandMailbox"
#else
let nativeSource = "Native/LinuxWorker"
#endif
let package = Package(
    name: "WorkerCacheFixture", platforms: [.macOS(.v13)],
    products: [.executable(name: "cache_fixture-worker", targets: ["CacheFixtureWorker"])],
    targets: [
        .systemLibrary(name: "CacheNative", path: nativeSource),
        .executableTarget(name: "CacheFixtureWorker", dependencies: ["CacheNative"], path: workerSource,
                          sources: selected[workerSource],
                          swiftSettings: useAlternate ? [.define("ALTERNATE")] : []),
    ]
)
""".lstrip()
HARNESS = """
import CacheNative

#if DEBUG
let configuration = "debug"
#else
let configuration = "release"
#endif
#if ALTERNATE
let variant = "alternate"
#else
let variant = "ordinary"
#endif

print(configuration, variant, swiftValue, CACHE_NATIVE_VALUE)
"""


class SwiftPMWorkerBuildTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.project = self.root / "project"
        self.worker = self.project / WORKER
        self.worker.mkdir(parents=True)
        (self.project / "Package.swift").write_text(PACKAGE)
        self.declaration = self.project / "app.json"
        self.declaration.write_text(json.dumps({"alternate": False}))
        (self.worker / "main.swift").write_text(HARNESS)
        self.source = self.worker / "Value.swift"
        self.source.write_text("let swiftValue = 1\n")
        native = self.project / ("Native/CommandMailbox" if sys.platform == "darwin" else "Native/LinuxWorker")
        native.mkdir(parents=True)
        (native / "module.modulemap").write_text('module CacheNative { header "CacheNative.h" export * }')
        self.header = native / "CacheNative.h"
        self.header.write_text("#define CACHE_NATIVE_VALUE 1\n")
        env = mock.patch.dict(os.environ, {WORKER_SCRATCH_ENV: str(self.root / "scratch")})
        env.start()
        self.addCleanup(env.stop)

    def build(self, name, *, optimize=False):
        output = self.root / name
        build_swiftpm_worker(self.project, WORKER, GAME, output, optimize=optimize)
        return output

    def read(self, output):
        return subprocess.check_output([output], text=True).strip()

    def product(self, mode="debug"):
        return self.root / "scratch" / GAME / mode / PRODUCT

    def test_warm_reuse_and_inputs_change_the_worker(self):
        first = self.build("first")
        artifact = self.product()
        initial = artifact.stat()
        self.assertEqual(self.read(first), "debug ordinary 1 1")
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            again, another = pool.map(self.build, ("again", "another"))
        self.assertEqual(artifact.stat().st_ino, initial.st_ino)
        self.assertEqual(artifact.stat().st_mtime_ns, initial.st_mtime_ns)
        self.assertEqual(again.read_bytes(), first.read_bytes())
        self.assertEqual(another.read_bytes(), first.read_bytes())

        self.source.write_text("let swiftValue = 2\n")
        self.assertEqual(self.read(self.build("source-edit")), "debug ordinary 2 1")
        self.header.write_text("#define CACHE_NATIVE_VALUE 4\n")
        header_edit = self.build("header-edit")
        clean = self.root / "header-oracle"
        build_swiftpm_worker(self.project, WORKER, GAME, clean, optimize=False,
                             scratch=self.root / "clean-header-scratch")
        self.assertEqual(self.read(header_edit), "debug ordinary 2 4")
        self.assertEqual(self.read(header_edit), self.read(clean))
        self.declaration.write_text(json.dumps({"alternate": True}))
        self.assertEqual(self.read(self.build("manifest-input")), "debug alternate 2 4")
        self.assertEqual(self.read(self.build("optimized", optimize=True)), "release alternate 2 4")
        self.assertTrue(self.product("release").is_file())
        self.assertEqual(self.read(first), "debug ordinary 1 1")

    def test_missing_product_relinks_and_failed_compile_does_not_publish(self):
        previous = self.build("current").read_bytes()
        self.product().unlink()
        output = self.build("current")
        self.assertEqual(output.read_bytes(), previous)
        self.assertTrue(self.product().is_file())
        self.source.write_text("let swiftValue: Int = invalidFixtureValue\n")
        with self.assertRaises(subprocess.CalledProcessError):
            self.build("current")
        self.assertEqual(output.read_bytes(), previous)
        failed = self.root / "not-published"
        self.assertFalse(failed.exists())
        with self.assertRaises(subprocess.CalledProcessError):
            self.build(failed.name)
        self.assertFalse(failed.exists())
        self.source.write_text("let swiftValue = 3\n")
        self.assertEqual(self.read(self.build("current")), "debug ordinary 3 1")


class SwiftWorkerRouteTests(unittest.TestCase):
    def test_default_routes_to_the_indexed_worker_product(self):
        output = Path("fixture-worker")
        manifest = mock.Mock(module_directory="Modules/fixture")
        with (
            mock.patch.object(build_swift_worker, "load_manifest", return_value=manifest),
            mock.patch.object(build_swift_worker, "build_swiftpm_worker") as native,
            mock.patch.object(build_swift_worker, "worker_inputs") as direct,
        ):
            build_swift_worker.build_worker("fixture", output)
        native.assert_called_once_with(build_swift_worker.ROOT, Path("Modules/fixture/worker"), "fixture", output,
                                       optimize=True)
        direct.assert_not_called()

    def test_module_only_export_keeps_the_documented_cli(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "Fixture.swift"
            source.write_text("fixture")
            output = root / "worker"
            with (
                mock.patch.object(build_swift_worker, "ROOT", root),
                mock.patch.object(build_swift_worker, "worker_inputs", return_value=([source], "binding")),
                mock.patch.object(build_swift_worker, "build_swiftpm_worker") as native,
                mock.patch.object(build_swift_worker.subprocess, "run") as direct,
            ):
                build_swift_worker.build_worker("fixture", output)
                native.assert_not_called()
                self.assertEqual(direct.call_args.args[0][0], "swiftc")
                self.assertIn("-O", direct.call_args.args[0])
                self.assertIn(output, direct.call_args.args[0])
                (root / "app.json").touch()
                direct.reset_mock()
                with mock.patch.object(build_swift_worker, "load_manifest",
                                       return_value=mock.Mock(module_directory="Modules/fixture")):
                    # A failed package build is never retried through swiftc.
                    native.side_effect = subprocess.CalledProcessError(1, ["swift", "build"])
                    with self.assertRaises(subprocess.CalledProcessError):
                        build_swift_worker.build_worker("fixture", output)
                    direct.assert_not_called()

    def test_direct_flags_and_overrides_are_not_swiftpm_fallbacks(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "Fixture.swift"
            source.write_text("original")
            output = root / "worker"
            def verify(command, *, check):
                self.assertTrue(check)
                self.assertEqual(command[0], "explicit-swiftc")
                self.assertIn("-typecheck", command)
                self.assertIn("arm64-apple-macosx26.0", command)
                self.assertNotIn("-o", command)
                self.assertEqual(Path(command[-2]).read_text(), "variant")
                self.assertEqual(Path(command[-1]).read_text(), "selected binding")
            with (
                mock.patch.object(build_swift_worker, "worker_inputs", return_value=([source], "selected binding")),
                mock.patch.object(build_swift_worker, "build_swiftpm_worker") as native,
                mock.patch.object(build_swift_worker.subprocess, "run", side_effect=verify) as direct,
            ):
                build_swift_worker.build_worker(
                    "fixture", output, typecheck=True, compiler="explicit-swiftc",
                    target="arm64-apple-macosx26.0", source_overrides={source.name: "variant"},
                )
                with self.assertRaisesRegex(ValueError, "Expected one worker source"):
                    build_swift_worker.build_worker("fixture", output, source_overrides={"absent.swift": "variant"})
            native.assert_not_called()
            direct.assert_called_once()
            self.assertEqual(source.read_text(), "original")
            self.assertFalse(output.exists())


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
