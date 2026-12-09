"""Generic optional-sidecar lifecycle and bounded JSONL request/reply transport."""

from __future__ import annotations

import json
import os
import selectors
import subprocess
import time
from core.operation_profile import correlation, operation, phase, record
from pathlib import Path


DEFAULT_MAX_LINE_BYTES = 8 * 1024 * 1024


class SidecarError(RuntimeError):
    """Base failure for the generic optional-sidecar seam."""

    def __init__(self, detail):
        super().__init__(str(detail))
        self.detail = str(detail)


class SidecarStartError(SidecarError):
    """The sidecar process could not be created before a request was sent."""


class SidecarTerminalError(SidecarError):
    """Terminal loss of a sidecar request/reply trust boundary."""

    def __init__(self, detail, *, outcome_unknown=False):
        super().__init__(detail)
        self.outcome_unknown = bool(outcome_unknown)


class JsonLineSidecarClient:
    """Own one child process and a sequential bounded JSONL request/reply seam.

    Method names and payload semantics remain caller-owned. Core owns only
    process lifetime, request identity, bounded framing, reply timeout and the
    terminal distinction between known failure and outcome-unknown loss.
    A child that may own native cleanup after close/loss receives EOF and is
    quarantined until exit. Callers with authoritative attachment state can
    opt into bounded termination while no cleanup is pending.
    """

    def __init__(
        self,
        command,
        *,
        reply_timeout_seconds,
        cwd=None,
        env=None,
        max_line_bytes=DEFAULT_MAX_LINE_BYTES,
        process_factory=subprocess.Popen,
        child_owns_cleanup=False,
        child_cleanup_pending=None,
    ):
        if not command or any(not isinstance(part, str) or not part for part in command):
            raise ValueError("sidecar command must contain non-empty strings")
        if reply_timeout_seconds <= 0:
            raise ValueError("sidecar reply timeout must be positive")
        if type(max_line_bytes) is not int or max_line_bytes <= 0:
            raise ValueError("sidecar max line bytes must be a positive integer")
        self.command = tuple(command)
        self.cwd = str(Path(cwd)) if cwd is not None else None
        self.env = dict(env) if env is not None else None
        self.reply_timeout_seconds = float(reply_timeout_seconds)
        self.max_line_bytes = max_line_bytes
        self._process_factory = process_factory
        self.child_owns_cleanup = child_owns_cleanup
        # Existing cleanup-owning callers protect the whole child lifetime.
        # An explicit initial state enables attachment tracking per worker.
        self._initial_child_cleanup_pending = child_cleanup_pending
        self._child_cleanup_pending = child_cleanup_pending is not False
        self._process = None
        self._quarantined_process = None
        self._next_id = 1
        self._terminal_error = None

    @property
    def started(self):
        return self._process is not None and self._process.poll() is None

    @property
    def terminal(self):
        return self._terminal_error is not None

    @property
    def cleanup_quarantined(self):
        """Whether the EOF-retired child could still hold native ownership."""
        process = self._quarantined_process
        if process is not None and process.poll() is None:
            return True
        self._quarantined_process = None
        return False

    def protect_child_cleanup(self):
        """Before publishing a request that may acquire native ownership."""
        self._child_cleanup_pending = True

    def confirm_child_cleanup(self):
        """After a trusted reply confirms release and no pending cleanup."""
        self._child_cleanup_pending = False

    def start(self):
        if self._terminal_error is not None:
            raise self._terminal_error
        if self._initial_child_cleanup_pending is not None and self.cleanup_quarantined:
            raise SidecarStartError("sidecar is still releasing native ownership")
        if self.started:
            return
        if self._process is not None:
            # The previous child exited between requests, so no request outcome
            # is in doubt. Reap it and allow a fresh process to be started.
            self._terminate_process()
        try:
            self._child_cleanup_pending = self._initial_child_cleanup_pending is not False
            self._process = self._process_factory(
                list(self.command),
                cwd=self.cwd,
                env=self.env,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=None,
                bufsize=0,
            )
        except OSError as error:
            # No request crossed the seam, so there is no outcome to distrust.
            # Let the game/runtime decide whether a later explicit action retries.
            self._terminate_process()
            raise SidecarStartError(str(error)) from error

    def _terminate_process(self):
        process, self._process = self._process, None
        if process is None:
            return
        try:
            if process.stdin is not None:
                process.stdin.close()
        except (AttributeError, OSError):
            pass
        if process.poll() is None:
            if self.child_owns_cleanup and self._child_cleanup_pending:
                self._quarantined_process = process
            else:
                try:
                    process.terminate()
                except ProcessLookupError:
                    pass
                try:
                    process.wait(timeout=1.0)
                except subprocess.TimeoutExpired:
                    try:
                        process.kill()
                    except ProcessLookupError:
                        pass
                    try:
                        process.wait(timeout=1.0)
                    except subprocess.TimeoutExpired:
                        pass
        try:
            if process.stdout is not None:
                process.stdout.close()
        except (AttributeError, OSError):
            pass

    def _fail_terminal(self, detail, *, outcome_unknown):
        error = SidecarTerminalError(detail, outcome_unknown=outcome_unknown)
        self._terminal_error = error
        self._terminate_process()
        raise error

    def invalidate(self, detail, *, outcome_unknown=False):
        self._fail_terminal(detail, outcome_unknown=outcome_unknown)

    def _write_request(self, stream, encoded, deadline, transmission):
        payload = memoryview(encoded)
        try:
            fileno = stream.fileno()
        except (AttributeError, OSError, ValueError):
            while transmission['bytes'] < len(encoded):
                transmission['attempted'] = True
                count = stream.write(payload[transmission['bytes'] :])
                if not count:
                    raise BrokenPipeError('sidecar request write made no progress')
                transmission['bytes'] += count
            stream.flush()
            return

        os.set_blocking(fileno, False)
        with selectors.DefaultSelector() as selector:
            selector.register(stream, selectors.EVENT_WRITE)
            while transmission['bytes'] < len(encoded):
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not selector.select(remaining):
                    raise TimeoutError(f'sidecar request timed out after {self.reply_timeout_seconds:g}s')
                try:
                    transmission['attempted'] = True
                    count = os.write(fileno, payload[transmission['bytes'] :])
                except BlockingIOError:
                    continue
                if not count:
                    raise BrokenPipeError('sidecar request write made no progress')
                transmission['bytes'] += count

    def _readline(self, stream, deadline):
        try:
            fileno = stream.fileno()
        except (AttributeError, OSError, ValueError):
            return stream.readline(self.max_line_bytes + 1)

        chunks = []
        total = 0
        selector = selectors.DefaultSelector()
        try:
            selector.register(stream, selectors.EVENT_READ)
            while total <= self.max_line_bytes:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not selector.select(remaining):
                    raise TimeoutError(f"sidecar reply timed out after {self.reply_timeout_seconds:g}s")
                chunk = os.read(
                    fileno,
                    min(65536, self.max_line_bytes + 1 - total),
                )
                if not chunk:
                    break
                chunks.append(chunk)
                total += len(chunk)
                if b"\n" in chunk:
                    break
        finally:
            selector.close()
        return b"".join(chunks)

    def request(self, method, params=None, *, outcome_unknown_on_loss=False, allow_start=True):
        if correlation() is None:
            return self._request(
                method, params, outcome_unknown_on_loss=outcome_unknown_on_loss, allow_start=allow_start
            )
        started = time.perf_counter()
        metrics = {"method": method, "request_bytes": 0, "reply_bytes": 0, "count": 1, "outcome": "failed"}
        try:
            response = self._request(
                method,
                params,
                outcome_unknown_on_loss=outcome_unknown_on_loss,
                allow_start=allow_start,
                profile_metrics=metrics,
            )
            metrics["outcome"] = "error" if "error" in response else "ok"
            return response
        finally:
            record("sidecar.rpc", time.perf_counter() - started, **metrics)

    def _request(
        self,
        method,
        params=None,
        *,
        outcome_unknown_on_loss=False,
        allow_start=True,
        profile_metrics=None,
    ):
        if self._terminal_error is not None:
            raise self._terminal_error
        if not isinstance(method, str) or not method:
            raise ValueError("sidecar method must be a non-empty string")
        if params is None:
            params = {}
        if not isinstance(params, dict):
            raise ValueError("sidecar params must be an object")
        if type(allow_start) is not bool:
            raise ValueError("sidecar allow_start must be boolean")
        if allow_start:
            self.start()
        process = self._process
        if process is None or process.poll() is not None:
            status = None if process is None else process.poll()
            self._fail_terminal(
                f"sidecar is not running (status {status!r}).",
                outcome_unknown=False,
            )
        if process.stdin is None or process.stdout is None:
            self._fail_terminal(
                "sidecar stdio is unavailable.",
                outcome_unknown=False,
            )

        request_id = str(self._next_id)
        self._next_id += 1
        profile = correlation()
        envelope = {"id": request_id, "method": method, "params": params}
        if profile is not None:
            envelope["profile"] = profile
        encoded = (
            json.dumps(
                envelope,
                ensure_ascii=False,
                allow_nan=False,
                separators=(",", ":"),
            ).encode("utf-8")
            + b"\n"
        )
        if profile_metrics is not None:
            profile_metrics["request_bytes"] = len(encoded)
        if len(encoded) > self.max_line_bytes:
            raise ValueError("sidecar request exceeded the configured line limit")

        transmission = {'bytes': 0, 'attempted': False}
        try:
            deadline = time.monotonic() + self.reply_timeout_seconds
            self._write_request(process.stdin, encoded, deadline, transmission)
            raw = self._readline(process.stdout, deadline)
        except (KeyboardInterrupt, SystemExit):
            self._terminal_error = SidecarTerminalError(
                'sidecar request interrupted',
                outcome_unknown=outcome_unknown_on_loss and transmission['attempted'],
            )
            self._terminate_process()
            raise
        except TimeoutError as error:
            self._fail_terminal(str(error), outcome_unknown=outcome_unknown_on_loss and transmission['bytes'] > 0)
        except (BrokenPipeError, OSError) as error:
            self._fail_terminal(str(error), outcome_unknown=outcome_unknown_on_loss and transmission['bytes'] > 0)

        try:
            if isinstance(raw, str):
                raw_bytes = raw.encode("utf-8")
                raw_text = raw
            else:
                raw_bytes = raw
                raw_text = raw.decode("utf-8")
        except UnicodeError as error:
            self._fail_terminal(
                f"sidecar returned invalid UTF-8: {error}",
                outcome_unknown=outcome_unknown_on_loss,
            )
        if profile_metrics is not None:
            profile_metrics["reply_bytes"] = len(raw_bytes)
        if not raw_bytes:
            self._fail_terminal(
                f"sidecar exited with status {process.poll()!r}.",
                outcome_unknown=outcome_unknown_on_loss,
            )
        if len(raw_bytes) > self.max_line_bytes:
            self._fail_terminal(
                "sidecar reply exceeded the configured line limit.",
                outcome_unknown=outcome_unknown_on_loss,
            )
        try:
            response = json.loads(
                raw_text,
                parse_constant=lambda value: (_ for _ in ()).throw(ValueError("non-finite JSON value: " + value)),
            )
        except (ValueError, RecursionError) as error:
            self._fail_terminal(
                f"sidecar returned invalid JSON: {error}",
                outcome_unknown=outcome_unknown_on_loss,
            )
        if not isinstance(response, dict) or response.get("id") != request_id:
            self._fail_terminal(
                f"sidecar reply identity mismatch: {response!r}",
                outcome_unknown=outcome_unknown_on_loss,
            )
        return response

    def close(self):
        self._terminate_process()


