"""Verify timeout attribution and captured diagnostics with synthetic commands only."""

from concurrent.futures import ProcessPoolExecutor
from contextlib import redirect_stderr, redirect_stdout
from dataclasses import dataclass
import io
from multiprocessing import get_context
import os
from pathlib import Path
import select
import signal
import subprocess
import time
import sys
import tempfile
import traceback
from unittest.mock import patch

import macos_fixture_policy as policy
import portable_worker_fixture as portable


journey = "fixture.two-invocations"
hosted = {"GITHUB_ACTIONS": "true", policy.PROFILE_VARIABLE: policy.HOSTED_PROFILE}


def check_mocked_expiry():
    budget = policy.FixtureBudget("fixture.reporting", "test", 1.0)
    environment = {
        "HEAD_SHA": "0123456789abcdef",
        "GITHUB_JOB": "fixture-mac",
        "MGT_MACOS_TEST_SCOPE": "fixture-module",
        "MGT_MACOS_TEST_PATH": "tests/test_fixture.py",
    }

    # The bounded post-termination drain expires on a pipe still held open.
    # Keep the newly available bytes and preserve attribution of the first expiry.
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
                    assert error.stdout == "before\nlate" and error.stderr == "last warning\ufffd"
                else:
                    raise AssertionError("second timeout hid original deadline expiry")
            report = output.getvalue()
            assert "budget=1s elapsed=1.0s source=0123456789ab" in report
            assert "job=fixture-mac scope=fixture-module test=tests/test_fixture.py" in report
            assert f"macos_fixture_watchdog_last_phase={marker}" in report
            assert "macos_fixture_watchdog_stdout_tail:\nbefore\nlate" in report
            assert "macos_fixture_watchdog_stderr_tail:\nlast warning\ufffd" in report
            assert report.count("macos_fixture_watchdog_expired ") == 1
            assert process.communicate.call_count == 2


def check_child_exits():
    linux = {"GITHUB_ACTIONS": "true", "RUNNER_OS": "Linux", "RUNNER_ARCH": "X64"}
    linux_budget = policy.resolve_budget(journey, linux, budgets={journey: 2})
    assert linux_budget.profile == policy.LINUX_PROFILE and linux_budget.seconds == policy.LOCAL_MINIMUM_SECONDS
    bitrise = {"GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "self-hosted", "RUNNER_ARCH": "ARM64",
               "RUNNER_OS": "macOS", policy.PROFILE_VARIABLE: policy.BITRISE_PROFILE}
    remote = policy.resolve_budget(journey, bitrise, budgets={journey: 2})
    assert remote.profile == policy.BITRISE_PROFILE and remote.seconds == 2
    for wrong in ({"RUNNER_OS": "Linux"}, {"RUNNER_ARCH": "X64"}, {"RUNNER_ENVIRONMENT": "github-hosted"},
                  {policy.PROFILE_VARIABLE: policy.HOSTED_PROFILE}):
        try:
            policy.resolve_profile(bitrise | wrong)
        except policy.FixturePolicyError:
            pass
        else:
            raise AssertionError(f"accepted wrong Bitrise profile: {wrong}")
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

    # A captured Swift assertion can be followed by a long stack trace.
    # Keep the cause and the last line in CI while the caller receives the
    # complete original bytes. Never dump successful or handled output.
    with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, HOME=folder):
        child = ("import os,sys; os.write(2, b'assertion at ' + os.fsencode(os.environ['HOME'])"
                 " + b'/document\\n' + b'x' * 8192 + b'\\nlast line\\xe4'); sys.exit(int(sys.argv[1]))")
        for code, check in ((0, True), (7, False), (7, True)):
            output = io.StringIO()
            with redirect_stderr(output):
                try:
                    result = policy.run_watchdog(
                        [sys.executable, "-c", child, str(code)],
                        budget=policy.FixtureBudget("fixture.stderr", "test", 5), capture_output=True, check=check,
                    )
                except subprocess.CalledProcessError as error:
                    assert check and error.returncode == code == 7
                    assert len(error.stderr) > 8192 and error.stderr.endswith(b"last line\xe4")
                else:
                    assert result.returncode == code and not (check and code)
            log = output.getvalue()
            if check and code:
                assert "assertion at $HOME/document" in log and "last line\ufffd" in log, log[:180]
                assert folder not in log and "truncated" in log and len(log) < 5000
            else:
                assert "assertion at" not in log and "last line" not in log


