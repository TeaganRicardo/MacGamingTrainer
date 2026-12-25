# mgt-test: macos
"""Keep direct frontend diagnostics on the real macOS compiler."""

from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SwiftBuildCacheMacOSTests(unittest.TestCase):
    def test_native_packaging_contracts(self):
        from offline_xctest import run_offline_xctest

        support = sorted(path for path in (ROOT / "Tools/BuildSupport").glob("*.swift")
                         if path.name != "main.swift")
        cases = [ROOT / "tests/BuildSupport/StagingTests.swift",
                 ROOT / "tests/BuildSupport/PackagingTests.swift",
                 ROOT / "tests/dev/BuildAssetsChecks.swift",
                 ROOT / "tests/dev/BuildVerifyChecks.swift"]
        run_offline_xctest(
            "native_packaging_contracts", test_sources=[*support, *cases],
            methods=["testArchiveAcceptance", "testPackPublicationRollback", "testAssetCacheAndMetadata",
                     "testMetadataJSONSemantics", "testExportedSwiftSourceDiscovery",
                     "testExportFiltersAndMetadata", "testIndexUsesWorkingTreeAndOmitsUntracked",
                     "testSourceAndDestinationLinksRejected", "testRuntimeLocalizationResourcesAndMarker",
                     "testCleanupIsSelectiveAndDoesNotFollowLinks", "testSignedPublicationAndModuleMismatch",
                     "testEmptySelectionIsExplicit"],
            inputs={"REPOSITORY_ROOT": ROOT},
            cwd=ROOT,
        )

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


    def test_direct_module_typechecks_and_links_without_a_cache(self):
        swiftc = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            (root / "Binding.swift").write_text("public let bindingPath = #filePath\n", encoding="utf-8")
            app = root / "main.swift"
            app.write_text("import Fixture\nprint(bindingPath)\n", encoding="utf-8")
            interface = [swiftc, "-sdk", sdk, "-module-name", "Fixture", "-emit-module",
                         "-emit-module-path", str(root / "Fixture.swiftmodule")]
            client = [swiftc, "-sdk", sdk, "-I", str(root), str(app)]
            library = root / "libFixture.a"
            subprocess.run([*interface, "Binding.swift"], cwd=root, check=True)
            subprocess.run([*client, "-typecheck"], check=True)
            self.assertFalse(library.exists())
            binary = root / "app"
            subprocess.run([*interface, "-O", "-emit-library", "-static", "-o", str(library), "Binding.swift"],
                           cwd=root, check=True)
            subprocess.run([*client, str(library), "-o", str(binary)], check=True)
            self.assertEqual(subprocess.check_output([binary], text=True).strip(), "Binding.swift")


if __name__ == "__main__":
    unittest.main()
