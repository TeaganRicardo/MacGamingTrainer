"""Real macOS Rosetta x86_64 Hades I CommandMailbox rendezvous + TimeScale control test."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time
from unittest.mock import patch

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))

from build_module_native import build_libraries  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.command_mailbox import OK  # noqa: E402
from core.mailbox_rendezvous import (  # noqa: E402
    MGT_RDV_OK,
    MGT_RDV_UNAUTHORIZED,
    MailboxRendezvousClient,
    RendezvousMismatchError,
    RendezvousNotSentError,
    parse_uuid_bytes,
    pid_alive,
    slice_uuid_bytes,
)
from core.runtime_recovery import ProcessLifetime  # noqa: E402
from games.hades.client import HadesRuntimeClient  # noqa: E402
from games.hades.config import SUPPORTED_BUILD  # noqa: E402
from games.hades.direct_mailbox import DirectHadesSidecar, _HadesRendezvousTimeWarp  # noqa: E402
from games.hades.mailbox import HadesCommandMailbox  # noqa: E402
from games.hades.recovery import HadesRecoveryJournal, process_identity  # noqa: E402
from games.hades.simulation_time_warp import (  # noqa: E402
    APP_INSTANCE_SYMBOL,
    AUTO_RESET_SYMBOL,
    NO_FIXED_STEP_SYMBOL,
)
from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402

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


# Complete just the functions called to bind an empty mailbox lease. The
# simulated Lua VM has an empty stack, and the protected call succeeds without
# evaluating Lua. Every checked prologue remains identical to the game build.
_LUA_RETURN_STUBS = {
    "gettop": "31c05dc3",
    "settop": "5dc3",
    "checkstack": "10b8010000004883c4085b415e415f5dc3",
    "pushcclosure": "4883c4085b415e415f5dc3",
    "pcallk": "084883c4085b415c415d415e415f31c05dc3",
}
_TIME_SCALE_SET = 2


def _c_bytes(hex_text: str) -> str:
    return ", ".join(f"0x{b:02x}" for b in bytes.fromhex(hex_text))


_HOST_TEMPLATE = """
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/machine.h>
#include <poll.h>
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
    mach_vm_address_t lua_start = (base + 0x2634ULL) & ~((mach_vm_address_t)vm_page_size - 1);
    mach_vm_address_t lua_end = (base + 0x37e8ULL + vm_page_size) & ~((mach_vm_address_t)vm_page_size - 1);
    if (mach_vm_protect(mach_task_self(), lua_start, lua_end - lua_start, FALSE,
                        VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) return 4;
    uintptr_t lua_state[5] = {{0}};
    lua_state[2] = (uintptr_t)lua_state;
    lua_state[4] = (uintptr_t)&lua_state[2];
    *(uintptr_t *)(base + 0x5430a8ULL) = (uintptr_t)lua_state;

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
    // Leave non-clock static data nonzero so a stray read cannot look like a clear flag.
    uintptr_t auto_reset_addr = base + 0x{auto_reset_rva:x}ULL;
    uintptr_t clock_page = auto_reset_addr & ~((uintptr_t)vm_page_size - 1);
    memset((void *)(clock_page - vm_page_size), 0xA5, 2 * vm_page_size);
    *(uintptr_t *)(base + 0x{app_instance_rva:x}ULL) = (uintptr_t)app;
    *(uint8_t *)auto_reset_addr = 0;
    *(uint8_t *)(base + 0x{no_fixed_step_rva:x}ULL) = 0;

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
    fprintf(stdout, "%p %p %p\\n", (void *)app, (void *)auto_reset_addr, (void *)(base + 0x{no_fixed_step_rva:x}ULL));
    fflush(stdout);

    struct pollfd observation = {{ .fd = STDIN_FILENO, .events = POLLIN }};
    for (;;) {{
        UpdateFn fn = *(UpdateFn volatile *)vslot_addr;
        fn(app, 0.016f);
        if (poll(&observation, 1, 0) > 0 && (observation.revents & POLLIN)) {{
            char request;
            if (read(STDIN_FILENO, &request, 1) == 1 && request == 's') {{
                printf("%a\\n", (double)((volatile MockHadesApp *)app)->time_scale);
                fflush(stdout);
            }}
        }}
        usleep(1000);
    }}
}}
"""


class DirectHadesTransportProxy:
    def __init__(self, pid: int, client: MailboxRendezvousClient, mailbox: HadesCommandMailbox):
        self.pid = pid
        self._client = client
        self._mailbox = mailbox
        self.tainted = False
        self.cleanup_pending = False

    def alive(self):
        return pid_alive(self.pid)


def _connected_runtime(directory, client, mailbox):
    def unexpected_legacy_attach():
        raise AssertionError("Disconnect attempted to open a legacy speed path")

    sidecar = DirectHadesSidecar(unexpected_legacy_attach)
    transport = sidecar._transport
    runtime = HadesRuntimeClient(sidecar, recovery=HadesRecoveryJournal(directory / "disconnect.json"))
    # The native fixture has already established this live direct session.
    # No Lua schedule is needed for the public speed or disconnect routes.
    runtime.pid = transport.pid = client.target_pid
    runtime.process_identity = process_identity(client.target_pid)
    assert runtime.process_identity
    transport._lifetime = ProcessLifetime(client.target_pid, runtime.process_identity)
    runtime.connected = sidecar.started = True
    transport._client = client
    transport._mailbox = mailbox
    return runtime


def test_disconnect_after_native_mailbox_lease_closes(directory, client, mailbox, observe_time_scale, *, locally):
    runtime = _connected_runtime(directory, client, mailbox)
    sidecar = runtime.sidecar
    transport = sidecar._transport
    assert runtime.set_game_speed(3.0) == 3.0
    assert observe_time_scale() == 3.0
    if locally:
        mailbox.close()
    else:
        # Retire the target's lease while retaining the local installed handle.
        assert mailbox._call("MGTMailboxClose") == OK

    with (
        patch.object(client, "control", wraps=client.control) as control,
        patch("games.hades.direct_mailbox.command_mailbox_library_path", return_value=mailbox.library_path),
    ):
        result = runtime.disconnect()
    assert observe_time_scale() == 1.0
    assert not result["connected"] and result["gameSpeed"] == 1.0
    assert not runtime.connected and runtime.game_speed_actual == 1.0
    assert transport.pid is None and transport._client is None and transport._mailbox is None
    assert sidecar.terminal and not runtime.recovery.path.exists()
    assert control.call_count == (1 if locally else 2)


def test_disconnect_refuses_reset_lease_after_process_identity_changes(directory, client, mailbox, observe_time_scale):
    runtime = _connected_runtime(directory, client, mailbox)
    assert runtime.set_game_speed(3.0) == 3.0
    mailbox.close()

    with (
        patch.object(client, "control", side_effect=AssertionError("reset reached a replacement process")),
        patch.object(client, "install_slot", wraps=client.install_slot) as install,
        patch("games.hades.direct_mailbox.command_mailbox_library_path", return_value=mailbox.library_path),
        patch("games.hades.direct_mailbox.process_identity", side_effect=[runtime.process_identity, "new-lifetime"]),
    ):
        try:
            runtime.disconnect()
        except AdapterError as error:
            assert error.code == "not_connected", error
        else:
            raise AssertionError("disconnect accepted a changed process lifetime")
    install.assert_called_once()
    assert runtime.sidecar._transport._mailbox is None
    assert observe_time_scale() == 3.0
    runtime.sidecar.close()


def owner_process(directory, socket_path, target_pid, library, mode):
    client = MailboxRendezvousClient(
        socket_path, target_pid,
        dylib_uuid_bytes=slice_uuid_bytes(library, architecture="x86_64"),
        game_uuid_bytes=parse_uuid_bytes(SUPPORTED_BUILD["uuid"]),
    )
    mailbox = HadesCommandMailbox(library, target_pid, alive=lambda: pid_alive(target_pid))
    assert client.install_slot(mailbox) == (MGT_RDV_OK, "")
    runtime = _connected_runtime(directory, client, mailbox)

    def stop_before_durable_receipt(*_args):
        assert runtime.recovery.path.exists()
        print("owner ready", flush=True)
        sys.stdin.read()
        raise AssertionError("owner must be stopped before durable acknowledgement")

    if mode == "unacknowledged":
        with patch.object(runtime.recovery, "confirm", side_effect=stop_before_durable_receipt):
            runtime.set_game_speed(3.0)
    else:
        speed = 4.0 if mode == "replacement" else 3.0
        assert runtime.set_game_speed(speed) == speed
        assert not runtime.recovery.path.exists()
        if mode == "not_sent":
            with patch.object(client, "control", side_effect=RendezvousNotSentError("not published")):
                try:
                    runtime.set_game_speed(4.0)
                except AdapterError as error:
                    assert error.code == "not_connected", error.code
                else:
                    raise AssertionError("unreachable request was reported as applied")
            assert not runtime.recovery.path.exists()
            assert not runtime.sidecar._transport.tainted
        elif mode == "lost":
            original_control = client.control

            def lose_reply(*args, **kwargs):
                reply = original_control(*args, **kwargs)
                assert reply.f64_value == 4.0
                raise TimeoutError("discarded received native result")

            with patch.object(client, "control", side_effect=lose_reply):
                try:
                    runtime.set_game_speed(4.0)
                except AdapterError as error:
                    assert error.code == "outcome_unknown", error.code
                else:
                    raise AssertionError("lost result was reported as applied")
            assert runtime.recovery.path.exists()
            assert runtime.sidecar._transport.tainted
        print("owner ready", flush=True)
        if mode == "retire":
            assert sys.stdin.readline() == "retire\n"
            mailbox.close()  # Release the lease but keep the old process alive.
            print("lease retired", flush=True)
        sys.stdin.read()


def test_clock_owner_exit(host_bin, library, directory, mode, before_exit, after_exit):
    directory.mkdir()
    # A short socket path is required even under a long CI scratch root.
    with tempfile.TemporaryDirectory(prefix="mgt-h1-eof-", dir="/tmp") as short_dir:
        socket_path = Path(short_dir) / "ts.sock"
        target = subprocess.Popen(
            ["arch", "-x86_64", str(host_bin), str(library), str(socket_path)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        owners = []

        def start_owner(owner_dir, owner_mode):
            owner_dir.mkdir()
            owner = subprocess.Popen(
                [sys.executable, __file__, "--speed-owner", str(owner_dir), str(socket_path),
                 str(target.pid), str(library), owner_mode],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                env={**os.environ, "TMPDIR": str(owner_dir)},
            )
            owners.append(owner)
            assert read_fixture_line(
                owner.stdout, deadline=time.monotonic() + 5.0, description=owner_mode + " owner ready"
            ) == "owner ready"
            return owner

        try:
            read_fixture_line(target.stdout, deadline=time.monotonic() + 5.0, description="EOF target ready")
            owner = start_owner(directory / "original", "retire" if mode == "replaced" else mode)

            def observed():
                target.stdin.write("s")
                target.stdin.flush()
                return float.fromhex(read_fixture_line(
                    target.stdout, deadline=time.monotonic() + 2.0, description=mode + " clock readback"
                ))

            assert observed() == before_exit, mode
            if mode == "replaced":
                owner.stdin.write("retire\n")
                owner.stdin.flush()
                assert read_fixture_line(
                    owner.stdout, deadline=time.monotonic() + 2.0, description="old lease retirement"
                ) == "lease retired"
                replacement = start_owner(directory / "replacement", "replacement")
                assert observed() == after_exit and replacement.poll() is None
            owner.kill()  # Never invoke voluntary disconnect or Python close.
            owner.wait(timeout=3.0)
            if after_exit == 1.0:
                deadline = time.monotonic() + 2.0
                while time.monotonic() < deadline and observed() != 1.0:
                    time.sleep(0.01)
                assert observed() == 1.0, mode
            else:
                # Observe across multiple native 50 ms owner-exit checks.
                deadline = time.monotonic() + 0.25
                while time.monotonic() < deadline:
                    assert observed() == after_exit, mode
                    time.sleep(0.01)
        finally:
            for owner in owners:
                if owner.poll() is None:
                    owner.kill()
                    owner.wait(timeout=3.0)
            target.terminate()
            try:
                target.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                target.kill()
                target.wait(timeout=2.0)


if "--speed-owner" in sys.argv:
    directory, socket_path, target, library, mode = sys.argv[2:]
    owner_process(Path(directory), Path(socket_path), int(target), Path(library), mode)
    raise SystemExit(0)


if "--worker" not in sys.argv:
    launch_fixture(
        [sys.executable, str(Path(__file__).resolve()), "--worker"],
        journey="hades_native_time_scale_rendezvous",
        provisional=True,
        check=True,
    )
    raise SystemExit(0)

clang = shutil.which("clang") or subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
manifest = json.loads((ROOT / "Modules/hades/module.json").read_text(encoding="utf-8"))
minimum_macos = manifest["frontend"]["minimumMacOS"]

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
        minimum_macos=minimum_macos,
        output_dir=native_out,
    )
    dylib_path = native_out / "libMGTHadesCommandMailbox.dylib"
    stub_writes = "\n".join(
        f'    {{ static const uint8_t b_{name}[] = {{ {_c_bytes(hex_bytes + _LUA_RETURN_STUBS.get(name, ""))} }}; '
        f'memcpy((void *)(base + 0x{rva:x}ULL), b_{name}, sizeof(b_{name})); }}'
        for name, rva, hex_bytes in _LUA_STUBS
    )
    game_uuid_raw = parse_uuid_bytes(SUPPORTED_BUILD["uuid"])
    host_c = tmp / "h1_ts_host.c"
    host_bin = tmp / "h1_ts_host"
    # Model the supported game image from the same symbol map used by the
    # legacy speed controller, independently of the native C consumer.
    symbol_map = ROOT / "Modules/hades/backend/symbols.json"
    symbols = json.loads(symbol_map.read_text(encoding="utf-8"))["symbols"]
    host_c.write_text(
        _HOST_TEMPLATE.format(
            app_instance_rva=symbols[APP_INSTANCE_SYMBOL]["rva"],
            auto_reset_rva=symbols[AUTO_RESET_SYMBOL]["rva"],
            no_fixed_step_rva=symbols[NO_FIXED_STEP_SYMBOL]["rva"],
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
            f"-mmacosx-version-min={minimum_macos}",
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
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        read_fixture_line(proc.stdout, deadline=time.monotonic() + 5.0, description="Hades TimeScale fixture readiness")
        assert sock_path.is_socket()

        def observe_time_scale():
            proc.stdin.write("s")
            proc.stdin.flush()
            observed = read_fixture_line(
                proc.stdout,
                deadline=time.monotonic() + 3.0,
                description="Hades TimeScale fixture readback",
            )
            return float.fromhex(observed)

        dylib_uuid = slice_uuid_bytes(dylib_path, architecture="x86_64")
        client = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=dylib_uuid,
            game_uuid_bytes=game_uuid_raw,
        )

        def set_native(hi=0, lo=0):
            return client.control(_TIME_SCALE_SET, struct.pack("<f", 4.0), hi=hi, lo=lo)

        assert set_native().status == MGT_RDV_UNAUTHORIZED, "control admitted without an active lease"
        mailbox = HadesCommandMailbox(dylib_path, proc.pid, alive=lambda: proc.poll() is None)
        assert client.install_slot(mailbox) == (MGT_RDV_OK, "")
        hi, lo = mailbox.generation_hi, mailbox.generation_lo
        mismatch = MailboxRendezvousClient(
            sock_path,
            proc.pid,
            dylib_uuid_bytes=bytes(16),
            game_uuid_bytes=game_uuid_raw,
        )
        try:
            mismatch.control(_TIME_SCALE_SET, struct.pack("<f", 4.0), hi=hi, lo=lo)
        except RendezvousMismatchError:
            pass
        else:
            raise AssertionError("control endpoint accepted a mismatched CommandMailbox UUID")

        assert set_native(hi ^ 1, lo).status == MGT_RDV_UNAUTHORIZED, "control admitted with wrong high token half"
        assert set_native(hi, lo ^ 1).status == MGT_RDV_UNAUTHORIZED, "control admitted with wrong low token half"

        script = """
