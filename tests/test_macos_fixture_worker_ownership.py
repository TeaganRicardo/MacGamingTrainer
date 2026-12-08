"""Foundation workers remain owned after their Swift fixture exits."""

MGT_PLATFORM = "macos"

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


SWIFT_FIXTURE = r'''
import Foundation
import Darwin

func emit(_ message: String, error: Bool = false) {
    let handle = error ? FileHandle.standardError : FileHandle.standardOutput
    handle.write(Data((message + "\n").utf8))
}

func fail(_ message: String) -> Never {
    emit(message, error: true)
    exit(70)
}

func waitForFile(_ url: URL) {
    let deadline = ProcessInfo.processInfo.systemUptime + 5.0
    while !FileManager.default.fileExists(atPath: url.path) {
        if ProcessInfo.processInfo.systemUptime >= deadline {
            fail("fixture readiness timed out: \(url.lastPathComponent)")
        }
        Thread.sleep(forTimeInterval: 0.005)
    }
}

let executable = CommandLine.arguments[1]
let script = CommandLine.arguments[2]
let folder = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
let mode = CommandLine.arguments[4]
let exitStatus = CommandLine.arguments[5]
let identity = folder.appendingPathComponent("fixture.json")
let ready = folder.appendingPathComponent("worker.json")
var record = ["pid": Int(getpid()), "group": Int(getpgrp()), "session": Int(getsid(0))]

do {
    try JSONSerialization.data(withJSONObject: record).write(to: identity, options: .atomic)
    // The harness releases this only once watchdog communication has begun.
    waitForFile(folder.appendingPathComponent("release"))
    let worker = Process()
    worker.executableURL = URL(fileURLWithPath: executable)
    worker.arguments = ["-u", script, ready.path, mode, exitStatus]
    worker.standardOutput = FileHandle.standardOutput
    worker.standardError = FileHandle.standardError
    try worker.run()
    record["worker_pid"] = Int(worker.processIdentifier)
    try JSONSerialization.data(withJSONObject: record).write(to: identity, options: .atomic)
    waitForFile(ready)
    emit("fixture-output")
    emit("fixture-error", error: true)

    if mode == "orphan" {
        try "parent-exited".write(to: folder.appendingPathComponent("phase"),
                                atomically: true, encoding: .utf8)
        exit(0)
    }
    var sibling: Process?
    if mode == "terminate" {
        let companion = Process()
        companion.executableURL = URL(fileURLWithPath: executable)
        let siblingReady = folder.appendingPathComponent("sibling.json")
        companion.arguments = ["-u", script, siblingReady.path, "sibling", exitStatus]
        companion.standardOutput = FileHandle.standardOutput
        companion.standardError = FileHandle.standardError
        try companion.run()
        sibling = companion
        record["sibling_pid"] = Int(companion.processIdentifier)
        try JSONSerialization.data(withJSONObject: record).write(to: identity, options: .atomic)
        waitForFile(siblingReady)
        worker.terminate()
    }
    worker.waitUntilExit()
    emit("foundation-wait-finished")
    if mode == "terminate" {
        guard worker.terminationReason == .uncaughtSignal,
              worker.terminationStatus == SIGTERM else {
            fail("Process.terminate() did not deliver SIGTERM: \(worker.terminationStatus)")
        }
        emit("foundation-terminate-signal:\(worker.terminationStatus)")
        guard let sibling = sibling, sibling.isRunning else {
            fail("terminating the first worker stopped its sibling")
        }
        // A post-termination reply proves the sibling still executes; an
        // asynchronous Process.isRunning update alone could lag its death.
        try "probe".write(to: folder.appendingPathComponent("sibling.probe"),
                          atomically: true, encoding: .utf8)
        waitForFile(folder.appendingPathComponent("sibling.alive"))
        guard sibling.isRunning else {
            fail("sibling exited before its explicit termination")
        }
        emit("foundation-sibling-survived")
        sibling.terminate()
        sibling.waitUntilExit()
        guard sibling.terminationReason == .uncaughtSignal,
              sibling.terminationStatus == SIGTERM else {
            fail("sibling did not receive its own explicit SIGTERM")
        }
        emit("foundation-sibling-reaped")
        exit(0)
    }
    guard worker.terminationReason == .exit else {
        fail("worker did not exit normally")
    }
    exit(worker.terminationStatus)
} catch {
    fail("Foundation fixture failed: \(error)")
}
'''

