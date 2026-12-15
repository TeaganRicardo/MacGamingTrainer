"""Replay Dead Cells Save and Workshop contracts with only prebuilt Swift artifacts."""

import hashlib
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import sys
import zlib


def request(request_id, command, **params):
    return {"id": request_id, "command": command, "params": params}


def result(reply):
    assert reply["ok"] is True, reply
    return reply["result"]


def refusal(reply, code, presentation):
    assert reply["ok"] is False, reply
    assert reply["error"]["code"] == code, reply
    assert reply["error"]["presentation"] == presentation, reply
    assert "result" not in reply, reply


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def scalar_slot(cells):
    # Fixed HXS User schema with one integer; opaque sibling records must survive.
    schema = bytes.fromhex("0448585301055573657200010000000000100101020b646561746843656c6c73020101")
    field = bytes((cells,)) if cells < 128 else b"\x80" + struct.pack("<i", cells)
    chunks = (schema + field, b"opaque checkpoint", b"\x00other", b"future\xff")
    raw = bytes.fromhex("deadce1101") + bytes(40) + b"2026-01-01" + struct.pack("<I", 203)
    raw += zlib.compress(b"".join(struct.pack("<I", len(chunk)) + chunk for chunk in chunks))
    return raw[:5] + hashlib.sha1(raw).digest() + raw[25:]


def assert_slot_matches(actual, expected):
    # Compression strategy is not part of the contract, but the signature,
    # physical fields, uncompressed bytes and opaque chunks are.
    assert actual[:5] + actual[25:59] == expected[:5] + expected[25:59]
    assert zlib.decompress(actual[59:]) == zlib.decompress(expected[59:])
    unsigned = actual[:5] + bytes(20) + actual[25:]
    assert actual[5:25] == hashlib.sha1(unsigned).digest()


