"""Portable checks for the offline inventory and the installation comparison."""

import hashlib
import json
from pathlib import Path
import plistlib
import struct
import sys
import tempfile
import uuid

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(MODULE / "tools"), str(ROOT / "tests"), str(ROOT / "Tools")]

from diagnostics_report_contract import assert_diagnostic_report  # noqa: E402
from headless_worker import WorkerSession  # noqa: E402
from swiftpm_worker_build import build_swiftpm_worker
from macho_uuid import CPU_TYPE_ARM64, LC_UUID, MH_MAGIC_64
from module_contract_helpers import (
    check_command_contract_codegen, check_module_localization,
    check_module_test_isolation, check_single_module_production_isolation,
)
from portable_worker_fixture import worker_exchange
from verify_install import inspect, steam_fields


def check_install(root):
    module = root / "module"
    reference = module / "evidence"
    reference.mkdir(parents=True)
    app = root / "common/Test Game/DaveTheDiver.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "example.dive", "CFBundleExecutable": "Dive", "CFBundleShortVersionString": "sample",
    }))
    image_id = uuid.uuid4()
    image = (struct.pack("<8I", MH_MAGIC_64, CPU_TYPE_ARM64, 0, 2, 1, 24, 0, 0)
             + struct.pack("<2I", LC_UUID, 24) + image_id.bytes)
    (app / "MacOS/Dive").write_bytes(image)
    metadata = app / "metadata.dat"
    metadata.write_bytes(b"metadata")
    (reference / "installed_source_hashes.json").write_text(json.dumps({
        "target": {"gameVersion": "sample", "steamBuild": "88"},
        "files": {"metadata.dat": hashlib.sha256(metadata.read_bytes()).hexdigest()},
    }))
    (module / "module.json").write_text(json.dumps({
        "id": "module", "steamAppId": "50",
        "targetApplication": {"processName": "Dive", "bundleIdentifier": "example.dive"},
        "supportedBuild": {"architecture": "arm64", "uuid": str(image_id).upper(),
                           "originalExecutableSHA256": hashlib.sha256(image).hexdigest(),
                           "steamBuildID": "88", "buildVersion": "sample", "referenceDirectory": "evidence"},
    }))
    steam = root / "appmanifest_50.acf"
    steam.write_text('''"AppState"
{
    "appid" "50"
    "buildid" "88"
    "installdir" "Test Game"
    "TargetBuildID" "89"
    "InstalledDepots"
    {
        "buildid" "90"
    }
}''')
    match = inspect(root, module)
    assert match["differences"] == [] and match["pendingSteamBuildID"] == "89", match
    metadata.write_bytes(b"different")
    assert inspect(root, module)["differences"] == ["metadata.dat"]
    steam.write_text(steam.read_text().replace('"88"', '"89"'))
    updated = inspect(root, module)
    assert updated["pendingSteamBuildID"] is None and "steamBuildID" in updated["differences"]
    steam.write_text(steam.read_text().replace("Test Game", "../escape"))
    try:
        steam_fields(steam)
    except ValueError:
        pass
    else:
        raise AssertionError("accepted a Steam directory outside common")


