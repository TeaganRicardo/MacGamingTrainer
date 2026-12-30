# mgt-test: macos
"""End-to-end Hades II Direct session provider, preparation, restore, launch and warm/cold Connect (#1500)."""

from __future__ import annotations

from hades2_test_resources import localization_files
from concurrent.futures import ThreadPoolExecutor, wait
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any
from uuid import UUID


ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = Path(__file__).resolve().parent / "fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from diagnostics_report_contract import assert_diagnostic_report  # noqa: E402
from worker_lifecycle_contract import LifecycleScenario, check_worker_lifecycle  # noqa: E402
from fixture_worker_build import build_fixture_worker  # noqa: E402
from build_module_native import build_process_time_warp  # noqa: E402
from module_support import load_manifest  # noqa: E402
from macho_uuid import MH_DYLIB, macho_slice_uuid  # noqa: E402
from macos_fixture_policy import launch_fixture, read_fixture_line  # noqa: E402
from direct_peer_session import (direct_session_environment, start_direct_worker,
                                 encode_direct_request, write_direct_frame,
                                 read_direct_frame, decode_direct_reply)  # noqa: E402

MH_EXECUTE = 2
EXPECTED_APP_UPDATE_PROLOGUE = "eb2bb86de923016dfc6f02a9fa6703a9"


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


def _compile_fixture(root: Path) -> dict[str, Any]:
    clang = _tool("clang")
    sdk = _sdk()
    declaration = load_manifest("hades2")
    manifest = declaration.raw
    minimum_macos = declaration.requirements.minimum_macos
    supported = manifest["supportedBuild"]

    tag = "".join(ch for ch in root.name[-8:] if ch.isalnum()) or "fixture"
    process_name = f"H2S{tag}"
    bundle_id = f"com.supergiantgames.macos.hades2.test.{tag.lower()}"

    home = root / "home"
    steamapps = home / "Library/Application Support/Steam/steamapps"
    app_bundle = steamapps / f"common/{process_name}/{process_name}.app"
    exe_path = app_bundle / f"Contents/MacOS/{process_name}"
    exe_path.parent.mkdir(parents=True)

    (app_bundle / "Contents/Info.plist").write_bytes(
        plistlib.dumps(
            {
                "CFBundleExecutable": process_name,
                "CFBundleIdentifier": bundle_id,
                "CFBundleVersion": supported["bundleVersion"],
            }
        )
    )
    (steamapps / "appmanifest_1145350.acf").write_text(
        f'"AppState"\n{{\n\t"appid"\t"1145350"\n\t"installdir"\t"{process_name}"\n\t"buildid"\t"{supported["steamBuildID"]}"\n}}\n',
        encoding="utf-8",
    )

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
            str(FIXTURES / "direct_session_target.c"),
            "-lpthread",
            "-o",
            str(exe_path),
        ],
        check=True,
    )
    # Match stock shipping Hades II before Prepare: hardened runtime with
    # allow-unsigned-executable-memory, without get-task-allow or disable-library-validation.
    stock_entitlements = root / "stock-entitlements.plist"
    stock_entitlements.write_bytes(plistlib.dumps({"com.apple.security.cs.allow-unsigned-executable-memory": True}))
    subprocess.run(
        [
            "codesign",
            "--force",
            "--sign",
            "-",
            "--identifier",
            bundle_id,
            "--timestamp=none",
            "--options",
            "runtime",
            "--entitlements",
            str(stock_entitlements),
            str(exe_path),
        ],
        check=True,
        capture_output=True,
    )
    subprocess.run(["codesign", "--verify", "--strict", str(exe_path)], check=True, capture_output=True)

    app_update_rva = _nm_rva(exe_path, "__ZN3sgg3App6UpdateEf")
    lua_rva = _nm_rva(exe_path, "_g_lua_interface")
    symbol_rva = _nm_rva(exe_path, "_mgt_fixture_symbol")
    binary_bytes = exe_path.read_bytes()
    actual_prologue = binary_bytes[app_update_rva : app_update_rva + 16].hex()
    assert actual_prologue == EXPECTED_APP_UPDATE_PROLOGUE, f"Unexpected App::Update prologue: {actual_prologue}"
    symbol_prefix = binary_bytes[symbol_rva : symbol_rva + 16].hex()
    target_uuid = macho_slice_uuid(exe_path, architecture="arm64", require_filetype=MH_EXECUTE, dashed=True)
    uuid_bytes_c = ", ".join(f"0x{b:02x}" for b in UUID(target_uuid).bytes)

    module_dir = root / "Modules/hades2"
    native_dir = module_dir / "native"
    backend_dir = module_dir / "backend"
    runtime_dir = backend_dir / "runtime"
    native_dir.mkdir(parents=True)
    runtime_dir.mkdir(parents=True)

    query_dylib = native_dir / "libMGTNativeEffectQuery.dylib"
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
            str(FIXTURES / "direct_query.c"),
            "-o",
            str(query_dylib),
        ],
        check=True,
    )
    subprocess.run(
        ["codesign", "--force", "--sign", "-", "--timestamp=none", str(query_dylib)],
        check=True,
        capture_output=True,
    )

    temp_inc = root / "inc"
    temp_inc.mkdir()
    tw_stage = root / "tw-stage"
    tw_stage.mkdir()
    tw_out = native_dir
    prod_manifest = json.loads((MODULE / "module.json").read_text(encoding="utf-8"))
    assert build_process_time_warp(
        {"buildRequirements": {"processTimeWarp": True}, "modules": [prod_manifest]},
        ROOT / "Native/ProcessTimeWarp",
        tw_stage,
        output_dir=tw_out,
        clang=clang,
        sdk=sdk,
        minimum_macos=minimum_macos,
        defer_signing=False,
    )
    tw_uuid = macho_slice_uuid(
        tw_out / "libMGTTimeWarp.dylib", architecture="arm64", require_filetype=MH_DYLIB, dashed=True
    )
    tw_uuid_bytes_c = ", ".join(f"0x{b:02x}" for b in UUID(tw_uuid).bytes)
    (temp_inc / "ProcessTimeWarpIdentity.h").write_text(
        f"#define MGT_PROCESS_TIME_WARP_UUID_BYTES {tw_uuid_bytes_c}\n",
        encoding="ascii",
    )

    mailbox_dylib = native_dir / "libMGTCommandMailbox.dylib"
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
            '-DMGT_SUPPORTED_GAME_DESCRIPTION="OwnedHades2Session"',
            f"-I{ROOT / 'Native/CommandMailbox'}",
            f"-I{temp_inc}",
            str(MODULE / "native/CommandMailbox.c"),
            "-o",
            str(mailbox_dylib),
        ],
        check=True,
    )
    subprocess.run(
        ["codesign", "--force", "--sign", "-", "--timestamp=none", str(mailbox_dylib)],
        check=True,
        capture_output=True,
    )

    shutil.copyfile(MODULE / "runtime/hades.lua", runtime_dir / "hades.lua")
    shutil.copyfile(
        MODULE / supported["referenceDirectory"] / "ui_terminology.json",
        module_dir / "ui_terminology.json",
    )
    (backend_dir / "symbols.json").write_text(
        json.dumps({"symbols": {"_mgt_fixture_symbol": {"rva": symbol_rva, "prefix": symbol_prefix}}}),
        encoding="utf-8",
    )

    manifest["targetApplication"] = {"processName": process_name, "bundleIdentifier": bundle_id}
    manifest["supportedBuild"]["uuid"] = target_uuid
    manifest["supportedBuild"]["originalExecutableSHA256"] = hashlib.sha256(exe_path.read_bytes()).hexdigest()
    manifest_path = module_dir / "module.json"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    for table in localization_files(MODULE):
        shutil.copyfile(table, module_dir / table.name)

    no_app_id_manifest = dict(manifest)
    no_app_id_manifest["steamAppId"] = ""
    no_app_id_manifest_path = module_dir / "module-no-appid.json"
    no_app_id_manifest_path.write_text(json.dumps(no_app_id_manifest), encoding="utf-8")

    worker = root / "hades2-worker"
    build_fixture_worker(ROOT, "hades2", worker, optimize=False)
    subprocess.run(
        [
            "codesign",
            "--force",
            "--sign",
            "-",
            "--timestamp=none",
            "--entitlements",
            str(MODULE / "signing/trainer-entitlements.plist"),
            str(worker),
        ],
        check=True,
        capture_output=True,
    )
    assert _entitlements(worker).get("com.apple.security.cs.debugger") is True

    return {
        "home": str(home),
        "app_bundle": str(app_bundle),
        "exe_path": str(exe_path),
        "bundle_id": bundle_id,
        "manifest": str(manifest_path),
        "no_app_id_manifest": str(no_app_id_manifest_path),
        "worker": str(worker),
    }


