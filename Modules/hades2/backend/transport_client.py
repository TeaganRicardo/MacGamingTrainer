"""Main-backend client for the Hades II LLDB sidecar.

The application backend runs on bundled CPython. The game-owned debugger
sidecar runs on that Python with the App's bundled LLDB when the build carries
one, otherwise under Xcode's Python, so the LLDB extension ABI cannot constrain
the rest of the backend runtime. Core owns generic child-process/JSONL mechanics
and the interpreter choice; all LLDB methods, failure meaning and runtime state
remain Hades-owned here.
"""

from __future__ import annotations

from contextlib import ExitStack, closing
import math
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import threading
import time

from core.adapter import AdapterError
from core.mailbox_rendezvous import (
    MGT_RDV_OK,
    MGT_RDV_RESTART_REQUIRED,
    MGT_RDV_WAITING,
    MailboxRendezvousClient,
    RendezvousMismatchError,
    RendezvousNotSentError,
    RendezvousPeerMismatchError,
    RendezvousProtocolError,
    parse_uuid_bytes,
    pid_alive,
    rendezvous_socket_path,
    slice_uuid_bytes,
)
from core.process_time_warp import ProcessTimeWarpController, ProcessTimeWarpError
from core.runtime_recovery import ProcessLifetime, identified_start
from core.sidecar import JsonLineSidecarClient, SidecarStartError, SidecarTerminalError
from core.target_probe import BoundedCommandTimeoutError
from debugger.lldb_python import lldb_worker_interpreter

from .config import (
    BACKEND_ROOT,
    GAME_ARCHITECTURE,
    LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS,
    MODULE_NATIVE_DIR,
    SUPPORTED_BUILD,
)
from .mailbox import Hades2CommandMailbox
from .operation_budgets import LUA_EXPRESSION_TIMEOUT_SECONDS
from .recovery import process_identity


_WORKER_PROTOCOL_VERSION = 1
_RISKY_METHODS = frozenset(
    {
        "transport.bootstrap_mailbox",
        "transport.execute",
        "time_warp.set_speed",
        "time_warp.reset",
    }
)
_TERMINAL_CLEANUP_METHODS = frozenset(
    {
        "transport.detach",
        "transport.close",
    }
)

_ATTACHING_METHODS = frozenset({"transport.attach", "transport.bootstrap_mailbox"})


def _worker_released_target(state):
    return (
        isinstance(state, dict)
        and "pid" in state
        and state["pid"] is None
        and state.get("cleanupPending") is False
        and "pendingResumePid" in state
        and state["pendingResumePid"] is None
    )


def debugger_worker_configuration() -> tuple[list[str], Path, dict[str, str]]:
    backend = BACKEND_ROOT
    environment = dict(os.environ)
    existing_path = environment.get("PYTHONPATH", "")
    environment["PYTHONPATH"] = str(backend) if not existing_path else str(backend) + os.pathsep + existing_path
    environment["PYTHONUNBUFFERED"] = "1"
    environment["PYTHONDONTWRITEBYTECODE"] = "1"
    interpreter = lldb_worker_interpreter(environment, backend)
    return interpreter, backend, environment


