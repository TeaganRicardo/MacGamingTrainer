"""A disposable developer session over the production JSONL file channel."""

from __future__ import annotations

from contextlib import ExitStack
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.framing import SESSION_ENVIRONMENT, JsonLineFileSession, decode_json  # noqa: E402
from core.operation_profile import PROFILE_SCHEMA, normalize_record  # noqa: E402
from core.protocol import HOST_PROTOCOL_VERSION  # noqa: E402


def _valid_receipt(reply: dict) -> bool:
    """Match BackendClient.Receipt: a protocol failure is not a command refusal."""
    if type(reply.get("ok")) is not bool or ("state" in reply and not isinstance(reply["state"], dict)):
        return False
    if reply["ok"]:
        return isinstance(reply.get("result"), dict) and "error" not in reply

    detail = reply.get("error")
    if "result" in reply or not isinstance(detail, dict):
        return False
    if not isinstance(detail.get("code"), str) or not isinstance(detail.get("presentation"), str):
        return False
    for key in ("diagnostic", "recoveryPath"):
        if key in detail and not isinstance(detail[key], str):
            return False
    for key in ("terminal", "outcomeUnknown"):
        if key in detail and type(detail[key]) is not bool:
            return False
    arguments = detail.get("arguments", [])
    return (
        isinstance(arguments, list)
        and all(isinstance(arg, str) for arg in arguments)
        and not (detail["code"] == "outcome_unknown" and detail.get("outcomeUnknown") is False)
    )


class WorkerSession:
    """One worker per session. The caller owns its private, disposable home."""

    def __init__(self, argv, *, home: Path, manifest: Path):
        module = json.loads(manifest.read_text(encoding="utf-8"))
        self.identity = {
            "type": "result",
            "protocolVersion": HOST_PROTOCOL_VERSION,
            "gameID": module["id"],
            "moduleProtocolVersion": module["protocolVersion"],
        }
        self.argv = argv
        self.home = home.resolve()
        self.steps = []
        self._stack = ExitStack()

    def __enter__(self):
        self.home.mkdir(parents=True, exist_ok=True, mode=0o700)
        with ExitStack() as stack:
            directory = Path(stack.enter_context(tempfile.TemporaryDirectory(dir=self.home, prefix="mgt-ipc-")))
            config = {"version": 1, "inlineBytes": 4096, "hostPID": os.getpid()}
            (directory / "session.json").write_text(json.dumps(config))
            self.channel = JsonLineFileSession(directory)
            stack.callback(self.channel.close)
            # A separate reader avoids sharing offsets with the worker. A pipe
            # for stderr could block a verbose worker before it writes stdout.
            log = directory / "stderr"
            stderr = stack.enter_context(log.open("wb"))
            self.diagnostics = stack.enter_context(log.open("rb"))
            env = {
                "HOME": str(self.home),
                "CFFIXED_USER_HOME": str(self.home),
                "TMPDIR": str(directory),
                "PATH": os.defpath,
                "MGT_PROFILE_OPERATIONS": "1",
                SESSION_ENVIRONMENT: str(directory),
            }
            self.process = stack.enter_context(
                subprocess.Popen(
                    self.argv,
                    cwd=self.home,
                    env=env,
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=stderr,
                    bufsize=0,
                )
            )
            os.set_blocking(self.process.stdin.fileno(), False)
            self._stack = stack.pop_all()
        return self

    def __exit__(self, kind, value, traceback):
        with self._stack:
            self.process.stdin.close()
            try:
                code = self.process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
                if kind is None:
                    raise RuntimeError("worker did not shut down on EOF") from None
            else:
                if code and kind is None:
                    raise RuntimeError(f"worker exited with status {code}")

    def _exchange(self, frame: bytes, deadline: float) -> bytes:
        pipe = self.process
        reply = bytearray()
        while not reply.endswith(b"\n"):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("worker deadline exceeded")
            readable, writable, _ = select.select(
                [] if frame else [pipe.stdout], [pipe.stdin] if frame else [], [], remaining
            )
            if writable:
                frame = frame[pipe.stdin.write(frame) or 0 :]
            if readable:
                part = pipe.stdout.read(self.channel.inline_bytes)
                if not part:
                    raise RuntimeError("worker closed stdout before replying")
                reply.extend(part)
                if len(reply) > self.channel.inline_bytes or b"\n" in reply[:-1]:
                    raise RuntimeError("invalid JSONL control frame")
        return bytes(reply)

    def send(self, request: dict, *, timeout: float = 6.0) -> dict:
        """Record the actual receipt. Never retry after a missing or malformed reply."""
        started = time.monotonic()
        request_id = request["id"]
        step = {"request": request}
        self.steps.append(step)
        try:
            encoded = json.dumps(request, ensure_ascii=False, allow_nan=False)
            control = self.channel.encode(encoded, request_id)
            line = self._exchange((control + "\n").encode(), started + timeout)
            step["elapsedMs"] = (time.monotonic() - started) * 1000
            step["requestFramed"] = control != encoded
            descriptor = decode_json(line)
            step["replyFramed"] = isinstance(descriptor, dict) and descriptor.get("type") == "mgt.file"
            reply = self.channel.decode(line)
            step["reply"] = reply
            fields = {**self.identity, "id": request_id}
            if (
                not isinstance(reply, dict)
                or any(type(reply.get(k)) is not type(v) or reply[k] != v for k, v in fields.items())
                or not _valid_receipt(reply)
            ):
                raise RuntimeError("invalid or mismatched worker receipt")
            # Include only this exchange's phases, even for reused request IDs.
            phases = []
            for raw in self.diagnostics:
                prefix, marker, payload = raw.partition(b"INFO OperationProfile ")
                if marker and (not prefix or prefix.startswith(b"MGT-REQUEST ")):
                    record = decode_json(payload)
                    if record.get("request_id") == request_id:
                        schema = record["schema"]
                        # Optional diagnostics from a newer worker must not invalidate a reply.
                        if type(schema) is int and schema > PROFILE_SCHEMA:
                            continue
                        phases.append(normalize_record(record))
            if phases:
                step["phases"] = phases
            return reply
        except (OSError, RuntimeError, ValueError, RecursionError) as error:
            step["failure"] = str(error)
            raise RuntimeError(f"{request_id}: {error}; no retry") from error
