# mgt-test: both
"""Native XCTest must report real cases, own its artifacts and propagate failures."""

from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

from offline_xctest import build_offline_xctest, run_offline_xctest, xctest_command
from swift_build import ROOT, compile_swift


def verify_compiler_process_group(folder: Path) -> None:
    cwd = folder / "fixture cwd"
    cwd.mkdir()
    output = folder / "output"
    fake = folder / "compiler"
    fake.write_text('#!/bin/sh\n{ ps -o pgid= -p "$$"; pwd; printenv MGT_FIXTURE_ENV_PROBE; } > "$1"\n')
    fake.chmod(0o755)
    command = [sys.executable, "-c", "from swift_build import compile_swift; import sys; "
               "compile_swift(sys.argv[1:3], cwd=sys.argv[3])", fake, output, cwd]
    with subprocess.Popen(command, cwd=Path(__file__).resolve().parent, start_new_session=True,
                          env=dict(os.environ, MGT_FIXTURE_ENV_PROBE="spaces = 中文")) as process:
        assert process.wait(timeout=15) == 0
        group, directory, forwarded = output.read_text().splitlines()
        assert int(group) == process.pid and Path(directory).resolve() == cwd.resolve()
        assert forwarded == "spaces = 中文"
    try:
        compile_swift(["sh", "-c", 'sleep 2; touch "$1"', "child", cwd / "leaked"], timeout=0.2)
    except subprocess.TimeoutExpired:
        pass
    else:
        raise AssertionError("Unbounded compiler")


with TemporaryDirectory(prefix="mgt-native-xctest-") as temporary:
    folder = Path(temporary)
    verify_compiler_process_group(folder)
    probe = folder / "NativeRunnerProbe.swift"
    original = (ROOT / "tests/fixtures/swift" / probe.name).read_text()
    probe.write_text(original)
    support = folder / "FixtureSourceVersion.swift"
    support.write_text('package let fixtureSourceVersion = "support_a"\n')

    def run(methods=None):
        run_offline_xctest("native_runner_probe", test_sources=[probe, support], methods=methods)

    failed = io.StringIO()
    try:
        with redirect_stdout(failed):
            run()
    except subprocess.CalledProcessError as error:
        assert error.returncode == 1, failed.getvalue()
    else:
        raise AssertionError("A failing XCTest was accepted")
    outcome = failed.getvalue()
    assert outcome.index("offline native intentional failure") < outcome.index("offline_native_sentinel_ok support_a")
    assert re.search(r"Test Case '[^'\n]*\btestAExpectedFailure\]?' failed", outcome)
    assert re.search(r"Test Case '[^'\n]*\btestZLaterSentinel\]?' passed", outcome)
    run(["testZLaterSentinel"])
    try:
        run(["testNoSuchCase"])
    except RuntimeError as error:
        assert str(error) == "XCTest did not report a passing FixtureContracts.testNoSuchCase"
    else:
        raise AssertionError("A zero-case XCTest run was accepted")
    artifact = build_offline_xctest("native_runner_probe", test_sources=[probe, support],
                                    output_directory=folder / "owned-test")
    assert artifact.exists() and artifact.parent == (folder / "owned-test").resolve()
    support.write_text('package let fixtureSourceVersion = "support_b"\n')
    probe.write_text(original.replace('XCTFail("offline native intentional failure")', 'print("edited_test_ran")'))
    edited = io.StringIO()
    with redirect_stdout(edited):
        run()
    assert "edited_test_ran" in edited.getvalue() and "support_b" in edited.getvalue()
    output = subprocess.check_output(xctest_command(artifact, "OfflineFixtureTests.FixtureContracts/testZLaterSentinel"),
                                     text=True, stderr=subprocess.STDOUT, timeout=20)
    assert "offline_native_sentinel_ok support_a" in output and "support_b" not in output
    assert not (folder / "fixture cwd/leaked").exists()
    print("offline_xctest_failure_sentinel_selection_and_artifact_ok")
