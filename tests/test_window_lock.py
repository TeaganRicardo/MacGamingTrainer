"""The shared Mac's window lock serializes window tests across runner instances.

Runs on Linux: the lock is a plain kernel flock, enabled here with
MGT_MAC_LOCK_DIR the same way a self-hosted Mac enables it by default.
"""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
LOCK = ROOT / "Tools" / "ci_runner" / "window_lock.py"
sys.path.insert(0, str(LOCK.parent))
import window_lock  # noqa: E402

BASE_ENV = {key: value for key, value in os.environ.items()
            if not key.startswith(("MGT_MAC_", "GITHUB_", "RUNNER_"))}


def environment(lock_dir, **extra):
    return {**BASE_ENV, "MGT_MAC_LOCK_DIR": str(lock_dir), "MGT_MAC_LOCK_REPORT_SECONDS": "0.2", **extra}


def wrapped(*command, test=None, label=None):
    args = [sys.executable, str(LOCK), "run"]
    if test:
        args += ["--test", str(test)]
    if label:
        args += ["--label", label]
    return [*args, "--", *command]


def wait_for(path, timeout=10.0):
    deadline = time.monotonic() + timeout
    while not Path(path).exists():
        assert time.monotonic() < deadline, f"{path} never appeared"
        time.sleep(0.02)


def holder(lock_dir, work, name, **extra):
    """Start a wrapped child that marks it holds the lock, then waits for its release file."""
    started, release = work / f"{name}.started", work / f"{name}.release"
    script = ("import pathlib,sys,time\n"
              "pathlib.Path(sys.argv[1]).touch()\n"
              "while not pathlib.Path(sys.argv[2]).exists(): time.sleep(0.02)\n")
    process = subprocess.Popen(
        wrapped(sys.executable, "-c", script, str(started), str(release), label=name),
        env=environment(lock_dir, RUNNER_NAME="mgt-mac-ci-2", GITHUB_RUN_ID="42", **extra),
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    wait_for(started)
    return process, release


def check_resolution():
    darwin_self_hosted = {"RUNNER_ENVIRONMENT": "self-hosted"}
    assert window_lock.lock_directory({}, "darwin") is None
    assert window_lock.lock_directory({"RUNNER_ENVIRONMENT": "github-hosted"}, "darwin") is None
    assert window_lock.lock_directory(darwin_self_hosted, "linux") is None
    assert window_lock.lock_directory(darwin_self_hosted, "darwin") == Path("/private/var/mgt-ci/locks")
    assert window_lock.lock_directory({**darwin_self_hosted, "MGT_MAC_WINDOW_LOCK": "0"}, "darwin") is None
    assert window_lock.lock_directory({"MGT_MAC_LOCK_DIR": "/x"}, "linux") == Path("/x")
    assert window_lock.lock_directory({"MGT_MAC_LOCK_DIR": "/x", "MGT_MAC_WINDOW_LOCK": "0"}, "linux") is None


def check_exit_codes_and_off(work):
    lock_dir = work / "locks"
    code = subprocess.run(wrapped(sys.executable, "-c", "raise SystemExit(3)"),
                          env=environment(lock_dir)).returncode
    assert code == 3, code
    assert (lock_dir / "macos-window.lock").is_file()
    assert oct(lock_dir.stat().st_mode & 0o777) == oct(0o700)
    killed = subprocess.run(wrapped(sys.executable, "-c", "import os,signal; os.kill(os.getpid(), signal.SIGTERM)"),
                            env=environment(lock_dir)).returncode
    assert killed == 128 + signal.SIGTERM, killed
    # No lock directory configured and not a self-hosted Mac: runs directly, no lock file.
    plain = subprocess.run(wrapped(sys.executable, "-c", "print('ran')"), env=dict(BASE_ENV),
                           capture_output=True, text=True)
    assert plain.returncode == 0 and plain.stdout.strip() == "ran", plain


def check_contention(work):
    lock_dir = work / "contend"
    first, release = holder(lock_dir, work, "first-test")
    status = subprocess.run([sys.executable, str(LOCK), "status"], env=environment(lock_dir),
                            capture_output=True, text=True)
    assert status.returncode == 1 and "mgt-mac-ci-2" in status.stdout and "first-test" in status.stdout, status
    # A bounded wait gives up with a clear line naming the holder; the test never ran.
    marker = work / "must-not-run"
    blocked = subprocess.run(
        wrapped(sys.executable, "-c", f"open({str(marker)!r}, 'w')", label="second-test"),
        env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="1"), capture_output=True, text=True)
    assert blocked.returncode == window_lock.EXIT_WAIT_TIMEOUT, blocked
    assert not marker.exists()
    assert "gave up on second-test" in blocked.stdout and "first-test" in blocked.stdout, blocked.stdout
    assert "waiting for second-test" in blocked.stdout, blocked.stdout

    # A patient waiter starts only after the holder ends.
    waiter_ran = work / "waiter.ran"
    waiter = subprocess.Popen(
        wrapped(sys.executable, "-c", f"import time; open({str(waiter_ran)!r}, 'w').write(str(time.time()))",
                label="third-test"),
        env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="30"), stdout=subprocess.PIPE, text=True)
    time.sleep(0.6)
    assert not waiter_ran.exists(), "waiter ran while the lock was held"
    released_at = time.time()
    release.touch()
    assert first.wait(10) == 0
    assert waiter.wait(15) == 0
    assert float(waiter_ran.read_text()) >= released_at
    out = waiter.stdout.read()
    assert "acquired for third-test" in out and "released after" in out, out
    free = subprocess.run([sys.executable, str(LOCK), "status"], env=environment(lock_dir),
                          capture_output=True, text=True)
    assert free.returncode == 0 and free.stdout.strip() == "free", free