def check_partial_text(close_stderr):
    # A real short-lived child writes final diagnostics from its SIGTERM handler.
    # A split UTF-8 character on stderr must not erase either stream's final line.
    child = r"""
import os, signal, time

def finish(*_):
    os.write(1, b"terminated\r\n")
    if not CLOSE_STDERR:
        os.write(2, b"last warning \xe4")
    os._exit(0)

signal.signal(signal.SIGTERM, finish)
if CLOSE_STDERR:
    os.write(2, b"last warning \xe4")
    os.close(2)
os.write(1, b"ready\r\n")
time.sleep(10)
""".replace("CLOSE_STDERR", str(close_stderr))
    output = io.StringIO()
    with redirect_stderr(output):
        try:
            policy.run_watchdog(
                [sys.executable, "-c", child],
                budget=policy.FixtureBudget("fixture.partial-text", "test", 2),
                capture_output=True, encoding="utf-8", check=True,
            )
        except policy.FixtureWatchdogExpired as error:
            assert error.stdout == "ready\nterminated\n", error.stdout
            assert error.stderr == "last warning \ufffd", error.stderr
        else:
            raise AssertionError("partial UTF-8 changed the watchdog outcome")
    assert "macos_fixture_watchdog_stdout_tail:\nready\nterminated\n" in output.getvalue()
    assert "macos_fixture_watchdog_stderr_tail:\nlast warning \ufffd" in output.getvalue()


def check_closed_pipes():
    # When both pipes had already closed before the deadline, Popen can time out
    # in wait() without including data. Its second communicate() must still report
    # both buffered streams after the fixture is reaped.
    with redirect_stderr(io.StringIO()) as closed_report:
        try:
            policy.run_watchdog(
                [sys.executable, "-c", r"""
import os, time
os.write(1, b"closed-out\n")
os.close(1)
os.write(2, b"closed-error\xe4")
os.close(2)
time.sleep(10)
"""],
                budget=policy.FixtureBudget("fixture.closed-stdio", "test", 2),
                capture_output=True, encoding="utf-8", check=True,
            )
        except policy.FixtureWatchdogExpired as error:
            assert error.stdout == "closed-out\n" and error.stderr == "closed-error\ufffd"
        else:
            raise AssertionError("closed pipes masked a fixture still running")
    assert "macos_fixture_watchdog_stderr_tail:\nclosed-error\ufffd" in closed_report.getvalue()


def check_text_encoding():
    # Normal completion still obeys the caller's encoding, newline and error
    # policy. A real decode failure without a deadline is not a watchdog expiry.
    with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as output:
        command = [sys.executable, "-c", r"import os; os.write(1, b'caf\xe9\r\nnext\rline')"]
        exit_budget = policy.FixtureBudget("fixture.text-exit", "test", 5)
        normal = policy.run_watchdog(command, budget=exit_budget, capture_output=True, encoding="latin-1", check=True)
        assert normal.stdout == "café\nnext\nline" and normal.returncode == 0
        try:
            policy.run_watchdog(command, budget=exit_budget, capture_output=True, encoding="utf-8", errors="strict")
        except UnicodeDecodeError:
            pass
        else:
            raise AssertionError("ordinary completion suppressed a strict decode error")
        assert "watchdog_expired" not in output.getvalue()


