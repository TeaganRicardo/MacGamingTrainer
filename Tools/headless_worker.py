"""A disposable developer session over the production JSONL file channel."""

from __future__ import annotations

from contextlib import ExitStack
import json
import os
from pathlib import Path
import re
import shutil
import select
import stat
import subprocess
import tempfile
import time
from uuid import uuid4

SESSION_ENVIRONMENT = "MGT_JSONL_SESSION_V1"
INLINE_BYTES = 4096
PROFILE_SCHEMA = 2
PAYLOAD_NAME = re.compile(r"payload-[0-9a-f]{32}\.json")


def worker_fixture_localization_files(root: Path, game_id: str | None = None) -> str:
    """Declared source locale tables for disposable source-only Worker fixtures."""
    manifests = [*root.glob("Modules/*/module.json"), *root.glob("ContractFixtures/*/module.json")]
    files = []
    for manifest in sorted(manifests):
        raw = json.loads(manifest.read_text(encoding="utf-8"))
        if game_id is not None and raw["id"] != game_id:
            continue
        for resource in raw["appResources"]:
            if resource["destination"].endswith((".en.json", ".zh-CN.json")):
                files.append(str((manifest.parent / resource["source"]).resolve()))
    return json.dumps(files)


def stage_worker_localizations(source_manifest: Path, fixture_directory: Path) -> None:
    """Stage locale resources in a disposable synthetic module, never in the archive oracle."""
    raw = json.loads(source_manifest.read_text(encoding="utf-8"))
    for resource in raw["appResources"]:
        if resource["destination"].endswith((".en.json", ".zh-CN.json")):
            shutil.copyfile(source_manifest.parent / resource["source"], fixture_directory / resource["destination"])


def decode_json(raw):
    def reject_constant(value):
        raise ValueError("non-finite JSON value: " + value)

    return json.loads(raw, parse_constant=reject_constant)


class _WorkerFiles:
    """The Host side of a private JSONL session; the worker consumes each file once."""

    def __init__(self, directory: Path):
        self.descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)

    def close(self):
        os.close(self.descriptor)

    def encode(self, encoded, request_id):
        payload = encoded.encode()
        if len(payload) + 1 <= INLINE_BYTES:
            return encoded
        name = f"payload-{uuid4().hex}.json"
        temporary = "." + name
        descriptor = os.open(
            temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=self.descriptor,
        )
        try:
            with os.fdopen(descriptor, "wb") as handle:
                handle.write(payload)
            os.replace(temporary, name, src_dir_fd=self.descriptor, dst_dir_fd=self.descriptor)
        finally:
            try:
                os.unlink(temporary, dir_fd=self.descriptor)
            except FileNotFoundError:
                pass
        return json.dumps(
            {"id": request_id, "type": "mgt.file", "file": name, "bytes": len(payload)}, separators=(",", ":"),
        )

    def decode(self, envelope):
        if not isinstance(envelope, dict) or envelope.get("type") != "mgt.file":
            return envelope
        request_id, name, length = envelope.get("id"), envelope.get("file"), envelope.get("bytes")
        if (
            set(envelope) != {"id", "type", "file", "bytes"}
            or not isinstance(request_id, str) or not 0 < len(request_id) <= 128
            or not isinstance(name, str) or not PAYLOAD_NAME.fullmatch(name)
            or type(length) is not int or length < INLINE_BYTES
        ):
            raise ValueError("Invalid private JSONL payload descriptor.")
        try:
            descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=self.descriptor)
            with os.fdopen(descriptor, "rb") as handle:
                info = os.fstat(descriptor)
                if not stat.S_ISREG(info.st_mode):
                    raise ValueError("Private JSONL payload must be a regular file.")
                if info.st_size != length:
                    raise ValueError("Private JSONL payload length does not match its descriptor.")
                payload = handle.read(length)
                if len(payload) != length or handle.read(1):
                    raise ValueError("Private JSONL payload changed while reading.")
            value = decode_json(payload)
            if not isinstance(value, dict) or value.get("id") != request_id:
                raise ValueError("Private JSONL payload identity does not match its descriptor.")
            return value
        finally:
            try:
                os.unlink(name, dir_fd=self.descriptor)
            except FileNotFoundError:
                pass


def _normalize_profile(record):
    schema = record["schema"]
    if schema == PROFILE_SCHEMA:
        return record
    if schema != 1:
        raise ValueError(f"Unsupported OperationProfile schema: {schema}")
    record = dict(record, schema=PROFILE_SCHEMA)
    record["elapsed_ms"] = record.pop("seconds") * 1000
    return record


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

    def __init__(self, argv, *, home: Path, manifest: Path, protocol_range=None):
        if protocol_range is None:
            if __package__:
                from .manifest_contract import host_protocol
            else:
                from manifest_contract import host_protocol
            protocol_range = host_protocol()
        self.protocol_range = protocol_range
        module = json.loads(manifest.read_text(encoding="utf-8"))
        self.identity = {
            "type": "result",
            "protocolVersion": protocol_range["maximum"],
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
            config = {
                "version": 1,
                "inlineBytes": INLINE_BYTES,
                "hostPID": os.getpid(),
                "hostProtocolRange": self.protocol_range,
                "capabilities": [
                    "file_channel_v1",
                    "lifecycle_events_v1",
                    "outcome_recovery_v1",
                ],
            }
            (directory / "session.json").write_text(json.dumps(config))
            self.channel = _WorkerFiles(directory)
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
                part = pipe.stdout.read(INLINE_BYTES)
                if not part:
                    raise RuntimeError("worker closed stdout before replying")
                reply.extend(part)
                if len(reply) > INLINE_BYTES or b"\n" in reply[:-1]:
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
            reply = self.channel.decode(descriptor)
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
                        phases.append(_normalize_profile(record))
            if phases:
                step["phases"] = phases
            return reply
        except (OSError, RuntimeError, ValueError, RecursionError) as error:
            step["failure"] = str(error)
            raise RuntimeError(f"{request_id}: {error}; no retry") from error
