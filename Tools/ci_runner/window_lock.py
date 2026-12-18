#!/usr/bin/env python3
"""Run one macOS test under the machine-wide window lock of the self-hosted Mac.

Several GitHub runner instances share one Mac. Builds and windowless tests may
run side by side, but tests that open windows (AppKit, SwiftUI, accessibility,
focus or activation) or start fixture game processes that the Host discovers
system-wide by name must not overlap. This wrapper holds an exclusive kernel
``flock`` on one lock file while it runs such a test, so only one job on the
Mac runs one at a time.

Stale locks cannot outlive their owner: the kernel drops a ``flock`` when the
owning process exits for any reason, including SIGKILL, and the descriptor is
never inherited by the test or its children. A holder that is alive but stuck
gives the lock up itself after ``MGT_MAC_LOCK_MAX_HOLD_SECONDS``: it stops its
test, reports why, and exits, so waiters never kill another job's processes.

A test that declares the top-level literal ``MGT_MACOS_WINDOWS = 'none'``
(see ``Tools/test_platform.py``) runs without the lock; an undeclared test and
one that declares ``'gui-session'`` take it.

The lock is a no-op on GitHub-hosted runners (one job per VM) and on
developer machines. It is active when ``MGT_MAC_LOCK_DIR`` is set, or on a
self-hosted macOS runner, where it defaults to ``/private/var/mgt-ci/locks``.
``MGT_MAC_WINDOW_LOCK=0`` turns it off.
"""
from __future__ import annotations

import argparse
import errno
import fcntl
import json
import os
import random
import signal
import socket
import stat
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SELF_HOSTED_DIR = "/private/var/mgt-ci/locks"
LOCK_NAME = "macos-window.lock"
DEFAULT_WAIT_SECONDS = 1800.0
# Below the 45-minute job timeout of the local test child, above any single
# test seen so far (the slowest local test took about 3 minutes).
DEFAULT_MAX_HOLD_SECONDS = 2400.0
DEFAULT_REPORT_SECONDS = 60.0
TERMINATE_GRACE_SECONDS = 10.0
EXIT_LOCK_UNAVAILABLE = 73  # EX_CANTCREAT: the shared lock cannot be opened.
EXIT_WAIT_TIMEOUT = 75  # EX_TEMPFAIL: the lock was not free in time.
EXIT_HOLD_TIMEOUT = 124  # Same as timeout(1): the test held the lock too long.


def log(message: str) -> None:
    print(f"window-lock: {message}", flush=True)


def lock_directory(environ=os.environ, platform=sys.platform) -> Path | None:
    """Return the lock directory, or None when no lock is needed here."""
    if environ.get("MGT_MAC_WINDOW_LOCK", "1") == "0":
        return None
    explicit = environ.get("MGT_MAC_LOCK_DIR", "")
    if explicit:
        return Path(explicit)
    if environ.get("RUNNER_ENVIRONMENT") == "self-hosted" and platform == "darwin":
        return Path(DEFAULT_SELF_HOSTED_DIR)
    return None


def seconds(environ, name: str, default: float) -> float:
    raw = environ.get(name, "")
    if not raw:
        return default
    value = float(raw)
    if not value > 0:
        raise ValueError(f"{name} must be a positive number of seconds, got {raw!r}")
    return value


def needs_lock(test: str | None) -> bool:
    """Undeclared tests may open windows; only a literal 'none' opts out."""
    if not test:
        return True
    sys.path.insert(0, str(ROOT / "Tools"))
    from test_platform import windows_for_test

    return windows_for_test(Path(test)) != "none"


def open_lock(directory: Path) -> int:
    """Open the lock file without following links; create private files if missing."""
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = directory.lstat()
    if not stat.S_ISDIR(info.st_mode):
        raise OSError(errno.ENOTDIR, "lock directory is not a real directory", str(directory))
    if info.st_mode & 0o002 and not info.st_mode & stat.S_ISVTX:
        raise OSError(errno.EPERM, "lock directory is world-writable without the sticky bit", str(directory))
    flags = os.O_RDWR | os.O_CREAT | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(directory / LOCK_NAME, flags, 0o600)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise OSError(errno.EINVAL, "lock path is not a regular file", str(directory / LOCK_NAME))
    return fd


def holder_description(fd: int) -> str:
    try:
        raw = os.pread(fd, 4096, 0).decode("utf-8", "replace")
        owner = json.loads(raw) if raw.strip() else {}
    except (OSError, ValueError):
        return "an unknown holder"
    if not isinstance(owner, dict) or not owner:
        return "an unknown holder"
    since = owner.get("acquired_at")
    held = f", held {int(time.time() - since)}s" if isinstance(since, (int, float)) else ""
    return (f"{owner.get('runner') or owner.get('host', '?')} pid {owner.get('pid', '?')}"
            f" (run {owner.get('run') or '-'}, {owner.get('label') or '-'}{held})")