def check_wrapper_steps():
    # Two invocations can share one journey and budget. The label identifies the
    # wrapper boundary reached, without inventing an internal phase for the child.
    wrapper = io.StringIO()
    with patch.object(portable.sys, "platform", "darwin"), redirect_stdout(wrapper), redirect_stderr(wrapper):
        normal = portable.launch_worker_fixture(
            [sys.executable, "-c", "print('normal child')"], journey=journey, budgets={journey: 2},
            wrapper_step="normal", environ=hosted, capture_output=True, text=True, check=True,
        )
        assert normal.stdout == "normal child\n"
        try:
            portable.launch_worker_fixture(
                [sys.executable, "-c", "import time; time.sleep(10)"], journey=journey, budgets={journey: 2},
                wrapper_step="switching", environ=hosted, capture_output=True, text=True, check=True,
            )
        except policy.FixtureWatchdogExpired as error:
            assert error.budget.seconds == 2 and error.phase == ""
        else:
            raise AssertionError("switching child did not time out")
    lines = wrapper.getvalue().splitlines()
    starts = [line for line in lines if line.startswith("macos_fixture_watchdog_start ")]
    assert [line.rsplit("wrapper_step=", 1)[-1] for line in starts] == ["normal", "switching"]
    assert any(line.startswith("macos_fixture_watchdog_done ") and "wrapper_step=normal" in line for line in lines)
    expired = [line for line in lines if line.startswith("macos_fixture_watchdog_expired ")]
    assert len(expired) == 1 and "wrapper_step=switching" in expired[0] and "budget=2s" in expired[0]
    assert "macos_fixture_watchdog_last_phase=<none> phase_marker=not_configured" in lines


def check_replay_phase():
    # A timed-out child reports the exact recorded replay phase through the
    # portable launcher; Linux consumes the diagnostic keyword without changing execution.
    with tempfile.TemporaryDirectory(prefix="mgt-worker-phase-") as temporary:
        phase = Path(temporary) / "native-phase.txt"
        output = io.StringIO()
        with patch.object(portable.sys, "platform", "darwin"), redirect_stdout(output), redirect_stderr(output):
            try:
                portable.launch_worker_fixture(
                    [sys.executable, "-c", "from pathlib import Path; import sys, time; "
                     "Path(sys.argv[1]).write_text('replay:lostAck-4'); time.sleep(10)", str(phase)],
                    journey=journey, budgets={journey: 2}, wrapper_step="normal-1/3",
                    phase_file=phase, environ=hosted, capture_output=True, text=True, check=True,
                )
            except policy.FixtureWatchdogExpired as error:
                assert error.phase == "replay:lostAck-4"
            else:
                raise AssertionError("child with a replay phase did not time out")
        assert "macos_fixture_watchdog_last_phase=replay:lostAck-4 phase_marker=recorded" in output.getvalue()
        with patch.object(portable.sys, "platform", "linux"):
            normal = portable.launch_worker_fixture(
                [sys.executable, "-c", "print('direct child')"], journey=journey, budgets={journey: 2},
                wrapper_step="normal", phase_file=phase, capture_output=True, text=True, check=True,
            )
            assert normal.stdout == "direct child\n"


def assert_fixture_retired(pid, label):
    end = time.monotonic() + 2
    while True:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        if sys.platform == "linux":
            # Some container init processes do not reap orphaned children.
            stat = Path(f"/proc/{pid}/stat")
            try:
                if stat.read_text().rsplit(") ", 1)[-1].startswith("Z "):
                    return
            except (FileNotFoundError, ProcessLookupError):
                # Reaped before the open, or between the open and the read.
                return
        assert time.monotonic() < end, f"{label} still running"
        time.sleep(0.01)


