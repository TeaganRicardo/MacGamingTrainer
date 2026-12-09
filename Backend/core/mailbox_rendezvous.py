"""Private local AF_UNIX rendezvous client for warm reconnect and native control.

The first cold attachment loads and bootstraps the module's mailbox consumer via
LLDB. Subsequent reconnects (and latency-sensitive native controls) talk directly
to the consumer's private per-PID socket using OS peer credentials, UUID
verification, and SCM_RIGHTS file-descriptor passing.
"""

from __future__ import annotations

import array
import ctypes
from dataclasses import dataclass
import os
from pathlib import Path
import socket
import struct
import sys
from typing import Any, Optional

from core.macho import MH_DYLIB, macho_slice_uuid

MGT_RDV_MAGIC = 0x4D475452
MGT_RDV_VERSION = 1

MGT_RDV_PING = 1
MGT_RDV_INSTALL_SLOT = 2
MGT_RDV_CONTROL = 3

MGT_RDV_FLAG_MAIN_THREAD = 1 << 0

MGT_RDV_OK = 0
MGT_RDV_FAILURE = -1
MGT_RDV_RESTART_REQUIRED = -2
MGT_RDV_WAITING = -3
MGT_RDV_MISMATCH = -4
MGT_RDV_UNSUPPORTED = -5

MGT_RDV_RESP_READY = 1 << 0
MGT_RDV_RESP_TAINTED = 1 << 1

_REQUEST_STRUCT = struct.Struct("<6I2Q16s16s")
_RESPONSE_STRUCT = struct.Struct("<2Ii3Id16s16s")
_MAX_DIAG_BYTES = 1024
_MAX_SUN_PATH_BYTES = 100

_DARWIN_TEMP_LOADED = False
_DARWIN_TEMP_DIR: Optional[Path] = None


class RendezvousMismatchError(RuntimeError):
    """Raised when the target's loaded helper or game UUID does not match expectations."""


class RendezvousProtocolError(RuntimeError):
    """Raised when the rendezvous socket returns malformed data."""


@dataclass(frozen=True)
class RendezvousPing:
    pid: int
    ready: bool
    tainted: bool
    flags: int


@dataclass(frozen=True)
class RendezvousControlReply:
    status: int
    u32_value: int
    f64_value: float
    ready: bool
    tainted: bool
    diagnostic: str


def darwin_user_temp_dir() -> Optional[Path]:
    """Return Darwin's per-user CS_DARWIN_USER_TEMP_DIR so host and game agree."""
    global _DARWIN_TEMP_LOADED, _DARWIN_TEMP_DIR
    if _DARWIN_TEMP_LOADED:
        return _DARWIN_TEMP_DIR
    _DARWIN_TEMP_LOADED = True
    if sys.platform != "darwin":
        return None
    try:
        libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        libc.confstr.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_size_t]
        libc.confstr.restype = ctypes.c_size_t
        buffer = ctypes.create_string_buffer(512)
        length = libc.confstr(65537, buffer, len(buffer))
        if 0 < length <= len(buffer):
            candidate = Path(os.fsdecode(buffer.value).rstrip("/"))
            if candidate.is_dir():
                _DARWIN_TEMP_DIR = candidate.resolve()
    except (OSError, AttributeError):
        _DARWIN_TEMP_DIR = None
    return _DARWIN_TEMP_DIR


def rendezvous_socket_path(tag: str, pid: int) -> Optional[Path]:
    """Compute the private per-PID AF_UNIX socket path for a game target."""
    if sys.platform != "darwin" or os.environ.get("MGT_MAILBOX_RENDEZVOUS", "1") == "0":
        return None
    if not tag or not isinstance(tag, str) or type(pid) is not int or pid <= 0:
        return None
    override = os.environ.get("MGT_MAILBOX_RENDEZVOUS_DIR", "").strip()
    base = Path(override).resolve() if override else darwin_user_temp_dir()
    if base is None:
        return None
    candidate = base / f"mgt-r-{tag}-{pid}.sock"
    if len(os.fsencode(candidate)) >= _MAX_SUN_PATH_BYTES:
        return None
    return candidate


def parse_uuid_bytes(uuid_text: str) -> bytes:
    """Decode a hyphenated or compact UUID hex string into 16 raw Mach-O bytes."""
    cleaned = uuid_text.replace("-", "").strip()
    raw = bytes.fromhex(cleaned)
    if len(raw) != 16:
        raise ValueError(f"UUID must decode to 16 bytes, got {len(raw)}")
    return raw


def slice_uuid_bytes(path: Path, *, architecture: str) -> bytes:
    """Read the 16 raw Mach-O LC_UUID bytes for the packaged slice."""
    return parse_uuid_bytes(
        macho_slice_uuid(
            path,
            architecture=architecture,
            require_filetype=MH_DYLIB,
            allow_fat=True,
            dashed=False,
        )
    )


def pid_alive(pid: int) -> bool:
    """Check process existence cleanly without spawning a subprocess."""
    if type(pid) is not int or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def _recv_exact(sock: socket.socket, count: int) -> bytes:
    chunks: list[bytes] = []
    received = 0
    while received < count:
        chunk = sock.recv(count - received)
        if not chunk:
            raise RendezvousProtocolError("Unexpected EOF reading rendezvous response")
        chunks.append(chunk)
        received += len(chunk)
    return b"".join(chunks)


def _unlink_if_dead(socket_path: Path, pid: int) -> None:
    if pid_alive(pid):
        return
    try:
        socket_path.unlink()
    except OSError:
        pass