class WorkerClient:
    def __init__(self, worker: Path, manifest: Path, home: Path, rdv_dir: Path, ipc_dir: Path) -> None:
        self.worker = worker
        self.manifest = manifest
        self.home = home
        self.rdv_dir = rdv_dir
        self.ipc_dir = ipc_dir
        self.proc: subprocess.Popen[bytes] | None = None
        self._seq = 0

    def __enter__(self) -> WorkerClient:
        self.ipc_dir.mkdir(parents=True, exist_ok=True)
        self.rdv_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(self.rdv_dir, 0o700)
        env = direct_session_environment(self.home, self.ipc_dir, self.rdv_dir, inline_bytes=65536)
        self.proc = start_direct_worker(self.worker, self.manifest, "hades2", env=env, capture_stderr=True)
        hello, _ = self.call("hello")
        assert hello.get("ok") is True and hello["result"]["game"]["id"] == "hades2", hello
        assert hello["moduleProtocolVersion"] == json.loads((MODULE / "module.json").read_text())["protocolVersion"], hello
        return self

    def call(
        self,
        command: str,
        params: dict[str, Any] | None = None,
        *,
        timeout: float = 20.0,
        host_seconds: float | None = None,
    ) -> tuple[dict[str, Any], float]:
        assert self.proc is not None and self.proc.stdin is not None and self.proc.stdout is not None
        self._seq += 1
        req_id = f"req-{self._seq}"
        request: dict[str, Any] = {"id": req_id, "command": command, "params": params or {}}
        if host_seconds is not None:  # When the Host stops waiting, on BackendRequestDeadline's clock.
            request["deadline"] = time.clock_gettime_ns(time.CLOCK_UPTIME_RAW) + int(host_seconds * 1e9)
        payload = encode_direct_request(request)
        started = time.monotonic()
        write_direct_frame(self.proc, payload, flush=True)
        raw = read_direct_frame(self.proc, timeout=timeout, description=f"reply for {command}")
        elapsed_ms = (time.monotonic() - started) * 1000.0
        row = decode_direct_reply(raw, req_id, legacy_file_reply=True)
        return row, elapsed_ms

    def __exit__(self, *_args: object) -> None:
        if self.proc is None:
            return
        if self.proc.stdin is not None:
            self.proc.stdin.close()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=5)
        if self.proc.stdout is not None:
            self.proc.stdout.close()
        if self.proc.stderr is not None:
            self.proc.stderr.close()


