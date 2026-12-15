"""Command publication and receipts over the native single-flight mailbox.

Only the game-thread consumer runs a request. This process owns byte
publication, bounded waiting and the distinction between a cancelled request
and unknown work. The module's native mailbox library is also loaded locally,
so C11 atomics, rather than Python mmap writes, publish every cross-process
transition (Native/CommandMailbox/MailboxProtocol.h).

Core owns every receipt transition: it acknowledges a cancellation or a known
refusal, and poisons the lease when an outcome is unknown. A successful reply
stays pending until the caller accepts it with acknowledge(). A module
subclasses CommandMailbox, sets the class attributes below, defines the error
hooks and classifies each ERROR receipt with `_classify_error`. The payload
language is the module's business.
"""

import ctypes
from dataclasses import dataclass
import logging
import math
import mmap
import os
from pathlib import Path
import secrets
import select
import tempfile
import time

from core.adapter import AdapterError
from core.operation_profile import record


OK, EMPTY, BUSY, STALE, INVALID, CLOSED, POISONED, DUPLICATE, CAPACITY = range(9)
SUCCESS, ERROR, CANCELLED, UNKNOWN = range(4)
ABI_VERSION = 2
# MGTMailboxInstallStatus, returned by a module's MGTCommandMailboxInstall.
INSTALL_SUCCESS, INSTALL_FAILURE, INSTALL_RESTART_REQUIRED = 0, -1, -2


def check_install_status(status, message, mailbox, transport, *, restart_required_key, refused_key):
    """Raise for a failed install. Restart-required poisons the lease and taints the attachment."""
    if status == INSTALL_SUCCESS:
        return
    diagnostic = f"Native mailbox install status={status}: {message}"
    if status == INSTALL_RESTART_REQUIRED:
        mailbox.poison()
        transport.tainted = True
        raise AdapterError("restart_required", restart_required_key, diagnostic=diagnostic)
    raise AdapterError("incompatible", refused_key, diagnostic=diagnostic)


@dataclass(frozen=True)
class Refusal:
    """The request's outcome is known. Core acknowledges the receipt and raises `error`."""

    error: Exception


@dataclass(frozen=True)
class UnknownOutcome:
    """The request may have changed the game. Core poisons the lease and raises the outcome-unknown error."""

    detail: str


class _Receipt(ctypes.Structure):
    _fields_ = [
        ("generation_hi", ctypes.c_uint64),
        ("generation_lo", ctypes.c_uint64),
        ("sequence", ctypes.c_uint64),
        ("outcome", ctypes.c_uint32),
        ("status", ctypes.c_int32),
        ("length", ctypes.c_size_t),
        ("execution_ns", ctypes.c_uint64),
        ("queue_ns", ctypes.c_uint64),
    ]


def _bind_library(path, label):
    library = ctypes.CDLL(str(path))
    pointer, u64 = ctypes.c_void_p, ctypes.c_uint64
    u32, size = ctypes.c_uint32, ctypes.c_size_t
    signatures = {
        "MGTMailboxABI": ([], u32),
        "MGTMailboxSize": ([], size),
        "MGTMailboxInit": ([pointer, size, u64, u64, u32, u32], ctypes.c_int),
        "MGTMailboxSubmit": ([pointer, u64, u64, u64, pointer, size], ctypes.c_int),
        "MGTMailboxRead": ([pointer, u64, u64, u64, ctypes.POINTER(_Receipt), pointer, size], ctypes.c_int),
        "MGTMailboxAck": ([pointer, u64, u64, u64], ctypes.c_int),
        "MGTMailboxCancel": ([pointer, u64, u64, u64], ctypes.c_int),
        "MGTMailboxClose": ([pointer, u64, u64], ctypes.c_int),
        "MGTMailboxPoison": ([pointer, u64, u64], ctypes.c_int),
        "MGTMailboxDiagnostics": ([pointer, u64, u64, ctypes.POINTER(u64), size], ctypes.c_int),
    }
    for name, (arguments, result) in signatures.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    if library.MGTMailboxABI() != ABI_VERSION:
        raise ValueError(f"Incompatible {label} command mailbox ABI")
    return library