def check_stale_recovery(work):
    lock_dir = work / "stale"
    # A holder killed outright (job cancelled, runner crash) leaves no lock behind.
    first, _release = holder(lock_dir, work, "killed-holder")
    first.send_signal(signal.SIGKILL)
    first.wait(10)
    started = time.monotonic()
    code = subprocess.run(wrapped(sys.executable, "-c", "pass"),
                          env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="5")).returncode
    assert code == 0 and time.monotonic() - started < 4
    # Leftover owner details of a dead process do not count as a holder.
    (lock_dir / "macos-window.lock").write_text(json.dumps({"pid": 999999, "label": "ghost"}))
    code = subprocess.run(wrapped(sys.executable, "-c", "pass"),
                          env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="2")).returncode
    assert code == 0, code

    # A holder that is alive but stuck gives the lock up itself after its maximum hold.
    started = time.monotonic()
    stuck = subprocess.run(
        wrapped(sys.executable, "-c", "import time; time.sleep(60)", label="stuck-test"),
        env=environment(lock_dir, MGT_MAC_LOCK_MAX_HOLD_SECONDS="1"), capture_output=True, text=True)
    assert stuck.returncode == window_lock.EXIT_HOLD_TIMEOUT, stuck
    assert time.monotonic() - started < 20
    assert "stuck-test held the lock longer than 1s" in stuck.stdout, stuck.stdout
    code = subprocess.run(wrapped(sys.executable, "-c", "pass"),
                          env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="2")).returncode
    assert code == 0, code


def check_declarations(work):
    lock_dir = work / "declared"
    windowless = work / "test_windowless.py"
    windowless.write_text("MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'none'\n")
    windowed = work / "test_windowed.py"
    windowed.write_text("MGT_PLATFORM = 'macos'\n")
    gui = work / "test_gui_session.py"
    gui.write_text("MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'gui-session'\n")
    malformed = work / "test_malformed.py"
    malformed.write_text("MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'few'\n")
    first, release = holder(lock_dir, work, "window-holder")
    try:
        free = subprocess.run(wrapped(sys.executable, "-c", "pass", test=windowless),
                              env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="1"),
                              capture_output=True, text=True)
        assert free.returncode == 0 and "running without the lock" in free.stdout, free
        held = subprocess.run(wrapped(sys.executable, "-c", "pass", test=windowed),
                              env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="0.5"),
                              capture_output=True, text=True)
        assert held.returncode == window_lock.EXIT_WAIT_TIMEOUT, held
        # A test that needs a logged-in GUI session uses windows too: it takes the lock.
        held = subprocess.run(wrapped(sys.executable, "-c", "pass", test=gui),
                              env=environment(lock_dir, MGT_MAC_LOCK_WAIT_SECONDS="0.5"),
                              capture_output=True, text=True)
        assert held.returncode == window_lock.EXIT_WAIT_TIMEOUT, held
        bad = subprocess.run(wrapped(sys.executable, "-c", "pass", test=malformed),
                             env=environment(lock_dir), capture_output=True, text=True)
        assert bad.returncode == 2 and "MGT_MACOS_WINDOWS" in bad.stderr, bad
    finally:
        release.touch()
        first.wait(10)