class _LLDBWorkerClient:
    def __init__(self, sidecar=None, on_state=None, *, process_factory=None):
        if process_factory is not None:
            self._sidecar = self._make_sidecar(process_factory=process_factory)
        else:
            self._sidecar = sidecar or self._make_sidecar()
        self.uses_default_sidecar = sidecar is None and type(self)._make_sidecar is _DEFAULT_MAKE_SIDECAR
        self._on_state = on_state
        self._hello_complete = False
        self._terminal_error = None
        self._semantic_terminal_error = None
        self._initial_attach_reply_lost = False

    @staticmethod
    def _make_sidecar(*, process_factory=subprocess.Popen):
        interpreter, backend, environment = debugger_worker_configuration()
        return JsonLineSidecarClient(
            [*interpreter, "-u", "-m", "games.hades2.lldb_worker"],
            cwd=backend,
            env=environment,
            process_factory=process_factory,
            reply_timeout_seconds=LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS,
            child_owns_cleanup=True,
            child_cleanup_pending=False,
        )

    @property
    def started(self):
        # Preserve the Hades transport's established-session meaning: once the
        # worker handshake succeeded, a child that exits between requests may
        # be recreated safely by the next call. Terminal in-flight failures are
        # tracked separately and remain non-recoverable.
        return self._hello_complete

    @property
    def terminal(self):
        return self._terminal_error is not None or self._semantic_terminal_error is not None or self._sidecar.terminal

    @property
    def cleanup_available(self):
        """A trusted live worker can still release its native attachment."""
        return (
            self._hello_complete
            and self._sidecar.started
            and not self._sidecar.terminal
            and self._terminal_error is None
        )

    @property
    def available(self):
        """Local worker eligibility, without observing the debugger/target."""
        return self._hello_complete and self._sidecar.started and not self.terminal

    def _raise_sidecar_failure(self, error):
        if self._terminal_error is not None:
            raise self._terminal_error
        if isinstance(error, SidecarStartError):
            self._hello_complete = False
            raise AdapterError(
                "debugger_unavailable",
                "hades2.error.debuggerUnavailable",
                diagnostic=error.detail,
            ) from error
        if error.outcome_unknown:
            raised = AdapterError(
                "outcome_unknown",
                "hades2.error.outcomeUnknownGeneric",
                diagnostic=error.detail,
            )
        else:
            raised = AdapterError(
                "restart_required",
                "hades2.error.debuggerExited",
                diagnostic=error.detail,
            )
        self._terminal_error = raised
        raise raised from error

    def _request(self, method, params=None):
        if method in _ATTACHING_METHODS and isinstance(self._sidecar, JsonLineSidecarClient):
            self._sidecar.protect_child_cleanup()
        try:
            return self._sidecar.request(
                method,
                params or {},
                outcome_unknown_on_loss=method in _RISKY_METHODS,
                allow_start=False,
            )
        except (SidecarStartError, SidecarTerminalError) as error:
            if method == "transport.attach" and isinstance(error, SidecarTerminalError) and not error.outcome_unknown:
                # The worker exited or lost its IPC without acknowledging a pre-session
                # attach. No Lua or Time Warp mutation crossed this IPC seam.
                # Only a *later explicit attach* may create a fresh worker.
                self._initial_attach_reply_lost = True
            self._raise_sidecar_failure(error)

    def _start(self):
        if self._terminal_error is not None:
            raise self._terminal_error
        if self._semantic_terminal_error is not None:
            if self.cleanup_available:
                return
            raise self._semantic_terminal_error
        if self._hello_complete and self._sidecar.started:
            return
        try:
            response = self._sidecar.request("hello", {})
        except (SidecarStartError, SidecarTerminalError) as error:
            self._raise_sidecar_failure(error)

        result = response.get("result")
        if not isinstance(result, dict) or result.get("protocolVersion") != _WORKER_PROTOCOL_VERSION:
            self._sidecar.close()
            self._hello_complete = False
            raise AdapterError(
                "debugger_protocol",
                "hades2.error.debuggerProtocol",
                diagnostic=f"worker hello={result!r}",
            )
        self._hello_complete = True

    def _protocol_failure(self, method, detail):
        try:
            self._sidecar.invalidate(
                detail,
                outcome_unknown=method in _RISKY_METHODS,
            )
        except SidecarTerminalError as error:
            self._raise_sidecar_failure(error)

    def call(self, method, params=None, *, allow_start=True):
        if self._terminal_error is not None:
            raise self._terminal_error
        if self._semantic_terminal_error is not None and method not in _TERMINAL_CLEANUP_METHODS:
            raise self._semantic_terminal_error
        accepting_result = method == "transport.acknowledge_result"
        try:
            result, state = self._call(
                method,
                params,
                allow_start=allow_start and not accepting_result,
            )
            if accepting_result and result is not True:
                raise AdapterError(
                    "debugger_protocol",
                    "hades2.error.debuggerProtocol",
                    diagnostic=f"Malformed mailbox acceptance reply: {result!r}",
                )
            return result, state
        except AdapterError as error:
            if not accepting_result:
                raise
            # The resident result has already been received. Losing only its
            # release cannot erase that known outcome, but an unacknowledged
            # game-side completion cannot be reused by a replacement worker.
            raised = AdapterError(
                "restart_required",
                "hades2.error.commandResultConnectionLost",
                diagnostic=error.diagnostic or str(error),
            )
            self._terminal_error = raised
            self._initial_attach_reply_lost = False
            self._sidecar.close()
            raise raised from error

    def _call(self, method, params, *, allow_start):
        if not allow_start and not self.available:
            raise AdapterError(
                "disconnected",
                "hades2.error.notConnected",
                diagnostic="请先连接游戏。",
            )
        self._start()
        response = self._request(method, params)
        error = response.get("error")
        if error is not None and not isinstance(error, dict):
            self._protocol_failure(method, f"Malformed worker error: {error!r}")
        state = response.get("state")
        released = _worker_released_target(state)
        if method == "transport.bootstrap_mailbox" and (error is None or error.get("code") == "rendezvous_unavailable"):
            if (
                not released
                or state.get("tainted") is not False
                or (error is None and response.get("result") is not True)
            ):
                self._protocol_failure(method, "Mailbox bootstrap did not confirm debugger release")
        if released and isinstance(self._sidecar, JsonLineSidecarClient):
            self._sidecar.confirm_child_cleanup()
        # A method can fail after changing the attachment. Adopt the worker's
        # authoritative observation before propagating either result or error.
        if self._on_state is not None:
            self._on_state(state)
        if error is not None:
            raised = AdapterError(
                str(error.get("code") or "debugger_error"),
                str(error.get("presentation") or "hades2.error.debuggerCallFailed"),
                diagnostic=(str(error["diagnostic"]) if error.get("diagnostic") is not None else None),
                arguments=(error.get("arguments") if isinstance(error.get("arguments"), list) else ()),
            )
            if raised.code == "outcome_unknown":
                # The worker method's semantic uncertainty is Hades-owned.
                # Stop this wrapper from issuing further calls; the generic
                # sidecar only terminalizes itself for IPC trust failures.
                self._semantic_terminal_error = raised
            raise raised
        if method == "transport.attach":
            self._initial_attach_reply_lost = False
        return response.get("result"), state

    def reopen_after_initial_attach_loss(self):
        """Discard a dead pre-session worker on the next explicit attach only."""
        if (
            not self._initial_attach_reply_lost
            or self._terminal_error is None
            or self._terminal_error.code != "restart_required"
            or isinstance(self._sidecar, JsonLineSidecarClient)
            and self._sidecar.cleanup_quarantined
        ):
            return False
        # The old worker is gone or its debugger release was confirmed. A fresh
        # attach must independently pass the native debugger's ownership and
        # permission checks; we do not assume that a prior attach completed.
        self._sidecar.close()
        self._sidecar = self._make_sidecar()
        self._hello_complete = False
        self._terminal_error = None
        self._initial_attach_reply_lost = False
        return True

    def mark_tainted(self, value):
        if self.terminal or not self.started:
            return
        try:
            self.call("transport.set_tainted", {"value": bool(value)})
        except AdapterError:
            # The caller is already handling an outcome-unknown path. Do not
            # mask that primary failure with a secondary sidecar notification.
            pass

    def close(self):
        # Semantic outcome-unknown blocks game work, but a trusted live worker
        # may still detach the debugger and release the target safely.
        if self.cleanup_available:
            self.call("transport.close")
            self._semantic_terminal_error = None
        # Never respawn a dead worker or send cleanup over an untrusted IPC seam.
        self.close_without_request()

    def close_without_request(self):
        self._sidecar.close()
        self._hello_complete = False
        self._initial_attach_reply_lost = False


