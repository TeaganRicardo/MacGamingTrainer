# mgt-test: macos
"""Exercise the Swift Worker against generated assets and independent profile receipts."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))
from deadcells_save_vectors import check_scalar_edit, scalar_slot, slot  # noqa: E402
from fixtures.offline_contract import LEGACY_DEFAULTS as DEFAULTS, migrate_settings, pack_settings  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from module_support import load_manifest  # noqa: E402
from package_app import package_app_resources  # noqa: E402
from portable_worker_fixture import unsupported_game  # noqa: E402
from deadcells_offline_contract import build_offline_fixture, check_isolated_contract  # noqa: E402



def stage(root):
    module = ROOT / "Modules/deadcells"
    package_app_resources(module / "module.json", module, root)
    shutil.copyfile(module / "module.json", root / "module.json")
    build_offline_fixture(root)
    check_isolated_contract(root)


def launch(root, requests, name, *, home=None):
    home = home or root
    (root / "requests.json").write_text(json.dumps(requests))
    launch_fixture(
        [str(root / "host"), FixtureWorker(str(root / "worker")), str(root)], capture_output=True, check=True,
        journey=name, provisional=True, env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
    )
    return json.loads((root / "replies.json").read_bytes())


def check_steam_slots(root, manifest):
    # Identical basenames must not make a Steam slot interchangeable with a
    # local slot or another account. Use different payloads for all three.
    def account(number):
        return {"rootId": "steam", "relativePath": f"{number}/{manifest.steam_app_id}/remote/user_0.dat"}

    local, source, target = {"rootId": "local", "relativePath": "user_0.dat"}, account("003"), account("12")
    keys = [local, source, target]
    originals = [scalar_slot(42), scalar_slot(17), slot(active_scene=True)]
    requests = [
        {"id": "inventory", "command": "save_editor_inventory", "params": {}},
        {"id": "ambiguous", "command": "save_editor_open", "params": {}},
        {"id": "open", "command": "save_editor_open", "params": {"source": source, "target": target}},
        {"id": "stage", "command": "save_editor_stage",
         "params": {"entryId": "progression.deathCells", "operation": "set", "value": 300}},
        {"id": "apply", "command": "save_editor_apply", "params": {}},
    ]
    home = root / "swift"
    with patch.dict(os.environ, {"HOME": str(home), "CFFIXED_USER_HOME": str(home)}):
        roots = {spec.id: Path(spec.path).expanduser() for spec in manifest.save_management.roots}
        paths = [roots[key["rootId"]] / key["relativePath"] for key in keys]
        for path, data in zip(paths, originals, strict=True):
            assert path.is_relative_to(home)
            path.parent.mkdir(parents=True)
            path.write_bytes(data)
        replies = launch(root, requests, "deadcells_swift_steam", home=home)
        inventory, refused, opened, staged, applied = replies
        assert all(row["ok"] for row in (inventory, opened, staged, applied)), replies
        assert inventory["result"] == {"sources": keys, "targets": keys, "defaultSource": None}
        assert not refused["ok"] and refused["error"]["code"] == "invalid_value", refused
        assert refused["error"]["presentation"] == "deadcells.error.invalidValue"
        assert opened["result"]["sourceSHA256"] == hashlib.sha256(originals[1]).hexdigest()
        assert opened["result"]["target"] == target
        assert staged["result"]["actions"][0]["before"] == "17"
        receipt = applied["result"]
        assert receipt["applied"] and receipt["verified"] and receipt["fileCount"] == receipt["changeCount"] == 1
        assert receipt["source"] == {**source, "kind": "currentFile"} and receipt["target"] == target
        assert [path.read_bytes() for path in paths[:2]] == originals[:2]
        installed = paths[2].read_bytes()
        check_scalar_edit(installed)
        assert receipt["installedSHA256"] == hashlib.sha256(installed).hexdigest()
        backup = {"id": "backup", "command": "save_editor_open",
                  "params": {"source": target, "snapshotId": receipt["previousSnapshotId"]}}
        snapshot, = launch(root, [backup], "deadcells_swift_steam_backup", home=home)
        assert snapshot["ok"] and snapshot["result"]["target"] is None, snapshot
        assert snapshot["result"]["sourceSHA256"] == hashlib.sha256(originals[2]).hexdigest()


def check_account_settings(root, manifest):
    options = "dc_options.json"
    preset = "customGameData_0_customPreset_3.json"

    def member(account, name):
        return {"rootId": "steam", "relativePath": f"{account}/{manifest.steam_app_id}/remote/{name}"}

    source, target = "003", "12"
    inputs = {
        (source, options): {"savedAssistMode": {"revealMap": False}, "assistMode": {"revealMap": False}, "extra": "旧"},
        (source, preset): {"startingMoney": 17, "other": [2**64 + 1, True]},
        (target, options): {"showModsUI": True},
        (target, preset): {"startingMoney": 4, "other": "target"},
    }
    expected = {options: {**inputs[source, options], "savedAssistMode": {"revealMap": True}},
                preset: {**inputs[source, preset], "startingMoney": 321}}

    def encoded(value):
        return (json.dumps(value, ensure_ascii=False, indent=2) + "\n").encode()

    requests = []

    def send(command, **params):
        requests.append({"id": str(len(requests)), "command": "save_editor_" + command, "params": params})

    for name, other, field, value in [(options, preset, "assist.revealMap", True),
                                       (preset, options, "custom.startingMoney", 321)]:
        send("open", source=member(source, name), target=member(target, other))
        send("stage", entryId=field, operation="set", value=value)
        send("target", target=member(target, name))
        send("target", target=member(target, other))
        send("apply")
        send("open", source=member(target, name))

    requests.append({"id": "snapshots", "command": "core.save.list", "params": {}})

    home = root / "settings-swift"
    with patch.dict(os.environ, {"HOME": str(home), "CFFIXED_USER_HOME": str(home)}):
        steam = next(Path(spec.path).expanduser() for spec in manifest.save_management.roots if spec.id == "steam")
        assert steam.is_relative_to(home)
        paths = {key: steam / member(*key)["relativePath"] for key in inputs}
        for key, path in paths.items():
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_bytes(encoded(inputs[key]))
        replies = launch(root, requests, "deadcells_swift_account_settings", home=home)
        snapshots = {row["id"]: row for row in replies.pop()["result"]["snapshots"]}
        for start, name in [(0, options), (6, preset)]:
            opened, staged, selected, refused, applied, reopened = replies[start:start + 6]
            assert opened["result"]["target"] == member(source, name)
            assert selected["result"]["target"] == member(target, name)
            assert selected["result"]["review"] == staged["result"] and staged["result"]["count"] == 1
            # An explicit cross-family pick must not abandon the last valid destination or the pending edit.
            assert refused["error"] == {"code": "invalid_value", "presentation": "deadcells.error.invalidValue"}
            receipt = applied["result"]
            assert receipt["applied"] and receipt["verified"] and receipt["changeCount"] == 1
            assert receipt["source"] == {**member(source, name), "kind": "currentFile"}
            assert receipt["target"] == reopened["result"]["target"] == member(target, name)
            digest = hashlib.sha256(encoded(expected[name])).hexdigest()
            assert receipt["installedSHA256"] == reopened["result"]["sourceSHA256"] == digest
            snapshot = snapshots[receipt["previousSnapshotId"]]
            folder = Path(snapshot["path"]) / "files"
            assert snapshot["valid"] and folder.resolve().is_relative_to(home.resolve())
            original = folder / "steam" / member(target, name)["relativePath"]
            assert original.read_bytes() == encoded(inputs[target, name])
            assert paths[source, name].read_bytes() == encoded(inputs[source, name])
            assert paths[target, name].read_bytes() == encoded(expected[name])


with tempfile.TemporaryDirectory(prefix="mgt-worker-offline-") as temporary:
    root = Path(temporary)
    manifest = load_manifest("deadcells").runtime
    stage(root)
    check_steam_slots(root, manifest)
    check_account_settings(root, manifest)
    # The CLI starts a separate worker with a fresh, empty home. No path to
    # the profile fixtures below is supplied to it.
    cli = [sys.executable, "-I", "-B", str(ROOT / "Tools/run_backend.py"),
           "--module", manifest.id, "--implementation", "swift", "--worker", str(root / "worker"), "--request"]
    detached = launch_fixture(
        [*cli, json.dumps({"command": "pack_set_desired", "params": {"control": "gameSpeed", "value": 1.5}})],
        capture_output=True, check=True, journey="native.deadcells_headless", provisional=True,
    )
    report = json.loads(detached.stdout)
    assert report["stateDiff"]["workbench"]["after"]["settings"]["gameSpeed"] == 1.5 and report["cleanShutdown"]
    blocked = launch_fixture(
        [*cli, json.dumps({"command": "pack_launch"})], capture_output=True,
        journey="native.deadcells_headless_refusal", provisional=True,
    )
    assert blocked.returncode == 2 and "steps" not in json.loads(blocked.stdout)
    # Only this Host/Worker path's detached seed-window and replay ordering
    # remain here. The independent isolated contract owns profile and save
    # transactions.
    requests = []
    def send(command, **params):
        requests.append({"id": str(len(requests)), "command": command, "params": params})

    for invalid in (False, 1, None, "true"):
        send("pack_connect", readOnly=invalid)
    send("pack_connect", readOnly=True, pid=17)
    send("pack_status", readOnly=True)
    desired = {**DEFAULTS, "infiniteHealth": True}
    send("pack_restore", **desired)
    send("pack_status")
    original_poll = requests[-1]
    send("pack_set_desired", control="gameSpeed", value=1.5)
    requests.append(original_poll)
    send("pack_restore", **DEFAULTS, money=1)
    send("pack_status")
    replies = launch(root, requests, "deadcells_swift_offline")
    assert all(not row["ok"] for row in replies[:6])
    seeded, poll, edit, replayed, rejected, final = replies[6:]
    assert pack_settings(seeded) == pack_settings(poll) == migrate_settings(desired)
    assert replayed == poll
    assert not rejected["ok"] and rejected["error"]["code"] == "invalid_value"
    assert pack_settings(edit) == pack_settings(final) == migrate_settings({**desired, "gameSpeed": 1.5})
    if sys.platform == "darwin":
        unsupported_game(root / "worker", root / "module.json", root / "other-build-home",
                         "Dead Cells/Dead Cells.app/Contents/MacOS/deadcells", command="pack_status")
    print("Swift Dead Cells offline worker: isolated save/profile contract and detached replay")
