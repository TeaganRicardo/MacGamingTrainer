# mgt-test: macos
"""Hades II native Time Warp authority and receipts through a stand-in target."""

from __future__ import annotations

import array
from contextlib import contextmanager
import ctypes
from dataclasses import dataclass
import json
import math
import mmap
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import statistics
import struct
import subprocess
import sys
import tempfile
import time
from uuid import UUID


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))

from build_module_native import build_libraries, build_process_time_warp  # noqa: E402
from module_support import load_manifest  # noqa: E402
from macho_uuid import macho_slice_uuid  # noqa: E402
from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402

_MAILBOX_PROTOCOL = (ROOT / "Native/CommandMailbox/MailboxProtocol.h").read_text(encoding="utf-8")
_RDV_PROTOCOL = (ROOT / "Native/CommandMailbox/MailboxRendezvousProtocol.h").read_text(encoding="utf-8")
_SUPPORTED_BUILD = json.loads((ROOT / "Modules/hades2/module.json").read_text(encoding="utf-8"))["supportedBuild"]


def _header_int(header: str, name: str) -> int:
    match = re.search(rf"\b{name}\s*(?:=\s*(-?\d+)|UINT32_C\((0x[0-9a-fA-F]+|\d+)\)|(\d+)u\b)", header)
    assert match, f"{name} is not declared in protocol header"
    return int(next(group for group in match.groups() if group is not None), 0)


_MAILBOX_ABI = _header_int(_MAILBOX_PROTOCOL, "MGT_MAILBOX_ABI")
_MAILBOX_OK = _header_int(_MAILBOX_PROTOCOL, "MGT_MAILBOX_OK")
MGT_RDV_MAGIC = _header_int(_RDV_PROTOCOL, "MGT_RDV_MAGIC")
MGT_RDV_VERSION = _header_int(_RDV_PROTOCOL, "MGT_RDV_VERSION")
MGT_RDV_PING = _header_int(_RDV_PROTOCOL, "MGT_RDV_PING")
MGT_RDV_INSTALL_SLOT = _header_int(_RDV_PROTOCOL, "MGT_RDV_INSTALL_SLOT")
MGT_RDV_CONTROL = _header_int(_RDV_PROTOCOL, "MGT_RDV_CONTROL")
MGT_RDV_OK = _header_int(_RDV_PROTOCOL, "MGT_RDV_OK")
MGT_RDV_RESTART_REQUIRED = _header_int(_MAILBOX_PROTOCOL, "MGT_MAILBOX_INSTALL_RESTART_REQUIRED")
MGT_RDV_WAITING = _header_int(_RDV_PROTOCOL, "MGT_RDV_WAITING")
MGT_RDV_UNAUTHORIZED = _header_int(_RDV_PROTOCOL, "MGT_RDV_UNAUTHORIZED")
MGT_RDV_RESP_READY = 1 << int(re.search(r"\bMGT_RDV_RESP_READY\s*=\s*1u\s*<<\s*(\d+)", _RDV_PROTOCOL).group(1))
MGT_RDV_RESP_TAINTED = 1 << int(re.search(r"\bMGT_RDV_RESP_TAINTED\s*=\s*1u\s*<<\s*(\d+)", _RDV_PROTOCOL).group(1))
_RDV_REQUEST = struct.Struct("<5I4x2Q16s16s")
_RDV_RESPONSE = struct.Struct("<2Ii3Id16s16s")


@dataclass(frozen=True)
class _RdvReply:
    status: int
    u32_value: int
    f64_value: float
    ready: bool
    tainted: bool
    diagnostic: str


def _recv_exact(sock: socket.socket, count: int) -> bytes:
    chunks = bytearray()
    while len(chunks) < count:
        chunk = sock.recv(count - len(chunks))
        if not chunk:
            raise AssertionError(f"Short rendezvous read: expected {count} bytes, got {len(chunks)}")
        chunks.extend(chunk)
    return bytes(chunks)


def _slice_uuid_bytes(path: Path) -> bytes:
    return UUID(macho_slice_uuid(path, architecture="arm64")).bytes


class _MailboxLease:
    def __init__(self, library_path: Path, target_pid: int) -> None:
        self._lib = ctypes.CDLL(str(library_path))
        ptr, u64, u32, size = ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_size_t
        for name, argtypes, restype in (
            ("MGTMailboxABI", [], u32),
            ("MGTMailboxSize", [], size),
            ("MGTMailboxInit", [ptr, size, u64, u64, u32, u32], ctypes.c_int),
            ("MGTMailboxClose", [ptr, u64, u64], ctypes.c_int),
        ):
            fn = getattr(self._lib, name)
            fn.argtypes, fn.restype = argtypes, restype
        assert self._lib.MGTMailboxABI() == _MAILBOX_ABI
        slot_size = self._lib.MGTMailboxSize()
        fd, raw_path = tempfile.mkstemp(prefix="mgt-h2-mb-", dir="/tmp")
        self.path = Path(raw_path)
        os.ftruncate(fd, slot_size)
        self._mapping = mmap.mmap(fd, slot_size, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE)
        os.close(fd)
        self._view = ctypes.c_char.from_buffer(self._mapping)
        self._base = ctypes.addressof(self._view)
        self.generation_hi = secrets.randbits(64) or 1
        self.generation_lo = secrets.randbits(64) or 1
        status = self._lib.MGTMailboxInit(
            self._base, slot_size, self.generation_hi, self.generation_lo, os.getpid(), target_pid
        )
        assert status == _MAILBOX_OK, status
        self._wake: socket.socket | None = None

    def close(self) -> None:
        status = self._lib.MGTMailboxClose(self._base, self.generation_hi, self.generation_lo)
        assert status == _MAILBOX_OK, status
        if self._wake is not None:
            self._wake.close()
            self._wake = None
        del self._view
        self._mapping.close()
        self.path.unlink(missing_ok=True)