_DEFAULT_MAKE_SIDECAR = _LLDBWorkerClient._make_sidecar


class _PrewarmTargetExit:
    """Watch only the speculative target, until it exits or ownership settles."""

    def __init__(self, pid):
        if not hasattr(select, "kqueue"):
            raise OSError("Process exit notifications are unavailable")
        with ExitStack() as setup:
            self.queue = setup.enter_context(closing(select.kqueue()))
            reader, writer = socket.socketpair()
            self.reader = setup.enter_context(reader)
            self.writer = setup.enter_context(writer)
            self.queue.control(
                [
                    select.kevent(pid, filter=select.KQ_FILTER_PROC, fflags=select.KQ_NOTE_EXIT),
                    select.kevent(self.reader.fileno(), filter=select.KQ_FILTER_READ),
                ],
                0,
                0,
            )
            setup.pop_all()

    def wait(self):
        with closing(self.queue), self.reader:
            (event,) = self.queue.control(None, 1, None)
            return event.filter == select.KQ_FILTER_PROC

    def stop(self):
        # Closing the socket wakes the reader even if it has not waited yet.
        self.writer.close()

    def close(self):
        # Only needed when the watcher thread could not start.
        self.stop()
        self.reader.close()
        self.queue.close()


class _LLDBPrewarm:
    """Own the speculative worker until its prewarm reply has arrived."""

    def __init__(self, pid, executable):
        self.pid = pid
        self._lock = threading.Lock()
        self._decision = threading.Event()
        self._cancelled = False
        self._adopted = False
        self._process = None
        self._ready_worker = None
        worker = _LLDBWorkerClient(process_factory=self._start_process)
        self._target_exit = _PrewarmTargetExit(pid)
        try:
            threading.Thread(target=self._watch_target, name="hades2-prewarm-exit", daemon=True).start()
        except RuntimeError:
            self._target_exit.close()
            raise
        try:
            threading.Thread(
                target=self._run, args=(worker, str(executable)), name="hades2-prewarm-client", daemon=True
            ).start()
        except RuntimeError:
            self.finish()
            raise

    def _watch_target(self):
        try:
            exited = self._target_exit.wait()
        except OSError:
            exited = True  # Do not retain a speculative child without its exit monitor.
        if exited:
            self.finish()

    def _start_process(self, *args, **kwargs):
        with self._lock:
            if self._cancelled:
                raise OSError("LLDB prewarm cancelled")
        process = subprocess.Popen(*args, **kwargs)
        with self._lock:
            if self._cancelled:
                process.kill()
            elif not self._adopted:
                self._process = process
        return process

    def _run(self, worker, executable):
        try:
            ready, _ = worker.call("transport.prewarm", {"executable": executable})
            if ready is True:
                with self._lock:
                    if not self._cancelled:
                        self._ready_worker = worker
                self._decision.wait()
        except AdapterError:
            pass  # A speculative failure cannot affect connection or recovery state.
        finally:
            self._target_exit.stop()
            # Only this thread closes the pipes while it owns the worker.
            if not self._adopted:
                worker.close_without_request()
                with self._lock:
                    self._process = None

    def finish(self, *, reuse=False):
        with self._lock:
            if self._adopted or self._cancelled:
                return None
            worker, self._ready_worker = self._ready_worker, None
            if reuse and worker is not None and worker.available:
                self._adopted = True
                self._process = None
            else:
                self._cancelled = True
                if self._process is not None:
                    # The speculative worker never owns a game attachment.
                    self._process.kill()
            self._decision.set()
            self._target_exit.stop()
            return worker if self._adopted else None


