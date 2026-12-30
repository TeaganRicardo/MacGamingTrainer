# mgt-test: macos
"""Qualify Hades II Direct arm64 Mach attach and safe-point hook install (#1488 First Step)."""

from __future__ import annotations

from hades2_test_resources import localization_files
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import statistics
import struct
import subprocess
import sys
import tempfile
import time
from typing import Any
from uuid import UUID


ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = Path(__file__).resolve().parent / "fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from fixture_worker_build import build_fixture_worker  # noqa: E402
from build_module_native import build_libraries, build_process_time_warp  # noqa: E402
from module_support import load_manifest  # noqa: E402
from macho_uuid import macho_slice_uuid  # noqa: E402
from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402


_RDV_PROTOCOL = (ROOT / "Native/CommandMailbox/MailboxRendezvousProtocol.h").read_text(encoding="utf-8")


def _rdv_int(name: str) -> int:
    match = re.search(rf"\b{name}\s*(?:=\s*(-?\d+)|UINT32_C\((0x[0-9a-fA-F]+|\d+)\)|\s+(\d+)u\b)", _RDV_PROTOCOL)
    assert match, f"{name} is not declared in MailboxRendezvousProtocol.h"
    return int(next(group for group in match.groups() if group is not None), 0)


RDV_MAGIC = _rdv_int("MGT_RDV_MAGIC")
RDV_VERSION = _rdv_int("MGT_RDV_VERSION")
RDV_PING = _rdv_int("MGT_RDV_PING")
RDV_OK = _rdv_int("MGT_RDV_OK")
RDV_READY = 1 << int(re.search(r"\bMGT_RDV_RESP_READY\s*=\s*1u\s*<<\s*(\d+)", _RDV_PROTOCOL).group(1))
RDV_TAINTED = 1 << int(re.search(r"\bMGT_RDV_RESP_TAINTED\s*=\s*1u\s*<<\s*(\d+)", _RDV_PROTOCOL).group(1))
RDV_REQUEST = struct.Struct("<6I2Q16s16s")
RDV_RESPONSE = struct.Struct("<2Ii3Id16s16s")


def _recv_exact(sock: socket.socket, count: int) -> bytes:
    chunks = bytearray()
    while len(chunks) < count:
        chunk = sock.recv(count - len(chunks))
        if not chunk:
            raise AssertionError(f"Short rendezvous read: expected {count} bytes, got {len(chunks)}")
        chunks.extend(chunk)
    return bytes(chunks)


def _assert_ping_ready(
    sock_path: Path,
    target_pid: int,
    *,
    dylib_uuid_bytes: bytes,
    game_uuid_bytes: bytes,
    timeout: float = 1.0,
) -> None:
    request = RDV_REQUEST.pack(RDV_MAGIC, RDV_VERSION, RDV_PING, 0, 0, 0, 0, 0, dylib_uuid_bytes, game_uuid_bytes)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        sock.connect(os.fsencode(sock_path))
        peer_pid = sock.getsockopt(0, 2)  # SOL_LOCAL, LOCAL_PEERPID
        assert peer_pid == target_pid, f"Unexpected rendezvous peer PID {peer_pid} != {target_pid}"
        sock.sendall(request)
        raw = _recv_exact(sock, RDV_RESPONSE.size)
        magic, version, status, flags, u32_value, diag_len, _f64, resp_dylib, resp_game = RDV_RESPONSE.unpack(raw)
        if diag_len:
            _recv_exact(sock, diag_len)
    assert (magic, version, status) == (RDV_MAGIC, RDV_VERSION, RDV_OK), (magic, version, status)
    assert (resp_dylib, resp_game) == (dylib_uuid_bytes, game_uuid_bytes)
    assert u32_value == target_pid, (u32_value, target_pid)
    assert (flags & RDV_READY) and not (flags & RDV_TAINTED), flags

EXPECTED_APP_UPDATE_PROLOGUE = "eb2bb86de923016dfc6f02a9fa6703a9"
MH_EXECUTE = 2
# The prepared game's signature: what Hades II ships with plus what Prepare adds
# (backend/preparation.py). Page enforcement, and so whether the hook can be
# installed at all, depends on allow-unsigned-executable-memory.
PREPARED_ENTITLEMENTS = frozenset(
    {
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.allow-unsigned-executable-memory",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.get-task-allow",
    }
)
KILL_TRIALS = 24
CLEAN_STATE = {"pid": None, "pendingResumePid": None, "cleanupPending": False, "tainted": False}