def _line_size(raw):
    return len(raw.encode("utf-8")) if isinstance(raw, str) else len(raw)


def _line_ended(raw):
    return raw.endswith("\n") if isinstance(raw, str) else raw.endswith(b"\n")


def _write_json_line(output_stream, payload, max_line_bytes):
    encoded = json.dumps(payload, ensure_ascii=False, allow_nan=False).encode("utf-8") + b"\n"
    if len(encoded) > max_line_bytes:
        raise ValueError("sidecar reply exceeded the configured line limit")
    try:
        output_stream.write(encoded)
    except TypeError:
        output_stream.write(encoded.decode("utf-8"))
    output_stream.flush()


def serve_jsonl_requests(
    input_stream,
    output_stream,
    dispatch,
    *,
    error_payload,
    state=lambda: {},
    max_line_bytes=DEFAULT_MAX_LINE_BYTES,
):
    """Serve sequential bounded JSONL requests without owning method semantics."""
    if type(max_line_bytes) is not int or max_line_bytes <= 0:
        raise ValueError("sidecar max line bytes must be a positive integer")
    stream = getattr(input_stream, "buffer", input_stream)
    while True:
        raw = stream.readline(max_line_bytes + 1)
        if not raw:
            break
        request_id = None
        profile = {}
        try:
            if _line_size(raw) > max_line_bytes:
                while raw and not _line_ended(raw):
                    raw = stream.readline(max_line_bytes + 1)
                raise ValueError("sidecar request exceeded the configured line limit")
            if isinstance(raw, bytes):
                raw = raw.decode("utf-8")
            request = json.loads(
                raw,
                parse_constant=lambda value: (_ for _ in ()).throw(ValueError("non-finite JSON value: " + value)),
            )
            if not isinstance(request, dict):
                raise ValueError("sidecar request must be an object")
            request_id = request.get("id")
            method = request.get("method")
            params = request.get("params", {})
            if not isinstance(request_id, str) or not request_id:
                raise ValueError("sidecar request id must be a non-empty string")
            if not isinstance(method, str) or not method:
                raise ValueError("sidecar method must be a non-empty string")
            if not isinstance(params, dict):
                raise ValueError("sidecar params must be an object")
            profile = request.get("profile")
            profile = profile if isinstance(profile, dict) else {}
            with operation(profile.get("request_id"), profile.get("command", "")):
                with phase("sidecar.dispatch", method=method):
                    result = dispatch(method, params)
        except Exception as error:
            response = {
                "id": request_id,
                "error": error_payload(error),
                "state": state(),
            }
        else:
            response = {"id": request_id, "result": result, "state": state()}
        # A post-dispatch state/serialization/size failure must terminate the worker
        # rather than invent an ordinary error reply: the caller alone knows
        # whether a lost mutation acknowledgement means outcome_unknown.
        with operation(profile.get("request_id"), profile.get("command", "")), phase("sidecar.reply_serialize_write"):
            _write_json_line(output_stream, response, max_line_bytes)