_MAILBOX_LIBRARY_PATH = MODULE_NATIVE_DIR / "libMGTCommandMailbox.dylib"

_MGT_H2_TW_CURRENT = 1
_MGT_H2_TW_SET_SPEED = 2
_MGT_H2_TW_RESET = 3
_TW_RES_OK = 0
_TW_RES_ABI_MISMATCH = 1
_TW_RES_INSTALL_ERR = 2
_TW_RES_STATE_UNKNOWN = 3
_TW_RES_NO_CLOCK_BINDINGS = 4
_TW_RES_SET_FAILED = 5
_TW_RES_HELPER_MISSING = 6
_TW_RES_LOAD_FAILED = 7
_TW_RES_LOADED_SYMBOLS_MISSING = 8
_TW_CONTROL_STRUCT = struct.Struct("<d16s")


class Hades2LuaTransport:
    """Resident-session transport, with an LLDB sidecar for debugger operations."""

    def __init__(self):
        self.pid = None
        self.last_duration = 0.0
        self.last_expression_duration = 0.0
        self.last_attach_profile = {}
        self.last_mailbox_profile = {}
        self._tainted = False
        self.cleanup_pending = False
        self.pending_resume_pid = None
        self._worker = _LLDBWorkerClient(on_state=self._adopt_state)
        self._direct_client = None
        self._direct_mailbox = None
        self._direct_lifetime = None
        self._bootstrap_guard = None
        self._prewarm = None
        self._prewarm_pid = None

    def prewarm(self, pid, executable):
        """Schedule background work without waiting on debugger startup or IPC."""
        if pid == self._prewarm_pid:
            return
        self._finish_prewarm()
        self._prewarm_pid = pid
        if pid is None or self._worker.started or self._worker.terminal or self.pid is not None:
            return
        socket_path = rendezvous_socket_path("h2", pid)
        if socket_path is not None and socket_path.exists():
            return  # The game already carries the native mailbox, so Connect will not attach LLDB.
        try:
            self._prewarm = _LLDBPrewarm(pid, executable)
        except (OSError, RuntimeError):
            pass  # Exited target or unavailable watcher; Connect still takes the normal path.

    def _finish_prewarm(self, pid=None):
        prewarm, self._prewarm = self._prewarm, None
        if prewarm is not None:
            worker = prewarm.finish(reuse=prewarm.pid == pid)
            if worker is not None:
                worker._on_state = self._adopt_state
                self._worker = worker

    def set_bootstrap_guard(self, guard):
        self._bootstrap_guard = guard

    def _adopt_state(self, state):
        if not isinstance(state, dict):
            return
        self.cleanup_pending = state.get("cleanupPending") is True
        pending_resume_pid = state.get("pendingResumePid")
        self.pending_resume_pid = (
            pending_resume_pid if type(pending_resume_pid) is int and pending_resume_pid > 0 else None
        )
        if self._direct_client is not None:
            # A temporary LLDB speed attachment does not own the resident lease.
            if state.get("tainted") is True or self.cleanup_pending:
                self.tainted = True
            return
        pid = state.get("pid")
        self.pid = pid if type(pid) is int and pid > 0 else None
        self._tainted = state.get("tainted") is True
        duration = state.get("lastDuration")
        self.last_duration = float(duration) if type(duration) in (int, float) else 0.0
        expression = state.get("lastExpressionDuration")
        self.last_expression_duration = float(expression) if type(expression) in (int, float) else 0.0
        profile = state.get("lastAttachProfile")
        self.last_attach_profile = dict(profile) if isinstance(profile, dict) else {}
        mailbox = state.get("lastMailboxProfile")
        self.last_mailbox_profile = dict(mailbox) if isinstance(mailbox, dict) else {}

    def _call(self, method, params=None, *, allow_start=True):
        if method in _ATTACHING_METHODS:
            # Only take ownership after all speculative IPC has completed.
            self._finish_prewarm(params["pid"])
        result, _ = self._worker.call(method, params, allow_start=allow_start)
        return result

    @property
    def tainted(self):
        return (
            self._tainted
            or self._worker.terminal
            or (self._direct_mailbox is not None and self._direct_mailbox.tainted)
        )

    @tainted.setter
    def tainted(self, value):
        self._tainted = bool(value)
        if self._direct_client is None:
            self._worker.mark_tainted(self._tainted)
        elif self._tainted and self._direct_mailbox is not None:
            self._direct_mailbox.poison()

    def _rendezvous_client(self, pid):
        if (
            not self._worker.uses_default_sidecar
            or sys.platform != "darwin"
            or os.environ.get("MGT_HADES2_TRANSPORT", "mailbox") != "mailbox"
        ):
            return None
        socket_path = rendezvous_socket_path("h2", pid)
        if socket_path is None:
            return None
        try:
            dylib_uuid = slice_uuid_bytes(_MAILBOX_LIBRARY_PATH, architecture=GAME_ARCHITECTURE)
            game_uuid = parse_uuid_bytes(SUPPORTED_BUILD["uuid"])
        except (OSError, ValueError):
            return None
        return MailboxRendezvousClient(socket_path, pid, dylib_uuid_bytes=dylib_uuid, game_uuid_bytes=game_uuid)

    def _install_direct_slot(self, pid, client):
        mailbox = None
        try:
            mailbox = Hades2CommandMailbox(_MAILBOX_LIBRARY_PATH, pid, alive=lambda: pid_alive(pid))
            status, diagnostic = client.install_slot(mailbox)
            if status == MGT_RDV_OK:
                self._direct_mailbox = mailbox
                return
        except OSError as exc:
            raise AdapterError("disconnected", "hades2.error.notAttached", diagnostic=str(exc)) from exc
        except (ValueError, RendezvousMismatchError, RendezvousProtocolError) as exc:
            raise AdapterError(
                "incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=str(exc)
            ) from exc
        finally:
            if mailbox is not None and mailbox is not self._direct_mailbox:
                mailbox.close()
        if status == MGT_RDV_RESTART_REQUIRED:
            self.tainted = True
            raise AdapterError("restart_required", "hades2.error.restartRequired", diagnostic=diagnostic)
        if status != MGT_RDV_WAITING:
            raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=diagnostic)

    def alive(self):
        if self._direct_client is not None:
            return pid_alive(self.pid)
        if not self._worker.started or self._worker.terminal:
            return False
        try:
            return bool(self._call("transport.alive"))
        except AdapterError:
            return False

    def _bootstrap_mailbox(self, lifetime, socket_path):
        bootstrapped = self._call(
            "transport.bootstrap_mailbox",
            {"pid": lifetime.pid, "processIdentity": lifetime.identity, "socketPath": str(socket_path)},
        )
        if (
            bootstrapped is not True
            or self.pid is not None
            or self.cleanup_pending
            or self.pending_resume_pid is not None
        ):
            raise AdapterError(
                "outcome_unknown",
                "hades2.error.outcomeUnknownGeneric",
                diagnostic="Mailbox bootstrap did not confirm debugger release",
            )

    def _process_lifetime(self, pid):
        try:
            return ProcessLifetime(pid, identified_start(process_identity(pid)))
        except BoundedCommandTimeoutError:
            return ProcessLifetime(pid, None)

    def attach(self, pid, *, recover_lost_attach=False):
        lifetime = None
        if self._direct_client is not None:
            if self.pid == pid and self.alive():
                lifetime = self._process_lifetime(pid)
                if lifetime.identity is None:
                    raise AdapterError(
                        "disconnected", "hades2.error.notAttached", diagnostic="Cannot verify target process start"
                    )
                if self._direct_lifetime is not None and lifetime.same(self._direct_lifetime):
                    if self.tainted:
                        raise AdapterError("restart_required", "hades2.error.restartRequired")
                    self.last_attach_profile = {"reused": True, "warmRendezvous": True, "total": 0.0}
                    return
            self.detach()
        if recover_lost_attach and self.pid is None and not self._tainted:
            # Only a deliberate user connection can replace the terminal worker.
            self._worker.reopen_after_initial_attach_loss()
        started = time.monotonic()
        client = self._rendezvous_client(pid) if not self._worker.terminal and not self.cleanup_pending else None
        if client is None:
            self._call("transport.attach", {"pid": pid})
            return
        lifetime = lifetime or self._process_lifetime(pid)
        if lifetime.identity is None:
            self._call("transport.attach", {"pid": pid})
            return
        try:
            ping = client.ping()
        except RendezvousMismatchError as exc:
            raise AdapterError(
                "incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=str(exc)
            ) from exc
        except (OSError, RendezvousProtocolError):
            # PING is read-only. The debugger path still verifies the game image
            # before acting.
            self._call("transport.attach", {"pid": pid})
            return
        if ping is None:
            try:
                if self._bootstrap_guard is None:
                    self._bootstrap_mailbox(lifetime, client.socket_path)
                else:
                    self._bootstrap_guard(lifetime, lambda: self._bootstrap_mailbox(lifetime, client.socket_path))
            except AdapterError as exc:
                if (
                    exc.code != "rendezvous_unavailable"
                    or self.pid is not None
                    or self.cleanup_pending
                    or self.pending_resume_pid is not None
                    or self.tainted
                ):
                    raise
                self._call("transport.attach", {"pid": pid})
                return
        elif ping.tainted:
            self._tainted = True
            raise AdapterError("restart_required", "hades2.error.restartRequired")
        else:
            self._finish_prewarm()
        self._install_direct_slot(pid, client)
        self._direct_client = client
        self._direct_lifetime = lifetime
        self.pid = pid
        self.last_attach_profile = {
            **(self.last_attach_profile if ping is None else {}),
            "coldBootstrap" if ping is None else "warmRendezvous": True,
            "total": time.monotonic() - started,
        }

    def _cleanup_unavailable_error(self):
        diagnostic = (
            "LLDB sidecar is unavailable; target release is unconfirmed "
            f"(pid={self.pid}, cleanupPending={self.cleanup_pending}, "
            f"pendingResumePid={self.pending_resume_pid})."
        )
        return AdapterError(
            "detach_failed",
            "hades2.error.debuggerExited",
            diagnostic=diagnostic,
        )

    def detach(self):
        if self._direct_client is not None:
            if self.cleanup_pending:
                if not self._worker.cleanup_available:
                    raise self._cleanup_unavailable_error()
                self._call("transport.detach")
            if self._direct_mailbox is not None:
                self._direct_mailbox.close()
                self._direct_mailbox = None
            self._direct_client = None
            self._direct_lifetime = None
            self.pid = None
            self._tainted = False
            return
        if not self._worker.cleanup_available:
            if self.pid is not None or self.cleanup_pending or self.pending_resume_pid is not None:
                raise self._cleanup_unavailable_error()
            self._tainted = False
            self.cleanup_pending = False
            self.pending_resume_pid = None
            return
        self._call("transport.detach")

    def execute(self, source, *, expression_timeout_seconds=LUA_EXPRESSION_TIMEOUT_SECONDS):
        if self._direct_client is not None:
            if self.tainted:
                raise AdapterError("restart_required", "hades2.error.restartRequired")
            if not self.alive():
                raise AdapterError("disconnected", "hades2.error.notAttached")
            if self._direct_mailbox is None:
                self._install_direct_slot(self.pid, self._direct_client)
                if self._direct_mailbox is None:
                    raise AdapterError("waiting", "hades2.error.commandNotExecuted")
            mailbox = self._direct_mailbox
            started = time.monotonic()
            try:
                return mailbox.execute(source, timeout_seconds=expression_timeout_seconds)
            except AdapterError as exc:
                if exc.code == "resident_generation_missing":
                    # This receipt proves the source never ran. A later status
                    # may establish a fresh lease without replaying this call.
                    mailbox.close()
                    self._direct_mailbox = None
                raise
            finally:
                self.last_duration = time.monotonic() - started
                self.last_mailbox_profile = dict(mailbox.last_profile)
                self.last_expression_duration = float(self.last_mailbox_profile.get("executionSeconds", 0.0))
        return self._call(
            "transport.execute",
            {
                "source": source,
                "expressionTimeoutSeconds": expression_timeout_seconds,
            },
            allow_start=False,
        )

    def acknowledge_result(self):
        # The resident owner has accepted the complete reply. This RPC cannot
        # execute game work and is deliberately absent from _RISKY_METHODS.
        if self._direct_client is not None:
            if self._direct_mailbox is not None:
                try:
                    self._direct_mailbox.acknowledge()
                except Exception:
                    self.tainted = True
                    raise
            return
        self._call("transport.acknowledge_result", allow_start=False)

    def create_time_warp_controller(self, helper_path, image_names):
        return RemoteProcessTimeWarpController(
            self,
            helper_path=helper_path,
            image_names=image_names,
        )

    def close(self):
        self._finish_prewarm()
        if self._direct_client is not None:
            self.detach()
        owns_cleanup = self.pid is not None or self.cleanup_pending or self.pending_resume_pid is not None
        if owns_cleanup and not self._worker.cleanup_available:
            raise self._cleanup_unavailable_error()
        self._worker.close()
        # Only a successfully acknowledged worker close releases the lease.
        self.pid = None
        self._tainted = False
        self.cleanup_pending = False
        self.pending_resume_pid = None


