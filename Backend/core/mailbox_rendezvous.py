"""Private AF_UNIX rendezvous with an already loaded mailbox consumer."""

from __future__ import annotations

import array
from dataclasses import dataclass
from functools import lru_cache
import os
from pathlib import Path
import socket
import stat
import struct
import sys
from typing import Any, Optional

from core.macho import MH_DYLIB, macho_slice_uuid

MGT_RDV_MAGIC = 0x4D475452
MGT_RDV_VERSION = 1

MGT_RDV_PING = 1
MGT_RDV_INSTALL_SLOT = 2
MGT_RDV_CONTROL = 3

MGT_RDV_OK = 0
MGT_RDV_RESTART_REQUIRED = -2
MGT_RDV_WAITING = -3
MGT_RDV_MISMATCH = -4
MGT_RDV_UNAUTHORIZED = -6

MGT_RDV_RESP_READY = 1 << 0
MGT_RDV_RESP_TAINTED = 1 << 1

_REQUEST_STRUCT = struct.Struct("<5I4x2Q16s16s")
_RESPONSE_STRUCT = struct.Struct("<2Ii3Id16s16s")
_MAX_DIAG_BYTES = 1024
_MAX_SUN_PATH_BYTES = 104
_CS_DARWIN_USER_TEMP_DIR = 65537
_SOL_LOCAL = 0
_LOCAL_PEERPID = 2


class RendezvousNotSentError(OSError):
    """Socket setup failed before attempting to publish a request."""


class RendezvousMismatchError(RuntimeError):
    """Raised when the target's loaded helper or game UUID does not match expectations."""


class RendezvousPeerMismatchError(RendezvousMismatchError):
    """The kernel identified a different peer before request publication."""


class RendezvousProtocolError(RuntimeError):
    """Raised when the rendezvous socket returns malformed data."""


@dataclass(frozen=True)
class RendezvousPing:
    pid: int
    ready: bool
    tainted: bool


@dataclass(frozen=True)
class RendezvousControlReply:
    status: int
    u32_value: int
    f64_value: float
    ready: bool
    tainted: bool
    diagnostic: str


@lru_cache(maxsize=1)
def darwin_user_temp_dir() -> Optional[Path]:
    """Return Darwin's per-user temporary directory."""
    if sys.platform != "darwin":
        return None
    try:
        path = os.confstr(_CS_DARWIN_USER_TEMP_DIR)
        return Path(path).resolve(strict=True) if path else None
    except (OSError, RuntimeError, ValueError):
        return None


