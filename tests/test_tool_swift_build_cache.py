# mgt-test: both
"""Exercise native Worker caching and explicit Swift compiler compatibility."""

import concurrent.futures
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

import build_swift_worker
import swift_build
from build_support_fixture import compile_build_tool
from fixture_worker_build import WORKER_SCRATCH_ENV, build_fixture_worker


GAME = "reference_fixture"
WORKER = Path("Modules") / GAME / "worker"
PRODUCT = f"{GAME}-worker"
HARNESS = (ROOT / "tests/fixtures/worker_cache/main.swift").read_text(encoding="utf-8")


class BuildSupportBootstrapTests(unittest.TestCase):
    def test_native_tool_reuses_content_keyed_bootstrap(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            support = root / "Tools/BuildSupport"
            support.mkdir(parents=True)
            for name in ("run.sh", "compile.sh"):
                shutil.copy2(ROOT / "Tools/BuildSupport" / name, support / name)
            if sys.platform == "linux":
                shutil.copytree(ROOT / "Tools/BuildSupport/LinuxDigest", support / "LinuxDigest")
            shared = root / "Tools/Shared.swift"
            shared.write_text('let value = "first"\n')
            (support / "Shared.swift").symlink_to(shared)
            (support / "main.swift").write_text("print(value)\n")
            invocation = ["bash", str(support / "run.sh")]

            def tool_path():
                return Path(subprocess.check_output([*invocation, "--tool-path"], text=True).strip())

            def disposable_tool(name):
                with mock.patch("build_support_fixture.ROOT", root):
                    return compile_build_tool(root / name)

            first = tool_path()
            first_stat = first.stat()
            self.assertEqual(subprocess.check_output(invocation, text=True).strip(), "first")
            self.assertEqual(tool_path(), first)
            self.assertEqual(first.stat().st_ino, first_stat.st_ino)
            self.assertEqual(first.stat().st_mtime_ns, first_stat.st_mtime_ns)
            if sys.platform == "darwin":
                # The product driver sets SDKROOT. The fixture bootstrap may
                # leave it unset, but compile.sh explicitly selects macOS.
                sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
                with mock.patch.dict(os.environ, {"SDKROOT": sdk}):
                    explicit = tool_path()
                    del os.environ["SDKROOT"]
                    self.assertEqual(tool_path(), explicit)
                    self.assertEqual(explicit.stat().st_ino, first_stat.st_ino)
            first_copy = disposable_tool("first-copy")
            self.assertNotEqual(first_copy.stat().st_ino, first_stat.st_ino)
            self.assertEqual(first_copy.read_bytes(), first.read_bytes())

            shared_stat = shared.stat()
            shared.write_text('let value = "other"\n')
            os.utime(shared, ns=(shared_stat.st_atime_ns, shared_stat.st_mtime_ns))
            other = tool_path()
            self.assertNotEqual(other, first)
            self.assertEqual(subprocess.check_output(invocation, text=True).strip(), "other")
            other_copy = disposable_tool("other-copy")
            self.assertNotEqual(other_copy.stat().st_ino, other.stat().st_ino)
            self.assertEqual(other_copy.read_bytes(), other.read_bytes())
            self.assertEqual(subprocess.check_output([first_copy], text=True).strip(), "first")
            self.assertEqual(subprocess.check_output([other_copy], text=True).strip(), "other")

            shared.write_text("#error(\"bootstrap compile failed\")\n")
            failed = subprocess.run(invocation, text=True, capture_output=True)
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("bootstrap compile failed", failed.stderr)
            self.assertEqual(failed.stdout, "")
            self.assertEqual(subprocess.check_output([first], text=True).strip(), "first")
            self.assertEqual(subprocess.check_output([other], text=True).strip(), "other")

            shared.write_text('let value = "first"\n')
            self.assertEqual(tool_path(), first)
            self.assertEqual(first.stat().st_ino, first_stat.st_ino)

            # A real compiler sees the snapshot even if the original source
            # briefly changes and is restored before the final fingerprint.
            compile_script = support / "compile.sh"
            compile_script.write_text(
                compile_script.read_text().replace(
                    "exec ",
                    'cp "$MGT_LIVE_SOURCE" "$MGT_LIVE_SOURCE.saved"\n'
                    'trap \'mv "$MGT_LIVE_SOURCE.saved" "$MGT_LIVE_SOURCE"\' EXIT\n'
                    'printf \'let value = "transient"\\n\' > "$MGT_LIVE_SOURCE"\n',
                )
            )
            with mock.patch.dict(os.environ, {"MGT_LIVE_SOURCE": str(shared)}):
                snapshotted = tool_path()
                self.assertEqual(subprocess.check_output(invocation, text=True).strip(), "first")
            self.assertNotEqual(snapshotted, first)
            self.assertEqual(shared.read_text(), 'let value = "first"\n')


    @unittest.skipUnless(sys.platform == "linux", "Linux bootstrap C-module isolation")
    def test_native_tool_snapshot_does_not_duplicate_worker_include_modules(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            support = root / "Tools/BuildSupport"
            support.mkdir(parents=True)
            for name in ("run.sh", "compile.sh"):
                shutil.copy2(ROOT / "Tools/BuildSupport" / name, support / name)
            shutil.copytree(ROOT / "Tools/BuildSupport/LinuxDigest", support / "LinuxDigest")
            shutil.copytree(ROOT / "Native/LinuxWorker", root / "Native/LinuxWorker")
            header = support / "LinuxDigest/LinuxDigest.h"
            original = header.read_text()
            header.write_text(original + "#define MGT_DIGEST_PROBE 1\n")
            (support / "main.swift").write_text(
                "import MGTBuildSupportLinuxDigest\nprint(EVP_sha256() != nil, MGT_DIGEST_PROBE)\n"
            )
            # A Worker include path must not expose a second copy of its
            # modulemap while compiling the snapshotted build-tool sources.
            with mock.patch.dict(os.environ, CPATH=str(root / "Native")):
                invocation = ["bash", str(support / "run.sh")]
                self.assertEqual(subprocess.check_output(invocation, text=True).strip(), "true 1")
                self.assertEqual(subprocess.check_output(invocation, text=True).strip(), "true 1")
                stamp = header.stat()
                header.write_text(original + "#define MGT_DIGEST_PROBE 2\n")
                os.utime(header, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
                self.assertEqual(subprocess.check_output(invocation, text=True).strip(), "true 2")


class NativeWorkerRouteTests(unittest.TestCase):
    def test_standalone_dispatcher_preserves_distinct_routes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            tools = root / "Tools"
            support = tools / "BuildSupport"
            support.mkdir(parents=True)
            shutil.copy2(ROOT / "Tools/build_swift_worker.sh", tools)
            (support / "run.sh").write_text('printf "%s\\n" "$@"\n')
            (root / "Package.swift").touch()
            (root / "app.json").touch()
            output = str(root / "worker with spaces")

            def route(*options):
                result = subprocess.run(["bash", str(tools / "build_swift_worker.sh"), "fixture",
                                         "--output", output, *options], text=True, capture_output=True, check=True)
                return result.stdout.splitlines()

            self.assertEqual(route(), ["build-swift-worker", str(root), "fixture", output, "--compiler", "swiftc"])
            self.assertEqual(route("--debug"), [*route(), "--debug"])
            self.assertEqual(route("--target", "x86_64-apple-macosx26.0", "--typecheck", "--compiler", "explicit-swiftc"),
                             ["build-swift-worker", str(root), "fixture", output,
                              "--compiler", "explicit-swiftc", "--target", "x86_64-apple-macosx26.0", "--typecheck"])
            (root / "Package.swift").unlink()
            (root / "app.json").unlink()
            self.assertEqual(route(), ["build-swift-worker", str(root), "fixture", output, "--compiler", "swiftc"])


class FixtureWorkerBuildTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Only the read-only CLI is shared. Every project and Worker cache is private.
        tools = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tools.cleanup)
        cls.tool = compile_build_tool(Path(tools.name) / "tool")

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.project = self.root / "project"
        self.worker = self.project / WORKER
        module = self.worker.parent
        shutil.copytree(ROOT / "ContractFixtures/reference_module", module, ignore=shutil.ignore_patterns("worker"))
        self.worker.mkdir()
        for name in ("Info.plist", "app.json"):
            shutil.copy2(ROOT / name, self.project / name)
        # The cache contract needs a real manifest/command binding, not a full
        # backend. Keep this small on both runners; Reference journeys build the full one.
        for file in ("Runtime/TrainerJSON.swift", "Runtime/BackendWire.swift",
                     "Runtime/WorkbenchState.swift", "Runtime/TrainerTargetExecutable.swift", "Save/TrainerSaveRequest.swift"):
            path = self.project / "Sources/Core" / file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        (self.project / "Sources/Backend").mkdir()
        # A minimal cache-mechanics fixture; the actual Reference worker
        # exercises the real SDK sources separately.
        sdk_stubs = {
            "Sources/Core/Runtime/TrainerJSON.swift": "package enum TrainerJSON {}; package struct LosslessJSONScalars {}; package enum BackendDiagnostic {}",
            "Sources/Core/Runtime/TrainerTargetExecutable.swift": "package struct TrainerTargetExecutable {}",
            "Sources/Backend/State/BackendFiles.swift": "package enum BackendFiles { package static let offset = 0 }; package enum BackendStorageError: Error {}",
            "Sources/Backend/State/BackendLogTail.swift": "package class BackendLogTail<Event: Sendable> {}",
            "Sources/Backend/State/SteamBundleInstall.swift": "package struct SteamBundleInstall {}; package struct RegularFileIdentity {}; package struct ExecutableUUIDProof {}",
            "Sources/Backend/Mailbox/LuaLiteral.swift": "package enum LuaLiteral {}",
            "Sources/Backend/State/AtomicFilePublication.swift": "package enum AtomicFilePublication {}",
        }
        for relative, source in sdk_stubs.items():
            path = self.project / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(source + "\n")
        self.declaration = module / "module.json"
        self.configure_name("ordinary")
        (self.worker / "main.swift").write_text(HARNESS.replace("swiftValue, CACHE_NATIVE_VALUE", "swiftValue + BackendFiles.offset, CACHE_NATIVE_VALUE"))
        self.source = self.worker / "Value.swift"
        self.source.write_text("let swiftValue = 1\n")
        native = self.project / ("Native/CommandMailbox/SwiftClient" if sys.platform == "darwin" else "Native/LinuxWorker")
        native.mkdir(parents=True)
        (native / "module.modulemap").write_text('module CacheNative { header "CacheNative.h" export * }')
        self.header = native / "CacheNative.h"
        self.readback_header = None
        if sys.platform == "darwin":
            # The actual Swift client imports this shared receipt header via
            # the mailbox SDK's bridge. Stage the same cross-directory input
            # in the synthetic project, instead of weakening the cache key.
            bridge = "ProcessTimeWarpReceipt.h"
            shutil.copy2(ROOT / "Native/CommandMailbox" / bridge, native.parent / bridge)
            self.readback_header = self.project / "Native/ProcessTimeWarp/TimeWarpReadback.h"
            self.readback_header.parent.mkdir(parents=True)
            shutil.copy2(ROOT / "Native/ProcessTimeWarp/TimeWarpReadback.h", self.readback_header)
            with self.readback_header.open("a") as file:
                file.write("\n#define MGT_FIXTURE_READBACK_CHANGED 0\n")
        self.write_header(1)
        env = mock.patch.dict(os.environ, {WORKER_SCRATCH_ENV: str(self.root / "scratch"), "MGT_WORKER_SDK_CACHE_DIR": ""})
        env.start()
        self.addCleanup(env.stop)

    def write_header(self, value):
        if self.readback_header is not None:
            self.header.write_text(
                '#include "../ProcessTimeWarpReceipt.h"\n'
                '#if MGT_FIXTURE_READBACK_CHANGED\n'
                '#define CACHE_NATIVE_VALUE 7\n'
                '#else\n'
                f'#define CACHE_NATIVE_VALUE {value}\n'
                '#endif\n'
            )
        else:
            self.header.write_text(f"#define CACHE_NATIVE_VALUE {value}\n")

    def configure_name(self, name):
        manifest = json.loads(self.declaration.read_text())
        manifest["displayName"] = name
        self.declaration.write_text(json.dumps(manifest))

    def build(self, name, *, optimize=False, scratch=None):
        output = self.root / name
        build_fixture_worker(self.project, GAME, output, optimize=optimize, scratch=scratch)
        return output

    def read(self, output):
        return subprocess.check_output([output], text=True).strip()

    def product(self, mode="debug"):
        return self.root / "scratch" / GAME / mode / PRODUCT

    def test_contract_uses_the_worker_plan_through_a_checkout_alias(self):
        shutil.copytree(ROOT / "Sources/Backend", self.project / "Sources/Backend", dirs_exist_ok=True)
        files = json.loads(subprocess.check_output([
            self.tool, "prepare-worker-inputs", self.project, GAME, self.root / "WorkerBinding.swift",
        ]))
        # Foundation can report /tmp for a checkout Python knows as /private/tmp.
        alias = self.root / "alias"
        alias.symlink_to(self.project, target_is_directory=True)
        plan = [str(alias / Path(file).resolve(strict=True).relative_to(self.project)) for file in files]
        (self.worker / "Later.swift").touch()  # On disk, absent from the plan.
        with (
            mock.patch.object(swift_build, "ROOT", self.project),
            mock.patch.object(subprocess, "check_output", return_value=json.dumps(plan).encode()),
        ):
            selected = swift_build.worker_contract_sources(GAME, self.root, ["Value"])
            self.assertIn(self.source, selected)
            self.assertIn(self.project / "Sources/Core/Runtime/TrainerJSON.swift", selected)
            with self.assertRaisesRegex(ValueError, "Later.swift"):
                swift_build.worker_contract_sources(GAME, self.root, ["Later"])

    def test_fixture_worker_target_and_private_header_cache(self):
        declaration = json.loads(self.declaration.read_bytes())
        declaration["buildRequirements"]["minimumMacOS"] = "14.6"
        self.declaration.write_text(json.dumps(declaration))
        log = self.root / "compiler.jsonl"
        wrapper = self.root / "swiftc"
        wrapper.write_text(f"#!{sys.executable}\n" + r"""
import json, os, sys
with open(os.environ["COMPILER_LOG"], "a") as sink:
    print(json.dumps([sys.argv[1:], os.environ.get("SDKROOT")]), file=sink)
compiler = os.environ["REAL_COMPILER"]
os.execv(compiler, [compiler, *sys.argv[1:]])
""")
        wrapper.chmod(0o755)
        env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                   COMPILER_LOG=str(log), REAL_COMPILER=shutil.which("swiftc"))
        env.pop("SDKROOT", None)

        scratch = self.root / "flag-cache"
        def build(output):
            result = subprocess.run([self.tool, "build-fixture-worker", self.project, GAME, output, "debug", scratch],
                                    env=env, capture_output=True, text=True, check=True)
            return json.loads(result.stdout)

        first = self.root / "first-flags-worker"
        report = build(first)
        self.assertEqual(report["action"], "cold")
        self.assertEqual(self.read(first), "debug ordinary 1 1")
        output = self.root / "second-flags-worker"
        # Core-only declarations do not participate in a standalone Worker cache key.
        app = self.project / "app.json"
        app.write_text("not a module input")
        self.assertEqual(build(output)["action"], "no-op")
        self.assertEqual(first.read_bytes(), output.read_bytes())
        app.unlink()
        self.assertEqual(build(output)["action"], "no-op")
        self.assertEqual(first.read_bytes(), output.read_bytes())
        stamp = self.header.stat()
        self.write_header(2)
        os.utime(self.header, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        self.assertEqual(build(output)["action"], "cold")
        self.assertEqual(self.read(output), "debug ordinary 1 2")
        invocations = [json.loads(row) for row in log.read_text().splitlines()]
        compiles = [(args, sdk) for args, sdk in invocations if "-c" in args]
        sdk_compiles = [(args, sdk) for args, sdk in invocations if "-emit-library" in args]
        links = [(args, sdk) for args, sdk in invocations if "-o" in args and "-c" not in args and "-emit-library" not in args]
        # Four driver requests, two actual cold Worker and SDK builds.
        self.assertEqual((len(compiles), len(links), len(sdk_compiles)), (4, 2, 2))
        for args, _ in compiles:
            with self.subTest(phase="compile"):
                cache = Path(args[args.index("-module-cache-path") + 1])
                self.assertEqual(cache, Path(report["cache"]) / "objects/ModuleCache")
                self.assertTrue({"-g", "-Onone", "-DDEBUG"} <= set(args))
        if sys.platform == "darwin":
            for args, sdk in compiles + links + sdk_compiles:
                with self.subTest(phase="target", compile="-c" in args):
                    self.assertEqual(args[args.index("-target") + 1], f"{platform.machine()}-apple-macosx14.6")
                    self.assertEqual(args[args.index("-sdk") + 1], sdk)

    def test_standalone_worker_target_uses_the_selected_module(self):
        # A standalone export has no app.json: its own floor must win over the
        # build machine. Linux workers remain native unless the caller opts in.
        (self.project / "app.json").unlink()
        declaration = json.loads(self.declaration.read_text())
        declaration["buildRequirements"]["minimumMacOS"] = "25.8"
        self.declaration.write_text(json.dumps(declaration))
        compiler = self.root / "argv-swiftc"
        compiler.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$ARGV_LOG"\nprintf "%s" "$SDKROOT" > "$ARGV_LOG.sdk"\nwhile [ "$#" -gt 0 ]; do if [ "$1" = -emit-module-path ]; then shift; printf module > "$1"; fi; shift; done\n')
        compiler.chmod(0o755)
        log, sdk = self.root / "argv", str(self.root / "Standalone.sdk")

        def flags(*options, sdk_root=sdk):
            subprocess.run([self.tool, "build-swift-worker", self.project, GAME, self.worker / "output",
                            "--compiler", compiler, "--typecheck", *options], check=True,
                           env=dict(os.environ, ARGV_LOG=str(log), SDKROOT=sdk_root, MGT_WORKER_SDK_CACHE_DIR=""))
            return log.read_text().splitlines()

        default = flags()
        if sys.platform == "darwin":
            self.assertEqual(default[default.index("-target") + 1], f"{platform.machine()}-apple-macosx25.8")
            self.assertEqual(default[default.index("-sdk") + 1], sdk)
            for inherited in ("", "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"):
                with self.subTest(inherited=inherited):
                    selected = flags(sdk_root=inherited)
                    resolved = selected[selected.index("-sdk") + 1]
                    self.assertNotEqual(resolved, inherited)
                    self.assertEqual(log.with_suffix(".sdk").read_text(), resolved)
        else:
            self.assertNotIn("-target", default)
            self.assertNotIn("-sdk", default)
        explicit = flags("--target", "arm64-apple-macosx24.1")
        self.assertEqual(explicit.count("-target"), 1)
        self.assertEqual(explicit[explicit.index("-target") + 1], "arm64-apple-macosx24.1")

    def test_fixture_worker_cache_reuse_invalidation_and_recovery(self):
        # The native cache must not change identity when the directory is
        # created beneath an alias and is subsequently accessed directly.
        alias = self.root / "scratch-parent-alias"
        alias.symlink_to(self.root, target_is_directory=True)
        first = self.build("first", scratch=alias / "scratch" / GAME)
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
        stamp = self.header.stat()
        self.write_header(4)
        os.utime(self.header, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        header_edit = self.build("header-edit")
        clean = self.root / "header-oracle"
        build_fixture_worker(self.project, GAME, clean, optimize=False,
                             scratch=self.root / "clean-header-scratch")
        self.assertEqual(self.read(header_edit), "debug ordinary 2 4")
        self.assertEqual(self.read(header_edit), self.read(clean))
        native_value = 4
        if self.readback_header is not None:
            # Apply a same-length edit to the transitive header alone and
            # keep its timestamps. Both hashing and compilation must see it.
            stamp = self.readback_header.stat()
            original = self.readback_header.read_bytes()
            old = b"#define MGT_FIXTURE_READBACK_CHANGED 0"
            self.assertEqual(original.count(old), 1)
            self.readback_header.write_bytes(original.replace(old, old[:-1] + b"1"))
            os.utime(self.readback_header, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            self.assertEqual(self.read(self.build("transitive-header-edit")), "debug ordinary 2 7")
            self.assertEqual(self.read(header_edit), "debug ordinary 2 4")
            native_value = 7
        self.configure_name("alternate")
        debug = self.build("manifest-input")
        self.assertEqual(self.read(debug), f"debug alternate 2 {native_value}")
        self.assertEqual(self.read(self.build("optimized", optimize=True)), f"release alternate 2 {native_value}")
        self.assertTrue(self.product("release").is_file())
        self.check_relink_and_failed_publish(debug, native_value)
        self.assertEqual(self.read(first), "debug ordinary 1 1")

    def test_fixture_worker_source_overrides_reuse_incremental_objects(self):
        scratch = self.root / "override-cache"
        leaf_replacement = self.root / "leaf-main.swift"
        leaf_text = HARNESS.replace(
            "print(configuration,", 'print("override-leaf", configuration,', 1
        )
        self.assertNotEqual(leaf_text, HARNESS)
        leaf_replacement.write_text(leaf_text, encoding="utf-8")
        value_replacement = self.root / "replacement.swift"
        value_replacement.write_text("let swiftValue = 42\n", encoding="utf-8")

        def run_build(output, *extra, check=True):
            result = subprocess.run(
                [self.tool, "build-fixture-worker", self.project, GAME, output, "debug", scratch, *extra],
                capture_output=True, text=True, check=check,
            )
            return json.loads(result.stdout) if check else result

        base_out = self.root / "base-worker"
        cold = run_build(base_out)
        self.assertEqual(cold["action"], "cold")
        self.assertEqual(self.read(base_out), "debug ordinary 1 1")

        # Overriding a leaf entry file recompiles only that single file.
        leaf_out = self.root / "leaf-worker"
        leaf_inc = run_build(leaf_out, "--source-override", "main.swift", str(leaf_replacement))
        self.assertEqual(leaf_inc["action"], "incremental")
        self.assertEqual([Path(p).name for p in leaf_inc["compiled"]], ["main.swift"])
        self.assertEqual(self.read(leaf_out), "override-leaf debug ordinary 1 1")

        # Overriding a referenced declaration recompiles it (and its dependent),
        # while keeping unrelated shared sources out of compilation.
        override_out = self.root / "override-worker"
        inc = run_build(override_out, "--source-override", "Value.swift", str(value_replacement))
        self.assertEqual(inc["action"], "incremental")
        compiled_names = {Path(p).name for p in inc["compiled"]}
        self.assertIn("Value.swift", compiled_names)
        self.assertLessEqual(compiled_names, {"Value.swift", "main.swift"})
        self.assertEqual(self.read(override_out), "debug ordinary 42 1")
        self.assertEqual(self.source.read_text(), "let swiftValue = 1\n")

        repeat_out = self.root / "override-repeat"
        repeat = run_build(repeat_out, "--source-override", "Value.swift", str(value_replacement))
        self.assertEqual(repeat["action"], "no-op")
        self.assertEqual(repeat["compiled"], [])
        self.assertEqual(repeat_out.read_bytes(), override_out.read_bytes())

        # Invalid overrides fail before invalidating the cached binary.
        for bad_args in (
            ("--source-override", "Absent.swift", str(value_replacement)),
            ("--source-override", "Value.swift", str(self.root / "missing.swift")),
            ("--source-override", "Value.swift", str(value_replacement),
             "--source-override", "Value.swift", str(value_replacement)),
        ):
            failed = run_build(self.root / "rejected", *bad_args, check=False)
            self.assertNotEqual(failed.returncode, 0, bad_args)
            self.assertFalse((self.root / "rejected").exists())

        # Switching back to the base source reuses the cached object graph.
        restored_out = self.root / "restored-worker"
        restored = run_build(restored_out)
        self.assertEqual(restored["action"], "incremental")
        restored_names = {Path(p).name for p in restored["compiled"]}
        self.assertIn("Value.swift", restored_names)
        self.assertLessEqual(restored_names, {"Value.swift", "main.swift"})
        self.assertEqual(self.read(restored_out), "debug ordinary 1 1")

        # Duplicate target source names fail cleanly.
        duplicate = self.worker / "Nested" / "Value.swift"
        duplicate.parent.mkdir()
        duplicate.write_text("let duplicateValue = 9\n", encoding="utf-8")
        try:
            dup_failed = run_build(
                self.root / "dup-rejected", "--source-override", "Value.swift", str(value_replacement), check=False
            )
            self.assertNotEqual(dup_failed.returncode, 0)
            self.assertFalse((self.root / "dup-rejected").exists())
        finally:
            duplicate.unlink()
            duplicate.parent.rmdir()

        # A broken override preserves the caller's existing output and recovers cleanly.
        broken = self.root / "broken.swift"
        broken.write_text("let swiftValue: Int = invalidOverrideValue\n", encoding="utf-8")
        before_bytes = restored_out.read_bytes()
        bad_compile = run_build(restored_out, "--source-override", "Value.swift", str(broken), check=False)
        self.assertNotEqual(bad_compile.returncode, 0)
        self.assertEqual(restored_out.read_bytes(), before_bytes)
        recovered = run_build(restored_out)
        self.assertEqual(self.read(restored_out), "debug ordinary 1 1")
        self.assertEqual(recovered["action"], "cold")

        sdk_override = self.root / "sdk-override.swift"
        sdk_source = self.project / "Sources/Backend/State/BackendFiles.swift"
        original = sdk_source.read_text()
        sdk_override.write_text(original.replace("offset = 0", "offset = 8"))
        sdk_worker = self.root / "sdk-worker"
        sdk_build = run_build(sdk_worker, "--source-override", "BackendFiles.swift", str(sdk_override))
        self.assertEqual(len(sdk_build["sdk_compiled"]), 7)
        self.assertEqual(self.read(sdk_worker), "debug ordinary 9 1")
        reused = run_build(sdk_worker, "--source-override", "BackendFiles.swift", str(sdk_override))
        self.assertEqual(reused["sdk_compiled"], [])
        self.assertEqual(reused["action"], "no-op")
        self.assertEqual(run_build(restored_out)["sdk_compiled"], [])
        self.assertEqual(self.read(restored_out), "debug ordinary 1 1")
        self.assertEqual(sdk_source.read_text(), original)

    def test_shared_sdk_ignores_pack_binding_and_reuses_across_worker_scratch(self):
        cache = self.root / "shared-sdk"
        def build(output, scratch):
            return json.loads(subprocess.check_output(
                [self.tool, "build-fixture-worker", self.project, GAME, output, "debug", scratch],
                text=True, env=dict(os.environ, MGT_WORKER_SDK_CACHE_DIR=str(cache))))
        first, second = self.root / "sdk-first", self.root / "sdk-second"
        self.assertEqual(len(build(first, self.root / "first-scratch")["sdk_compiled"]), 7)
        self.configure_name("alternate")
        self.assertEqual(build(second, self.root / "second-scratch")["sdk_compiled"], [])
        self.assertEqual(self.read(first), "debug ordinary 1 1")
        self.assertEqual(self.read(second), "debug alternate 1 1")

    def check_relink_and_failed_publish(self, output, native_value):
        previous = output.read_bytes()
        artifact = self.product()
        objects = artifact.parent / "incremental/objects"

        def object_identity():
            return {path.name: (path.stat().st_ino, path.stat().st_mtime_ns, path.read_bytes())
                    for path in objects.glob("*.o")}

        before = object_identity()
        self.assertTrue(before)
        artifact.unlink()
        self.build(output.name)
        self.assertEqual(object_identity(), before)
        self.assertEqual(output.read_bytes(), previous)
        self.assertEqual(artifact.read_bytes(), output.read_bytes())
        self.assertEqual(self.read(output), f"debug alternate 2 {native_value}")
        self.source.write_text("let swiftValue: Int = invalidFixtureValue\n")
        with self.assertRaises(subprocess.CalledProcessError):
            self.build(output.name)
        self.assertEqual(output.read_bytes(), previous)
        failed = self.root / "not-published"
        self.assertFalse(failed.exists())
        with self.assertRaises(subprocess.CalledProcessError):
            self.build(failed.name)
        self.assertFalse(failed.exists())
        self.source.write_text("let swiftValue = 3\n")
        self.assertEqual(self.read(self.build(output.name)), f"debug alternate 3 {native_value}")


class SwiftWorkerRouteTests(unittest.TestCase):
    def test_default_routes_to_the_indexed_worker_product(self):
        output = Path("fixture-worker")
        with (
            mock.patch.object(build_swift_worker, "build_fixture_worker") as native,
            mock.patch.object(build_swift_worker.subprocess, "run") as direct,
        ):
            build_swift_worker.build_worker("fixture", output)
        native.assert_called_once_with(build_swift_worker.ROOT, "fixture", output, optimize=True)
        direct.assert_not_called()

    def test_failed_cached_build_is_not_retried_with_another_compiler(self):
        with (
            mock.patch.object(build_swift_worker, "build_fixture_worker",
                              side_effect=subprocess.CalledProcessError(1, ["build-fixture-worker"])),
            mock.patch.object(build_swift_worker.subprocess, "run") as direct,
        ):
            with self.assertRaises(subprocess.CalledProcessError):
                build_swift_worker.build_worker("fixture", Path("worker"))
            direct.assert_not_called()

    def test_debug_source_overrides_route_to_incremental_fixture_worker(self):
        output = Path("fixture-worker")
        overrides = {"Fixture.swift": "variant"}
        with (
            mock.patch.object(build_swift_worker, "build_fixture_worker") as cached,
            mock.patch.object(build_swift_worker.subprocess, "run") as direct,
        ):
            build_swift_worker.build_worker("fixture", output, optimize=False, source_overrides=overrides)
        cached.assert_called_once_with(
            build_swift_worker.ROOT, "fixture", output, optimize=False, source_overrides=overrides,
        )
        direct.assert_not_called()

        with (
            mock.patch.object(build_swift_worker, "build_fixture_worker") as cached,
            mock.patch.object(build_swift_worker.subprocess, "run") as direct,
        ):
            build_swift_worker.build_worker("fixture", output, optimize=True, source_overrides=overrides)
            build_swift_worker.build_worker("fixture", output, optimize=False, direct=True, source_overrides=overrides)
        cached.assert_not_called()
        self.assertEqual(direct.call_count, 2)

    def test_direct_flags_and_overrides_are_explicit(self):
        # Native compiler has actual flag/override tests; check forwarding.
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary) / "worker"
            def verify(command, *, cwd, check):
                self.assertTrue(check)
                self.assertEqual(cwd, build_swift_worker.ROOT)
                self.assertEqual(command[:6], ["bash", build_swift_worker.BUILD_TOOL, "build-swift-worker",
                                               build_swift_worker.ROOT, "fixture", output])
                self.assertEqual(command[6:-1], [
                    "--compiler", "explicit-swiftc", "--target", "arm64-apple-macosx26.0",
                    "--typecheck", "--source-override", "Fixture.swift",
                ])
                self.assertEqual(Path(command[-1]).read_text(), "variant")
            with (
                mock.patch.object(build_swift_worker, "build_fixture_worker") as cached,
                mock.patch.object(build_swift_worker.subprocess, "run", side_effect=verify) as direct,
            ):
                build_swift_worker.build_worker(
                    "fixture", output, typecheck=True, compiler="explicit-swiftc",
                    target="arm64-apple-macosx26.0", source_overrides={"Fixture.swift": "variant"},
                )
            cached.assert_not_called()
            direct.assert_called_once()
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
