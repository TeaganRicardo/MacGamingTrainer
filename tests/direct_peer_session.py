"""Shared fixture-owned Direct target/Worker session setup and JSONL exchange.

Game fixtures keep their own commands, scopes, marker names and timing oracles.
Do not infer game identity or launch a target outside a fixture root here.
"""
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import time

from macos_fixture_policy import read_fixture_line


def direct_session_environment(home, ipc_dir, rendezvous_dir, *, inline_bytes, isolated_home=False):
    """Write the same Host session descriptor and expose its fixture rendezvous."""
    (ipc_dir / "session.json").write_text(
        json.dumps({"version": 1, "inlineBytes": inline_bytes, "hostPID": os.getpid()}),
        encoding="utf-8",
    )
    env = dict(os.environ, HOME=str(home), MGT_JSONL_SESSION_V1=str(ipc_dir),
               MGT_MAILBOX_RENDEZVOUS_DIR=str(rendezvous_dir))
    if isolated_home:
        env.update(CFFIXED_USER_HOME=str(home), TMPDIR=str(home))
    return env


def start_direct_worker(binary, manifest, module_id, *, env, cwd=None, capture_stderr=False):
    return subprocess.Popen([str(binary), str(manifest), "--game", module_id],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE if capture_stderr else None,
                            cwd=cwd, env=env, bufsize=0)


def encode_direct_request(request):
    return json.dumps(request).encode("utf-8") + b"\n"


def write_direct_frame(worker, payload, *, flush=False):
    assert worker.stdin is not None
    worker.stdin.write(payload)
    if flush:
        worker.stdin.flush()


def send_direct_request(worker, request, *, flush=False):
    write_direct_frame(worker, encode_direct_request(request), flush=flush)


def read_direct_frame(worker, *, timeout=None, description="Direct worker reply"):
    assert worker.stdout is not None
    # Hades I / Dead Cells use the outer native journey watchdog. Hades II
    # additionally bounds each request, including explicit Host deadlines.
    return (worker.stdout.readline() if timeout is None else
            read_fixture_line(worker.stdout, deadline=time.monotonic() + timeout, description=description))


def decode_direct_reply(raw, request_id, *, legacy_file_reply=False):
    row = json.loads(raw)
    if legacy_file_reply and row.get("type") == "file":
        row = json.loads(Path(row["path"]).read_text(encoding="utf-8"))
    assert row.get("id") == request_id, row
    return row


def read_direct_reply(worker, request_id):
    return decode_direct_reply(read_direct_frame(worker), request_id)


def lose_settled_reply(worker, marker, pid, request_id, *, outcome="settled"):
    """Discard the first reply without letting the simulated Host read any bytes."""
    readable, _, _ = select.select([worker.stdout], [], [], 10)
    assert readable and worker.poll() is None, "Worker did not produce a reply"
    worker.kill()
    assert worker.wait(timeout=10) == -signal.SIGKILL
    return settled_mailbox_record(marker, pid, request_id, outcome=outcome)


def settled_mailbox_record(marker, pid, request_id=None, *, outcome="settled"):
    """A single exact terminal witness remains and no live reservation does."""
    document = json.loads(marker.read_bytes())
    assert document["pid"] == pid and document["identity"], document
    row, = document["requests"]
    assert row["outcome"] == outcome and row["requestId"] and row["proofDigest"], row
    if request_id is not None:
        assert row["requestId"] == request_id, row
    key = row["ownedMailbox"]
    assert int(key["sequence"]) > 0 and (int(key["generationHigh"]) or int(key["generationLow"])), row
    assert (isinstance(row["receipt"], dict) and row["receipt"] if outcome == "settled" else row["receipt"] is None), row
    return row


class OwnedDirectSession:
    """One synthetic Intel peer and the independent Workers that connect to it."""

    def __init__(self, root, target, module_id, marker_name, *, peer_description):
        self.root, self.target = root, target
        assert Path(target).resolve().is_relative_to(Path(root).resolve()), "Direct fixture target is outside its owned root"
        self.module_id = module_id
        self.peer_description = peer_description
        self.env = direct_session_environment(root, root, root,
                                              inline_bytes=1048576, isolated_home=True)
        self.marker = root / "Library/Application Support/MacGamingTrainer" / module_id / marker_name

    def __enter__(self):
        self.peer = subprocess.Popen([self.target], stdout=subprocess.PIPE, cwd=self.root,
                                     env=self.env, bufsize=0)
        assert self.line() == "started"
        return self

    def __exit__(self, *_):
        # While attached, the synthetic process is debugserver's child, and
        # poll() could take it for exited. Preserve the direct test's cleanup.
        if self.peer.returncode is None:
            os.kill(self.peer.pid, signal.SIGKILL)
        self.peer.wait()
        self.peer.stdout.close()

    def line(self):
        return read_fixture_line(self.peer.stdout, deadline=time.monotonic() + 5,
                                 description=self.peer_description)

    def traced(self):
        state = subprocess.run(["ps", "-o", "stat=", "-p", str(self.peer.pid)],
                               capture_output=True, text=True)
        return "X" in state.stdout

    def wait(self, condition, description, seconds=10):
        deadline = time.monotonic() + seconds
        while not condition():
            assert time.monotonic() < deadline, description
            time.sleep(0.005)

    def assert_running(self):
        """The released fixture target's threads must make progress again."""
        assert not self.traced() and self.peer.poll() is None
        beat = self.root / "beat"
        before = beat.stat().st_mtime_ns
        self.wait(lambda: beat.stat().st_mtime_ns > before, "the released process does not run")

    def start(self, binary):
        return start_direct_worker(binary, self.root / "module.json", self.module_id,
                                   cwd=self.root, env=self.env)
