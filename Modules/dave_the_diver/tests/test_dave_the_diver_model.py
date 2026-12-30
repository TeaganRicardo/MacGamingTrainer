# mgt-test: macos dave_the_diver.workbench dave_workbench_ok
"""The Host and the module's real Swift worker run against a synthetic Steam tree."""


import contextlib
import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from direct_peer_session import lose_settled_reply, settled_mailbox_record, send_direct_request
from fixture_worker_build import build_fixture_worker
from build_support_fixture import compile_build_tool
from build_swift_worker import build_worker
from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from macho_uuid import macho_slice_uuid
from portable_worker_fixture import worker_exchange
from headless_worker import stage_worker_localizations
from dave_pack_fixture import build_fixture_mailbox, build_pack_host, declare_fixture_identity, seal_fixture_pack


def compile_dummy_target(output, *, debug_entitlements=False, identifier="com.example.mgt-fixture"):
    """Compile a minimal ARM64 Mach-O target running CFRunLoopRun on the main thread."""
    with tempfile.TemporaryDirectory(prefix="mgt-dave-target-") as tmp:
        tmp_dir = Path(tmp)
        source = MODULE / "tests/fixtures/DaveDummyTarget.c"
        subprocess.run([
            "xcrun", "clang", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-framework", "CoreFoundation",
            str(source), "-o", str(output),
        ], check=True)
        cmd = ["codesign", "--force", "--sign", "-", "--identifier", identifier, "--options", "runtime"]
        if debug_entitlements:
            ent = tmp_dir / "entitlements.plist"
            ent.write_bytes(plistlib.dumps({
                "com.apple.security.get-task-allow": True,
                "com.apple.security.cs.disable-library-validation": True,
                "com.apple.security.cs.disable-executable-page-protection": True,
            }))
            cmd += ["--entitlements", str(ent)]
        cmd.append(str(output))
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def check_plugin(worker, root):
    """Drive stopped-game debug-signature setup and legacy Unity plug-in restore."""
    home = root / "plugin-home"
    module = root / "plugin-module"
    (module / "native").mkdir(parents=True)
    manifest = module / "module.json"
    app = home / "Library/Application Support/Steam/steamapps/common/Dave the Diver/DaveTheDiver.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "PlugIns").mkdir()
    (app / "Resources/Data").mkdir(parents=True)
    target = dict(processName="DaveDummyStopped", bundleIdentifier="com.example.mgt-fixture")
    executable = app / "MacOS" / target["processName"]
    compile_dummy_target(executable, debug_entitlements=False, identifier=target["bundleIdentifier"])
    stock_bytes = executable.read_bytes()
    stock_sha = hashlib.sha256(stock_bytes).hexdigest()
    stock_uuid = macho_slice_uuid(executable, architecture="arm64", require_filetype=2)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": target["bundleIdentifier"], "CFBundleExecutable": target["processName"],
    }))
    dep = app / "Resources/Data/dep.bin"
    dep.write_bytes(b"dep-v1")
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = target
    declaration["supportedBuild"]["uuid"] = stock_uuid
    declaration["supportedBuild"]["originalExecutableSHA256"] = stock_sha
    manifest.write_text(json.dumps(declaration))
    stage_worker_localizations(MODULE / "module.json", module)
    reference = module / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {"Resources/Data/dep.bin": hashlib.sha256(b"dep-v1").hexdigest()}}))
    settings = app / "Resources/Data/globalgamemanagers"
    plugin = app / "PlugIns/MGTDaveUnity.bundle"
    helper = module / "native/libMGTCommandMailbox.dylib"
    helper.write_bytes(b"plugin-1")
    original = bytes(160)
    prepared_settings = bytearray(176)
    prepared_settings[31], prepared_settings[64], prepared_settings[80], prepared_settings[104] = 176, 16, 16, 1
    prepared_settings[108:124] = b"\x0c\0\0\0MGTDaveUnity"
    settings.write_bytes(original)
    settings.chmod(0o744)
    spec = dict(schemaVersion=1, original=hashlib.sha256(original).hexdigest(),
                prepared=hashlib.sha256(prepared_settings).hexdigest(), buildSettingsEntry=48,
                followingObjects=1, pluginCountOffset=104, pluginListEnd=108)
    (module / "dave_the_diver.unity_plugin.json").write_text(json.dumps(spec))

    def run(*commands):
        return worker_exchange(worker, manifest, home,
                               [dict(command=name, id=str(i)) for i, name in enumerate(commands)])

    # What the pack's page offers in each setup state.
    for library in declaration["nativeLibraries"]:
        shutil.copy2(MODULE / library["source"], module / library["source"])
    pack_manifest, pack_worker = seal_fixture_pack(module, declaration, worker, name="SetupPack")
    launchable, conflicting, newer = ("daveTheDiver.status.launchable", "daveTheDiver.status.conflict",
                                      "daveTheDiver.status.newerBackupRecord")

    def offers(prepare, restore, *issues, launch="launchOwned", entry=None):
        reply, = worker_exchange(pack_worker, pack_manifest, home, [dict(command="status", id="page")])
        page = reply["result"]["workbench"]
        found = [page["controls"][id].get("issue", {}).get("key") for id in ("prepare", "restore")]
        assert (found, [row["text"]["key"] for row in page["currentIssues"]]) == ([prepare, restore], list(issues)), page
        assert page["connectionMode"] == launch and "launch" not in page["sessionIssues"], page
        if entry is not None:
            controls = page["controls"]
            grants = {id: row["preEntry"] for id, row in controls.items() if "preEntry" in row}
            diver = {"oxygenLevel", "oxygenCapacity", "drones", "traps", "swimSpeed", "swimSpeedLock",
                     "depthBonus", "depthBonusLock", "hitGrace", "hitGraceLock", "breathTime", "breathTimeLock"}
            main = {"stamina", "wasabi", "serving", "servingLock", "charm", "charmLock"}
            if entry:
                assert not page["connected"] and set(grants) == diver | main, grants
                assert all(row["phase"] == "awaitingOwner" and uuid.UUID(row["token"]) for row in grants.values())
                assert len({grants[id]["token"] for id in diver}) == len({grants[id]["token"] for id in main}) == 1
                assert grants["oxygenLevel"]["token"] != grants["serving"]["token"]
                assert all(not any(k in controls[id] for k in ("binding", "value", "active", "issue")) for id in grants)
                assert "ceiling" not in controls["oxygenLevel"]
            else:
                assert grants == {}, grants

    # 1. Stock executable: prepare debug signature without touching Unity settings or installing a plug-in.
    offers(None, launchable, entry=True)
    # An ordinary launchable path is insufficient if the supported native
    # image's other installed files are no longer the verified build.
    dep.write_bytes(b"dep-changed")
    offers(None, launchable, entry=False)
    dep.write_bytes(b"dep-v1")
    before, = run("status")
    assert before["result"]["preparation"] == "stock" and before["result"]["canLaunch"], before
    assert not before["result"]["liveAvailable"] and not before["result"]["connected"], before
    assert not plugin.exists() and settings.read_bytes() == original
    setup, again = run("prepare", "prepare")
    assert setup["ok"] and again["ok"], (setup, again)
    assert setup["result"]["preparation"] == "prepared" and setup["result"]["canLaunch"], setup
    assert again["result"]["preparation"] == "prepared", again
    offers(launchable, None, entry=True)
    assert not plugin.exists() and settings.read_bytes() == original
    assert executable.read_bytes() != stock_bytes
    ent_out = subprocess.run(
        ["codesign", "-d", "--entitlements", ":-", str(executable)],
        check=True, capture_output=True,
    )
    ent_text = (ent_out.stdout + ent_out.stderr).decode("utf-8", errors="ignore")
    assert "com.apple.security.get-task-allow" in ent_text, ent_text
    assert "com.apple.security.cs.disable-library-validation" in ent_text, ent_text

    # 2. Corrupt backup refuses restore without modifying executable.
    backup_dir = next(home.rglob("signature-*"))
    backup_bin = backup_dir / target["processName"]
    assert backup_bin.read_bytes() == stock_bytes
    prepared_bytes = executable.read_bytes()
    backup_bin.write_bytes(b"damaged")
    refusal, = run("restore")
    assert refusal["error"]["presentation"] == "host.preparation.error.backupCorrupt", refusal
    assert executable.read_bytes() == prepared_bytes
    backup_bin.write_bytes(stock_bytes)

    # Ambiguous or unreadable version metadata isn't legacy 1. Raw numeric
    # spellings and both duplicate-key orders must be refused untouched.
    opaque_record = backup_dir / "manifest.json"
    exact = opaque_record.read_bytes()
    encoded = json.dumps(json.loads(exact)).encode()
    field = b'"schemaVersion": 1'
    assert encoded.count(field) == 1
    opaque_records = [
        encoded.replace(field, b'"schemaVersion": ' + token)
        for token in (b"1.0", b"1.0000000000000001", b"1e0", b"true", b"null", b"0",
                      b"18446744073709551616", b'1, "schemaVersion": 2', b'2, "schemaVersion": 1')
    ] + [b"{malformed", b'{"schemaVersion":2,"futureOwner":"unknown"}']
    backup_entries = set(backup_dir.parent.iterdir())
    for opaque in opaque_records:
        opaque_record.write_bytes(opaque)
        original_files = {path.name: path.read_bytes() for path in backup_dir.iterdir()}
        status, prepare, restore = run("status", "prepare", "restore")
        assert status["result"]["preparation"] == "newer", status
        assert all(not row["ok"] and row["error"]["presentation"] == "host.preparation.error.newerRecord"
                   for row in (prepare, restore)), (opaque, prepare, restore)
        assert opaque_record.read_bytes() == opaque and executable.read_bytes() == prepared_bytes
        assert set(backup_dir.parent.iterdir()) == backup_entries
        assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == original_files
    opaque_record.write_bytes(exact)

    # A record from a later version is neither used nor rewritten.
    record_file = backup_dir / "manifest.json"
    written = json.loads(record_file.read_text())
    assert written["schemaVersion"] == 1, written
    record_file.write_bytes(json.dumps({**written, "schemaVersion": 2, "later": [1.0]}).encode() + b"\r\n")
    kept = {path.name: path.read_bytes() for path in backup_dir.iterdir()}
    # Refusal comes before the removal of an earlier Unity plug-in.
    legacy_backup = backup_dir.parent.parent / "unity-plugin/v1" / f"{hashlib.sha256(original).hexdigest()}.original"
    legacy_backup.parent.mkdir(parents=True)
    legacy_backup.write_bytes(original)
    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    offers("host.preparation.error.newerRecord", "host.preparation.error.newerRecord", newer, entry=False)
    newer_status, *refused = run("status", "prepare", "restore")
    assert newer_status["result"]["preparation"] == "newer", newer_status
    assert all(not reply["ok"] and reply["error"]["presentation"] == "host.preparation.error.newerRecord"
               for reply in refused), refused
    assert executable.read_bytes() == prepared_bytes
    assert settings.read_bytes() == prepared_settings and plugin.read_bytes() == b"plugin-1"

    # Neither an inaccessible backup store nor a matching-but-unverified
    # readable record gives this worker authority to remove a legacy plugin.
    for blocked, mode in ((record_file, 0o000), (backup_dir.parent, 0o300)):
        previous_mode = blocked.stat().st_mode & 0o777
        blocked.chmod(mode)
        try:
            refused = run("prepare", "restore")
            assert all(not row["ok"] and row["error"]["presentation"] == "host.preparation.error.newerRecord"
                       for row in refused), refused
        finally:
            blocked.chmod(previous_mode)
        assert executable.read_bytes() == prepared_bytes
        assert settings.read_bytes() == prepared_settings and plugin.read_bytes() == b"plugin-1"
        assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept
    corrupt = backup_dir.parent / "signature-99999999-invalid-independent-backup"
    corrupt.mkdir()
    (corrupt / "manifest.json").write_text(json.dumps(written))
    (corrupt / backup_bin.name).write_bytes(b"not the original executable")
    corrupt_kept = {path.name: path.read_bytes() for path in corrupt.iterdir()}
    try:
        status, prepare, restore = run("status", "prepare", "restore")
        assert status["result"]["preparation"] == "newer", status
        assert executable.read_bytes() == prepared_bytes
        assert settings.read_bytes() == prepared_settings and plugin.exists(), "legacy plugin changed before refusal"
        assert plugin.read_bytes() == b"plugin-1" and legacy_backup.read_bytes() == original
        assert all(not row["ok"] and row["error"]["presentation"] == "host.preparation.error.newerRecord"
                   for row in (prepare, restore)), (prepare, restore)
        assert {path.name: path.read_bytes() for path in corrupt.iterdir()} == corrupt_kept
        assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept

        # Even exact stock cannot justify a plug-in mutation when the actual
        # prepare loop would first select this corrupt record's claimed hash.
        (corrupt / "manifest.json").write_text(json.dumps({
            **written, "prepared_sha256": hashlib.sha256(stock_bytes).hexdigest()
        }))
        stock_corrupt_kept = {path.name: path.read_bytes() for path in corrupt.iterdir()}
        executable.write_bytes(stock_bytes)
        status, prepare, restore = run("status", "prepare", "restore")
        assert status["result"]["preparation"] == "newer", status
        assert executable.read_bytes() == stock_bytes
        assert settings.read_bytes() == prepared_settings and plugin.exists(), "legacy plugin changed on stock before refusal"
        assert plugin.read_bytes() == b"plugin-1" and legacy_backup.read_bytes() == original
        assert all(not row["ok"] and row["error"]["presentation"] == "host.preparation.error.newerRecord"
                   for row in (prepare, restore)), (prepare, restore)
        assert {path.name: path.read_bytes() for path in corrupt.iterdir()} == stock_corrupt_kept
        assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept
    finally:
        shutil.rmtree(corrupt)

    settings.write_bytes(original)
    plugin.unlink()
    legacy_backup.unlink()
    # The supported original can be prepared into a new folder, but the later record restores nothing.
    executable.write_bytes(stock_bytes)
    refusal, setup = run("restore", "prepare")
    assert refusal["error"]["presentation"] == "host.preparation.error.newerRecord", refusal
    assert setup["result"]["preparation"] == "prepared", setup
    second, = set(backup_dir.parent.glob("signature-*")) - {backup_dir}
    # A drive that is attached again gets a new device number. The rest of the identity stays.
    installed = json.loads((second / "manifest.json").read_text())
    device, rest = installed["installedIdentity"].split(":", 1)
    installed["installedIdentity"] = f"{int(device) + 1}:{rest}"
    (second / "manifest.json").write_text(json.dumps(installed))
    restored, = run("restore")
    assert restored["ok"] and restored["result"]["preparation"] == "stock", restored
    assert executable.read_bytes() == stock_bytes
    assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept
    shutil.rmtree(second)
    # Same bytes in a different installed inode are not our installation.
    setup, = run("prepare")
    assert setup["ok"], setup
    replaced, = set(backup_dir.parent.glob("signature-*")) - {backup_dir}
    assert json.loads((replaced / "manifest.json").read_text())["installedIdentity"]
    replacement = executable.with_name("same-prepared-image")
    shutil.copy2(executable, replacement)
    os.replace(replacement, executable)
    status, prepare, restore = run("status", "prepare", "restore")
    assert status["result"]["preparation"] == "newer", status
    assert all(not row["ok"] and row["error"]["presentation"] == "host.preparation.error.newerRecord"
               for row in (prepare, restore)), (prepare, restore)
    assert executable.read_bytes() == prepared_bytes
    assert {path.name: path.read_bytes() for path in backup_dir.iterdir()} == kept
    # Only synthetic fixture cleanup; the worker did not replace the image.
    shutil.rmtree(replaced)
    executable.write_bytes(prepared_bytes)
    # Records from before the field existed still work.
    del written["schemaVersion"]
    written.pop("installedIdentity", None)
    record_file.write_text(json.dumps(written))
    assert run("status")[0]["result"]["preparation"] == "prepared"

    # An interrupted Prepare leaves a folder without a manifest. It never replaced the game,
    # but a manifest that exists and cannot be read may describe the installed file.
    leftover = backup_dir.with_name("signature-20000101-000000-abcdef")
    leftover.mkdir()
    (leftover / executable.name).write_bytes(stock_bytes)
    (leftover / "manifest.json").symlink_to("absent")
    refusal, = run("restore")
    assert not refusal["ok"] and refusal["error"]["presentation"] == "host.preparation.error.newerRecord", refusal
    (leftover / "manifest.json").unlink()
    status, restored = run("status", "restore")
    assert status["result"]["preparation"] == "prepared" and restored["ok"], (status, restored)
    assert executable.read_bytes() == stock_bytes
    shutil.rmtree(leftover)
    executable.write_bytes(prepared_bytes)

    # An original that differs only in its signature is prepared to the same bytes. A matching
    # hash therefore does not show that this record, not a later one, installed the file.
    def backups():
        files = [path for path in backup_dir.parent.rglob("*") if path.is_file()]
        return {path: (path.read_bytes(), path.stat().st_mtime_ns) for path in files}

    assert run("restore")[0]["ok"] and executable.read_bytes() == stock_bytes
    subprocess.run(["codesign", "--force", "--sign", "-", "--identifier", target["bundleIdentifier"] + ".resigned",
                    "--options", "runtime", str(executable)], check=True, capture_output=True)
    resigned_bytes = executable.read_bytes()
    assert resigned_bytes != stock_bytes
    supported = manifest.read_text()
    declaration["supportedBuild"]["originalExecutableSHA256"] = hashlib.sha256(resigned_bytes).hexdigest()
    manifest.write_text(json.dumps(declaration))
    assert run("prepare")[0]["ok"] and executable.read_bytes() == prepared_bytes
    manifest.write_text(supported)
    later, = set(backup_dir.parent.glob("signature-*")) - {backup_dir}
    later_record = later / "manifest.json"
    later_record.write_text(json.dumps({**json.loads(later_record.read_text()), "schemaVersion": 2}))
    kept = backups()
    refusal, setup = run("restore", "prepare")
    assert not refusal["ok"] and refusal["error"]["presentation"] == "host.preparation.error.newerRecord", refusal
    assert not setup["ok"] and setup["error"]["presentation"] == "host.preparation.error.newerRecord", setup
    assert backups() == kept and executable.read_bytes() == prepared_bytes
    # Removing an earlier Unity plug-in is also a mutation that the ambiguous
    # older signature record cannot authorize.
    legacy_backup.write_bytes(original)
    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    refusal, = run("prepare")
    assert not refusal["ok"] and refusal["error"]["presentation"] == "host.preparation.error.newerRecord", refusal
    assert settings.read_bytes() == prepared_settings and plugin.read_bytes() == b"plugin-1"
    assert legacy_backup.read_bytes() == original and backups() == kept
    settings.write_bytes(original)
    plugin.unlink()
    legacy_backup.unlink()

    # Renaming the opaque record or changing dates cannot prove installation ownership.
    past, now = 946_684_800, time.time() + 60
    earlier, latest = "signature-20000101-000000-abcdef", "signature-99991231-235959-abcdef"
    same_second = backup_dir.name[:26] + "abcdef"
    for name, changed in ((latest, past), (same_second, past), (earlier, now), ("signature-other", past), (earlier, past)):
        later = later.rename(later.with_name(name))
        os.utime(later / "manifest.json", (changed, changed))
        refusal, = run("restore")
        assert refusal["error"]["presentation"] == "host.preparation.error.newerRecord", (name, refusal)
        assert executable.read_bytes() == prepared_bytes
    # Its manifest can also be lost. The debug entitlements show that this folder got far enough to install.
    (later / "manifest.json").unlink()
    refusal, = run("restore")
    assert not refusal["ok"] and refusal["error"]["presentation"] == "host.preparation.error.newerRecord", refusal
    assert executable.read_bytes() == prepared_bytes
    shutil.rmtree(later)  # Synthetic future record cleanup.

    # With no opaque record, a refusal also comes before the removal of an earlier Unity plug-in.
    def refuse(*commands):
        for reply in run(*commands):
            assert not reply["ok"], reply
        assert settings.read_bytes() == prepared_settings and plugin.exists(), "legacy plugin changed before refusal"

    usable = record_file.read_bytes()
    legacy_backup.write_bytes(original)
    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    backup_bin.write_bytes(b"damaged")
    refuse("prepare", "restore")
    backup_bin.write_bytes(stock_bytes)
    executable.write_bytes(stock_bytes)
    record_file.write_text(json.dumps({**written, "prepared_sha256": stock_sha}))
    refuse("prepare")
    record_file.write_bytes(usable)
    executable.write_bytes(resigned_bytes)
    refuse("prepare")
    settings.write_bytes(original)
    plugin.unlink()
    legacy_backup.unlink()
    executable.write_bytes(prepared_bytes)
    assert run("restore")[0]["ok"] and executable.read_bytes() == stock_bytes
    executable.write_bytes(prepared_bytes)

    # 3. Restore returns byte-identical original executable and is idempotent.
    restored, repeated = run("restore", "restore")
    assert restored["ok"] and repeated["ok"], (restored, repeated)
    assert json.loads(record_file.read_text())["schemaVersion"] == 1
    assert restored["result"]["preparation"] == "stock" and repeated["result"]["preparation"] == "stock"
    assert executable.read_bytes() == stock_bytes

    # 4. Foreign debug-signed executable without MGT record is refused as conflict.
    compile_dummy_target(executable, debug_entitlements=True, identifier=target["bundleIdentifier"])
    foreign_bytes = executable.read_bytes()
    conflict_status, = run("status")
    assert conflict_status["result"]["preparation"] == "conflict", conflict_status
    offers(conflicting, conflicting, conflicting)
    prepare, restore = run("prepare", "restore")
    assert prepare["error"]["presentation"] == "host.preparation.error.noMatchingBackup", prepare
    assert restore["error"]["presentation"] == "host.preparation.error.noOriginalBackup", restore
    assert executable.read_bytes() == foreign_bytes
    executable.write_bytes(stock_bytes)

    # 5. Legacy Unity plug-in installation is detected as repair and cleanly restored or upgraded.
    data_dir = backup_dir.parent.parent
    legacy_backup = data_dir / "unity-plugin/v1" / f"{hashlib.sha256(original).hexdigest()}.original"
    legacy_backup.parent.mkdir(parents=True, exist_ok=True)
    legacy_backup.write_bytes(original)
    settings.write_bytes(prepared_settings)
    # Actual older library bytes are different from the current Direct helper.
    # A hash-named exact archive is required to authorize their removal.
    historical = b"plugin-old"
    plugin.write_bytes(historical)
    unowned, prepare, restore = run("status", "prepare", "restore")
    assert unowned["result"]["preparation"] == "conflict", unowned
    assert all(not row["ok"] and row["error"]["presentation"] == "daveTheDiver.error.pluginConflict"
               for row in (prepare, restore)), (prepare, restore)
    assert executable.read_bytes() == stock_bytes and settings.read_bytes() == prepared_settings
    assert plugin.read_bytes() == historical and legacy_backup.read_bytes() == original
    old_archive = legacy_backup.parent / f"{hashlib.sha256(historical).hexdigest()}.plugin"
    old_archive.write_bytes(historical)
    legacy_status, = run("status")
    assert legacy_status["result"]["preparation"] == "repair", legacy_status
    offers(None, None, conflicting)
    legacy_restore, = run("restore")
    assert legacy_restore["ok"] and legacy_restore["result"]["preparation"] == "stock", legacy_restore
    assert settings.read_bytes() == original and not plugin.exists()
    assert old_archive.read_bytes() == historical

    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    upgraded, = run("prepare")
    assert upgraded["ok"] and upgraded["result"]["preparation"] == "prepared", upgraded
    assert settings.read_bytes() == original and not plugin.exists()
    assert run("restore")[0]["result"]["preparation"] == "stock"
    assert executable.read_bytes() == stock_bytes

    # 6. An original whose signature cannot be read may have permissions of its own. It is refused
    # before any change, unlike the stock executable above, whose signature has none.
    signature_magic = b"\xfa\xde\x0c\xc0"
    assert stock_bytes.count(signature_magic) == 1
    unreadable = stock_bytes.replace(signature_magic, bytes(4))
    executable.write_bytes(unreadable)
    declaration["supportedBuild"]["originalExecutableSHA256"] = hashlib.sha256(unreadable).hexdigest()
    manifest.write_text(json.dumps(declaration))
    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    kept = backups()
    refusal, = run("prepare")
    assert not refusal["ok"], refusal
    assert refusal["error"]["presentation"] == "host.preparation.error.permissionsUnreadable", refusal
    assert executable.read_bytes() == unreadable and backups() == kept
    assert settings.read_bytes() == prepared_settings and plugin.read_bytes() == b"plugin-1"


