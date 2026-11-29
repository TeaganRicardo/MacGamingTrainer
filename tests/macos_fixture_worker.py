"""Retain a Foundation worker's original group before executing its payload."""
import fcntl
import os
import signal
import subprocess
import sys
import time
from contextlib import contextmanager
from pathlib import Path


REGISTRATION_SECONDS = 2.0


@contextmanager
def registration_lock(request):
    lock_path = request.with_suffix(".lock")
    with lock_path.open("r+") as gate:
        fcntl.flock(gate, fcntl.LOCK_EX)
        retained, current = os.fstat(gate.fileno()), lock_path.stat()
        if (retained.st_dev, retained.st_ino) != (current.st_dev, current.st_ino):
            raise RuntimeError("worker group registration lock was replaced")
        yield gate


def pin_group(request):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    # Keep this exact inode open until exit. Removing its pathname cannot let
    # the pin bypass an anchor that is still holding the original join lock.
    with request.with_suffix(".lock").open("x+") as gate:
        fcntl.flock(gate, fcntl.LOCK_EX)
        gate.write("open")
        gate.flush()
        request.with_suffix(".pinned").write_text(str(os.getpid()), encoding="ascii")
        fcntl.flock(gate, fcntl.LOCK_UN)
        deadline = time.monotonic() + REGISTRATION_SECONDS
        while (request.parent / "open").exists() and time.monotonic() < deadline:
            if any(request.with_suffix(suffix).exists() for suffix in (".run", ".failed", ".cancel")):
                break
            time.sleep(0.01)
        fcntl.flock(gate, fcntl.LOCK_EX)
        gate.seek(0)
        gate.write("closed")
        gate.truncate()
        gate.flush()
        try:
            request.with_suffix(".closed").touch()
        except FileNotFoundError:
            pass


def anchor_group(group, request):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    try:
        with registration_lock(request) as gate:
            if (gate.read() != "open" or not (request.parent / "open").is_file()
                    or not request.with_suffix(".pinned").is_file()
                    or request.read_text(encoding="ascii") != str(group)):
                raise RuntimeError("worker group registration already closed")
            os.setpgid(0, group)
            request.with_suffix(".anchored").touch(exist_ok=False)
        os.read(0, 1)
    except (OSError, RuntimeError) as error:
        request.with_suffix(".failed").write_text(str(error), encoding="utf-8")
        raise SystemExit(1) from None


def main():
    if sys.argv[1] == "--pin":
        pin_group(Path(sys.argv[2]))
        return
    if sys.argv[1] == "--anchor":
        anchor_group(int(sys.argv[2]), Path(sys.argv[3]))
        return
    owner_path, executable, *arguments = sys.argv[1:]
    directory = Path(owner_path)
    owner_open = directory / "open"
    pin = None
    request = directory / (os.urandom(16).hex() + ".request")
    failure_message = None
    try:
        group = os.getpgrp()
        if group != os.getpid():
            raise RuntimeError("fixture worker requires its native private group")
        pin = subprocess.Popen(
            [sys.executable, "-I", "-S", __file__, "--pin", str(request)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        deadline = time.monotonic() + REGISTRATION_SECONDS
        for suffix in (".pinned", ".run"):
            acknowledgement = request.with_suffix(suffix)
            while not acknowledgement.exists():
                failure = request.with_suffix(".failed")
                if failure.exists():
                    raise RuntimeError(failure.read_text(encoding="utf-8"))
                if (not owner_open.exists() or request.with_suffix(".closed").exists()
                        or time.monotonic() >= deadline):
                    raise RuntimeError("fixture owner closed before worker launch")
                time.sleep(0.01)
            if not owner_open.exists():
                raise RuntimeError("fixture owner closed before worker launch")
            if suffix == ".pinned":
                pending = request.with_suffix(".pending")
                pending.write_text(str(group), encoding="ascii")
                pending.replace(request)
    except (OSError, ValueError, RuntimeError) as error:
        failure_message = str(error)
    finally:
        if pin is not None:
            if failure_message is not None:
                try:
                    request.with_suffix(".cancel").touch()
                except FileNotFoundError:
                    pass
            try:
                pin.wait(timeout=REGISTRATION_SECONDS)
                if pin.returncode != 0:
                    failure_message = failure_message or "worker group pin failed"
            except subprocess.TimeoutExpired:
                # A pin cannot be killed while an anchor holds its join lock.
                # Cancellation is already published; it exits when that join
                # finishes or the owner stops the exact pending anchor.
                failure_message = failure_message or "worker group handoff did not finish"
    if failure_message is not None:
        raise SystemExit(f"fixture worker ownership unavailable: {failure_message}") from None
    os.execv(executable, [executable, *arguments])


if __name__ == "__main__":
    main()