def check_saves(exchange, roots, app_id, home):
    def member(root, name, account=None):
        return {"rootId": root, "relativePath": f"{account}/{app_id}/remote/{name}" if account else name}

    def path(key):
        return roots[key["rootId"]] / key["relativePath"]

    def write(key, data):
        file = path(key)
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)

    def contents():
        return {file: file.read_bytes() for root in roots.values() for file in root.rglob("*") if file.is_file()}

    def open_save(name, source, **params):
        return request(name, "save_editor_open", source=source, **params)

    slot = "user_0.dat"
    local, source, target = (member(root, slot, account) for root, account in (
        ("local", None), ("steam", "003"), ("steam", "12")
    ))
    original = {path(local): scalar_slot(42), path(source): scalar_slot(17), path(target): scalar_slot(19)}
    for key in (local, source, target):
        write(key, original[path(key)])
    inventory, ambiguous, opened, staged, applied = exchange(
        request("inventory", "save_editor_inventory"),
        request("ambiguous", "save_editor_open"),
        open_save("specific", source, target=target),
        request("edit", "save_editor_stage", entryId="progression.deathCells", operation="set", value=300),
        request("apply", "save_editor_apply"),
    )
    assert result(inventory) == {"sources": [local, source, target], "targets": [local, source, target],
                                 "defaultSource": None}, inventory
    refusal(ambiguous, "invalid_value", "deadcells.error.invalidValue")
    assert result(opened)["sourceSHA256"] == sha256(original[path(source)]) and result(opened)["target"] == target
    assert result(staged)["actions"][0]["before"] == "17", staged
    receipt = result(applied)
    assert receipt["verified"] is True and receipt["fileCount"] == receipt["changeCount"] == 1, applied
    assert receipt["source"] == {**source, "kind": "currentFile"} and receipt["target"] == target
    assert receipt["installedSHA256"] == sha256(path(target).read_bytes()), applied
    assert_slot_matches(path(target).read_bytes(), scalar_slot(300))
    assert contents() == {**original, path(target): path(target).read_bytes()}
    archived, = exchange(open_save("archived", target, snapshotId=receipt["previousSnapshotId"]))
    assert result(archived)["target"] is None and result(archived)["sourceSHA256"] == sha256(original[path(target)])

    # Keep a same-name sibling in every family. When both Steam accounts disappear,
    # inventory really does default to local, but an explicit Steam key must refuse.
    extra = {"dc_options.json": b'{"showModsUI":true,"savedAssistMode":{"revealMap":false},"opaque":"keep"}',
             "customGameData_0_customPreset_3.json": b'{"startingMoney":17}'}
    selected = [source]
    for name, data in extra.items():
        write(member("local", name), data)
        key = member("steam", name, "003")
        write(key, data)
        selected.append(key)
    # Cross-family targets must not discard the last valid target or the draft.
    option = "dc_options.json"
    source_option, target_option = (member("steam", option, account) for account in ("003", "12"))
    target_preset = member("steam", "customGameData_0_customPreset_3.json", "12")
    write(target_option, b'{"showModsUI":false}')
    write(target_preset, b'{"startingMoney":5}')
    before_edit = contents()
    opened, staged, retargeted, wrong_kind, applied = exchange(
        open_save("options", source_option, target=target_preset),
        request("reveal", "save_editor_stage", entryId="assist.revealMap", operation="set", value=True),
        request("retarget", "save_editor_target", target=target_option),
        request("wrong-kind", "save_editor_target", target=target_preset),
        request("apply-options", "save_editor_apply"),
    )
    assert result(opened)["target"] == source_option, opened
    assert result(retargeted)["target"] == target_option and result(retargeted)["review"] == result(staged)
    refusal(wrong_kind, "invalid_value", "deadcells.error.invalidValue")
    assert result(applied)["target"] == target_option and result(applied)["verified"] is True, applied
    installed = path(target_option).read_bytes()
    assert json.loads(installed) == {"showModsUI": True, "savedAssistMode": {"revealMap": True}, "opaque": "keep"}
    assert contents() == {**before_edit, path(target_option): installed}

    before = contents()
    parked = roots["steam"].with_name("parked")
    roots["steam"].rename(parked)
    still_local = contents()
    current, *missing = exchange(
        request("local", "save_editor_inventory"),
        *(open_save(f"missing-{index}", key) for index, key in enumerate(selected)),
    )
    assert result(current)["defaultSource"] == local, current
    for reply in missing:
        refusal(reply, "invalid_value", "deadcells.error.invalidValue")
    assert not roots["steam"].exists() and contents() == still_local
    parked.rename(roots["steam"])
    assert contents() == before

    backup, = exchange(request("snapshot", "core.save.backup", name="Before interruption"))
    snapshot = result(backup)["operation"]
    assert snapshot["valid"] is True and snapshot["fileCount"] == len(before), backup

    # Corrupt every member kind in 003, change a local slot (the first restore
    # root), then deny staging in 003. A failed restore must roll back any
    # already-installed local files. Retry in a fresh worker after clearing it.
    write(local, scalar_slot(66))
    for key in selected:
        write(key, path(key).read_bytes()[:6])
    later = member("steam", slot, "99")
    write(later, scalar_slot(88))
    damaged = contents()
    broken = exchange(*(open_save(f"broken-{index}", key) for index, key in enumerate(selected)))
    for reply in broken:
        refusal(reply, "invalid_value", "deadcells.error.invalidValue")
    denied = path(source).parent
    mode = stat.S_IMODE(denied.stat().st_mode)
    denied.chmod(0o500)
    try:
        failed, = exchange(request("failed-restore", "core.save.restore", snapshotId=snapshot["id"]))
        refusal(failed, "restore_failed", "host.save.error.restoreFailed")
        assert contents() == damaged
    finally:
        denied.chmod(mode)
    restored, state, *reopened = exchange(
        request("restore", "core.save.restore", snapshotId=snapshot["id"]),
        request("state", "core.save.list"),
        *(open_save(f"recovered-{index}", key) for index, key in enumerate(selected)),
    )
    recovery = result(restored)["operation"]
    assert recovery["restored"] is True and recovery["snapshotId"] == snapshot["id"], restored
    assert contents() == before and result(state)["recoveryPaths"] == []
    for key, reply in zip(selected, reopened):
        assert result(reply)["target"] == key and result(reply)["sourceSHA256"] == sha256(before[path(key)])
    checkpoints = {row["id"]: row for row in result(state)["snapshots"]}
    previous = Path(checkpoints[recovery["previousSnapshotId"]]["path"]) / "files"
    assert previous.resolve().is_relative_to(home.resolve())
    assert {file.relative_to(previous): file.read_bytes() for file in previous.rglob("*") if file.is_file()} == {
        Path(root) / file.relative_to(folder): data
        for file, data in damaged.items() for root, folder in roots.items() if file.is_relative_to(folder)
    }


