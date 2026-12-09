"""Real macOS arm64 & Rosetta x86_64 AF_UNIX rendezvous, SCM_RIGHTS, wakeup & taint tests."""

from __future__ import annotations

import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError  # noqa: E402
from core.command_mailbox import CommandMailbox, INSTALL_FAILURE, Refusal, UnknownOutcome  # noqa: E402
from core.macho import CPU_TYPE_ARM64, CPU_TYPE_X86_64, MH_DYLIB, macho_slice_uuid  # noqa: E402
from core.mailbox_rendezvous import (  # noqa: E402
    MGT_RDV_OK,
    MGT_RDV_RESTART_REQUIRED,
    MailboxRendezvousClient,
    RendezvousMismatchError,
    parse_uuid_bytes,
    pid_alive,
)

GAME_UUID_BYTES = "0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x01"
GAME_UUID_RAW = bytes.fromhex("112233445566778899aabbccddeeff01")


class StandInMailbox(CommandMailbox):
    label = "RdvStandIn"
    temporary_prefix = "mgt-rdv-slot-"
    source_limit = 4096
    result_limit = 4096

    def _outcome_unknown_error(self, detail):
        return AdapterError("outcome_unknown", "test.unknown", diagnostic=detail)

    def _restart_required_error(self):
        return AdapterError("restart_required", "test.restart")

    def _not_connected_error(self):
        return AdapterError("disconnected", "test.disconnected")

    def _unaccepted_reply_error(self):
        return AdapterError("unacknowledged", "test.unack")

    def _check_payload(self, payload):
        if not 0 < len(payload) <= self.source_limit:
            raise AdapterError("invalid", "test.size")

    def _publication_rejected_error(self, result):
        return AdapterError("rejected", "test.rejected", diagnostic=str(result))

    def _not_started_error(self, target_lost):
        return AdapterError("disconnected" if target_lost else "waiting", "test.not_started")

    def _close_failed_error(self, status):
        return AdapterError("close_failed", "test.close_failed", diagnostic=str(status))

    def _cancelled_error(self):
        return AdapterError("waiting", "test.cancelled")

    def _classify_error(self, receipt, text):
        if "UNKNOWN:" in text:
            return UnknownOutcome(text)
        return Refusal(AdapterError("refusal", text or "test.refusal"))

    def execute(self, source, timeout_seconds=2.0):
        return self._execute(source, timeout_seconds)


