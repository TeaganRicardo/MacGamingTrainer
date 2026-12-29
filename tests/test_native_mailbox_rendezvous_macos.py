# mgt-test: macos
"""Real macOS arm64 & Rosetta x86_64 AF_UNIX rendezvous, SCM_RIGHTS, wakeup, taint & late-receipt tests.

The owned native consumer is built from Native/CommandMailbox. The shipped Swift
producer (Sources/Backend/Mailbox through tests/fixtures/swift/MailboxClient.swift)
drives slot installation, SCM_RIGHTS transfer, commands, controls and recovery.
A local byte encoder checks the fixed rendezvous wire records directly.
"""

from __future__ import annotations

from array import array
from contextlib import contextmanager
import json
import os
import re
import socket
import struct
import uuid
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

from reference_module_project import MODULE_ID, create_swift_project  # noqa: E402
from macho_uuid import CPU_TYPE_ARM64, CPU_TYPE_X86_64, MH_DYLIB, macho_slice_uuid  # noqa: E402
from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402

GAME_UUID_BYTES = "0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x01"
GAME_UUID_RAW = bytes.fromhex("112233445566778899aabbccddeeff01")
SPEED_HELPER_UUID = uuid.UUID("4c039418-5303-44dc-a05e-7c47d9013ba2")

# The wire record is a Core contract, read from its native owner.
_PROTOCOL = "\n".join(
    (ROOT / "Native/CommandMailbox" / name).read_text(encoding="utf-8")
    for name in ("MailboxProtocol.h", "MailboxRendezvousProtocol.h")
)


def _native_int(name: str) -> int:
    match = re.search(rf"\b{name}\s*(?:=\s*(-?\d+)|UINT32_C\((0x[0-9a-fA-F]+|\d+)\)|\s+(\d+)u\b)", _PROTOCOL)
    assert match, f"{name} is not declared in Native/CommandMailbox"
    return int(next(group for group in match.groups() if group is not None), 0)


def _native_flag(name: str) -> int:
    match = re.search(rf"\b{name}\s*=\s*1u\s*<<\s*(\d+)", _PROTOCOL)
    assert match, f"{name} is not declared in Native/CommandMailbox"
    return 1 << int(match.group(1))


RDV_MAGIC = _native_int("MGT_RDV_MAGIC")
RDV_VERSION = _native_int("MGT_RDV_VERSION")
RDV_MAX_DIAG = _native_int("MGT_RDV_MAX_DIAG")
RDV_PING = _native_int("MGT_RDV_PING")
RDV_OK = _native_int("MGT_RDV_OK")
RDV_FAILURE = _native_int("MGT_MAILBOX_INSTALL_FAILURE")
RDV_MISMATCH = _native_int("MGT_RDV_MISMATCH")
RDV_UNSUPPORTED = _native_int("MGT_RDV_UNSUPPORTED")
RDV_UNAUTHORIZED = _native_int("MGT_RDV_UNAUTHORIZED")
RDV_RETAINED = _native_int("MGT_RDV_RETAINED_RECEIPT")
RDV_RETAINED_READ = _native_int("MGT_RDV_RETAINED_READ")
RDV_RETAINED_MAGIC = _native_int("MGT_RDV_RETAINED_MAGIC")
RDV_RETAINED_VERSION = _native_int("MGT_RDV_RETAINED_VERSION")
RDV_RETAINED_ACCEPT = _native_int("MGT_RDV_RETAINED_ACCEPT")
RDV_READY = _native_flag("MGT_RDV_RESP_READY")
RDV_TAINTED = _native_flag("MGT_RDV_RESP_TAINTED")
RDV_PENDING = _native_flag("MGT_RDV_RESP_RECEIPT_PENDING")
# MGTMailboxRdvRequest / MGTMailboxRdvResponse, little-endian with no padding.
RDV_REQUEST = struct.Struct("<6I2Q16s16s")
RDV_RESPONSE = struct.Struct("<2Ii3Id16s16s")
RDV_RETAINED_KEY = struct.Struct("<3Q")
RDV_RETAINED_HEADER = struct.Struct("<2I3QIi2I")
assert (RDV_MAGIC, RDV_VERSION, RDV_PING, RDV_FAILURE) == (0x4D475452, 1, 1, -1)
assert (RDV_REQUEST.size, RDV_RESPONSE.size) == (72, 64)
assert (RDV_RETAINED_KEY.size, RDV_RETAINED_HEADER.size) == (24, 48)
assert re.search(r"sizeof\(MGTMailboxRdvRequest\) == 72", _PROTOCOL)
assert re.search(r"sizeof\(MGTMailboxRdvResponse\) == 64", _PROTOCOL)