class TargetAppRun:
    def __init__(self, exe: Path, workdir: Path, *, initial_scene: str = "ready") -> None:
        self.exe = exe
        self.workdir = workdir
        self.initial_scene = initial_scene
        self.proc: subprocess.Popen[bytes] | None = None

    def __enter__(self) -> TargetAppRun:
        self.workdir.mkdir(parents=True, exist_ok=True)
        (self.workdir / "scene.txt").write_text(self.initial_scene, encoding="utf-8")
        (self.workdir / "eval.log").unlink(missing_ok=True)
        (self.workdir / "stop").unlink(missing_ok=True)
        self.proc = subprocess.Popen(
            [str(self.exe)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(self.workdir),
            bufsize=0,
        )
        assert self.proc.stdout is not None
        line = read_fixture_line(self.proc.stdout, deadline=time.monotonic() + 5.0, description="target start")
        assert line == "started", f"Unexpected startup line: {line!r}"
        return self

    @property
    def pid(self) -> int:
        assert self.proc is not None
        return self.proc.pid

    def set_scene(self, mode: str) -> None:
        (self.workdir / "scene.txt").write_text(mode, encoding="utf-8")

    def eval_lines(self) -> list[str]:
        log = self.workdir / "eval.log"
        return log.read_text(encoding="utf-8").splitlines() if log.exists() else []

    def stop(self) -> None:
        if self.proc is None:
            return
        (self.workdir / "stop").touch()
        try:
            self.proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            os.kill(self.proc.pid, signal.SIGKILL)
            self.proc.wait(timeout=5)
        if self.proc.stdout is not None:
            self.proc.stdout.close()
        if self.proc.stderr is not None:
            self.proc.stderr.close()
        self.proc = None

    def __exit__(self, *_args: object) -> None:
        self.stop()


def _call_behind_lock(client: WorkerClient, command: str, lock: Path, exe_path: Path) -> dict[str, Any]:
    """Hold the setup lock as another Worker would, and check that the command waits for it."""
    installed = exe_path.read_bytes()
    with ThreadPoolExecutor(max_workers=1) as pool:
        with lock.open("ab") as holder:
            fcntl.flock(holder, fcntl.LOCK_EX)
            reply = pool.submit(client.call, command)
            done, _ = wait([reply], timeout=2)
            assert not done, f"{command} did not wait for the setup lock: {reply}"
            assert exe_path.read_bytes() == installed
        row, _ = reply.result()
    return row


def _run_suite(root: Path, cfg: dict[str, Any]) -> dict[str, Any]:
    check_worker_lifecycle(Path(cfg["worker"]), Path(cfg["manifest"]), "hades2", root,
        LifecycleScenario(directory="Library/Application Support/Supergiant Games/Hades II", log_name="Hades II.log",
            partial_line="App.Reset Start", remaining_lines="\nLua interface destroyed\nFinished loadScreen onExit\nLoading package: MainMenu.pkg\n",
            signals=("runtimeReset", "runtimeReady", "mainMenu"), unfinished_scene=(), ready_lines="Finished loadScreen onExit\n",
            ready_signals=("runtimeReady",), stale_scene=(), reset_line="App.Reset Start\n",
            resumed_signals=("runtimeReady",),
            prefix_before_activation="App.Reset Start\n", suffix_after_activation="Finished loadScreen onExit\n",
            shutdown_lines="App.Reset Start\nShutting down\nFinished loadScreen onExit\n", shutdown_completion="Finished loadScreen onExit\n"))
    home = Path(str(cfg["home"]))
    app_bundle = Path(str(cfg["app_bundle"]))
    exe_path = Path(str(cfg["exe_path"]))
    bundle_id = str(cfg["bundle_id"])
    manifest = Path(str(cfg["manifest"]))
    no_app_id_manifest = Path(str(cfg["no_app_id_manifest"]))
    worker = Path(str(cfg["worker"]))
    rdv_dir = root / "rdv"

    # 1. Missing steamAppId -> launch fails cleanly at its source without running /usr/bin/open.
    with WorkerClient(worker, no_app_id_manifest, home, rdv_dir, root / "ipc-noapp") as client:
        row, _ = client.call("launch")
        assert row["ok"] is False and "steamAppId" in row["error"]["diagnostic"], row

    original_bytes = exe_path.read_bytes()

    with WorkerClient(worker, manifest, home, rdv_dir, root / "ipc-main") as client:
        # 2. Missing installation scan -> not_installed
        hidden_bundle = app_bundle.with_name(app_bundle.name + ".hidden")
        app_bundle.rename(hidden_bundle)
        try:
            row, _ = client.call("scan")
            assert row["ok"] is False and row["error"]["code"] == "not_installed", row
            assert row["error"]["presentation"] == "hades2.error.gameNotInstalled", row
        finally:
            hidden_bundle.rename(app_bundle)

        # 3. Verified install scan & connect while stopped
        row, _ = client.call("scan")
        assert row["ok"] is True and row["result"]["status"] == "not_running" and row["result"]["warnings"] == [], row

        row, _ = client.call("connect")
        assert row["ok"] is False and row["error"]["code"] == "not_running", row
        assert row["error"]["presentation"] == "hades2.error.gameNotRunning", row

        # 4. Prepare, idempotent repeat, restore, idempotent repeat, and backup/upgrade edge cases
        row, _ = client.call("prepare")
        assert row["ok"] is True, row
        op = row["result"]["operation"]
        assert op["prepared"] is True and op["already_prepared"] is False, op
        ent = _entitlements(exe_path)
        assert ent.get("com.apple.security.get-task-allow") is True, ent
        assert ent.get("com.apple.security.cs.disable-library-validation") is True, ent
        assert ent.get("com.apple.security.cs.allow-unsigned-executable-memory") is True, ent
        backup_dir = Path(op["backup"])
        record_file = backup_dir / "manifest.json"
        assert record_file.is_file() and (backup_dir / "original-signature.txt").is_file()

        # A record from a later version is neither used nor rewritten.
        written = json.loads(record_file.read_text(encoding="utf-8"))
        assert written["schemaVersion"] == 1, written
        newer = json.dumps({**written, "schemaVersion": 2, "later": [1.0]}).encode() + b"\r\n"
        prepared_bytes = exe_path.read_bytes()
        record_file.write_bytes(newer)
        for command in ("prepare", "restore"):
            row, _ = client.call(command)
            assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
            assert record_file.read_bytes() == newer and exe_path.read_bytes() == prepared_bytes

        # Unknown or invalid version metadata is never legacy 1. Check raw
        # spellings (including both duplicate orders) and wholly unreadable
        # records without projecting them through Python's number decoder.
        exact = json.dumps(written).encode()
        field = b'"schemaVersion": 1'
        assert exact.count(field) == 1
        opaque_records = [
            exact.replace(field, b'"schemaVersion": ' + token)
            for token in (b"1.0", b"1.0000000000000001", b"1e0", b"true", b"null", b"0",
                          b"18446744073709551616", b'1, "schemaVersion": 2', b'2, "schemaVersion": 1')
        ] + [b"{malformed", b'{"schemaVersion":2,"futureOwner":"unknown"}']
        backup_entries = set(backup_dir.parent.iterdir())
        for opaque in opaque_records:
            record_file.write_bytes(opaque)
            original_files = {path.name: path.read_bytes() for path in backup_dir.iterdir()}
            for command in ("prepare", "restore"):
                row, _ = client.call(command)
                assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", (opaque, command, row)
                assert record_file.read_bytes() == opaque and exe_path.read_bytes() == prepared_bytes
                assert set(backup_dir.parent.iterdir()) == backup_entries
                assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == original_files

        # A permission error reading a matching manifest or enumerating its
        # parent cannot establish that the newer record is absent.
        record_file.write_bytes(newer)
        for blocked, mode in ((record_file, 0o000), (backup_dir.parent, 0o300)):
            previous_mode = blocked.stat().st_mode & 0o777
            blocked.chmod(mode)
            try:
                for command in ("prepare", "restore"):
                    row, _ = client.call(command)
                    assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
            finally:
                blocked.chmod(previous_mode)
            assert record_file.read_bytes() == newer and exe_path.read_bytes() == prepared_bytes
            assert set(backup_dir.parent.iterdir()) == backup_entries

        # Records from before the field existed still work.
        del written["schemaVersion"]
        written.pop("installedIdentity", None)
        record_file.write_text(json.dumps(written), encoding="utf-8")

        # An interrupted Prepare leaves a folder without a manifest. It never replaced the game,
        # but a manifest that exists and cannot be read may describe the installed file.
        leftover = backup_dir.with_name("signature-20000101-000000-abcdef")
        leftover.mkdir()
        (leftover / exe_path.name).write_bytes(original_bytes)
        (leftover / "manifest.json").symlink_to("absent")
        row, _ = client.call("restore")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        (leftover / "manifest.json").unlink()

        # Each waits for another Worker that is changing the same setup.
        setup_lock = backup_dir.parents[1] / "setup.lock"
        row = _call_behind_lock(client, "prepare", setup_lock, exe_path)
        assert row["ok"] is True and row["result"]["operation"]["already_prepared"] is True, row

        row = _call_behind_lock(client, "restore", setup_lock, exe_path)
        assert row["ok"] is True and row["result"]["operation"]["restored"] is True, row
        assert row["result"]["operation"]["already_restored"] is False, row
        assert exe_path.read_bytes() == original_bytes
        assert json.loads(record_file.read_text(encoding="utf-8"))["schemaVersion"] == 1

        row, _ = client.call("restore")
        assert row["ok"] is True and row["result"]["operation"]["already_restored"] is True, row
        shutil.rmtree(leftover)

        # The supported original can be prepared into a new folder, but the later record restores nothing.
        legacy = record_file.read_bytes()
        record_file.write_bytes(newer)
        kept = {path.name: path.read_bytes() for path in backup_dir.iterdir()}
        row, _ = client.call("restore")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        assert exe_path.read_bytes() == original_bytes
        row, _ = client.call("prepare")
        assert row["ok"] is True, row
        second = Path(row["result"]["operation"]["backup"])
        assert second != backup_dir
        # A drive that is attached again gets a new device number. The rest of the identity stays.
        installed = json.loads((second / "manifest.json").read_text())
        device, rest = installed["installedIdentity"].split(":", 1)
        installed["installedIdentity"] = f"{int(device) + 1}:{rest}"
        (second / "manifest.json").write_text(json.dumps(installed))
        # A corrupt readable record falsely naming this prepared hash as
        # original must not mask the actual proven prepared installation.
        false_original = backup_dir.parent / "signature-99991231-false-original"
        false_original.mkdir()
        false_record = {**written, "schemaVersion": 1,
                        "original_sha256": hashlib.sha256(exe_path.read_bytes()).hexdigest()}
        (false_original / "manifest.json").write_text(json.dumps(false_record))
        (false_original / exe_path.name).write_bytes(b"not the original")
        false_kept = {path.name: path.read_bytes() for path in false_original.iterdir()}
        row, _ = client.call("restore")
        assert row["ok"] is True and row["result"]["operation"]["already_restored"] is False
        assert exe_path.read_bytes() == original_bytes, row
        assert {path.name: path.read_bytes() for path in false_original.iterdir()} == false_kept
        assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept
        shutil.rmtree(false_original)
        shutil.rmtree(second)

        # Exact prepared bytes alone do not establish that this is still the
        # locally installed file. Replace it atomically with identical bytes.
        row, _ = client.call("prepare")
        assert row["ok"] is True, row
        replaced = Path(row["result"]["operation"]["backup"])
        replacement = root / "same-prepared-image"
        shutil.copy2(exe_path, replacement)
        os.replace(replacement, exe_path)
        for command in ("prepare", "restore"):
            row, _ = client.call(command)
            assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
            assert exe_path.read_bytes() == prepared_bytes
        assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept
        exe_path.write_bytes(original_bytes)  # Restore disposable fixture for the next case.
        shutil.rmtree(replaced)
        record_file.write_bytes(legacy)

        # An original that differs only in its signature is prepared to the same bytes. A matching
        # hash therefore does not show that this record, not a later one, installed the file.
        def backups() -> dict[Path, tuple[bytes, int]]:
            files = [path for path in backup_dir.parent.rglob("*") if path.is_file()]
            return {path: (path.read_bytes(), path.stat().st_mtime_ns) for path in files}

        resigned = root / "resigned"
        shutil.copy2(exe_path, resigned)
        subprocess.run(
            ["codesign", "--force", "--sign", "-", "--identifier", bundle_id + ".resigned", "--options", "runtime",
             "--entitlements", str(root / "stock-entitlements.plist"), str(resigned)],
            check=True, capture_output=True,
        )
        assert resigned.read_bytes() != original_bytes
        exe_path.write_bytes(resigned.read_bytes())
        row, _ = client.call("prepare")
        assert row["ok"] is True and exe_path.read_bytes() == prepared_bytes, row
        later = Path(row["result"]["operation"]["backup"])
        later_record = later / "manifest.json"
        later_record.write_text(json.dumps({**json.loads(later_record.read_text()), "schemaVersion": 2}))
        kept_backups = backups()
        row, _ = client.call("restore")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        row, _ = client.call("prepare")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        assert backups() == kept_backups and exe_path.read_bytes() == prepared_bytes

        # An authored but damaged v1 record naming the opaque installed
        # prepared hash as an original cannot claim an already-restored result.
        false_original = backup_dir.parent / "signature-99991231-false-original"
        false_original.mkdir()
        false_record = {**written, "schemaVersion": 1,
                        "original_sha256": hashlib.sha256(exe_path.read_bytes()).hexdigest()}
        (false_original / "manifest.json").write_text(json.dumps(false_record))
        (false_original / exe_path.name).write_bytes(b"not the original")
        false_kept = backups()
        row, _ = client.call("restore")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        assert exe_path.read_bytes() == prepared_bytes and backups() == false_kept
        shutil.rmtree(false_original)

        # Folder dates and manifest mtimes can both be older after a clock
        # change or copied backup. Neither proves this installation's origin.
        past, now = 946_684_800, time.time() + 60
        earlier, latest = "signature-20000101-000000-abcdef", "signature-99991231-235959-abcdef"
        same_second = backup_dir.name[:26] + "abcdef"
        for name, changed in ((latest, past), (same_second, past), (earlier, now), ("signature-other", past), (earlier, past)):
            later = later.rename(later.with_name(name))
            os.utime(later / "manifest.json", (changed, changed))
            row, _ = client.call("restore")
            assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", (name, row)
            assert exe_path.read_bytes() == prepared_bytes
        # Its manifest can also be lost. The debug entitlements show that this folder got far enough to install.
        (later / "manifest.json").unlink()
        row, _ = client.call("restore")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        assert exe_path.read_bytes() == prepared_bytes
        shutil.rmtree(later)  # Only the synthetic unknown record is removed by the test.
        row, _ = client.call("restore")
        assert row["ok"] is True and exe_path.read_bytes() == original_bytes, row

        # Upgrade path: simulate an older prepared signature with get-task-allow only (missing disable-library-validation)
        old_plist = root / "old-prepared.plist"
        old_plist.write_bytes(
            plistlib.dumps(
                {
                    "com.apple.security.get-task-allow": True,
                    "com.apple.security.cs.allow-unsigned-executable-memory": True,
                }
            )
        )
        subprocess.run(
            [
                "codesign",
                "--force",
                "--sign",
                "-",
                "--identifier",
                bundle_id,
                "--timestamp=none",
                "--options",
                "runtime",
                "--entitlements",
                str(old_plist),
                str(exe_path),
            ],
            check=True,
            capture_output=True,
        )
        # Without matching backup record SHA -> refuses with noMatchingBackup
        row, _ = client.call("prepare")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.noMatchingBackup", row

        # Restore fails when file doesn't match any known backup SHA
        row, _ = client.call("restore")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.noOriginalBackup", row

        # Update manifest's prepared_sha256 to simulate older prepared install -> prepare upgrades cleanly
        manifest_file = backup_dir / "manifest.json"
        saved_manifest = json.loads(manifest_file.read_text(encoding="utf-8"))

        saved_manifest["prepared_sha256"] = hashlib.sha256(exe_path.read_bytes()).hexdigest()
        manifest_file.write_text(json.dumps(saved_manifest), encoding="utf-8")

        # Signing again starts from this record's original, so a later newer record prevents it.
        later = backup_dir.with_name(latest)
        later.mkdir()
        (later / "manifest.json").write_text(json.dumps({**saved_manifest, "schemaVersion": 2}))
        kept_backups, old_prepared = backups(), exe_path.read_bytes()
        row, _ = client.call("prepare")
        assert row["ok"] is False and row["error"]["presentation"] == "host.preparation.error.newerRecord", row
        assert backups() == kept_backups and exe_path.read_bytes() == old_prepared
        shutil.rmtree(later)

        # Also verify unverified-build warning does not block prepare/restore
        info_plist = app_bundle / "Contents/Info.plist"
        saved_info = info_plist.read_bytes()
        unverified_info = plistlib.loads(saved_info)
        unverified_info["CFBundleVersion"] = "999999"
        info_plist.write_bytes(plistlib.dumps(unverified_info))
        try:
            row, _ = client.call("prepare")
            assert row["ok"] is True and row["result"]["operation"].get("upgraded") is True, row
            assert "hades2.error.unverifiedBuildWarning" in row["result"]["warnings"], row
            assert _entitlements(exe_path).get("com.apple.security.cs.disable-library-validation") is True
        finally:
            info_plist.write_bytes(saved_info)

        # 5. Live arm64 Direct Connect journeys on the prepared fixture
        with TargetAppRun(exe_path, root / "run-1", initial_scene="booting") as run1:
            # Prepare refused while running
            row, _ = client.call("prepare")
            assert row["ok"] is False and row["error"]["presentation"] == "hades2.error.prepareWhileRunning", row

            # Connecting while the game is still booting (missing SessionState) keeps
            # the verified lease in waiting/loading state instead of dropping it, and
            # promotes cleanly on the next status once the game is ready.
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["connected"] is True, row
            assert row["result"]["status"] == "waiting" and row["result"]["scene"] == "loading", row
            assert run1.proc is not None and run1.proc.stdout is not None
            hooked1 = read_fixture_line(run1.proc.stdout, deadline=time.monotonic() + 5.0, description="run1 hooked")
            assert hooked1 == "hooked", hooked1

            run1.set_scene("ready")
            row, _ = client.call("status")
            assert row["ok"] is True, row
            assert row["result"]["connected"] is True and row["result"]["status"] == "ready", row
            assert row["result"]["health"] == 88 and row["result"]["catalogGeneration"] == "gen-1", row
            assert row["targetScope"] == {"kind": "process", "pid": run1.pid}, row

            # Editing a setting while connected must preserve connected state (never report disconnect)
            row, _ = client.call("set_desired", {"feature": "invincibility", "value": True})
            assert row["ok"] is True, row
            assert row["result"].get("connected", True) is True, row

            # Diagnostics works while connected and reports live runtime checks
            row, _ = client.call("diagnostics")
            assert row["ok"] is True and row["targetScope"] == {"kind": "process", "pid": run1.pid}, row
            report = assert_diagnostic_report(row)
            diag_checks = {c["id"]: c for c in report["checks"]}
            assert report["state"]["pid"] == run1.pid and report["state"]["connected"] is True
            assert diag_checks["featureSupport.gameSpeed"]["namePresentation"] == {
                "key": "hades2.diagnostics.check.featureSupport",
                "arguments": [{"kind": "localized", "text": "hades2.gameSpeed.title"}],
            }
            if (applied := report["state"].get("runtimeDiagnostics", {}).get("gameSpeedAppliedValue")) is not None:
                if diag_checks["featureSupport.gameSpeed"]["ok"] and not report["state"].get("featureErrorPresentations", {}).get("gameSpeed") and not report["state"].get("preferenceApplyError"):
                    assert diag_checks["featureSupport.gameSpeed"]["detailPresentation"] == {
                        "key": "hades2.diagnostics.detail.speedApplied", "arguments": [{"kind": "factor", "number": applied}],
                    }
            assert not {"lldb", "lldbPython", "nativeDebugger"} & diag_checks.keys(), diag_checks
            assert diag_checks["runtimeRefresh"]["ok"] is True, diag_checks["runtimeRefresh"]
            assert diag_checks["process"]["detail"] == str(run1.pid), diag_checks["process"]
            assert diag_checks["luaConnection"]["ok"] is True, diag_checks["luaConnection"]

            # A read-only refresh failure retains the native reason in the
            # exported report, but the diagnostics row shows localized copy.
            run1.set_scene("lua-fail-once")
            row, _ = client.call("diagnostics_passive")
            assert row["ok"] is True and row["targetScope"] == {"kind": "observation"}, row
            passive_refresh = next(c for c in assert_diagnostic_report(row)["checks"] if c["id"] == "runtimeRefresh")
            assert passive_refresh["status"] == "unknown", passive_refresh
            assert passive_refresh["detail"] == "hades2.diagnostics.detail.residentDisconnected", passive_refresh
            # The passive diagnostic must not consume the next resident request's one-shot error.
            row, _ = client.call("diagnostics")
            assert row["ok"] is True, row
            refresh_check = next(c for c in assert_diagnostic_report(row)["checks"] if c["id"] == "runtimeRefresh")
            assert refresh_check["ok"] is False
            assert refresh_check["detail"] == "hades2.diagnostics.detail.runtimeRefreshFailed", refresh_check
            assert "fixture connect error" in refresh_check["diagnostic"], refresh_check

            # Prepare refused while connected
            row, _ = client.call("prepare")
            assert row["ok"] is False and row["error"]["presentation"] == "hades2.error.disconnectBeforePrepare", row

            # Disconnect -> waiting scene stays waiting
            row, _ = client.call("disconnect")
            assert row["ok"] is True and row["result"]["connected"] is False, row

            run1.set_scene("waiting")
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["connected"] is True, row
            assert row["result"]["status"] == "waiting" and row["result"]["scene"] == "loading", row

            # Transition waiting -> ready on status
            run1.set_scene("ready")
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready" and row["result"]["health"] == 88, row

            # Soft generation reset (__MacGamingTrainerV1 nil) triggers automatic single re-bootstrap
            run1.set_scene("reset-gen-once")
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert row["result"]["catalogGeneration"] == "gen-2", row

            # Native lua_State reload (GENERATION_CHANGED = -1000 closing the slot) transparently
            # opens a fresh mailbox slot and re-bootstraps hades.lua without needing a restart.
            (run1.workdir / "reload_lua").write_text("1", encoding="utf-8")
            assert run1.proc is not None and run1.proc.stdout is not None
            reloaded = read_fixture_line(run1.proc.stdout, deadline=time.monotonic() + 5.0, description="run1 reloaded")
            assert reloaded == "reloaded", reloaded
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert row["result"]["catalogGeneration"] == "gen-3", row

            # A clean pre-reply Lua error during status withdraws its reservation and does NOT
            # force a game restart.
            run1.set_scene("lua-fail-once")
            row, _ = client.call("status")
            assert row["ok"] is False and row["error"]["code"] == "lua_error", row
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row

            # Connected load_profile failure after durable commit still reports committed shortcuts
            # on the error state without forcing a game restart.
            shortcuts = {"_layoutVersion": 1, "invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}}
            row, _ = client.call("save_profile", {"name": "ConnectedFail", "shortcuts": shortcuts})
            assert row["ok"] is True, row
            run1.set_scene("lua-fail-once")
            row, _ = client.call("load_profile", {"name": "ConnectedFail"})
            assert row["ok"] is False and row["error"]["code"] == "lua_error", row
            assert row["state"]["shortcuts"] == shortcuts, row
            row, _ = client.call("delete_profile", {"name": "ConnectedFail"})
            assert row["ok"] is True, row
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row

            # A status the game has claimed but is still running at the worker's 2 s mailbox
            # deadline settles from the game's own receipt while the Host still waits: it is
            # never reported unknown and needs no game restart.
            run1.set_scene("slow-once")
            row, elapsed = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert elapsed >= 2500, elapsed
            row, _ = client.call("scan")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row

            # Real native Process Time Warp via CommandMailbox.c -> libMGTTimeWarp.dylib:
            # observe 1.0x, apply 2.0x, disconnect automatically resets native speed to 1.0x,
            # and after reset_desired warm reconnect observes 1.0x.
            row, _ = client.call("set_desired", {"feature": "gameSpeed", "value": 2.0})
            assert row["ok"] is True and row["result"]["activeFeatures"]["gameSpeed"] is True, row
            assert row["result"]["runtimeDiagnostics"]["gameSpeedMethod"] == "processTimeWarp", row
            assert row["result"]["runtimeDiagnostics"]["gameSpeedAppliedValue"] == 2.0, row

            # Deferred Connect (probeRuntime=false) -> waiting -> observe_status -> status admission
            row, _ = client.call("disconnect")
            assert row["ok"] is True and row["result"]["connected"] is False, row
            row, _ = client.call("reset_desired")
            assert row["ok"] is True, row

            row, _ = client.call("connect", {"probeRuntime": False})
            assert row["ok"] is True and row["result"]["connected"] is True and row["result"]["status"] == "waiting", (
                row
            )
            row, _ = client.call("observe_status")
            assert row["ok"] is True and row["result"]["connected"] is True and row["result"]["status"] == "waiting", (
                row
            )
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready" and row["result"]["health"] == 88, row
            assert row["result"]["activeFeatures"]["gameSpeed"] is False, row
            assert row["result"]["runtimeDiagnostics"]["gameSpeedAppliedValue"] == 1.0, row

            # A complete native SUCCESS envelope whose body cannot prove
            # the effect can be followed by a fresh status. Raw unsafe Lua
            # markers instead lack the typed owner evidence (tested below).
            run1.set_scene("terminal-invalid-once")
            row, _ = client.call("status")
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert row["error"]["completedUnconfirmed"] is True, row
            assert "earlierAction" not in row["error"], row
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            row, _ = client.call("scan")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert row["result"]["recovery"]["outcome"] == "unconfirmed", row

            # A genuinely invalid native receipt is still a broken route.
            # Status and local detach remain meaningful; no new mutation
            # can be sent over this lease or erase the original unknown.
            run1.set_scene("physical-unknown-once")
            row, _ = client.call("status")
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert not row["error"].get("completedUnconfirmed", False), row
            assert "earlierAction" not in row["error"], row

            row, _ = client.call("scan")
            assert row["ok"] is True and row["result"]["status"] == "restart_required", row
            assert not row["result"]["connected"] and not row["result"]["hasCurrentRuntimeObservations"], row

            row, _ = client.call("status")
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert row["error"]["earlierAction"] is True, row

            sent = run1.eval_lines()
            row, _ = client.call("local_disconnect")
            assert row["ok"] is True and not row["result"]["connected"], row
            assert row["targetScope"] == {"kind": "independent"}, row
            assert row["result"]["recovery"]["outcome"] == "unknown", row
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert row["error"]["earlierAction"] is True, row
            assert row["state"]["recovery"]["outcome"] == "unknown", row
            assert run1.eval_lines() == sent

            eval_log = run1.eval_lines()
            assert any("bootstrap=1" in line for line in eval_log), eval_log
            assert any("bootstrap=0" in line for line in eval_log), eval_log
            assert any("mode=reset-gen-once" in line for line in eval_log), eval_log

        # 6. Process replacement non-overlap & cold vs warm reconnect timings.
        # Both detached observations scope recovery to the verified lifetime.
        # They must neither fence the replacement nor erase run1's journal.
        (prior_journal,) = home.rglob("runtime-recovery.json")
        prior_bytes = prior_journal.read_bytes()
        with TargetAppRun(exe_path, root / "run-2", initial_scene="ready") as run2:
            row, _ = client.call("observe_status")
            assert row["ok"] is True and row["result"]["status"] == "disconnected", row
            assert row["result"]["pid"] == run2.pid and row["result"]["recovery"] is None, row

            row, _ = client.call("scan")
            assert row["ok"] is True and row["result"]["pid"] == run2.pid, row
            assert row["result"]["status"] == "disconnected" and not row["result"]["connected"], row
            assert row["result"]["recovery"] is None, row
            assert prior_journal.read_bytes() == prior_bytes
            assert run2.eval_lines() == []

            row, cold_ms = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert row["targetScope"] == {"kind": "process", "pid": run2.pid}, row
            assert run2.proc is not None and run2.proc.stdout is not None
            hooked = read_fixture_line(run2.proc.stdout, deadline=time.monotonic() + 5.0, description="run2 hooked")
            assert hooked == "hooked", hooked

            row, _ = client.call("scan")
            assert row["ok"] is True and row["result"]["connected"] is True and row["result"]["status"] == "ready", row
            assert row["result"]["pid"] == run2.pid, row

            warm_ms: list[float] = []
            for _ in range(5):
                row, _ = client.call("disconnect")
                assert row["ok"] is True and row["result"]["connected"] is False, row
                row, elapsed = client.call("connect", {"probeRuntime": True})
                assert row["ok"] is True and row["result"]["status"] == "ready", row
                assert row["targetScope"] == {"kind": "process", "pid": run2.pid}, row
                warm_ms.append(round(elapsed, 3))

            row, _ = client.call("disconnect")
            assert row["ok"] is True, row

            # After a good reconnect on run2 retired run1's journal, detached observations
            # (e.g. reset_desired) must NOT revive run1's stale recovery warning.
            row, _ = client.call("reset_desired")
            assert row["ok"] is True and row["result"]["status"] == "disconnected", row
            assert row["result"]["recovery"] is None, row

            # The game may know of an earlier action this worker never sent.
            # Its exact pre-dispatch refusal is acknowledged; do not invent
            # a new action ID, journal reservation or process restart.
            before = run2.eval_lines()
            run2.set_scene("refused-by-earlier-once")
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert row["error"]["earlierAction"] is True and row["error"]["completedUnconfirmed"] is True, row
            assert "earlierRequestID" not in row["error"], row
            assert not row["state"]["connected"] and row["state"]["recovery"] is None, row
            assert not prior_journal.exists()
            refused = run2.eval_lines()[len(before):]
            assert len(refused) == 1 and "mode=refused-by-earlier-once" in refused[0], refused
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert row["targetScope"] == {"kind": "process", "pid": run2.pid}, row
            assert [line for line in run2.eval_lines()[len(before):]
                    if "mode=refused-by-earlier-once" in line] == refused
            assert not any(line.startswith("mutation=") for line in run2.eval_lines()[len(before):])
            assert not prior_journal.exists()
            row, _ = client.call("disconnect")
            assert row["ok"] is True, row

        # A terminal action whose own receipt is unconfirmed keeps its name,
        # and requires a fresh observation instead of restarting the game.
        with TargetAppRun(exe_path, root / "run-3", initial_scene="ready") as run3:
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            run3.set_scene("own-unknown-once")
            row, _ = client.call("open_sell_traits")
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert "earlierAction" not in row["error"], row
            assert row["error"]["completedUnconfirmed"] is True, row
            mutations = [line for line in run3.eval_lines() if line.startswith("mutation=open_sell_traits ")]
            row, _ = client.call("status")
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            assert [line for line in run3.eval_lines() if line.startswith("mutation=open_sell_traits ")] == mutations
            assert len(mutations) == 1
            row, _ = client.call("disconnect")
            assert row["ok"] is True, row

        # A refused setting stays saved and shows its error. One whose result is lost
        # fails, because only a failure makes the Host stop further writes.
        with TargetAppRun(exe_path, root / "run-4", initial_scene="ready") as run4:
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            run4.set_scene("lua-fail-once")
            row, _ = client.call("set_desired", {"feature": "invincibility", "value": True})
            assert row["ok"] is True and row["result"]["preferenceApplyError"], row
            assert row["result"].get("status", "ready") == "ready", row
            run4.set_scene("unknown-once")  # Raw unsafe marker has no typed runtime-owner proof.
            row, _ = client.call("set_desired", {"feature": "invincibility", "value": False})
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert not row["error"].get("completedUnconfirmed", False), row
            assert "earlierAction" not in row["error"] and row["state"]["status"] == "restart_required", row
            assert row["state"]["recovery"]["method"] == "set_feature", row
            sent = run4.eval_lines()
            row, _ = client.call("set_desired", {"feature": "invincibility", "value": True})
            assert row["error"]["code"] == "outcome_unknown" and row["error"]["earlierAction"] is True, row
            assert run4.eval_lines() == sent
            row, _ = client.call("local_disable_all")
            assert row["ok"] is True and not row["result"]["connected"], row
            assert row["result"]["recovery"]["outcome"] == "unknown", row
            assert row["result"]["desiredFeatures"]["invincibility"] is False, row
            assert run4.eval_lines() == sent

        # The journal cannot be written after the game has changed its speed.
        with TargetAppRun(exe_path, root / "run-5", initial_scene="ready") as run5:
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is True and row["result"]["status"] == "ready", row
            (lock,) = home.rglob("runtime-recovery.json.lock")
            journal = lock.with_suffix("")

            def block_journal() -> None:
                limit = time.monotonic() + 2.5
                while time.monotonic() < limit and not (journal.exists() and b"set_speed" in journal.read_bytes()):
                    time.sleep(0.005)
                journal.parent.chmod(0o500)
                os.kill(run5.pid, signal.SIGCONT)

            os.kill(run5.pid, signal.SIGSTOP)  # The request waits in the game until the journal is blocked.
            blocker = threading.Thread(target=block_journal)
            blocker.start()
            try:
                row, _ = client.call("set_desired", {"feature": "gameSpeed", "value": 2.0})
            finally:
                blocker.join()
                journal.parent.chmod(0o700)
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert "earlierAction" not in row["error"] and row["state"]["status"] == "restart_required", row
            assert row["state"]["recovery"]["method"] == "time_warp.set_speed", row
            before = journal.read_bytes()
            row, _ = client.call("set_desired", {"feature": "gameSpeed", "value": 1.0})
            assert row["error"]["code"] == "outcome_unknown" and row["error"]["earlierAction"] is True, row
            row, _ = client.call("local_disconnect")
            assert row["ok"] is True and not row["result"]["connected"], row
            row, _ = client.call("connect", {"probeRuntime": True})
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert row["error"]["earlierAction"] is True, row
            assert journal.read_bytes() == before

        # Connect answers before the Host stops waiting for it.
        with TargetAppRun(exe_path, root / "run-6", initial_scene="ready") as run6:
            row, _ = client.call("connect", {"probeRuntime": True}, host_seconds=3.5)
            assert row["ok"] is False and row["error"]["code"] == "disconnected", row
            assert run6.eval_lines() == [] and not journal.exists(), row
            os.kill(run6.pid, signal.SIGSTOP)  # The bootstrap cannot finish.
            try:
                row, _ = client.call("connect", {"probeRuntime": True}, host_seconds=6.0, timeout=6.0)
            finally:
                os.kill(run6.pid, signal.SIGCONT)
            assert row["ok"] is False and row["error"]["code"] == "outcome_unknown", row
            assert "earlierAction" not in row["error"], row

        # Final restore brings the disposable executable back to exact original bytes
        row, _ = client.call("restore")
        assert row["ok"] is True and row["result"]["operation"]["restored"] is True, row
        assert exe_path.read_bytes() == original_bytes

    return {
        "coldConnectMs": round(cold_ms, 3),
        "warmReconnectMedianMs": round(statistics.median(warm_ms), 3),
        "warmReconnectMaxMs": round(max(warm_ms), 3),
        "warmTrials": len(warm_ms),
    }


def main() -> None:
    from hades2_host_delivery_delay import run as delivery
    from hades2_outcome_recovery import run as recovery

    with tempfile.TemporaryDirectory(prefix="h2s-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        # The signed stock app, fixture-specific helper UUIDs and real Worker
        # are built once. Each scenario gets pristine writable copies and its
        # own HOME, rendezvous and application preparation/restore history.
        pristine = root / ("seed-" + root.name[-8:])
        pristine.mkdir()
        original = _compile_fixture(pristine)

        def stage(name):
            scenario = root / name
            shutil.copytree(pristine, scenario)
            cfg = {key: str(scenario / Path(value).relative_to(pristine))
                   if key != "bundle_id" else value for key, value in original.items()}
            return scenario, cfg

        scenario, cfg = stage("session")
        cfg_path = scenario / "config.json"
        cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
        launch_fixture(
            [sys.executable, __file__, "--owned", str(scenario), str(cfg_path)],
            journey="hades2.direct_session",
            provisional=True,
            check=True,
        )
        delivery(*stage("delivery"))
        recovery(*stage("recovery"))


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        summary = _run_suite(Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text(encoding="utf-8")))
        print("hades2_direct_session_macos_ok", json.dumps(summary, sort_keys=True))
    else:
        main()