def check_owned_fixture_worker():
    # Foundation launches the real private child group. The only worker is an
    # owned probe whose process identity is recorded in a private directory.
    from swift_build import build_probe

    source = Path(__file__).with_name("fixtures") / "watchdog" / "OwnershipProbe.swift"
    with tempfile.TemporaryDirectory(prefix="mgt-fixture-ownership-") as temporary:
        root = Path(temporary)
        host = root / "native-probe"
        build_probe("watchdog_worker_ownership", harness_sources=[source],
                              flags=(), output=host)
        for mode in ("graceful", "signal-dispositions", "timeout", "held-pipe"):
            completed = mode in {"graceful", "signal-dispositions"}
            ready = root / (mode + ".ready")
            step = "audit-" + mode
            seconds = 5.0 if completed else 2.0
            transcript = io.StringIO()
            # Keep nested watchdog markers out of the parent lane's log.
            with redirect_stdout(transcript), redirect_stderr(transcript):
                try:
                    result = policy.launch_fixture(
                        [str(host), "host", policy.FixtureWorker(str(host)), mode, str(ready)],
                        journey=journey, budgets={journey: seconds}, environ=hosted, capture_output=True,
                        text=True, check=True, wrapper_step=step, native_completion="fixture-host-done",
                    )
                except policy.FixtureWatchdogExpired as error:
                    assert not completed and error.elapsed < 4, (mode, error, transcript.getvalue())
                    assert "fixture-worker-ready" in error.stdout
                else:
                    assert completed and result.returncode == 0
                    marker = ("fixture-worker-graceful-stop" if mode == "graceful"
                              else "fixture-worker-sigpipe-sigxfsz-ignored")
                    assert marker in result.stdout and "fixture-host-done" in result.stdout

            pid, group = map(int, ready.read_text().split())
            assert pid == group, (pid, group)
            assert_fixture_retired(pid, f"owned {mode} worker")

            rows = [line for line in transcript.getvalue().splitlines()
                    if line.startswith(("macos_fixture_watchdog_start ", "macos_fixture_watchdog_done "))]
            assert rows[0] == (f"macos_fixture_watchdog_start journey={journey} profile=xcode-27 "
                               f"budget={seconds:g}s wrapper_step={step}"), rows
            if completed:
                assert len(rows) == 2 and rows[1].startswith(
                    f"macos_fixture_watchdog_done journey={journey} profile=xcode-27 budget={seconds:g}s elapsed=")
                assert rows[1].endswith(f" returncode=0 wrapper_step={step} native_completion=fixture-host-done")
            else:
                assert len(rows) == 1, rows


def check_pin_closes_unrelated_pipe():
    # Positive control: the launched payload (unlike its registration pin)
    # must still receive the caller's explicitly inherited descriptor.
    with policy._fixture_worker_owner() as owner:
        reader, writer = os.pipe()
        try:
            command = owner.arguments([policy.FixtureWorker(sys.executable), "-c",
                                       f"import os; os.write({writer}, b'payload')"])
            # Foundation's native worker group is private but in the owner's
            # session. Keep that shape while explicitly inheriting the pipe.
            os.set_inheritable(writer, True)
            try:
                pid = os.posix_spawn(command[0], command, os.environ, setpgroup=0)
            finally:
                os.set_inheritable(writer, False)
            os.close(writer)
            writer = None
            end = time.monotonic() + 5
            try:
                while True:
                    done, status = os.waitpid(pid, os.WNOHANG)
                    if done == pid:
                        pid = None
                        assert status == 0, status
                        break
                    assert time.monotonic() < end, "synthetic payload did not exit"
                    time.sleep(0.01)
            finally:
                if pid is not None:
                    os.kill(pid, signal.SIGKILL)
                    os.waitpid(pid, 0)
            assert select.select([reader], [], [], 0.5)[0] == [reader]
            assert os.read(reader, 32) == b"payload" and os.read(reader, 1) == b""
        finally:
            os.close(reader)
            if writer is not None:
                os.close(writer)

    # Withhold the acknowledgement in a private, synthetic registration. The
    # pin is still alive when the exact launcher exits and its pipe reaches EOF.
    with tempfile.TemporaryDirectory(prefix="mgt-fixture-pin-fd-") as temporary:
        root = Path(temporary)
        boot = root / "worker-launcher"
        policy._install_worker_launcher(boot)
        subprocess.run([str(boot), "--verify-registration-ordering"], check=True, timeout=5)
        (root / "open").touch()
        reader, writer = os.pipe()
        try:
            process = subprocess.Popen([str(boot), str(root), sys.executable, "-c", "raise SystemExit(9)"],
                                       start_new_session=True, pass_fds=(writer,), stdout=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL)
        finally:
            os.close(writer)
        marker = None
        try:
            end = time.monotonic() + 1
            while time.monotonic() < end:
                for candidate in root.glob("*.pinned"):
                    value = candidate.read_text()
                    if value.isdecimal():
                        marker, pin = candidate, int(value)
                        break
                if marker is not None:
                    break
                time.sleep(0.005)
            assert marker is not None and process.poll() is None, "missing pending pin"
            assert not select.select([reader], [], [], 0)[0], "launcher never inherited the private pipe"
            process.terminate()
            process.wait(timeout=0.7)
            assert select.select([reader], [], [], 0.4)[0] == [reader], "pin retained the private pipe"
            assert os.read(reader, 1) == b""
            os.kill(pin, 0)
            assert not marker.with_suffix(".closed").exists(), "pin closed before the EOF check"
        finally:
            try:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=1)
            finally:
                os.close(reader)
                (root / "open").unlink(missing_ok=True)
                if marker is not None:
                    end = time.monotonic() + 2
                    while not marker.with_suffix(".closed").exists() and time.monotonic() < end:
                        time.sleep(0.005)
                    assert marker.with_suffix(".closed").exists(), "owned pin did not close"


