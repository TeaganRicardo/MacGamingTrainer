"""A premature subprocess timeout cannot spend a fixture's remaining budget."""
import io
import subprocess
import sys
import tempfile
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

import macos_fixture_policy as policy


class Clock:
    now = 100.0

    def monotonic(self):
        return self.now


class TimedProcess:
    """Model an early wait notification while the same child is still alive."""

    def __init__(self, clock, finish, early, returncode):
        self.clock = clock
        self.finish = None if finish is None else clock.now + finish
        self.early = [clock.now + interval for interval in early]
        self.exit_status = returncode
        self.returncode = None
        self.pid = 12345
        self.terminated_at = None
        self.waits = []

    def communicate(self, timeout):
        if self.returncode is not None:
            return None, None
        self.waits.append(timeout)
        assert len(self.waits) <= 4, "early timeouts kept resetting the deadline"
        deadline = self.clock.now + timeout
        if self.early and self.early[0] < deadline:
            self.clock.now = self.early.pop(0)
            raise subprocess.TimeoutExpired(["fixture"], timeout)
        if self.finish is not None and self.finish <= deadline:
            self.clock.now = self.finish
            self.returncode = self.exit_status
            return None, None
        self.clock.now = deadline
        raise subprocess.TimeoutExpired(["fixture"], timeout)

    def poll(self):
        return self.returncode

    def terminate(self):
        self.terminated_at = self.clock.now
        self.returncode = -15

    def wait(self, timeout):
        assert self.returncode is not None
        return self.returncode


budget = policy.FixtureBudget("fixture.deadline", "test", 10.0)
for finish, early, exit_status in (
    (9.0, (6.0,), 0),
    (9.0, (6.0, 8.0), 0),
    (9.0, (6.0,), 7),
    (None, (), 0),
    (None, (6.0, 8.0), 0),
):
    clock = Clock()
    process = TimedProcess(clock, finish, early, exit_status)
    output = io.StringIO()
    with patch.object(policy.time, "monotonic", clock.monotonic), \
         patch.object(policy.subprocess, "Popen", return_value=process) as launch, \
         patch.object(policy, "_descendants", return_value=[]), \
         patch.object(policy, "_record_timing") as record, \
         redirect_stdout(output), redirect_stderr(output):
        if finish is None:
            try:
                policy.run_watchdog(["fixture"], budget=budget, check=True)
                raise AssertionError("a hanging fixture outlived its deadline")
            except policy.FixtureWatchdogExpired as error:
                assert error.elapsed == budget.seconds, (early, error.elapsed)
                assert process.terminated_at == 100.0 + budget.seconds
                record.assert_called_once_with(budget, 10.0, "watchdog_expired", policy.os.environ)
        elif exit_status:
            try:
                policy.run_watchdog(["fixture"], budget=budget, check=True)
                raise AssertionError("a semantic failure became a successful fixture")
            except subprocess.CalledProcessError as error:
                assert error.returncode == exit_status
                assert process.terminated_at is None
                record.assert_called_once_with(budget, finish, "completed", policy.os.environ)
        else:
            result = policy.run_watchdog(["fixture"], budget=budget, check=True)
            assert result.returncode == 0 and process.terminated_at is None
            assert "watchdog_expired" not in output.getvalue()
            record.assert_called_once_with(budget, finish, "completed", policy.os.environ)
        assert launch.call_count == 1, "retrying a wait relaunched the fixture"
        assert process.waits == [10.0] + [10.0 - interval for interval in early]


# Exercise actual pipe buffering across communicate() calls. Only the first
# wait is shortened; the worker and its output remain owned by one Popen.
with tempfile.TemporaryDirectory(prefix="mgt-fixture-deadline-") as temporary:
    temporary = Path(temporary)
    worker = temporary / "worker.py"
    release = worker.with_suffix(".release")
    worker.write_text(
        "import sys, time\n"
        "from pathlib import Path\n"
        "print('before', flush=True)\n"
        "print('stderr-before', file=sys.stderr, flush=True)\n"
        "while not Path(__file__).with_suffix('.release').exists():\n"
        "    time.sleep(0.005)\n"
        "print('after', flush=True)\n"
        "print('stderr-after', file=sys.stderr, flush=True)\n",
        encoding="utf-8",
    )
    command = [sys.executable, "-u", str(worker)]
    real_popen = subprocess.Popen
    processes = []
    attempts = []

    def launch_with_early_wait(argv, **kwargs):
        process = real_popen(argv, **kwargs)
        if argv == command:
            processes.append(process)
            communicate = process.communicate

            def early_wait(*args, timeout=None, **options):
                attempts.append(timeout)
                wait = min(timeout, 0.05) if len(attempts) == 1 else timeout
                try:
                    return communicate(*args, timeout=wait, **options)
                except subprocess.TimeoutExpired:
                    if len(attempts) == 1:
                        # The worker can finish only after this first timeout,
                        # regardless of Popen/process-tree snapshot latency.
                        release.touch()
                    raise

            process.communicate = early_wait
        return process

    try:
        with patch.object(policy.subprocess, "Popen", launch_with_early_wait):
            result = policy.run_watchdog(command,
                budget=policy.FixtureBudget("fixture.pipe-deadline", "test", 3.0),
                capture_output=True, text=True, check=True)
        assert len(processes) == 1 and processes[0].poll() == 0
        assert len(attempts) == 2 and attempts[1] < attempts[0]
        assert result.stdout == "before\nafter\n"
        assert result.stderr == "stderr-before\nstderr-after\n"
    finally:
        for process in processes:
            if process.poll() is None:
                process.kill()
            process.wait(timeout=2)

    # A genuine hang must still terminate and reap the real child. The clock
    # cases above prove the exact deadline across early notifications; launch
    # and snapshot latency may consume this case's budget before its first wait.
    worker.write_text("import time\ntime.sleep(60)\n", encoding="utf-8")
    processes.clear()
    attempts.clear()
    hang_budget = policy.FixtureBudget("fixture.hang-deadline", "test", 0.3)
    try:
        with patch.object(policy.subprocess, "Popen", launch_with_early_wait), \
             redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            try:
                policy.run_watchdog(command, budget=hang_budget, check=True)
                raise AssertionError("a hung child completed")
            except policy.FixtureWatchdogExpired as error:
                assert error.elapsed >= hang_budget.seconds
        assert len(processes) == 1 and processes[0].poll() is not None
        assert processes[0].returncode < 0
    finally:
        for process in processes:
            if process.poll() is None:
                process.kill()
            process.wait(timeout=2)

print("macos_fixture_watchdog_absolute_deadline_ok")