def rendezvous_socket_path(tag: str, pid: int) -> Optional[Path]:
    """Compute the private per-PID AF_UNIX socket path for a game target."""
    if sys.platform != "darwin" or os.environ.get("MGT_MAILBOX_RENDEZVOUS", "1") == "0":
        return None
    if not isinstance(tag, str) or not tag.isascii() or not tag.isalnum() or type(pid) is not int or pid <= 0:
        return None
    override = os.environ.get("MGT_MAILBOX_RENDEZVOUS_DIR", "").strip()
    try:
        base = Path(override).resolve(strict=True) if override else darwin_user_temp_dir()
        if base is None:
            return None
        directory = base.stat()
    except (OSError, RuntimeError, ValueError):
        return None
    if not stat.S_ISDIR(directory.st_mode) or directory.st_uid != os.getuid() or directory.st_mode & 0o077:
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
        payload: bytes = b"",
        hi: int = 0,
        lo: int = 0,
        fds: tuple[int, ...] = (),
        timeout: float = 2.5,
    ) -> tuple[int, int, int, float, str]:
        header = _REQUEST_STRUCT.pack(
            MGT_RDV_MAGIC,
            MGT_RDV_VERSION,
            opcode,
            subop,
            len(payload),
            hi,
            lo,
            self.dylib_uuid_bytes,
            self.game_uuid_bytes,
        )
        message = header + payload
        sock = None
        try:
            try:
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                sock.settimeout(timeout)
                sock.connect(os.fsencode(self.socket_path))
                peer_pid = sock.getsockopt(_SOL_LOCAL, _LOCAL_PEERPID)
            except OSError as error:
                raise RendezvousNotSentError(*error.args) from error
            if peer_pid != self.target_pid:
                raise RendezvousPeerMismatchError(f"Unexpected rendezvous peer PID {peer_pid}")
            if fds:
                ancillary = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))]
                sent = sock.sendmsg([message], ancillary)
                if sent < len(message):
                    sock.sendall(message[sent:])
            else:
                sock.sendall(message)
            raw_resp = _recv_exact(sock, _RESPONSE_STRUCT.size)
            magic, version, status, resp_flags, u32_value, diag_len, f64_value, resp_dylib, resp_game = (
                _RESPONSE_STRUCT.unpack(raw_resp)
            )
            if magic != MGT_RDV_MAGIC or version != MGT_RDV_VERSION:
                raise RendezvousProtocolError("Malformed rendezvous response header")
            if status == MGT_RDV_MISMATCH or resp_dylib != self.dylib_uuid_bytes or resp_game != self.game_uuid_bytes:
                raise RendezvousMismatchError("Target rendezvous identity mismatch")
            if diag_len > _MAX_DIAG_BYTES:
                raise RendezvousProtocolError("Malformed rendezvous diagnostic length")
            diagnostic = _recv_exact(sock, diag_len).decode("utf-8", errors="replace") if diag_len else ""
            return status, resp_flags, u32_value, f64_value, diagnostic
        finally:
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass

    def ping(self, *, timeout: float = 0.5) -> Optional[RendezvousPing]:
        """Probe the target rendezvous socket. Returns None if absent or refused."""
        try:
            status, flags, pid, _, diagnostic = self._roundtrip(opcode=MGT_RDV_PING, timeout=timeout)
        except RendezvousNotSentError as error:
            if isinstance(error.__cause__, (FileNotFoundError, ConnectionRefusedError)):
                return None
            raise
        if status != MGT_RDV_OK:
            raise RendezvousProtocolError(diagnostic or f"Unexpected rendezvous ping status={status}")
        if pid != self.target_pid:
            raise RendezvousMismatchError(f"Unexpected rendezvous ping pid={pid}")
        return RendezvousPing(
            pid=pid,
            ready=bool(flags & MGT_RDV_RESP_READY),
            tainted=bool(flags & MGT_RDV_RESP_TAINTED),
        )

    def install_slot(self, mailbox: Any, *, wake: bool = True, timeout: float = 3.0) -> tuple[int, str]:
        """Transfer the slot and, when enabled, one endpoint of a wake socketpair."""
        slot_fd = os.open(mailbox.path, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
        wake_read = wake_write = None
        try:
            fds = (slot_fd,)
            if wake:
                wake_read, wake_write = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
                fds += (wake_write.fileno(),)
            status, _flags, _pid, _, diagnostic = self._roundtrip(
                opcode=MGT_RDV_INSTALL_SLOT,
                hi=mailbox.generation_hi,
                lo=mailbox.generation_lo,
                fds=fds,
                timeout=timeout,
            )
            if status == MGT_RDV_OK:
                mailbox.installed_in_target()
                if wake_read is not None:
                    mailbox.attach_wake_socket(wake_read)
                    wake_read = None
            return status, diagnostic
        finally:
            os.close(slot_fd)
            if wake_write is not None:
                wake_write.close()
            if wake_read is not None:
                wake_read.close()

    def control(
        self,
        subop: int,
        payload: bytes = b"",
        *,
        hi: int,
        lo: int,
        timeout: float = 3.0,
    ) -> RendezvousControlReply:
        """Execute a module-owned native control command over the rendezvous socket."""
        status, resp_flags, u32_value, f64_value, diagnostic = self._roundtrip(
            opcode=MGT_RDV_CONTROL,
            subop=subop,
            hi=hi,
            lo=lo,
            payload=payload,
            timeout=timeout,
        )
        return RendezvousControlReply(
            status=status,
            u32_value=u32_value,
            f64_value=f64_value,
            ready=bool(resp_flags & MGT_RDV_RESP_READY),
            tainted=bool(resp_flags & MGT_RDV_RESP_TAINTED),
            diagnostic=diagnostic,
        )
