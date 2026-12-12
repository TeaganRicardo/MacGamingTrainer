"""Hades II native Time Warp authority and receipts through a stand-in target."""

from __future__ import annotations

from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))

from build_module_native import build_libraries, build_process_time_warp  # noqa: E402
from core.mailbox_rendezvous import (  # noqa: E402
    MGT_RDV_OK,
    MGT_RDV_RESTART_REQUIRED,
    MGT_RDV_UNAUTHORIZED,
    MGT_RDV_WAITING,
    MailboxRendezvousClient,
    parse_uuid_bytes,
    slice_uuid_bytes,
)
from games.hades2.config import SUPPORTED_BUILD  # noqa: E402
from games.hades2.mailbox import Hades2CommandMailbox  # noqa: E402
from games.hades2.transport_client import RemoteProcessTimeWarpController  # noqa: E402
from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402

_UPDATE_RVA = 0x320428
_LUA_RVA = 0x602B648
_EXECUTABLE_HEADER_RVA = 0x38  # Immediately after the synthetic LC_UUID.

_LUA_STUBS = [
    ("gettop", 0x14248, "080840f9091040f9290140f9080109cb"),
    ("settop", 0x14264, "c101f837081040f9080140f90851218b"),
    ("checkstack", 0x140DC, "ffc300d1f44f01a9fd7b02a9fd830091"),
    ("type", 0x14538, "fd7bbfa9fd03009171ffff97481c00d0"),
    ("tolstring", 0x148DC, "f657bda9f44f01a9fd7b02a9fd830091"),
    ("pushlstring", 0x14B58, "f657bda9f44f01a9fd7b02a9fd830091"),
    ("pushcclosure", 0x14CFC, "f657bda9f44f01a9fd7b02a9fd830091"),
    ("pushlightuserdata", 0x14DEC, "080840f9010100f949008052090900b9"),
    ("rawget", 0x14F4C, "f44fbea9fd7b01a9fd430091f30300aa"),
    ("rawset", 0x15290, "f657bda9f44f01a9fd7b02a9fd830091"),
    ("loadbufferx", 0x2C478, "ff8300d1fd7b01a9fd430091e10b00a9"),
    ("pcallk", 0x155B4, "ff4301d1f85f01a9f65702a9f44f03a9"),
]


def _c_bytes(hex_text: str) -> str:
    raw = bytes.fromhex(hex_text)
    return ", ".join(f"0x{b:02x}" for b in raw)


_OBSERVER = """
#include <time.h>

double observer_seconds(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return -1.0;
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}
"""


