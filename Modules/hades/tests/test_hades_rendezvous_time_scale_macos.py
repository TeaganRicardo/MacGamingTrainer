"""Real macOS Rosetta x86_64 Hades I CommandMailbox rendezvous + TimeScale control test."""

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
from core.adapter import AdapterError  # noqa: E402
from core.mailbox_rendezvous import (  # noqa: E402
    MailboxRendezvousClient,
    parse_uuid_bytes,
    pid_alive,
    slice_uuid_bytes,
)
from games.hades.client import _HadesRendezvousTimeWarp  # noqa: E402
from games.hades.config import SUPPORTED_BUILD  # noqa: E402

_LUA_STUBS = [
    ("gettop", 0x27AD, "554889e5488b4710488b4f20482b0148"),
    ("settop", 0x27C6, "554889e585f67836488b4710488b4f20"),
    ("checkstack", 0x2634, "554889e54157415653508975e4488b47"),
    ("type", 0x2A08, "554889e5e84afeffff483b05085a5200"),
    ("tolstring", 0x2CDD, "554889e54157415653504989d64189f7"),
    ("pushlstring", 0x2EFD, "554889e54157415653504989d64989f7"),
    ("pushcclosure", 0x30D0, "554889e54157415653504989f74889fb"),
    ("pushlightuserdata", 0x3190, "554889e5488b4710488930c740080200"),
    ("rawget", 0x32CA, "554889e553504889fbe883f5ffff488b"),
    ("rawset", 0x356D, "554889e54157415653504989ffe8dcf2"),
    ("loadbufferx", 0x191E1, "554889e54883ec10488d45f048893048"),
    ("pcallk", 0x37E8, "554889e54157415641554154534883ec"),
]


def _c_bytes(hex_text: str) -> str:
    return ", ".join(f"0x{b:02x}" for b in bytes.fromhex(hex_text))


_HOST_TEMPLATE = """
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/machine.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct __attribute__((aligned(16))) {{
    uint8_t pad0[0x1A];
    uint8_t use_fixed_step;
    uint8_t pad1[0x90 - 0x1B];
    float accumulator;
    float time_scale;
}} MockHadesApp;

typedef void (*UpdateFn)(void *, float);

int main(int argc, char **argv) {{
    if (argc < 3) return 2;
    const char *dylib_path = argv[1];
    const char *sock_path = argv[2];

    mach_vm_address_t base = 0;
    mach_vm_size_t image_size = 0x2290000ULL;
    if (mach_vm_allocate(mach_task_self(), &base, image_size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) return 3;

    uint32_t header[8] = {{
        UINT32_C(0xfeedfacf), CPU_TYPE_X86_64, 3u, 2u, 1u, 24u, 0, 0
    }};
    uint32_t uuid_cmd[2] = {{ UINT32_C(0x1b), 24u }};
    uint8_t game_uuid[16] = {{ {game_uuid_c} }};
    memcpy((void *)base, header, sizeof(header));
    memcpy((void *)(base + sizeof(header)), uuid_cmd, sizeof(uuid_cmd));
    memcpy((void *)(base + sizeof(header) + sizeof(uuid_cmd)), game_uuid, sizeof(game_uuid));

    {stub_writes}

    static const uint8_t update_prologue[16] = {{ {update_prefix_c} }};
    static const uint8_t update_epilogue[16] = {{
        0x08, 0x48, 0x83, 0xc4, 0x08, 0x5b, 0x41, 0x5c,
        0x41, 0x5d, 0x41, 0x5e, 0x41, 0x5f, 0x5d, 0xc3
    }};
    uintptr_t update_addr = (uintptr_t)base + 0x0c4b80ULL;
    memcpy((void *)update_addr, update_prologue, 16);
    memcpy((void *)(update_addr + 16), update_epilogue, 16);
    mach_vm_address_t code_page = update_addr & ~((mach_vm_address_t)vm_page_size - 1);
    if (mach_vm_protect(mach_task_self(), code_page, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {{
        return 4;
    }}

    MockHadesApp *app = (MockHadesApp *)calloc(1, sizeof(MockHadesApp));
    app->use_fixed_step = 1;
    app->accumulator = 0.25f;
    app->time_scale = 1.0f;

    uintptr_t vslot_addr = (uintptr_t)base + 0x52e2f8ULL;
    *(uintptr_t *)vslot_addr = update_addr;
    *(uintptr_t *)(base + 0x22818d8ULL) = (uintptr_t)app;
    *(uint8_t *)(base + 0x2280ff4ULL) = 0;
    *(uint8_t *)(base + 0x1b4ad04ULL) = 0;

    void *handle = dlopen(dylib_path, RTLD_NOW);
    if (!handle) {{
        fprintf(stderr, "dlopen failed: %s\\n", dlerror());
        return 5;
    }}
    int (*bootstrap)(uintptr_t, const char *, char *, size_t) = dlsym(handle, "MGTCommandMailboxBootstrap");
    if (!bootstrap) return 6;

    char diag[512] = {{0}};
    if (bootstrap((uintptr_t)base, sock_path, diag, sizeof(diag)) != 0) {{
        fprintf(stderr, "bootstrap failed: %s\\n", diag);
        return 7;
    }}
    fprintf(stdout, "%p %p %p\\n", (void *)app, (void *)(base + 0x2280ff4ULL), (void *)(base + 0x1b4ad04ULL));
    fflush(stdout);

    for (;;) {{
        UpdateFn fn = *(UpdateFn volatile *)vslot_addr;
        fn(app, 0.016f);
        usleep(1000);
    }}
}}
"""