def write_owner(fd: int, label: str, environ=os.environ) -> None:
    owner = {
        "pid": os.getpid(),
        "host": socket.gethostname(),
        "runner": environ.get("RUNNER_NAME", ""),
        "run": "/".join(filter(None, (environ.get("GITHUB_RUN_ID", ""), environ.get("GITHUB_RUN_ATTEMPT", "")))),
        "job": environ.get("GITHUB_JOB", ""),
        "label": label,
        "acquired_at": time.time(),
    }
    data = (json.dumps(owner, sort_keys=True) + "\n").encode("utf-8")
    os.ftruncate(fd, 0)
    os.pwrite(fd, data, 0)


def acquire(fd: int, label: str, wait: float, report: float, sleep=time.sleep, clock=time.monotonic) -> float | None:
    """Take the lock within ``wait`` seconds; return the seconds waited or None."""
    started = clock()
    next_report = started
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return clock() - started
        except BlockingIOError:
            pass
        now = clock()
        if now - started >= wait:
            log(f"gave up on {label} after {int(now - started)}s; still held by {holder_description(fd)}")
            return None
        if now >= next_report:
            log(f"waiting for {label}; held by {holder_description(fd)}")
            next_report = now + report
        sleep(min(1.0 + random.random(), max(0.05, wait - (now - started))))


def exit_status(returncode: int) -> int:
    """Report a child killed by a signal the way a shell does (128 + signal)."""
    return 128 - returncode if returncode < 0 else returncode


def call(command: list[str]) -> int:
    return exit_status(subprocess.call(command))


def run_child(command: list[str], max_hold: float, label: str) -> int:
    child = subprocess.Popen(command)
    forwarded = {"signal": None}

    def forward(signum, _frame):
        forwarded["signal"] = signum
        if child.poll() is None:
            child.send_signal(signum)

    previous = {sig: signal.signal(sig, forward) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    try:
        try:
            return exit_status(child.wait(timeout=max_hold))
        except subprocess.TimeoutExpired:
            log(f"{label} held the lock longer than {int(max_hold)}s; stopping it so other jobs can run")
            child.terminate()
            try:
                child.wait(timeout=TERMINATE_GRACE_SECONDS)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
            return EXIT_HOLD_TIMEOUT
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def run(command: list[str], test: str | None, label: str, environ=os.environ) -> int:
    label = label or test or " ".join(command)
    directory = lock_directory(environ)
    if directory is None:
        return call(command)
    if not needs_lock(test):
        log(f"{label} declares MGT_MACOS_WINDOWS = 'none'; running without the lock")
        return call(command)
    wait = seconds(environ, "MGT_MAC_LOCK_WAIT_SECONDS", DEFAULT_WAIT_SECONDS)
    max_hold = seconds(environ, "MGT_MAC_LOCK_MAX_HOLD_SECONDS", DEFAULT_MAX_HOLD_SECONDS)
    report = seconds(environ, "MGT_MAC_LOCK_REPORT_SECONDS", DEFAULT_REPORT_SECONDS)
    try:
        fd = open_lock(directory)
    except OSError as error:
        print(f"::error title=macOS window lock unavailable::{error}; not running {label}",
              flush=True)
        return EXIT_LOCK_UNAVAILABLE
    try:
        waited = acquire(fd, label, wait, report)
        if waited is None:
            return EXIT_WAIT_TIMEOUT
        write_owner(fd, label, environ)
        log(f"acquired for {label} after {waited:.0f}s wait")
        held = time.monotonic()
        try:
            return run_child(command, max_hold, label)
        finally:
            os.ftruncate(fd, 0)
            log(f"released after {time.monotonic() - held:.0f}s")
    finally:
        os.close(fd)


def status(environ=os.environ) -> int:
    directory = lock_directory(environ)
    if directory is None:
        print("window lock is off here")
        return 0
    path = directory / LOCK_NAME
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0))
    except FileNotFoundError:
        print(f"free ({path} does not exist yet)")
        return 0
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"held by {holder_description(fd)}")
            return 1
        print("free")
        return 0
    finally:
        os.close(fd)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="action", required=True)
    runner = commands.add_parser("run", help="run a command under the window lock")
    runner.add_argument("--test", help="test path whose MGT_MACOS_WINDOWS declaration decides the lock")
    runner.add_argument("--label", default="", help="name shown in lock log lines")
    runner.add_argument("command", nargs=argparse.REMAINDER, help="-- command [args...]")
    commands.add_parser("status", help="print who holds the lock; exit 1 when held")
    args = parser.parse_args(argv)
    if args.action == "status":
        return status()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("run needs a command after --")
    try:
        return run(command, args.test, args.label)
    except (ValueError, SyntaxError) as error:
        print(f"window-lock: {error}", file=sys.stderr, flush=True)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
