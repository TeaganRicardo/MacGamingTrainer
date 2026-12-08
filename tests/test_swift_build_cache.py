"""Exercise the App library cache without needing an Apple SDK."""

import concurrent.futures
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

from swift_build_cache import CACHE_DIR_ENV, KEY_FILE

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
        dependencies=(), arch="arm64", minimum="14.0", package="Package", extra=(),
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
            {"minimum": "15.0"},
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

    def test_unset_cache_runs_compiler_without_creating_entries(self):
        env = dict(self.env)
        del env[CACHE_DIR_ENV]
        result, output = self.compile("uncached", env=env)
        self.assertEqual(result.stdout, "")
        self.assertTrue((output / "Core.swiftmodule").is_file())
        self.assertFalse((output / KEY_FILE).exists())
        self.assertFalse(self.cache.exists())


if __name__ == "__main__":
    unittest.main()
