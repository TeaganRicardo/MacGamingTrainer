"""Exercise BackendProcess pipe lifetime and stdout ordering with one portable build."""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import unittest

from swift_test_compiler import compile_swift_test, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]
SWIFT = ROOT / "tests/fixtures/swift"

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
    def ignore_term(*_):
        sys.stderr.write('tail-stop\n')
        sys.stderr.flush()
    signal.signal(signal.SIGTERM, ignore_term)
    print(json.dumps({'mode': mode}), flush=True)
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


class BackendProcessLifecycle(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.python = shutil.which("python3")
        swiftc = shutil.which("swiftc")
        if not cls.python or not swiftc:
            raise RuntimeError("swiftc and python3 required")
        cache = tempfile.TemporaryDirectory(prefix="mgt-backend-lifecycle-")
        cls.addClassCleanup(cache.cleanup)
        cls.binary = Path(cache.name) / "lifecycle"
        compile_swift_test(
            modules=[portable_runtime_core_module(ROOT)],
            harness_sources=[SWIFT / "BackendProcessLifecycle.swift"],
            output=cls.binary, swiftc=swiftc, cwd=ROOT,
        )

    def test_pipe_lifetime(self):
        with tempfile.TemporaryDirectory(prefix="mgt-backend-pipe-") as directory:
            worker = Path(directory) / "worker.py"
            worker.write_text(PIPE_WORKER, encoding="utf-8")
            try:
                result = subprocess.run(
                    [self.binary, "pipe", self.python, worker], cwd=ROOT,
                    capture_output=True, text=True, timeout=25,
                )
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
                    result = subprocess.run(
                        [self.binary, "stdout", self.python, worker], timeout=25,
                        capture_output=True, text=True,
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


if __name__ == "__main__":
    unittest.main(verbosity=2)