PYTHON_WORKER = '''
import json
import os
from pathlib import Path
import signal
import sys
import time

ready = Path(sys.argv[1])
mode = sys.argv[2]
signal.signal(signal.SIGTERM, signal.SIG_IGN if mode == "orphan" else signal.SIG_DFL)
print("worker-output", flush=True)
print("worker-error", file=sys.stderr, flush=True)
record = {"pid": os.getpid(), "group": os.getpgrp(), "session": os.getsid(0)}
pending = ready.with_suffix(".pending")
pending.write_text(json.dumps(record), encoding="utf-8")
pending.replace(ready)
if mode == "complete":
    raise SystemExit(int(sys.argv[3]))
if mode == "sibling":
    probe = ready.with_suffix(".probe")
    deadline = time.monotonic() + 60
    while not probe.exists():
        if time.monotonic() >= deadline:
            raise SystemExit("sibling liveness probe timed out")
        time.sleep(0.005)
    ready.with_suffix(".alive").touch()
time.sleep(60)
'''


def read_record(path):
    return json.loads(path.read_text(encoding="utf-8"))


def owned_worker_running(pid, worker_script, ready):
    # Inspect only the PID returned by this Foundation Process. Its unique
    # temporary argv must still match before any fallback signal is allowed.
    result = subprocess.run(
        ["/bin/ps", "-ww", "-p", str(pid), "-o", "stat=,command="],
        capture_output=True, text=True, check=False, timeout=2,
    )
    state, _, command = result.stdout.strip().partition(" ")
    return bool(state and not state.startswith("Z")
                and str(worker_script) in command and str(ready) in command)


def wait_for_worker_exit(pid, worker_script, ready):
    deadline = time.monotonic() + 2.0
    while owned_worker_running(pid, worker_script, ready):
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.01)
    return True