def _tool(name: str) -> str:
    return shutil.which(name) or subprocess.check_output(["xcrun", "--find", name], text=True).strip()


def _sdk() -> str:
    return subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()


def _nm_rva(binary: Path, symbol: str) -> int:
    listing = subprocess.check_output(["nm", str(binary)], text=True)
    for line in listing.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[-1] == symbol:
            return int(parts[0], 16) - 0x100000000
    raise AssertionError(f"Missing symbol {symbol} in {binary}")


def _process_identity(pid: int) -> str:
    started = subprocess.check_output(
        ["ps", "-o", "lstart=", "-p", str(pid)],
        text=True,
        env=dict(os.environ, TZ="UTC", LC_ALL="C"),
    ).strip()
    return "ps-utc-v1:" + " ".join(started.split())


def _entitlements(binary: Path) -> dict[str, Any]:
    result = subprocess.run(
        ["/usr/bin/codesign", "-d", "--entitlements", ":-", str(binary)],
        capture_output=True,
        check=False,
    )
    combined = result.stdout + result.stderr
    start = combined.find(b"<?xml")
    end = combined.find(b"</plist>", start)
    if start < 0 or end < 0:
        return {}
    loaded = plistlib.loads(combined[start : end + len(b"</plist>")])
    return dict(loaded) if isinstance(loaded, dict) else {}


def _sign_target(binary: Path, entitlements: frozenset[str]) -> None:
    plist = binary.with_suffix(".entitlements.plist")
    plist.write_bytes(plistlib.dumps(dict.fromkeys(sorted(entitlements), True)))
    command = ["codesign", "--force", "--sign", "-", "--timestamp=none", "--options", "runtime"]
    subprocess.run([*command, "--entitlements", str(plist), str(binary)], check=True, capture_output=True)
    subprocess.run(["codesign", "--verify", "--strict", str(binary)], check=True, capture_output=True)
    assert set(_entitlements(binary)) == entitlements


def _developer_mode_enabled() -> bool:
    result = subprocess.run(["/usr/sbin/DevToolsSecurity", "-status"], capture_output=True, text=True, check=False)
    return "enabled" in (result.stdout + result.stderr).lower()


def _compile_query_dylib(
    clang: str,
    sdk: str,
    minimum_macos: str,
    output: Path,
    *,
    export_installer: bool = True,
    salt: str = "v1",
) -> None:
    src = output.with_suffix(".c")
    if export_installer:
        body = (FIXTURES / "direct_query.c").read_text(encoding="utf-8")
    else:
        body = """
#include <stdio.h>
__attribute__((destructor)) static void unloaded(void) {
    FILE *log = fopen("query-unloaded", "a");
    if (log) { fputc('x', log); fclose(log); }
}
"""
    src.write_text(f'{body}\nconst char *mgt_query_salt(void) {{ return "{salt}"; }}\n', encoding="utf-8")
    subprocess.run(
        [
            clang,
            "-dynamiclib",
            "-isysroot",
            sdk,
            "-arch",
            "arm64",
            f"-mmacosx-version-min={minimum_macos}",
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-fvisibility=hidden",
            str(src),
            "-o",
            str(output),
        ],
        check=True,
    )
    subprocess.run(
        ["codesign", "--force", "--sign", "-", "--timestamp=none", str(output)], check=True, capture_output=True
    )


def _compile_mailbox_dylib(
    clang: str,
    sdk: str,
    minimum_macos: str,
    output: Path,
    *,
    app_update_rva: int,
    lua_rva: int,
    uuid_bytes_c: str,
    temp_inc: Path,
    description: str = "OwnedHades2",
) -> None:
    subprocess.run(
        [
            clang,
            "-dynamiclib",
            "-isysroot",
            sdk,
            "-arch",
            "arm64",
            f"-mmacosx-version-min={minimum_macos}",
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-Os",
            "-fvisibility=hidden",
            "-DMGT_HADES2_DIRECT_FIXTURE=1",
            f"-DAPP_UPDATE_RVA=((uintptr_t)UINT64_C(0x{app_update_rva:x}))",
            f"-DLUA_INTERFACE_RVA=((uintptr_t)UINT64_C(0x{lua_rva:x}))",
            f"-DMGT_SUPPORTED_GAME_UUID_BYTES={uuid_bytes_c}",
            f'-DMGT_SUPPORTED_GAME_DESCRIPTION="{description}"',
            f"-I{ROOT / 'Native/CommandMailbox'}",
            f"-I{temp_inc}",
            str(MODULE / "native/CommandMailbox.c"),
            "-o",
            str(output),
        ],
        check=True,
    )
    subprocess.run(
        ["codesign", "--force", "--sign", "-", "--timestamp=none", str(output)], check=True, capture_output=True
    )


