# mgt-test: macos
"""Real macOS universal (arm64 + x86_64) build & Rosetta 2 cross-arch mailbox test."""
import ctypes
import json
import mmap
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))

from build_module_native import build_libraries  # noqa: E402
from macho_uuid import CPU_TYPE_ARM64, CPU_TYPE_X86_64, macho_slice_uuid  # noqa: E402
from macos_fixture_policy import read_fixture_line  # noqa: E402

_PROTOCOL = (ROOT / "Native/CommandMailbox/MailboxProtocol.h").read_text(encoding="utf-8")
_MAILBOX_VALUES = {name: int(value) for name, value in re.findall(r"\bMGT_MAILBOX_(\w+) = (-?\d+)\b", _PROTOCOL)}
_MAILBOX_ABI = int(re.search(r"#define MGT_MAILBOX_ABI (\d+)u", _PROTOCOL).group(1))
_RESULT_CAPACITY = int(re.search(r"#define MGT_MAILBOX_RESULT_CAPACITY UINT32_C\((\d+)\)", _PROTOCOL).group(1))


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


class _RosettaMailbox:
    def __init__(self, library_path: Path, target_pid: int, *, alive):
        self._alive = alive
        self._lib = ctypes.CDLL(str(library_path))
        ptr, u64, u32, size = ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_size_t
        for name, argtypes, restype in (
            ("MGTMailboxABI", [], u32),
            ("MGTMailboxSize", [], size),
            ("MGTMailboxInit", [ptr, size, u64, u64, u32, u32], ctypes.c_int),
            ("MGTMailboxSubmit", [ptr, u64, u64, u64, ptr, size], ctypes.c_int),
            ("MGTMailboxRead", [ptr, u64, u64, u64, ctypes.POINTER(_Receipt), ptr, size], ctypes.c_int),
            ("MGTMailboxAck", [ptr, u64, u64, u64], ctypes.c_int),
            ("MGTMailboxClose", [ptr, u64, u64], ctypes.c_int),
        ):
            fn = getattr(self._lib, name)
            fn.argtypes, fn.restype = argtypes, restype
        assert self._lib.MGTMailboxABI() == _MAILBOX_ABI
        slot_size = self._lib.MGTMailboxSize()
        fd, raw_path = tempfile.mkstemp(prefix="mgt-h1-rmb-", dir="/tmp")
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
        assert status == _MAILBOX_VALUES["OK"], status
        self._sequence = 0

    def execute(self, source: str, *, timeout_seconds: float = 5.0) -> str:
        self._sequence += 1
        payload = source.encode("utf-8")
        src_buf = ctypes.create_string_buffer(payload, len(payload))
        status = self._lib.MGTMailboxSubmit(
            self._base, self.generation_hi, self.generation_lo, self._sequence, src_buf, len(payload)
        )
        assert status == _MAILBOX_VALUES["OK"], status
        receipt = _Receipt()
        out_buf = ctypes.create_string_buffer(_RESULT_CAPACITY)
        deadline = time.monotonic() + timeout_seconds
        while True:
            status = self._lib.MGTMailboxRead(
                self._base, self.generation_hi, self.generation_lo, self._sequence,
                ctypes.byref(receipt), out_buf, len(out_buf),
            )
            if status == _MAILBOX_VALUES["OK"]:
                assert receipt.outcome == _MAILBOX_VALUES["SUCCESS"], receipt.outcome
                return out_buf.raw[: receipt.length].decode("utf-8")
            assert status in (_MAILBOX_VALUES["EMPTY"], _MAILBOX_VALUES["BUSY"]), status
            assert self._alive(), "Rosetta host exited before completing mailbox request"
            assert time.monotonic() < deadline, "Timed out waiting for Rosetta mailbox response"
            time.sleep(0.001)

    def acknowledge(self) -> None:
        status = self._lib.MGTMailboxAck(self._base, self.generation_hi, self.generation_lo, self._sequence)
        assert status == _MAILBOX_VALUES["OK"], status

    def diagnostics(self) -> dict[str, int]:
        return {
            "heartbeatCount": ctypes.c_uint64.from_address(self._base + 56).value,
            "completedCount": ctypes.c_uint64.from_address(self._base + 80).value,
        }

    def close(self) -> None:
        status = self._lib.MGTMailboxClose(self._base, self.generation_hi, self.generation_lo)
        assert status == _MAILBOX_VALUES["OK"], status
        del self._view
        self._mapping.close()
        self.path.unlink(missing_ok=True)