_HOST_TEMPLATE = """
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/machine.h>
#include <mach-o/ldsyms.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

extern double observer_seconds(void);

static double game_seconds(void) {{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return -1.0;
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}}

static void sample_clocks(void) {{
    /* The helper does not rebind clock_gettime_nsec_np. Use simultaneous
     * deltas instead of assuming the scheduler slept for exactly 50ms. */
    uint64_t real_start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    double game_start = game_seconds(), observer_start = observer_seconds();
    usleep(50000);
    double game = game_seconds() - game_start, observer = observer_seconds() - observer_start;
    double elapsed = (clock_gettime_nsec_np(CLOCK_MONOTONIC) - real_start) * 1e-9;
    fprintf(stdout, "%.6f %.6f\\n", game / elapsed, observer / elapsed);
    fflush(stdout);
}}

static void write_hex_bytes(uint8_t *dest, const uint8_t *src, size_t n) {{
    memcpy(dest, src, n);
}}

int main(int argc, char **argv) {{
    if (argc != 5) return 2;
    if ((dlsym(RTLD_DEFAULT, "MGTFixturePreload") != NULL) != (argv[4][0] == '1')) return 3;
    const char *query_path = argv[1];
    const char *mailbox_path = argv[2];
    const char *sock_path = argv[3];

    mach_vm_address_t base = 0;
    mach_vm_size_t image_size = 0x6040000ULL;
    if (mach_vm_allocate(mach_task_self(), &base, image_size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) return 3;

    uint32_t header[8] = {{
        UINT32_C(0xfeedfacf), CPU_TYPE_ARM64, 0, 2u, 1u, 24u, 0, 0
    }};
    uint32_t uuid_cmd[2] = {{ UINT32_C(0x1b), 24u }};
    uint8_t game_uuid[16] = {{ {game_uuid_c} }};
    memcpy((void *)base, header, sizeof(header));
    memcpy((void *)(base + sizeof(header)), uuid_cmd, sizeof(uuid_cmd));
    memcpy((void *)(base + sizeof(header) + sizeof(uuid_cmd)), game_uuid, sizeof(game_uuid));

    uintptr_t executable_header = (uintptr_t)&_mh_execute_header;
    memcpy((void *)(base + 0x{header_rva:x}), &executable_header, sizeof(executable_header));

    {stub_writes}
    int unused_lua_state = 0;
    uintptr_t lua_pointer = (uintptr_t)&unused_lua_state;
    memcpy((void *)(base + 0x{lua_rva:x}), &lua_pointer, sizeof(lua_pointer));

    static const uint8_t update_prefix[16] = {{ {update_prefix_c} }};
    write_hex_bytes((uint8_t *)(base + 0x{update_rva:x}), update_prefix, 16);
    uint32_t epilogue[2] = {{ UINT32_C(0x910203ff), UINT32_C(0xd65f03c0) }}; /* add sp, sp, #128; ret */
    memcpy((void *)(base + 0x{update_rva:x} + 16), epilogue, sizeof(epilogue));
    mach_vm_address_t update_page = (base + 0x{update_rva:x}) & ~((mach_vm_address_t)vm_page_size - 1);
    sys_icache_invalidate((void *)(base + 0x{update_rva:x}), 32);
    if (mach_vm_protect(mach_task_self(), update_page, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {{
        fprintf(stderr, "protect exec failed\\n");
        return 4;
    }}

    void *qh = dlopen(query_path, RTLD_NOW);
    void *mh = dlopen(mailbox_path, RTLD_NOW);
    if (!qh || !mh) {{
        fprintf(stderr, "dlopen failed: %s\\n", dlerror());
        return 5;
    }}
    void *q_install = dlsym(qh, "MGTNativeEffectQueryInstall");
    int (*bootstrap)(uintptr_t, uintptr_t, const char *, char *, size_t) = dlsym(mh, "MGTCommandMailboxBootstrap");
    if (!q_install || !bootstrap) return 6;

    char diag[512] = {{0}};
    int rc = bootstrap((uintptr_t)base, (uintptr_t)q_install, sock_path, diag, sizeof(diag));
    if (rc != 0) {{
        fprintf(stderr, "bootstrap failed (%d): %s\\n", rc, diag);
        return 7;
    }}
    void (*update_fn)(void) = (void (*)(void))(base + 0x{update_rva:x});
    fprintf(stdout, "READY\\n");
    fflush(stdout);
    struct pollfd input = {{ .fd = STDIN_FILENO, .events = POLLIN }};
    for (;;) {{
        if (poll(&input, 1, 0) > 0 && (input.revents & POLLIN)) {{
            char trigger;
            if (read(STDIN_FILENO, &trigger, 1) != 1) return 8;
            sample_clocks();
        }}
        update_fn();
        usleep(1000);
    }}
}}
"""


_PARTIAL_HELPER = """
#include <stddef.h>
#include <stdint.h>

uint32_t MGTTimeWarpABI(void) { return 2; }
uint32_t MGTTimeWarpHookMask(void) { return 1; }
int MGTTimeWarpInstallState(const char *images, size_t length) {
    (void)images;
    (void)length;
    return 0;
}
int MGTTimeWarpInstall(const char *images, size_t length, double speed) {
    (void)images;
    (void)length;
    (void)speed;
    return -7;
}
double MGTTimeWarpGetSpeed(void) { return 1.0; }
int MGTTimeWarpSetSpeed(double speed) { (void)speed; return 0; }
"""

_CURRENT, _SET, _RESET = 1, 2, 3
_LOAD_FAILED, _INSTALL_FAILED = 7, 2
_CONTROL = struct.Struct("<d16s")


