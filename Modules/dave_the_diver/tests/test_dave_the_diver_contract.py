"""Portable checks for the offline inventory and the installation comparison."""

import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import struct
import sys
import tempfile
import uuid

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(MODULE / "tools"), str(ROOT / "tests"), str(ROOT / "Tools")]

from diagnostics_report_contract import assert_diagnostic_report  # noqa: E402
from headless_worker import WorkerSession  # noqa: E402
from fixture_worker_build import build_fixture_worker
from build_support_fixture import compile_build_tool
from macho_uuid import CPU_TYPE_ARM64, LC_UUID, MH_MAGIC_64
from module_contract_helpers import check_pack_contract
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



def check_declared_pack(root, worker, declaration):
    """The emitted pack manifest and actual compiled Dave Worker, not a fake report."""
    source = root / "pack-source"
    source.mkdir()
    manifest = source / "module.json"
    manifest.write_text(json.dumps(declaration))
    shutil.copy2(MODULE / "commands.json", source / "commands.json")
    pack = root / "pack"
    pack.mkdir()
    binary = pack / "worker/dave-worker"
    binary.parent.mkdir()
    shutil.copy2(worker, binary)
    for resource in declaration["appResources"]:
        relative = resource["source"]
        if relative.startswith("@supportedBuild/"):
            actual = MODULE / declaration["supportedBuild"]["referenceDirectory"] / relative.split("/", 1)[1]
        else:
            actual = MODULE / relative
        destination = pack / resource["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(actual, destination)
    for library in declaration["nativeLibraries"]:
        native = source / library["source"]
        native.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(MODULE / library["source"], native)
        # This portable fixture never connects to a game or executes a native
        # library. The mounted Mac journey builds/signs the real native pack.
        inert = pack / "native" / library["filename"]
        inert.parent.mkdir(parents=True, exist_ok=True)
        inert.write_bytes(b"offline native placeholder")
    tool = compile_build_tool(root / "pack-tool")
    subprocess.run([str(tool), "emit-pack-manifest", "--manifest", str(manifest), "--pack-dir", str(pack),
                    "--worker", "worker/dave-worker"], cwd=ROOT, check=True)
    manifest = pack / "pack.json"
    rules = {row["name"]: row for row in json.loads(manifest.read_bytes())["commands"]}
    assert rules["quit"]["requiresTargetOwnership"] is True and rules["quit"]["requiresTrustedTarget"] is False
    for name in ("prepare", "restore"):
        assert rules[name]["requiresTargetOwnership"] is True
        assert rules[name]["requiresTrustedTarget"] is False
        assert rules[name]["supportsOfflineIntent"] is False
    scene = rules["observe_scene"]
    assert scene["pureObservation"] and not scene["requiresTargetOwnership"] and not scene["requiresTrustedTarget"]
    workbench = json.loads((pack / "workbench.json").read_bytes())
    assert workbench["session"]["refreshAfterSaveRestore"] is True
    assert workbench["session"]["refresh"]["command"] == "status"
    assert '"observe_scene"' not in json.dumps(workbench)
    home = root / "pack-home"
    commands = [
        ("status", {}), ("observe_scene", {}), ("observe_scene", {"unexpected": True}), ("connect", {}),
        ("set_feature", {"feature": "oxygen", "enabled": True}),
        ("set_feature", {"feature": "keepMenuPortions", "enabled": True}),
        ("set_multiplier", {"feature": "moneyMultiplier", "value": 2.5}),
        ("set_game_speed", {"value": 1.5}),
        ("set_lock", {"field": "gold", "locked": True}),
        ("set_item_count", {"store": "ingredients", "item": 1020201, "count": 3}),
        ("observe_items", {}), ("diagnostics", {}), ("status", {}),
        ("quit", {}), ("status", {}),
    ]
    rows = worker_exchange(binary, manifest, home, [
        dict(id=str(i), command=command, params=params)
        for i, (command, params) in enumerate(commands)
    ])
    status, legacy, invalid, connect, oxygen, portions, gain, speed, lock, items, observe, diagnostics, before, quit, final = rows
    def report(row):
        assert row["ok"], row
        return row["result"]["workbench"]
    baseline = report(status)
    assert report(legacy) == baseline and "saveSources" not in legacy["result"]
    assert not invalid["ok"] and invalid["error"]["code"] == "invalid_request"
    controls = baseline["controls"]
    assert baseline["connectionMode"] == "offlineOnly" and not baseline["connected"]
    assert set(baseline["sessionIssues"]) >= {"connect", "disconnect", "launch"}
    assert controls["gold"].get("value") is None and controls["goldLock"].get("value") is None
    # No verified compatible installation in this portable fixture: an
    # absent process alone cannot authorize future native value writes.
    assert all("preEntry" not in control for control in controls.values())
    assert controls["battery"]["lockVisible"] is False and controls["itemCount"]["lockVisible"] is True
    assert controls["ownedItems"]["resource"]["items"] == {} and controls["ownedItems"]["resource"]["refreshNeeded"] is False
    assert not connect["ok"] and not lock["ok"] and not items["ok"] and not observe["ok"]
    assert report(oxygen)["shortcutFeedback"] == "deferred" and report(oxygen)["controls"]["oxygen"]["value"] is True
    assert report(portions)["controls"]["keepMenuPortions"]["value"] is True
    assert report(gain)["controls"]["moneyMultiplierRate"]["value"] == 2.5 and report(gain)["controls"]["moneyMultiplier"]["value"] is False
    assert report(speed)["shortcutFeedback"] == "deferred"
    assert report(speed)["controls"]["gameSpeed"]["value"] == 1.5
    for state in (baseline, report(speed), report(final)):
        assert state["controls"]["gameSpeed"]["readback"] == {"kind": "setting"}
    assert len(assert_diagnostic_report(diagnostics)["checks"]) == 2
    assert report(before)["controls"]["keepMenuPortions"]["value"] is True
    assert report(quit)["controls"]["oxygen"]["value"] is False
    assert report(final)["controls"]["gameSpeed"]["value"] == 1
    assert report(final)["controls"]["moneyMultiplierRate"]["value"] == 2
    assert report(final)["controls"]["keepMenuPortions"]["value"] is False

    # A prior terminal uncertainty is not a queue of writes and does not
    # prevent independent durable settings or local teardown. Exercise the
    # same emitted pack Worker and retain the byte-exact earlier action.
    settings, = home.rglob("dave-settings.json")
    recovery = settings.with_name("runtime-recovery.json")
    evidence = json.dumps(dict(schemaVersion=3, pid=4242, identity="fixture-owner", requests=[
        dict(id="earlier-row", method="water_crops", requestId="earlier",
             outcome="unconfirmed", receipt=dict(ackSequence=3))
    ]), sort_keys=True).encode()
    recovery.write_bytes(evidence)
    actions = [
        ("set_game_speed", {"value": 1.5}), ("local_disconnect", {}),
        ("local_disable_all", {}), ("set_feature", {"feature": "oxygen", "enabled": True}),
        ("local_quit", {}), ("status", {}),
    ]
    first, detach, disabled, enabled, quit_local, after = worker_exchange(binary, manifest, home, [
        dict(id=f"local-{i}", command=command, params=params) for i, (command, params) in enumerate(actions)
    ])
    assert report(first)["controls"]["gameSpeed"]["value"] == 1.5
    assert report(detach)["controls"]["gameSpeed"]["value"] == 1.5 and not report(detach)["connected"]
    assert report(disabled)["controls"]["gameSpeed"]["value"] == 1
    assert report(enabled)["controls"]["oxygen"]["value"] is True
    assert report(quit_local)["controls"]["oxygen"]["value"] is False
    assert any(issue["id"] == "daveTheDiver.recovery" for issue in report(after)["currentIssues"])
    assert recovery.read_bytes() == evidence
    for name in ("local_disconnect", "local_disable_all", "local_quit"):
        assert rules[name]["requiresTrustedTarget"] is False
    recovery.unlink()

    # The page names unreadable settings for as long as they are unreadable.
    readable = settings.read_bytes()
    for content, expected in ((b"{unreadable", [{"id": "daveTheDiver.settingsUnavailable",
                                                "text": {"key": "daveTheDiver.status.settings", "arguments": []}}]), (readable, [])):
        settings.write_bytes(content)
        page = report(worker_exchange(binary, manifest, home, [dict(id="settings", command="status")])[0])
        assert page["currentIssues"] == expected, page["currentIssues"]
        assert (page["controls"]["oxygen"].get("issue", {}).get("key") == "daveTheDiver.status.settings") == bool(expected), page["controls"]["oxygen"]
        assert settings.read_bytes() == content

    # Every switch and action on the page names its own command.
    rows = [row for section in json.loads((pack / "workbench.json").read_bytes())["sections"]
            for group in section["groups"] for row in group.get("rows", [])]
    toggles = {row["id"]: row["action"] for row in rows if row["kind"] == "toggle"}
    assert {"perfectServiceResult", "fishFarmIgnoreDensity"} <= toggles.keys()
    assert all(action == {"command": "set_feature", "params": {"feature": id}, "valueParam": "enabled"}
               for id, action in toggles.items() if "Multiplier" not in id), toggles
    actions = {row["id"]: row["action"]["command"] for row in rows if row["id"] in ("waterCrops", "ripenCrops", "breedFish")}
    assert actions == {"waterCrops": "water_crops", "ripenCrops": "ripen_crops", "breedFish": "breed_fish"}, actions
    # The Worker constructs these receipt keys from the action name. A
    # literal-key scan cannot tell whether the localized count survived.
    for language in ("en", "zh-CN"):
        entries = json.loads((pack / f"{MODULE.name}.{language}.json").read_bytes())["entries"]
        for name in actions:
            key = f"daveTheDiver.feature.{name}.result"
            assert "{0}" in entries.get(key, ""), (language, key)

    # RuntimePackJSON uses the validated schema marker even under a different
    # filename. Moving the exact manifest must not silently select legacy.
    alternate = pack / "verified.json"
    manifest.rename(alternate)
    try:
        renamed, = worker_exchange(binary, alternate, home, [dict(id="renamed", command="status")])
        assert report(renamed)["connectionMode"] == "offlineOnly", renamed
    finally:
        alternate.rename(manifest)
    print("dave_declared_pack_worker_ok")


def check_inventory(root):
    home = root / "home"
    worker = root / "worker"
    build_fixture_worker(ROOT, MODULE.name, worker, optimize=False)

    # Inventory checks must not discover a real running game.
    manifest = root / "module.json"
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = dict(processName="DaveAbsent", bundleIdentifier="com.example.dave-absent")
    manifest.write_text(json.dumps(declaration))
    check_declared_pack(root, worker, declaration)

    def exchange(*commands):
        return worker_exchange(worker, manifest, home,
                               [dict(command=name, id=str(i)) for i, name in enumerate(commands)])

    hello, status, connect, edit = exchange("hello", "status", "connect", "save_editor_apply")
    assert hello["result"]["game"]["saveManagement"] == {
        "supported": True, "hotBackup": False, "restorePolicy": "stoppedOnly", "stagedRestore": False,
    }
    assert not status["result"]["connected"] and "workbench" not in status["result"]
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
    # The legacy scene read must still work when status cannot enumerate saves.
    unsafe, legacy = exchange("status", "observe_scene")
    assert unsafe["error"]["code"] == "save_unsafe", unsafe
    assert legacy["ok"] and not legacy["result"]["connected"] and "saveSources" not in legacy["result"]
    assert outside.read_bytes() == b"untouched"


check_pack_contract("dave_the_diver", namespace="daveTheDiver")
with tempfile.TemporaryDirectory(prefix="mgt-dave-offline-") as scratch:
    check_install(Path(scratch))
    check_inventory(Path(scratch))
print("dave_the_diver_contract_ok")
