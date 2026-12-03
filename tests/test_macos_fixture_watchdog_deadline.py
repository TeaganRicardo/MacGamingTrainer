"""A premature subprocess timeout cannot spend a fixture's remaining budget."""
import errno
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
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


def wait_for_start(marker):
    """Hold a patched communicate() until its fixture has started.

    macOS assesses a newly written launcher on its first run, which can outlast
    the sub-second budgets below. The watchdog chose its timeout before this
    call, so the real communicate() that follows still waits that long.
    """
    until = time.monotonic() + 10.0
    while not marker.exists() and time.monotonic() < until:
        time.sleep(0.005)
    assert marker.exists(), f"fixture did not start: {marker.name} is missing"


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

# A worker created after the first communication begins can outlive an exited
# fixture. Synchronize that launch without replacing process creation, pipe
# handling, or termination: the real worker still inherits its parent's group.
with tempfile.TemporaryDirectory(prefix="mgt-fixture-worker-") as temporary:
    temporary = Path(temporary)
    parent = temporary / "parent.py"
    worker = temporary / "worker.py"
    release = temporary / "release"
    identity = temporary / "worker.json"
    worker.write_text(
        "import json, os, signal, sys, time\n"
        "from pathlib import Path\n"
        "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
        "Path(sys.argv[1]).write_text(json.dumps({'pid': os.getpid(), 'group': os.getpgrp(), 'session': os.getsid(0)}))\n"
        "print('worker-output', flush=True)\n"
        "print('worker-error', file=sys.stderr, flush=True)\n"
        "time.sleep(60)\n",
        encoding="utf-8",
    )
    parent.write_text(
        "import os, subprocess, sys, time\n"
        "from pathlib import Path\n"
        "while not Path(sys.argv[1]).exists(): time.sleep(0.005)\n"
        "options = {} if sys.argv[5] in ('pipes', 'cancel', 'broken') else {'stdout': subprocess.DEVNULL, 'stderr': subprocess.DEVNULL}\n"
        "subprocess.Popen([sys.argv[2], '-u', sys.argv[3], sys.argv[4]], process_group=0, **options)\n"
        "while not Path(sys.argv[4]).exists(): time.sleep(0.005)\n"
        "print('parent-output', flush=True)\n"
        "print('parent-error', file=sys.stderr, flush=True)\n"
        "if sys.argv[5] in ('cancel', 'broken'): time.sleep(60)\n"
        "os._exit(int(sys.argv[6]))\n",
        encoding="utf-8",
    )

    def owned_worker_running():
        if not identity.exists():
            return False
        pid = json.loads(identity.read_text())["pid"]
        # Inspect only the exact fixture PID, and verify its unique temporary
        # command before fallback cleanup; a reused PID is not our worker.
        result = subprocess.run(["ps", "-p", str(pid), "-o", "stat=,args="],
                                capture_output=True, text=True, check=False)
        state, _, command = result.stdout.strip().partition(" ")
        return bool(state and not state.startswith("Z") and str(worker) in command)

    def wait_for_worker_exit():
        until = time.monotonic() + 2.0
        while owned_worker_running() and time.monotonic() < until:
            time.sleep(0.01)
        return not owned_worker_running()

    real_popen = subprocess.Popen
    with real_popen([sys.executable, "-c", "import time; time.sleep(60)"]) as unrelated:
        try:
            for mode, exit_status in (("pipes", 0), ("closed", 0), ("closed", 7),
                                      ("cancel", 0), ("broken", 0)):
                release.unlink(missing_ok=True)
                identity.unlink(missing_ok=True)
                command = [sys.executable, "-u", str(parent), str(release),
                           policy.FixtureWorker(sys.executable), str(worker),
                           str(identity), mode, str(exit_status)]
                fixtures = []
                owned_launches = []
                failure = KeyboardInterrupt("fixture cancellation") if mode == "cancel" else OSError("fixture pipe failure")

                def launch_late_worker(argv, **kwargs):
                    process = real_popen(argv, **kwargs)
                    owned_launches.append(process)
                    if argv[:4] == command[:4]:
                        fixtures.append(process)
                        assert os.getpgid(process.pid) == os.getpgrp(), "fixture changed AppKit's inherited group"
                        communicate = process.communicate
                        interrupted = False

                        def communicate_after_release(*args, **options):
                            nonlocal interrupted
                            release.touch()
                            wait_for_start(identity)
                            if mode in ("cancel", "broken") and not interrupted:
                                interrupted = True
                                raise failure
                            return communicate(*args, **options)

                        process.communicate = communicate_after_release
                    return process

                try:
                    outcome = None
                    with patch.object(policy.subprocess, "Popen", launch_late_worker), \
                         redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                        try:
                            outcome = policy.run_watchdog(command,
                                budget=policy.FixtureBudget("fixture.worker-ownership", "test", 0.5),
                                capture_output=True, text=True, check=True)
                        except (policy.FixtureWatchdogExpired, subprocess.CalledProcessError, KeyboardInterrupt, OSError) as error:
                            outcome = error
                    assert identity.exists(), "fixture did not create its late worker"
                    assert wait_for_worker_exit(), "watchdog left an owned worker after its parent exited"
                    assert unrelated.poll() is None, "watchdog signalled an unrelated process"
                    assert json.loads(identity.read_text())["session"] == os.getsid(0), \
                        "fixture changed the inherited session"
                    assert json.loads(identity.read_text())["group"] == json.loads(identity.read_text())["pid"], \
                        "launcher changed the worker's native group"
                    assert all(process.returncode is not None for process in owned_launches), \
                        "watchdog did not reap every process it launched"
                    assert len(fixtures) == 1
                    if mode in ("cancel", "broken"):
                        assert outcome is failure, "cleanup replaced the original communication failure"
                        assert fixtures[0].returncode < 0, "cancelled fixture was not terminated"
                    elif mode == "pipes":
                        assert fixtures[0].poll() == exit_status
                        assert isinstance(outcome, policy.FixtureWatchdogExpired), outcome
                        assert "worker-output" in outcome.stdout and "parent-output" in outcome.stdout
                        assert "worker-error" in outcome.stderr and "parent-error" in outcome.stderr
                    elif exit_status:
                        assert fixtures[0].poll() == exit_status
                        assert isinstance(outcome, subprocess.CalledProcessError), outcome
                        assert outcome.returncode == exit_status
                        assert outcome.stdout == "parent-output\n" and outcome.stderr == "parent-error\n"
                    else:
                        assert fixtures[0].poll() == exit_status
                        assert isinstance(outcome, subprocess.CompletedProcess), outcome
                        assert outcome.stdout == "parent-output\n" and outcome.stderr == "parent-error\n"
                finally:
                    if owned_worker_running():
                        os.kill(json.loads(identity.read_text())["pid"], signal.SIGKILL)
                        assert wait_for_worker_exit(), "fixture fallback cleanup did not stop its own worker"
                    for process in owned_launches:
                        if process.poll() is None:
                            process.kill()
                        process.wait(timeout=2)

            # A fixture that cannot launch still releases its ownership anchor.
            owned_launches = []

            def capture_launch(argv, **kwargs):
                process = real_popen(argv, **kwargs)
                owned_launches.append(process)
                return process

            try:
                with patch.object(policy.subprocess, "Popen", capture_launch):
                    try:
                        policy.run_watchdog([str(temporary / "missing-fixture"), policy.FixtureWorker(sys.executable)],
                                            budget=budget)
                        raise AssertionError("missing fixture unexpectedly launched")
                    except FileNotFoundError:
                        pass
                assert all(process.returncode is not None for process in owned_launches), \
                    "failed fixture launch left an ownership anchor"
            finally:
                for process in owned_launches:
                    if process.poll() is None:
                        process.kill()
                    process.wait(timeout=2)
        finally:
            unrelated.terminate()
            unrelated.wait(timeout=2)

