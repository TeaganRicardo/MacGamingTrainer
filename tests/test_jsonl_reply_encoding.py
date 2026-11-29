"""The wire boundary encodes one immutable reply for delivery and replay."""
import json
import logging
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import GameAdapter, GameAdapterContext
from core.protocol import HOST_PROTOCOL_VERSION, JsonlRequestRouter
from core.server import process_line
from core.framing import JsonLineFileSession


class PayloadAdapter(GameAdapter):
    def __init__(self, size):
        super().__init__(GameAdapterContext(
            game_id="encoding_fixture", display_name="Encoding Fixture",
            module_protocol_version=3, module_dir=ROOT, public_metadata={},
        ))
        self.result = {"text": "雪 λ", "values": list(range(size))}
        self.calls = 0

    def dispatch(self, command, params, request_id):
        self.calls += 1
        if command == "nonfinite":
            return {"value": float("nan")}
        return self.result

    def close(self):
        pass


with tempfile.TemporaryDirectory(prefix="mgt-reply-encoding-") as temporary:
    for size in (2, 50000):
        adapter = PayloadAdapter(size)
        router = JsonlRequestRouter(adapter, save_data_root=Path(temporary) / str(size))
        request = json.dumps({"id": "one-shot", "command": "payload", "params": {}})
        original_dumps = json.dumps
        response_encodes = []

        def count_response_encodes(value, *args, **kwargs):
            # The request fingerprint is separate. Count every traversal of
            # the successful response body, including pre-validation copies.
            if value is adapter.result or (isinstance(value, dict) and "result" in value):
                response_encodes.append(value)
            return original_dumps(value, *args, **kwargs)

        with patch("json.dumps", side_effect=count_response_encodes):
            first = process_line(router, request)
            assert len(response_encodes) == 1, len(response_encodes)
            decoded = json.loads(first)
            assert decoded["result"] == adapter.result
            assert decoded["protocolVersion"] == HOST_PROTOCOL_VERSION
            assert decoded["gameID"] == "encoding_fixture" and decoded["moduleProtocolVersion"] == 3
            decoded["result"]["values"].append(-1)
            adapter.result["values"].append(-2)
            assert process_line(router, request) == first
            assert adapter.calls == 1 and len(response_encodes) == 1

        conflict = json.loads(process_line(router, json.dumps({
            "id": "one-shot", "command": "payload", "params": {"different": True},
        })))
        assert conflict["error"]["code"] == "duplicate_conflict" and adapter.calls == 1
        invalid = json.dumps({"id": "bad-result", "command": "nonfinite", "params": {}})
        logging.disable(logging.CRITICAL)
        try:
            error = process_line(router, invalid)
            assert process_line(router, invalid) == error
        finally:
            logging.disable(logging.NOTSET)
        failure = json.loads(error)
        assert failure["id"] == "bad-result" and failure["error"]["code"] == "outcome_unknown"
        assert failure["error"]["outcomeUnknown"] and failure["error"]["terminal"]
        assert "non-JSON-safe" in failure["error"]["diagnostic"]
        assert adapter.calls == 2

    # An optional state observation must not mask an already executed command's
    # terminal outcome or prevent its immutable reply from being cached.
    adapter = PayloadAdapter(2)
    router = JsonlRequestRouter(adapter, save_data_root=Path(temporary) / "error-state")
    request = json.dumps({"id": "state-failure", "command": "nonfinite", "params": {}})
    with patch.object(adapter, "state_for_error", side_effect=RuntimeError("observation unavailable")):
        logging.disable(logging.CRITICAL)
        try:
            first = process_line(router, request)
            assert process_line(router, request) == first
            for malformed in (
                {"id": "bad-command", "command": ""},
                {"id": "bad-params", "command": "payload", "params": []},
            ):
                rejected = json.loads(process_line(router, json.dumps(malformed)))
                assert rejected["id"] == malformed["id"]
                assert rejected["error"]["code"] == "invalid_request"
        finally:
            logging.disable(logging.NOTSET)
    failure = json.loads(first)
    assert failure["id"] == "state-failure" and failure["ok"] is False
    assert failure["error"]["code"] == "outcome_unknown"
    assert failure["error"]["outcomeUnknown"] and failure["error"]["terminal"]
    assert "non-JSON-safe" in failure["error"]["diagnostic"]
    assert "state" not in failure and adapter.calls == 1

    with patch.object(adapter, "state_for_error", return_value={"connected": True}):
        logging.disable(logging.CRITICAL)
        try:
            observed = json.loads(process_line(router, json.dumps({
                "id": "state-available", "command": "nonfinite", "params": {},
            })))
        finally:
            logging.disable(logging.NOTSET)
    assert observed["state"] == {"connected": True}
    assert observed["error"]["code"] == "outcome_unknown" and adapter.calls == 2