@contextlib.contextmanager
def connected_worker(worker, manifest, home, *, stderr=None):
    """A connected worker, and how to ask it for one reply at a time."""
    with tempfile.TemporaryDirectory(prefix="mgt-ipc-") as session:
        (Path(session) / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=1 << 20, hostPID=os.getpid())))
        process = subprocess.Popen(
            [str(worker), str(manifest), "--game", MODULE.name], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=stderr,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_JSONL_SESSION_V1=session),
        )

        def ask(command, **params):
            ask.count += 1
            request = dict(command=command, id=f"r{ask.count}", params=params)
            process.stdin.write(json.dumps(request).encode() + b"\n")
            process.stdin.flush()
            line = process.stdout.readline()
            return json.loads(line) if line else None

        ask.count = 0
        try:
            connected = ask("connect")
            assert connected["ok"], connected
            yield process, ask
        finally:
            process.kill()
            process.communicate()


def lose_reader(worker, manifest, home, reader):
    """Connect, then have the game kill this worker before it acknowledges an item read."""
    with connected_worker(worker, manifest, home) as (process, ask):
        try:
            reader.write_text(str(process.pid))
            assert ask("observe_items") is None and process.wait(timeout=10) == -signal.SIGKILL
        finally:
            reader.unlink(missing_ok=True)


