"""Exercise portable Swift Host request handling with one build and isolated cases."""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

from swift_test_compiler import compile_swift_test, portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]

CLIENT_WORKER = r'''
import argparse, json, signal, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
game=args.game
if game == 'timeout':
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
for raw in sys.stdin:
    req=json.loads(raw)
    rid=req.get('id','')
    cmd=req.get('command','')
    if game == 'timeout':
        time.sleep(5)
        continue
    if game == 'malformed':
        print('not-json-at-all', flush=True)
        time.sleep(1)
        continue
    if game == 'huge':
        sys.stdout.write('x' * 10000)
        sys.stdout.flush()
        time.sleep(1)
        continue
    if game == 'exit':
        sys.exit(7)
    def reply(reply_id):
        print(json.dumps({
            'type':'result', 'id':reply_id, 'protocolVersion':99 if game == 'mismatch' else 6,
            'moduleProtocolVersion':1, 'gameID':game, 'ok':True,
            'result':{'command':cmd}
        }), flush=True)
    if game == 'wrong_then_right':
        reply('wrong-id')
        time.sleep(0.05)
        reply(rid)
        continue
    if cmd == 'hold':
        time.sleep(0.20)
    elif cmd == 'first':
        time.sleep(0.05)
    reply(rid)
'''


REPLY_WORKER = r'''
import argparse, json, sys
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
previous_reply = None
for raw in sys.stdin:
    req=json.loads(raw)
    command=req['command']
    envelope = {
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,
    }
    if 'receipt' in req['params']:
        reply = {**envelope, **req['params']['receipt']}
        if command == 'fail':
            previous_reply = reply
        print(json.dumps(reply), flush=True)
        continue
    if command == 'status' and previous_reply is not None:
        print(json.dumps(previous_reply), flush=True)
    result = {'snapshots':[{'id':'snap-1'}]} if command == 'core.save.list' else {'connected':True}
    print(json.dumps({**envelope, 'ok':True, 'result':result, 'targetScope': {'kind': 'observation'}}), flush=True)
'''


SESSION_WORKER = r'''
import argparse, json, os, sys, time
from pathlib import Path
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
log_path=Path(os.environ['MGT_DEV8_WORKER_LOG'])
scratch=log_path.parent

def record(command):
    with log_path.open('a', encoding='utf-8') as f:
        f.write(command + '\n')
        f.flush()

for raw in sys.stdin:
    req=json.loads(raw)
    command=req.get('command','')
    record(command)
    if command == 'held-sibling-read':
        (scratch / 'sibling-reading').touch()
        deadline = time.monotonic() + 10
        while not (scratch / 'release-sibling').exists():
            if time.monotonic() >= deadline:
                sys.exit('sibling read was not released')
            time.sleep(0.01)
    if command == 'commit-before-exit':
        with (scratch / 'synthetic-save').open('ab') as save:
            save.write(b'committed\n')
        sys.exit(7)
    if command in {'crash', 'quit-crash'}:
        sys.exit(7)
    if command == 'hang':
        time.sleep(5)
        continue
    if command == 'slow':
        time.sleep(0.20)
    if command in {'unknown-reply', 'read-only-unknown'}:
        print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6,
            'moduleProtocolVersion':5, 'gameID':args.game, 'ok':False,
            'error':{'code':'outcome_unknown', 'presentation':'host.backend.error.outcomeUnknown'},
            'state':{'lastAction':{'requestId':req['id'], 'command':command, 'outcome':'outcome_unknown'}}}), flush=True)
        continue
    print(json.dumps({
        'type':'result', 'id':req.get('id',''), 'protocolVersion':6,
        'moduleProtocolVersion':5, 'gameID':args.game, 'ok':True,
        'result':{'command':command}
    }), flush=True)
    if command == 'receipt-then-exit':
        sys.exit(7)
'''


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