_LIB_SOURCE = f"""
#include "MailboxExports.h"
#include <string.h>

#define MGT_MAILBOX_IMAGE_NAME "RdvStandIn"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_SUPPORTED_GAME_UUID_BYTES {GAME_UUID_BYTES}
#define MGT_MAILBOX_RETAINS_RECEIPT 1

typedef struct {{
    MGTMailboxSlot *slot;
    void *state;
    uint64_t hi, lo;
}} MailboxLease;

#include "MailboxConsumer.h"

static int mgtMailboxIsReady(void) {{
    return 1;
}}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {{
    (void)lease;
    char source[4097];
    size_t len = request->length < 4096 ? request->length : 4096;
    memcpy(source, request->source, len);
    source[len] = 0;
    if (strncmp(source, "slow:", 5) == 0) {{
        /* Run past the client's claim deadline, then finish as the rest says. */
        usleep(800000);
        memmove(source, source + 5, len - 4);
    }}
    static int mutations;
    if (strcmp(source, "terminal-effect") == 0) {{
        ++mutations;
        const char *msg = "TERMINAL: effect not confirmed";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, 42, msg, strlen(msg), started);
        return;
    }}
    if (strcmp(source, "mutation") == 0 || strcmp(source, "count") == 0) {{
        if (strcmp(source, "mutation") == 0) mutations++;
        char count[16];
        int length = snprintf(count, sizeof(count), "%d", mutations);
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, count, (size_t)length, started);
        return;
    }}
    if (strcmp(source, "exit") == 0) _exit(0);
    if (strcmp(source, "late") == 0) {{
        /* A completion after the client has definitely abandoned its claim. */
        for (int i = 0; i < 2500 && !mgt_mailbox_flags(lease->slot); ++i) usleep(1000);
    }}
    if (strcmp(source, "refuse") == 0) {{
        finishRequest(lease, request, MGT_MAILBOX_ERROR, -1000, "stale", 5, started);
        return;
    }}
    if (strcmp(source, "malformed") == 0) {{
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 1, "bad", 3, started);
        return;
    }}
    if (strcmp(source, "invalid_utf8") == 0) {{
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, "\\xff", 1, started);
        return;
    }}
    if (strcmp(source, "unknown") == 0) {{
        finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, 0, "x", 1, started);
        return;
    }}
    if (strcmp(source, "marker") == 0) {{
        /* A Lua error keeps its chunk prefix. Only the module's classifier reads it. */
        const char *msg = "[string \\"MacGamingTrainer\\"]:1: MGT_OUTCOME_UNKNOWN: x";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, 1, msg, strlen(msg), started);
        return;
    }}
    if (strcmp(source, "trigger_unknown") == 0) {{
        const char *msg = "UNKNOWN:simulated";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, 1, msg, strlen(msg), started);
        return;
    }}
    char reply[4096];
    int n = snprintf(reply, sizeof(reply), "echo:%s", source);
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, (size_t)n, started);
    if (strcmp(source, "pause") == 0) {{
        /* Let the producer cancel the next request before another pump. */
        for (int i = 0; i < 2500 && atomic_load(&lease->slot->completed_count) == request->sequence
             && !mgt_mailbox_flags(lease->slot); ++i) usleep(1000);
    }}
}}

/* Model a deferred-ack control and a verified immediate control on the same
 * owned fixture. The client supplies the wire encoding, not Core. */
static int mgtMailboxRendezvousControl(uint32_t op, uint32_t flags, const uint8_t *payload,
                                       uint32_t length, uint32_t *value, double *number,
                                       char *diag, size_t capacity) {{
    (void)flags;
    static double speed = 1;
    if (op == 5) _exit(0);
#if defined(__x86_64__)
    static uint32_t receipt;
    if (op == 4) {{
        uint32_t accepted;
        if (length != sizeof(accepted)) return -1;
        memcpy(&accepted, payload, sizeof(accepted));
        if (!receipt || accepted != receipt) return -1;
        receipt = 0;
    }} else if (receipt) return -1;
    else if (op == 2 && length == sizeof(float)) {{
        float next;
        memcpy(&next, payload, sizeof(next));
        speed = next;
        if (speed == 3) {{
            process_tainted = 1;
            *value = 4;
            return failure(diag, capacity, INSTALL_RESTART_REQUIRED, "clock readback failed");
        }}
        *value = receipt = 42;
    }} else if (op == 3 && !length) speed = 1;
    else if (op != 1) return -1;
#else
    static const uint8_t helper[16] = {{ {", ".join(map(str, SPEED_HELPER_UUID.bytes))} }};
    (void)value;
    if (length != sizeof(double) + sizeof(helper) || memcmp(payload + sizeof(double), helper, sizeof(helper)))
        return failure(diag, capacity, INSTALL_FAILURE, "invalid clock payload");
    double requested;
    memcpy(&requested, payload, sizeof(requested));
    if (op == 2) speed = requested;
    else if (op == 3 && requested == 1) speed = 1;
    else if (op != 1) return -1;
#endif
    *number = speed;
    return 0;
}}

static int mgtMailboxStatusProvesUnevaluated(int32_t status) {{
    return status == -1000;
}}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {{
    int rc = mgtMailboxBeginInstall(output, capacity);
    if (rc != 0) {{
        close(slot_fd);
        if (wake_fd >= 0) close(wake_fd);
        return rc;
    }}
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    if (rc != 0) {{
        if (wake_fd >= 0) close(wake_fd);
        return rc;
    }}
    MailboxLease candidate = {{ slot, (void *)0x1, hi, lo }};
    installing = 1;
    return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, 0, producer_pid);
}}

#include "MailboxRendezvous.h"

EXPORT int MGTTestRdvStart(const char *socket_path, char *output, size_t capacity) {{
    return mgtRdvStart(socket_path, output, capacity);
}}

EXPORT void MGTTestRdvPump(void) {{
    mgtCommandMailboxPump();
}}
"""