# Darwin reports EPERM when killpg targets an unreaped, zombie-only group.
# Model that result while keeping real children and real first signals: an
# direct declared fixture uses its native private group and leaves the retained
# anchor alive after its own exit, including after graceful timeout termination.
real_popen = subprocess.Popen
real_killpg = os.killpg
with tempfile.TemporaryDirectory(prefix="mgt-fixture-signals-") as signal_temporary, \
     real_popen([sys.executable, "-c", "import time; time.sleep(60)"]) as unrelated:
    try:
        for mode in ("complete", "timeout", "cancel", "complete-signal-error", "cancel-signal-error"):
            owned_launches = []
            delivered = []
            cancellation = KeyboardInterrupt("cancel before worker launch")
            signal_failure = PermissionError(errno.EPERM, "first group signal denied")
            signal_ready = Path(signal_temporary) / "ready"
            signal_ready.unlink(missing_ok=True)
            disposition = "SIG_IGN" if mode == "cancel-signal-error" else "SIG_DFL"
            body = "print('fixture-done', flush=True)" if mode.startswith("complete") else "time.sleep(60)"
            source = ("import signal, time\nfrom pathlib import Path\n"
                      f"signal.signal(signal.SIGTERM, signal.{disposition})\n"
                      f"Path({str(signal_ready)!r}).touch()\n"
                      f"{body}\n")
            command = [policy.FixtureWorker(sys.executable), "-c", source]

            def capture_owned_launch(argv, **kwargs):
                process = real_popen(argv, **kwargs)
                owned_launches.append(process)
                if kwargs.get("process_group") == 0:
                    communicate = process.communicate
                    interrupted = False

                    def communicate_after_start(*args, **options):
                        nonlocal interrupted
                        # The payload runs only once its group anchor is retained.
                        wait_for_start(signal_ready)
                        if mode.startswith("cancel") and not interrupted:
                            interrupted = True
                            raise cancellation
                        return communicate(*args, **options)

                    process.communicate = communicate_after_start
                return process

            def anchor_state():
                # Exact retained child only; do not poll/reap it before the
                # owning helper finishes its last group signal.
                with real_popen(["ps", "-p", str(owned_launches[1].pid), "-o", "stat="],
                                stdout=subprocess.PIPE, text=True) as inspection:
                    return inspection.communicate(timeout=2)[0].strip()

            def darwin_group_signal(group, number):
                assert group == owned_launches[0].pid, "cleanup signalled an unowned group"
                if mode.endswith("signal-error"):
                    raise signal_failure
                if signal.SIGKILL in delivered or anchor_state().startswith("Z"):
                    raise PermissionError(errno.EPERM, "Darwin zombie-only group")
                real_killpg(group, number)
                delivered.append(number)
                if number == signal.SIGTERM:
                    until = time.monotonic() + 2.0
                    while not anchor_state().startswith("Z") and time.monotonic() < until:
                        time.sleep(0.005)
                    assert anchor_state().startswith("Z"), "anchor did not exit after SIGTERM"

            try:
                outcome = None
                with patch.object(policy.subprocess, "Popen", capture_owned_launch), \
                     patch.object(policy.os, "killpg", darwin_group_signal), \
                     redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                    try:
                        outcome = policy.run_watchdog(command,
                            budget=policy.FixtureBudget("fixture.darwin-cleanup", "test", 0.2 if mode == "timeout" else 2.0),
                            capture_output=True, text=True, check=True, process_group=0)
                    except (policy.FixtureWatchdogExpired, PermissionError, KeyboardInterrupt) as error:
                        outcome = error
                assert len(owned_launches) == 2
                assert all(process.returncode is not None for process in owned_launches), \
                    "group cleanup did not reap the fixture and anchor"
                assert unrelated.poll() is None, "cleanup signalled an unrelated child"
                if mode.startswith("cancel"):
                    assert outcome is cancellation, "cleanup replaced the original cancellation"
                elif mode == "complete-signal-error":
                    assert outcome is signal_failure, "a genuine group signal error was suppressed"
                elif mode == "timeout":
                    assert isinstance(outcome, policy.FixtureWatchdogExpired), outcome
                else:
                    assert isinstance(outcome, subprocess.CompletedProcess) and outcome.returncode == 0, outcome
                    assert outcome.stdout == "fixture-done\n"
                if not mode.endswith("signal-error"):
                    assert delivered.count(signal.SIGKILL) == 1
            finally:
                for process in owned_launches:
                    if process.poll() is None:
                        process.kill()
                    process.wait(timeout=2)
    finally:
        unrelated.terminate()
        unrelated.wait(timeout=2)