def journal_row(pid, outcome):
    """The recovery journal for one request to this process."""
    lstart = subprocess.run(
        ["ps", "-p", str(pid), "-o", "lstart="],
        check=True, capture_output=True, text=True, env=dict(os.environ, TZ="UTC", LC_ALL="C"),
    ).stdout.strip()
    return json.dumps({
        "schemaVersion": 1,
        "pid": pid,
        "identity": "ps-utc-v1:" + " ".join(lstart.split()),
        "requests": [{
            "id": "lost-1", "method": "set_feature", "requestId": None,
            "outcome": outcome, "receipt": None if outcome == "unknown" else {"method": "set_feature"},
        }],
    })


def host_deadline(seconds):
    """When the Host stops waiting, on BackendRequestDeadline's clock."""
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW) + int(seconds * 1e9)


def check_unsent_requests(executable, worker, slow_worker, manifest, home, rendezvous):
    """A request that never reached the game does not lock it, and Connect answers while the Host still waits."""
    data = home / "Library/Application Support/MacGamingTrainer/dave_the_diver"
    journal = data / "runtime-recovery.json"
    oxygen = dict(feature="oxygen", enabled=True)
    game = subprocess.Popen([str(executable)])
    try:
        # Too little time is left for a first exchange, so the running game is not touched.
        sockets, rows = set(rendezvous.iterdir()), journal.read_bytes()
        late, = worker_exchange(worker, manifest, home, [dict(command="connect", id="late", deadline=host_deadline(3.5))])
        assert not late["ok"] and late["error"]["code"] == "not_ready", late
        assert set(rendezvous.iterdir()) == sockets and journal.read_bytes() == rows

        # Connect's local journal preflight is not a game operation. A lock
        # failure before any possible bootstrap must be reported definitely.
        lock = journal.with_name(journal.name + ".lock")
        mode = lock.stat().st_mode
        lock.chmod(0)
        try:
            denied, = worker_exchange(worker, manifest, home, [dict(command="connect", id="journal-denied")])
        finally:
            lock.chmod(mode)
        assert not denied["ok"] and denied["error"]["code"] == "recovery_failed", denied
        assert set(rendezvous.iterdir()) == sockets and journal.read_bytes() == rows

        with connected_worker(worker, manifest, home) as (_, ask):
            assert ask("set_feature", feature="oxygen", enabled=False)["ok"]
            # The journal cannot record the request. The setting is put back as well.
            lock = journal.with_name(journal.name + ".lock")
            mode = lock.stat().st_mode
            lock.chmod(0)
            try:
                unrecorded = ask("set_feature", **oxygen)
            finally:
                lock.chmod(mode)
            assert not unrecorded["ok"] and unrecorded["error"]["code"] == "recovery_failed", unrecorded
            status = ask("status")["result"]
            assert status["connected"] and not status["liveRestartRequired"] and "oxygen" not in status["active"] + status["desired"], status
            again = ask("set_feature", **oxygen)
            assert again["ok"] and "oxygen" in again["result"]["active"], again
            disabled = ask("set_feature", feature="oxygen", enabled=False)
            assert disabled["ok"], disabled
            settled_mailbox_record(journal, game.pid, disabled["id"])

            # An earlier request whose result is known: Connect clears its record.
            for read_first in (False, True):
                journal.write_text(journal_row(game.pid, "confirmed"))
                if read_first:
                    assert ask("status")["ok"]
                known = ask("set_feature", **oxygen)
                if read_first:
                    # A fresh read retains the observation, but disables native
                    # write admission. Independent desired intent stays editable.
                    assert known["ok"] and "oxygen" in known["result"]["desired"], known
                else:
                    assert not known["ok"] and known["error"]["code"] == "runtime_unavailable", known
                reconnected = ask("connect")
                assert reconnected["ok"] and ("oxygen" in reconnected["result"]["active"]) == read_first, reconnected
                assert not journal.exists()
                if read_first:
                    assert ask("set_feature", feature="oxygen", enabled=False)["ok"]

        # Connect restores saved settings with a write. It is not sent when the first read used up the time.
        before_slow = journal.read_bytes()
        (data / "fixture-exchange-mode.slow").touch()
        saved, slow = worker_exchange(slow_worker, manifest, home, [
            dict(command="set_feature", id="saved", params=oxygen),
            dict(command="connect", id="slow", deadline=host_deadline(7)),
        ])
        assert saved["ok"] and not slow["ok"] and slow["error"]["code"] == "not_ready", (saved, slow)
        assert journal.read_bytes() == before_slow and not (data / "fixture-exchange-mode.slow").exists()
        with connected_worker(worker, manifest, home) as (_, ask):
            restored = ask("status")["result"]
            assert "oxygen" in restored["active"] and not restored["liveRestartRequired"], restored
            assert ask("set_feature", feature="oxygen", enabled=False)["ok"]

            # An earlier request is still unresolved: this one is refused because of it.
            journal.write_text(journal_row(game.pid, "unknown"))
            blocked = ask("set_feature", **oxygen)
            assert blocked["error"]["code"] == "outcome_unknown" and blocked["error"]["earlierAction"] is True, blocked
    finally:
        game.terminate()
        game.wait(timeout=5)

    # The connection may have reached a game that stopped answering. The worker says so before the Host gives up.
    game = subprocess.Popen([str(executable)])
    try:
        for _ in range(20):
            time.sleep(0.1)
            os.kill(game.pid, signal.SIGSTOP)
            started = time.monotonic()
            stalled, = worker_exchange(worker, manifest, home, [
                dict(command="connect", id="stall", deadline=host_deadline(6))])
            if stalled["error"]["code"] != "not_ready":
                break
            os.kill(game.pid, signal.SIGCONT)  # It was still loading its libraries.
        assert time.monotonic() - started < 6, stalled
        assert stalled["error"]["code"] == "outcome_unknown" and "earlierAction" not in stalled["error"], stalled
    finally:
        game.kill()
        game.wait(timeout=5)