_HOST_SOURCE = """
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    void *h = dlopen(argv[1], RTLD_NOW);
    if (!h) return 3;
    int (*start_fn)(const char *, char *, size_t) = dlsym(h, "MGTTestRdvStart");
    void (*pump_fn)(void) = dlsym(h, "MGTTestRdvPump");
    if (!start_fn || !pump_fn) return 4;
    char diag[512] = {0};
    if (start_fn(argv[2], diag, sizeof(diag)) != 0) {
        fprintf(stderr, "start failed: %s\\n", diag);
        return 5;
    }
    fprintf(stdout, "READY\\n");
    fflush(stdout);
    for (;;) {
        pump_fn();
        usleep(500);
    }
    return 0;
}
"""


def wait_for_socket(sock_path: Path, proc: subprocess.Popen, timeout: float = 5.0):
    deadline = time.monotonic() + timeout
    line = read_fixture_line(proc.stdout, deadline=deadline, description="rendezvous host readiness")
    assert line == "READY", line
    assert sock_path.is_socket(), f"missing socket at {sock_path}"


def helper_uuid(dylib: Path, arch: str) -> bytes:
    cputype = CPU_TYPE_ARM64 if arch == "arm64" else CPU_TYPE_X86_64
    return bytes.fromhex(macho_slice_uuid(dylib, target_cputype=cputype, require_filetype=MH_DYLIB, dashed=False))


def _recv_exact(sock: socket.socket, count: int) -> bytes:
    data = b""
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        assert chunk, "rendezvous reply ended early"
        data += chunk
    return data


