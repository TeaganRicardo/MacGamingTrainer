"""Supervisor for the opt-in, same-process LLDB interruption check."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path[:0] = [sys.argv[1], str(HERE)]
import lldb  # noqa: E402
from measure import beats, read, wait_for_beats  # noqa: E402

worker, arch, expected = sys.argv[2:]
ticks = Path("ticks")


def process_identity(pid):
    # The supervisor compares one child's UTC start time before and after the
    # interruption; a changed or missing start means the PID was not survived.
    result = subprocess.run(
        ["/bin/ps", "-p", str(pid), "-o", "lstart="],
        capture_output=True, text=True, timeout=2, check=False,
        env={**os.environ, "TZ": "UTC", "LC_ALL": "C"},
    )
    start = " ".join(result.stdout.split())
    return f"ps-utc-v1:{start}" if result.returncode == 0 and start else None


def interrupt(child, phase):
    with subprocess.Popen(
        [worker, arch, "--supervised"],
        text=True,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    ) as probe:
        try:
            assert read(probe) == ["ready", "0"]
            print(expected, file=probe.stdin, flush=True)
            assert read(probe) == ["stopped", str(child.pid)]
            # The 10 ms clock must actually be stopped at this barrier.
            count = len(beats(ticks))
            time.sleep(0.1)
            assert len(beats(ticks)) == count
            if phase == "released":
                print("release", file=probe.stdin, flush=True)
                assert read(probe)[0] == "released"
        finally:
            if probe.poll() is None:
                probe.kill()
        assert probe.wait(timeout=5) < 0


def observe(child):
    # Read only the image identity on the same supervisor child. No command,
    # lease or receipt can be replayed by this observer.
    debugger = lldb.SBDebugger.Create(False)
    try:
        debugger.SetAsync(True)
        target = debugger.CreateTarget("")
        error = lldb.SBError()
        process = target.AttachToProcessWithID(debugger.GetListener(), child.pid, error)
        try:
            if error.Fail() or not process.IsValid():
                raise RuntimeError(str(error))
            image = target.GetModuleAtIndex(0)
            assert process.GetProcessID() == child.pid
            assert image.GetUUIDString() == expected and image.GetTriple().startswith(arch + "-")
        finally:
            if process.IsValid() and process.Detach().Fail():
                raise RuntimeError("observer release failed")
    finally:
        lldb.SBDebugger.Destroy(debugger)


def journey(phase):
    ticks.unlink(missing_ok=True)
    with subprocess.Popen(["./heartbeat"]) as child:
        try:
            wait_for_beats(ticks, 6)
            identity = process_identity(child.pid)
            assert identity
            interrupt(child, phase)
            row = dict(arch=arch, interruptedAt=phase, pid=child.pid, start=identity)
            try:
                wait_for_beats(ticks, len(beats(ticks)) + 6)
            except TimeoutError:
                row["heartbeat"] = "missing"
            else:
                row["heartbeat"] = "resumed"
            assert child.poll() is None and process_identity(child.pid) == identity, row
            observe(child)
            wait_for_beats(ticks, len(beats(ticks)) + 6)
            assert child.poll() is None and process_identity(child.pid) == identity, row
            print(json.dumps(dict(row, pythonObserver="released")), flush=True)
            return row["heartbeat"] == "resumed"
        finally:
            if child.poll() is None:
                child.kill()


error = lldb.SBDebugger.InitializeWithErrorHandling()
if error.Fail():
    raise RuntimeError(str(error))
try:
    results = [journey(phase) for phase in ("stopped", "released")]
finally:
    lldb.SBDebugger.Terminate()
if not all(results):
    raise SystemExit("The target did not resume independently after worker loss")