WORKER = r'''
import sys
sys.path.insert(0, BACKEND_PATH)
from core.adapter import GameAdapter, GameAdapterContext
from core.errors import PresentableError
import core.server as server

class Fixture(GameAdapter):
    def __init__(self):
        super().__init__(GameAdapterContext('encoding_fixture', 'Encoding Fixture', 3, None, {}))
        self.calls = 0
        self.invalid_state = False

    def dispatch(self, command, params, request_id):
        self.calls += 1
        self.invalid_state = command == 'error-state'
        if command == 'result':
            return {'text': chr(0xd800)}
        if command.startswith('error-'):
            error = PresentableError('fixture_failure', 'fixture.error.failed')
            field = command.removeprefix('error-')
            if field == 'arguments':
                error.arguments = [chr(0xd800)]
            elif field == 'recovery_path':
                error.code = 'rollback_failed'
                error.recovery_path = chr(0xd800)
            elif field != 'state':
                setattr(error, field, chr(0xd800))
            raise error
        return {'text': params['text'], 'calls': self.calls}

    def state_for_error(self):
        return {'text': chr(0xd800)} if self.invalid_state else None

    def close(self):
        pass

server.create_adapter = lambda game_id: Fixture()
server.main(['--game', 'encoding_fixture'])
'''


# Exercise the real server through strict byte pipes, including file-framed
# requests and replies. Each invalid response must leave a replayable receipt
# and allow a subsequent valid record to be read by this same worker.
with tempfile.TemporaryDirectory(prefix="mgt-reply-utf8-") as temporary:
    root = Path(temporary)
    worker = root / 'worker.py'
    worker.write_text('BACKEND_PATH = ' + repr(str(ROOT / 'Backend')) + '\n' + WORKER)
    for framed in (False, True):
        home = root / ('framed' if framed else 'inline')
        home.mkdir()
        environment = dict(os.environ, HOME=str(home), TMPDIR=str(home), PYTHONIOENCODING='utf-8:strict')
        environment.pop('MGT_JSONL_SESSION_V1', None)
        session = None
        if framed:
            directory = home / 'session'
            directory.mkdir()
            (directory / 'session.json').write_text(json.dumps({
                'version': 1, 'inlineBytes': 4096, 'hostPID': os.getpid(),
            }))
            environment['MGT_JSONL_SESSION_V1'] = str(directory)
            session = JsonLineFileSession(directory)
        process = subprocess.Popen(
            [sys.executable, '-u', str(worker)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, env=environment,
        )

        def exchange(identity, command, **params):
            # Padding exercises request file framing without changing the
            # invalid scalar being checked at the router boundary.
            request = {'id': identity, 'command': command, 'params': dict(params, padding='x' * 5000)}
            encoded = json.dumps(request)
            control = session.encode(encoded, identity) if session is not None else encoded
            process.stdin.write(control.encode('utf-8') + b'\n')
            process.stdin.flush()
            assert select.select([process.stdout], [], [], 5)[0], 'worker did not reply'
            raw = process.stdout.readline(65537)
            assert raw.endswith(b'\n'), raw
            raw.decode('utf-8', errors='strict')
            return session.decode(raw) if session is not None else json.loads(raw)

        try:
            rejected = exchange(chr(0xd800), 'echo', text='ignored')
            assert rejected['id'] is None and rejected['error']['code'] == 'invalid_request'
            rejected = exchange('invalid-params', 'echo', text=chr(0xd800))
            assert rejected['id'] == 'invalid-params' and rejected['error']['code'] == 'invalid_request'
            valid_text = '雪 λ 😀' * 1000
            accepted = exchange('first-valid', 'echo', text=valid_text)
            assert accepted['result'] == {'text': valid_text, 'calls': 1}, accepted

            terminal_commands = ('result', 'error-code', 'error-presentation', 'error-diagnostic',
                                 'error-arguments', 'error-recovery_path')
            for command in terminal_commands:
                first = exchange(command, command)
                assert first['id'] == command and first['error']['code'] == 'outcome_unknown', first
                assert first['error']['outcomeUnknown'] and first['error']['terminal'], first
                assert exchange(command, command) == first

            state_error = exchange('invalid-state', 'error-state')
            assert state_error['error']['code'] == 'fixture_failure' and 'state' not in state_error
            assert exchange('invalid-state', 'error-state') == state_error
            accepted = exchange('after-errors', 'echo', text=valid_text)
            assert accepted['result'] == {'text': valid_text, 'calls': len(terminal_commands) + 3}, accepted
            assert exchange('hello-after', 'hello')['ok'] is True
            process.stdin.close()
            assert process.wait(timeout=5) == 0
            if session is not None:
                assert not list(session.directory.glob('payload-*.json'))
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
            if session is not None:
                session.close()

print("jsonl_reply_encoding_ok")
