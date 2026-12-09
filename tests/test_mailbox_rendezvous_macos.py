"""Real macOS arm64 & Rosetta x86_64 AF_UNIX rendezvous, SCM_RIGHTS, wakeup & taint tests."""

from __future__ import annotations

import select
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from unittest import TestCase, mock

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402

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
    deadline = time.monotonic() + timeout
    line = read_fixture_line(proc.stdout, deadline=deadline, description="rendezvous host readiness")
    assert line == "READY", line
    assert sock_path.is_socket(), f"missing socket at {sock_path}"


def paired_wake_timings(client, dylib_path, pid, arch):
    samples = {False: [], True: []}
    observed_wakes = 0
    select_socket = select.select

    def count_wakes(*args):
        nonlocal observed_wakes
        result = select_socket(*args)
        observed_wakes += bool(result[0])
        return result

    with mock.patch("core.command_mailbox.select.select", side_effect=count_wakes):
        for index in range(4):
            for wake in (False, True) if index % 2 == 0 else (True, False):
                mailbox = StandInMailbox(dylib_path, pid, alive=lambda: pid_alive(pid))
                try:
                    status, diagnostic = client.install_slot(mailbox, wake=wake)
                    assert status == MGT_RDV_OK, (status, diagnostic)
                    wakes_before = observed_wakes
                    for command in range(100):
                        started = time.perf_counter_ns()
                        reply = mailbox.execute(f"sample{command}")
                        samples[wake].append((time.perf_counter_ns() - started) / 1_000_000)
                        assert reply == f"echo:sample{command}"
                        mailbox.acknowledge()
                    if not wake:
                        assert observed_wakes == wakes_before, "polling unexpectedly used the wake socket"
                finally:
                    mailbox.close()
    assert observed_wakes > 0, "select did not observe a single native completion wake"
    for wake, timings in samples.items():
        p95 = sorted(timings)[int(0.95 * len(timings)) - 1]
        print(f"mailbox_stand_in arch={arch} wake={int(wake)} n={len(timings)} "
              f"p50_ms={statistics.median(timings):.3f} p95_ms={p95:.3f} "
              f"native_wakes={observed_wakes if wake else 0}", flush=True)


def exercise_arch(dylib_path: Path, host_bin: Path, *, arch: str):
    cputype = CPU_TYPE_ARM64 if arch == "arm64" else CPU_TYPE_X86_64
    dylib_uuid = parse_uuid_bytes(
        macho_slice_uuid(dylib_path, target_cputype=cputype, require_filetype=MH_DYLIB, dashed=False)
    )
    rdv_dir = Path(tempfile.mkdtemp(prefix=f"mgt-rdv-{arch}-", dir="/tmp"))
    cmd = [str(host_bin), str(dylib_path)]
    if arch == "x86_64":
        cmd = ["arch", "-x86_64", *cmd]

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

        for helper_uuid, game_uuid in ((bytes(16), GAME_UUID_RAW), (dylib_uuid, bytes(16))):
            mismatched = MailboxRendezvousClient(
                sock_path, proc.pid, dylib_uuid_bytes=helper_uuid, game_uuid_bytes=game_uuid,
            )
            with TestCase().assertRaises(RendezvousMismatchError):
                mismatched.ping()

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

        paired_wake_timings(client, dylib_path, proc.pid, arch)

        # Warm reconnect after a clean close, through the first successful receipt.
        started = time.perf_counter_ns()
        mb2 = StandInMailbox(dylib_path, proc.pid, alive=lambda: pid_alive(proc.pid))
        try:
            warm_ping = client.ping()
            assert warm_ping is not None and warm_ping.ready
            status, diag = client.install_slot(mb2)
            assert status == MGT_RDV_OK, (status, diag)
            assert mb2.execute("first") == "echo:first"
            mb2.acknowledge()
            print(f"mailbox_stand_in arch={arch} warm_reconnect_first_receipt_ms="
                  f"{(time.perf_counter_ns() - started) / 1_000_000:.3f}", flush=True)

            # Hard Rule 2: Unknown outcome taints target permanently for its lifetime.
            with TestCase().assertRaises(AdapterError) as unknown:
                mb2.execute("trigger_unknown")
            assert unknown.exception.code == "outcome_unknown" and mb2.tainted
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



if __name__ == "__main__" and sys.argv[1:] != ["--fixture"]:
    launch_fixture([sys.executable, __file__, "--fixture"],
                   journey="core.mailbox_rendezvous", provisional=True)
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
    for arch in ("arm64", "x86_64"):
        compiler = [clang, "-isysroot", sdk, "-arch", arch, "-mmacosx-version-min=14.0",
                    "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2"]
        slices[arch] = tmp / f"libTestRdv.{arch}.dylib"
        hosts[arch] = tmp / f"host_{arch}"
        subprocess.run([*compiler, "-dynamiclib", f"-I{ROOT / 'Native/CommandMailbox'}",
                        str(lib_c), "-o", str(slices[arch])], check=True)
        subprocess.run([*compiler, str(host_c), "-o", str(hosts[arch])], check=True)

    universal_lib = tmp / "libTestRdv.dylib"
    subprocess.run(["xcrun", "lipo", "-create", *map(str, slices.values()), "-output", str(universal_lib)], check=True)
    for arch, host in hosts.items():
        exercise_arch(universal_lib, host, arch=arch)

print("mailbox_rendezvous_macos_ok")