def _prepare(root: Path) -> dict[str, Any]:
    clang = _tool("clang")
    sdk = _sdk()
    declaration = load_manifest("hades2")
    manifest = declaration.raw
    minimum_macos = declaration.requirements.minimum_macos

    target_bin = root / "Hades2DirectFixture"
    subprocess.run(
        [
            clang,
            "-isysroot",
            sdk,
            "-arch",
            "arm64",
            f"-mmacosx-version-min={minimum_macos}",
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            str(FIXTURES / "direct_target.c"),
            "-lpthread",
            "-o",
            str(target_bin),
        ],
        check=True,
    )
    variants = {}
    for name, missing in (
        ("unprepared", "com.apple.security.get-task-allow"),
        ("enforced", "com.apple.security.cs.allow-unsigned-executable-memory"),
    ):
        variants[name] = root / f"Hades2Direct-{name}"
        shutil.copy2(target_bin, variants[name])
        _sign_target(variants[name], PREPARED_ENTITLEMENTS - {missing})
    _sign_target(target_bin, PREPARED_ENTITLEMENTS)

    app_update_rva = _nm_rva(target_bin, "__ZN3sgg3App6UpdateEf")
    lua_rva = _nm_rva(target_bin, "_g_lua_interface")
    symbol_rva = _nm_rva(target_bin, "_mgt_fixture_symbol")
    binary_bytes = target_bin.read_bytes()
    actual_prologue = binary_bytes[app_update_rva : app_update_rva + 16].hex()
    assert actual_prologue == EXPECTED_APP_UPDATE_PROLOGUE, f"Unexpected App::Update prologue: {actual_prologue}"
    symbol_prefix = binary_bytes[symbol_rva : symbol_rva + 16].hex()

    target_uuid = macho_slice_uuid(target_bin, architecture="arm64", require_filetype=MH_EXECUTE, dashed=True)
    uuid_bytes_c = ", ".join(f"0x{b:02x}" for b in UUID(target_uuid).bytes)

    native_dir = root / "native"
    native_dir.mkdir()
    query_dylib = native_dir / "libMGTNativeEffectQuery.dylib"
    _compile_query_dylib(clang, sdk, minimum_macos, query_dylib, export_installer=True, salt="v1")

    temp_inc = root / "inc"
    temp_inc.mkdir()
    (temp_inc / "ProcessTimeWarpIdentity.h").write_text(
        "#define MGT_PROCESS_TIME_WARP_UUID_BYTES "
        "0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, "
        "0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10\n",
        encoding="ascii",
    )

    mailbox_dylib = native_dir / "libMGTCommandMailbox.dylib"
    _compile_mailbox_dylib(
        clang,
        sdk,
        minimum_macos,
        mailbox_dylib,
        app_update_rva=app_update_rva,
        lua_rva=lua_rva,
        uuid_bytes_c=uuid_bytes_c,
        temp_inc=temp_inc,
    )

    backend_dir = root / "backend"
    backend_dir.mkdir()
    (backend_dir / "symbols.json").write_text(
        json.dumps({"symbols": {"_mgt_fixture_symbol": {"rva": symbol_rva, "prefix": symbol_prefix}}}),
        encoding="utf-8",
    )

    manifest["supportedBuild"]["uuid"] = target_uuid
    manifest_path = root / "module.json"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    for table in localization_files(MODULE):
        shutil.copyfile(table, root / table.name)

    unsigned_worker = root / "hades2-worker-unsigned"
    signed_worker = root / "hades2-worker-signed"
    build_fixture_worker(ROOT, "hades2", unsigned_worker, optimize=False)
    shutil.copy2(unsigned_worker, signed_worker)
    subprocess.run(
        [
            "codesign",
            "--force",
            "--sign",
            "-",
            "--timestamp=none",
            "--entitlements",
            str(MODULE / "signing/trainer-entitlements.plist"),
            str(signed_worker),
        ],
        check=True,
        capture_output=True,
    )
    assert _entitlements(signed_worker).get("com.apple.security.cs.debugger") is True

    # Confirm the production CommandMailbox.c still compiles cleanly with real build_libraries.
    prod_stage = root / "prod-stage"
    prod_stage2 = root / "prod-stage2"
    prod_tw = root / "prod-tw"
    prod_out = root / "prod-out"
    for directory in (prod_stage, prod_stage2, prod_tw, prod_out):
        directory.mkdir()
    prod_manifest = json.loads((MODULE / "module.json").read_text(encoding="utf-8"))
    assert build_process_time_warp(
        {"buildRequirements": {"processTimeWarp": True}, "modules": [prod_manifest]},
        ROOT / "Native/ProcessTimeWarp",
        prod_stage,
        output_dir=prod_tw,
        clang=clang,
        sdk=sdk,
        minimum_macos=minimum_macos,
        defer_signing=False,
    )
    build_libraries(
        prod_manifest,
        MODULE,
        prod_stage2,
        clang=clang,
        sdk=sdk,
        architectures=["arm64"],
        minimum_macos=minimum_macos,
        output_dir=prod_out,
        defer_signing=False,
        process_time_warp_helper=prod_tw / "libMGTTimeWarp.dylib",
    )
    prod_exports = subprocess.check_output(["nm", "-gU", str(prod_out / "libMGTCommandMailbox.dylib")], text=True)
    assert "_MGTCommandMailboxDirectEntry" in prod_exports, prod_exports

    return {
        "target": str(target_bin),
        "unprepared_target": str(variants["unprepared"]),
        "enforced_target": str(variants["enforced"]),
        "manifest": str(manifest_path),
        "signed_worker": str(signed_worker),
        "unsigned_worker": str(unsigned_worker),
        "mailbox_dylib": str(mailbox_dylib),
        "query_dylib": str(query_dylib),
        "target_uuid": target_uuid,
        "minimum_macos": minimum_macos,
        "app_update_rva": app_update_rva,
        "lua_rva": lua_rva,
        "uuid_bytes_c": uuid_bytes_c,
        "temp_inc": str(temp_inc),
    }