def rendezvous(path: Path, helper: bytes, game: bytes, *, opcode: int = RDV_PING, subop: int = 0,
               magic: int = RDV_MAGIC, request_version: int = RDV_VERSION,
               payload: bytes = b"", generation: tuple = (0, 0)) -> dict:
    """Send one fixed 72-byte request and decode the fixed 64-byte reply."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(2.5)
        sock.connect(os.fsencode(path))
        sock.sendall(RDV_REQUEST.pack(magic, request_version, opcode, subop, len(payload), 0, *generation,
                                      helper, game) + payload)
        fields = RDV_RESPONSE.unpack(_recv_exact(sock, RDV_RESPONSE.size))
        magic_out, version, status, flags, value, length, number, dylib_out, game_out = fields
        assert (magic_out, version) == (RDV_MAGIC, RDV_VERSION), fields
        assert length < RDV_MAX_DIAG, fields
        diagnostic = _recv_exact(sock, length).decode("utf-8") if length else ""
    return dict(status=status, ready=bool(flags & RDV_READY), tainted=bool(flags & RDV_TAINTED),
                pending=bool(flags & RDV_PENDING),
                unknown_flags=flags & ~(RDV_READY | RDV_TAINTED | RDV_PENDING), value=value, number=number,
                helper=dylib_out, game=game_out, diagnostic=diagnostic)


def check_wire(dylib: Path, host: Path, arch: str):
    """The native listener's byte-level answers to the Swift producer's records."""
    helper = helper_uuid(dylib, arch)
    with tempfile.TemporaryDirectory(dir="/tmp", prefix=f"mgt-rdv-{arch}-") as tmp_dir:
        directory = Path(tmp_dir)
        with owned_host(dylib, host, arch, directory, "wire") as target:
            path = directory / "wire.sock"
            identity = dict(helper=helper, game=GAME_UUID_RAW)
            ping = rendezvous(path, helper, GAME_UUID_RAW)
            assert ping == dict(status=RDV_OK, ready=True, tainted=False, pending=False, unknown_flags=0,
                                value=target.pid, number=0.0, diagnostic="", **identity), ping
            # Either identity mismatch is refused; the reply names the loaded target.
            for wrong_helper, wrong_game in ((bytes(16), GAME_UUID_RAW), (helper, bytes(16))):
                refused = rendezvous(path, wrong_helper, wrong_game)
                assert refused["status"] == RDV_MISMATCH and refused["diagnostic"], refused
                assert (refused["helper"], refused["game"], refused["tainted"]) == (helper, GAME_UUID_RAW, False)
            for request in (dict(magic=RDV_MAGIC ^ 1), dict(subop=1),
                            dict(request_version=RDV_VERSION - 1), dict(request_version=RDV_VERSION + 1)):
                malformed = rendezvous(path, helper, GAME_UUID_RAW, **request)
                assert malformed["status"] == RDV_FAILURE and malformed["diagnostic"], (request, malformed)
                assert not malformed["tainted"] and not malformed["pending"], malformed
            unsupported = rendezvous(path, helper, GAME_UUID_RAW, opcode=9)
            assert unsupported["status"] == RDV_UNSUPPORTED, unsupported
            # A retained receipt request needs its 24-byte key, and only the lease's producer may send it.
            for subop in (0, RDV_RETAINED_ACCEPT, 4):
                malformed = rendezvous(path, helper, GAME_UUID_RAW, opcode=RDV_RETAINED, subop=subop)
                assert malformed["status"] == RDV_FAILURE and malformed["diagnostic"], malformed
            stranger = rendezvous(path, helper, GAME_UUID_RAW, opcode=RDV_RETAINED, subop=RDV_RETAINED_ACCEPT,
                                  payload=struct.pack("<3Q", 1, 2, 3))
            assert stranger["status"] == RDV_UNAUTHORIZED and not stranger["pending"], stranger
            assert rendezvous(path, helper, GAME_UUID_RAW) == ping


def wait_for_taint(path: Path, helper: bytes, timeout: float = 2.0) -> dict:
    deadline = time.monotonic() + timeout
    while True:
        reply = rendezvous(path, helper, GAME_UUID_RAW)
        if reply["tainted"] or time.monotonic() >= deadline:
            return reply
        time.sleep(0.005)


@contextmanager
def owned_host(dylib, host, arch, directory, name):
    path = directory / f"{name}.sock"
    command = [str(host), str(dylib), str(path)]
    if arch == "x86_64":
        command = ["arch", "-x86_64", *command]
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
        try:
            wait_for_socket(path, proc)
            (directory / f"mgt-r-test-{proc.pid}.sock").symlink_to(path.name)
            yield proc
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=3)


@contextmanager
def receive_version_request(connection, size: int):
    """Receive exactly the owned request and close any transferred descriptors."""
    packet = bytearray()
    descriptors = []
    try:
        while len(packet) < size:
            chunk, ancillary, flags, _ = connection.recvmsg(
                size - len(packet), socket.CMSG_SPACE(2 * array("i").itemsize))
            # Collect rights before validating flags so all received FDs are
            # closed even if an unexpected extra descriptor was truncated.
            for level, kind, data in ancillary:
                assert level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS, (level, kind)
                rights = array("i")
                rights.frombytes(data[:len(data) - (len(data) % rights.itemsize)])
                descriptors.extend(rights)
                assert len(data) % rights.itemsize == 0, data
            assert chunk and not flags & socket.MSG_CTRUNC, (chunk, flags)
            packet.extend(chunk)
        yield bytes(packet), descriptors
    finally:
        for descriptor in descriptors:
            os.close(descriptor)


def check_swift_peer_versions(worker, dylib, arch):
    """The real Swift endpoint sees this process as its authenticated peer.

    Replies differ only in their outer or retained-file version; valid
    positive twins prove identity, request framing and descriptor transfer.
    The peer is a fixture-owned private socket, never an installed game.
    """
    helper = helper_uuid(dylib, arch)
    key = (7, 9, 3)
    generation = (11, 12)
    receipt_bytes = b"version proof"
    pid = os.getpid()
    for mode, current in (("peer_ping_version", RDV_VERSION),
                          ("peer_retained_version", RDV_RETAINED_VERSION)):
        retained = mode == "peer_retained_version"
        for version in (current - 1, current, current + 1):
            with tempfile.TemporaryDirectory(dir="/tmp", prefix="mgt-wire-version-") as temp:
                directory = Path(temp)
                session = directory / "session"
                session.mkdir(mode=0o700)
                (session / "session.json").write_text(json.dumps(
                    dict(version=1, inlineBytes=1048576, hostPID=pid)))
                home = directory / "home"
                home.mkdir(mode=0o700)
                env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(directory),
                           MGT_MAILBOX_RENDEZVOUS_DIR=str(directory), MGT_JSONL_SESSION_V1=str(session))
                path = directory / f"mgt-r-test-{pid}.sock"
                request = dict(id=mode, command=mode, params=dict(
                    pid=pid, helper=str(dylib), uuid=str(uuid.UUID(bytes=GAME_UUID_RAW)), arch=arch,
                    compatible=(version == current)))
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
                    listener.bind(os.fsencode(path))
                    listener.listen(2)
                    listener.settimeout(4.0)
                    process = subprocess.Popen(worker, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                               stderr=subprocess.PIPE, env=env, text=True)
                    try:
                        process.stdin.write(json.dumps(request) + "\n")
                        process.stdin.close()
                        process.stdin = None
                        connection, _ = listener.accept()
                        with connection:
                            connection.settimeout(3.0)
                            payload_size = RDV_RETAINED_KEY.size if retained else 0
                            with receive_version_request(connection, RDV_REQUEST.size + payload_size) as (packet, fds):
                                fields = RDV_REQUEST.unpack_from(packet)
                                expected = (RDV_MAGIC, RDV_VERSION, RDV_RETAINED if retained else RDV_PING,
                                            RDV_RETAINED_READ if retained else 0, payload_size, 0,
                                            *(generation if retained else (0, 0)), helper, GAME_UUID_RAW)
                                assert fields == expected, fields
                                if retained:
                                    assert RDV_RETAINED_KEY.unpack_from(packet, RDV_REQUEST.size) == key
                                    assert len(fds) == 1, fds
                                    record = RDV_RETAINED_HEADER.pack(
                                        RDV_RETAINED_MAGIC, version, *key, 0, 0, len(receipt_bytes), 0) + receipt_bytes
                                    assert os.pwrite(fds[0], record, 0) == len(record)
                                else:
                                    assert not fds
                            response = RDV_RESPONSE.pack(
                                RDV_MAGIC, RDV_VERSION if retained else version, RDV_OK, RDV_READY,
                                len(receipt_bytes) if retained else pid, 0, 0, helper, GAME_UUID_RAW)
                            connection.sendall(response)
                            output, errors = process.communicate(timeout=8)
                            assert process.returncode == 0, (mode, version, output, errors)
                            replies = [json.loads(line) for line in output.splitlines()]
                            assert len(replies) == 1 and replies[0]["ok"], (mode, version, replies, errors)
                            assert connection.recv(1) == b"", "unexpected additional request on this socket"
                        # Accepting/rejecting a retained receipt, retrying Ping,
                        # or installing a slot would be a separate exchange.
                        listener.setblocking(False)
                        try:
                            extra, _ = listener.accept()
                        except BlockingIOError:
                            pass
                        else:
                            extra.close()
                            raise AssertionError(f"{mode} {version} issued an unexpected follow-up request")
                    finally:
                        if process.poll() is None:
                            process.kill()
                            process.communicate(timeout=3)
    print(f"mailbox_peer_versions_ok arch={arch}", flush=True)


def report_samples(arch, language, data):
    print(f"mailbox_client arch={arch} language={language} idle_cpu_us/100ms={data.pop('idle_us')[0]}", flush=True)
    for label, samples in sorted(data.items()):
        p95 = sorted(samples)[int(len(samples) * .95) - 1]
        print(f"  {label} n={len(samples)} p50_ms={statistics.median(samples) / 1e6:.4f} "
              f"p95_ms={p95 / 1e6:.4f}", flush=True)


def exercise_worker(worker, directory, mode, target, dylib, arch, other=None):
    session = directory / f"session-{mode}"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=1048576, hostPID=os.getpid())))
    env = dict(os.environ, MGT_MAILBOX_RENDEZVOUS_DIR=str(directory), MGT_JSONL_SESSION_V1=str(session))
    params = dict(pid=target.pid, helper=str(dylib), uuid=str(uuid.UUID(bytes=GAME_UUID_RAW)), arch=arch)
    if arch == "arm64":
        params["speedHelper"] = str(SPEED_HELPER_UUID)
    if other:
        params["other"] = other.pid
    commands = [mode, "mutation", "mutation", "count"] if other else [mode]
    lines = [json.dumps(dict(id=name, command=name, params=params)) for name in commands]
    output = subprocess.check_output(worker, input="\n".join(lines) + "\n", env=env, text=True)
    if mode in ("worker_loss", "bind_retire_eof"):
        assert not output, (mode, output)
        return
    replies = [json.loads(row) for row in output.splitlines()]
    assert len(replies) == len(commands) and all(reply["ok"] for reply in replies), replies
    if other:
        assert replies[1] == replies[2]
        assert [reply["result"]["count"] for reply in replies[1:]] == ["1", "1", "1"]
        report_samples(arch, "swift", replies[0]["result"])


def retained_worker(worker, directory, mode, target, dylib, arch, journal):
    session = directory / f"session-{mode}"
    session.mkdir(mode=0o700)
    (session / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=1048576, hostPID=os.getpid())))
    env = dict(os.environ, MGT_MAILBOX_RENDEZVOUS_DIR=str(directory), MGT_JSONL_SESSION_V1=str(session))
    params = dict(pid=target.pid, helper=str(dylib), uuid=str(uuid.UUID(bytes=GAME_UUID_RAW)), arch=arch,
                  journal=str(journal))
    output = subprocess.check_output(worker, input=json.dumps(dict(id=mode, command=mode, params=params)) + "\n",
                                     env=env, text=True)
    if mode.endswith("_loss"):
        assert not output
        return
    replies = [json.loads(row) for row in output.splitlines()]
    assert len(replies) == 1 and replies[0]["ok"], replies


def check_retained_receipt(dylib, host, worker, arch):
    """A lost worker's definite receipt: proven and accepted, or rejected, by a later lease."""
    helper = helper_uuid(dylib, arch)
    for resolution in ("retained_accept", "retained_reject"):
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="mgt-retain-") as tmp_dir:
            directory = Path(tmp_dir)
            journal = directory / "journal"
            with owned_host(dylib, host, arch, directory, "retain") as target:
                path = directory / "retain.sock"
                retained_worker(worker, directory, "retained_loss", target, dylib, arch, journal)
                if resolution == "retained_accept":
                    # The record outlives a lease that leaves it unresolved.
                    retained_worker(worker, directory, "retained_hold", target, dylib, arch, journal)
                    key = [int(value) for value in Path(f"{journal}.key").read_text().split()]
                    lease = [int(value) for value in Path(f"{journal}.lease").read_text().split()]
                    stranger = rendezvous(path, helper, GAME_UUID_RAW, opcode=RDV_RETAINED, subop=RDV_RETAINED_ACCEPT,
                                          payload=struct.pack("<3Q", *key), generation=tuple(lease))
                    assert stranger["status"] == RDV_UNAUTHORIZED, stranger
                    held = rendezvous(path, helper, GAME_UUID_RAW)
                    assert held["pending"] and not held["tainted"], held
                retained_worker(worker, directory, resolution, target, dylib, arch, journal)
                after = wait_for_taint(path, helper) if resolution == "retained_reject" else \
                    rendezvous(path, helper, GAME_UUID_RAW)
                assert not after["pending"] and after["tainted"] == (resolution == "retained_reject"), after