LARGE_WORKER = r'''
import json, os, pathlib, signal, struct, sys, time
directory = pathlib.Path(os.environ['MGT_JSONL_SESSION_V1'])
with (pathlib.Path(__file__).parent / 'sessions.jsonl').open('a') as log:
    log.write(json.dumps(str(directory)) + '\n')
if pathlib.Path(__file__).name == 'blocked.py':
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    child = os.fork()
    if child == 0:
        os.closerange(3, os.sysconf('SC_OPEN_MAX'))
        time.sleep(30)
        os._exit(0)
    (pathlib.Path(__file__).parent / 'child').write_text(str(child))
    (pathlib.Path(__file__).parent / 'ready').write_text('ready')
    time.sleep(30)
    raise SystemExit(0)
invalid_replies = {
    'invalid-overflow.py': b'1e309',
    'invalid-nan.py': b'NaN',
    'invalid-infinity.py': b'Infinity',
    'invalid-key.py': b'{1:2}',
    'invalid-utf8.py': b'"\xff"',
    'invalid-string.py': b'"\\uZZZZ"',
}
if pathlib.Path(__file__).name in invalid_replies:
    request = json.loads(sys.stdin.readline())
    prefix = json.dumps({'type': 'result', 'id': request['id'], 'protocolVersion': 6,
                         'moduleProtocolVersion': 1, 'gameID': 'fixture', 'ok': True})[:-1]
    sys.stdout.buffer.write(prefix.encode() + b', "result":{"value":'
                            + invalid_replies[pathlib.Path(__file__).name] + b'}}\n')
    sys.stdout.buffer.flush()
    sys.stdin.read()
    raise SystemExit(0)
sys.path.insert(0, BACKEND_PATH)
from core.adapter import GameAdapter, GameAdapterContext
import core.server as server
class Fixture(GameAdapter):
    def __init__(self):
        super().__init__(GameAdapterContext('fixture', 'Fixture', 1, None, {}))
        self.calls = 0
    def dispatch(self, command, params, request_id):
        self.calls += 1
        result = {'payload': params.get('payload'), 'calls': self.calls}
        if 'numbers' in params:
            result['numbers'] = params['numbers']
            result['numberBits'] = [format(struct.unpack('>Q', struct.pack('>d', value))[0], 'x')
                                    for value in params['numbers']]
            result['negativeZero'] = -0.0
            # A full typed save detail nests an entries array per table.
            detail = -0.0
            for level in reversed(range(250)):
                detail = {'entries': [level, detail]}
            result['detail'] = detail
            result['integerMetadata'] = params['integerMetadata']
            result['integerTypes'] = [type(value) is int for value in params['integerMetadata'].values()]
            result['witnessContent'] = {'n': '0', 's:n': {'n': '1'}, '\u0301key': '\u0301value',
                                        'values': [True, False, None, '{"n":"0"}']}
        return result
    def close(self):
        pass
server.available_games = lambda: []
server.create_adapter = lambda game_id: Fixture()
server.main()
'''


STDERR_WORKER = r'''
import argparse
import sys

p = argparse.ArgumentParser()
p.add_argument("--game", required=True)
p.parse_args()

sys.stderr.write("X" * 4_000_000)
sys.stderr.flush()
'''