class RemoteProcessTimeWarpController:
    """Process Time Warp facade executed over direct rendezvous or the LLDB sidecar."""

    def __init__(self, transport, *, helper_path, image_names):
        self._transport = transport
        self._helper_path = str(Path(helper_path))
        self._image_names = list(image_names)
        self._helper_uuid_cache = None

    def _helper_uuid_bytes(self):
        if self._helper_uuid_cache is None:
            self._helper_uuid_cache = slice_uuid_bytes(Path(self._helper_path), architecture="arm64")
        return self._helper_uuid_cache

    def _direct_control(self, subop, speed=1.0, *, mutate=False):
        client = self._transport._direct_client
        if self._transport.tainted:
            raise ProcessTimeWarpError(
                "restart_required",
                "host.timeWarp.error.restartRequired",
                diagnostic="上次调用结果不明，请重启游戏后重试。",
            )
        if not self._transport.alive():
            raise ProcessTimeWarpError(
                "disconnected",
                "host.timeWarp.error.disconnected",
                diagnostic="游戏进程已退出或调试连接已断开。",
            )
        try:
            helper_uuid = self._helper_uuid_bytes()
        except (FileNotFoundError, OSError, ValueError) as exc:
            raise ProcessTimeWarpError(
                "time_warp_helper_missing",
                "host.timeWarp.error.helperMissing",
                arguments=(self._helper_path,),
                diagnostic=f"Time Warp helper is missing: {self._helper_path}",
            ) from exc
        payload = _TW_CONTROL_STRUCT.pack(float(speed), helper_uuid)
        mailbox = self._transport._direct_mailbox
        if mailbox is None or not mailbox.installed:
            raise AdapterError("waiting", "hades2.error.commandNotExecuted")
        try:
            reply = client.control(subop, payload, hi=mailbox.generation_hi, lo=mailbox.generation_lo)
        except (RendezvousNotSentError, RendezvousPeerMismatchError) as exc:
            raise ProcessTimeWarpError(
                "disconnected",
                "host.timeWarp.error.disconnected",
                diagnostic=str(exc),
            ) from exc
        except (OSError, RendezvousProtocolError, RendezvousMismatchError) as exc:
            if mutate:
                self._transport.tainted = True
                raise AdapterError(
                    "outcome_unknown",
                    "hades2.error.outcomeUnknownGeneric",
                    diagnostic=str(exc),
                ) from exc
            raise ProcessTimeWarpError(
                "disconnected",
                "host.timeWarp.error.disconnected",
                diagnostic=str(exc),
            ) from exc
        if reply.tainted or reply.status == MGT_RDV_RESTART_REQUIRED:
            self._transport.tainted = True
        if reply.status == MGT_RDV_WAITING:
            raise AdapterError("waiting", "hades2.error.commandNotExecuted", diagnostic=reply.diagnostic)
        code = reply.u32_value
        if code == _TW_RES_OK and reply.status == MGT_RDV_OK:
            actual = float(reply.f64_value)
            if mutate and (not math.isfinite(actual) or abs(actual - speed) > 0.000001):
                raise ProcessTimeWarpError(
                    "time_warp_verify_failed",
                    "host.timeWarp.error.verifyFailed",
                    arguments=(f"{speed:g}", f"{actual:g}"),
                    diagnostic=f"Time Warp 设置校验失败（目标 {speed:g}，实际 {actual:g}）。",
                )
            return actual
        if code == _TW_RES_ABI_MISMATCH:
            abi = int(round(reply.f64_value))
            raise ProcessTimeWarpError(
                "time_warp_abi_mismatch",
                "host.timeWarp.error.abiMismatchVersion",
                arguments=(ProcessTimeWarpController.ABI_VERSION, abi),
                diagnostic=reply.diagnostic or f"Time Warp helper ABI mismatch ({abi})",
            )
        if code == _TW_RES_INSTALL_ERR:
            raise ProcessTimeWarpController._install_error(int(round(reply.f64_value)))
        if code == _TW_RES_STATE_UNKNOWN:
            state = int(round(reply.f64_value))
            raise ProcessTimeWarpError(
                "restart_required",
                "host.timeWarp.error.installStateUnknown",
                diagnostic=reply.diagnostic or f"Time Warp helper installation state is not usable ({state}).",
            )
        if code == _TW_RES_NO_CLOCK_BINDINGS:
            raise ProcessTimeWarpError(
                "time_warp_unsupported",
                "host.timeWarp.error.noClockBindings",
                diagnostic=reply.diagnostic or "目标镜像没有可用的 Time Warp 时钟绑定。",
            )
        if code == _TW_RES_SET_FAILED:
            rc = int(round(reply.f64_value))
            raise ProcessTimeWarpError(
                "time_warp_set_failed",
                "host.timeWarp.error.setFailed",
                arguments=(rc,),
                diagnostic=reply.diagnostic or f"Time Warp 设置失败（{rc}）。",
            )
        if code == _TW_RES_HELPER_MISSING:
            raise ProcessTimeWarpError(
                "time_warp_helper_missing",
                "host.timeWarp.error.helperMissing",
                arguments=(self._helper_path,),
                diagnostic=reply.diagnostic or f"Time Warp helper is missing: {self._helper_path}",
            )
        if code == _TW_RES_LOAD_FAILED:
            raise ProcessTimeWarpError(
                "time_warp_load_failed",
                "host.timeWarp.error.loadFailed",
                arguments=(reply.diagnostic,),
                diagnostic=reply.diagnostic or "Time Warp helper load failed",
            )
        if code == _TW_RES_LOADED_SYMBOLS_MISSING:
            raise ProcessTimeWarpError(
                "time_warp_load_failed",
                "host.timeWarp.error.loadedSymbolsMissing",
                diagnostic=reply.diagnostic or "Time Warp helper loaded without required exports",
            )
        raise AdapterError(
            "restart_required" if reply.status == MGT_RDV_RESTART_REQUIRED else "incompatible",
            "hades2.error.restartRequired"
            if reply.status == MGT_RDV_RESTART_REQUIRED
            else "hades2.error.commandConnectionUnavailable",
            diagnostic=reply.diagnostic,
        )

    def _configure(self):
        # Configuration belongs to a worker process. Reassert it through the
        # worker's idempotent owner so an idle child restart cannot lose it.
        self._transport._call(
            "time_warp.configure",
            {
                "helperPath": self._helper_path,
                "imageNames": self._image_names,
            },
            allow_start=False,
        )

    def _call(self, method, params=None):
        self._configure()
        return self._transport._call(method, params or {}, allow_start=False)

    def set_speed(self, value):
        if self._transport._direct_client is not None:
            speed = ProcessTimeWarpController._validate_speed(value)
            return self._direct_control(_MGT_H2_TW_SET_SPEED, speed, mutate=True)
        return self._call("time_warp.set_speed", {"value": value})

    def current_speed(self):
        if self._transport.pid is None:
            return 1.0
        if self._transport._direct_client is not None:
            return self._direct_control(_MGT_H2_TW_CURRENT, 1.0, mutate=False)
        return self._call("time_warp.current_speed")

    def reset(self):
        if self._transport.pid is None:
            return 1.0
        if self._transport._direct_client is not None:
            return self._direct_control(_MGT_H2_TW_RESET, 1.0, mutate=True)
        return self._call("time_warp.reset")