def check_recovered_outcome(dylib, host, worker, arch):
    """The shared recovery over the same real consumer, then its rules over a scripted lease."""
    for modes in (
        ("recover_loss", "recover_settle"),
        ("recover_loss", "recover_unproven"),
        ("recover_wrong_id_loss", "recover_wrong_id"),
        ("recover_terminal_loss", "recover_terminal_release"),
        ("recover_terminal_marked_loss", "recover_terminal_release"),
        ("recover_terminal_acked_loss", "recover_terminal_release"),
        ("recover_acknowledged_before_retire_loss", "recover_acknowledged_before_retire_settle"),
        ("recover_acknowledged_loss", "recover_acknowledged_settle"),
        ("recover_acknowledged_refused_loss", "recover_acknowledged_refused_settle"),
        ("recovery_rules",),
    ):
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="mgt-recover-") as tmp_dir:
            directory = Path(tmp_dir)
            with owned_host(dylib, host, arch, directory, "recover") as target:
                for mode in modes:
                    retained_worker(worker, directory, mode, target, dylib, arch, directory / "journal.json")


def check_swift_client(dylib, host, worker, arch):
    # Each mode receives its own disposable consumer. Exercise deferred
    # acknowledgements on Intel and immediate readback on arm64.
    deferred = arch == "x86_64"
    helper = helper_uuid(dylib, arch)
    modes = ["normal", "late", "malformed", "invalid_utf8", "trigger_unknown", "exit", "worker_loss", "bind_retire_eof", "lost_control"]
    if deferred:
        modes.append("tainted_control")
    # A claimed command outlives the claim deadline, inside or past its claimed budget.
    settled = ("slow_success", "slow_refuse")
    unsettled = ("slow_unknown", "slow_marker", "slow_overrun")
    modes += [*settled, *unsettled]
    for mode in modes:
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="mgt-diff-") as tmp_dir:
            directory = Path(tmp_dir)
            with owned_host(dylib, host, arch, directory, "swift") as target:
                path = directory / "swift.sock"
                if mode == "normal":
                    (directory / f"mgt-r-test-{os.getpid()}.sock").symlink_to("swift.sock")
                    with owned_host(dylib, host, arch, directory, "other") as other:
                        exercise_worker(worker, directory, mode, target, dylib, arch, other)
                    # Refusals, cancellation and clean closes never taint the target.
                    after = rendezvous(path, helper, GAME_UUID_RAW)
                    assert after["ready"] and not after["tainted"], after
                else:
                    exercise_worker(worker, directory, mode, target, dylib, arch)
                    if mode in ("trigger_unknown", "tainted_control", *unsettled):
                        tainted = wait_for_taint(path, helper)
                        assert tainted["status"] == RDV_OK and tainted["tainted"], tainted
                    if mode == "bind_retire_eof":
                        after = rendezvous(path, helper, GAME_UUID_RAW)
                        assert after["ready"] and not after["tainted"] and not after["pending"], after
                        exercise_worker(worker, directory, "fresh", target, dylib, arch)
                    elif mode in settled:
                        # The game's own receipt settled it: no restart, and a new lease works.
                        after = rendezvous(path, helper, GAME_UUID_RAW)
                        assert after["ready"] and not after["tainted"], after
                        exercise_worker(worker, directory, "fresh", target, dylib, arch)
                    elif mode == "worker_loss":
                        # Terminal transport can be retained; without the
                        # original journal key it still cannot be discarded.
                        exercise_worker(worker, directory, "unkeyed-retained", target, dylib, arch)
                        after = rendezvous(path, helper, GAME_UUID_RAW)
                        assert after["pending"] and not after["tainted"], after
                    elif mode not in ("exit", "lost_control"):
                        exercise_worker(worker, directory, "reconnect", target, dylib, arch)