def build_standins(tmp):
    clang = subprocess.check_output(["xcrun", "--find", "clang"], text=True, timeout=10).strip()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True, timeout=10).strip()
    module = ROOT / "Modules/hades2"
    manifest = json.loads((module / "module.json").read_text(encoding="utf-8"))
    minimum_macos = manifest["frontend"]["minimumMacOS"]
    build_args = dict(clang=clang, sdk=sdk, minimum_macos=minimum_macos)
    compile_args = [clang, "-isysroot", sdk, "-arch", "arm64", f"-mmacosx-version-min={minimum_macos}", "-std=c11"]
    staging = tmp / "staging"
    staging.mkdir()
    resources = tmp / "Resources"
    fixture_module = resources / "Modules/hades2"
    native = fixture_module / "native"
    shutil.copytree(module / "native", native)

    # The synthetic image has the verified stubs but no Lua runtime. Skip
    # its registry call and supply the actual linked executable header to
    # the production resolver instead of the anonymous stub allocation.
    consumer = native / "CommandMailbox.c"
    source = consumer.read_text(encoding="utf-8")
    installer = source.index("static int mgtMailboxRendezvousInstallSlot(")
    bind = source.index("result = bindGeneration(&candidate);", installer)
    assert bind < source.index('#include "MailboxRendezvous.h"', installer)
    source = source[:bind] + source[bind:].replace("result = bindGeneration(&candidate);", "result = 0;", 1)
    consumer.write_text(source, encoding="utf-8")
    consumer = native / "TimeWarpControl.h"
    source = consumer.read_text(encoding="utf-8")
    resolver = "timeWarpExecutablePath(image_base)"
    assert source.count(resolver) == 1
    source = source.replace(resolver, f"timeWarpExecutablePath(*(uintptr_t *)(image_base + {_EXECUTABLE_HEADER_RVA}))")
    consumer.write_text(source, encoding="utf-8")

    helper = resources / "Backend/core/native/libMGTTimeWarp.dylib"
    build_process_time_warp(manifest, ROOT / "Native/ProcessTimeWarp", staging, output_dir=helper.parent, **build_args)
    build_libraries(
        manifest, fixture_module, staging, architectures=["arm64"], process_time_warp_helper=helper, **build_args,
    )

    partial_resources = tmp / "partial/Resources"
    partial_native = partial_resources / "Modules/hades2/native"
    partial_helper = partial_resources / "Backend/core/native/libMGTTimeWarp.dylib"
    partial_helper.parent.mkdir(parents=True)
    partial_source = tmp / "partial.c"
    partial_source.write_text(_PARTIAL_HELPER, encoding="utf-8")
    subprocess.run([*compile_args, "-dynamiclib", str(partial_source), "-o", str(partial_helper)],
                   check=True, timeout=15)
    build_libraries(
        manifest, fixture_module, staging, architectures=["arm64"], output_dir=partial_native,
        process_time_warp_helper=partial_helper, **build_args,
    )

    game_uuid = parse_uuid_bytes(SUPPORTED_BUILD["uuid"])
    stub_writes = "\n".join(
        f'{{ static const uint8_t b_{name}[16] = {{ {_c_bytes(hex_bytes)} }}; '
        f'write_hex_bytes((uint8_t *)(base + 0x{rva:x}), b_{name}, 16); }}'
        for name, rva, hex_bytes in _LUA_STUBS
    )
    target_source = tmp / "standin.c"
    target = tmp / "h2_time_warp_standin"
    target_source.write_text(
        _HOST_TEMPLATE.format(
            game_uuid_c=_c_bytes(game_uuid.hex()),
            header_rva=_EXECUTABLE_HEADER_RVA,
            stub_writes=stub_writes,
            update_prefix_c=_c_bytes("eb2bb86de923016dfc6f02a9fa6703a9"),
            update_rva=_UPDATE_RVA,
            lua_rva=_LUA_RVA,
        ),
        encoding="utf-8",
    )
    preload = tmp / "no_clocks.dylib"
    # A basename-only allowlist would also warp the unrelated observer.
    observer = tmp / "observer" / target.name
    observer.parent.mkdir()
    for image, body in ((preload, "int MGTFixturePreload(void) { return 1; }"), (observer, _OBSERVER)):
        subprocess.run([*compile_args, "-dynamiclib", "-x", "c", "-", "-o", str(image)],
                       input=body, text=True, check=True, timeout=15)
    subprocess.run([*compile_args, str(target_source), str(observer), "-o", str(target)], check=True, timeout=15)
    return target, native, helper, partial_native, partial_helper, game_uuid, preload


