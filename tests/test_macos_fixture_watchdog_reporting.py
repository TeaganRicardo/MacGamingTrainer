"""Verify timeout attribution and captured diagnostics with synthetic commands only."""

from contextlib import redirect_stderr, redirect_stdout
import io
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

import macos_fixture_policy as policy


budget = policy.FixtureBudget("fixture.reporting", "test", 1.0)
environment = {
    "HEAD_SHA": "0123456789abcdef",
    "GITHUB_JOB": "tests",
    "MGT_MACOS_TEST_SCOPE": "fixture-module",
    "MGT_MACOS_TEST_SHARD": "1/2",
    "MGT_MACOS_TEST_PATH": "tests/test_fixture.py",
}

# The deadline expired before the pipe closed. After termination another process
# still holds the pipe open, and the bounded drain returns a newer partial tail.
with tempfile.TemporaryDirectory(prefix="mgt-watchdog-report-") as temporary:
    phase = Path(temporary) / "phase"
    phase.write_text("after-first-reply\n", encoding="utf-8")
    for phase_file, marker in ((phase, "after-first-reply phase_marker=recorded"),
                               (phase.with_name("missing"), "<none> phase_marker=not_reported"),
                               (None, "<none> phase_marker=not_configured")):
        output = io.StringIO()
        with patch.object(policy.subprocess, "Popen") as launch, \
             patch.object(policy.time, "monotonic", side_effect=(0, 0, 1)), redirect_stderr(output):
            process = launch.return_value
            process.poll.return_value = -15
            process.communicate.side_effect = [
                subprocess.TimeoutExpired(["fixture"], 1, output=b"before", stderr=b"first warning"),
                subprocess.TimeoutExpired(["fixture"], 2, output=b"before\nlate", stderr=b"last warning\xe4"),
            ]
            try:
                policy.run_watchdog(["fixture"], budget=budget, environ=environment,
                                    phase_file=phase_file, capture_output=True, text=True, check=True)
            except policy.FixtureWatchdogExpired as error:
                assert error.elapsed == 1 and error.budget is budget
                assert error.stdout == b"before\nlate" and error.stderr == b"last warning\xe4"
            else:
                raise AssertionError("second timeout hid original deadline expiry")
        report = output.getvalue()
        assert "budget=1s elapsed=1.0s source=0123456789ab" in report
        assert "job=tests scope=fixture-module shard=1/2 test=tests/test_fixture.py" in report
        assert f"macos_fixture_watchdog_last_phase={marker}" in report
        assert "macos_fixture_watchdog_stdout_tail:\nbefore\nlate" in report
        assert "macos_fixture_watchdog_stderr_tail:\nlast warning\ufffd" in report
        assert report.count("macos_fixture_watchdog_expired ") == 1
        assert process.communicate.call_count == 2

# The real child path preserves success and semantic failure, not timeout.
for code in (0, 7):
    output = io.StringIO()
    with redirect_stdout(output), redirect_stderr(output):
        try:
            result = policy.run_watchdog(
                [sys.executable, "-c", f"import sys; print('fixture output'); sys.exit({code})"],
                budget=policy.FixtureBudget("fixture.exit", "test", 5), capture_output=True, text=True, check=True,
            )
        except subprocess.CalledProcessError as error:
            assert code == error.returncode == 7 and error.stdout == "fixture output\n"
        else:
            assert code == result.returncode == 0 and result.stdout == "fixture output\n"
    assert f"returncode={code}" in output.getvalue() and "watchdog_expired" not in output.getvalue()

# A real short-lived child writes a partial UTF-8 character and then stalls.
# The final text-mode communicate() cannot decode it, but the watchdog still
# reports the partial diagnostic and remains the outcome.
output = io.StringIO()
with redirect_stderr(output):
    try:
        policy.run_watchdog(
            [sys.executable, "-c", "import os, time; os.write(2, b'partial-\\xe4'); time.sleep(10)"],
            budget=policy.FixtureBudget("fixture.partial-text", "test", 2),
            capture_output=True, encoding="utf-8", check=True,
        )
    except policy.FixtureWatchdogExpired as error:
        assert error.stderr == b"partial-\xe4"
    else:
        raise AssertionError("partial UTF-8 changed the watchdog outcome")
assert "macos_fixture_watchdog_stderr_tail:\npartial-\ufffd" in output.getvalue()

print("macos_fixture_watchdog_reporting_ok")
