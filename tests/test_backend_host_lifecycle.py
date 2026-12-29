# mgt-test: macos
"""Exercise macOS Swift Host request handling with one build and isolated cases."""

import json
import os
import select
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from swift_build import build_probe

ROOT = Path(__file__).resolve().parents[1]

REPLY_WORKER = r'''
import argparse, json, sys
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
previous_reply = None
for raw in sys.stdin:
    req=json.loads(raw)
    command=req['command']
    if command == 'hello':
        print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6,
            'moduleProtocolVersion':5, 'gameID':args.game, 'ok':True,
            'result':{'backendVersion':'fixture', 'hostProtocolVersion':6, 'game':{'id':args.game}}}), flush=True)
        continue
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
    if command == 'fixture_edit':
        result = {'workbench': {'connected': False, 'controls': {}}, 'edited': req['params']}
    scope = 'independent' if command == 'fixture_edit' else 'observation'
    print(json.dumps({**envelope, 'ok':True, 'result':result, 'targetScope': {'kind': scope}}), flush=True)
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
    if command == 'hello':
        if args.game == 'hello-exit':
            sys.exit(1)
        result = {} if args.game == 'hello-empty' else {
            'backendVersion':'fixture', 'hostProtocolVersion':6, 'game':{'id':args.game}}
        print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6,
            'moduleProtocolVersion':5, 'gameID':args.game, 'ok':True, 'result':result}), flush=True)
        continue
    record(command)
    if command.startswith('terminal-') or command == 'core.runtime.recover_outcome':
        with (scratch / 'terminal-trace.jsonl').open('a', encoding='utf-8') as trace:
            trace.write(json.dumps(req) + '\n')
    terminal = scratch / 'terminal-request.json'
    if command == 'terminal-write':
        if terminal.exists():
            sys.exit('terminal mutation was replayed')
        terminal.write_text(json.dumps({'id': req['id'], 'effectCount': 1}), encoding='utf-8')
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
            'error':{'code':'outcome_unknown','presentation':'host.backend.error.outcomeUnknown',
                     'completedUnconfirmed': True},
            'state':{'lastAction':{'requestId':req['id'],'command':command,'outcome':'outcome_unknown'}},
            'targetScope':{'kind':'process','pid':4242}}), flush=True)
        continue
    physical = scratch / 'physical-request.json'
    if command == 'terminal-physical-write':
        physical.write_text(json.dumps({'id': req['id'], 'effectCount': 1}), encoding='utf-8')
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
            'error':{'code':'outcome_unknown','presentation':'host.backend.error.targetOutcomeUnknown'},
            'targetScope':{'kind':'process','pid':4242}}), flush=True)
        continue
    if command == 'terminal-physical-earlier':
        earlier = json.loads(physical.read_text(encoding='utf-8'))['id']
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
            'error':{'code':'outcome_unknown','presentation':'host.backend.error.targetOutcomeUnknown',
                     'earlierAction':True,'earlierRequestID':earlier},
            'targetScope':{'kind':'process','pid':4242}}), flush=True)
        continue
    if command == 'terminal-earlier-refusal':
        earlier=json.loads(terminal.read_text(encoding='utf-8'))['id']
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
            'error':{'code':'outcome_unknown','presentation':'host.backend.error.outcomeUnknown',
                     'earlierAction':True,'earlierRequestID':earlier,'completedUnconfirmed':True},
            'targetScope':{'kind':'process','pid':4242}}), flush=True)
        continue
    if command == 'terminal-read':
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
            'result':{'connected':True,'observation':req['id'],'pid':4242},
            'targetScope':{'kind':'process','pid':4242}}), flush=True)
        continue
    if command == 'terminal-read-exit':
        sys.exit(7)  # The actual trusted read lost its worker before a reply.
    if command == 'terminal-unavailable-read':
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
            'error':{'code':'waiting','presentation':'fixture.waiting'},
            'targetScope':{'kind':'observation'}}), flush=True)
        continue
    if command == 'core.runtime.recover_outcome' and terminal.exists():
        result = {'requestId':req['params']['requestId'],'settled':False}
        if physical.exists() and json.loads(physical.read_text(encoding='utf-8'))['id'] == result['requestId']:
            # The original dispatch is conclusively over; its effect is not proven.
            result['releasedUnconfirmed'] = True
        print(json.dumps({'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
            'result':result,'targetScope':{'kind':'independent'}}), flush=True)
        continue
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
    if command == 'refused-by-earlier':
        print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6,
            'moduleProtocolVersion':5, 'gameID':args.game, 'ok':False,
            'error':{'code':'outcome_unknown', 'presentation':'host.backend.error.outcomeUnknown',
                     'earlierAction':True}}), flush=True)
        continue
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


# Exits while a trusted request is in flight, and answers the Host's outcome
# recovery as the scratch "mode" file says. Every request is logged in order.
OUTCOME_WORKER = r'''
import argparse, json, os, sys, time
from pathlib import Path
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
scratch = Path(os.environ['MGT_OUTCOME_SCRATCH'])

