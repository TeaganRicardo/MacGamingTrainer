# mgt-test: both
"""Exercise the actual platform XCTest runner, graph identity, and cache lease."""

from contextlib import redirect_stdout
import fcntl
import hashlib
import io
import json
import os
import signal
import select
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

import swiftpm_offline_fixture
from offline_xctest import build_offline_xctest, run_offline_xctest
from swiftpm_offline_fixture import _driver, _fixture_command, _fixture_recipe, _module_input
from swift_fixture_layout import SWIFT_PACKAGE_NAME, SwiftModule


CASE = (Path(__file__).resolve().parents[1] / "tests/fixtures/swift/NativeRunnerProbe.swift").read_text(encoding="utf-8")


def verify_compiler_inherits_lane_process_group(folder: Path) -> None:
    # The CI offline lane cancels its process group, not just the immediate
    # Python driver. A Foundation Process would move this compiler out of it.
    tool, env, _ = swiftpm_offline_fixture._driver(None)
    env["MGT_FIXTURE_ENV_PROBE"] = "spaces = 中文"
    cwd = folder / "fixture cwd"
    cwd.mkdir()
    fake = folder / "compiler"
    fake.write_text("#!/bin/sh\nps -o pgid= -p \"$$\"\npwd\n/usr/bin/printenv MGT_FIXTURE_ENV_PROBE\n"
                    "printf \"Test Case 'FixtureContracts.testProbe' passed\\n\"\n", encoding="utf-8")
    fake.chmod(0o755)
    request = _fixture_recipe("process_group_probe", fake, env, "", "xctest", methods=["testProbe"],
                              cacheEnabled=False, workingDirectory=str(cwd))
    with subprocess.Popen(_fixture_command(tool),
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, env=env, start_new_session=True) as process:
        try:
            stdout, stderr = process.communicate(json.dumps(request), timeout=15)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise
        assert process.returncode == 0, (stdout, stderr)
        group, directory, forwarded, _ = stdout.splitlines()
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

        compiler, env, _ = _driver(None)

        def recipe(*, profile="sample", swift="/usr/bin/swift", sdk="", developer="", modules=(primary, secondary),
                   sources=(cases,), flags=(), **changes):
            fixture = _fixture_recipe(profile, Path(swift), env, sdk, "xctest", sources=tuple(map(str, sources)),
                                      modules=[_module_input(module) for module in modules], flags=flags,
                                      methods=["testZLaterSentinel"], developerDirectory=developer)
            return dict(fixture, **changes)

        edited = folder / "edited"
        edited.mkdir()
        edited_adapter = edited / adapter.name
        edited_adapter.write_text("import Foundation\nstruct Alternative {}\n", encoding="utf-8")
        edited_cases = edited / cases.name
        edited_cases.write_text("import XCTest\n", encoding="utf-8")
        alternate = folder / "MoreCases.swift"
        alternate.write_bytes(cases.read_bytes())
        plans = [recipe(), recipe(), recipe(profile="sibling"), recipe(swift="/other/swift"), recipe(sdk="/other/sdk"),
                 recipe(sdk="/other/sdk", minimumMacOS="89.0"),
                 recipe(developer="/other/developer"), recipe(platform="different-platform"), recipe(modules=(primary,)),
                 recipe(modules=(primary, SwiftModule("FixtureAdapter", [adapter]))),
                 recipe(modules=(primary, SwiftModule("OtherAdapter", [adapter], ("TrainerCore",)))),
                 recipe(modules=(secondary, primary)), recipe(flags=("-swift-version", "6")),
                 recipe(modules=(primary, SwiftModule("FixtureAdapter", [edited_adapter], ("TrainerCore",)))),
                 recipe(sources=(alternate,)), recipe(sources=(cases, alternate)), recipe(sources=(alternate, cases)),
                 recipe(sources=(edited_cases,)), recipe(profile="測試🧪\x7f")]
        actual = json.loads(subprocess.check_output(_fixture_command(compiler, "--graph-keys"),
                                                    input=json.dumps(plans), env=env, text=True))

        def previous_fingerprints(sources):
            return [(Path(source).name, hashlib.sha256(Path(source).read_bytes()).hexdigest()) for source in sources]

        def previous_key(plan):
            # Keep the pre-migration shape on Linux; only a declared macOS
            # deployment minimum separates the SwiftPM graphs.
            modules = [(m["name"], m["dependencies"], previous_fingerprints(m["sources"])) for m in plan["modules"]]
            shape = [plan["swift"], plan["sdk"], plan["developerDirectory"], plan["platform"], plan["profile"],
                     modules, previous_fingerprints(plan["sources"]), plan["flags"]]
            if plan["minimumMacOS"]:
                shape.append(plan["minimumMacOS"])
            return "xctest-" + hashlib.sha256(json.dumps(shape).encode()).hexdigest()[:20]

        assert actual == [previous_key(plan) for plan in plans], actual
        assert actual[0] == actual[1] and len(set(actual)) == len(actual) - 1, actual
        print("offline_xctest_complete_graph_identity_ok")
        # The same floor must separate single and both forms of batch
        # workspace keys as well (shared support or whole private graph).
        single = recipe(kind="single", sdk="/other/sdk", output=str(folder / "out"))
        executable = {"output": str(folder / "out"), "sources": [str(cases)],
                      "modules": [_module_input(primary)], "flags": []}
        shared_batch = recipe(kind="batch", sdk="/other/sdk", executables=[executable])
        private_batch = recipe(kind="batch", sdk="/other/sdk", executables=[dict(executable, modules=[])])
        forms = (single, shared_batch, private_batch)
        floor_pairs = [item for form in forms for item in (form, dict(form, minimumMacOS="89.0"))]
        keys = json.loads(subprocess.check_output(_fixture_command(compiler, "--graph-keys"),
                                                  input=json.dumps(floor_pairs), env=env, text=True))
        assert all(keys[i] != keys[i + 1] for i in range(0, len(keys), 2)), keys
        print("offline_swiftpm_deployment_cache_identity_ok")

        probe = folder / "NativeRunnerProbe.swift"
        probe.write_text(CASE, encoding="utf-8")
        support = folder / "FixtureSourceVersion.swift"
        original_support = 'package let fixtureSourceVersion = "support_a"\n'
        edited_support = original_support.replace("support_a", "support_b")
        edited_case = CASE.replace('XCTFail("offline native intentional failure")', 'print("edited_test_ran")')
        support.write_text(original_support, encoding="utf-8")
        modules = [SwiftModule("FixtureSupport", [support])]
        cache = folder / "graphs"

        def run(*methods):
            run_offline_xctest("native_runner_probe", modules=modules, test_sources=[probe], methods=methods)

        with patch.object(swiftpm_offline_fixture, "CORE_CACHE", cache), patch.dict("os.environ", {"MGT_SWIFT_TEST_CACHE": "1"}):
            failed = io.StringIO()
            try:
                with redirect_stdout(failed):
                    # The class, not a parallel list of methods, owns all
                    # cases. An added failure cannot disappear from CI.
                    run_offline_xctest("native_runner_probe", modules=modules, test_sources=[probe])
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

            # Contend on the real native lease. Mutate the original files only
            # after the worker reports that it captured the graph identity.
            tool, trace_env, sdk = _driver(None)
            trace_env["MGT_FIXTURE_TRACE_LEASE"] = "1"
            request = _fixture_recipe("native_runner_probe", tool, trace_env, sdk, "xctest",
                                      modules=[_module_input(module) for module in modules], sources=[str(probe)],
                                      methods=["testAExpectedFailure", "testZLaterSentinel"])
            with (graphs[0] / ".stage.lock").open("a") as lease:
                fcntl.flock(lease, fcntl.LOCK_EX)
                with subprocess.Popen(_fixture_command(tool), env=trace_env, text=True, start_new_session=True,
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as worker:
                    try:
                        assert worker.stdin is not None and worker.stdout is not None
                        worker.stdin.write(json.dumps(request)); worker.stdin.close()
                        worker.stdin = None
                        assert select.select([worker.stdout], [], [], 15)[0], "native fixture did not reach its lease"
                        marker = worker.stdout.readline().strip()
                        assert marker == f"fixture_waiting_for_lease {graphs[0].name}", marker
                        support.write_text(edited_support, encoding="utf-8")
                        probe.write_text(edited_case, encoding="utf-8")
                        fcntl.flock(lease, fcntl.LOCK_UN)
                        outcome, _ = worker.communicate(timeout=90)
                        assert worker.returncode == 1, outcome
                    finally:
                        if worker.poll() is None:
                            os.killpg(worker.pid, signal.SIGKILL)
                            worker.wait()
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

        # A no-cache workspace is deleted before the build driver returns.
        # Exercise the published artifact afterwards, as the Dave watchdog
        # does, with the same actual XCTest and its execution sentinel.
        with patch.object(swiftpm_offline_fixture, "CORE_CACHE", cache), patch.dict(os.environ, {"MGT_SWIFT_TEST_CACHE": "0"}):
            artifact = build_offline_xctest("native_runner_probe", modules=modules, test_sources=[probe],
                                            output_directory=folder / "owned-test")
            assert artifact.exists() and artifact.parent == (folder / "owned-test").resolve()
            selector = "OfflineFixtureTests.FixtureContracts/testZLaterSentinel"
            if sys.platform == "darwin":
                xctest = subprocess.check_output(["xcrun", "--find", "xctest"], text=True).strip()
                command = [xctest, "-XCTest", selector, artifact]
            else:
                command = [artifact, selector]
            output = subprocess.check_output(command, text=True, stderr=subprocess.STDOUT, timeout=20)
            assert "offline_native_sentinel_ok support_a" in output, output
            assert re.search(r"Test Case '[^'\n]*\btestZLaterSentinel\]?' passed", output), output
            assert set(cache.glob("xctest-*")) == versions
        print("offline_xctest_caller_artifact_survives_no_cache_workspace_ok")


if __name__ == "__main__":
    verify_offline_xctest_graph_and_runner()