def pak(content, version):
    stamp = bytes(64) if version else b""
    directory = stamp + bytes.fromhex("00010100000008") + b"data.cdb" + bytes((2 if version else 0,))
    directory += struct.pack("<QII" if version else "<III", 0, len(content), zlib.adler32(content)) + b"DATA"
    return struct.pack("<3sBII", b"PAK", version, 12 + len(directory), len(content)) + directory + content


def check_workshop(exchange, home):
    document = b'{"sheets":[{"name":"hero","lines":[{"props":{"heroLife":%d,"opaque":null}}]}]}'
    destination = home / "exports"
    existing = destination / "Dead Cells Trainer existing"
    existing.mkdir(parents=True)
    sentinel = existing / "res.pak"
    sentinel.write_bytes(b"untouched")
    metadata = b'{"name":"Mac Gaming Trainer","category":"Gameplay","visibility":"Private"}\n'
    folders = {existing}
    for version, (original, doubled) in enumerate((
        (9223372036854775809, 18446744073709551618),
        (1000000000000000000000000000000000000000000000009, 2000000000000000000000000000000000000000000000018),
    )):
        source = home / f"source-{version}.pak"
        before = pak(document % original, version)
        edited = document % doubled + b"\n"
        source.write_bytes(before)
        export = request("export", "export_workshop", source=str(source), destination=str(destination),
                         changes={"health": 2})
        catalog, exported, replayed = exchange(request("catalog", "workshop_catalog", source=str(source)),
                                               export, export)
        assert {row["id"] for row in result(catalog)["rules"]} == {"health"}, catalog
        assert exported == replayed and result(exported)["changed"] == {"health": 1}, exported
        assert result(exported)["sourcePath"] == str(source)
        folder = Path(result(exported)["folder"])
        assert folder.parent == destination and folder not in folders and folder.name.startswith("Dead Cells Trainer ")
        assert stat.S_IMODE(folder.stat().st_mode) == 0o700
        assert {file.name for file in folder.iterdir()} == {"res.pak", "settings.json"}
        assert (folder / "res.pak").read_bytes() == pak(edited, 0)
        assert (folder / "settings.json").read_bytes() == metadata
        folders.add(folder)
        assert set(destination.iterdir()) == folders
        assert source.read_bytes() == before and sentinel.read_bytes() == b"untouched"

    # Permit the first file but exceed the path limit on settings.json.
    # Neither a public partial export nor a hidden staging directory can remain.
    interrupted = home / "interrupted"
    length = os.pathconf(home, "PC_PATH_MAX") - len("/.Dead Cells Trainer XXXXXX/settings.json") + 2
    while length - len(os.fsencode(interrupted)) > 190:
        interrupted /= "x" * 100
    interrupted /= "y" * (length - len(os.fsencode(interrupted)) - 1)
    interrupted.mkdir(parents=True)
    failed, = exchange(request("interrupted-export", "export_workshop", source=str(source),
                               destination=str(interrupted), changes={"health": 2}))
    refusal(failed, "workshop_export_failed", "deadcells.workshop.exportFailed")
    assert not list(interrupted.iterdir()) and set(destination.iterdir()) == folders
    assert source.read_bytes() == before and sentinel.read_bytes() == b"untouched"


def translations_mo(messages, byte_order):
    strings = bytearray()
    sources, translations = [], []
    for source, translation in messages.items():
        for value, records in ((source, sources), (translation, translations)):
            data = value.encode()
            records.append(struct.pack(byte_order + "II", len(data), 28 + 16 * len(messages) + len(strings)))
            strings += data + b"\0"
    head = struct.pack(byte_order + "7I", 0x950412DE, 0, len(messages), 28, 28 + 8 * len(messages), 0, 0)
    return head + b"".join(sources + translations) + strings


