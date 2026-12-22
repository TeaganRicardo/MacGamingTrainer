"""Run independent Host process probes with the original hard timeouts."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

PIPE_WORKER = r'''
import argparse, json, os, signal, sys, time
from pathlib import Path
from threading import Event, Thread

p = argparse.ArgumentParser()
p.add_argument('--game', required=True)
mode = p.parse_args().game
if mode in {'inherited', 'continuous'}:
    child = os.fork()
    if child == 0:
        # Retain stdio, not Foundation's private process-exit socket.
        os.closerange(3, os.sysconf('SC_OPEN_MAX'))
        if mode == 'continuous':
            while not Path(__file__ + '.write').exists():
                time.sleep(0.001)
            started = Event()
            def write_forever():
                try:
                    while True:
                        os.write(2, b'x' * 65536)
                        started.set()
                except BrokenPipeError:
                    pass
            for _ in range(4):
                Thread(target=write_forever, daemon=True).start()
            started.wait()
            Path(__file__ + '.writing').touch()
        time.sleep(60)
        os._exit(0)
    with Path(__file__ + '.child').open('a') as stream:
        stream.write(str(child) + '\n')
    print(json.dumps({'mode': mode, 'child': child}), flush=True)
    sys.stderr.write('tail-' + mode + '\n')
    sys.stderr.flush()
    if mode == 'continuous':
        Path(__file__ + '.write').touch()
        while not Path(__file__ + '.writing').exists():
            time.sleep(0.001)
    os._exit(7)
if mode == 'stop':
    # Take TERM with sigwait: a Python handler runs only between bytecodes, so
    # a TERM landing just before sleep's system call would wait out the sleep.
    signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})
    print(json.dumps({'mode': mode}), flush=True)
    signal.sigwait({signal.SIGTERM})
    sys.stderr.write('tail-stop\n')
    sys.stderr.flush()
    # Outlive TERM; only the forced stop ends this worker.
    while True:
        time.sleep(1)
for sequence in range(32):
    print(json.dumps({'mode': mode, 'sequence': sequence, 'payload': 'x' * 512}))
sys.stdout.flush()
sys.stderr.write('tail-' + mode + '\n')
sys.stderr.flush()
os._exit(7)
'''


STDOUT_WORKER = r'''
import argparse, json, os
from pathlib import Path
p = argparse.ArgumentParser()
p.add_argument('--game')
mode = p.parse_args().game
payload = json.dumps({'id': 'valid', 'payload': 'PRIVATE-内容', 'bytes': 999}, ensure_ascii=False).encode()
valid = payload
if mode == 'file-invalid':
    payload = json.dumps({'id': 'valid', 'payload': 'PRIVATE-' + 'x' * 16_000_000}).encode()
    name = 'payload-' + 'a' * 32 + '.json'
    (Path(os.environ['MGT_JSONL_SESSION_V1']) / name).write_bytes(payload)
    valid = json.dumps({'id': 'valid', 'type': 'mgt.file', 'file': name, 'bytes': len(payload)}).encode()
lines = ([b'invalid', valid] if mode == 'invalid-valid' else
         [valid, valid] if mode == 'valid-valid' else [valid, b'invalid'])
with Path(__file__).with_suffix('.counts').open('a') as counts:
    for line in lines:
        if line == valid:
            print(len(payload), len(line) + 1, file=counts)
if mode == 'file-invalid':
    # A consumed descriptor still declares a length but no longer has a payload.
    lines.append(valid)
os.write(1, b'\n'.join(lines) + b'\n')
'''


def run_probe(arguments, *, timeout, env=None, cwd=None):
    # Re-enter just the probe test in a fresh Host process. Separate runs keep
    # process-exit, privacy/profiling and HOME-dependent assertions independent.
    return subprocess.run(
        sys.argv[3:], cwd=cwd, text=True, capture_output=True, timeout=timeout,
        env=dict(os.environ if env is None else env, MGT_HOST_PROCESS_PROBE_ARGS=json.dumps(list(map(str, arguments)))),
    )


class BackendProcessChecks(unittest.TestCase):
    python = sys.executable

    def run_case(self, arguments, expected, *, timeout, env=None):
        proc = run_probe(arguments, cwd=sys.argv[2], timeout=timeout, env=env)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn(expected, proc.stdout)

    def test_pipe_lifetime(self):
        with tempfile.TemporaryDirectory(prefix="mgt-backend-pipe-") as directory:
            worker = Path(directory) / "worker.py"
            worker.write_text(PIPE_WORKER, encoding="utf-8")
            try:
                # Exercise the inherited mask even when the test runner leaves
                # TERM unmasked. Restore this driver's mask after the probe.
                mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})
                try:
                    result = run_probe(["pipe", self.python, worker], cwd=sys.argv[2], timeout=25)
                finally:
                    signal.pthread_sigmask(signal.SIG_SETMASK, mask)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("backend_pipe_lifetime_ok", result.stdout)
            finally:
                child_path = worker.with_suffix(".py.child")
                if child_path.exists():
                    for child in child_path.read_text().splitlines():
                        try:
                            os.kill(int(child), signal.SIGKILL)
                        except ProcessLookupError:
                            pass

    def test_stdout_ordering(self):
        with tempfile.TemporaryDirectory(prefix="mgt-stdout-ordering-") as directory:
            worker = Path(directory) / "worker.py"
            worker.write_text(STDOUT_WORKER, encoding="utf-8")
            for enabled in ("0", "1"):
                with self.subTest(profile_operations=enabled):
                    counts = worker.with_suffix(".counts")
                    counts.write_text("")
                    result = run_probe(
                        ["stdout", self.python, worker], timeout=25,
                        env=dict(os.environ, MGT_PROFILE_OPERATIONS=enabled),
                    )
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    output = result.stdout
                    self.assertIn("backend_stdout_ordering_ok", output)
                    self.assertNotIn("PRIVATE-", output)
                    self.assertNotIn("payload-", output)
                    rows = [json.loads(line.removeprefix("OperationProfile ")) for line in output.splitlines()
                            if line.startswith("OperationProfile ")]
                    if enabled == "0":
                        self.assertEqual(rows, [])
                        continue
                    self.assertEqual([row.get("elapsed_ms") for row in rows if row["phase"] == "host.units"],
                                     [0, 0.125, 1250])
                    self.assertTrue(all(row["schema"] == 2 and "seconds" not in row for row in rows))
                    expected = [tuple(map(int, line.split())) for line in counts.read_text().splitlines()]
                    self.assertEqual(len(expected), 5)
                    self.assertTrue(expected[-1][0] > 16_000_000 > expected[-1][1])
                    decoded = [row for row in rows if row["phase"] == "host.payload_decode"]
                    self.assertEqual([(row["payload_bytes"], row["reply_bytes"]) for row in decoded], expected)

    def test_large_message_lifecycle(self):
        with tempfile.TemporaryDirectory(prefix="mgt-large-message-lifecycle-") as directory:
            folder = Path(directory)
            peer = Path(__file__).with_name("swift_host_transport_peer.py")
            names = ("worker.py", "blocked.py", *(f"invalid-{kind}.py" for kind in (
                "overflow", "nan", "infinity", "key", "utf8", "string", "duplicate-inline", "duplicate-file", "file-length",
            )))
            for name in names:
                shutil.copy2(peer, folder / name)
            try:
                self.run_case(["large", sys.executable, folder], "backend_large_message_lifecycle_ok",
                              timeout=55, env=dict(os.environ, HOME=str(folder)))
            finally:
                child = folder / "child"
                if child.exists():
                    try:
                        os.kill(int(child.read_text()), signal.SIGKILL)
                    except ProcessLookupError:
                        pass


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0], "BackendProcessChecks." + sys.argv[1]], verbosity=2)