@contextmanager
def standin(target, native, socket_path, game_uuid, preload=None):
    mailbox_path = native / "libMGTCommandMailbox.dylib"
    query = native / "libMGTNativeEffectQuery.dylib"
    env = dict(os.environ)
    env.pop("DYLD_INSERT_LIBRARIES", None)
    if preload is not None:
        env["DYLD_INSERT_LIBRARIES"] = str(preload)
    with subprocess.Popen(
        [str(target), str(query), str(mailbox_path), str(socket_path), "1" if preload else "0"],
        env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
    ) as proc:
        try:
            line = read_fixture_line(proc.stdout, deadline=time.monotonic() + 5, description="Hades II native stand-in")
            assert line == "READY", line
            client = MailboxRendezvousClient(
                socket_path,
                proc.pid,
                dylib_uuid_bytes=slice_uuid_bytes(mailbox_path, architecture="arm64"),
                game_uuid_bytes=game_uuid,
            )
            ping = client.ping()
            assert ping is not None and ping.ready and not ping.tainted, ping
            yield client, mailbox_path, proc
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=2)


def control(client, token, helper_uuid, subop, speed=1.0):
    deadline = time.monotonic() + 3
    payload = _CONTROL.pack(speed, helper_uuid)
    while True:
        reply = client.control(subop, payload, hi=token[0], lo=token[1], timeout=max(0.1, deadline - time.monotonic()))
        if reply.status != MGT_RDV_WAITING or time.monotonic() >= deadline:
            return reply