def descriptions_pak(rows, en, zh):
    contents = bytearray()

    def entry(name, data):
        directory = bytes((len(name),)) + name + b"\0"
        directory += struct.pack("<III", len(contents), len(data), zlib.adler32(data))
        contents.extend(data)
        return directory

    data = json.dumps({"sheets": [{"name": "item", "lines": rows}]}).encode()
    directory = b"\0\1" + struct.pack("<I", 2) + entry(b"data.cdb", data)
    directory += b"\x04lang\1" + struct.pack("<I", 2) + entry(b"main.en.mo", en) + entry(b"main.zh.mo", zh) + b"DATA"
    return struct.pack("<3sBII", b"PAK", 0, 12 + len(directory), len(contents)) + directory + contents


def check_data_descriptions(exchange, home):
    archive = home / "Library/Application Support/Steam/steamapps/common/Dead Cells/res.pak"
    archive.parent.mkdir(parents=True, exist_ok=True)
    missing, = exchange(request("descriptions-missing", "item_description_catalog"))
    assert result(missing)["itemDescriptions"] == {} and not archive.exists()

    rows = [
        {"id": "FixtureBlade", "name": "Same name", "group": 4, "gameplayDesc": " BLADE \n",
         "commonProps": {"count": 1}, "props": {"count": 3, "power": [5, 12]}},
        {"id": "FixtureMutation", "name": "Same name", "group": 12, "gameplayDesc": "MUTATION",
         "commonProps": {"cooldown": 0.4, "cooldownIncPerTier": 0.1}},
        {"id": "FixtureHead", "group": 14, "gameplayDesc": "IMAGE", "ambiantDesc": "HEAD"},
        {"id": "NotEquipment", "group": 8, "gameplayDesc": "BLADE"},
    ]
    en = translations_mo({"BLADE": " Hit ::count::. {Strong@rare}\n\n::+power::% {icon@img}\n",
                          "MUTATION": "Recharge ::cooldown:: seconds.",
                          "IMAGE": "{icon@img}", "HEAD": "A warm light."}, "<")
    zh = translations_mo({"BLADE": "命中 ::count:: 次；::+power::％。"}, ">")
    raw = descriptions_pak(rows, en, zh)
    archive.write_bytes(raw)
    valid, extra = exchange(request("descriptions", "item_description_catalog"),
                            request("descriptions-extra", "item_description_catalog", unexpected=True))
    assert result(valid)["itemDescriptions"] == {
        "FixtureBlade": {"en": "Hit 3. Strong\n\n…%", "zh-CN": "命中 3 次；…％。"},
        "FixtureMutation": {"en": "Recharge … seconds."},
        "FixtureHead": {"en": "A warm light."},
    }
    refusal(extra, "invalid_command", "deadcells.error.invalidCommand")
    assert archive.read_bytes() == raw

    for kind, damaged in (
        ("checksum", raw[:-1] + b"!"),
        ("gettext", descriptions_pak(rows, en, b"\x95\x04\x12\xde")),
    ):
        archive.write_bytes(damaged)
        rejected, = exchange(request("descriptions-" + kind, "item_description_catalog"))
        refusal(rejected, "invalid_request", "host.backend.error.invalidRequest")
        assert archive.read_bytes() == damaged

    archive.write_bytes(raw)
    restored, = exchange(request("descriptions-restored", "item_description_catalog"))
    assert result(restored) == result(valid) and archive.read_bytes() == raw


def main(root, worker):
    manifest = json.loads((root / "module.json").read_bytes())
    home = root / "home"
    home.mkdir()
    scratch = root / "tmp"
    scratch.mkdir()
    claimed = 0

    def exchange(*requests):
        nonlocal claimed
        (root / "requests.json").write_text(json.dumps(requests))
        subprocess.run([root / "host", worker, root], cwd=root, check=True, timeout=30,
                       env={"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(scratch),
                            "PATH": os.defpath})
        replies = json.loads((root / "replies.json").read_bytes())
        assert [row["id"] for row in replies] == [row["id"] for row in requests], replies
        claimed += len(replies)
        return replies

    roots = {item["id"]: home / item["path"].removeprefix("~/") for item in manifest["saveManagement"]["roots"]}
    check_saves(exchange, roots, manifest["steamAppId"], home)
    check_workshop(exchange, home)
    check_data_descriptions(exchange, home)
    print(f"Dead Cells independent offline contract: {claimed} Swift Host replies")


if __name__ == "__main__":
    root = Path(__file__).resolve().parent
    main(root, Path(sys.argv[1]) if len(sys.argv) == 2 else root / "worker")
