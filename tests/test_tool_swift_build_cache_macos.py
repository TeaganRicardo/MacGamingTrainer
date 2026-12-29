# mgt-test: macos
"""Run the real native packaging contracts on macOS."""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from build_support_fixture import compile_build_tool

ROOT = Path(__file__).resolve().parents[1]


class SwiftBuildCacheMacOSTests(unittest.TestCase):
    def test_app_asset_catalog_reuse(self):
        with TemporaryDirectory(prefix="mgt-assets-") as temporary:
            root = Path(temporary)
            tool = compile_build_tool(root / "build-tool")
            count = root / "actool.calls"
            actool = root / "actool"
            actool.write_text(f"#!{sys.executable}\n" + """
import os
from pathlib import Path
import plistlib
import sys
import time

catalog = Path(sys.argv[1])
def arg(option):
    return sys.argv[sys.argv.index(option) + 1]

with Path(os.environ["ACTOOL_CALLS"]).open("a") as stream:
    stream.write("compile\\n")
data = (catalog / "Contents.json").read_bytes()
if data == b"parallel":
    time.sleep(0.15)  # Keep the first cold compilation in flight for the other builders.
compiled = Path(arg("--compile"))
(compiled / "Assets.car").write_bytes(data)
(compiled / "additional-resource").write_bytes(b"keep all actool outputs")
Path(arg("--output-partial-info-plist")).write_bytes(plistlib.dumps({
    "NSAccentColorName": arg("--accent-color"),
    "FixtureSDK": os.environ["SDKROOT"],
    "FixtureMinimum": arg("--minimum-deployment-target"),
}))
""")
            actool.chmod(0o755)
            cache = root / "cache"

            def build(name, inputs=b"same inputs", sdk="MacOSX.sdk", minimum="26.0", accent="AccentColor",
                      cached=True, toolchain="xcode-a/sdk-a"):
                staging = root / name
                catalog = staging / "Assets.xcassets"
                catalog.mkdir(parents=True)
                (catalog / "Contents.json").write_bytes(inputs)
                resources = staging / "App.app/Contents/Resources"
                resources.mkdir(parents=True)
                info = staging / "partial.plist"
                env = dict(os.environ, ACTOOL_CALLS=str(count), MGT_BUILD_APP_ASSET_TOOLCHAIN=toolchain)
                env.pop("MGT_BUILD_APP_ASSET_CACHE_DIR", None)
                if cached:
                    env["MGT_BUILD_APP_ASSET_CACHE_DIR"] = str(cache)
                run = subprocess.run(
                    [tool, "asset-catalog", actool, catalog,
                     resources, info, root / sdk, minimum, accent],
                    env=env, capture_output=True, text=True, timeout=30,
                )
                self.assertEqual(run.returncode, 0, run.stderr)
                assert (resources / "Assets.car").read_bytes() == inputs
                assert (resources / "additional-resource").read_bytes() == b"keep all actool outputs"
                assert plistlib.loads(info.read_bytes()) == {
                    "NSAccentColorName": accent, "FixtureSDK": str(root / sdk), "FixtureMinimum": minimum,
                }
                return run.stdout.strip()

            assert build("unified") == "MGT_APP_ASSET_CACHE miss"

            def entries():
                return [path for path in cache.iterdir() if not path.name.startswith(".")]

            baseline, = entries()
            # Simulate an Actions archive restored into a different runner temp path.
            restored = root / "runner-restored-assets"
            shutil.copytree(cache, restored)
            cache = restored
            for diagnostic in ("diagnostic-a", "diagnostic-b", "diagnostic-c"):
                assert build(diagnostic) == "MGT_APP_ASSET_CACHE hit"
            assert count.read_text().splitlines() == ["compile"]

            assert build("new-asset", inputs=b"new bytes") == "MGT_APP_ASSET_CACHE miss"
            assert build("new-sdk", sdk="MacOSX-next.sdk") == "MGT_APP_ASSET_CACHE miss"
            assert build("new-deployment", minimum="27.0") == "MGT_APP_ASSET_CACHE miss"
            assert build("new-accent", accent="Blue") == "MGT_APP_ASSET_CACHE miss"
            assert build("new-xcode-build", toolchain="xcode-b/sdk-a") == "MGT_APP_ASSET_CACHE miss"
            assert build("new-sdk-build", toolchain="xcode-a/sdk-b") == "MGT_APP_ASSET_CACHE miss"
            (cache / baseline.name / "resources/Assets.car").write_bytes(b"corrupt cached output")
            assert build("corrupt-restored", cached=True) == "MGT_APP_ASSET_CACHE miss"
            assert build("repaired-restored") == "MGT_APP_ASSET_CACHE hit"
            actool.write_text(actool.read_text() + "\n# changed compiler at the same path\n")
            assert build("new-actool-at-the-same-path") == "MGT_APP_ASSET_CACHE miss"
            assert build("cold-release", cached=False) == ""
            assert count.read_text().splitlines() == ["compile"] * 10
            assert len(entries()) == 8

            def parallel_build(index):
                return build(f"parallel-{index}", inputs=b"parallel")

            with ThreadPoolExecutor(max_workers=6) as pool:
                results = list(pool.map(parallel_build, range(6)))
            self.assertCountEqual(results, ["MGT_APP_ASSET_CACHE miss"] + ["MGT_APP_ASSET_CACHE hit"] * 5)
            self.assertEqual(len(count.read_text().splitlines()), 11)
            self.assertEqual(len(entries()), 9)
            self.assertFalse(list(cache.glob(".asset-*")))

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
            methods=["testWorkerHelloNumericIdentity", "testToolCompletionAndTimeout",
                     "testArchiveExtractionIsolation", "testArchiveAcceptance", "testPackPublicationRollback", "testAssetCacheAndMetadata",
                     "testMetadataJSONSemantics", "testExportedSwiftSourceDiscovery",
                     "testExportFiltersAndMetadata", "testIndexUsesWorkingTreeAndOmitsUntracked",
                     "testSourceAndDestinationLinksRejected", "testRuntimeLocalizationResourcesAndMarker",
                     "testCleanupIsSelectiveAndDoesNotFollowLinks", "testSignedPublicationAndModuleMismatch",
                     "testEmptySelectionIsExplicit"],
            inputs={"REPOSITORY_ROOT": ROOT},
            cwd=ROOT,
        )


if __name__ == "__main__":
    unittest.main()
