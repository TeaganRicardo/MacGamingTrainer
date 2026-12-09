import io
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.sidecar import (
    JsonLineSidecarClient,
    SidecarStartError,
    SidecarTerminalError,
    serve_jsonl_requests,
)


class FakeProcess:
    def __init__(self, replies=b""):
        self.stdin = io.BytesIO()
        self.stdout = io.BytesIO(replies)
        self.terminated = False
        self.killed = False

    def poll(self):
        return -15 if self.terminated or self.killed else None

    def terminate(self):
        self.terminated = True

    def kill(self):
        self.killed = True

    def wait(self, timeout=None):
        return self.poll()


def factory_for(process):
    def create(*args, **kwargs):
        return process
    return create


process = FakeProcess(b'{"id":"1","result":{"ok":true}}\n')
client = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1.0, process_factory=factory_for(process))
reply = client.request("ping", {"value": 7})
assert reply["result"] == {"ok": True}
request = json.loads(process.stdin.getvalue())
assert request == {"id": "1", "method": "ping", "params": {"value": 7}}
assert client.started

# A child with its own pending native cleanup must receive EOF without being
# killed by generic client shutdown, and this connection cannot be reused.
cleanup_process = FakeProcess(b'{"id":"1","result":true}\n')
cleanup_client = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1,
                                     process_factory=factory_for(cleanup_process), child_owns_cleanup=True)
cleanup_client.request('prepare')
cleanup_client.close()
assert cleanup_process.stdin.closed and cleanup_process.stdout.closed
assert not cleanup_process.terminated and not cleanup_process.killed
assert not cleanup_client.started
lost_cleanup_process = FakeProcess(b'{"id":"wrong","result":true}\n')
cleanup_client = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1,
                                     process_factory=factory_for(lost_cleanup_process), child_owns_cleanup=True)
try:
    cleanup_client.request('mutate', outcome_unknown_on_loss=True)
except SidecarTerminalError:
    pass
else:
    raise AssertionError('lost cleanup ownership reply was accepted')
assert cleanup_client.terminal and not cleanup_client.started
assert lost_cleanup_process.stdin.closed and lost_cleanup_process.stdout.closed
assert not lost_cleanup_process.terminated and not lost_cleanup_process.killed


class StalledCleanupProcess(FakeProcess):
    def __init__(self, replies=b""):
        super().__init__(replies)
        self.exited = False
        self.wait_timeouts = []

    def poll(self):
        if self.exited:
            return 0
        return -9 if self.killed else None

    def terminate(self):
        assert self.stdin.closed, "worker must receive EOF before termination"
        super().terminate()

    def wait(self, timeout=None):
        self.wait_timeouts.append(timeout)
        if self.poll() is None:
            raise subprocess.TimeoutExpired("fake", timeout)
        return self.poll()


def tracked_cleanup_client(process):
    return JsonLineSidecarClient(
        ["fake"],
        reply_timeout_seconds=1,
        process_factory=factory_for(process),
        child_owns_cleanup=True,
        child_cleanup_pending=False,
    )


def test_cleanup_quarantines_lost_attachment_until_worker_exits():
    process = StalledCleanupProcess()
    client = tracked_cleanup_client(process)
    client.start()
    client.protect_child_cleanup()
    with patch.object(client, "_readline", side_effect=TimeoutError("lost attachment reply")):
        try:
            client.request("attach", outcome_unknown_on_loss=True, allow_start=False)
        except SidecarTerminalError as error:
            assert error.outcome_unknown
        else:
            raise AssertionError("lost attachment reply was accepted")
    assert client.terminal and not client.started and client.cleanup_quarantined
    assert process.stdin.closed and process.stdout.closed
    assert not process.terminated and not process.killed and process.wait_timeouts == []
    # Polling the retired child observes exit without ever signalling it.
    process.exited = True
    assert not client.cleanup_quarantined
    client.close()
    assert not process.terminated and not process.killed


def test_cleanup_reaps_only_never_attached_or_confirmed_detached_worker():
    for attached in (False, True):
        process = StalledCleanupProcess(b'{"id":"1","result":true}\n')
        client = tracked_cleanup_client(process)
        client.start()
        if attached:
            client.protect_child_cleanup()
            assert client.request("detach", allow_start=False)["result"] is True
            client.confirm_child_cleanup()
        client.close()
        assert not client.started and not client.cleanup_quarantined
        assert process.terminated and process.killed and process.stdout.closed
        assert process.wait_timeouts == [1.0, 1.0]


test_cleanup_quarantines_lost_attachment_until_worker_exits()
test_cleanup_reaps_only_never_attached_or_confirmed_detached_worker()

