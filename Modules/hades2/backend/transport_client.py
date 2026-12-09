"""Main-backend client for the Hades II Xcode-Python LLDB sidecar.

The application backend runs on bundled CPython. Only the game-owned debugger
sidecar runs under Xcode's Python so the LLDB extension ABI cannot constrain the
rest of the backend runtime. Core owns generic child-process/JSONL mechanics;
all LLDB methods, failure meaning and runtime state remain Hades-owned here.
"""

from __future__ import annotations

import math
import os
from pathlib import Path
import struct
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
    RendezvousProtocolError,
    parse_uuid_bytes,
    pid_alive,
    rendezvous_socket_path,
    slice_uuid_bytes,
)
from core.process_time_warp import ProcessTimeWarpController, ProcessTimeWarpError
from core.sidecar import JsonLineSidecarClient, SidecarStartError, SidecarTerminalError

from .config import (
    BACKEND_ROOT,
    LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS,
    MODULE_NATIVE_DIR,
    SUPPORTED_BUILD,
)
from .mailbox import Hades2CommandMailbox
from .operation_budgets import LUA_EXPRESSION_TIMEOUT_SECONDS


_WORKER_PROTOCOL_VERSION = 1
_RISKY_METHODS = frozenset(
    {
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


class _LLDBWorkerClient:
    def __init__(self, sidecar=None, on_state=None):
        self._sidecar = sidecar or self._make_sidecar()
        self._using_default_sidecar = sidecar is None and type(self)._make_sidecar is _DEFAULT_MAKE_SIDECAR
        self._on_state = on_state
        self._lock = threading.RLock()
        self._hello_complete = False
        self._supports_bootstrap = False
        self._prewarm_started = False
        self._terminal_error = None
        self._semantic_terminal_error = None
        self._initial_attach_reply_lost = False

    @property
    def supports_bootstrap(self):
        return self._supports_bootstrap

    @property
    def uses_default_sidecar(self):
        return self._using_default_sidecar and isinstance(self._sidecar, JsonLineSidecarClient)

    def prewarm_async(self):
        with self._lock:
            if not self.uses_default_sidecar or self._prewarm_started or self._hello_complete or self.terminal:
                return
            self._prewarm_started = True

        def _warm():
            with self._lock:
                if self.terminal or self._hello_complete:
                    return
                try:
                    self._start()
                except AdapterError:
                    pass

        thread = threading.Thread(target=_warm, name="mgt-h2-sidecar-prewarm", daemon=True)
        thread.start()

    @staticmethod
    def _make_sidecar():
        backend_root = BACKEND_ROOT
        environment = dict(os.environ)
        existing_path = environment.get("PYTHONPATH", "")
        environment["PYTHONPATH"] = (
            str(backend_root) if not existing_path else str(backend_root) + os.pathsep + existing_path
        )
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        return JsonLineSidecarClient(
            [
                "/usr/bin/xcrun",
                "python3",
                "-u",
                "-m",
                "games.hades2.lldb_worker",
            ],
            cwd=backend_root,
            env=environment,
            reply_timeout_seconds=LLDB_SIDECAR_REPLY_TIMEOUT_SECONDS,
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
        try:
            return self._sidecar.request(
                method,
                params or {},
                outcome_unknown_on_loss=method in _RISKY_METHODS,
                allow_start=False,
            )
        except (SidecarStartError, SidecarTerminalError) as error:
            if (
                method in ("transport.attach", "transport.bootstrap_mailbox")
                and isinstance(error, SidecarTerminalError)
                and not error.outcome_unknown
            ):
                # The worker was terminated without acknowledging a pre-session
                # attach. No Lua or Time Warp mutation crossed this IPC seam.
                # Only a *later explicit attach* may create a fresh worker.
                self._initial_attach_reply_lost = True
            self._raise_sidecar_failure(error)

    def _start(self):
        with self._lock:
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
                self._supports_bootstrap = False
                raise AdapterError(
                    "debugger_protocol",
                    "hades2.error.debuggerProtocol",
                    diagnostic=f"worker hello={result!r}",
                )
            self._supports_bootstrap = result.get("supportsBootstrap") is True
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
        # A method can fail after changing the attachment. Adopt the worker's
        # authoritative observation before propagating either result or error.
        if self._on_state is not None:
            self._on_state(response.get("state"))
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
        if method in ("transport.attach", "transport.bootstrap_mailbox"):
            self._initial_attach_reply_lost = False
        return response.get("result"), response.get("state")

    def reopen_after_initial_attach_loss(self):
        """Discard a dead pre-session worker on the next explicit attach only."""
        with self._lock:
            if (
                not self._initial_attach_reply_lost
                or self._terminal_error is None
                or self._terminal_error.code != "restart_required"
            ):
                return False
            # Generic sidecar loss already terminated the old worker. A fresh
            # attach must independently pass the native debugger's ownership and
            # permission checks; we do not assume that a prior attach completed.
            self._sidecar.close()
            self._sidecar = self._make_sidecar()
            self._using_default_sidecar = type(self)._make_sidecar is _DEFAULT_MAKE_SIDECAR
            self._hello_complete = False
            self._supports_bootstrap = False
            self._prewarm_started = False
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
        with self._lock:
            # Semantic outcome-unknown blocks game work, but a trusted live worker
            # may still detach the debugger and release the target safely.
            if self.cleanup_available:
                self.call("transport.close")
                self._semantic_terminal_error = None
            # Never respawn a dead worker or send cleanup over an untrusted IPC seam.
            self._sidecar.close()
            self._hello_complete = False
            self._supports_bootstrap = False
            self._prewarm_started = False
            self._initial_attach_reply_lost = False


_DEFAULT_MAKE_SIDECAR = _LLDBWorkerClient._make_sidecar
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
_TW_CONTROL_HEADER_STRUCT = struct.Struct("<d16sII")


class Hades2LuaTransport:
    """Resident-session transport backed by direct mailbox rendezvous or LLDB sidecar."""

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
        self._direct_slot_pending = False
        self._helper_uuid_bytes = None
        self._game_uuid_bytes = None

    def _adopt_state(self, state):
        if not isinstance(state, dict):
            return
        pid = state.get("pid")
        self.pid = pid if type(pid) is int and pid > 0 else None
        self._tainted = state.get("tainted") is True
        self.cleanup_pending = state.get("cleanupPending") is True
        pending_resume_pid = state.get("pendingResumePid")
        self.pending_resume_pid = (
            pending_resume_pid if type(pending_resume_pid) is int and pending_resume_pid > 0 else None
        )
        duration = state.get("lastDuration")
        self.last_duration = float(duration) if type(duration) in (int, float) else 0.0
        expression = state.get("lastExpressionDuration")
        self.last_expression_duration = float(expression) if type(expression) in (int, float) else 0.0
        profile = state.get("lastAttachProfile")
        self.last_attach_profile = dict(profile) if isinstance(profile, dict) else {}
        mailbox = state.get("lastMailboxProfile")
        self.last_mailbox_profile = dict(mailbox) if isinstance(mailbox, dict) else {}

    def _call(self, method, params=None, *, allow_start=True):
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
        if self._tainted and self._direct_mailbox is not None:
            self._direct_mailbox.poison()
        if self._direct_client is None:
            self._worker.mark_tainted(self._tainted)

    def _rendezvous_identities(self):
        if self._helper_uuid_bytes is None:
            self._helper_uuid_bytes = slice_uuid_bytes(_MAILBOX_LIBRARY_PATH, architecture="arm64")
        if self._game_uuid_bytes is None:
            self._game_uuid_bytes = parse_uuid_bytes(SUPPORTED_BUILD["uuid"])
        return self._helper_uuid_bytes, self._game_uuid_bytes

    def _direct_eligible(self, pid):
        if (
            sys.platform != "darwin"
            or os.environ.get("MGT_HADES2_TRANSPORT", "mailbox") != "mailbox"
            or type(self._worker) is not _LLDBWorkerClient
            or not self._worker.uses_default_sidecar
            or type(pid) is not int
            or pid <= 0
            or rendezvous_socket_path("h2", pid) is None
        ):
            return False
        try:
            self._rendezvous_identities()
        except (OSError, ValueError):
            return False
        return True

    def prewarm(self, pid=None):
        if (
            sys.platform != "darwin"
            or os.environ.get("MGT_HADES2_TRANSPORT", "mailbox") != "mailbox"
            or type(self._worker) is not _LLDBWorkerClient
            or not self._worker.uses_default_sidecar
        ):
            return
        if type(pid) is int and pid > 0:
            sock = rendezvous_socket_path("h2", pid)
            if sock is not None and sock.exists():
                return
        self._worker.prewarm_async()

    def _install_direct_slot(self, pid, client):
        mailbox = Hades2CommandMailbox(_MAILBOX_LIBRARY_PATH, pid, alive=lambda: pid_alive(pid))
        try:
            status, diag = client.install_slot(mailbox)
        except Exception:
            mailbox.close()
            raise
        if status == MGT_RDV_OK:
            self._direct_mailbox = mailbox
            self._direct_slot_pending = False
            return True
        mailbox.close()
        self._direct_mailbox = None
        if status == MGT_RDV_WAITING:
            self._direct_slot_pending = True
            return False
        if status == MGT_RDV_RESTART_REQUIRED:
            self._tainted = True
            raise AdapterError("restart_required", "hades2.error.restartRequired", diagnostic=diag)
        raise AdapterError("incompatible", "hades2.error.commandConnectionUnavailable", diagnostic=diag)

    def alive(self):
        if self._direct_client is not None:
            return self.pid is not None and pid_alive(self.pid)
        if not self._worker.started or self._worker.terminal:
            return False
        try:
            return bool(self._call("transport.alive"))
        except AdapterError:
            return False

    def attach(self, pid, *, recover_lost_attach=False):
        started = time.monotonic()
        if self._direct_client is not None:
            if self.pid == pid and not self.tainted and self.alive():
                self.last_attach_profile = {"reused": True, "warmRendezvous": True, "total": 0.0}
                return
            self.detach()
        if recover_lost_attach and self.pid is None and not self._tainted:
            # Only a deliberate user connection can replace the terminal worker.
            self._worker.reopen_after_initial_attach_loss()
        if self._direct_eligible(pid):
            sock = rendezvous_socket_path("h2", pid)
            if sock is not None:
                dylib_uuid, game_uuid = self._rendezvous_identities()
                client = MailboxRendezvousClient(
                    sock,
                    pid,
                    dylib_uuid_bytes=dylib_uuid,
                    game_uuid_bytes=game_uuid,
                )
                try:
                    ping = client.ping()
                except RendezvousMismatchError as exc:
                    raise AdapterError(
                        "incompatible",
                        "hades2.error.commandConnectionUnavailable",
                        diagnostic=str(exc),
                    ) from exc
                except RendezvousProtocolError as exc:
                    raise AdapterError(
                        "incompatible",
                        "hades2.error.commandConnectionUnavailable",
                        diagnostic=str(exc),
                    ) from exc
                if ping is not None:
                    if ping.tainted:
                        self._tainted = True
                        raise AdapterError(
                            "restart_required",
                            "hades2.error.restartRequired",
                            diagnostic="Target mailbox consumer is tainted.",
                        )
                    try:
                        self._install_direct_slot(pid, client)
                    except (RendezvousMismatchError, RendezvousProtocolError) as exc:
                        raise AdapterError(
                            "incompatible",
                            "hades2.error.commandConnectionUnavailable",
                            diagnostic=str(exc),
                        ) from exc
                    except (FileNotFoundError, ConnectionRefusedError, ConnectionResetError, BrokenPipeError, OSError):
                        ping = None
                    if ping is not None:
                        self._direct_client = client
                        self.pid = pid
                        self._tainted = False
                        self.cleanup_pending = False
                        self.pending_resume_pid = None
                        self.last_attach_profile = {
                            "warmRendezvous": True,
                            "total": time.monotonic() - started,
                        }
                        return
                self._worker._start()
                if self._worker.supports_bootstrap:
                    self._call("transport.bootstrap_mailbox", {"pid": pid, "socketPath": str(sock)})
                    bootstrap_profile = dict(self.last_attach_profile)
                    try:
                        self._worker.close()
                    except AdapterError:
                        pass
                    try:
                        self._install_direct_slot(pid, client)
                    except (RendezvousMismatchError, RendezvousProtocolError) as exc:
                        raise AdapterError(
                            "incompatible",
                            "hades2.error.commandConnectionUnavailable",
                            diagnostic=str(exc),
                        ) from exc
                    except (
                        FileNotFoundError,
                        ConnectionRefusedError,
                        ConnectionResetError,
                        BrokenPipeError,
                        OSError,
                    ) as exc:
                        raise AdapterError(
                            "disconnected",
                            "hades2.error.notAttached",
                            diagnostic=str(exc),
                        ) from exc
                    self._direct_client = client
                    self.pid = pid
                    self._tainted = False
                    self.cleanup_pending = False
                    self.pending_resume_pid = None
                    self.last_attach_profile = {
                        **bootstrap_profile,
                        "coldBootstrap": True,
                        "total": time.monotonic() - started,
                    }
                    return
                self._call("transport.attach", {"pid": pid})
                return
        self._call("transport.attach", {"pid": pid})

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
            mailbox = self._direct_mailbox
            self._direct_mailbox = None
            if mailbox is not None:
                mailbox.close()
            self._direct_client = None
            self._direct_slot_pending = False
            self.pid = None
            self._tainted = False
            self.cleanup_pending = False
            self.pending_resume_pid = None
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
            if self._tainted:
                raise AdapterError("restart_required", "hades2.error.restartRequired")
            if self.pid is None:
                raise AdapterError("disconnected", "hades2.error.notAttached")
            if self._direct_mailbox is None or not self._direct_mailbox.installed or self._direct_mailbox._closed:
                try:
                    installed = self._install_direct_slot(self.pid, self._direct_client)
                except (RendezvousMismatchError, RendezvousProtocolError) as exc:
                    raise AdapterError(
                        "incompatible",
                        "hades2.error.commandConnectionUnavailable",
                        diagnostic=str(exc),
                    ) from exc
                except (
                    FileNotFoundError,
                    ConnectionRefusedError,
                    ConnectionResetError,
                    BrokenPipeError,
                    OSError,
                ) as exc:
                    raise AdapterError("disconnected", "hades2.error.notAttached", diagnostic=str(exc)) from exc
                if not installed:
                    raise AdapterError("waiting", "hades2.error.commandNotExecuted")
            started = time.monotonic()
            try:
                result = self._direct_mailbox.execute(source, timeout_seconds=expression_timeout_seconds)
            except AdapterError as exc:
                self.last_duration = time.monotonic() - started
                if exc.code == "resident_generation_missing":
                    mailbox = self._direct_mailbox
                    self._direct_mailbox = None
                    self._direct_slot_pending = True
                    if mailbox is not None:
                        mailbox.close()
                elif self._direct_mailbox is not None and self._direct_mailbox.tainted:
                    self._tainted = True
                raise
            finally:
                if self._direct_mailbox is not None:
                    self.last_mailbox_profile = dict(self._direct_mailbox.last_profile)
                    self.last_expression_duration = float(self.last_mailbox_profile.get("executionSeconds", 0.0) or 0.0)
                    if self._direct_mailbox.tainted:
                        self._tainted = True
            self.last_duration = float(
                self.last_mailbox_profile.get("roundTripSeconds", time.monotonic() - started) or 0.0
            )
            return result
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
                except AdapterError:
                    if self._direct_mailbox.tainted:
                        self._tainted = True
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
        if self._direct_client is not None:
            self.detach()
            self._worker.close()
            return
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
        self._image_payload = "\n".join(self._image_names).encode("utf-8")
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
            if not mutate:
                return 1.0
            raise ProcessTimeWarpError(
                "time_warp_helper_missing",
                "host.timeWarp.error.helperMissing",
                arguments=(self._helper_path,),
                diagnostic=f"Time Warp helper is missing: {self._helper_path}",
            ) from exc
        path_bytes = os.fsencode(self._helper_path)
        payload = (
            _TW_CONTROL_HEADER_STRUCT.pack(
                float(speed),
                helper_uuid,
                len(path_bytes),
                len(self._image_payload),
            )
            + path_bytes
            + self._image_payload
        )
        try:
            reply = client.control(subop, payload, main_thread=False)
        except RendezvousMismatchError as exc:
            raise ProcessTimeWarpError(
                "time_warp_load_failed",
                "host.timeWarp.error.loadFailed",
                arguments=(str(exc),),
                diagnostic=str(exc),
            ) from exc
        except (OSError, RendezvousProtocolError) as exc:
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
