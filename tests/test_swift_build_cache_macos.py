"""Import and link real Swift modules restored from the App library cache."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[1]


class SwiftBuildCacheMacOSTests(unittest.TestCase):
    def test_optimized_frontend_rejects_warnings_and_concurrency_errors(self):
        swiftc = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        fixtures = (
            ("public func valid() -> Int { 1 }", ""),
            ('#warning("strict frontend fixture")', "error: strict frontend fixture"),
            ("public final class Invalid: Sendable { public var value = 0 }", "is mutable"),
        )
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "Fixture.swift"
            for emit, suffix in (
                (["-emit-module", "-emit-module-path", str(root / "Fixture.swiftmodule")], ""),
                (["-O", "-emit-module", "-emit-library", "-static", "-o", str(root / "libFixture.a")], ""),
                (["-O", "-o", str(root / "Fixture")], "\n@main struct Entry { static func main() {} }"),
            ):
                for text, diagnostic in fixtures:
                    source.write_text(text + suffix, encoding="utf-8")
                    result = subprocess.run(
                        [
                            swiftc,
                            "-sdk",
                            sdk,
                            "-parse-as-library",
                            "-module-name",
                            "Fixture",
                            "-strict-concurrency=targeted",
                            "-warnings-as-errors",
                            *emit,
                            str(source),
                        ],
                        cwd=root,
                        text=True,
                        capture_output=True,
                        check=False,
                    )
                    if diagnostic:
                        self.assertNotEqual(result.returncode, 0, result.stderr)
                        self.assertIn(diagnostic, result.stderr)
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)

    def test_warm_module_typechecks_and_links(self):
        swiftc = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        sdk_version = subprocess.check_output(
            ["xcrun", "--sdk", "macosx", "--show-sdk-build-version"], text=True,
        ).strip()
        compiler_version = subprocess.check_output(
            [swiftc, "--version"], stderr=subprocess.STDOUT, text=True,
        )
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            env = dict(
                os.environ,
                MGT_BUILD_SWIFT_CACHE_DIR=str(root / "cache"),
                MGT_SWIFT_BUILD_COMPILER_VERSION=compiler_version,
                MGT_SWIFT_BUILD_SDK_VERSION=sdk_version,
            )
            app = root / "main.swift"
            app.write_text("import Fixture\nprint(bindingPath)\n", encoding="utf-8")
            for mode in ("typecheck", "optimized"):
                for run, status in (("cold", "miss"), ("warm", "hit")):
                    build = root / mode / run
                    generated = build / "generated"
                    generated.mkdir(parents=True)
                    source = generated / "Binding.swift"
                    source.write_text("public let bindingPath = #filePath\n", encoding="utf-8")
                    output = build / "Fixture"
                    output.mkdir()
                    library = output / "libFixture.a"
                    flags = [
                        "-sdk", sdk, "-module-name", "Fixture", "-emit-module",
                        "-emit-module-path", str(output / "Fixture.swiftmodule"),
                    ]
                    if mode == "optimized":
                        flags += ["-O", "-emit-library", "-static", "-o", str(library)]
                    result = subprocess.check_output(
                        [sys.executable, str(ROOT / "Tools/swift_build_cache.py"), "Fixture",
                         mode, str(output), str(generated), "1", swiftc, *flags, str(source)],
                        env=env, text=True,
                    )
                    self.assertIn(f" {status} ", result)

                app_command = [swiftc, "-sdk", sdk, "-I", str(output), str(app)]
                if mode == "typecheck":
                    subprocess.run([*app_command, "-typecheck"], check=True)
                    self.assertFalse(library.exists())
                else:
                    binary = root / "app"
                    subprocess.run([*app_command, str(library), "-o", str(binary)], check=True)
                    observed = subprocess.check_output([str(binary)], text=True).strip()
                    self.assertEqual(observed, "Binding.swift")


if __name__ == "__main__":
    unittest.main()