with tempfile.TemporaryDirectory(prefix='sidecar-child-cleanup-') as directory:
    completed = Path(directory) / 'completed'
    children = []
    def start_cleanup_child(*args, **kwargs):
        child = subprocess.Popen(*args, **kwargs)
        children.append(child)
        return child
    source = '''import json,sys,time
from pathlib import Path
request=json.loads(sys.stdin.readline())
print(json.dumps({'id':request['id'],'result':True}),flush=True)
sys.stdin.read()
time.sleep(0.05)
Path(sys.argv[1]).write_text('cleanup completed')
'''
    child_cleanup = JsonLineSidecarClient([sys.executable, '-u', '-c', source, str(completed)],
                                         reply_timeout_seconds=2, child_owns_cleanup=True,
                                         process_factory=start_cleanup_child)
    child_cleanup.request('prepare')
    child_cleanup.close()
    assert children[0].wait(timeout=3) == 0
    assert completed.read_text() == 'cleanup completed'

# A child that exits between requests has no in-flight result to distrust. Reap
# it and start a fresh child instead of turning a known crash into a terminal
# request outcome.
restart_first = FakeProcess(b'{"id":"1","result":"first"}\n')
restart_second = FakeProcess(b'{"id":"2","result":"second"}\n')
restart_processes = [restart_first, restart_second]


def restart_factory(*args, **kwargs):
    return restart_processes.pop(0)


restartable = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1.0, process_factory=restart_factory)
assert restartable.request("observe")["result"] == "first"
restart_first.terminated = True
assert restartable.request("observe")["result"] == "second"
assert not restart_processes

# A caller with its own handshake must be able to forbid a transparent restart
# between handshake and method dispatch. Losing that established child is then
# a terminal request-seam failure rather than a method sent to an unverified child.
handshake_first = FakeProcess(b'{"id":"1","result":"hello"}\n')
handshake_second = FakeProcess(b'{"id":"2","result":"must-not-run"}\n')
handshake_processes = [handshake_first, handshake_second]


def handshake_factory(*args, **kwargs):
    return handshake_processes.pop(0)


handshaken = JsonLineSidecarClient(
    ["fake"],
    reply_timeout_seconds=1.0,
    process_factory=handshake_factory,
)
assert handshaken.request("hello")["result"] == "hello"
handshake_first.terminated = True
try:
    handshaken.request("mutate", outcome_unknown_on_loss=True, allow_start=False)
except SidecarTerminalError as error:
    assert error.outcome_unknown is False, 'no bytes crossed the stopped handshake seam'
else:
    raise AssertionError("handshake-protected request restarted an unverified child")
assert len(handshake_processes) == 1, "allow_start=False still spawned a replacement child"

mismatch_process = FakeProcess(b'{"id":"wrong","result":true}\n')
mismatch = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1.0, process_factory=factory_for(mismatch_process))
try:
    mismatch.request("ping")
except SidecarTerminalError as error:
    assert error.outcome_unknown is False
    assert "identity mismatch" in str(error)
else:
    raise AssertionError("reply identity mismatch was accepted")
assert mismatch.terminal
assert mismatch_process.terminated or mismatch_process.killed

lost_process = FakeProcess(b"")
lost = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1.0, process_factory=factory_for(lost_process))
try:
    lost.request("mutate", outcome_unknown_on_loss=True)
except SidecarTerminalError as error:
    assert error.outcome_unknown is True
else:
    raise AssertionError("lost mutating reply was not outcome-unknown")
try:
    lost.request("observe")
except SidecarTerminalError as error:
    assert error.outcome_unknown is True, "terminal outcome-unknown trust was not sticky"
else:
    raise AssertionError("terminal sidecar was reused")

oversized_process = FakeProcess(b"x" * 65 + b"\n")
oversized = JsonLineSidecarClient(
    ["fake"],
    reply_timeout_seconds=1.0,
    process_factory=factory_for(oversized_process),
    max_line_bytes=64,
)
try:
    oversized.request("ping")
except SidecarTerminalError as error:
    assert "exceeded" in str(error)
else:
    raise AssertionError("oversized reply was accepted")


class InterruptingOutput:
    def readline(self, size=-1):
        raise KeyboardInterrupt()


interrupted_process = FakeProcess()
interrupted_process.stdout = InterruptingOutput()
interrupted = JsonLineSidecarClient(["fake"], reply_timeout_seconds=1.0, process_factory=factory_for(interrupted_process))
try:
    interrupted.request("observe")
except KeyboardInterrupt:
    pass