class MailboxRendezvousClient:
    """Short-lived transactional AF_UNIX client for one live target PID."""

    def __init__(
        self,
        socket_path: Path,
        target_pid: int,
        *,
        dylib_uuid_bytes: bytes,
        game_uuid_bytes: bytes,
    ) -> None:
        if len(dylib_uuid_bytes) != 16 or len(game_uuid_bytes) != 16:
            raise ValueError("Rendezvous identity requires 16-byte UUIDs")
        self.socket_path = Path(socket_path)
        self.target_pid = int(target_pid)
        self.dylib_uuid_bytes = bytes(dylib_uuid_bytes)
        self.game_uuid_bytes = bytes(game_uuid_bytes)

    def _roundtrip(
        self,
        *,
        opcode: int,
        subop: int = 0,
        flags: int = 0,
        hi: int = 0,
        lo: int = 0,
        payload: bytes = b"",
        fds: tuple[int, ...] = (),
        timeout: float = 2.5,
    ) -> tuple[int, int, int, float, str]:
        header = _REQUEST_STRUCT.pack(
            MGT_RDV_MAGIC,
            MGT_RDV_VERSION,
            opcode,
            subop,
            len(payload),
            flags,
            hi,
            lo,
            self.dylib_uuid_bytes,
            self.game_uuid_bytes,
        )
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            sock.settimeout(timeout)
            sock.connect(os.fsencode(self.socket_path))
            if fds:
                ancillary = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))]
                sent = sock.sendmsg([header + payload if payload else header], ancillary)
                expected = len(header) + len(payload)
                if sent < expected:
                    sock.sendall((header + payload)[sent:])
            else:
                sock.sendall(header + payload)
            raw_resp = _recv_exact(sock, _RESPONSE_STRUCT.size)
            magic, version, status, resp_flags, u32_value, diag_len, f64_value, resp_dylib, resp_game = (
                _RESPONSE_STRUCT.unpack(raw_resp)
            )
            if magic != MGT_RDV_MAGIC or version != MGT_RDV_VERSION or diag_len > _MAX_DIAG_BYTES:
                raise RendezvousProtocolError("Malformed rendezvous response header")
            diagnostic = _recv_exact(sock, diag_len).decode("utf-8", errors="replace") if diag_len else ""
            if status == MGT_RDV_MISMATCH or resp_dylib != self.dylib_uuid_bytes or resp_game != self.game_uuid_bytes:
                raise RendezvousMismatchError(diagnostic or "Target rendezvous identity mismatch")
            return status, resp_flags, u32_value, f64_value, diagnostic
        finally:
            sock.close()

    def ping(self, *, timeout: float = 0.5) -> Optional[RendezvousPing]:
        """Probe the target rendezvous socket. Returns None if absent or refused."""
        try:
            status, flags, pid, _f64, diagnostic = self._roundtrip(opcode=MGT_RDV_PING, timeout=timeout)
        except (FileNotFoundError, ConnectionRefusedError, ConnectionResetError, BrokenPipeError, TimeoutError):
            _unlink_if_dead(self.socket_path, self.target_pid)
            return None
        except OSError:
            _unlink_if_dead(self.socket_path, self.target_pid)
            return None
        if status != MGT_RDV_OK or pid != self.target_pid:
            raise RendezvousProtocolError(diagnostic or f"Unexpected rendezvous ping pid={pid}")
        return RendezvousPing(
            pid=pid,
            ready=bool(flags & MGT_RDV_RESP_READY),
            tainted=bool(flags & MGT_RDV_RESP_TAINTED),
            flags=flags,
        )

    def install_slot(self, mailbox: Any, *, timeout: float = 3.0) -> tuple[int, str]:
        """Transfer the shared slot and event-wakeup fd to the target via SCM_RIGHTS."""
        wake_read, wake_write = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
        slot_fd = -1
        keep_wake_read = False
        try:
            slot_fd = os.open(mailbox.path, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
            status, _flags, _u32, _f64, diagnostic = self._roundtrip(
                opcode=MGT_RDV_INSTALL_SLOT,
                hi=mailbox.generation_hi,
                lo=mailbox.generation_lo,
                fds=(slot_fd, wake_write.fileno()),
                timeout=timeout,
            )
            if status == MGT_RDV_OK:
                mailbox.attach_wake_socket(wake_read)
                keep_wake_read = True
                mailbox.installed_in_target()
            return status, diagnostic
        finally:
            if slot_fd >= 0:
                os.close(slot_fd)
            wake_write.close()
            if not keep_wake_read:
                wake_read.close()

    def control(
        self,
        subop: int,
        payload: bytes = b"",
        *,
        main_thread: bool = False,
        hi: int = 0,
        lo: int = 0,
        timeout: Optional[float] = None,
    ) -> RendezvousControlReply:
        """Execute a module-owned native control command over the rendezvous socket."""
        flags = MGT_RDV_FLAG_MAIN_THREAD if main_thread else 0
        effective_timeout = (3.0 if main_thread else 2.5) if timeout is None else timeout
        status, resp_flags, u32_value, f64_value, diagnostic = self._roundtrip(
            opcode=MGT_RDV_CONTROL,
            subop=subop,
            flags=flags,
            hi=hi,
            lo=lo,
            payload=payload,
            timeout=effective_timeout,
        )
        return RendezvousControlReply(
            status=status,
            u32_value=u32_value,
            f64_value=f64_value,
            ready=bool(resp_flags & MGT_RDV_RESP_READY),
            tainted=bool(resp_flags & MGT_RDV_RESP_TAINTED),
            diagnostic=diagnostic,
        )