class DirectHadesTransportProxy:
    def __init__(self, pid: int, client: MailboxRendezvousClient):
        self.pid = pid
        self._direct_client = client
        self.tainted = False
        self.cleanup_pending = False

    def alive(self):
        return pid_alive(self.pid)


clang = shutil.which("clang") or subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
manifest = json.loads((ROOT / "Modules/hades/module.json").read_text(encoding="utf-8"))

with tempfile.TemporaryDirectory(prefix="mgt-h1-ts-rdv-") as temp:
    tmp = Path(temp)
    staging = tmp / "staging"
    native_out = tmp / "native"
    staging.mkdir()
    native_out.mkdir()
    build_libraries(
        manifest,
        ROOT / "Modules/hades",
        staging,
        clang=clang,
        sdk=sdk,
        architectures=["arm64", "x86_64"],
        minimum_macos="14.0",
        output_dir=native_out,
    )
    dylib_path = native_out / "libMGTHadesCommandMailbox.dylib"
    stub_writes = "\n".join(
        f'    {{ static const uint8_t b_{name}[16] = {{ {_c_bytes(hex_bytes)} }}; '
        f'memcpy((void *)(base + 0x{rva:x}ULL), b_{name}, 16); }}'
        for name, rva, hex_bytes in _LUA_STUBS
    )
    game_uuid_raw = parse_uuid_bytes(SUPPORTED_BUILD["uuid"])
    host_c = tmp / "h1_ts_host.c"
    host_bin = tmp / "h1_ts_host"
    host_c.write_text(
        _HOST_TEMPLATE.format(
            game_uuid_c=", ".join(f"0x{b:02x}" for b in game_uuid_raw),
            stub_writes=stub_writes,
            update_prefix_c=_c_bytes("554889e54157415641554154534883ec"),
        ),
        encoding="utf-8",
    )
    subprocess.run(
        [
            clang,
            "-isysroot",
            sdk,
            "-arch",
            "x86_64",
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

    rdv_dir = Path(tempfile.mkdtemp(prefix="mgt-h1-", dir="/tmp"))
    sock_path = rdv_dir / "ts.sock"
    proc = subprocess.Popen(
        ["arch", "-x86_64", str(host_bin), str(dylib_path), str(sock_path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        line = proc.stdout.readline()
        assert line.strip(), f"host rc={proc.poll()} stderr={proc.stderr.read()!r}"
        deadline = time.monotonic() + 5.0
        while not sock_path.is_socket() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert sock_path.is_socket()

        dylib_uuid = slice_uuid_bytes(dylib_path, architecture="x86_64")
        client = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=game_uuid_raw,
        )
        proxy = DirectHadesTransportProxy(proc.pid, client)
        tw = _HadesRendezvousTimeWarp(proxy)

        assert tw.current_speed() == 1.0
        assert abs(tw.set_speed(2.5) - 2.5) < 1e-6
        assert abs(tw.current_speed() - 2.5) < 1e-6
        assert tw.set_speed(0.0) == 0.0
        assert tw.current_speed() == 0.0
        assert abs(tw.set_speed(8.0) - 8.0) < 1e-6
        assert abs(tw.current_speed() - 8.0) < 1e-6
        assert tw.reset() == 1.0
        assert tw.current_speed() == 1.0

        # Invalid value fails cleanly without tainting transport.
        try:
            tw.set_speed(99.0)
        except AdapterError as exc:
            assert exc.code == "invalid_value"
        else:
            raise AssertionError("out-of-range speed accepted")
        assert not proxy.tainted

        # Reset_for_close after taint succeeds idempotently.
        assert abs(tw.set_speed(3.0) - 3.0) < 1e-6
        proxy.tainted = True
        try:
            tw.current_speed()
        except AdapterError as exc:
            assert exc.code == "restart_required"
        else:
            raise AssertionError("tainted current_speed did not refuse")
        assert tw.reset_for_close() == 1.0
        assert tw.reset_for_close() == 1.0
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2.0)
        shutil.rmtree(rdv_dir, ignore_errors=True)

print("hades_rendezvous_time_scale_macos_ok")
