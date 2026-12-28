# mgt-test: macos
"""Exercise the Swift Worker against generated assets and independent profile receipts."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile
from unittest.mock import patch
import zlib

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "tests"))
from diagnostics_report_contract import assert_diagnostic_report  # noqa: E402
from deadcells_save_vectors import check_scalar_edit, scalar_slot, slot  # noqa: E402
from fixtures.offline_contract import LEGACY_DEFAULTS as DEFAULTS, FLAGS, migrate_settings, pack_control, pack_settings, pak  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from manifest_contract import HOST_PROTOCOL_VERSION, MINIMUM_HOST_PROTOCOL_VERSION  # noqa: E402
from module_support import load_manifest  # noqa: E402
from package_app import package_app_resources  # noqa: E402
from deadcells_offline_contract import build_offline_fixture, check_isolated_contract  # noqa: E402


def database():
    rows = {
        "hero": [{"props": {
            "heroLife": 2**53 + 1, "runSpd": 0.25, "rallyPerHit": 0.2, "gravityFactor": 1.2, "onHitGlobalShield": 5,
        }, "skills": [
            {"skill": "DodgeRoll", "cooldown": 0.4, "props": {"power": 0.8}},
            {"skill": "HealFlask", "cooldown": 0.5, "props": {"power": 0.6}},
            {"skill": "JumpBeheaded", "props": {"power": 0.4}},
        ]}],
        "weapon": [{"strikeChain": [{"power": [25, 35, -1, -0.0], "coolDown": 0.25, "critMul": 2, "animSpd": 1.25}]}],
        "mob": [{"life": 200, "skill": [{"power": 5, "coolDown": 4}], "newSkill": [{"power": 8, "cooldown": 2}],
                 "props": {"moveSpeedMul": 0.5}}],
        "item": [{"group": 3, "castCD": 12, "moneyCost": 21, "cellCost": 24,
                  "commonProps": {"ammo": 10, "ammoRecoveryTick": 2, "ammoRecoveryStart": 3}},
                 {"group": 8, "castCD": 10}],
        "difficulty": [{"goldRatio": 1, "cellDropMultiplier": 2, "fountainLockLevel": 3, "exitsLocked": True,
                        "carriedInfection": 2},
                       {"fountainLockLevel": None, "exitsLocked": None, "carriedInfection": None},
                       {"other": None}],
        "blueprintDrop": [{"chance": 0.2}],
        "level": [{"tripleUps": 1, "doubleUps": 0, "baseLootLevel": 1, "mobDensity": 3, "eliteRoomChance": 0.3,
                   "props": {"timedDoor": 5, "levelTrapFrequency": 1.5}, "nextLevels": [{"gates": 1023}]},
                  {"tripleUps": 0, "doubleUps": 0}],
        "unknown": [{"text": 'title \\"12.3" 中文 true false', "field": None, "number": 2.0}],
    }
    data = {"sheets": [{"name": key, "lines": value} for key, value in rows.items()]}
    return json.dumps(data, separators=(",", ":"), ensure_ascii=False).encode()


def stamped_pak(contents, offset=0):
    # Base asset with a version stamp, wide offset, and an extra nested directory.
    header = bytes(64) + b"\0\1" + struct.pack("<I", 2) + b"\x04lang\1" + bytes(4)
    header += b"\x08data.cdb\2" + struct.pack("<QII", offset, len(contents), zlib.adler32(contents)) + b"DATA"
    return struct.pack("<3sBII", b"PAK", 1, len(header) + 12, len(contents)) + header + contents


# Preserve the existing synthetic parity cases after matching Swift and the
# retired Python implementation. Successful exports pin the complete PAK.
WORKSHOP_GOLDENS = json.loads(Path(__file__).with_name("fixtures").joinpath("workshop_goldens.json").read_bytes())
WORKSHOP_RULES = json.loads((ROOT / "Modules/deadcells/data/workshop/rules.json").read_bytes())
WORKSHOP_SETTINGS = b'{"name":"Mac Gaming Trainer","category":"Gameplay","visibility":"Private"}\n'


def assert_workshop_refusal(actual, request, expected):
    assert actual["ok"] is False and "result" not in actual, (request, actual)
    assert [actual["error"].get(key) for key in ("code", "presentation", "diagnostic")] == expected, (request, actual)


def assert_catalog(actual, request):
    assert actual["id"] == request["id"], (request, actual)
    expected = WORKSHOP_GOLDENS["catalog"][request["id"]]
    if len(expected) == 3:
        assert_workshop_refusal(actual, request, expected)
        return
    assert actual["ok"] and actual["targetScope"] == {"kind": "independent"}, (request, actual)
    payload = actual["result"]
    assert set(payload) == {"sourcePath", "rules"} and payload["sourcePath"] == request["params"]["source"]
    rows = payload["rules"]
    encoded = json.dumps(rows, sort_keys=True, separators=(",", ":")).encode()
    assert [hashlib.sha256(encoded).hexdigest(), len(rows)] == expected, request


def assert_export(actual, request, destination):
    assert actual["id"] == request["id"], (request, actual)
    expected = WORKSHOP_GOLDENS["export"][request["id"]]
    if len(expected) == 3:
        assert_workshop_refusal(actual, request, expected)
        return None

    assert actual["ok"] and actual["targetScope"] == {"kind": "independent"}, (request, actual)
    receipt = actual["result"]
    folder = Path(receipt["folder"])
    assert receipt == {"folder": str(folder), "changed": expected[1], "sourcePath": request["params"]["source"]}
    assert folder.parent == destination and folder.name.startswith("Dead Cells Trainer ")
    assert folder.stat().st_mode & 0o777 == 0o700
    assert {entry.name for entry in folder.iterdir()} == {"settings.json", "res.pak"}
    assert (folder / "settings.json").read_bytes() == WORKSHOP_SETTINGS
    assert hashlib.sha256((folder / "res.pak").read_bytes()).hexdigest() == expected[0], request
    return folder


def profile_path(directory, name):
    return directory / (hashlib.sha256(name.encode()).hexdigest() + ".json")


def seed_profiles(directory):
    directory.mkdir(parents=True)
    for name, version, features in (
        ("Older", 1, {"infiniteHealth": True, "gameSpeed": 7.0}),
        ("Slow", 1, {"infiniteHealth": False, "gameSpeed": 0}),
        ("Broken", 1, {"infiniteHealth": 1, "gameSpeed": 1.0}),
        ("Newer", 9, {}),
        ("BeyondInt", 2**63, {}),
        ("BeyondUInt", 2**64 + 1, {}),
    ):
        raw = {"name": name, "schemaVersion": version, "gameID": "deadcells", "features": features,
               "updatedAt": "2026-01-01T00:00:00+00:00"}
        profile_path(directory, name).write_text(json.dumps(raw))


def profile_requests(send):
    send("pack_status")
    send("pack_restore", **{**DEFAULTS, "infiniteHealth": True})
    send("pack_restore", gameSpeed=1.5)
    send("pack_restore", **{**DEFAULTS, "cellsMultiplier": False})
    send("pack_status")
    # Keep the historical parity request order: health, numeric settings, other flags.
    for key in ("infiniteHealth", *(k for k in DEFAULTS if k not in FLAGS), *FLAGS[1:]):
        initial = DEFAULTS[key]
        value = True if isinstance(initial, bool) else 2.675 if isinstance(initial, float) else 5
        send("pack_set_desired", control=pack_control(key), value=value)
        send("pack_set_desired", control=pack_control(key), value=0 if isinstance(initial, bool) else True)
    for key, values in (("gameSpeed", [0.2499, 0.25, 1.125, 1.135, 1.005, 2.675, 3, 3.0001]),
                        ("cellsMultiplier", [0, 1, 20, 21, 1.1]), ("blueprintDropChance", [-2, -1, 100, 101, 1.1])):
        for value in values:
            send("pack_set_desired", control=pack_control(key), value=value)
    send("pack_set_desired", control="invincible", value=True)
    send("list_profiles")
    send("save_profile", name="  试验  ", shortcuts={"_layoutVersion": 2, "rapidFire": {
        "keyCode": 1, "modifiers": 256, "keyLabel": "S",
    }})
    send("pack_reset_desired")
    send("load_profile", name="试验")
    send("save_profile", name="without shortcuts")
    send("delete_profile", name="without shortcuts")
    send("delete_profile", name="missing")
    send("save_profile", name="../other")
    send("save_profile", name="illegal shortcut", shortcuts=[])
    # Future versions remain listable even when their integer cannot fit a Swift Int.
    for name in ("Older", "Slow", "Newer", "Broken", "absent", "BeyondInt", "BeyondUInt"):
        send("load_profile", name=name)
        send("pack_status")
    for name in ("Newer", "BeyondInt", "BeyondUInt"):
        send("save_profile", name=name)
        send("delete_profile", name=name)
    send("diagnostics")
    send("pack_reset_desired")
    send("pack_status")


def normalize_generated_dates(reply):
    for row in reply.get("result", {}).get("profiles", []):
        if row["name"] in {"试验", "without shortcuts"}:
            assert row.pop("updatedAt")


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


def check_interrupted_members(root, manifest):
    # A whole-save restore must reproduce membership, not overwrite a same-named
    # sibling or discard the only copy of a new account's slot.
    remote = f"003/{manifest.steam_app_id}/remote"
    later = ("steam", f"12/{manifest.steam_app_id}/remote/user_0.dat")
    preset = "customGameData_0_customPreset_3.json"
    original = {
        ("local", "user_0.dat"): scalar_slot(42),
        ("local", "dc_options.json"): b'{"showModsUI":false,"unknown":"local"}',
        ("local", preset): b'{"startingMoney":5,"unknown":42}',
        ("steam", f"{remote}/user_0.dat"): slot(active_scene=True, forge=((1, 2),)),
        ("steam", f"{remote}/dc_options.json"): b'{"savedAssistMode":{"revealMap":true},"other":[7,8]}',
        ("steam", f"{remote}/{preset}"): b'{"startingMoney":19,"unknown":9007199254740993}',
    }
    selected = [key for key in original if key[0] == "steam"]
    interrupted = {**original, **{key: original[key][:6] for key in selected}, later: scalar_slot(17)}

    def identity(key):
        return {"rootId": key[0], "relativePath": key[1]}

    def opens(prefix):
        return [{"id": f"{prefix}-{index}", "command": "save_editor_open", "params": {"source": identity(key)}}
                for index, key in enumerate(selected)]

    home = root / "recovery-swift"
    with patch.dict(os.environ, {"HOME": str(home), "CFFIXED_USER_HOME": str(home)}):
        roots = {spec.id: Path(spec.path).expanduser() for spec in manifest.save_management.roots}
        assert all(folder.is_relative_to(home) for folder in roots.values())
        paths = {key: roots[key[0]] / key[1] for key in interrupted}
        for key, content in original.items():
            paths[key].parent.mkdir(parents=True, exist_ok=True)
            paths[key].write_bytes(content)

        def run(phase, requests):
            return launch(root, requests, "deadcells_swift_recovery_" + phase, home=home)

        inventory, backup = run("backup", [
            {"id": "inventory", "command": "save_editor_inventory", "params": {}},
            {"id": "backup", "command": "core.save.backup", "params": {"name": "Before"}},
        ])
        assert inventory["result"]["sources"] == [identity(key) for key in sorted(original)]
        saved = backup["result"]["operation"]
        assert saved["valid"] and saved["fileCount"] == len(original)

        # The listed account disappears. Same-named local members are not
        # substitutes for an explicit source, even with a unique default.
        def live_members():
            return {key: (paths[key].read_bytes(), paths[key].stat().st_mtime_ns) for key in original}

        before = live_members()
        folder = roots["steam"] / remote
        parked = folder.rename(home / "parked")
        current, *missing = run("missing", [
            {"id": "inventory", "command": "save_editor_inventory", "params": {}},
            *opens("missing"),
        ])
        assert current["result"]["defaultSource"] == identity(("local", "user_0.dat"))
        assert len(missing) == len(selected)
        for row in missing:
            assert not row["ok"] and row["error"]["code"] == "invalid_value", row
            assert row["error"]["presentation"] == "deadcells.error.invalidValue", row
        assert not folder.exists()
        parked.rename(folder)
        assert live_members() == before

        # Simulate interrupted source writes between sessions, never a second writer.
        for key in [*selected, later]:
            paths[key].parent.mkdir(parents=True, exist_ok=True)
            paths[key].write_bytes(interrupted[key])
        refused = run("interrupted", opens("incomplete"))
        for row in refused:
            assert not row["ok"] and row["error"]["code"] == "invalid_value", row
            assert row["error"]["presentation"] == "deadcells.error.invalidValue", row
        assert {key: path.read_bytes() for key, path in paths.items()} == interrupted
        restored, inventory, *reopened = run("restore", [
            {"id": "restore", "command": "core.save.restore", "params": {"snapshotId": saved["id"]}},
            {"id": "inventory", "command": "save_editor_inventory", "params": {}},
            *opens("recovered"),
        ])
        receipt = restored["result"]["operation"]
        assert receipt["restored"] and receipt["snapshotId"] == saved["id"]
        assert inventory["result"]["sources"] == [identity(key) for key in sorted(original)]
        assert not paths[later].exists()
        assert {key: paths[key].read_bytes() for key in original} == original
        for key, row in zip(selected, reopened, strict=True):
            assert row["ok"] and row["result"]["target"] == identity(key), row
            assert row["result"]["sourceSHA256"] == hashlib.sha256(original[key]).hexdigest()
        snapshots = {row["id"]: row for row in restored["result"]["snapshots"]}
        for identifier, expected in [(saved["id"], original), (receipt["previousSnapshotId"], interrupted)]:
            snapshot = snapshots[identifier]
            folder = Path(snapshot["path"]) / "files"
            assert snapshot["valid"] and folder.resolve().is_relative_to(home.resolve())
            assert {p.relative_to(folder).as_posix(): p.read_bytes() for p in folder.rglob("*") if p.is_file()} == {
                f"{account}/{name}": content for (account, name), content in expected.items()
            }


with tempfile.TemporaryDirectory(prefix="mgt-worker-offline-") as temporary:
    root = Path(temporary)
    source = root / "res.pak"
    original = stamped_pak(database())
    source.write_bytes(original)
    target = root / "导出"
    target.mkdir()
    previous = target / "Dead Cells Trainer existing"
    previous.mkdir()
    (previous / "res.pak").write_bytes(b"keep me")
    requests = []

    def send(command, **params):
        requests.append({"id": str(len(requests)), "command": command, "params": params})

    def export(changes, destination=target):
        send("export_workshop", source=str(source), changes=changes, destination=str(destination))

    send("hello")
    send("workshop_catalog", source=str(source))
    export({
        rule["name"]: True if rule["operation"] in {"clear", "runeGates", "bossGates"} else rule["maximum"]
        for rule in WORKSHOP_RULES
    })
    requests.append(requests[-1])  # Exactly once: reusing this id must not create another folder.
    export({"weaponDamage": 0.5, "shopPrices": 0, "skillCooldown": 0.5, "health": 1})
    for invalid in ({}, {"noSuchRule": True}, {"health": 1}, {"health": True}, {"health": 40},
                    {"openFountains": 1}, {"normalScrolls": 1.1}, {"weaponDamage": 1.0000001}):
        export(invalid)
    export({"health": 2}, root / "missing")
    export({"health": 2}, "relative")
    send("export_workshop", source=str(source), destination=str(target), changes=[])
    send("workshop_catalog", source=None)
    for i, payload in enumerate((
        pak(database(), 0), pak(b"{}", 0, name=b"other"), original[:-1] + b"!",
        stamped_pak(b"{}", 2**64 - 1), b"PAK", stamped_pak(b"{"), stamped_pak(b'{"sheets":[]}'),
        stamped_pak(b'{"sheets":[{"name":"a","lines":[]},{"name":"a","lines":[]}]}'),
    )):
        sample = root / f"{i}.pak"
        sample.write_bytes(payload)
        send("workshop_catalog", source=str(sample))

    profile_requests(send)
    # Malformed observations must not close the detached worker's seed window.
    # The controlled Direct fixture separately proves that a connected owner
    # refuses a late restore; this offline journey never attempts a real attach.
    for invalid in (False, 1, None, "true"):
        send("pack_connect", readOnly=invalid)
    send("pack_connect", readOnly=True, pid=17)
    send("pack_status", readOnly=True)
    send("pack_restore", **{**DEFAULTS, "infiniteHealth": True})
    send("pack_status")
    first_poll = requests[-1]
    send("pack_set_desired", control="gameSpeed", value=1.5)
    requests.append(first_poll)  # Replay the original receipt, not the newer intent.
    send("pack_restore", **DEFAULTS, money=1)  # Still refuses an invalid snapshot.
    send("pack_status")
    send("pack_status")
    send("pack_status")
    send("diagnostics")
    manifest = load_manifest("deadcells").runtime
    stage(root)
    check_steam_slots(root, manifest)
    check_account_settings(root, manifest)
    check_interrupted_members(root, manifest)
    # The CLI starts a separate worker with a fresh, empty home. No path to
    # the exported files or the profile fixtures below is supplied to it.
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
    profiles = root / "Library/Application Support/MacGamingTrainer/deadcells/profiles"
    seed_profiles(profiles)
    seeded = {file: file.read_bytes() for file in profiles.glob("*.json")}
    local = next(spec for spec in manifest.save_management.roots if spec.id == "local")
    saves = root / Path(local.path).relative_to("~")
    saves.mkdir(parents=True)
    (saves / "user_0.dat").write_bytes(slot(active_scene=True, forge=((1, 2),)))
    (saves / "dc_options.json").write_text('{"showModsUI":false,"savedAssistMode":{"revealMap":true}}')
    (saves / "customGameData_0.json").write_text('{"startingMoney":123}')
    send("save_editor_inventory")
    send("save_editor_open")
    for current, old in (("dc_options.json", "user_0.dat"), ("user_0.dat", "customGameData_0.json"),
                         ("customGameData_0.json", "dc_options.json")):
        send("save_editor_open", source={"rootId": "local", "relativePath": current}, language="zh-CN",
             target={"rootId": "local", "relativePath": old})
    replies = launch(root, requests, "deadcells_swift_offline")
    assert len(requests) == len(replies) and replies[2] == replies[3]
    assert len(replies[1]["result"]["rules"]) == len(WORKSHOP_RULES) == 36
    assert len(replies[2]["result"]["changed"]) == len(WORKSHOP_RULES)
    cleared = Path(replies[2]["result"]["folder"]) / "res.pak"
    clear_rules = {"openFountains": True, "openDifficultyExits": True, "removeCarriedMalaise": True}
    assert all(replies[2]["result"]["changed"][name] == 2 for name in clear_rules)
    assert len(list(target.iterdir())) == 3 and (previous / "res.pak").read_bytes() == b"keep me"
    fixtures = Path(__file__).with_name("fixtures")
    captured = iter(json.loads((fixtures / "offline_receipts.json").read_bytes()))
    previous_desired = DEFAULTS.copy()
    for i, (request, actual) in enumerate(zip(requests, replies)):
        if i == 3:
            continue
        if request["command"] == "export_workshop":
            assert_export(actual, request, target)
            continue
        if request["command"] == "workshop_catalog":
            assert_catalog(actual, request)
            continue
        if request["command"] == "save_editor_inventory":
            assert actual["ok"] and actual["id"] == request["id"], actual
            members = [{"rootId": "local", "relativePath": name} for name in sorted(path.name for path in saves.iterdir())]
            assert actual["result"] == {"sources": members, "targets": members, "defaultSource": members[-1]}, actual
            continue
        if request["command"] == "save_editor_open":
            assert actual["ok"] and actual["id"] == request["id"], actual
            opened = actual["result"].copy()
            assert opened.pop("workspaceId")
            opened["review"] = opened["review"].copy()
            assert opened.pop("baselineGeneration") == opened["review"].pop("baselineGeneration")
            # Preserve the complete four original parity receipts, excluding the
            # session-specific identities above, without running the Python editor.
            expected_hashes = {
                "default": "f0fd75f3d7216467fbb300c09a614d5d977b0511823536324166bfc7bd0ac453",
                "dc_options.json": "9050bde0df87aeab6e071f57bc4b46ffed2d0e1d3cd99da54a5e0716204ab38e",
                "user_0.dat": "c3ff9a6218fd53bf6360f95f027eb44bce6fd28d5650ca3c3e0995737bcfce53",
                "customGameData_0.json": "5c6167d31074c331ed3900583cc2d746d8708a92a980a2f88a47f3b57ea7299b",
            }
            case = request["params"].get("source", {}).get("relativePath", "default")
            receipt = json.dumps(opened, sort_keys=True, separators=(",", ":")).encode()
            assert hashlib.sha256(receipt).hexdigest() == expected_hashes[case], (request, opened)
            continue
        command, expected = next(captured)
        assert command == request["command"], (request, command)
        expected.update(id=request["id"], type="result", gameID=manifest.id,
                        protocolVersion=HOST_PROTOCOL_VERSION, moduleProtocolVersion=manifest.module_protocol_version)
        payload = expected.get("result", {})
        if command == "hello":
            payload.update(game=manifest.public_metadata(), hostProtocolVersion=HOST_PROTOCOL_VERSION,
                           backendVersion=manifest.pack_version,
                           hostProtocolRange={"minimum": MINIMUM_HOST_PROTOCOL_VERSION,
                                              "maximum": HOST_PROTOCOL_VERSION},
                           capabilities=["file_channel_v1"])
            if sys.platform == "darwin":
                # The real Direct route now offers installed-mailbox lifecycle
                # hints; other platforms still have no native route/observer.
                payload["capabilities"].append("lifecycle_events_v1")
                payload["lifecycleEventsVersion"] = 1
        elif command == "diagnostics":
            # Preserve the complete independent historical receipt, plus the
            # canonical report metadata and worker-declared check presentation.
            identity = {key: expected[key] for key in ("gameID", "protocolVersion", "moduleProtocolVersion")}
            identity["backendVersion"] = manifest.pack_version
            report = assert_diagnostic_report(actual)
            assert {key: report.get(key) for key in identity} == identity, report
            report.pop("generatedAt")  # Checked as a timestamp by the shared assertion.
            expected_report = payload["diagnostics"]
            checks = expected_report["checks"]
            desired = migrate_settings(expected_report["state"]["desired"])
            expected_report["state"]["desired"] = desired
            expected_report.update(identity, schemaVersion=1,
                supportedBuild=json.loads((ROOT / "Modules/deadcells/module.json").read_text())["supportedBuild"],
                passed=sum(check["ok"] for check in checks), total=len(checks))
            checks[1]["detailPresentation"] = {
                "key": "deadcells.diagnostics.connection.speedTarget", "arguments": [
                    {"kind": "localized", "text": checks[1]["detail"]},
                    {"kind": "factor", "number": desired["gameSpeed"]},
                ],
            }
            checks[2]["detailPresentation"] = {
                "key": "deadcells.diagnostics.profileStore.multiplierTargets", "arguments": [
                    {"kind": "text", "text": checks[2]["detailArguments"][0]},
                    *[{"kind": "factor", "number": desired[key]} for key in ("movementSpeed", "damageMultiplier", "cellsMultiplier")],
                ],
            }
        if "desiredChanges" in payload:
            previous_desired = {**previous_desired, **payload.pop("desiredChanges")}
            payload["desired"] = migrate_settings(previous_desired)
        normalize_generated_dates(actual)
        if expected["ok"] and command in {"pack_status", "pack_restore", "pack_set_desired", "pack_reset_desired", "load_profile"}:
            # Independently retain every historical desired-setting delta and
            # profile receipt, but inspect the actual new declarative page.
            assert pack_settings(actual) == migrate_settings(previous_desired), (i, request, actual, previous_desired)
            extras = {key: value for key, value in actual["result"].items() if key != "workbench"}
            if command == "load_profile":
                assert extras == payload, (i, request, extras, payload)
            else:
                assert not extras, (i, request, extras)
            assert {key: value for key, value in actual.items() if key != "result"} == {
                key: value for key, value in expected.items() if key != "result"
            }, (i, request, actual, expected)
        else:
            assert actual == expected, (i, request, actual, expected)
    assert next(captured, None) is None
    saved = json.loads(profile_path(profiles, "试验").read_bytes())
    assert saved["schemaVersion"] == 3
    assert saved["features"] == migrate_settings({
        **dict.fromkeys(FLAGS, True), "gameSpeed": 3, "movementSpeed": 2.67, "damageMultiplier": 2.67,
        "cellsMultiplier": 20, "equipmentDropChance": 5, "extraFoodDropChance": 5, "extraGemDropChance": 5,
        "blueprintDropChance": 100,
    })
    assert all(file.read_bytes() == data for file, data in seeded.items())
    assert source.read_bytes() == original
    # Read a different member family from the same pre-edit snapshot and verify
    # that the save replacement changed no unrelated member.
    before = {path.name: path.read_bytes() for path in saves.iterdir()}
    requests = []
    send("hello")
    send("save_editor_open", source={"rootId": "local", "relativePath": "customGameData_0.json"})
    send("save_editor_stage", entryId="custom.startingMoney", operation="set", value=456)
    send("save_editor_apply")
    edit = launch(root, requests, "deadcells_swift_edit")
    assert all(row["ok"] for row in edit), edit
    receipt = edit[-1]["result"]
    assert receipt["verified"] and receipt["changeCount"] == 1
    assert receipt["baselineGeneration"] != edit[1]["result"]["baselineGeneration"]
    assert json.loads((saves / "customGameData_0.json").read_bytes()) == {"startingMoney": 456}
    for name in ("user_0.dat", "dc_options.json"):
        assert (saves / name).read_bytes() == before[name]
    requests = []
    send("hello")
    for name in before:
        send("save_editor_open", snapshotId=receipt["previousSnapshotId"],
             source={"rootId": "local", "relativePath": name})
    snapshots = launch(root, requests, "deadcells_swift_backup")
    for name, row in zip(before, snapshots[1:], strict=True):
        assert row["ok"] and row["result"]["target"] is None
        assert row["result"]["sourceSHA256"] == hashlib.sha256(before[name]).hexdigest()
    # Integers may be wider than either the source or result machine word.
    # Compare complete exports, not just decoded values or the first leaf.
    data = database().replace(str(2**53 + 1).encode(), str(2**63 + 1).encode())
    data = data.replace(b"35,-1,", b"35,-9223372036854775809,")
    data = data.replace(b'"tripleUps":1', b'"tripleUps":9223372036854775810')
    data = data.replace(b'"fountainLockLevel":3', b'"fountainLockLevel":9223372036854775811')
    exact = data.replace(b'"heroLife":9223372036854775809', b'"heroLife":18446744073709551618')
    assert exact != data
    requests = []
    swift_target = root / "wide-swift"
    previous = swift_target / "Dead Cells Trainer existing"
    previous.mkdir(parents=True)
    (previous / "res.pak").write_bytes(b"keep me")
    archives = {}

    def workshop_sample(name, contents, changes):
        sample = root / f"{name}.pak"
        archives[sample] = contents
        sample.write_bytes(contents)
        send("workshop_catalog", source=str(sample))
        for change in changes:
            send("export_workshop", source=str(sample), changes=change, destination=str(swift_target))

    for version, raw in enumerate((pak(data, 0), stamped_pak(data))):
        workshop_sample(f"wide-{version}", raw, [
            {"health": 2}, {"normalScrolls": 1}, {"health": 0.5},
            {"weaponDamage": 2, "dualScrolls": 1, "openFountains": True},
            {"health": True}, {"normalScrolls": 1.5},
        ])
    # Both leaf orderings, carry across Int.max, and wider than Int128.
    for order, (power, loot) in enumerate((([25, 2**63 + 1], 2**63 - 1), ([10**48 + 9, 25], 2**63 - 2))):
        mixed = database().replace(b"[25,35,-1,-0.0]", json.dumps(power, separators=(",", ":")).encode())
        mixed = mixed.replace(b'"baseLootLevel":1', f'"baseLootLevel":{loot}'.encode())
        mixed = mixed.replace(b'"gates":1023', f'"gates":{2**150 + 1023}'.encode())
        workshop_sample(f"catalog-{order}", stamped_pak(mixed), [
            {"weaponDamage": 2}, {"startingLootLevel": 1}, {"startingLootLevel": 12},
            {"runeGates": True, "bossGates": True},
        ])
    malformed = database().replace(b'"baseLootLevel":1', b'"baseLootLevel":"bad"')
    workshop_sample("malformed", stamped_pak(malformed), [{"startingLootLevel": 1}])

    for request in requests:
        request["id"] = "wide-" + request["id"]
    wide_replies = launch(root, requests, "deadcells_swift_wide")
    published = {previous}
    for request, actual in zip(requests, wide_replies, strict=True):
        params = request["params"]
        if request["command"] == "workshop_catalog":
            assert_catalog(actual, request)
            continue
        folder = assert_export(actual, request, swift_target)
        if folder is not None:
            assert folder not in published
            published.add(folder)
            if params["changes"] == {"health": 2}:
                assert actual["result"]["changed"] == {"health": 1}
                assert (folder / "res.pak").read_bytes() == pak(exact + b"\n", 0)
    assert set(swift_target.iterdir()) == published
    assert (previous / "res.pak").read_bytes() == b"keep me"

    # The first file fits but settings.json exceeds PATH_MAX. No partial
    # Workshop publication or staging directory may survive the failure.
    interrupted = root / "swift"
    length = os.pathconf(root, "PC_PATH_MAX") - len("/.Dead Cells Trainer XXXXXX/settings.json") + 2
    while length - len(os.fsencode(interrupted)) > 190:
        interrupted /= "x" * 100
    interrupted /= "y" * (length - len(os.fsencode(interrupted)) - 1)
    interrupted.mkdir(parents=True)
    request = {"id": "interrupted-export", "command": "export_workshop",
               "params": {"source": str(root / "wide-1.pak"), "changes": {"health": 2},
                          "destination": str(interrupted)}}
    failure, = launch(root, [request], "deadcells_swift_export_interrupted")
    assert failure["error"]["code"] == "workshop_export_failed", failure
    assert not list(interrupted.iterdir())
    assert all(path.read_bytes() == original for path, original in archives.items())

    # Explicit nulls cleared to zero, missing fields stayed absent. Clearing again is a no-op.
    requests = []
    send("workshop_catalog", source=str(cleared))
    send("export_workshop", source=str(cleared), changes=clear_rules, destination=str(target))
    nested = root / "nested.pak"
    nested_data = stamped_pak(database().replace(b'"exitsLocked":null', b'"exitsLocked":[null]'))
    nested.write_bytes(nested_data)
    existing = set(target.iterdir())
    send("export_workshop", source=str(nested), changes={"openDifficultyExits": True}, destination=str(target))
    repeated, no_op, invalid = launch(root, requests, "deadcells_swift_clear")
    assert invalid["error"]["code"] == "workshop_export_failed" and nested.read_bytes() == nested_data
    assert clear_rules.keys().isdisjoint(rule["id"] for rule in repeated["result"]["rules"])
    assert no_op["error"]["code"] == "workshop_export_failed"
    assert set(target.iterdir()) == existing
    print(f"Swift Dead Cells offline worker: {len(replies)} replies, {len(wide_replies)} wide comparisons, "
          "36 rules, both PAK versions, byte-identical exports")