class CommandMailbox:
    """One attachment lease; a closed or poisoned lease is never reopened."""

    #: Game name used in local diagnostics.
    label = ""
    #: Prefix of the private directory that holds the slot file until install.
    temporary_prefix = "mgt-mailbox-"
    #: Largest request and reply, in bytes; both fit in the native slot.
    source_limit = 0
    result_limit = 0

    def __init__(self, library_path, target_pid, *, alive, clock=time.monotonic, wait=time.sleep):
        self.library_path = Path(library_path)
        self.library = _bind_library(self.library_path, self.label)
        self.target_pid = target_pid
        self._alive, self._clock, self._wait = alive, clock, wait
        self._sequence = 0
        self._pending_sequence = None
        self._closed = False
        self.tainted = False
        self.installed = False
        self.last_profile = {}
        self._mapping = None
        self._buffer = None
        self._wake_socket = None
        self._temporary = tempfile.TemporaryDirectory(prefix=self.temporary_prefix)
        self.path = Path(self._temporary.name) / "commands"
        self.generation_hi, self.generation_lo = secrets.randbits(64), secrets.randbits(64)
        if not (self.generation_hi or self.generation_lo):
            self.generation_lo = 1
        try:
            length = self.library.MGTMailboxSize()
            if not self.source_limit + self.result_limit <= length < 2_000_000:
                raise ValueError(f"Invalid {self.label} command mailbox mapping size")
            descriptor = os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            try:
                os.ftruncate(descriptor, length)
                self._mapping = mmap.mmap(
                    descriptor, length, flags=mmap.MAP_SHARED, prot=mmap.PROT_READ | mmap.PROT_WRITE
                )
            finally:
                os.close(descriptor)
            self._buffer = ctypes.c_char.from_buffer(self._mapping)
            self.address = ctypes.c_void_p(ctypes.addressof(self._buffer))
            result = self.library.MGTMailboxInit(
                self.address,
                length,
                self.generation_hi,
                self.generation_lo,
                os.getpid(),
                target_pid,
            )
            if result != OK:
                raise ValueError(f"Cannot initialize {self.label} command mailbox: " + str(result))
        except BaseException:
            self._release()
            raise

    # Module hooks. Each error hook returns the AdapterError to raise.

    def _outcome_unknown_error(self, detail):
        raise NotImplementedError

    def _restart_required_error(self):
        raise NotImplementedError

    def _not_connected_error(self):
        raise NotImplementedError

    def _unaccepted_reply_error(self):
        """A request while the previous reply is still unacknowledged."""
        raise NotImplementedError

    def _check_payload(self, payload):
        """Raise when the encoded request is empty or larger than source_limit."""
        raise NotImplementedError

    def _publication_rejected_error(self, result):
        raise NotImplementedError

    def _not_started_error(self, target_lost):
        """The request was cancelled before the game began it."""
        raise NotImplementedError

    def _cancelled_error(self):
        """The game completed the request as CANCELLED: it never ran."""
        raise NotImplementedError

    def _close_failed_error(self, status):
        raise NotImplementedError

    def _classify_error(self, receipt, text, **options):
        """Return Refusal(error) or UnknownOutcome(detail) for an ERROR receipt.

        Never acknowledge or poison here; Core does both from the verdict.
        """
        raise NotImplementedError

    # Lease.

    def installed_in_target(self):
        # Both processes now own independent mappings. No named stale mailbox
        # survives a crash, and no frame callback performs filesystem I/O.
        self.path.unlink()
        self.installed = True

    def attach_wake_socket(self, wake_socket):
        """Attach the producer end of an event wakeup socketpair for sub-ms completion waits."""
        self._close_wake_socket()
        if wake_socket is not None:
            wake_socket.setblocking(False)
            self._wake_socket = wake_socket

    def _close_wake_socket(self):
        wake = self._wake_socket
        if wake is not None:
            self._wake_socket = None
            try:
                wake.close()
            except OSError:
                pass

    def _drain_wake_socket(self):
        wake = self._wake_socket
        if wake is None:
            return
        while True:
            try:
                chunk = wake.recv(256)
            except BlockingIOError:
                return
            except OSError:
                self._close_wake_socket()
                return
            if not chunk:
                self._close_wake_socket()
                return

    def _call(self, name, *arguments):
        return getattr(self.library, name)(
            self.address,
            self.generation_hi,
            self.generation_lo,
            *arguments,
        )

    def poison(self):
        self.tainted = True
        if self._mapping is not None:
            self._call("MGTMailboxPoison")

    def diagnostics(self):
        """A bounded atomic snapshot; it neither runs a request nor drives a frame."""
        if self._mapping is None:
            return {}
        values = (ctypes.c_uint64 * 6)()
        result = self._call("MGTMailboxDiagnostics", values, len(values))
        if result != OK:
            raise ValueError(f"Cannot inspect {self.label} command mailbox: " + str(result))
        return dict(
            zip(("state", "flags", "heartbeatCount", "heartbeatNanoseconds", "claimedCount", "completedCount"), values)
        )

    def _unknown(self, detail):
        self.poison()
        return self._outcome_unknown_error(detail)

    def _read(self, sequence, output):
        receipt = _Receipt()
        result = self._call("MGTMailboxRead", sequence, ctypes.byref(receipt), output, len(output))
        if result in (EMPTY, BUSY):
            return None
        if result != OK:
            raise self._unknown("Mailbox receipt could not be read: " + str(result))
        if (receipt.generation_hi, receipt.generation_lo, receipt.sequence) != (
            self.generation_hi,
            self.generation_lo,
            sequence,
        ) or receipt.length > self.result_limit:
            raise self._unknown("Mailbox receipt identity or size is invalid")
        if receipt.outcome not in (SUCCESS, ERROR, CANCELLED, UNKNOWN):
            raise self._unknown("Mailbox receipt outcome is invalid")
        if (
            (receipt.outcome == SUCCESS and receipt.status != 0)
            or (receipt.outcome == ERROR and receipt.status == 0)
            or (
                receipt.outcome == CANCELLED
                and (receipt.status != 0 or receipt.length != 0 or receipt.execution_ns != 0 or receipt.queue_ns != 0)
            )
        ):
            raise self._unknown("Mailbox receipt contains contradictory completion evidence")
        try:
            text = output.raw[: receipt.length].decode("utf-8", errors="strict")
        except UnicodeDecodeError as error:
            raise self._unknown("Mailbox returned invalid UTF-8") from error
        if receipt.outcome == UNKNOWN:
            raise self._unknown(text or "Native command completion is unknown")
        return receipt, text

    def acknowledge(self):
        """Called only after the caller has accepted the decoded reply.

        A worker dying while its reply is in flight leaves an unacknowledged
        terminal slot in the game. Reconnecting cannot erase that uncertainty.
        """
        if self._pending_sequence is None:
            return
        if self._call("MGTMailboxAck", self._pending_sequence) != OK:
            raise self._unknown("Mailbox could not acknowledge the complete receipt")
        self._pending_sequence = None

    def _finish(self, sequence, read, started, payload_size, **options):
        receipt, text = read
        duration = self._clock() - started
        execution = receipt.execution_ns / 1_000_000_000
        queue = receipt.queue_ns / 1_000_000_000
        self.last_profile = {
            "sequence": sequence,
            "roundTripSeconds": duration,
            "queueSeconds": queue,
            "executionSeconds": execution,
            "overheadSeconds": max(0.0, duration - queue - execution),
        }
        record("mailbox.round_trip", duration, request_bytes=payload_size, reply_bytes=receipt.length)
        record("mailbox.queue", queue)
        record("mailbox.execution", execution)
        logging.info(
            "MailboxBoundary request=%d duration=%.3fms queue=%.3fms execution=%.3fms outcome=%d status=%d",
            sequence,
            duration * 1000,
            queue * 1000,
            execution * 1000,
            receipt.outcome,
            receipt.status,
        )
        self._pending_sequence = sequence
        if receipt.outcome == SUCCESS:
            return text
        if receipt.outcome == CANCELLED:
            self.acknowledge()
            raise self._cancelled_error()
        verdict = self._classify_error(receipt, text, **options)
        if isinstance(verdict, Refusal):
            self.acknowledge()
            raise verdict.error
        if isinstance(verdict, UnknownOutcome):
            raise self._unknown(verdict.detail)
        raise self._unknown(f"{self.label} returned no verdict for an error receipt: {text}")

    def _execute(self, source, timeout_seconds, **options):
        if self.tainted:
            raise self._restart_required_error()
        if self._closed or not self.installed:
            raise self._not_connected_error()
        if self._pending_sequence is not None:
            raise self._unaccepted_reply_error()
        if not isinstance(source, str):
            raise ValueError("Mailbox source must be text")
        payload = source.encode("utf-8")
        self._check_payload(payload)
        if (
            type(timeout_seconds) not in (int, float)
            or not math.isfinite(timeout_seconds)
            or not 0 < timeout_seconds <= 30
        ):
            raise ValueError("Mailbox timeout must be within (0, 30].")
        if not self._alive():
            raise self._not_connected_error()
        self._sequence += 1
        if self._sequence >= 2**64:
            raise self._restart_required_error()
        sequence = self._sequence
        output = ctypes.create_string_buffer(self.result_limit)
        started = self._clock()
        published = False
        finished = False
        self.last_profile = {}
        try:
            use_wake = self._wake_socket is not None and self._wait is time.sleep
            if use_wake:
                self._drain_wake_socket()
            result = self._call("MGTMailboxSubmit", sequence, ctypes.c_char_p(payload), len(payload))
            if result != OK:
                if result == POISONED:
                    raise self._unknown("Native mailbox lease is poisoned")
                raise self._publication_rejected_error(result)
            published = True
            deadline = started + timeout_seconds
            next_liveness_check = started + 0.05 if use_wake else started
            while True:
                read = self._read(sequence, output)
                if read is not None:
                    finished = True
                    return self._finish(sequence, read, started, len(payload), **options)
                now = self._clock()
                target_lost = False
                if now >= next_liveness_check:
                    target_lost = not self._alive()
                    next_liveness_check = now + 0.05
                if target_lost or now >= deadline:
                    if self._call("MGTMailboxCancel", sequence) == OK:
                        # The CAS beat the consumer's claim: execution is known
                        # not to have begun. Read and ack that cancellation.
                        cancelled = self._read(sequence, output)
                        if cancelled is None or cancelled[0].outcome != CANCELLED:
                            raise self._unknown("Mailbox cancellation has no matching receipt")
                        finished = True
                        self._pending_sequence = sequence
                        self.acknowledge()
                        raise self._not_started_error(target_lost)
                    # A completion may have raced the deadline. A complete,
                    # validated receipt still resolves it without a retry.
                    read = self._read(sequence, output)
                    if read is not None:
                        finished = True
                        return self._finish(sequence, read, started, len(payload), **options)
                    raise self._unknown(
                        "Game exited during the command"
                        if target_lost
                        else "Mailbox execution exceeded its completion deadline"
                    )
                if use_wake and self._wake_socket is not None:
                    wait_budget = min(next_liveness_check, deadline) - now
                    try:
                        readable, _, _ = select.select([self._wake_socket], [], [], wait_budget)
                    except (OSError, ValueError):
                        self._close_wake_socket()
                    else:
                        if readable:
                            self._drain_wake_socket()
                else:
                    self._wait(min(0.001, deadline - now))
        except BaseException:
            if published and not finished and not self.tainted:
                try:
                    if self._call("MGTMailboxCancel", sequence) == OK:
                        cancelled = self._read(sequence, output)
                        if cancelled is None or cancelled[0].outcome != CANCELLED:
                            self.poison()
                        else:
                            self._pending_sequence = sequence
                            self.acknowledge()
                    else:
                        self.poison()
                except BaseException:
                    # Preserve the caller's interruption, while preventing an
                    # incomplete cleanup from making the lease reusable.
                    self.poison()
            raise

    def _release(self):
        self._close_wake_socket()
        self._buffer = None
        if self._mapping is not None:
            self._mapping.close()
            self._mapping = None
        self._temporary.cleanup()

    def close(self):
        if self._closed:
            return
        if self._mapping is not None:
            status = self._call("MGTMailboxClose")
            if status != OK:
                # Native close returns status codes; a non-OK result leaves the
                # lease unverified and its mapping needed for a safe retry.
                raise self._close_failed_error(status)
        self._release()
        self.installed = False
        self._closed = True