if __name__ == "__main__" and sys.argv[1:] != ["--fixture"]:
    launch_fixture([sys.executable, __file__, "--fixture"],
                   journey="core.mailbox_rendezvous", provisional=True, check=True)
    raise SystemExit(0)

clang = subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
with tempfile.TemporaryDirectory(prefix="mgt-rdv-build-") as temp:
    tmp = Path(temp)
    lib_c, host_c = tmp / "mailbox.c", tmp / "host.c"
    lib_c.write_text(_LIB_SOURCE, encoding="utf-8")
    host_c.write_text(_HOST_SOURCE, encoding="utf-8")

    slices = {}
    hosts = {}
    minimum_macos = json.loads((ROOT / "app.json").read_text(encoding="utf-8"))["minimumMacOS"]
    for arch in ("arm64", "x86_64"):
        compiler = [clang, "-isysroot", sdk, "-arch", arch, f"-mmacosx-version-min={minimum_macos}",
                    "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2"]
        slices[arch] = tmp / f"libTestRdv.{arch}.dylib"
        hosts[arch] = tmp / f"host_{arch}"
        subprocess.run([*compiler, "-dynamiclib", f"-I{ROOT / 'Native/CommandMailbox'}",
                        str(lib_c), "-o", str(slices[arch])], check=True)
        subprocess.run([*compiler, str(host_c), "-o", str(hosts[arch])], check=True)

    universal_lib = tmp / "libTestRdv.dylib"
    subprocess.run(["xcrun", "lipo", "-create", *map(str, slices.values()), "-output", str(universal_lib)], check=True)
    # Use the worker's real build, router, JSONL transport and replay window.
    # Only the isolated copy gets the test adapter; no production test commands.
    checkout = tmp / "checkout"
    module = create_swift_project(checkout)
    shutil.copy2(ROOT / "tests/fixtures/swift/MailboxClient.swift", module / "worker/ReferenceWorker.swift")
    swift = tmp / "swift-client"
    subprocess.run(["bash", ROOT / "Tools/BuildSupport/run.sh", "build-swift-worker", checkout, MODULE_ID, swift], check=True)
    worker = [swift, module / "module.json", "--game", MODULE_ID]
    for arch, host in hosts.items():
        check_wire(universal_lib, host, arch)
        check_swift_peer_versions(worker, universal_lib, arch)
        check_swift_client(universal_lib, host, worker, arch)
        check_retained_receipt(universal_lib, host, worker, arch)
        check_recovered_outcome(universal_lib, host, worker, arch)

print("mailbox_rendezvous_macos_ok")