clang = shutil.which("clang") or subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
clangxx = shutil.which("clang++") or subprocess.check_output(["xcrun", "--find", "clang++"], text=True).strip()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
manifest = json.loads((ROOT / "Modules/hades/module.json").read_text(encoding="utf-8"))
minimum_macos = manifest["buildRequirements"]["minimumMacOS"]

with tempfile.TemporaryDirectory(prefix="mgt-hades-rosetta-mailbox-") as temporary:
    tmp = Path(temporary)
    staging = tmp / "staging"
    out_dir = tmp / "out"
    staging.mkdir()
    build_libraries(
        manifest,
        ROOT / "Modules/hades",
        staging,
        clang=clang,
        sdk=sdk,
        architectures=["arm64", "x86_64"],
        minimum_macos=minimum_macos,
        output_dir=out_dir,
    )
    dylib_path = out_dir / "libMGTHadesCommandMailbox.dylib"
    assert dylib_path.is_file()
    subprocess.run(["codesign", "--verify", "--strict", str(dylib_path)], check=True)
    subprocess.run(["xcrun", "lipo", str(dylib_path), "-verify_arch", "arm64"], check=True)
    subprocess.run(["xcrun", "lipo", str(dylib_path), "-verify_arch", "x86_64"], check=True)

    dwarfdump = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", str(dylib_path)], text=True)
    expected_x86_uuid = None
    expected_arm_uuid = None
    for line in dwarfdump.splitlines():
        if "(x86_64)" in line:
            expected_x86_uuid = line.split()[1].replace("-", "").upper()
        elif "(arm64)" in line:
            expected_arm_uuid = line.split()[1].replace("-", "").upper()
    assert expected_x86_uuid and expected_arm_uuid and expected_x86_uuid != expected_arm_uuid
    assert macho_slice_uuid(dylib_path, target_cputype=CPU_TYPE_X86_64, dashed=False) == expected_x86_uuid
    assert macho_slice_uuid(dylib_path, target_cputype=CPU_TYPE_ARM64, dashed=False) == expected_arm_uuid

    # Build an x86_64 host binary simulating Hades's writable __DATA C++ vtable +
    # background allocation thread, dlopen'ing the real universal dylib under Rosetta 2.
    host_cpp = tmp / "rosetta_host.cpp"
    host_bin = tmp / "rosetta_host"
    host_cpp.write_text(
        '#include <atomic>\n'
        '#include <cstdio>\n'
        '#include <cstdlib>\n'
        '#include <cstring>\n'
        '#include <dlfcn.h>\n'
        '#include <fcntl.h>\n'
        '#include <mach/mach.h>\n'
        '#include <mach/mach_vm.h>\n'
        '#include <pthread.h>\n'
        '#include <sys/mman.h>\n'
        '#include <unistd.h>\n'
        '#include "MailboxProtocol.h"\n'
        '\n'
        'struct MockHadesApp {\n'
        '    virtual void Init() {}\n'
        '    virtual void Update(float dt) { ticks += (dt > 0.0f ? 1 : 0); }\n'
        '    virtual ~MockHadesApp() = default;\n'
        '    uint64_t ticks = 0;\n'
        '};\n'
        '\n'
        'static MGTMailboxSlot *g_slot = nullptr;\n'
        'static uint64_t g_hi = 0, g_lo = 0;\n'
        'typedef void (*UpdateFn)(MockHadesApp *, float);\n'
        'static UpdateFn g_orig_update = nullptr;\n'
        'static std::atomic<bool> g_stop{false};\n'
        '\n'
        'static void *bg_allocator(void *) {\n'
        '    while (!g_stop.load(std::memory_order_relaxed)) {\n'
        '        void *p = std::malloc(256);\n'
        '        std::memset(p, 0xA5, 256);\n'
        '        std::free(p);\n'
        '    }\n'
        '    return nullptr;\n'
        '}\n'
        '\n'
        'static void hooked_update(MockHadesApp *self, float dt) {\n'
        '    mgt_mailbox_tick(g_slot, mgt_mailbox_monotonic_ns());\n'
        '    MGTMailboxRequest req;\n'
        '    if (mgt_mailbox_claim(g_slot, g_hi, g_lo, &req) == MGT_MAILBOX_OK) {\n'
        '        char buf[128];\n'
        '        int len = std::snprintf(buf, sizeof(buf), "{\\"seq\\":%llu,\\"len\\":%zu}",\n'
        '                                (unsigned long long)req.sequence, req.length);\n'
        '        mgt_mailbox_complete(g_slot, g_hi, g_lo, req.sequence,\n'
        '                             MGT_MAILBOX_SUCCESS, 0, buf, (size_t)len, 1000);\n'
        '    }\n'
        '    g_orig_update(self, dt);\n'
        '}\n'
        '\n'
        'int main(int argc, char **argv) {\n'
        '    if (argc < 5) return 2;\n'
        '    void *lib = dlopen(argv[1], RTLD_NOW);\n'
        '    if (!lib) { std::fprintf(stderr, "dlopen: %s\\n", dlerror()); return 3; }\n'
        '    auto abi_fn = (uint32_t(*)())dlsym(lib, "MGTMailboxABI");\n'
        '    auto inst_fn = dlsym(lib, "MGTCommandMailboxInstall");\n'
        '    if (!abi_fn || abi_fn() != MGT_MAILBOX_ABI || !inst_fn) return 4;\n'
        '    g_hi = std::strtoull(argv[3], nullptr, 16);\n'
        '    g_lo = std::strtoull(argv[4], nullptr, 16);\n'
        '    int fd = open(argv[2], O_RDWR | O_NOFOLLOW | O_CLOEXEC);\n'
        '    if (fd < 0) return 5;\n'
        '    g_slot = (MGTMailboxSlot *)mmap(nullptr, sizeof(MGTMailboxSlot),\n'
        '                                     PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);\n'
        '    close(fd);\n'
        '    if (g_slot == MAP_FAILED) return 6;\n'
        '    MockHadesApp app;\n'
        '    uintptr_t **vptr = *(uintptr_t ***)&app;\n'
        '    g_orig_update = (UpdateFn)vptr[1];\n'
        '    mach_vm_address_t page = ((uintptr_t)&vptr[1]) & ~((mach_vm_address_t)vm_page_size - 1);\n'
        '    mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_WRITE);\n'
        '    atomic_thread_fence(memory_order_seq_cst);\n'
        '    *((uintptr_t *)&vptr[1]) = (uintptr_t)hooked_update;\n'
        '    pthread_t th;\n'
        '    pthread_create(&th, nullptr, bg_allocator, nullptr);\n'
        '    std::puts("READY");\n'
        '    std::fflush(stdout);\n'
        '    MockHadesApp *volatile papp = &app;\n'
        '    while ((mgt_mailbox_flags(g_slot) & MGT_MAILBOX_CLOSED_FLAG) == 0) {\n'
        '        papp->Update(0.016f);\n'
        '        usleep(500);\n'
        '    }\n'
        '    g_stop.store(true, std::memory_order_relaxed);\n'
        '    pthread_join(th, nullptr);\n'
        '    munmap(g_slot, sizeof(MGTMailboxSlot));\n'
        '    return 0;\n'
        '}\n',
        encoding="utf-8",
    )
    subprocess.run([
        clangxx, "-std=c++17", "-arch", "x86_64", "-isysroot", sdk,
        f"-mmacosx-version-min={minimum_macos}", "-Wall", "-Wextra", "-Werror",
        "-I", str(ROOT / "Modules/hades/native"), "-I", str(ROOT / "Native/CommandMailbox"),
        str(host_cpp), "-lpthread", "-o", str(host_bin),
    ], check=True)
    subprocess.run(["xcrun", "lipo", str(host_bin), "-verify_arch", "x86_64"], check=True)

    # Exec preserves the child's PID while we initialize its shared slot.
    proc = subprocess.Popen(
        [
            "arch", "-x86_64", "/bin/sh", "-c",
            'IFS= read -r dylib && IFS= read -r slot && IFS= read -r hi && IFS= read -r lo && '
            'exec "$1" "$dylib" "$slot" "$hi" "$lo"',
            "mailbox-fixture", str(host_bin),
        ],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        mb = _RosettaMailbox(dylib_path, proc.pid, alive=lambda: proc.poll() is None)
        with proc.stdin as arguments:
            arguments.write(f"{dylib_path}\n{mb.path}\n{mb.generation_hi:x}\n{mb.generation_lo:x}\n")
        ready_line = read_fixture_line(
            proc.stdout, deadline=time.monotonic() + 5.0, description="Rosetta mailbox readiness",
        ).strip()
        assert ready_line == "READY", f"Unexpected Rosetta mailbox readiness: {ready_line!r}"
        for index in range(1, 201):
            reply = json.loads(mb.execute(f"return {index}", timeout_seconds=5.0))
            mb.acknowledge()
            assert reply["seq"] == index, reply
        snap = mb.diagnostics()
        assert snap["heartbeatCount"] > 0 and snap["completedCount"] == 200, snap
        mb.close()
        rc = proc.wait(timeout=5)
        assert rc == 0, f"Rosetta host exited with {rc}: {proc.stderr.read()}"
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)

print("hades_rosetta_mailbox_macos_ok")