def run_case(binary, worker_script, folder, environment, mode, exit_status, unrelated):
    folder.mkdir()
    command = [str(binary), policy.FixtureWorker(sys.executable), str(worker_script),
               str(folder), mode, str(exit_status)]
    launches = []
    fixtures = []
    real_popen = subprocess.Popen

    def launch(argv, **kwargs):
        process = real_popen(argv, **kwargs)
        launches.append(process)
        if argv[0] == str(binary):
            fixtures.append(process)
            communicate = process.communicate

            def communicate_after_release(*args, **options):
                (folder / "release").touch()
                return communicate(*args, **options)

            process.communicate = communicate_after_release
        return process

    try:
        # Only the launch barrier is instrumented. Foundation creates and
        # signals its real Process, and real pipes exercise watchdog drainage.
        with patch.object(policy.subprocess, "Popen", launch), \
             redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            try:
                budget_seconds = 2.0 if mode == "orphan" else 8.0
                outcome = policy.run_watchdog(
                    command,
                    budget=policy.FixtureBudget(f"fixture.foundation-worker.{mode}", "test", budget_seconds),
                    env=environment, environ=environment, phase_file=folder / "phase",
                    capture_output=True, text=True, check=True,
                )
            except (policy.FixtureWatchdogExpired, subprocess.CalledProcessError) as error:
                outcome = error

        details = f"{outcome!r}\nstdout={outcome.stdout!r}\nstderr={outcome.stderr!r}"
        assert (folder / "worker.json").exists(), f"Foundation worker never became ready: {details}"
        fixture = read_record(folder / "fixture.json")
        worker = read_record(folder / "worker.json")
        assert len(fixtures) == 1 and fixture["pid"] == fixtures[0].pid
        assert fixture["group"] == os.getpgrp(), "Swift fixture changed its inherited group"
        assert fixture["session"] == os.getsid(0), "Swift fixture changed its inherited session"
        assert worker["pid"] == fixture["worker_pid"], "launcher changed Foundation's child PID"
        assert worker["session"] == fixture["session"], "worker changed its inherited session"
        assert worker["group"] == worker["pid"] != fixture["group"], \
            "launcher changed Foundation's native child group"
        assert wait_for_worker_exit(worker["pid"], worker_script, folder / "worker.json"), \
            "watchdog left a Foundation worker alive"
        assert unrelated.poll() is None, "watchdog signalled an unrelated process"
        assert all(process.returncode is not None for process in launches), \
            "watchdog did not reap its fixture and group anchor"
        stdout, stderr = outcome.stdout or "", outcome.stderr or ""
        assert "worker-output\n" in stdout and "fixture-output\n" in stdout, details
        assert "worker-error\n" in stderr and "fixture-error\n" in stderr, details

        if mode == "orphan":
            assert isinstance(outcome, policy.FixtureWatchdogExpired), details
            assert outcome.phase == "parent-exited"
            assert fixtures[0].returncode == 0, "Swift fixture did not exit before its worker"
        else:
            assert "foundation-wait-finished\n" in stdout, details
            if exit_status:
                assert isinstance(outcome, subprocess.CalledProcessError), details
                assert outcome.returncode == exit_status
            else:
                assert isinstance(outcome, subprocess.CompletedProcess), details
                assert outcome.returncode == 0
            if mode == "terminate":
                assert f"foundation-terminate-signal:{int(signal.SIGTERM)}\n" in stdout, details
                assert "foundation-sibling-survived\n" in stdout, details
                assert "foundation-sibling-reaped\n" in stdout, details
                sibling = read_record(folder / "sibling.json")
                assert sibling["pid"] == fixture["sibling_pid"] != worker["pid"]
                assert sibling["group"] == sibling["pid"] != worker["group"], \
                    "launcher changed the sibling's native child group"
                assert sibling["session"] == worker["session"]
                assert wait_for_worker_exit(sibling["pid"], worker_script, folder / "sibling.json"), \
                    "Foundation did not stop its explicitly terminated sibling"
    finally:
        for process in launches:
            if process.poll() is None:
                process.kill()
            process.wait(timeout=2)
        identity = folder / "fixture.json"
        record = read_record(identity) if identity.exists() else {}
        for key, name in (("worker_pid", "worker.json"), ("sibling_pid", "sibling.json")):
            pid, ready = record.get(key), folder / name
            if pid is not None and owned_worker_running(pid, worker_script, ready):
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                assert wait_for_worker_exit(pid, worker_script, ready), \
                    "fallback cleanup could not stop the exact fixture worker"


def main():
    if sys.platform != "darwin":
        raise SystemExit("macOS-only Foundation worker ownership test")
    with tempfile.TemporaryDirectory(prefix="mgt-foundation-workers-") as temporary:
        folder = Path(temporary)
        home = folder / "home"
        home.mkdir()
        temporary_files = folder / "tmp"
        temporary_files.mkdir()
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           TMPDIR=str(temporary_files), MGT_FIXTURE_TIMINGS=str(folder / "timings.jsonl"))
        source = folder / "fixture.swift"
        source.write_text(SWIFT_FIXTURE, encoding="utf-8")
        binary = folder / "fixture"
        worker_script = folder / "worker.py"
        worker_script.write_text(PYTHON_WORKER, encoding="utf-8")
        with patch.dict(os.environ, environment, clear=True):
            subprocess.run(
                ["xcrun", "swiftc", str(source), "-module-cache-path", str(folder / "module-cache"),
                 "-o", str(binary)],
                env=environment, check=True, text=True, timeout=60,
            )
            unrelated = subprocess.Popen(
                [sys.executable, "-I", "-S", "-c", "import time; time.sleep(60)"],
                env=environment, stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            try:
                for mode, status in (("complete", 0), ("complete", 7), ("terminate", 0), ("orphan", 0)):
                    run_case(binary, worker_script, folder / f"{mode}-{status}",
                             environment, mode, status, unrelated)
            finally:
                if unrelated.poll() is None:
                    unrelated.terminate()
                try:
                    unrelated.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    unrelated.kill()
                    unrelated.wait(timeout=2)
    print("macos_foundation_fixture_worker_ownership_ok")


if __name__ == "__main__":
    main()