else:
    raise AssertionError("sidecar interruption was swallowed")
assert interrupted_process.terminated or interrupted_process.killed
assert not interrupted.started
assert interrupted.terminal, 'interruption discarded terminal trust state'
try:
    interrupted.request('observe')
except SidecarTerminalError:
    pass
else:
    raise AssertionError('interrupted sidecar was restarted')

deadline_process = FakeProcess()
deadline_interrupted = JsonLineSidecarClient(['fake'], reply_timeout_seconds=1,
    process_factory=factory_for(deadline_process))
with patch('core.sidecar.time.monotonic', side_effect=KeyboardInterrupt):
    try:
        deadline_interrupted.request('mutate', outcome_unknown_on_loss=True)
    except KeyboardInterrupt:
        pass
    else:
        raise AssertionError('deadline interruption was replaced or swallowed')
assert deadline_interrupted.terminal and not deadline_interrupted.started
try:
    deadline_interrupted.request('observe')
except SidecarTerminalError as error:
    assert not error.outcome_unknown, 'deadline interruption sent no request bytes'
else:
    raise AssertionError('deadline-interrupted client was restarted')

# The internal deadline includes pipe backpressure, bounded by an independent
# test-process watchdog so a regression cannot hang the contract suite.
backpressure = r'''
import sys, time
sys.path.insert(0, sys.argv[1])
from core.sidecar import JsonLineSidecarClient, SidecarTerminalError
client = JsonLineSidecarClient([sys.executable, '-c', 'import time; time.sleep(10)'], reply_timeout_seconds=0.05)
started = time.monotonic()
try:
    client.request('mutate', {'payload': 'x' * 1_000_000}, outcome_unknown_on_loss=True)
except SidecarTerminalError as error:
    assert error.outcome_unknown and client.terminal
    assert time.monotonic() - started < 1.0
else:
    raise AssertionError('backpressure did not time out')
finally:
    client.close()
'''
subprocess.run([sys.executable, '-c', backpressure, str(ROOT / 'Backend')], check=True, timeout=2)

state_calls = []
def state_projection():
    state_calls.append(True)
    if len(state_calls) == 1:
        raise RuntimeError('post-dispatch projection failed')
    return {}
projection_output = io.BytesIO()
try:
    serve_jsonl_requests(io.BytesIO(b'{"id":"projection","method":"mutate"}\n'), projection_output,
        lambda method, params: {'committed': True}, error_payload=lambda error: {'message': str(error)},
        state=state_projection)
except RuntimeError as error:
    assert str(error) == 'post-dispatch projection failed'
else:
    raise AssertionError('successful dispatch projection failure became an ordinary action error')
assert projection_output.getvalue() == b''


class PipeProcess(FakeProcess):
    def __init__(self):
        super().__init__()
        read_fd, self.write_fd = os.pipe()
        self.stdout = os.fdopen(read_fd, "rb", buffering=0)

    def terminate(self):
        super().terminate()
        try:
            os.close(self.write_fd)
        except OSError:
            pass

    def kill(self):
        super().kill()
        try:
            os.close(self.write_fd)
        except OSError:
            pass


timeout_process = PipeProcess()
timed = JsonLineSidecarClient(
    ["fake"],
    process_factory=factory_for(timeout_process),
    reply_timeout_seconds=0.01,
)
try:
    timed.request("observe")
except SidecarTerminalError as error:
    assert error.outcome_unknown is False
    assert "timed out" in str(error)
else:
    raise AssertionError("sidecar reply timeout was not enforced")

partial_process = PipeProcess()
os.write(partial_process.write_fd, b'{"id":"1"')
partial = JsonLineSidecarClient(
    ["fake"],
    process_factory=factory_for(partial_process),
    reply_timeout_seconds=0.01,
)
try:
    partial.request("observe")
except SidecarTerminalError as error:
    assert error.outcome_unknown is False
    assert "timed out" in str(error)
else:
    raise AssertionError("partial sidecar reply escaped the total frame timeout")


recovered_start = FakeProcess(b'{"id":"1","result":"ok"}\n')
start_attempts = 0


def unavailable_then_ready(*args, **kwargs):
    global start_attempts
    start_attempts += 1
    if start_attempts == 1:
        raise OSError("runtime missing")
    return recovered_start


unavailable = JsonLineSidecarClient(
    ["missing"],
    reply_timeout_seconds=1.0,
    process_factory=unavailable_then_ready,
)
try:
    unavailable.request("hello")
except SidecarStartError as error:
    assert "runtime missing" in str(error)
else:
    raise AssertionError("sidecar start failure lost its identity")