def check_live_pack(root, module, home, fixture_worker, declaration):
    """Reuse the already running real native mailbox fixture through a sealed Pack."""
    shutil.copy2(MODULE / "commands.json", module / "commands.json")
    pack = root / "DaveLivePack"
    pack.mkdir()
    binary = pack / "worker/dave-worker"
    binary.parent.mkdir()
    shutil.copy2(fixture_worker, binary)
    for resource in declaration["appResources"]:
        relative = resource["source"]
        if relative.startswith("@supportedBuild/"):
            actual = MODULE / declaration["supportedBuild"]["referenceDirectory"] / relative.split("/", 1)[1]
        else:
            actual = MODULE / relative
        destination = pack / resource["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        if destination.name == "dave_the_diver.installed_source_hashes.json":
            actual = module / destination.name
        shutil.copy2(actual, destination)
    shutil.copytree(module / "native", pack / "native")
    # The source files used to build the fixture are not Pack resources.
    for path in (pack / "native").iterdir():
        if path.suffix != ".dylib":
            path.unlink()
    tool = compile_build_tool(root / "DaveLivePackTool")
    subprocess.run([str(tool), "emit-pack-manifest", "--manifest", str(module / "module.json"),
                    "--pack-dir", str(pack), "--worker", "worker/dave-worker"], cwd=ROOT, check=True)
    data = home / "Library/Application Support/MacGamingTrainer/dave_the_diver"
    fault = data / "fixture-exchange-mode"
    journal = data / "runtime-recovery.json"

    def report(row):
        assert row["ok"], row
        return row["result"]["workbench"]

    log = root / "DaveLivePack.log"
    with log.open("wb") as errors, connected_worker(binary, pack / "pack.json", home, stderr=errors) as (_, ask):
        reading = ask("status")
        native = reading["result"]
        state = report(reading)
        controls = state["controls"]
        gen = native["generation"]
        assert state["connected"] and state["connectionMode"] == "attachable", state
        assert state["runtimeRevision"] == str(native["runtimeRevision"])
        assert controls["gold"]["value"] == native["values"]["gold"]
        assert controls["goldLock"]["binding"] == {"generation": gen}
        assert controls["battery"]["lockVisible"] is True and controls["itemCount"]["lockVisible"] is False
        assert controls["battery"]["value"] == native["values"]["battery"]
        assert controls["oxygenLevel"]["ceiling"] == native["values"]["oxygenCapacity"]
        assert controls["magazine"]["minimum"] == max(native["baseRounds"], native["values"]["rounds"])
        assert controls["gameSpeed"]["readback"]["value"] == native["values"]["gameSpeed"]
        assert controls["ownedItems"]["resource"]["refreshNeeded"] is True
        # The same native Float must not journal/publish a write. Fault injection
        # at the actual packet publication boundary remains unused, then the
        # genuinely different Float consumes it and is refused.
        original = journal.read_bytes() if journal.exists() else None
        fault.write_text("notSent")
        equivalent = ask("set_value", field="swimSpeed", value=1.00000001, generation=gen)
        assert report(equivalent)["controls"]["swimSpeed"]["value"] == 1
        assert fault.exists() and (journal.read_bytes() if journal.exists() else None) == original
        different = ask("set_value", field="swimSpeed", value=1.25, generation=gen)
        assert not different["ok"] and different["error"]["code"] == "runtime_unavailable" and not fault.exists(), different
        assert ask("connect")["ok"]
        current = ask("status")
        gen = current["result"]["generation"]
        assert report(ask("set_value", field="swimSpeed", value=1.25, generation=gen))["controls"]["swimSpeed"]["value"] == 1.25
        assert report(ask("set_value", field="swimSpeed", value=1, generation=gen))["controls"]["swimSpeed"]["value"] == 1

        inventory_reply = ask("observe_items")
        inventory = report(inventory_reply)["controls"]["ownedItems"]
        assert len(inventory_reply["result"]["items"]["jungleItems"]) == 4094
        rows = inventory["resource"]["items"]
        assert rows["ingredients/1023001"]["value"] == 12
        assert rows["inventory/1015001"]["value"] == 4
        assert rows["ingredients/1020201"]["value"] == 0
        assert inventory["binding"] == {"generation": gen} and inventory["resource"]["refreshNeeded"] is False
        refused = ask("set_item_count", store="ingredients", item=1023001, count=3, generation=gen)
        assert not refused["ok"] and refused["error"]["code"] == "not_ready", refused
        owner = refused["state"]["workbench"]["controls"]["ownedItems"]
        assert owner["resource"]["refreshNeeded"] is True, refused
        # This is the explicit follow-up from Core: first observe the owner,
        # then read the current items. The refused number never becomes stock.
        gen = ask("status")["result"]["generation"]
        retained = report(ask("observe_items"))["controls"]["ownedItems"]
        assert retained["resource"]["refreshNeeded"] is False and retained["resource"]["items"]["ingredients/1023001"]["value"] == 12
        edited = report(ask("set_item_count", store="inventory", item=1015001, count=5000, generation=gen))
        assert edited["controls"]["ownedItems"]["resource"]["items"]["inventory/1015001"]["value"] == 99
        assert report(ask("set_item_count", store="inventory", item=1015001, count=4, generation=gen))[
            "controls"]["ownedItems"]["resource"]["items"]["inventory/1015001"]["value"] == 4
        # A valid scene, specific owner and actual native mutation receipt
        # determine the toggle/notice; no optimistic frontend success.
        enabled = report(ask("set_feature", feature="oxygen", enabled=True))
        assert enabled["controls"]["oxygen"]["active"] is True and enabled["shortcutFeedback"] == "completed"
        released = report(ask("set_feature", feature="oxygen", enabled=False))
        assert released["controls"]["oxygen"]["active"] is False and released["shortcutFeedback"] == "completed"
        frozen = report(ask("set_feature", feature="freezeFish", enabled=True))
        assert frozen["controls"]["freezeFish"]["active"] is True
        assert ask("status")["ok"] and ask("status")["ok"]
        assert ask("set_feature", feature="freezeFish", enabled=False)["ok"]
        original_gold = ask("status")["result"]["values"]["gold"]
        assert ask("set_value", field="gold", value=505050, generation=gen)["ok"]
        assert ask("set_value", field="gold", value=original_gold, generation=gen)["ok"]
        locked = report(ask("set_lock", field="gold", locked=True, generation=gen))
        assert locked["controls"]["goldLock"]["active"] is True
        assert report(ask("set_lock", field="gold", locked=False, generation=gen))["controls"]["goldLock"]["active"] is False
        farm_owner = report(ask("status"))["controls"]["ripenCrops"]["binding"]
        assert farm_owner["generation"] == gen, farm_owner
        farm = report(ask("ripen_crops", **farm_owner))
        assert farm["notice"] == {"text": {"key": "daveTheDiver.feature.ripenCrops.result", "arguments": ["6"]},
                                   "tone": "success"}
        # Another save opens between the last status and the counts, so these counts are not the old save's.
        earlier = report(ask("observe_items"))["controls"]["ownedItems"]
        assert earlier["resource"]["items"]["inventory/1015001"]["value"] == 4
        (root / "save.replaced").touch()
        replaced = ask("observe_items")
        owned = report(replaced)["controls"]["ownedItems"]
        assert not (root / "save.replaced").exists() and "items" not in replaced["result"], replaced["result"].keys()
        assert owned["binding"] != earlier["binding"] and owned["resource"]["items"] == {}, owned
        assert owned["resource"]["refreshNeeded"] is True
        owned = report(ask("observe_items"))["controls"]["ownedItems"]
        assert owned["resource"]["items"]["inventory/1015001"]["value"] == 9 and owned["resource"]["refreshNeeded"] is False, owned
        # Another save was loaded only while the items were counted. Both status reads see the first save.
        # The second time the game cannot say yet which save that is. Its items have no count then, not zero.
        for unnamed in ("", "unnamed"):
            (root / "save.visited").write_text(unnamed)
            visited = ask("observe_items")
            assert not (root / "save.visited").exists() and not visited["result"].get("items"), visited["result"].get("items")
            assert report(visited)["controls"]["ownedItems"]["resource"]["items"] == {}, report(visited)["controls"]["ownedItems"]
            owned = report(ask("observe_items"))["controls"]["ownedItems"]
            assert owned["resource"]["items"]["inventory/1015001"]["value"] == 9 and owned["resource"]["refreshNeeded"] is False, owned
        # The original disposable fixture keeps its proof owner independent
        # from this packaged Worker after the real quit path.
        assert report(ask("quit"))["connected"] is False
    transitions = log.read_text()
    assert "DaveState scene=dive" in transitions and "active=oxygen" in transitions
    assert "DaveState disconnected cause=closed" in transitions
    assert "gold=777" not in transitions and "505050" not in transitions and "saveToken" not in transitions
    assert transitions.count("frozen=4 removedStops=3") == 1, transitions
    assert "drones=empty" in transitions
    print("dave_live_pack_receipts_ok")


def check_cold_connect(worker, root):
    """Verify real ARM64 Mach cold bootstrap against running stock and debug-signed processes."""
    home = root / "cold-home"
    module = root / "cold-module"
    module.mkdir()
    manifest = module / "module.json"
    app = home / "Library/Application Support/Steam/steamapps/common/Dave the Diver/DaveTheDiver.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "Resources/Data").mkdir(parents=True)
    target = dict(processName="DaveColdTarget", bundleIdentifier="com.example.dave-cold")
    executable = app / "MacOS" / target["processName"]
    compile_dummy_target(executable, debug_entitlements=False, identifier=target["bundleIdentifier"])
    stock_bytes = executable.read_bytes()
    stock_sha = hashlib.sha256(stock_bytes).hexdigest()
    stock_uuid = macho_slice_uuid(executable, architecture="arm64", require_filetype=2)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": target["bundleIdentifier"], "CFBundleExecutable": target["processName"],
    }))
    dep = app / "Resources/Data/dep.bin"
    dep.write_bytes(b"cold-dep")
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = dict(
        processName=target["processName"], bundleIdentifier="",
        executablePathSuffix=f"MacOS/{target['processName']}",
    )
    declaration["supportedBuild"]["uuid"] = stock_uuid
    declaration["supportedBuild"]["originalExecutableSHA256"] = stock_sha
    manifest.write_text(json.dumps(declaration))
    stage_worker_localizations(MODULE / "module.json", module)
    reference = module / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {"Resources/Data/dep.bin": hashlib.sha256(b"cold-dep").hexdigest()}}))

    build_fixture_mailbox(module, declaration, cold=True)

    signed_worker = root / "DaveColdWorkerSigned"
    shutil.copy2(worker, signed_worker)
    subprocess.run([
        "codesign", "--force", "--sign", "-", "--timestamp=none",
        "--entitlements", str(MODULE / "signing/trainer-entitlements.plist"),
        str(signed_worker),
    ], check=True, capture_output=True)

    # Exercise the actual Dave worker and Core mailbox with deterministic
    # faults at the packet publication boundary, not synthetic success replies.
    source = (MODULE / "worker/Live/DaveDirect.swift").read_text()
    before = "        guard let mailbox else { "
    packet = "                packet: { _ in Data(frame) }"
    after = "        let result: Result"
    decode = "        do { result = try decode(JSONDecoder().decode([UInt32].self, from: Data(reply.text.utf8))) }"
    assert all(source.count(anchor) == 1 for anchor in (before, packet, after, decode))
    source = source.replace(decode, '''        do {
            if mode == "terminal" { throw WorkerFailure.invalid("fixture incompatible terminal receipt") }
            result = try decode(JSONDecoder().decode([UInt32].self, from: Data(reply.text.utf8)))
        }''')
    locate = "        observedPID = nil"
    assert source.count(locate) == 1
    source = source.replace(locate, '''        // Fixture-only fault: a hot status must not enter cold discovery.
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("fixture-forbid-discovery").path) {
            throw DaveLive.unavailable
        }
''' + locate)
    source = source.replace(before, '''        let fault = directory.appendingPathComponent("fixture-exchange-mode")
        var mode: String?
        if frame.dropFirst(4).prefix(4).contains(where: { $0 != 0 }), FileManager.default.fileExists(atPath: fault.path) {
            mode = try String(contentsOf: fault, encoding: .utf8)
            try FileManager.default.removeItem(at: fault)
            if mode == "missing" { close() } // Drop the idle lease before the guard.
        }
''' + before).replace(packet, '''                packet: { _ in
                    switch mode {
                    case "notSent": throw MailboxFailure.notSent(ESRCH)
                    case "rejected": throw MailboxFailure.rejected(-1, "fixture before publication")
                    case "unacknowledged": throw MailboxFailure.unacknowledged
                    case "restart": throw MailboxFailure.restartRequired
                    case "restartRollback":
                        // Competing prior receipt evidence arrives after this
                        // request's local reservation but before it is sent.
                        // Keep that earlier reservation distinct from our own.
                        let path = directory.appendingPathComponent("runtime-recovery.json")
                        var document = try BackendFiles.json(Data(contentsOf: path))
                        var requests = document["requests"] as! [[String: Any]]
                        let prior: [String: Any] = ["id": "fixture-retained-reservation",
                            "method": "set_feature", "requestId": "fixture-prior-action",
                            "outcome": "unknown", "receipt": NSNull()]
                        requests.insert(prior, at: 0)
                        document["requests"] = requests
                        try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
                            .write(to: path, options: .atomic)
                        // The fixture has already persisted the new desired value.
                        // Deny rollback through its actual private settings lock.
                        try FileManager.default.setAttributes([.posixPermissions: 0],
                            ofItemAtPath: directory.appendingPathComponent("dave-settings.json.lock").path)
                        throw MailboxFailure.restartRequired
                    case "invalid": return Data() // Real Core invalid-request check.
                    default: return Data(frame)
                    }
                }''').replace(after, '''        if mode == "after" { throw WorkerFailure.invalid("fixture after receipt, before ACK") }
        if mode == nil, (try? FileManager.default.removeItem(at: fault.appendingPathExtension("slow"))) != nil {
            Thread.sleep(forTimeInterval: 4.5)
        }
''' + after)
    refusal_worker = root / "DavePublicationFixture"
    # This worker never opens Steam. The launch is the shipped one up to that point.
    launch = (ROOT / "Sources/Backend/WorkerSteamLaunch.swift").read_text()
    assert launch.count('"/usr/bin/open"') == 1
    build_worker(MODULE.name, refusal_worker, optimize=False, source_overrides={
        "DaveDirect.swift": source, "WorkerSteamLaunch.swift": launch.replace("/usr/bin/open", "/usr/bin/true")})
    subprocess.run([
        "codesign", "--force", "--sign", "-", "--timestamp=none",
        "--entitlements", str(MODULE / "signing/trainer-entitlements.plist"),
        str(refusal_worker),
    ], check=True, capture_output=True)

    with tempfile.TemporaryDirectory(prefix="mgt-dave-cold-", dir="/private/tmp") as rendezvous:
        previous_rdv = os.environ.get("MGT_MAILBOX_RENDEZVOUS_DIR")
        os.environ["MGT_MAILBOX_RENDEZVOUS_DIR"] = rendezvous

        def run(*requests):
            return worker_exchange(signed_worker, manifest, home, list(requests))

        try:
            # 1. Stock-signed running process: detected as verified, never injected, diagnostics still work.
            stock_proc = subprocess.Popen([str(executable)])
            try:
                st, diag = run(
                    dict(command="status", id="s1"),
                    dict(command="diagnostics", id="d1"),
                )
                assert st["ok"] and st["result"]["directState"] == "verified", st
                assert not st["result"]["liveAvailable"] and not st["result"]["connected"], st
                assert st["result"]["pid"] == stock_proc.pid, st
                assert diag["ok"], diag
                assert list(Path(rendezvous).iterdir()) == []
                assert executable.read_bytes() == stock_bytes

                # A second copy leaves no game to choose. That says nothing about its files.
                second = subprocess.Popen([str(executable)])
                try:
                    both, refused, opened = worker_exchange(refusal_worker, manifest, home, [
                        dict(command="status", id="b1"), dict(command="connect", id="b2"), dict(command="launch", id="b3")])
                    assert both["ok"] and both["result"]["directState"] == "absent", both
                    assert both["result"]["targetIssue"] == {
                        "key": "host.backend.error.multipleGameProcesses", "arguments": ["DAVE THE DIVER"]}, both
                    assert refused["error"]["code"] == "ambiguous_target", refused
                    assert refused["error"]["presentation"] == both["result"]["targetIssue"]["key"], refused
                    assert opened["error"]["code"] == "game_running", opened
                finally:
                    second.terminate()
                    second.wait(timeout=5)
            finally:
                stock_proc.terminate()
                stock_proc.wait(timeout=5)

            # Steam can open an updated build. Only preparing and connecting need the supported files.
            dep.write_bytes(b"updated")
            changed, opened, refused = worker_exchange(refusal_worker, manifest, home, [
                dict(command="status", id="u1"), dict(command="launch", id="u2"), dict(command="prepare", id="u3")])
            assert changed["result"]["canLaunch"] and opened["ok"], (changed, opened)
            assert refused["error"]["code"] == "incompatible", refused
            dep.write_bytes(b"cold-dep")

            # 2. Prepare debug signature via real worker command, then launch already-running target (Order A).
            prep, = run(dict(command="prepare", id="p1"))
            assert prep["ok"] and prep["result"]["preparation"] == "prepared", prep

            stale_producer = root / "producer.stale"
            proc1 = subprocess.Popen([str(executable)], env=dict(
                os.environ, MGT_DAVE_FIXTURE_REPLACED=str(root / "save.replaced"), MGT_DAVE_FIXTURE_VISITED=str(root / "save.visited"),
                MGT_DAVE_FIXTURE_STALE_PRODUCER=str(stale_producer)))
            try:
                # Discovery must NOT inject or create a mailbox socket.
                disc, = run(dict(command="status", id="s2"))
                assert disc["ok"] and disc["result"]["directState"] == "ready", disc
                assert disc["result"]["liveAvailable"] and not disc["result"]["connected"], disc
                assert disc["result"]["pid"] == proc1.pid, disc
                assert list(Path(rendezvous).iterdir()) == []

                # Cold connect via Arm64MachBootstrap, oxygen lock -> release -> disconnect, warm reconnect.
                conn, lock_on, lock_off, disc_reply, reconn = run(
                    dict(command="connect", id="c1"),
                    dict(command="set_feature", id="f1", params={"feature": "oxygen", "enabled": True}),
                    dict(command="set_feature", id="f2", params={"feature": "oxygen", "enabled": False}),
                    dict(command="disconnect", id="x1"),
                    dict(command="connect", id="c2"),
                )
                assert conn["ok"] and conn["result"]["connected"], conn
                assert "oxygen" in conn["result"]["available"] and "oxygen" not in conn["result"]["active"], conn
                assert lock_on["ok"] and "oxygen" in lock_on["result"]["active"], lock_on
                assert lock_off["ok"] and "oxygen" not in lock_off["result"]["active"], lock_off
                assert disc_reply["ok"] and not disc_reply["result"]["connected"], disc_reply
                assert reconn["ok"] and reconn["result"]["connected"], reconn

                # Saved numeric locks persist across Disconnect -> Connect (same worker and relaunched worker) and clear on Disable All.
                data = home / "Library/Application Support/MacGamingTrainer/dave_the_diver"
                settings = data / "dave-settings.json"
                # On the first status after installation, and after a read that
                # revalidates target discovery, use only the existing lease.
                # The same refusal worker still performs actual native reads.
                with connected_worker(refusal_worker, manifest, home) as (_, ask):
                    forbid = data / "fixture-forbid-discovery"
                    for after_read in (False, True):
                        if after_read:
                            assert ask("observe_items")["ok"]
                        forbid.touch()
                        try:
                            observed = ask("status")
                            assert observed["ok"] and observed["result"]["connected"], observed
                            assert observed["result"]["pid"] == proc1.pid, observed
                        finally:
                            forbid.unlink()

                    # An additional matching game cannot be hidden by a valid
                    # hot lease. A status read itself must retire availability,
                    # not wait for the next attempted write to discover it.
                    second = subprocess.Popen([str(executable)])
                    try:
                        ambiguous = ask("status")
                        assert ambiguous["ok"] and ambiguous["result"]["directState"] == "absent", ambiguous
                        assert not ambiguous["result"]["liveAvailable"] and not ambiguous["result"]["connected"], ambiguous
                        assert ambiguous["result"]["targetIssue"] == {
                            "key": "host.backend.error.multipleGameProcesses", "arguments": ["DAVE THE DIVER"]}, ambiguous
                        refused = ask("connect")
                        assert not refused["ok"] and refused["error"]["code"] == "ambiguous_target", refused
                    finally:
                        second.terminate()
                        second.wait(timeout=5)
                    restored = ask("connect")
                    assert restored["ok"] and restored["result"]["connected"], restored
                    assert restored["result"]["pid"] == proc1.pid, restored
                    assert ask("disconnect")["ok"]
                with connected_worker(signed_worker, manifest, home) as (_, ask):
                    gen = ask("status")["result"]["generation"]
                    locked_gold = ask("set_lock", field="gold", locked=True, generation=gen)
                    edited_gold = ask("set_value", field="gold", value=777, generation=gen)
                    disc_lock = ask("disconnect")
                    same_reconn = ask("connect")
                    disc_again = ask("disconnect")
                assert locked_gold["ok"] and "gold" in locked_gold["result"]["locks"], locked_gold
                assert edited_gold["ok"] and edited_gold["result"]["values"]["gold"] == 777, edited_gold
                assert disc_lock["ok"] and not disc_lock["result"]["connected"], disc_lock
                assert "locks" not in disc_lock["result"], disc_lock
                assert same_reconn["ok"] and "gold" in same_reconn["result"]["locks"], same_reconn
                assert same_reconn["result"]["values"]["gold"] == 777, same_reconn
                assert disc_again["ok"] and not disc_again["result"]["connected"], disc_again
                assert json.loads(settings.read_bytes())["desiredLocks"] == {"gold": 777}, settings.read_text()
                conn_lock, cleared_lock = run(
                    dict(command="connect", id="lk4"),
                    dict(command="disable_all", id="lk5"),
                )
                assert conn_lock["ok"] and "gold" in conn_lock["result"]["locks"], conn_lock
                assert conn_lock["result"]["values"]["gold"] == 777, conn_lock
                assert cleared_lock["ok"] and cleared_lock["result"]["locks"] == [], cleared_lock
                assert json.loads(settings.read_bytes())["desiredLocks"] == {}, settings.read_text()

                # No synthetic frame timer drives this cold game. A real POSTED
                # mutation wakes the consumer, whose exact birth check now says
                # its producer is stale even while the numeric PID is alive.
                with connected_worker(signed_worker, manifest, home) as (_, ask):
                    stale_producer.touch()
                    cancelled = ask("set_feature", feature="oxygen", enabled=True)
                    assert not stale_producer.exists(), "No event-driven claim turn reached the fault"
                    assert not cancelled["ok"] and cancelled["error"]["code"] == "not_ready", cancelled
                with connected_worker(signed_worker, manifest, home) as (_, ask):
                    observed = ask("status")
                    assert observed["ok"] and observed["result"]["connected"], observed
                    assert "oxygen" not in observed["result"]["active"] + observed["result"]["desired"], observed
                    assert ask("disconnect")["ok"]

                # Let the packet finish and discard the Worker without
                # consuming the JSONL reply. The new Worker can prove only
                # that Host request. A distinct new setting remains usable.
                journal = data / "runtime-recovery.json"
                with connected_worker(signed_worker, manifest, home) as (producer, _):
                    send_direct_request(producer, dict(command="set_feature", id="lost-oxygen",
                                                       params=dict(feature="oxygen", enabled=True)), flush=True)
                    lose_settled_reply(producer, journal, proc1.pid, "lost-oxygen")
                wrong, exact, observed, reset = run(
                    dict(command="core.runtime.recover_outcome", id="wrong", params=dict(requestId="other")),
                    dict(command="core.runtime.recover_outcome", id="exact", params=dict(requestId="lost-oxygen")),
                    dict(command="connect", id="reconnect"),
                    dict(command="set_feature", id="reset-oxygen", params=dict(feature="oxygen", enabled=False)),
                )
                assert wrong["ok"] and wrong["result"] == {"requestId": "other", "settled": False}, wrong
                assert exact["ok"] and exact["result"] == {"requestId": "lost-oxygen", "settled": True}, exact
                assert observed["ok"] and "oxygen" in observed["result"]["active"], observed
                assert reset["ok"] and "oxygen" not in reset["result"]["active"], reset
                settled_mailbox_record(journal, proc1.pid, "reset-oxygen")

                check_live_pack(root, module, home, refusal_worker, declaration)

                # The same target can immediately recover from faults proven
                # before publication; the refused setting must not be replayed.
                trigger = data / "fixture-exchange-mode"
                oxygen_on = dict(command="set_feature", id="on", params={"feature": "oxygen", "enabled": True})
                oxygen_off = dict(command="set_feature", id="off", params={"feature": "oxygen", "enabled": False})
                for mode, code in (("invalid", "not_ready"), ("notSent", "runtime_unavailable"),
                                   ("rejected", "runtime_unavailable"), ("missing", "runtime_unavailable"),
                                   ("unacknowledged", "restart_required"), ("restart", "restart_required")):
                    trigger.write_text(mode)
                    initial, refused, status, recovered, on, off = worker_exchange(refusal_worker, manifest, home, [
                        dict(command="connect", id="initial"), dict(oxygen_on, id="refused"),
                        dict(command="status", id="status"), dict(command="connect", id="recovered"), oxygen_on, oxygen_off,
                    ])
                    assert initial["ok"] and "oxygen" not in initial["result"]["active"], initial
                    assert not refused["ok"] and refused["error"]["code"] == code, refused
                    assert not refused["error"].get("earlierAction") and "earlierRequestID" not in refused["error"], refused
                    assert status["ok"] and not status["result"]["liveRestartRequired"], status
                    assert recovered["ok"] and "oxygen" not in recovered["result"]["active"], recovered
                    assert on["ok"] and "oxygen" in on["result"]["active"], on
                    assert off["ok"] and "oxygen" not in off["result"]["active"], off
                    assert not trigger.exists()
                    settled_mailbox_record(journal, proc1.pid, "off")
                    before_read = journal.read_bytes()

                # A prior retained receipt also blocks a read, without calling
                # it a lost result of the new read. A local unacknowledged lease
                # is a definite not-sent failure, not a new unknown action.
                for mode, code in (("unacknowledged", "restart_required"), ("restart", "restart_required")):
                    trigger.write_text(mode)
                    entered, refused, reentered = worker_exchange(refusal_worker, manifest, home, [
                        dict(command="connect", id="read-connect"), dict(command="observe_items", id="refused-read"),
                        dict(command="connect", id="read-reconnect"),
                    ])
                    assert entered["ok"] and reentered["ok"], (entered, reentered)
                    assert not refused["ok"] and refused["error"]["code"] == code, refused
                    assert not refused["error"].get("earlierAction") and "earlierRequestID" not in refused["error"], refused
                    assert journal.read_bytes() == before_read and not trigger.exists()

                # Even a failure putting the previous desired value back must
                # not erase earlier-action uncertainty or leave our unsent
                # command in the recovery journal. Restore the disposable
                # fixture's settings bytes before the next synthetic journey.
                settings = data / "dave-settings.json"
                settings_lock = settings.with_name(settings.name + ".lock")
                original_settings = settings.read_bytes()
                mode = settings_lock.stat().st_mode
                trigger.write_text("restartRollback")
                try:
                    entered, refused = worker_exchange(refusal_worker, manifest, home, [
                        dict(command="connect", id="rollback-connect"), dict(oxygen_on, id="rollback-refused"),
                    ])
                    assert entered["ok"] and not refused["ok"], (entered, refused)
                    error = refused["error"]
                    assert error["code"] == "outcome_unknown" and error["earlierAction"] is True, refused
                    assert error["earlierRequestID"] == "fixture-prior-action", refused
                    assert "could not be restored" in error.get("diagnostic", ""), refused
                    prior = json.loads(journal.read_bytes())
                    assert prior["pid"] == proc1.pid and prior["schemaVersion"] == 4
                    earlier, refusal = prior["requests"]
                    assert earlier == {
                        "id": "fixture-retained-reservation", "method": "set_feature",
                        "requestId": "fixture-prior-action", "outcome": "unknown", "receipt": None,
                    }, prior
                    assert refusal["requestId"] == "rollback-refused" and refusal["outcome"] == "settledRefusal", prior
                    assert not trigger.exists()
                finally:
                    settings_lock.chmod(mode)
                    settings.write_bytes(original_settings)
                    journal.unlink(missing_ok=True)  # Retire only the injected fixture evidence.
                recovered, = worker_exchange(refusal_worker, manifest, home, [dict(command="connect", id="rollback-reconnect")])
                assert recovered["ok"] and "oxygen" not in recovered["result"]["active"], recovered

                # Unresolved journal entry persists across worker restart and blocks connect without replay.
                journal.write_text(journal_row(proc1.pid, "unknown"))
                blocked_status, blocked_connect = run(
                    dict(command="status", id="s3"),
                    dict(command="connect", id="c3"),
                )
                assert blocked_status["ok"] and not blocked_status["result"]["connected"], blocked_status
                assert not blocked_status["result"]["liveRestartRequired"], blocked_status
                assert not blocked_connect["ok"] and blocked_connect["error"]["code"] == "outcome_unknown", blocked_connect
                assert blocked_connect["error"]["earlierAction"] is True, blocked_connect
            finally:
                proc1.terminate()
                proc1.wait(timeout=5)

            # 3. Replacement process retires prior lifetime block and cold-connects cleanly.
            reader = root / "reader.pid"
            proc2 = subprocess.Popen([str(executable)], env=dict(os.environ, MGT_DAVE_FIXTURE_READER=str(reader)))
            try:
                st2, conn2 = run(
                    dict(command="status", id="s4"),
                    dict(command="connect", id="c4"),
                )
                assert st2["ok"] and not st2["result"]["liveRestartRequired"] and st2["result"]["liveAvailable"], st2
                assert conn2["ok"] and conn2["result"]["connected"] and conn2["result"]["pid"] == proc2.pid, conn2

                # The game completed a pure read before its Worker died. A new
                # Worker must be able to reconnect to that same game and read
                # fresh items, without creating mutation recovery evidence.
                before_loss = journal.read_bytes() if journal.exists() else None
                lose_reader(signed_worker, manifest, home, reader)
                kept, inventory, again = run(
                    dict(command="connect", id="c5"),
                    dict(command="observe_items", id="after-lost-read"),
                    dict(command="connect", id="c6"),
                )
                for reply in (kept, again):
                    assert reply["ok"] and reply["result"]["connected"] and reply["result"]["pid"] == proc2.pid, reply
                    assert not reply["result"]["liveRestartRequired"], reply
                assert inventory["ok"] and len(inventory["result"]["items"]["jungleItems"]) == 4094, inventory
                assert (journal.read_bytes() if journal.exists() else None) == before_loss
            finally:
                proc2.terminate()
                proc2.wait(timeout=5)

            # The game's own upkeep can fail between two reads. It then ignores every
            # request, but its lease stays valid. Status must not pass that off as loading.
            upkeep = root / "upkeep.fail"
            tainted_proc = subprocess.Popen([str(executable)], env=dict(os.environ, MGT_DAVE_FIXTURE_UPKEEP=str(upkeep)))
            try:
                with connected_worker(refusal_worker, manifest, home) as (_, ask):
                    trigger.write_text("terminal")
                    unconfirmed = ask("set_feature", feature="oxygen", enabled=True)
                    assert not unconfirmed["ok"] and unconfirmed["error"]["code"] == "outcome_unknown", unconfirmed
                    assert unconfirmed["error"]["completedUnconfirmed"] is True, unconfirmed
                    held = ask("connect")
                    assert held["ok"] and "oxygen" in held["result"]["active"], held
                    previous = json.loads(journal.read_bytes())
                    assert len(previous["requests"]) == 1 and previous["requests"][0]["outcome"] == "unconfirmed", previous
                    assert previous["requests"][0]["requestId"] == "r2" and previous["requests"][0]["ownedMailbox"], previous
                    upkeep.touch()
                    expiry = time.monotonic() + 5
                    while upkeep.exists() and time.monotonic() < expiry:
                        time.sleep(0.01)
                    assert not upkeep.exists(), "The fixture game did not reach another update"
                    tainted = ask("status")
                    assert tainted["ok"] and tainted["result"]["pid"] == tainted_proc.pid, tainted
                    assert tainted["result"]["liveRestartRequired"] and not tainted["result"]["connected"], tainted
                    assert tainted["result"]["statusIssue"] == "restart" and "values" not in tainted["result"], tainted
                    # A new physical upkeep failure must not identify the old,
                    # already ACKed terminal action as a newly lost command.
                    blocked = ask("connect")
                    assert not blocked["ok"] and blocked["error"]["code"] == "restart_required", blocked
                    assert not blocked["error"].get("earlierAction") and "earlierRequestID" not in blocked["error"], blocked
                    assert json.loads(journal.read_bytes()) == previous
                    # Put the saved setting back. No connection is left to send it to.
                    released = ask("set_feature", feature="oxygen", enabled=False)
                    assert released["ok"] and "oxygen" not in released["result"]["desired"], released
            finally:
                tainted_proc.terminate()
                tainted_proc.wait(timeout=5)

            # A fault after a real receipt is not a never-started command.
            # It leaves the journal and fences a later request on this target.
            proc3 = subprocess.Popen([str(executable)])
            try:
                trigger.write_text("after")
                connected, failed, blocked = worker_exchange(refusal_worker, manifest, home, [
                    dict(command="connect", id="initial"), dict(oxygen_on, id="applied"),
                    dict(command="connect", id="blocked"),
                ])
                assert connected["ok"], connected
                assert not failed["ok"] and failed["error"]["code"] == "outcome_unknown", failed
                assert not failed["error"].get("earlierAction", False), failed
                assert not blocked["ok"] and blocked["error"]["code"] == "outcome_unknown", blocked
                assert blocked["error"]["earlierAction"] and blocked["error"]["earlierRequestID"] == "applied", blocked
                pending = json.loads(journal.read_bytes())
                assert pending["pid"] == proc3.pid and len(pending["requests"]) == 1, pending
                record = pending["requests"][0]
                assert record["requestId"] == "applied" and record["outcome"] == "unknown", pending
                assert not trigger.exists()
            finally:
                proc3.terminate()
                proc3.wait(timeout=5)

            check_unsent_requests(executable, signed_worker, refusal_worker, manifest, home, Path(rendezvous))
        finally:
            if previous_rdv is None:
                os.environ.pop("MGT_MAILBOX_RENDEZVOUS_DIR", None)
            else:
                os.environ["MGT_MAILBOX_RENDEZVOUS_DIR"] = previous_rdv
    print("dave_the_diver_cold_connect_ok")


