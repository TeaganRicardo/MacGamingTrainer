"""Keep distinct staged SwiftPM test graphs from aliasing."""

from contextlib import redirect_stdout
import io
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch

import swiftpm_offline_fixture
from offline_xctest import _graph_signature, run_offline_xctest
from swift_fixture_layout import SwiftModule


CASE = """
import XCTest

final class FixtureContracts: XCTestCase {
    func testAExpectedFailure() { XCTFail("offline native intentional failure") }
    func testZLaterSentinel() { print("offline_native_sentinel_ok") }
}
"""


def verify_offline_xctest_graph_and_runner():
    with TemporaryDirectory(prefix="mgt-native-graph-contract-") as temporary:
        folder = Path(temporary)
        core = folder / "Core.swift"
        adapter = folder / "Adapter.swift"
        cases = folder / "Cases.swift"
        for file in (core, adapter, cases):
            file.write_text("import Foundation\n", encoding="utf-8")
        primary = SwiftModule("TrainerCore", [core])
        secondary = SwiftModule("FixtureAdapter", [adapter], ("TrainerCore",))

        def signature(*, profile="sample", swift="/usr/bin/swift", sdk="", developer="", modules=(primary, secondary),
                      sources=(cases,), flags=()):
            return _graph_signature(profile, Path(swift), sdk, developer, modules, sources, flags)

        known = signature()
        assert signature() == known
        assert signature(profile="sibling") != known
        assert signature(swift="/other/swift") != known
        assert signature(sdk="/other/sdk") != known
        assert signature(developer="/other/developer") != known
        with patch("offline_xctest.sys.platform", "different-platform"):
            assert signature() != known
        assert signature(modules=(primary,)) != known
        assert signature(modules=(primary, SwiftModule("FixtureAdapter", [adapter]))) != known
        assert signature(modules=(primary, SwiftModule("OtherAdapter", [adapter], ("TrainerCore",)))) != known
        assert signature(modules=(secondary, primary)) != known
        assert signature(flags=("-swift-version", "6")) != known
        # Same basenames and module names do not alias when either input changes.
        adapter.write_text("import Foundation\nstruct Alternative {}\n", encoding="utf-8")
        assert signature() != known
        adapter.write_text("import Foundation\n", encoding="utf-8")
        assert signature() == known
        alternate = folder / "MoreCases.swift"
        alternate.write_bytes(cases.read_bytes())
        assert signature(sources=(alternate,)) != known
        assert signature(sources=(cases, alternate)) != signature(sources=(alternate, cases))
        cases.write_text("import XCTest\n", encoding="utf-8")
        assert signature() != known
        print("offline_xctest_complete_graph_identity_ok")

        probe = folder / "NativeRunnerProbe.swift"
        probe.write_text(CASE, encoding="utf-8")
        cache = folder / "graphs"
        with patch.object(swiftpm_offline_fixture, "CORE_CACHE", cache), patch.dict("os.environ", {"MGT_SWIFT_TEST_CACHE": "1"}):
            failed = io.StringIO()
            try:
                with redirect_stdout(failed):
                    run_offline_xctest("native_runner_probe", test_sources=[probe],
                                      methods=["testAExpectedFailure", "testZLaterSentinel"])
            except subprocess.CalledProcessError as error:
                assert error.returncode == 1, failed.getvalue()
            else:
                raise AssertionError("A failing XCTest was accepted")
            outcome = failed.getvalue()
            assert "offline native intentional failure" in outcome, outcome
            assert outcome.index("offline native intentional failure") < outcome.index("offline_native_sentinel_ok"), outcome
            assert re.search(r"Test Case '[^'\n]*\btestAExpectedFailure\]?' failed", outcome), outcome
            assert re.search(r"Test Case '[^'\n]*\btestZLaterSentinel\]?' passed", outcome), outcome
            graphs = list(cache.glob("xctest-*"))
            assert len(graphs) == 1

            with redirect_stdout(io.StringIO()):
                run_offline_xctest("native_runner_probe", test_sources=[probe], methods=["testZLaterSentinel"])
            assert list(cache.glob("xctest-*")) == graphs

            try:
                with redirect_stdout(io.StringIO()):
                    run_offline_xctest("native_runner_probe", test_sources=[probe], methods=["testNoSuchCase"])
            except RuntimeError as error:
                assert str(error) == "XCTest did not report a passing FixtureContracts.testNoSuchCase"
            else:
                raise AssertionError("A zero-case XCTest run was accepted")
            assert list(cache.glob("xctest-*")) == graphs
        print("offline_xctest_failure_sentinel_and_empty_selection_ok")


if __name__ == "__main__":
    verify_offline_xctest_graph_and_runner()