# Tests marked GUI-session require the logged-in user; unrelated shards may still run.
GUI_SESSION_TESTS = [
    "Modules/elm/tests/test_elm_frontend.py",
    "Modules/fir/tests/test_fir_model_flow.py",
    "Modules/fir/tests/test_fir_save_journeys_macos.py",
]


def check_gui_session_classification(work):
    sys.path.insert(0, str(ROOT / "Tools"))
    from test_platform import needs_gui_session, select_tests, windows_for_test

    fixture = work / "gui-session-planner"
    (fixture / "Tools").mkdir(parents=True)
    shutil.copy2(ROOT / "Tools" / "test_platform.py", fixture / "Tools" / "test_platform.py")
    for scope in ("cedar", "elm", "fir"):
        module = fixture / "Modules" / scope
        module.mkdir(parents=True)
        (module / "module.json").write_text("{}\n", encoding="utf-8")
    plain_tests = ("tests/test_core_plain.py", "Modules/cedar/tests/test_cedar_plain.py",
                   "Modules/elm/tests/test_elm_plain.py", "Modules/fir/tests/test_fir_plain.py")
    for test in (*GUI_SESSION_TESTS, *plain_tests):
        path = fixture / test
        path.parent.mkdir(parents=True, exist_ok=True)
        marker = "MGT_MACOS_WINDOWS = 'gui-session'\n" if test in GUI_SESSION_TESTS else ""
        path.write_text("MGT_PLATFORM = 'macos'\n" + marker, encoding="utf-8")
    subprocess.run(["git", "init", "-q", str(fixture)], check=True)
    subprocess.run(["git", "-C", str(fixture), "add", "."], check=True)

    for test in GUI_SESSION_TESTS:
        assert windows_for_test(fixture / test) == "gui-session", test
    every = select_tests("macos", root=fixture, scope="all")
    assert needs_gui_session(every, root=fixture) == sorted(GUI_SESSION_TESTS, key=every.index), every

    def gui_tests(*args):
        query = subprocess.run([sys.executable, "Tools/test_platform.py", "macos", *args,
                                "--needs-gui-session"], cwd=fixture, capture_output=True, text=True)
        assert query.returncode == 0, query
        return query.stdout.split()

    assert gui_tests("--scope", "elm", "--shard", "1/1") == GUI_SESSION_TESTS[:1]
    assert gui_tests("--scope", "fir", "--shard", "1/1") == GUI_SESSION_TESTS[1:]
    assert sorted(gui_tests("--scope", "fir", "--shard", "1/2") +
                  gui_tests("--scope", "fir", "--shard", "2/2")) == GUI_SESSION_TESTS[1:]
    for scope in ("core", "cedar"):
        assert gui_tests("--scope", scope) == [], scope
        assert gui_tests("--scope", scope, "--shard", "1/2") == gui_tests("--scope", scope, "--shard", "2/2") == []
    # A malformed declaration is an error, never "needs none" (the worker then skips the unit).
    repo = work / "classified"
    (repo / "Tools").mkdir(parents=True)
    (repo / "tests").mkdir()
    shutil.copy2(ROOT / "Tools" / "test_platform.py", repo / "Tools" / "test_platform.py")
    (repo / "tests" / "test_odd.py").write_text("MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'gui'\n")
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    subprocess.run(["git", "-C", str(repo), "add", "Tools", "tests"], check=True)
    odd = subprocess.run([sys.executable, "Tools/test_platform.py", "macos", "--scope", "core", "--needs-gui-session"],
                         cwd=repo, capture_output=True, text=True)
    assert odd.returncode == 2 and "MGT_MACOS_WINDOWS" in odd.stderr and not odd.stdout, odd
    plain = subprocess.run([sys.executable, "Tools/test_platform.py", "macos", "--scope", "core"],
                           cwd=repo, capture_output=True, text=True)
    assert plain.returncode == 0 and plain.stdout.split() == ["tests/test_odd.py"], plain