def check_numeric_workbench(products):
    journey, completion = native_numeric_contract(__file__)
    with tempfile.TemporaryDirectory(prefix="mgt-dave-ui-") as scratch:
        directory = Path(scratch)
        home = directory / "home"
        home.mkdir()
        binary = directory / "DaveWorkbenchHost"
        worker = directory / "DaveWorkbenchWorker"
        shutil.copy2(products / "DaveOffline", worker)
        shutil.copy2(products / "DaveHost", binary)
        for language in ("en", "zh-CN"):
            shutil.copytree(products / f"{language}.lproj", directory / f"{language}.lproj")
        declaration = json.loads((MODULE / "module.json").read_bytes())
        declaration["targetApplication"] = declare_fixture_identity(directory, declaration, binary)
        build_fixture_mailbox(directory, declaration, cold=False)
        manifest, packaged_worker = seal_fixture_pack(directory, declaration, worker, name="MountedDavePack")
        with tempfile.TemporaryDirectory(prefix="mgt-dave-", dir="/private/tmp") as rendezvous:
            phase = directory / "numeric-phase.txt"
            result = launch_fixture(
                [str(binary), str(manifest), FixtureWorker(str(packaged_worker)), str(home / "ui.log"), "numeric"],
                journey=journey,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                         MGT_MAILBOX_RENDEZVOUS_DIR=rendezvous,
                         MGT_FIXTURE_PHASE_FILE=str(phase)),
                phase_file=phase, diagnostics=(home / "ui.log",),
                # Bitrise completes this whole UI journey in 13.5-14.6s;
                # a 15s outer cutoff masked a late predicate's own 15s deadline.
                # Leave bounded containment headroom without extending any predicate.
                budgets={"dave_the_diver.workbench": 45.0}, text=True, capture_output=True,
                native_completion=completion,
            )
        if result.returncode:
            raise SystemExit(result.stdout + "\n" + result.stderr)
        assert completion in result.stdout.splitlines(), result.stdout
        print(result.stdout.strip())