class BackendHostLifecycle(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.python = shutil.which("python3")
        swiftc = shutil.which("swiftc")
        if not cls.python or not swiftc:
            raise RuntimeError("swiftc and python3 required")
        scratch = tempfile.TemporaryDirectory(prefix="mgt-host-lifecycle-")
        cls.addClassCleanup(scratch.cleanup)
        folder = Path(scratch.name)
        cls.binary = folder / "Lifecycle"
        harness = folder / "Lifecycle.swift"
        # Keep the Swift cases editable in place but compile a single harness.
        # Diagnostics continue to report the checked-in path and line number.
        fixtures = [
            Path("tests/fixtures/swift") / name for name in (
                "BackendHostLifecycle.swift", "BackendProcessLifecycle.swift", "BackendTransportLimits.swift",
            )
        ]
        harness.write_text("\n".join(
            f"#sourceLocation(file: {json.dumps(str(path))}, line: 1)\n"
            + (ROOT / path).read_text(encoding="utf-8") + "#sourceLocation()"
            for path in fixtures
        ), encoding="utf-8")
        compile_swift_test(
            modules=[portable_runtime_core_module(ROOT)],
            harness_sources=[
                ROOT / "ContractFixtures/reference_module/frontend/Generated/ReferenceFixtureCommand.generated.swift",
                harness,
            ],
            output=cls.binary, swiftc=swiftc, cwd=ROOT,
        )

    def run_case(self, arguments, expected, *, timeout=20, env=None):
        proc = subprocess.run(
            [self.binary, *arguments], cwd=ROOT, text=True, capture_output=True, timeout=timeout, env=env,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn(expected, proc.stdout)

    def test_client_reliability(self):
        with tempfile.TemporaryDirectory(prefix="mgt-async-client-") as root:
            worker = Path(root) / "worker.py"
            worker.write_text(CLIENT_WORKER, encoding="utf-8")
            self.run_case(["client", self.python, worker], "backend_client_reliability_ok")

    def test_reply_callbacks(self):
        with tempfile.TemporaryDirectory(prefix="mgt-reply-callbacks-") as root:
            worker = Path(root) / "worker.py"
            worker.write_text(REPLY_WORKER, encoding="utf-8")
            vectors = ROOT / "tests/fixtures/backend_receipts.json"
            self.run_case(["reply", self.python, worker, vectors], "backend_reply_callbacks_ok", timeout=10)

    def test_session_recovery(self):
        with tempfile.TemporaryDirectory(prefix="mgt-session-recovery-") as root:
            td = Path(root)
            worker = td / "worker.py"
            command_log = td / "commands.log"
            worker.write_text(SESSION_WORKER, encoding="utf-8")
            env = dict(os.environ, MGT_DEV8_WORKER_LOG=str(command_log), MGT_DEV8_PYTHON=self.python)
            self.run_case(["session", worker], "backend_session_recovery_ok", env=env)
            commands = command_log.read_text(encoding='utf-8').splitlines()
            if commands.count('hang') != 1:
                raise AssertionError(f'outcome-unknown timeout request was replayed: {commands!r}')
            if (commands.count('held-sibling-read') != 1 or commands.count('commit-before-exit') != 1
                    or (td / 'synthetic-save').read_bytes() != b'committed\n'):
                raise AssertionError(f'peer recovery duplicated a request or local write: {commands!r}')
            if commands.count('crash') != 1:
                raise AssertionError(f'crash request was replayed: {commands!r}')
            if 'ping-after-stop' in commands:
                raise AssertionError(f'unavailable request reached a stopped worker: {commands!r}')
            if 'rejected-after-crash' in commands:
                raise AssertionError(f'same-target request reached recovered worker: {commands!r}')
            if 'invalid-before-write' in commands:
                raise AssertionError(f'encoding rejection reached worker: {commands!r}')
            if any(command in commands for command in ('queued-after-unknown', 'queued-during-unknown-status', 'stale-queued-target')) or commands.count('unknown-reply') != 2:
                raise AssertionError(f'unknown reply replayed or released queued target work: {commands!r}')
            if commands.count('set_enabled') != 1:
                raise AssertionError(f'detached durable edit was blocked or its connected counterpart executed: {commands!r}')
            for required in ('ping-after-crash', 'ping-after-timeout', 'ping-after-manual', 'independent-across-target', 'fresh-target-ping'):
                if commands.count(required) != 1:
                    raise AssertionError(f'missing/duplicate post-recovery request {required}: {commands!r}')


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

    def test_stderr_backpressure(self):
        with tempfile.TemporaryDirectory(prefix="mgt-backend-stderr-") as directory:
            worker = Path(directory) / "worker.py"
            worker.write_text(STDERR_WORKER, encoding="utf-8")
            self.run_case(["stderr", self.python, worker], "backend_stderr_backpressure_ok", timeout=10)

    def test_large_message_lifecycle(self):
        with tempfile.TemporaryDirectory(prefix="mgt-large-message-lifecycle-") as directory:
            folder = Path(directory)
            source = "BACKEND_PATH = " + repr(str(ROOT / "Backend")) + "\n" + LARGE_WORKER
            names = ("worker.py", "blocked.py", *(f"invalid-{kind}.py" for kind in (
                "overflow", "nan", "infinity", "key", "utf8", "string",
            )))
            for name in names:
                (folder / name).write_text(source, encoding="utf-8")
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
    unittest.main(verbosity=2)