class TargetRun:
    def __init__(self, target: Path, workdir: Path) -> None:
        self.target = target
        self.workdir = workdir
        self.proc: subprocess.Popen[bytes] | None = None

    def __enter__(self) -> TargetRun:
        self.workdir.mkdir(parents=True, exist_ok=True)
        self.proc = subprocess.Popen(
            [str(self.target)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(self.workdir),
            bufsize=0,
        )
        assert self.proc.stdout is not None
        line = read_fixture_line(self.proc.stdout, deadline=time.monotonic() + 5.0, description="direct_target start")
        assert line == "started", f"Unexpected startup line: {line!r}"
        self.assert_running()
        return self

    def __exit__(self, *_args: object) -> None:
        if self.proc is None:
            return
        if self.proc.poll() is None:
            os.kill(self.proc.pid, signal.SIGKILL)
        self.proc.wait(timeout=5)
        if self.proc.stdout:
            self.proc.stdout.close()
        if self.proc.stderr:
            self.proc.stderr.close()

    @property
    def pid(self) -> int:
        assert self.proc is not None
        return self.proc.pid

    def wait_hooked(self) -> float:
        """The main thread ran App::Update through the hook; returns its longest frame gap in ms."""
        assert self.proc is not None and self.proc.stdout is not None
        line = read_fixture_line(self.proc.stdout, deadline=time.monotonic() + 5.0, description="hooked line")
        assert line.startswith("hooked "), f"Unexpected hooked line: {line!r}"
        return float(line.split()[1])

    def assert_running(self) -> None:
        assert self.proc is not None and self.proc.poll() is None, "target exited unexpectedly"
        beat = self.workdir / "beat"
        deadline = time.monotonic() + 5.0
        while not beat.exists():
            assert time.monotonic() < deadline, "beat file never appeared"
            time.sleep(0.005)
        before = beat.stat().st_mtime_ns
        while beat.stat().st_mtime_ns <= before:
            assert self.proc.poll() is None, "target exited while waiting for heartbeat"
            assert time.monotonic() < deadline, "target appears suspended (heartbeat stopped)"
            time.sleep(0.005)


def _request(target_bin: Path, pid: int, socket_path: Path, *, req_id: str, milliseconds: int = 8000) -> bytes:
    payload = {
        "id": req_id,
        "pid": pid,
        "identity": _process_identity(pid),
        "executable": str(target_bin.resolve()),
        "socketPath": str(socket_path),
        "milliseconds": milliseconds,
    }
    return json.dumps(payload).encode("utf-8") + b"\n"


def _bootstrap(
    worker: Path,
    manifest: Path,
    target_bin: Path,
    pid: int,
    socket_path: Path,
    *,
    req_id: str,
    milliseconds: int = 8000,
    timeout: float = 15.0,
) -> tuple[dict[str, Any], float]:
    payload = _request(target_bin, pid, socket_path, req_id=req_id, milliseconds=milliseconds)
    start = time.monotonic()
    completed = subprocess.run(
        [str(worker), str(manifest), "--bootstrap-mailbox"],
        input=payload,
        capture_output=True,
        timeout=timeout,
        check=True,
    )
    elapsed_ms = (time.monotonic() - start) * 1000.0
    row = json.loads(completed.stdout.decode("utf-8"))
    assert row["id"] == req_id, row
    return row, elapsed_ms


def _run_suite(root: Path, cfg: dict[str, Any]) -> dict[str, Any]:
    clang = _tool("clang")
    sdk = _sdk()
    target_bin = Path(str(cfg["target"]))
    manifest = Path(str(cfg["manifest"]))
    signed_worker = Path(str(cfg["signed_worker"]))
    unsigned_worker = Path(str(cfg["unsigned_worker"]))
    mailbox_dylib = Path(str(cfg["mailbox_dylib"]))
    query_dylib = Path(str(cfg["query_dylib"]))
    minimum_macos = str(cfg["minimum_macos"])
    game_uuid_bytes = UUID(str(cfg["target_uuid"])).bytes
    mailbox_uuid_bytes = UUID(macho_slice_uuid(mailbox_dylib, architecture="arm64")).bytes
    dev_mode = _developer_mode_enabled()

    # 1a. Refused from the signing flags alone: asking for the task port of an
    # unprepared game opens a macOS approval window.
    unprepared_target = Path(str(cfg["unprepared_target"]))
    with TargetRun(unprepared_target, root / "case-unprepared") as run:
        row, _ = _bootstrap(signed_worker, manifest, unprepared_target, run.pid, root / "r.sock", req_id="unprepared")
        assert row.get("error", {}).get("code") == "attach_denied" and row["state"] == CLEAN_STATE, row
        run.assert_running()

    # Without allow-unsigned-executable-memory macOS may enforce code pages, and then
    # kills a hooked process. Whether it does depends on the system (a hosted runner
    # reported no enforcement), so hold the worker to the outcome: refuse, or survive.
    enforced_target = Path(str(cfg["enforced_target"]))
    with TargetRun(enforced_target, root / "case-enforced") as run:
        row, _ = _bootstrap(signed_worker, manifest, enforced_target, run.pid, root / "e.sock", req_id="enforced")
        assert row["state"] == CLEAN_STATE, row
        enforced = "error" in row
        if enforced:
            assert row["error"]["code"] == "incompatible", row
        else:
            run.wait_hooked()
        run.assert_running()

    # Refused before anything starts in the game: no time left, or no usable socket path.
    with TargetRun(target_bin, root / "case-refused-early") as run:
        late = root / "late.sock"
        row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, late, req_id="late", milliseconds=2000)
        assert row.get("error", {}).get("code") == "runtime_not_ready" and row["state"] == CLEAN_STATE, row
        for unusable in (Path("relative.sock"), root / ("x" * 104)):
            row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, unusable, req_id="path")
            assert row.get("error", {}).get("code") == "incompatible" and row["state"] == CLEAN_STATE, row
        time.sleep(0.2)
        assert not late.exists()
        run.assert_running()
        # Nothing above left a trace: the same process still connects.
        row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, late, req_id="after-refusals")
        assert row.get("result") is True, row
        run.wait_hooked()

    # 1b. Unsigned worker (no com.apple.security.cs.debugger) -> attach_denied when DevToolsSecurity is disabled
    if not dev_mode:
        with TargetRun(target_bin, root / "case-unsigned") as run:
            row, _ = _bootstrap(unsigned_worker, manifest, target_bin, run.pid, root / "u.sock", req_id="unsigned")
            assert row["error"]["code"] == "attach_denied", row
            assert row["state"] == CLEAN_STATE, row
            run.assert_running()

    # 2. Wrong target UUID, wrong symbol prefix, missing query export, and loaded-vs-packaged dylib UUID mismatches
    original_manifest = manifest.read_bytes()
    symbols_path = root / "backend/symbols.json"
    original_symbols = symbols_path.read_bytes()
    saved_query = query_dylib.read_bytes()
    saved_mailbox = mailbox_dylib.read_bytes()

    with TargetRun(target_bin, root / "case-mismatch") as run:
        bad_manifest = json.loads(original_manifest)
        bad_manifest["supportedBuild"]["uuid"] = "00000000-0000-0000-0000-000000000001"
        manifest.write_text(json.dumps(bad_manifest), encoding="utf-8")
        try:
            row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, root / "m1.sock", req_id="bad-uuid")
        finally:
            manifest.write_bytes(original_manifest)
        assert row["error"]["code"] == "incompatible" and row["state"]["tainted"] is False, row
        run.assert_running()

        bad_symbols = json.loads(original_symbols)
        bad_symbols["symbols"]["_mgt_fixture_symbol"]["prefix"] = "00" * 16
        symbols_path.write_text(json.dumps(bad_symbols), encoding="utf-8")
        try:
            row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, root / "m2.sock", req_id="bad-sym")
        finally:
            symbols_path.write_bytes(original_symbols)
        assert row["error"]["code"] == "incompatible" and row["state"]["tainted"] is False, row
        run.assert_running()

    # Missing MGTNativeEffectQueryInstall -> incompatible, untainted (isolated target)
    with TargetRun(target_bin, root / "case-bad-query") as run:
        staged_query = query_dylib.with_suffix(".staged.dylib")
        try:
            _compile_query_dylib(clang, sdk, minimum_macos, staged_query, export_installer=False, salt="missing-export")
            os.replace(staged_query, query_dylib)
            for attempt in range(2):
                row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, root / "m3.sock",
                                    req_id=f"bad-query-sym-{attempt}")
                assert row["error"]["code"] == "incompatible" and row["state"]["tainted"] is False, row
                assert not (root / "m3.sock").exists()
                assert (run.workdir / "query-unloaded").read_bytes() == b"x" * (attempt + 1)
        finally:
            staged_query.unlink(missing_ok=True)
            staged_restore = query_dylib.with_suffix(".restore.dylib")
            staged_restore.write_bytes(saved_query)
            subprocess.run(
                ["codesign", "--force", "--sign", "-", "--timestamp=none", str(staged_restore)],
                check=True,
                capture_output=True,
            )
            os.replace(staged_restore, query_dylib)
        # Both rejected loads must be gone before retrying in this same target.
        row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, root / "m3.sock", req_id="corrected-query")
        assert row.get("result") is True, row
        run.assert_running()

    # Already-loaded vs packaged mailbox dylib UUID mismatch -> incompatible, untainted (isolated target)
    with TargetRun(target_bin, root / "case-mailbox-mismatch") as run:
        sock = root / "q.sock"
        row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, sock, req_id="load-v1")
        assert row.get("result") is True, row
        staged_mailbox = mailbox_dylib.with_suffix(".staged.dylib")
        try:
            _compile_mailbox_dylib(
                clang,
                sdk,
                minimum_macos,
                staged_mailbox,
                app_update_rva=int(cfg["app_update_rva"]),
                lua_rva=int(cfg["lua_rva"]),
                uuid_bytes_c=str(cfg["uuid_bytes_c"]),
                temp_inc=Path(str(cfg["temp_inc"])),
                description="OwnedHades2Alt",
            )
            os.replace(staged_mailbox, mailbox_dylib)
            row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, sock, req_id="mailbox-uuid-mismatch")
        finally:
            staged_mailbox.unlink(missing_ok=True)
            staged_restore = mailbox_dylib.with_suffix(".restore.dylib")
            staged_restore.write_bytes(saved_mailbox)
            subprocess.run(
                ["codesign", "--force", "--sign", "-", "--timestamp=none", str(staged_restore)],
                check=True,
                capture_output=True,
            )
            os.replace(staged_restore, mailbox_dylib)
        assert row["error"]["code"] == "incompatible" and row["state"]["tainted"] is False, row
        run.assert_running()

    # 3. No safe point in time -> runtime_not_ready, untainted, unhooked
    no_sp_dir = root / "case-no-safe-point"
    no_sp_dir.mkdir()
    (no_sp_dir / "no-safe-point").touch()
    with TargetRun(target_bin, no_sp_dir) as run:
        row, _ = _bootstrap(
            signed_worker,
            manifest,
            target_bin,
            run.pid,
            root / "nosp.sock",
            req_id="no-safe-point",
        )
        assert row["error"]["code"] == "runtime_not_ready" and row["state"]["tainted"] is False, row
        assert not (root / "nosp.sock").exists()
        run.assert_running()

    # 4. Library declines -> incompatible, untainted
    refuse_dir = root / "case-refuse"
    refuse_dir.mkdir()
    (refuse_dir / "refuse").touch()
    with TargetRun(target_bin, refuse_dir) as run:
        row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, root / "refuse.sock", req_id="refuse")
        assert row["error"]["code"] == "incompatible" and row["state"]["tainted"] is False, row
        assert not (root / "refuse.sock").exists()
        run.assert_running()

    # 5. 10 consecutive happy-path runs under lock and thread churn + idempotent repeat on #10
    attach_ms: list[float] = []
    frame_gap_ms: list[float] = []
    for trial in range(10):
        sock = root / f"ok-{trial}.sock"
        with TargetRun(target_bin, root / f"case-ok-{trial}") as run:
            row, elapsed = _bootstrap(signed_worker, manifest, target_bin, run.pid, sock, req_id=f"ok-{trial}")
            assert row.get("result") is True and "error" not in row, row
            assert row["state"] == CLEAN_STATE, row
            attach_ms.append(round(elapsed, 3))
            frame_gap_ms.append(round(run.wait_hooked(), 3))

            _assert_ping_ready(
                sock,
                run.pid,
                dylib_uuid_bytes=mailbox_uuid_bytes,
                game_uuid_bytes=game_uuid_bytes,
            )
            run.assert_running()

            if trial == 9:
                repeat, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, sock, req_id="ok-repeat")
                assert repeat.get("result") is True and repeat["state"]["tainted"] is False, repeat
                _assert_ping_ready(
                    sock,
                    run.pid,
                    dylib_uuid_bytes=mailbox_uuid_bytes,
                    game_uuid_bytes=game_uuid_bytes,
                )
                run.assert_running()

                # The same App in another folder uses the libraries already in the game.
                moved = root / "moved-app"
                shutil.copytree(manifest.parent, moved, ignore=lambda folder, names: [
                    name for name in names if Path(folder) == manifest.parent
                    and name not in {"native", "backend", manifest.name}])
                again, _ = _bootstrap(signed_worker, moved / manifest.name, target_bin, run.pid, sock, req_id="ok-moved")
                assert again.get("result") is True and again["state"] == CLEAN_STATE, again
                loaded = subprocess.check_output(["lsof", "-a", "-d", "txt", "-Fn", "-p", str(run.pid)], text=True)
                assert "libMGTCommandMailbox.dylib" in loaded and "/moved-app/" not in loaded, loaded
                run.assert_running()

    # Two workers at once: one connects, and the other may be told to try again.
    with TargetRun(target_bin, root / "case-concurrent") as run:
        sock = root / "both.sock"
        workers = [
            subprocess.Popen(
                [str(signed_worker), str(manifest), "--bootstrap-mailbox"],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
            )
            for _ in range(2)
        ]
        for index, worker in enumerate(workers):
            assert worker.stdin is not None
            worker.stdin.write(_request(target_bin, run.pid, sock, req_id=f"both-{index}"))
            worker.stdin.flush()
        rows = [json.loads(worker.communicate(timeout=15.0)[0]) for worker in workers]
        assert all(row["state"] == CLEAN_STATE for row in rows), rows
        assert any(row.get("result") is True for row in rows), rows
        assert all(row["error"]["code"] == "runtime_not_ready" for row in rows if "error" in row), rows
        run.wait_hooked()
        run.assert_running()

    # 6. Worker SIGKILL at swept moments: the game always keeps running, with or
    # without the hook. The sweep follows this machine's own connect time.
    sweep = 2 * statistics.median(attach_ms) / 1000.0
    connected = 0
    for trial in range(KILL_TRIALS):
        sock = root / f"kill-{trial}.sock"
        with TargetRun(target_bin, root / f"case-kill-{trial}") as run:
            request = _request(target_bin, run.pid, sock, req_id="kill")
            with subprocess.Popen(
                [str(signed_worker), str(manifest), "--bootstrap-mailbox"],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
            ) as worker:
                assert worker.stdin is not None
                worker.stdin.write(request)
                worker.stdin.flush()
                time.sleep(sweep * trial / KILL_TRIALS)
                worker.kill()
            time.sleep(0.05)
            run.assert_running()
            connected += sock.exists()
    assert 0 < connected < KILL_TRIALS, f"the sweep missed the connect: {connected} of {KILL_TRIALS} finished"

    # Killed while its call runs: the library finishes the connection alone.
    kill_dir = root / "case-kill-entered"
    kill_dir.mkdir()
    (kill_dir / "hang").touch()
    kill_sock = root / "kill.sock"
    with TargetRun(target_bin, kill_dir) as run:
        with subprocess.Popen(
            [str(signed_worker), str(manifest), "--bootstrap-mailbox"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
        ) as worker:
            assert worker.stdin is not None
            worker.stdin.write(_request(target_bin, run.pid, kill_sock, req_id="kill-entered"))
            worker.stdin.flush()
            deadline = time.monotonic() + 5.0
            while not (kill_dir / "entered-hang").exists():
                assert time.monotonic() < deadline, "bootstrap never reached the hang gate"
                time.sleep(0.005)
            worker.kill()
        (kill_dir / "hang").unlink()
        deadline = time.monotonic() + 5.0
        while not kill_sock.exists():
            assert time.monotonic() < deadline, "the library did not finish without its worker"
            time.sleep(0.005)
        run.assert_running()
        _assert_ping_ready(
            kill_sock,
            run.pid,
            dylib_uuid_bytes=mailbox_uuid_bytes,
            game_uuid_bytes=game_uuid_bytes,
        )

    # 7. Tainted failure (INSTALL_RESTART_REQUIRED) -> outcome_unknown + tainted
    taint_dir = root / "case-taint"
    taint_dir.mkdir()
    (taint_dir / "taint").touch()
    with TargetRun(target_bin, taint_dir) as run:
        row, _ = _bootstrap(signed_worker, manifest, target_bin, run.pid, root / "taint.sock", req_id="taint")
        assert row["error"]["code"] == "outcome_unknown" and row["state"]["tainted"] is True, row
        run.assert_running()

    # 8. Hung call (never returns before budget) -> outcome_unknown + tainted, target NOT suspended
    hang_dir = root / "case-hang"
    hang_dir.mkdir()
    (hang_dir / "hang").touch()
    with TargetRun(target_bin, hang_dir) as run:
        row, _ = _bootstrap(
            signed_worker,
            manifest,
            target_bin,
            run.pid,
            root / "hang.sock",
            req_id="hang",
            milliseconds=5000,
            timeout=10.0,
        )
        assert row["error"]["code"] == "outcome_unknown" and row["state"]["tainted"] is True, row
        run.assert_running()
        (hang_dir / "hang").unlink()

    return {
        "developerModeEnabled": dev_mode,
        "codePagesEnforced": enforced,
        "killsAfterConnect": f"{connected}/{KILL_TRIALS}",
        "trials": len(attach_ms),
        "attachMedianMs": round(statistics.median(attach_ms), 3),
        "attachMaxMs": round(max(attach_ms), 3),
        "frameGapMedianMs": round(statistics.median(frame_gap_ms), 3),
        "frameGapMaxMs": round(max(frame_gap_ms), 3),
    }


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="h2d-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        cfg = _prepare(root)
        cfg_path = root / "config.json"
        cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
        launch_fixture(
            [sys.executable, __file__, "--owned", str(root), str(cfg_path)],
            journey="hades2.direct_attach",
            provisional=True,
            check=True,
        )


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        summary = _run_suite(Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text(encoding="utf-8")))
        print("hades2_direct_attach_macos_ok", json.dumps(summary, sort_keys=True))
    else:
        main()