def reply(req, **fields):
    print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6, 'moduleProtocolVersion':5,
                      'gameID':args.game, **fields}), flush=True)

for raw in sys.stdin:
    req = json.loads(raw)
    command = req.get('command', '')
    if command == 'hello':
        print(json.dumps({'type':'result', 'id':req['id'], 'protocolVersion':6,
            'moduleProtocolVersion':5, 'gameID':args.game, 'ok':True,
            'result':{'backendVersion':'fixture', 'hostProtocolVersion':6, 'game':{'id':args.game}}}), flush=True)
        continue
    with (scratch / 'commands.jsonl').open('a', encoding='utf-8') as log:
        log.write(json.dumps({'id': req['id'], 'command': command, 'params': req.get('params', {})}) + '\n')
    if command == 'mutate-then-exit':
        sys.exit(7)
    if command == 'core.runtime.recover_outcome':
        mode = (scratch / 'mode').read_text(encoding='utf-8').strip()
        if mode == 'crash':
            sys.exit(9)
        if mode == 'waiting-once':
            (scratch / 'mode').write_text('settle', encoding='utf-8')
            reply(req, ok=False, error={'code': 'waiting', 'presentation': 'fixture.waiting'})
            continue
        if mode == 'hold':
            (scratch / 'holding').touch()
            deadline = time.monotonic() + 10
            while not (scratch / 'release').exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            mode = 'settle'
        requested = req['params']['requestId']
        echoed = 'another-request' if mode == 'other-request' else requested
        result = {'requestId': echoed, 'settled': mode not in {'refuse', 'not-started'}}
        if mode == 'not-started':
            result['releasedNotStarted'] = True
        elif mode == 'contradictory':
            result['releasedUnconfirmed'] = True
        elif mode == 'integer':
            result['settled'] = 1
        elif mode == 'incomplete':
            result = {'requestId': echoed, 'releasedNotStarted': True}
        if mode == 'missing-scope':
            reply(req, ok=True, result=result)
        else:
            scope = 'observation' if mode == 'wrong-scope' else 'independent'
            reply(req, ok=True, result=result, targetScope={'kind': scope})
        continue
    reply(req, ok=True, result={'command': command})
'''


LIFECYCLE_WORKER = r'''
import json, os, sys, time
from pathlib import Path
sideband = Path(os.environ['MGT_JSONL_SESSION_V1']) / 'lifecycle-v1.json'
def record(text):
    with Path(__file__).with_name('commands.log').open('a') as log: log.write(text + '\n')
identity = dict(protocolVersion=6, moduleProtocolVersion=5, gameID='test')
def emit(row):
    print(json.dumps(row), flush=True)
def event(ticket, seq, signal):
    emit(dict(type='lifecycle', subscription=ticket, sequence=seq, signal=signal, **identity))
def reply(req, body):
    emit(dict(type='result', id=req['id'], ok=True, result=body, **identity))
