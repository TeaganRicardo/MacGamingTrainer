"""Keep distinct staged SwiftPM test graphs from aliasing."""

from contextlib import contextmanager, redirect_stdout
import io
import json
import os
import signal
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch

import offline_xctest
import swiftpm_offline_fixture
from offline_xctest import _capture_graph, _graph_signature, run_offline_xctest
from swift_fixture_layout import ROOT, SWIFT_PACKAGE_NAME, SwiftModule


CASE = """
import XCTest

final class FixtureContracts: XCTestCase {
    func testAExpectedFailure() { XCTFail("offline native intentional failure") }
    func testZLaterSentinel() { print("offline_native_sentinel_ok", fixtureSourceVersion) }
}
"""


def verify_compiler_inherits_lane_process_group(folder: Path) -> None:
    # The CI offline lane cancels its process group, not just the immediate
    # Python driver. A Foundation Process would move this compiler out of it.
    tool, env, _ = swiftpm_offline_fixture._driver(None)
    env["MGT_FIXTURE_ENV_PROBE"] = "spaces = 中文"
    cwd = folder / "fixture cwd"
    cwd.mkdir()
    fake = folder / "compiler"
    fake.write_text('#!/bin/sh\nps -o pgid= -p "$$"\npwd\n/usr/bin/printenv MGT_FIXTURE_ENV_PROBE\n', encoding="utf-8")
    fake.chmod(0o755)
    request = {"swift": str(fake), "sdk": "", "workspace": str(folder), "packageName": "GroupProbe",
               "targets": [], "filter": "probe", "workingDirectory": str(cwd)}
    with subprocess.Popen([str(tool), str(ROOT / "tests/swiftpm_fixture_builder.swift")],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, env=env, start_new_session=True) as process:
        try:
            stdout, stderr = process.communicate(json.dumps(request), timeout=15)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise
        assert process.returncode == 0, (stdout, stderr)
        group, directory, forwarded = stdout.splitlines()
        assert int(group) == process.pid and Path(directory).resolve() == cwd.resolve(), (stdout, stderr)
        assert forwarded == env["MGT_FIXTURE_ENV_PROBE"], (stdout, stderr)
    print("offline_swiftpm_fixture_process_group_and_cwd_ok")


def verify_offline_xctest_graph_and_runner():
    with TemporaryDirectory(prefix="mgt-native-graph-contract-") as temporary:
        folder = Path(temporary)
        verify_compiler_inherits_lane_process_group(folder)
        core = folder / "Core.swift"
        adapter = folder / "Adapter.swift"
        cases = folder / "Cases.swift"
        for file in (core, adapter, cases):
            file.write_text("import Foundation\n", encoding="utf-8")
        primary = SwiftModule("TrainerCore", [core])
        secondary = SwiftModule("FixtureAdapter", [adapter], ("TrainerCore",))

        def signature(*, profile="sample", swift="/usr/bin/swift", sdk="", developer="", modules=(primary, secondary),
                      sources=(cases,), flags=()):
            return _graph_signature(profile, Path(swift), sdk, developer, _capture_graph(modules, sources, flags))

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
        support = folder / "FixtureSourceVersion.swift"
        original_support = 'package let fixtureSourceVersion = "support_a"\n'
        edited_support = original_support.replace("support_a", "support_b")
        edited_case = CASE.replace('XCTFail("offline native intentional failure")', 'print("edited_test_ran")')
        support.write_text(original_support, encoding="utf-8")
        modules = [SwiftModule("FixtureSupport", [support])]
        cache = folder / "graphs"
        original_lease = offline_xctest._graph_root

        def run(*methods):
            run_offline_xctest("native_runner_probe", modules=modules, test_sources=[probe], methods=methods)

        with patch.object(swiftpm_offline_fixture, "CORE_CACHE", cache), patch.dict("os.environ", {"MGT_SWIFT_TEST_CACHE": "1"}):
            failed = io.StringIO()
            try:
                with redirect_stdout(failed):
                    run("testAExpectedFailure", "testZLaterSentinel")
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
                run("testZLaterSentinel")
            assert list(cache.glob("xctest-*")) == graphs

            @contextmanager
            def edit_at_lease_boundary(key, *, private):
                # Simulate a save after key selection but before staging.
                support.write_text(edited_support, encoding="utf-8")
                probe.write_text(edited_case, encoding="utf-8")
                with original_lease(key, private=private) as root:
                    yield root

            in_flight = io.StringIO()
            try:
                with patch.object(offline_xctest, "_graph_root", edit_at_lease_boundary), redirect_stdout(in_flight):
                    run("testAExpectedFailure", "testZLaterSentinel")
            except subprocess.CalledProcessError as error:
                assert error.returncode == 1, in_flight.getvalue()
            else:
                raise AssertionError("An edit at the lease boundary replaced the failing test in flight")
            outcome = in_flight.getvalue()
            assert "offline native intentional failure" in outcome, outcome
            assert "offline_native_sentinel_ok support_a" in outcome, outcome
            assert "edited_test_ran" not in outcome and "support_b" not in outcome, outcome
            old_package = graphs[0] / SWIFT_PACKAGE_NAME
            assert (old_package / "FixtureSupport" / support.name).read_text() == original_support
            assert (old_package / "OfflineFixtureTests" / probe.name).read_bytes().endswith(CASE.encode())

            edited = io.StringIO()
            with redirect_stdout(edited):
                run("testAExpectedFailure", "testZLaterSentinel")
            assert "edited_test_ran" in edited.getvalue(), edited.getvalue()
            assert "offline_native_sentinel_ok support_b" in edited.getvalue(), edited.getvalue()
            versions = set(cache.glob("xctest-*"))
            assert len(versions) == 2 and graphs[0] in versions
            assert (old_package / "FixtureSupport" / support.name).read_text() == original_support
            assert (old_package / "OfflineFixtureTests" / probe.name).read_bytes().endswith(CASE.encode())
            print("offline_xctest_source_snapshot_at_lease_boundary_ok")

            support.write_text(original_support, encoding="utf-8")
            probe.write_text(CASE, encoding="utf-8")
            try:
                with redirect_stdout(io.StringIO()):
                    run("testNoSuchCase")
            except RuntimeError as error:
                assert str(error) == "XCTest did not report a passing FixtureContracts.testNoSuchCase"
            else:
                raise AssertionError("A zero-case XCTest run was accepted")
            assert set(cache.glob("xctest-*")) == versions
        print("offline_xctest_failure_sentinel_and_empty_selection_ok")


if __name__ == "__main__":
    verify_offline_xctest_graph_and_runner()
