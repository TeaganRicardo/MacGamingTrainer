# mgt-test: macos
"""Run the real native packaging contracts on macOS."""

from pathlib import Path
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


if __name__ == "__main__":
    unittest.main()