def check_fixture_launcher_setup():
    import swift_build as builder

    with tempfile.TemporaryDirectory(prefix="mgt-launcher-setup-") as temporary:
        root = Path(temporary)

        def compile_fixture(profile, *, harness_sources, output, flags, timeout):
            assert profile == "watchdog_worker_launcher" and timeout == 60
            assert not flags and len(harness_sources) == 1 and harness_sources[0].name == "WorkerLauncher.swift"
            output.write_bytes(b"prepared launcher")

        policy._cached_worker_launcher.cache_clear()
        try:
            with patch.object(builder, "build_probe", side_effect=compile_fixture) as compile:
                for enabled, total in (("1", 1), ("0", 3)):
                    with patch.dict(os.environ, {"MGT_SWIFT_TEST_CACHE": enabled}):
                        for index in range(2):
                            output = root / f"launcher-{enabled}-{index}"
                            policy._install_worker_launcher(output)
                            assert output.read_bytes() == b"prepared launcher"
                            assert output.stat().st_mode & 0o777 == 0o700
                    assert compile.call_count == total
        finally:
            policy._cached_worker_launcher.cache_clear()

        # Prove the optional build deadline retires its own compiler-child
        # group even when a child holds the plan's captured pipes.
        ready = root / "compiler-child"
        child = "import time; time.sleep(10)"
        surrogate = (
            "import pathlib, subprocess, sys, time; "
            f"p = subprocess.Popen([sys.executable, '-c', {child!r}]); "
            "pathlib.Path(sys.argv[1]).write_text(str(p.pid)); time.sleep(10)"
        )
        command = [sys.executable, "-c", surrogate, str(ready)]
        before = time.monotonic()
        try:
            builder.compile_swift(command, timeout=0.5)
        except subprocess.TimeoutExpired:
            assert time.monotonic() - before < 3 and ready.is_file()
            assert_fixture_retired(int(ready.read_text()), "owned compiler child")
        else:
            raise AssertionError("the fixture compile ignored its deadline")


@dataclass(frozen=True)
class CheckFailure:
    case: str
    traceback_text: str


def run_case(check, arguments):
    try:
        check(*arguments)
    except Exception:
        # FixtureWatchdogExpired cannot be reconstructed from its exception args.
        return CheckFailure(f"{check.__name__}{arguments!r}", traceback.format_exc())
    return None


def main():
    cases = (
        (check_mocked_expiry, ()),
        (check_child_exits, ()),
        (check_partial_text, (False,)),
        (check_partial_text, (True,)),
        (check_closed_pipes, ()),
        (check_text_encoding, ()),
        (check_wrapper_steps, ()),
        (check_replay_phase, ()),
        (check_owned_fixture_worker, ()),
        (check_pin_closes_unrelated_pipe, ()),
        (check_fixture_launcher_setup, ()),
    )
    if os.environ.get(policy.TIMINGS_VARIABLE, "").strip():
        # This opt-in diagnostic stream keeps its original append order.
        for check, arguments in cases:
            check(*arguments)
    else:
        # The cases patch process globals and capture streams independently.
        # Separate processes allow their fixed watchdog waits to overlap.
        with ProcessPoolExecutor(max_workers=5, mp_context=get_context("spawn")) as executor:
            results = [executor.submit(run_case, check, arguments) for check, arguments in cases]
            failures = [result.result() for result in results]
        # Wait for all children to be reaped before reporting the first failure
        # in original declaration order, independent of actual completion order.
        for failure in failures:
            if failure is not None:
                print(f"{failure.case} failed:\n{failure.traceback_text}", file=sys.stderr, end="")
                return 1
    print("macos_fixture_watchdog_reporting_ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