_LIB_SOURCE = f"""
#include "MailboxExports.h"
#include <string.h>

#define MGT_MAILBOX_IMAGE_NAME "RdvStandIn"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1

typedef struct {{
    MGTMailboxSlot *slot;
    void *state;
    uint64_t hi, lo;
}} MailboxLease;

static void mgtMailboxExpectedGameUuid(uint8_t out_uuid[16]);
static int mgtMailboxIsReady(void);
static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity);

#include "MailboxConsumer.h"

static void mgtMailboxExpectedGameUuid(uint8_t out_uuid[16]) {{
    static const uint8_t expected[16] = {{ {GAME_UUID_BYTES} }};
    memcpy(out_uuid, expected, sizeof(expected));
}}

static int mgtMailboxIsReady(void) {{
    return 1;
}}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {{
    (void)lease;
    char source[4097];
    size_t len = request->length < 4096 ? request->length : 4096;
    memcpy(source, request->source, len);
    source[len] = 0;
    if (strcmp(source, "trigger_unknown") == 0) {{
        const char *msg = "UNKNOWN:simulated";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, 1, msg, strlen(msg), started);
        return;
    }}
    if (strcmp(source, "trigger_refusal") == 0) {{
        const char *msg = "refused cleanly";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, 2, msg, strlen(msg), started);
        return;
    }}
    char reply[4096];
    int n = snprintf(reply, sizeof(reply), "echo:%s", source);
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, (size_t)n, started);
}}

static int mgtMailboxStatusProvesUnevaluated(int32_t status) {{
    return status == 2;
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
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, 0);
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
    line = proc.stdout.readline()
    assert line.strip() == "READY", f"host exited with rc={proc.poll()} stderr={proc.stderr.read()!r} out={line!r}"
    deadline = time.monotonic() + timeout
    while not sock_path.exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert sock_path.is_socket(), f"missing socket at {sock_path}"


def exercise_arch(tmp: Path, dylib_path: Path, host_bin: Path, *, arch: str):
    cputype = CPU_TYPE_ARM64 if arch == "arm64" else CPU_TYPE_X86_64
    dylib_uuid = parse_uuid_bytes(
        macho_slice_uuid(dylib_path, target_cputype=cputype, require_filetype=MH_DYLIB, dashed=False)
    )
    rdv_dir = Path("/tmp") / f"mgt-rdv-{arch}-{os.getpid()}"
    rdv_dir.mkdir(mode=0o700, exist_ok=True)
    cmd = [str(host_bin), str(dylib_path)]
    if arch == "x86_64":
        cmd = ["arch", "-x86_64", *cmd]

    # Pre-create process only after we know placeholder? mgtRdvStart takes exact per-pid sock path;
    # run Python launcher inside child? Even simpler: bind socket_path derived from child's own PID via wrapper or pass directory!
    # Wait: pass rdv_dir / "test.sock" — MailboxRendezvous works with any private 0700 dir path < 100B!
    sock_path = rdv_dir / "t.sock"
    proc = subprocess.Popen(
        [*cmd, str(sock_path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        wait_for_socket(sock_path, proc)
        client = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=GAME_UUID_RAW,
        )
        ping = client.ping()
        assert ping is not None and ping.pid == proc.pid and ping.ready and not ping.tainted, ping

        # Hard Rule 4: wrong dylib or wrong game UUID must fail closed with RendezvousMismatchError.
        bad_client = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=b"\x00" * 16,
            game_uuid_bytes=GAME_UUID_RAW,
        )
        try:
            bad_client.ping()
        except RendezvousMismatchError:
            pass
        else:
            raise AssertionError("mismatched dylib UUID accepted")

        bad_game = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=b"\xff" * 16,
        )
        try:
            bad_game.ping()
        except RendezvousMismatchError:
            pass
        else:
            raise AssertionError("mismatched game UUID accepted")

        # Install first slot with SCM_RIGHTS + socketpair wake FD.
        mb1 = StandInMailbox(dylib_path, proc.pid, alive=lambda: pid_alive(proc.pid))
        try:
            status, diag = client.install_slot(mb1)
            assert status == MGT_RDV_OK, (status, diag)
            assert mb1.execute("hello") == "echo:hello"
            mb1.acknowledge()

            # Contending live producer must be refused cleanly without evicting mb1.
            mb_compete = StandInMailbox(dylib_path, proc.pid, alive=lambda: pid_alive(proc.pid))
            try:
                status2, _diag2 = client.install_slot(mb_compete)
                assert status2 == INSTALL_FAILURE, status2
            finally:
                mb_compete.close()

            assert mb1.execute("still-alive") == "echo:still-alive"
            mb1.acknowledge()
        finally:
            mb1.close()

        # Warm reconnect after clean close succeeds immediately on a new slot.
        mb2 = StandInMailbox(dylib_path, proc.pid, alive=lambda: pid_alive(proc.pid))
        try:
            status, diag = client.install_slot(mb2)
            assert status == MGT_RDV_OK, (status, diag)
            t0 = time.monotonic()
            for idx in range(5):
                assert mb2.execute(f"cmd{idx}") == f"echo:cmd{idx}"
                mb2.acknowledge()
            elapsed = time.monotonic() - t0
            assert elapsed < 1.0, f"5 commands over socketpair took too long: {elapsed:.3f}s"

            # Hard Rule 2: Unknown outcome taints target permanently for its lifetime.
            try:
                mb2.execute("trigger_unknown")
            except AdapterError as exc:
                assert exc.code == "outcome_unknown"
            else:
                raise AssertionError("unknown outcome was not raised")
            assert mb2.tainted
        finally:
            mb2.close()

        ping_deadline = time.monotonic() + 1.0
        ping_after = client.ping()
        while ping_after is not None and not ping_after.tainted and time.monotonic() < ping_deadline:
            time.sleep(0.005)
            ping_after = client.ping()
        assert ping_after is not None and ping_after.tainted is True, ping_after
        mb3 = StandInMailbox(dylib_path, proc.pid, alive=lambda: pid_alive(proc.pid))
        try:
            status3, _ = client.install_slot(mb3)
            assert status3 == MGT_RDV_RESTART_REQUIRED, status3
        finally:
            mb3.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2.0)
        shutil.rmtree(rdv_dir, ignore_errors=True)


clang = shutil.which("clang") or subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
with tempfile.TemporaryDirectory(prefix="mgt-rdv-build-") as temp:
    tmp = Path(temp)
    lib_c = tmp / "test_rdv.c"
    host_c = tmp / "host.c"
    lib_c.write_text(_LIB_SOURCE, encoding="utf-8")
    host_c.write_text(_HOST_SOURCE, encoding="utf-8")

    slice_paths = []
    for arch in ("arm64", "x86_64"):
        out = tmp / f"libTestRdv.{arch}.dylib"
        subprocess.run(
            [
                clang,
                "-dynamiclib",
                "-isysroot",
                sdk,
                "-arch",
                arch,
                "-mmacosx-version-min=14.0",
                "-std=c11",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-O2",
                f"-I{ROOT / 'Native/CommandMailbox'}",
                str(lib_c),
                "-o",
                str(out),
            ],
            check=True,
        )
        slice_paths.append(out)

    universal_lib = tmp / "libTestRdv.dylib"
    subprocess.run(["xcrun", "lipo", "-create", *map(str, slice_paths), "-output", str(universal_lib)], check=True)
    ctypes.CDLL(str(universal_lib))

    host_arm = tmp / "host_arm64"
    host_x64 = tmp / "host_x86_64"
    for arch, out_bin in (("arm64", host_arm), ("x86_64", host_x64)):
        subprocess.run(
            [
                clang,
                "-isysroot",
                sdk,
                "-arch",
                arch,
                "-mmacosx-version-min=14.0",
                "-std=c11",
                "-Wall",
                "-Wextra",
                "-Werror",
                str(host_c),
                "-o",
                str(out_bin),
            ],
            check=True,
        )

    exercise_arch(tmp, universal_lib, host_arm, arch="arm64")
    exercise_arch(tmp, universal_lib, host_x64, arch="x86_64")

print("mailbox_rendezvous_macos_ok")