def check_unsafe_lock_path(work):
    lock_dir = work / "unsafe"
    lock_dir.mkdir(mode=0o700)
    target = work / "elsewhere"
    target.write_text("keep")
    (lock_dir / "macos-window.lock").symlink_to(target)
    # With two runners sharing a broken lock, neither window test may run.
    markers = [work / f"unlocked-{name}" for name in (2, 3)]
    command = "from pathlib import Path; import sys; Path(sys.argv[1]).touch()"
    jobs = [
        subprocess.Popen(
            wrapped(sys.executable, "-c", command, str(marker)),
            env=environment(lock_dir, RUNNER_NAME=f"mgt-mac-ci-{name}"),
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        for name, marker in zip((2, 3), markers, strict=True)
    ]
    for job in jobs:
        out = job.communicate(timeout=10)[0]
        assert job.returncode == window_lock.EXIT_LOCK_UNAVAILABLE, out
        assert "::error title=macOS window lock unavailable::" in out and "not running" in out, out
    assert not any(marker.exists() for marker in markers)
    assert target.read_text() == "keep"


def check_lanes_do_not_overlap(work):
    """Two run_macos_checks.sh lanes at once: window tests never overlap, windowless ones may."""
    repo = work / "repo"
    (repo / "Tools" / "ci_runner").mkdir(parents=True)
    (repo / "tests").mkdir()
    for name in ("run_macos_checks.sh", "test_platform.py", "ci_runner/window_lock.py"):
        shutil.copy2(ROOT / "Tools" / name, repo / "Tools" / name)
    body = ("import os, time\n"
            "from pathlib import Path\n"
            "start = time.time(); time.sleep(0.4)\n"
            "with Path(os.environ['MGT_TEST_LOG']).open('a') as out:\n"
            "    out.write(f\"{os.environ['MGT_MACOS_TEST_PATH']} {start} {time.time()}\\n\")\n")
    for index in range(2):
        (repo / "tests" / f"test_window_{index}.py").write_text("MGT_PLATFORM = 'macos'\n" + body)
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    subprocess.run(["git", "-C", str(repo), "add", "Tools", "tests"], check=True)
    lanes = []
    for lane in range(2):
        log = work / f"lane-{lane}.log"
        env = environment(work / "lane-locks", MGT_TEST_LOG=str(log))
        env.pop("GITHUB_STEP_SUMMARY", None)
        lanes.append((log, subprocess.Popen(["bash", "Tools/run_macos_checks.sh", "--scope", "core"], cwd=repo,
                                            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)))
    intervals = []
    for log, process in lanes:
        output = process.communicate(timeout=60)[0]
        assert process.returncode == 0 and "macos_checks_ok" in output, output
        assert "window-lock: acquired for tests/test_window_" in output, output
        intervals += [tuple(float(value) for value in line.split()[1:]) for line in log.read_text().splitlines()]
    assert len(intervals) == 4, intervals
    intervals.sort()
    for (_, previous_end), (next_start, _) in zip(intervals, intervals[1:]):
        assert next_start >= previous_end, f"window tests overlapped: {intervals}"


check_resolution()
with tempfile.TemporaryDirectory(prefix="mgt-window-lock-") as temporary:
    work = Path(temporary)
    check_exit_codes_and_off(work)
    check_contention(work)
    check_stale_recovery(work)
    check_declarations(work)
    check_gui_session_classification(work)
    check_unsafe_lock_path(work)
    check_lanes_do_not_overlap(work)
print("window_lock_ok")