for raw in sys.stdin:
    req=json.loads(raw)
    command=req['command']
    ticket=json.loads(sideband.read_bytes()) if sideband.exists() else None
    record(command + (f" pid={ticket.get('pid')}" if ticket else ''))
    if command == 'hello':
        if ticket: first=new=ticket['subscription']
        reply(req, dict(backendVersion='fixture', hostProtocolVersion=6, game={'id':'test'}, lifecycleEventsVersion=1))
        if not ticket: continue
        event(first, 1, 'observationAvailable')
        event(first, 2, 'runtimeReset')
    elif command == 'held':
        event(first, 3, 'roomLoaded')
        deadline=time.monotonic()+4
        while time.monotonic()<deadline:
            new=json.loads(sideband.read_bytes())['subscription']
            if new != first: break
            time.sleep(0.005)
        else: raise AssertionError('target sideband waited for the outstanding business reply')
        event(first, 4, 'bootReady') # Retired target, never admitted.
        event(new, 1, 'observationAvailable')
        event(new, 2, 'runtimeReset')
        event(new, 2, 'runtimeReady') # Duplicate sequence, never admitted.
        event(new, 3, 'runtimeReady')
        reply(req, {'business': True})
    elif command == 'crash': sys.exit(7)
    elif command == 'ping': reply(req, {'business': True})
    elif command == 'gap':
        event(new, 5, 'bootReady') # Skipped a possible reset.
        reply(req, {'business': False})
    else: raise AssertionError(command)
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
                "BackendHostLifecycle.swift",
            )
        ]
        harness.write_text("\n".join(
            f"#sourceLocation(file: {json.dumps(str(path))}, line: 1)\n"
            + (ROOT / path).read_text(encoding="utf-8") + "#sourceLocation()"
            for path in fixtures
        ), encoding="utf-8")
        from command_metadata import parse_command_contract
        from generate_module_commands import render_manifest_commands
        declaration = ROOT / "ContractFixtures/reference_module/module.json"
        raw = json.loads(declaration.read_bytes())
        spec = parse_command_contract(raw)
        assert spec is not None
        binding = folder / "ReferenceFixtureCommand.swift"
        binding.write_text(render_manifest_commands(declaration, raw, spec, worker=False))
        build_probe("backend_host_lifecycle",
            core=True,
                harness_sources=[
                binding,
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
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

    def test_lifecycle_event_admission(self):
        with tempfile.TemporaryDirectory(prefix="mgt-lifecycle-admission-") as root:
            worker = Path(root) / "worker.py"
            worker.write_text(LIFECYCLE_WORKER, encoding="utf-8")
            self.run_case(["lifecycle-events", self.python, worker], "backend_lifecycle_event_admission_ok")
            # A recovered Worker with a subscription gets a greeting of its own
            # and nothing sent before; one without a subscription gets nothing.
            # The log-history source withholds replacement PIDs. A process-
            # bound source preserves exact discovered/replacement PIDs.
            self.assertEqual((Path(root) / "commands.log").read_text().splitlines(), [
                "hello pid=42", "held pid=42", "gap pid=None", "hello pid=None",
                "hello pid=None", "ping pid=None", "ping pid=43", "ping pid=44",
                "hello", "crash"])

    def test_target_ownership_across_hosts(self):
        with tempfile.TemporaryDirectory(prefix="mgt-host-lease-") as directory:
            args = [self.binary, "ownership", directory, "fixture.one"]
            with subprocess.Popen([*args, "hold"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as owner:
                try:
                    self.assertTrue(select.select([owner.stdout], [], [], 10)[0], "owner did not acquire its lease")
                    self.assertEqual(owner.stdout.readline().strip(), "acquired")
                    self.run_case(args[1:], f"occupied:{owner.pid}")
                    self.run_case(["ownership", directory, "fixture.two"], "acquired")
                finally:
                    owner.communicate(input="release\n", timeout=10)
                self.assertEqual(owner.returncode, 0)
            self.run_case(args[1:], "acquired")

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
            if any(command in commands for command in ('initial-failure-mutation', 'coalesced-before-greeting', 'stale-before-greeting', 'queued-after-unknown', 'queued-during-unknown-status', 'stale-queued-target')) or commands.count('unknown-reply') != 2:
                raise AssertionError(f'unknown reply replayed or released queued target work: {commands!r}')
            if commands.count('set_enabled') != 1:
                raise AssertionError(f'detached durable edit was blocked or its connected counterpart executed: {commands!r}')
            for required in ('ping-after-crash', 'ping-after-timeout', 'ping-after-manual', 'independent-across-target', 'fresh-target-ping'):
                if commands.count(required) != 1:
                    raise AssertionError(f'missing/duplicate post-recovery request {required}: {commands!r}')

    def test_terminal_unknown_availability(self):
        with tempfile.TemporaryDirectory(prefix="mgt-terminal-unknown-") as root:
            scratch = Path(root)
            worker = scratch / "worker.py"
            worker.write_text(SESSION_WORKER, encoding="utf-8")
            env = dict(os.environ, MGT_DEV8_WORKER_LOG=str(scratch / "commands.log"), MGT_DEV8_PYTHON=self.python)
            self.run_case(["terminal-unknown", worker, scratch], "backend_terminal_unknown_availability_ok",
                          env=env, timeout=60)
            rows = [json.loads(line) for line in (scratch / "terminal-trace.jsonl").read_text().splitlines()]
            mutation = [row for row in rows if row["command"] == "terminal-write"]
            self.assertEqual(len(mutation), 1, rows)
            original = mutation[0]["id"]
            self.assertEqual(json.loads((scratch / "terminal-request.json").read_text()),
                             {"id": original, "effectCount": 1})
            self.assertEqual(sum(row["command"] == "terminal-read" for row in rows), 6, rows)
            self.assertEqual(sum(row["command"] == "terminal-read-exit" for row in rows), 1, rows)
            self.assertEqual(sum(row["command"] == "terminal-live-edit" for row in rows), 4, rows)
            self.assertEqual(sum(row["command"] == "terminal-earlier-refusal" for row in rows), 2, rows)
            physical = [row for row in rows if row["command"] == "terminal-physical-write"]
            self.assertEqual(len(physical), 1, rows)
            self.assertEqual(json.loads((scratch / "physical-request.json").read_text()), {"id": physical[0]["id"], "effectCount": 1})
            recovered = [row["params"]["requestId"] for row in rows if row["command"] == "core.runtime.recover_outcome"]
            self.assertEqual(recovered, [physical[0]["id"]], rows)
            for row in rows:
                if row["command"] == "core.runtime.recover_outcome":
                    self.assertEqual(row["params"]["requestId"], physical[0]["id"], rows)
                else:
                    self.assertEqual(row["id"] == original, row["command"] == "terminal-write", rows)

    def test_outcome_recovery(self):
        with tempfile.TemporaryDirectory(prefix="mgt-outcome-recovery-") as root:
            scratch = Path(root)
            worker = scratch / "worker.py"
            worker.write_text(OUTCOME_WORKER, encoding="utf-8")
            env = dict(os.environ, MGT_OUTCOME_SCRATCH=str(scratch), MGT_DEV8_PYTHON=self.python)
            self.run_case(["outcome", worker, scratch], "backend_outcome_recovery_ok", env=env, timeout=90)
            rows = [json.loads(line) for line in (scratch / "commands.jsonl").read_text(encoding="utf-8").splitlines()]
            lost = [row for row in rows if row["command"] == "mutate-then-exit"]
            self.assertEqual([row["params"]["case"] for row in lost],
                             ["proven", "known-no-start", "contradictory", "integer", "incomplete",
                              "missing-scope", "wrong-scope", "other", "refused", "waiting", "replaced", "crashed"], rows)
            # Each lost request is asked about by its own ID, and never sent again.
            expected = {"proven": 1, "known-no-start": 1, "contradictory": 1, "integer": 1, "incomplete": 1,
                        "missing-scope": 1, "wrong-scope": 1, "other": 1, "refused": 1, "waiting": 2,
                        "replaced": 1, "crashed": 1}
            for index, row in enumerate(rows):
                if row["command"] != "mutate-then-exit":
                    continue
                following = []
                for later in rows[index + 1:]:
                    if later["command"] == "mutate-then-exit":
                        break
                    following.append(later)
                asked = [later["params"] for later in following if later["command"] == "core.runtime.recover_outcome"]
                self.assertEqual(asked, [{"requestId": row["id"]}] * expected[row["params"]["case"]], rows)
            for name in ("blocked-missing-scope", "blocked-wrong-scope", "blocked-other", "blocked-refused"):
                self.assertNotIn(name, [row["command"] for row in rows])
            for name in ("after-proven", "after-known-no-start", "fresh-target"):
                self.assertEqual([row["command"] for row in rows].count(name), 1, rows)

    def test_outcome_recovery_needs_module_support(self):
        with tempfile.TemporaryDirectory(prefix="mgt-outcome-unsupported-") as root:
            scratch = Path(root)
            worker = scratch / "worker.py"
            worker.write_text(OUTCOME_WORKER, encoding="utf-8")
            env = dict(os.environ, MGT_OUTCOME_SCRATCH=str(scratch), MGT_DEV8_PYTHON=self.python)
            self.run_case(["outcome-unsupported", worker, scratch], "backend_outcome_recovery_unsupported_ok",
                          env=env, timeout=60)
            commands = [json.loads(line)["command"]
                        for line in (scratch / "commands.jsonl").read_text(encoding="utf-8").splitlines()]
            # The lost request is never resent and the restarted worker is never asked about it.
            self.assertNotIn("core.runtime.recover_outcome", commands)
            self.assertNotIn("blocked-unsupported", commands)
            self.assertEqual(commands.count("mutate-then-exit"), 1, commands)
            self.assertEqual(commands.count("probe"), 1, commands)

    def test_command_admission(self):
        admission_worker = r'''
import argparse, json, os, sys
from pathlib import Path

p = argparse.ArgumentParser()
p.add_argument('manifest')
p.add_argument('--game', required=True)
args = p.parse_args()
manifest = json.loads(Path(args.manifest).read_text(encoding='utf-8'))
assert manifest.get('packSchemaVersion') == 1, manifest
log_path = Path(os.environ['MGT_ADMISSION_WORKER_LOG'])

for raw in sys.stdin:
    req = json.loads(raw)
    command = req.get('command', '')
    if command == 'hello':
        print(json.dumps({
            'type': 'result', 'id': req['id'], 'protocolVersion': 6,
            'moduleProtocolVersion': 5, 'gameID': args.game, 'ok': True,
            'result': {'backendVersion': 'fixture', 'hostProtocolVersion': 6, 'game': {'id': args.game}},
        }), flush=True)
        continue
    with log_path.open('a', encoding='utf-8') as f:
        f.write(command + '\n')
        f.flush()
    print(json.dumps({
        'type': 'result', 'id': req['id'], 'protocolVersion': 6,
        'moduleProtocolVersion': 5, 'gameID': args.game, 'ok': True,
        'result': {'command': command},
    }), flush=True)
'''
        with tempfile.TemporaryDirectory(prefix="mgt-command-admission-") as root:
            scratch = Path(root)
            worker = scratch / "worker.py"
            pack_json = scratch / "pack.json"
            command_log = scratch / "commands.log"
            worker.write_text(admission_worker, encoding="utf-8")
            pack_json.write_text(json.dumps({"packSchemaVersion": 1, "id": "test"}), encoding="utf-8")
            env = dict(os.environ, MGT_ADMISSION_WORKER_LOG=str(command_log))
            self.run_case(
                ["command-admission", self.python, worker, pack_json],
                "backend_command_admission_ok",
                env=env,
            )
            commands = command_log.read_text(encoding="utf-8").splitlines()
            self.assertNotIn("undeclared_cmd", commands)
            self.assertNotIn("trusted_owned", commands)
            self.assertEqual(commands, ["ping", "offline_intent"], commands)


if __name__ == "__main__":
    unittest.main(verbosity=2)