with tempfile.TemporaryDirectory(prefix="mgt-dave-host-") as scratch:
    directory = Path(scratch)
    activities = directory / "DaveActivities"
    subprocess.run([
        "xcrun", "clang", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra", "-Werror",
        "-Wno-unused-function", "-I", ROOT / "Native/CommandMailbox",
        MODULE / "tests/fixtures/DaveActivities.c", "-o", activities,
    ], check=True)
    launch_fixture(
        [str(activities)], env=dict(os.environ), check=True,
        journey="dave_the_diver.activities", budgets={"dave_the_diver.activities": 10.0},
    )
    home = directory / "home"
    support = home / "Library/Application Support"
    local = support / "com.nexon.dave/SteamSData"
    remote = support / "Steam/userdata/501/1868140/remote"
    changed = local / "10001/GameSave_00_GD.sav"
    removed = remote / "GameSave_00_GD.sav"
    files = [
        changed, local / "10001/GameSave_00_GD_o.sav", local / "10001/GameSave_00_UO.sav",
        local / "10002/GameSave_00_GD.sav", removed, remote / "GameSave_00_UP.sav",
    ]
    ignored = [
        local / "10001/GameSave_00_GD.sav.bak", local / "10001/GameSave_notes.sav",
        local / "10001-copy/GameSave_00_GD.sav", remote / "other.sav",
        support / "Steam/userdata/501/999/remote/GameSave_00_GD.sav",
    ]
    originals = {file: bytes([i, 255, 0]) for i, file in enumerate(files + ignored)}
    for file, data in originals.items():
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)

    manifest = directory / "module.json"
    declaration = json.loads((MODULE / "module.json").read_text())
    stage_worker_localizations(MODULE / "module.json", directory)
    worker = directory / "DaveOffline"
    build_fixture_worker(ROOT, MODULE.name, worker, optimize=False)
    check_plugin(worker, directory)
    check_cold_connect(worker, directory)
    # Use the fixture worker itself as a running target, then a missing sibling.
    # A real Steam session on the developer machine cannot influence either case.
    running_target = dict(processName=worker.name, bundleIdentifier="",
                          executablePathSuffix=f"{directory.name}/{worker.name}")
    declaration["targetApplication"] = running_target
    manifest.write_text(json.dumps(declaration))
    rejected, = worker_exchange(worker, manifest, home, [dict(command="core.save.backup", id="busy")])
    assert rejected["error"]["code"] == "save_busy", rejected
    declaration["targetApplication"] = dict(processName="DaveAbsent", bundleIdentifier="com.example.dave-absent")
    manifest.write_text(json.dumps(declaration))
    binary = directory / "DaveHost"
    started = time.monotonic()
    build_pack_host(directory, binary, "dave_the_diver_pack_model")
    print(f"Dave shared Host build {time.monotonic() - started:.2f}s", flush=True)
    live_target = declare_fixture_identity(directory, declaration, binary)
    build_fixture_mailbox(directory, declaration, cold=False)
    offline_manifest, offline_worker = seal_fixture_pack(directory, declaration, worker, name="OfflineDavePack")
    launch_fixture(
        [str(binary), str(offline_manifest), FixtureWorker(str(offline_worker)), str(home / "dave.log"), str(changed), str(removed)],
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)), check=True,
        journey="dave_the_diver.offline_saves", budgets={"dave_the_diver.offline_saves": 45.0},
    )
    inventory, = worker_exchange(worker, manifest, home, [dict(command="core.save.list", id="list")])
    snapshot = next(row for row in inventory["result"]["snapshots"] if row["origin"] == "manual")
    stored = Path(snapshot["path"]) / "files/local/10001/GameSave_00_GD.sav"
    assert stored.read_bytes() == originals[changed]
    request = dict(command="core.save.restore", id="restore", params={"snapshotId": snapshot["id"]})
    stopped = manifest.read_text()
    declaration["targetApplication"] = running_target
    manifest.write_text(json.dumps(declaration))
    busy, = worker_exchange(worker, manifest, home, [request])
    assert busy["error"]["code"] == "staged_unavailable", busy
    manifest.write_text(stopped)
    stored.write_bytes(b"damaged")
    invalid, listing = worker_exchange(worker, manifest, home, [request, dict(command="core.save.list", id="list")])
    assert invalid["error"]["code"] == "snapshot_invalid", invalid
    assert listing["result"]["pendingRestore"] is None
    assert changed.read_bytes() == bytes([7, 5, 3]) and not removed.exists()
    for file in files + ignored:
        if file not in (changed, removed):
            assert file.read_bytes() == originals[file], file
    print("dave_the_diver_offline_saves_ok")
    declaration["targetApplication"] = live_target
    live_manifest, live_worker = seal_fixture_pack(directory, declaration, worker, name="LiveDavePack")
    with tempfile.TemporaryDirectory(prefix="mgt-dave-", dir="/private/tmp") as rendezvous:
        launch_fixture(
            [str(binary), str(live_manifest), FixtureWorker(str(live_worker)), str(home / "live.log")],
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                     MGT_MAILBOX_RENDEZVOUS_DIR=rendezvous), check=True,
            journey="dave_the_diver.live", budgets={"dave_the_diver.live": 45.0},
        )
    print("dave_the_diver_live_ok")
    with tempfile.TemporaryDirectory(prefix="mgt-dave-", dir="/private/tmp") as rendezvous:
        quit_home = directory / "quit-home"
        quit_home.mkdir()
        launch_fixture(
            [str(binary), str(live_manifest), FixtureWorker(str(live_worker)), str(quit_home / "quit.log"), "quit"],
            env=dict(os.environ, HOME=str(quit_home), CFFIXED_USER_HOME=str(quit_home),
                     MGT_MAILBOX_RENDEZVOUS_DIR=rendezvous), check=True,
            journey="dave_the_diver.quit", budgets={"dave_the_diver.quit": 15.0},
        )
    print("dave_the_diver_quit_ok")
    check_numeric_workbench(directory)