import struct
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from core.mailbox_rendezvous import MailboxRendezvousClient
_, _, socket, target, helper, game, hi, lo, operation = sys.argv
client = MailboxRendezvousClient(
    Path(socket), int(target), dylib_uuid_bytes=bytes.fromhex(helper), game_uuid_bytes=bytes.fromhex(game)
)
print(client.control(
    int(operation), struct.pack("<f", 4.0), hi=int(hi), lo=int(lo)
).status)
"""
        foreign_status = subprocess.check_output(
            [
                sys.executable,
                "-c",
                script,
                str(ROOT / "Backend"),
                str(sock_path),
                str(proc.pid),
                dylib_uuid.hex(),
                game_uuid_raw.hex(),
                str(hi),
                str(lo),
                str(_TIME_SCALE_SET),
            ],
            timeout=5,
            text=True,
        )
        assert int(foreign_status) == MGT_RDV_UNAUTHORIZED, "control admitted from a same-UID non-owner"

        # Disconnect must also succeed before the first speed command.
        runtime = _connected_runtime(tmp, client, mailbox)
        try:
            result = runtime.disconnect()
        except AdapterError as error:
            raise AssertionError(f"{error.code}: {error.diagnostic}") from error
        assert not result["connected"] and result["gameSpeed"] == 1.0
        assert observe_time_scale() == 1.0

        mailbox = HadesCommandMailbox(dylib_path, proc.pid, alive=lambda: proc.poll() is None)
        assert client.install_slot(mailbox) == (MGT_RDV_OK, "")

        # An ordinary live-lease disconnect restores the fixture's clock.
        runtime = _connected_runtime(tmp, client, mailbox)
        assert runtime.set_game_speed(3.0) == 3.0
        assert observe_time_scale() == 3.0
        result = runtime.disconnect()
        assert not result["connected"] and result["gameSpeed"] == 1.0
        assert observe_time_scale() == 1.0
        mailbox = HadesCommandMailbox(dylib_path, proc.pid, alive=lambda: proc.poll() is None)
        assert client.install_slot(mailbox) == (MGT_RDV_OK, "")
        hi, lo = mailbox.generation_hi, mailbox.generation_lo
        proxy = DirectHadesTransportProxy(proc.pid, client, mailbox)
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

        # A tainted Backend refuses direct reads before making a request.
        assert abs(tw.set_speed(3.0) - 3.0) < 1e-6
        proxy.tainted = True
        try:
            tw.current_speed()
        except AdapterError as exc:
            assert exc.code == "restart_required"
        else:
            raise AssertionError("tainted current_speed did not refuse")
        proxy.tainted = False
        samples_ms = []
        for i in range(100):
            requested = 3.0 if i % 2 else 2.0
            started = time.perf_counter()
            assert tw.set_speed(requested) == requested
            samples_ms.append((time.perf_counter() - started) * 1000)
        samples_ms.sort()
        print(
            f"Hades I Rosetta stand-in TimeScale set (n={len(samples_ms)}) "
            f"median={statistics.median(samples_ms):.3f} ms p95={samples_ms[94]:.3f} ms"
        )
        assert tw.reset() == 1.0
        test_disconnect_after_native_mailbox_lease_closes(tmp, client, mailbox, observe_time_scale, locally=True)
        assert set_native(hi, lo).status == MGT_RDV_UNAUTHORIZED, "control admitted after lease closure"

        replacement = HadesCommandMailbox(mailbox.library_path, proc.pid, alive=proxy.alive)
        try:
            status, diagnostic = client.install_slot(replacement)
            assert status == MGT_RDV_OK, diagnostic
            test_disconnect_after_native_mailbox_lease_closes(
                tmp, client, replacement, observe_time_scale, locally=False
            )
        finally:
            replacement.close()

        replacement = HadesCommandMailbox(mailbox.library_path, proc.pid, alive=proxy.alive)
        try:
            status, diagnostic = client.install_slot(replacement)
            assert status == MGT_RDV_OK, diagnostic
            test_disconnect_refuses_reset_lease_after_process_identity_changes(
                tmp, client, replacement, observe_time_scale
            )
        finally:
            replacement.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2.0)
        shutil.rmtree(rdv_dir, ignore_errors=True)

    for mode, before_exit, after_exit in (
        ("confirmed", 3.0, 1.0),
        ("not_sent", 3.0, 1.0),
        ("replaced", 3.0, 4.0),
        ("unacknowledged", 3.0, 3.0),
        ("lost", 4.0, 4.0),
    ):
        test_clock_owner_exit(host_bin, dylib_path, tmp / mode, mode, before_exit, after_exit)

print("hades_rendezvous_time_scale_macos_ok")
