"""Real macOS Hades II CommandMailbox rendezvous + TimeWarp control test."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))

from build_module_native import build_libraries  # noqa: E402
from core.mailbox_rendezvous import (  # noqa: E402
    MailboxRendezvousClient,
    parse_uuid_bytes,
    pid_alive,
    slice_uuid_bytes,
)
from core.process_time_warp import ProcessTimeWarpError  # noqa: E402
from games.hades2.config import SUPPORTED_BUILD  # noqa: E402
from games.hades2.transport_client import RemoteProcessTimeWarpController  # noqa: E402

_TW_RVA = 0x100000
_UPDATE_RVA = 0x320428
_LUA_RVA = 0x602B648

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


_HOST_TEMPLATE = """
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/machine.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static void write_hex_bytes(uint8_t *dest, const uint8_t *src, size_t n) {{
    memcpy(dest, src, n);
}}

int main(int argc, char **argv) {{
    if (argc < 4) return 2;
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

    {stub_writes}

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
    for (;;) {{
        struct timespec ts;
        if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 8;
        update_fn();
        usleep(1000);
    }}
}}
"""


class DirectTransportProxy:
    def __init__(self, pid: int, client: MailboxRendezvousClient):
        self.pid = pid
        self._direct_client = client
        self.tainted = False

    def alive(self):
        return pid_alive(self.pid)


clang = shutil.which("clang") or subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
manifest = json.loads((ROOT / "Modules/hades2/module.json").read_text(encoding="utf-8"))

with tempfile.TemporaryDirectory(prefix="mgt-h2-tw-rdv-") as temp:
    tmp = Path(temp)
    staging = tmp / "staging"
    native_out = tmp / "native"
    staging.mkdir()
    native_out.mkdir()
    build_libraries(
        manifest,
        ROOT / "Modules/hades2",
        staging,
        clang=clang,
        sdk=sdk,
        architectures=["arm64"],
        minimum_macos="14.0",
        output_dir=native_out,
    )
    mailbox_dylib = native_out / "libMGTCommandMailbox.dylib"
    query_dylib = native_out / "libMGTNativeEffectQuery.dylib"
    time_warp_dylib = native_out / "libMGTTimeWarp.dylib"
    subprocess.run(
        [
            clang,
            "-dynamiclib",
            "-isysroot",
            sdk,
            "-arch",
            "arm64",
            "-mmacosx-version-min=14.0",
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-O2",
            f"-I{ROOT / 'Native/ProcessTimeWarp/vendor/fishhook'}",
            str(ROOT / "Native/ProcessTimeWarp/ProcessTimeWarp.c"),
            str(ROOT / "Native/ProcessTimeWarp/vendor/fishhook/fishhook.c"),
            "-framework",
            "QuartzCore",
            "-o",
            str(time_warp_dylib),
        ],
        check=True,
    )

    stub_writes = "\n".join(
        f'    {{ static const uint8_t b_{name}[16] = {{ {_c_bytes(hex_bytes)} }}; '
        f'write_hex_bytes((uint8_t *)(base + 0x{rva:x}), b_{name}, 16); }}'
        for name, rva, hex_bytes in _LUA_STUBS
    )
    game_uuid_raw = parse_uuid_bytes(SUPPORTED_BUILD["uuid"])
    host_c = tmp / "h2_tw_host.c"
    host_bin = tmp / "h2_tw_host"
    host_c.write_text(
        _HOST_TEMPLATE.format(
            game_uuid_c=", ".join(f"0x{b:02x}" for b in game_uuid_raw),
            stub_writes=stub_writes,
            update_prefix_c=_c_bytes("eb2bb86de923016dfc6f02a9fa6703a9"),
            update_rva=_UPDATE_RVA,
        ),
        encoding="utf-8",
    )
    subprocess.run(
        [
            clang,
            "-isysroot",
            sdk,
            "-arch",
            "arm64",
            "-mmacosx-version-min=14.0",
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            str(host_c),
            "-o",
            str(host_bin),
        ],
        check=True,
    )

    rdv_dir = Path(tempfile.mkdtemp(prefix="mgt-h2-", dir="/tmp"))
    sock_path = rdv_dir / "tw.sock"
    proc = subprocess.Popen(
        [str(host_bin), str(query_dylib), str(mailbox_dylib), str(sock_path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        line = proc.stdout.readline()
        assert line.strip() == "READY", f"host rc={proc.poll()} stderr={proc.stderr.read()!r}"
        deadline = time.monotonic() + 5.0
        while not sock_path.is_socket() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert sock_path.is_socket()

        dylib_uuid = slice_uuid_bytes(mailbox_dylib, architecture="arm64")
        client = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=game_uuid_raw,
        )
        ping = client.ping()
        assert ping is not None and not ping.ready and not ping.tainted

        proxy = DirectTransportProxy(proc.pid, client)
        controller = RemoteProcessTimeWarpController(
            proxy,
            helper_path=time_warp_dylib,
            image_names=["h2_tw_host"],
        )
        # Helper is loaded lazily: current_speed() and reset() return 1.0 before set_speed().
        assert controller.current_speed() == 1.0
        assert controller.reset() == 1.0

        # set_speed(2.5) UUID-verifies, dlopens libMGTTimeWarp.dylib, installs hooks and verifies 2.5x.
        assert abs(controller.set_speed(2.5) - 2.5) < 1e-6
        assert abs(controller.current_speed() - 2.5) < 1e-6
        assert abs(controller.reset() - 1.0) < 1e-6
        assert abs(controller.current_speed() - 1.0) < 1e-6

        # Test a missing helper path on a fresh controller fails with helperMissing cleanly.
        missing_ctrl = RemoteProcessTimeWarpController(
            proxy,
            helper_path=tmp / "missing.dylib",
            image_names=["libsystem_kernel.dylib"],
        )
        try:
            missing_ctrl.set_speed(2.0)
        except ProcessTimeWarpError as exc:
            assert exc.presentation == "host.timeWarp.error.helperMissing", exc.presentation
        else:
            raise AssertionError("missing TimeWarp helper was accepted")

        assert not proxy.tainted
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2.0)
        shutil.rmtree(rdv_dir, ignore_errors=True)

print("hades2_rendezvous_time_warp_macos_ok")