# A pin whose handoff is still pending is not the owner's child to wait for. It
# can write its .closed marker while the owner's directory is being removed.
real_rmdir = os.rmdir


def rmdir_after_late_marker(*args, **kwargs):
    try:
        (owner.directory / "late.closed").touch()
    except FileNotFoundError:
        pass  # what the pin does once its directory is gone
    real_rmdir(*args, **kwargs)


with patch.object(os, "rmdir", rmdir_after_late_marker), policy._fixture_worker_owner() as owner:
    pass
assert not owner.directory.parent.exists(), "owner left its temporary directory behind"

# Exercise the actual pin/anchor handoff at its lifecycle boundaries. Barriers
# delay only request publication or the native join; the real pin must retain
# the original group until a joining anchor finishes or is stopped.
with tempfile.TemporaryDirectory(prefix="mgt-fixture-closing-") as temporary:
    temporary = Path(temporary)
    client = temporary / "client.py"
    anchor_driver = temporary / "anchor.py"
    bootstrap = Path(policy.__file__).with_name("macos_fixture_worker.py")
    client.write_text(
        "import importlib.util, sys, time\n"
        "from pathlib import Path\n"
        "spec = importlib.util.spec_from_file_location('worker_bootstrap', sys.argv[1])\n"
        "module = importlib.util.module_from_spec(spec)\n"
        "spec.loader.exec_module(module)\n"
        "directory, ready, release, payload = map(Path, sys.argv[2:6])\n"
        "phase = sys.argv[6]\n"
        "touch = Path.touch\n"
        "replace = Path.replace\n"
        "def pause_registration():\n"
        "    touch(ready)\n"
        "    while not release.exists(): time.sleep(0.005)\n"
        "def publish_late(path, target):\n"
        "    if phase == 'before-request' and Path(target).suffix == '.request':\n"
        "        pause_registration()\n"
        "    return replace(path, target)\n"
        "Path.replace = publish_late\n"
        "sys.argv = [str(spec.origin), str(directory), sys.executable, '-c',\n"
        "            'import pathlib, sys; pathlib.Path(sys.argv[1]).touch()', str(payload)]\n"
        "module.main()\n",
        encoding="utf-8",
    )
    anchor_driver.write_text(
        "import importlib.util, os, sys, time\n"
        "from contextlib import contextmanager\n"
        "from pathlib import Path\n"
        "spec = importlib.util.spec_from_file_location('worker_bootstrap', sys.argv[1])\n"
        "module = importlib.util.module_from_spec(spec)\n"
        "spec.loader.exec_module(module)\n"
        "group, request, phase = int(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]\n"
        "ready, release, joined = map(Path, sys.argv[5:])\n"
        "before_lock = phase in ('pin-expires-before-join', 'request-removed-before-join', 'lock-removed-before-join')\n"
        "def pause_join():\n"
        "    ready.touch()\n"
        "    while not release.exists(): time.sleep(0.005)\n"
        "setpgid, registration_lock = os.setpgid, module.registration_lock\n"
        "def observed_join(pid, group):\n"
        "    if not before_lock: pause_join()\n"
        "    joined.with_suffix('.attempted').touch()\n"
        "    setpgid(pid, group)\n"
        "    joined.touch()\n"
        "@contextmanager\n"
        "def delayed_lock(request):\n"
        "    pause_join()\n"
        "    with registration_lock(request) as gate: yield gate\n"
        "os.setpgid = observed_join\n"
        "if before_lock: module.registration_lock = delayed_lock\n"
        "module.anchor_group(group, request)\n",
        encoding="utf-8",
    )
    for phase in ("before-request", "close-pending-join", "worker-exits-during-join",
                  "lock-unlinked-during-join", "pin-expires-before-join",
                  "request-removed-before-join", "lock-removed-before-join"):
        folder = temporary / phase
        folder.mkdir()
        ready, release, payload, joined = (folder / name for name in ("ready", "release", "payload", "joined"))
        owned_launches = []
        group_signals = []
        pin_pid = None
        request = None
        output = None
        real_popen = subprocess.Popen
        real_signal_group = policy._signal_group

        def capture_pending_launch(argv, **kwargs):
            if "--anchor" in argv:
                index = argv.index("--anchor")
                argv = [sys.executable, str(anchor_driver), str(bootstrap), *argv[index + 1:],
                        phase, str(ready), str(release), str(joined)]
            process = real_popen(argv, **kwargs)
            owned_launches.append(process)
            return process

        def capture_group_signal(group, number):
            group_signals.append((group, number))
            real_signal_group(group, number)

        def pin_running():
            if pin_pid is None:
                return False
            with real_popen(["ps", "-ww", "-p", str(pin_pid), "-o", "stat=,args="],
                            stdout=subprocess.PIPE, text=True) as inspection:
                output = inspection.communicate(timeout=2)[0].strip()
            state, _, command = output.partition(" ")
            return bool(state and not state.startswith("Z") and str(request) in command and "--pin" in command)

        def wait_for(path):
            until = time.monotonic() + 3.0
            while not path.exists() and time.monotonic() < until:
                time.sleep(0.01)
            assert path.exists(), f"registration did not reach {path.suffix}"

        try:
            with patch.object(policy.subprocess, "Popen", capture_pending_launch), \
                 patch.object(policy, "_signal_group", capture_group_signal), \
                 policy._fixture_worker_owner() as owner:
                process = subprocess.Popen([sys.executable, str(client), str(bootstrap), str(owner.directory),
                                            str(ready), str(release), str(payload), phase],
                                           process_group=0, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                until = time.monotonic() + 2.0
                while not ready.exists() and process.poll() is None and time.monotonic() < until:
                    time.sleep(0.01)
                assert ready.exists(), "worker did not reach its registration boundary"
                pinned = next(owner.directory.glob("*.pinned"))
                request = pinned.with_suffix(".request")
                pin_pid = int(pinned.read_text())
                assert pin_running(), "worker published without a live group pin"
                if phase in ("worker-exits-during-join", "lock-unlinked-during-join", "pin-expires-before-join"):
                    # Match Foundation's native group-directed SIGTERM while
                    # the original worker still owns this known private group.
                    os.killpg(process.pid, signal.SIGTERM)
                    process.wait(timeout=2)
                    assert process.returncode == -signal.SIGTERM
                    if phase in ("worker-exits-during-join", "lock-unlinked-during-join"):
                        if phase == "lock-unlinked-during-join":
                            request.with_suffix(".lock").unlink()
                        time.sleep(2.1)
                        assert pin_running(), "pin expired during an in-flight join"
                        assert not request.with_suffix(".closed").exists()
                        release.touch()
                        wait_for(request.with_suffix(".run"))
                        assert joined.exists(), "anchor did not retain the original group"
                    else:
                        wait_for(request.with_suffix(".closed"))
                        request.with_suffix(".closed").unlink()
                        release.touch()
                        wait_for(request.with_suffix(".failed"))
                        assert not joined.with_suffix(".attempted").exists(), "delayed anchor attempted a released group"
                elif phase in ("request-removed-before-join", "lock-removed-before-join"):
                    removed = request if phase == "request-removed-before-join" else request.with_suffix(".lock")
                    removed.unlink()
                    release.touch()
                    wait_for(request.with_suffix(".failed"))
                    output = process.communicate(timeout=2)
                    assert not joined.with_suffix(".attempted").exists(), "anchor joined after registration was removed"
                    assert not removed.exists(), "anchor recreated missing registration evidence"
                else:
                    owner.stop_launches()
                    if phase == "before-request":
                        release.touch()
                        output = process.communicate(timeout=2)
                    # The pending anchor remains blocked inside its join lock.
                    # Context cleanup must stop that exact child and free the pin.
            stdout, stderr = output if output is not None else process.communicate(timeout=2)
            if phase in ("before-request", "close-pending-join"):
                assert process.returncode != 0 and "fixture owner closed" in stderr, (stdout, stderr)
            elif phase in ("request-removed-before-join", "lock-removed-before-join"):
                assert process.returncode != 0 and "fixture worker ownership unavailable" in stderr, (stdout, stderr)
            assert not payload.exists(), "closing owner admitted a late worker payload"
            if phase in ("worker-exits-during-join", "lock-unlinked-during-join"):
                assert group_signals == [(process.pid, signal.SIGKILL)]
            else:
                assert not group_signals, "incomplete handoff authorized a group signal"
            assert all(process.returncode is not None for process in owned_launches), \
                "pending registration left an anchor behind"
            until = time.monotonic() + 2.0
            while pin_running() and time.monotonic() < until:
                time.sleep(0.01)
            assert not pin_running(), "registration left a live group pin"
        finally:
            release.touch()
            for process in owned_launches:
                if process.poll() is None:
                    process.kill()
                process.wait(timeout=2)
            # All joining anchors are reaped before this exact-pin fallback.
            if pin_running():
                os.kill(pin_pid, signal.SIGKILL)

print("macos_fixture_watchdog_absolute_deadline_and_worker_ownership_ok")