assert not unavailable.terminal, "pre-request start failure incorrectly terminated trust"
assert unavailable.request("hello")["result"] == "ok"
assert start_attempts == 2

seen = []


def dispatch(method, params):
    seen.append((method, params))
    return {"method": method}


def error_payload(error):
    return {"code": "invalid", "detail": str(error)}


input_stream = io.StringIO(
    json.dumps({"id": "a", "method": "ping", "params": {"n": 1}}) + "\n"
    + ("x" * 300) + "\n"
)
output_stream = io.StringIO()
serve_jsonl_requests(
    input_stream,
    output_stream,
    dispatch,
    error_payload=error_payload,
    state=lambda: {"ready": True},
    max_line_bytes=256,
)
server_replies = [json.loads(line) for line in output_stream.getvalue().splitlines()]
assert server_replies[0] == {
    "id": "a",
    "result": {"method": "ping"},
    "state": {"ready": True},
}
assert server_replies[1]["id"] is None
assert server_replies[1]["error"]["code"] == "invalid"
assert seen == [("ping", {"n": 1})]

oversized_output = io.StringIO()
try:
    serve_jsonl_requests(
        io.StringIO(json.dumps({"id": "big", "method": "ping"}) + "\n"),
        oversized_output,
        lambda method, params: {"payload": "x" * 512},
        error_payload=error_payload,
        max_line_bytes=256,
    )
except ValueError as error:
    assert "reply exceeded" in str(error)
else:
    raise AssertionError("oversized sidecar reply was emitted")
assert oversized_output.getvalue() == ""

nested_process = FakeProcess(b'{"id":"1","result":{"nested":[{"value":1}]}}\n')
nested_client = JsonLineSidecarClient(['fake'], reply_timeout_seconds=1, process_factory=factory_for(nested_process))
assert nested_client.request('observe')['result'] == {'nested': [{'value': 1}]}
nested_client.close()

# A decoder can fail after a complete reply arrives. Exercise that exception at
# its owning seam with a normal child reply, including cleanup-owned children.
for mutating in (False, True):
    for owns_cleanup in (False, True):
        with tempfile.TemporaryDirectory(prefix='sidecar-decode-loss-') as directory:
            folder = Path(directory)
            children = []

            def start_child(*args, **kwargs):
                child = subprocess.Popen(*args, **kwargs)
                children.append(child)
                return child

            child_source = '''import json,sys
from pathlib import Path
folder=Path(sys.argv[1])
request=json.loads(sys.stdin.readline())
(folder/'request').write_text(request['method'])
print(json.dumps({'id':request['id'],'result':{'nested':[{'value':1}]}}),flush=True)
sys.stdin.read()
(folder/'cleaned').write_text('done')
'''
            decode_client = JsonLineSidecarClient(
                [sys.executable, '-u', '-c', child_source, directory],
                reply_timeout_seconds=2, child_owns_cleanup=owns_cleanup,
                process_factory=start_child,
            )
            with patch('core.sidecar.json.loads', side_effect=RecursionError('decoder limit')):
                try:
                    decode_client.request('mutate' if mutating else 'observe', outcome_unknown_on_loss=mutating)
                except SidecarTerminalError as error:
                    terminal_error = error
                    assert error.outcome_unknown is mutating
                    assert 'invalid JSON' in error.detail
                else:
                    raise AssertionError('decoder failure did not retire the sidecar')
            assert decode_client.terminal and not decode_client.started
            assert children[0].wait(timeout=3) is not None
            assert (folder / 'request').read_text() == ('mutate' if mutating else 'observe')
            if owns_cleanup:
                assert children[0].returncode == 0 and (folder / 'cleaned').read_text() == 'done'
            try:
                decode_client.request('observe')
            except SidecarTerminalError as error:
                assert error is terminal_error and error.outcome_unknown is mutating
            else:
                raise AssertionError('decoder failure allowed another request')
            assert len(children) == 1

# Byte and text stream adapters share the same terminal decoding boundary.
for response in (b'\xff\n', io.StringIO('\ud800\n')):
    process = FakeProcess(response if isinstance(response, bytes) else b'')
    if not isinstance(response, bytes):
        process.stdout = response
    client = JsonLineSidecarClient(['fake'], reply_timeout_seconds=1, process_factory=factory_for(process))
    try:
        client.request('mutate', outcome_unknown_on_loss=True)
    except SidecarTerminalError as error:
        assert error.outcome_unknown and client.terminal and not client.started
        assert 'UTF-8' in error.detail
    else:
        raise AssertionError('invalid text representation escaped terminal decoding')

print("sidecar_protocol_ok")