def refuse_other_producer(client, token, helper_uuid):
    # The peer knows both lease words but Darwin supplies a different PID.
    source = """
from pathlib import Path
import sys
import time
from core.mailbox_rendezvous import MGT_RDV_WAITING, MailboxRendezvousClient
client = MailboxRendezvousClient(
    Path(sys.argv[1]), int(sys.argv[2]), dylib_uuid_bytes=bytes.fromhex(sys.argv[3]),
    game_uuid_bytes=bytes.fromhex(sys.argv[4]),
)
deadline = time.monotonic() + 2
while True:
    reply = client.control(2, bytes.fromhex(sys.argv[7]), hi=int(sys.argv[5]), lo=int(sys.argv[6]), timeout=1)
    if reply.status != MGT_RDV_WAITING or time.monotonic() >= deadline:
        break
print(reply.status)
"""
    child = subprocess.run(
        [
            sys.executable,
            "-c",
            source,
            str(client.socket_path),
            str(client.target_pid),
            client.dylib_uuid_bytes.hex(),
            client.game_uuid_bytes.hex(),
            str(token[0]),
            str(token[1]),
            _CONTROL.pack(4.0, helper_uuid).hex(),
        ],
        env=dict(os.environ, PYTHONPATH=str(ROOT / "Backend")),
        check=True,
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert int(child.stdout) == MGT_RDV_UNAUTHORIZED, child.stdout


def check_clocks(proc, expected):
    proc.stdin.write(b"?")
    proc.stdin.flush()
    line = read_fixture_line(proc.stdout, deadline=time.monotonic() + 3, description="Time Warp clock rates")
    game, observer = map(float, line.split())
    assert math.isclose(game, expected, rel_tol=0.15), (expected, game, observer)
    assert math.isclose(observer, 1.0, rel_tol=0.15), (expected, game, observer)


def check_installed_helper(client, mailbox_path, helper_path, helper_uuid, proc):
    assert control(client, (1, 2), helper_uuid, _SET, 2.5).status == MGT_RDV_UNAUTHORIZED
    lease = Hades2CommandMailbox(mailbox_path, client.target_pid, alive=lambda: True)
    token = (lease.generation_hi, lease.generation_lo)
    wrong_uuid = bytes([helper_uuid[0] ^ 1]) + helper_uuid[1:]
    try:
        status, diagnostic = client.install_slot(lease)
        assert status == MGT_RDV_OK, diagnostic
        transport = SimpleNamespace(
            pid=client.target_pid,
            alive=lambda: True,
            tainted=False,
            _direct_client=client,
            _direct_mailbox=lease,
        )
        speed_controller = RemoteProcessTimeWarpController(
            transport,
            helper_path=helper_path,
            image_names=["h2_time_warp_standin"],
        )

        assert control(client, (token[0], token[1] ^ 1), helper_uuid, _SET, 2.5).status == MGT_RDV_UNAUTHORIZED
        refuse_other_producer(client, token, helper_uuid)

        wrong_image = control(client, token, wrong_uuid, _SET, 2.5)
        assert wrong_image.status != MGT_RDV_OK and wrong_image.u32_value == _LOAD_FAILED, wrong_image
        assert speed_controller.current_speed() == 1.0
        check_clocks(proc, 1.0)

        assert speed_controller.set_speed(2.5) == 2.5
        check_clocks(proc, 2.5)
        wrong_loaded = control(client, token, wrong_uuid, _RESET)
        assert wrong_loaded.status != MGT_RDV_OK and wrong_loaded.u32_value == _LOAD_FAILED, wrong_loaded
        observed = control(client, token, helper_uuid, _CURRENT)
        assert observed.status == MGT_RDV_OK and observed.f64_value == 2.5, observed

        samples_ms = []
        for speed in (1.5, 2.5) * 25:
            started = time.perf_counter()
            applied = control(client, token, helper_uuid, _SET, speed)
            samples_ms.append((time.perf_counter() - started) * 1000)
            assert applied.status == MGT_RDV_OK and applied.f64_value == speed, applied
        assert speed_controller.reset() == 1.0
        check_clocks(proc, 1.0)
        assert not client.ping().tainted
    finally:
        lease.close()
    assert control(client, token, helper_uuid, _SET, 2.5).status == MGT_RDV_UNAUTHORIZED
    return samples_ms


def check_substituted_helper(client, mailbox_path, expected_uuid, substituted_uuid):
    lease = Hades2CommandMailbox(mailbox_path, client.target_pid, alive=lambda: True)
    token = (lease.generation_hi, lease.generation_lo)
    try:
        status, diagnostic = client.install_slot(lease)
        assert status == MGT_RDV_OK, diagnostic
        for helper_uuid in (expected_uuid, substituted_uuid):
            reply = control(client, token, helper_uuid, _SET, 2.0)
            assert reply.status != MGT_RDV_OK and reply.u32_value == _LOAD_FAILED, reply
            assert not reply.tainted
    finally:
        lease.close()


def check_partial_install(client, mailbox_path, helper_uuid):
    lease = Hades2CommandMailbox(mailbox_path, client.target_pid, alive=lambda: True)
    token = (lease.generation_hi, lease.generation_lo)
    try:
        status, diagnostic = client.install_slot(lease)
        assert status == MGT_RDV_OK, diagnostic
        partial = control(client, token, helper_uuid, _SET, 2.0)
        assert partial.status == MGT_RDV_RESTART_REQUIRED and partial.u32_value == _INSTALL_FAILED, partial
        assert partial.f64_value == -7 and partial.tainted, partial
        rejection = control(client, token, helper_uuid, _SET, 3.0)
        assert rejection.status == MGT_RDV_RESTART_REQUIRED and rejection.u32_value != _INSTALL_FAILED, rejection
        assert rejection.tainted and client.ping().tainted
    finally:
        lease.close()


def exercise():
    with (
        tempfile.TemporaryDirectory(prefix="mgt-h2-time-warp-") as workspace,
        tempfile.TemporaryDirectory(prefix="mgt-h2-rdv-", dir="/tmp") as socket_dir,
    ):
        tmp, socket_dir = Path(workspace), Path(socket_dir)
        target, native, helper, partial_native, partial_helper, game_uuid, preload = build_standins(tmp)
        original_uuid = slice_uuid_bytes(helper, architecture="arm64")
        partial_uuid = slice_uuid_bytes(partial_helper, architecture="arm64")
        assert original_uuid != partial_uuid
        samples = []
        for name, inserted in (("regular.sock", None), ("preloaded.sock", preload)):
            with standin(target, native, socket_dir / name, game_uuid, inserted) as (client, mailbox, proc):
                samples.extend(check_installed_helper(client, mailbox, helper, original_uuid, proc))
        # Replace the signed file with a fresh inode. Even a client that
        # presents the replacement's UUID cannot authorize this helper.
        replacement = Path(shutil.copy2(partial_helper, helper.with_suffix(".replacement")))
        replacement.replace(helper)
        with standin(target, native, socket_dir / "substituted.sock", game_uuid) as (client, mailbox, _):
            check_substituted_helper(client, mailbox, original_uuid, partial_uuid)
        with standin(target, partial_native, socket_dir / "partial.sock", game_uuid) as (client, mailbox, _):
            check_partial_install(client, mailbox, partial_uuid)
        print(
            f"hades2 stand-in native speed set n={len(samples)} median={statistics.median(samples):.3f}ms "
            f"p95={sorted(samples)[math.ceil(len(samples) * 0.95) - 1]:.3f}ms"
        )
    print("hades2_rendezvous_time_warp_macos_ok")


if "--worker" in sys.argv:
    exercise()
else:
    launch_fixture(
        [sys.executable, str(Path(__file__).resolve()), "--worker"],
        journey="hades2_native_time_warp_rendezvous",
        provisional=True,
        check=True,
    )