class _RendezvousClient:
    def __init__(
        self,
        socket_path: Path,
        target_pid: int,
        *,
        dylib_uuid_bytes: bytes,
        game_uuid_bytes: bytes,
    ) -> None:
        self.socket_path = Path(socket_path)
        self.target_pid = target_pid
        self.dylib_uuid_bytes = dylib_uuid_bytes
        self.game_uuid_bytes = game_uuid_bytes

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
    ) -> _RdvReply:
        header = _RDV_REQUEST.pack(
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
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(timeout)
            sock.connect(os.fsencode(self.socket_path))
            peer_pid = sock.getsockopt(0, 2)  # SOL_LOCAL, LOCAL_PEERPID
            assert peer_pid == self.target_pid, f"Unexpected rendezvous peer PID {peer_pid} != {self.target_pid}"
            if fds:
                ancillary = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))]
                sent = sock.sendmsg([message], ancillary)
                if sent < len(message):
                    sock.sendall(message[sent:])
            else:
                sock.sendall(message)
            raw = _recv_exact(sock, _RDV_RESPONSE.size)
            magic, version, status, flags, u32_value, diag_len, f64_value, resp_dylib, resp_game = (
                _RDV_RESPONSE.unpack(raw)
            )
            assert (magic, version) == (MGT_RDV_MAGIC, MGT_RDV_VERSION), (magic, version)
            assert (resp_dylib, resp_game) == (self.dylib_uuid_bytes, self.game_uuid_bytes)
            diagnostic = _recv_exact(sock, diag_len).decode("utf-8", errors="replace") if diag_len else ""
        return _RdvReply(
            status=status,
            u32_value=u32_value,
            f64_value=f64_value,
            ready=bool(flags & MGT_RDV_RESP_READY),
            tainted=bool(flags & MGT_RDV_RESP_TAINTED),
            diagnostic=diagnostic,
        )

    def ping(self, *, timeout: float = 0.5) -> _RdvReply:
        reply = self._roundtrip(opcode=MGT_RDV_PING, timeout=timeout)
        assert reply.status == MGT_RDV_OK and reply.u32_value == self.target_pid, reply
        return reply

    def install_slot(self, mailbox: _MailboxLease, *, timeout: float = 3.0) -> tuple[int, str]:
        slot_fd = os.open(mailbox.path, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
        wake_read, wake_write = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
        try:
            reply = self._roundtrip(
                opcode=MGT_RDV_INSTALL_SLOT,
                hi=mailbox.generation_hi,
                lo=mailbox.generation_lo,
                fds=(slot_fd, wake_write.fileno()),
                timeout=timeout,
            )
            if reply.status == MGT_RDV_OK:
                mailbox._wake = wake_read
                wake_read = None
            return reply.status, reply.diagnostic
        finally:
            os.close(slot_fd)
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
    ) -> _RdvReply:
        return self._roundtrip(opcode=MGT_RDV_CONTROL, subop=subop, hi=hi, lo=lo, payload=payload, timeout=timeout)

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
    declaration = load_manifest("hades2")
    manifest = declaration.raw
    minimum_macos = declaration.requirements.minimum_macos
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
    call = "return installLuaSlot(slot_fd, wake_fd, hi, lo, producer_pid, output, capacity);"
    bind = source.index(call, installer)
    assert bind < source.index('#include "MailboxRendezvous.h"', installer)
    stubbed = (
        "{\n"
        "        (void)&installLuaSlot;\n"
        "        lua_State *current = NULL;\n"
        "        MGTMailboxSlot *slot = NULL;\n"
        "        if (!readSelf(image_base + LUA_INTERFACE_RVA, &current, sizeof(current)) || current == NULL) {\n"
        "            close(slot_fd);\n"
        "            result = failure(output, capacity, MGT_RDV_WAITING, \"LuaInterface is not yet initialized\");\n"
        "        } else result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);\n"
        "        if (result != 0) {\n"
        "            if (wake_fd >= 0) close(wake_fd);\n"
        "            return result;\n"
        "        }\n"
        "        MailboxLease candidate = { slot, current, hi, lo };\n"
        "        installing = 1;\n"
        "        return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, 0, producer_pid);\n"
        "    }"
    )
    source = source[:bind] + source[bind:].replace(call, stubbed, 1)
    consumer.write_text(source, encoding="utf-8")
    consumer = native / "TimeWarpControl.h"
    source = consumer.read_text(encoding="utf-8")
    resolver = "timeWarpExecutablePath(image_base)"
    assert source.count(resolver) == 1
    source = source.replace(resolver, f"timeWarpExecutablePath(*(uintptr_t *)(image_base + {_EXECUTABLE_HEADER_RVA}))")
    consumer.write_text(source, encoding="utf-8")

    helper = native / "libMGTTimeWarp.dylib"
    native.mkdir(parents=True, exist_ok=True)
    build_process_time_warp(manifest, ROOT / "Native/ProcessTimeWarp", staging, output_dir=helper.parent, **build_args)
    build_libraries(
        manifest, fixture_module, staging, architectures=["arm64"], process_time_warp_helper=helper, **build_args,
    )

    partial_resources = tmp / "partial/Resources"
    partial_native = partial_resources / "Modules/hades2/native"
    partial_helper = partial_native / "libMGTTimeWarp.dylib"
    partial_helper.parent.mkdir(parents=True, exist_ok=True)
    partial_source = tmp / "partial.c"
    partial_source.write_text(_PARTIAL_HELPER, encoding="utf-8")
    subprocess.run([*compile_args, "-dynamiclib", str(partial_source), "-o", str(partial_helper)],
                   check=True, timeout=15)
    build_libraries(
        manifest, fixture_module, staging, architectures=["arm64"], output_dir=partial_native,
        process_time_warp_helper=partial_helper, **build_args,
    )

    game_uuid = UUID(_SUPPORTED_BUILD["uuid"]).bytes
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
            client = _RendezvousClient(
                socket_path,
                proc.pid,
                dylib_uuid_bytes=_slice_uuid_bytes(mailbox_path),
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
import os
import socket
import struct
import sys
import time

magic, version, control_op, waiting = map(int, sys.argv[8:12])
req_struct = struct.Struct("<5I4x2Q16s16s")
resp_struct = struct.Struct("<2Ii3Id16s16s")
payload = bytes.fromhex(sys.argv[7])
message = req_struct.pack(
    magic, version, control_op, 2, len(payload),
    int(sys.argv[5]), int(sys.argv[6]),
    bytes.fromhex(sys.argv[3]), bytes.fromhex(sys.argv[4]),
) + payload
deadline = time.monotonic() + 2
while True:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(1)
        sock.connect(os.fsencode(sys.argv[1]))
        sock.sendall(message)
        raw = bytearray()
        while len(raw) < resp_struct.size:
            chunk = sock.recv(resp_struct.size - len(raw))
            if not chunk:
                raise RuntimeError("short rendezvous response")
            raw.extend(chunk)
    _, _, status, _, _, _, _, _, _ = resp_struct.unpack(raw)
    if status != waiting or time.monotonic() >= deadline:
        break
print(status)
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
            str(MGT_RDV_MAGIC),
            str(MGT_RDV_VERSION),
            str(MGT_RDV_CONTROL),
            str(MGT_RDV_WAITING),
        ],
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
    lease = _MailboxLease(mailbox_path, client.target_pid)
    token = (lease.generation_hi, lease.generation_lo)
    wrong_uuid = bytes([helper_uuid[0] ^ 1]) + helper_uuid[1:]
    try:
        status, diagnostic = client.install_slot(lease)
        assert status == MGT_RDV_OK, diagnostic


        assert control(client, (token[0], token[1] ^ 1), helper_uuid, _SET, 2.5).status == MGT_RDV_UNAUTHORIZED
        refuse_other_producer(client, token, helper_uuid)

        wrong_image = control(client, token, wrong_uuid, _SET, 2.5)
        assert wrong_image.status != MGT_RDV_OK and wrong_image.u32_value == _LOAD_FAILED, wrong_image
        current = control(client, token, helper_uuid, _CURRENT)
        assert current.status == MGT_RDV_OK and current.f64_value == 1.0, current
        check_clocks(proc, 1.0)

        updated = control(client, token, helper_uuid, _SET, 2.5)
        assert updated.status == MGT_RDV_OK and updated.f64_value == 2.5, updated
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
        reset_reply = control(client, token, helper_uuid, _RESET)
        assert reset_reply.status == MGT_RDV_OK and reset_reply.f64_value == 1.0, reset_reply
        check_clocks(proc, 1.0)
        assert not client.ping().tainted
    finally:
        lease.close()
    assert control(client, token, helper_uuid, _SET, 2.5).status == MGT_RDV_UNAUTHORIZED
    return samples_ms


def check_substituted_helper(client, mailbox_path, expected_uuid, substituted_uuid):
    lease = _MailboxLease(mailbox_path, client.target_pid)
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
    lease = _MailboxLease(mailbox_path, client.target_pid)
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
        original_uuid = _slice_uuid_bytes(helper)
        partial_uuid = _slice_uuid_bytes(partial_helper)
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