def check_inventory(root):
    home = root / "home"
    worker = root / "worker"
    build_swiftpm_worker(ROOT, None, MODULE.name, worker, optimize=False)

    # Inventory checks must not discover a real running game.
    manifest = root / "module.json"
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = dict(processName="DaveAbsent", bundleIdentifier="com.example.dave-absent")
    manifest.write_text(json.dumps(declaration))

    def exchange(*commands):
        return worker_exchange(worker, manifest, home,
                               [dict(command=name, id=str(i)) for i, name in enumerate(commands)])

    hello, status, connect, edit = exchange("hello", "status", "connect", "save_editor_apply")
    assert hello["result"]["game"]["saveManagement"] == {
        "supported": True, "hotBackup": False, "restorePolicy": "stoppedOnly", "stagedRestore": False,
    }
    assert not status["result"]["connected"]
    assert [item["status"] for item in status["result"]["saveSources"]] == ["unknown", "unknown"]
    assert not connect["ok"] and not edit["ok"]
    assert not status["result"]["liveAvailable"] and not status["result"]["canLaunch"]
    launch, reset = exchange("launch", "disable_all")
    assert not launch["ok"] and reset["ok"] and reset["result"]["desired"] == []
    invalid, unknown, offline, freeze, lock, observed, cleared = worker_exchange(worker, manifest, home, [
        dict(id="numeric", command="set_feature", params=dict(feature="oxygen", enabled=1)),
        dict(id="other", command="set_feature", params=dict(feature="coins", enabled=True)),
        dict(id="offline", command="set_feature", params=dict(feature="ammo", enabled=True)),
        dict(id="freeze", command="set_feature", params=dict(feature="freezeFish", enabled=True)),
        dict(id="lock", command="set_lock", params=dict(field="gold", locked=True)),
        dict(id="observe", command="status"),
        dict(id="clear", command="reset_desired"),
    ])
    assert invalid["error"]["code"] == unknown["error"]["code"] == "invalid_request"
    assert offline["result"]["desired"] == ["ammo"]
    assert freeze["result"]["desired"] == ["ammo", "freezeFish"]
    assert lock["error"]["code"] == "runtime_unavailable"
    assert observed["result"]["desired"] == ["ammo", "freezeFish"]
    assert not observed["result"]["connected"] and not observed["result"].get("active")
    assert cleared["result"]["desired"] == []
    local = home / "Library/Application Support/com.nexon.dave/SteamSData/910001"
    local.mkdir(parents=True)
    for name in ("GameSave_02_GD.sav", "GameSave_02_PZ.sav", "GameSave_02_PZ_o.sav", "GameSave_02_PZ.sav.old"):
        (local / name).write_bytes(b"opaque")
    status, report = exchange("status", "diagnostics")
    rows = status["result"]["saveSources"]
    diagnostic = assert_diagnostic_report(report)
    assert rows == diagnostic["checks"]
    assert diagnostic["state"]["desired"] == status["result"]["desired"]
    assert diagnostic["supportedBuild"] == json.loads((MODULE / "module.json").read_text())["supportedBuild"]
    identity = {key: hello[key] for key in ("gameID", "protocolVersion", "moduleProtocolVersion")}
    identity["backendVersion"] = hello["result"]["backendVersion"]
    assert all(report[key] == identity[key] for key in ("gameID", "protocolVersion", "moduleProtocolVersion")), report
    assert {key: report["result"]["diagnostics"].get(key) for key in identity} == identity, report
    assert [row["detailArguments"] for row in rows] == [["3", "1"], []]
    assert "910001" not in json.dumps(report) and str(home) not in json.dumps(report)
    # A running Worker must not report the supported build from a newer
    # manifest installed after its handshake. Test only the disposable copy.
    original_manifest = manifest.read_bytes()
    replaced = json.loads(original_manifest)
    replaced["supportedBuild"]["steamBuildID"] = "replacement-after-worker-start"
    with WorkerSession([str(worker), str(manifest), "--game", MODULE.name], home=home, manifest=manifest) as session:
        assert session.send(dict(id="identity-hello", command="hello"))["ok"]
        replacement = manifest.with_suffix(".replacement")
        replacement.write_text(json.dumps(replaced))
        replacement.replace(manifest)
        try:
            stable = assert_diagnostic_report(session.send(dict(id="identity-report", command="diagnostics")))
            assert stable["supportedBuild"] == declaration["supportedBuild"], (
                "running Worker reported replacement manifest", stable["supportedBuild"])
        finally:
            manifest.write_bytes(original_manifest)
    outside = home / "unrelated"
    outside.write_bytes(b"untouched")
    (local / "GameSave_00_UP.sav").symlink_to(outside)
    unsafe, = exchange("status")
    assert unsafe["error"]["code"] == "save_unsafe", unsafe
    assert outside.read_bytes() == b"untouched"


check_command_contract_codegen(MODULE.name)
check_module_localization(MODULE.name, expected_namespace="daveTheDiver", check_swift_cjk=True)
errors = check_single_module_production_isolation(ROOT, MODULE.name) + check_module_test_isolation(ROOT, MODULE.name)
assert not errors, errors
with tempfile.TemporaryDirectory(prefix="mgt-dave-offline-") as scratch:
    check_install(Path(scratch))
    check_inventory(Path(scratch))
print("dave_the_diver_contract_ok")
