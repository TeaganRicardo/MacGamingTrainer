"""Replay Dead Cells Save, settings, profile and Workshop contracts with only prebuilt Swift artifacts."""

import base64
import hashlib
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import sys
import zlib

# -I -S intentionally excludes the script directory. Admit only the
# fixture-owned sibling helper staged alongside this isolated driver.
sys.path.insert(0, str(Path(__file__).resolve().parent))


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


def check_interrupted_target_scope(exchange, roots, app_id, home):
    # Model disk state left by a lost acknowledgement. The existing new
    # bytes must not be replayed or rolled back automatically after restart.
    identities = [
        {"rootId": "local", "relativePath": "user_0.dat"},
        *({"rootId": "steam", "relativePath": f"{account}/{app_id}/remote/user_0.dat"}
          for account in ("003", "12")),
    ]
    local, interrupted, sibling = (roots[key["rootId"]] / key["relativePath"] for key in identities)
    originals = {local: scalar_slot(42), interrupted: scalar_slot(17), sibling: scalar_slot(19)}
    for file, data in originals.items():
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)

    backup, = exchange(request("claim-baseline", "core.save.backup", name="Before interrupted edit"))
    snapshot = result(backup)["operation"]
    save_root = Path(snapshot["path"]).parents[1]
    assert save_root.resolve().is_relative_to(home.resolve())
    recovery = save_root / "transactions" / (".rollback-" + "1" * 32)
    captured = recovery / "files" / "steam" / identities[1]["relativePath"]
    captured.parent.mkdir(parents=True)
    captured.write_bytes(originals[interrupted])
    marker = recovery / "unresolved-targets.json"
    claim = {
        "schemaVersion": 1,
        "targets": [{**identities[1], "path": str(interrupted.resolve()),
                     "sha256": sha256(originals[interrupted]), "resolved": False}],
    }
    marker.write_text(json.dumps(claim))
    unknown = scalar_slot(55)
    interrupted.write_bytes(unknown)

    def apply(prefix, index, cells):
        return (
            request(prefix + "-open", "save_editor_open", source=identities[index]),
            request(prefix + "-stage", "save_editor_stage", entryId="progression.deathCells",
                    operation="set", value=cells),
            request(prefix + "-apply", "save_editor_apply"),
        )

    opened, staged, refused, listing = exchange(
        *apply("claimed", 1, 90), request("blocked-list", "core.save.list"),
    )
    assert result(opened)["target"] == identities[1], opened
    assert result(opened)["recoveryUnresolved"] is True, opened
    assert result(opened)["recoveryPaths"] == [str(recovery.resolve())], opened
    assert result(staged)["count"] == 1, staged
    refusal(refused, "rollback_failed", "host.save.error.rollbackFailed")
    assert refused["error"]["recoveryPath"] == str(recovery.resolve()), refused
    assert result(listing)["recoveryPaths"] == [str(recovery.resolve())]
    assert {row["id"] for row in result(listing)["snapshots"]} == {snapshot["id"]}
    assert {file: file.read_bytes() for file in originals} == {**originals, interrupted: unknown}

    # Equal basenames in the other Steam account and local root are unrelated.
    for index, file, cells in ((0, local, 71), (2, sibling, 72)):
        others = {path: path.read_bytes() for path in originals if path != file}
        opened, _, applied = exchange(*apply(f"unrelated-{index}", index, cells))
        assert result(opened)["recoveryUnresolved"] is False, opened
        assert result(applied)["verified"] is True, applied
        assert_slot_matches(file.read_bytes(), scalar_slot(cells))
        assert {path: path.read_bytes() for path in others} == others
    assert interrupted.read_bytes() == unknown
    assert json.loads(marker.read_text()) == claim

    # Restoring the captured bytes outside the worker resolves only the claim.
    # A new Apply may proceed, while the marker and capture remain inspectable.
    interrupted.write_bytes(captured.read_bytes())
    other = {file: file.read_bytes() for file in (local, sibling)}
    opened, _, applied = exchange(*apply("after-repair", 1, 73))
    assert result(opened)["recoveryUnresolved"] is False, opened
    assert result(opened)["recoveryPaths"] == [], opened
    assert result(applied)["verified"] is True, applied
    assert_slot_matches(interrupted.read_bytes(), scalar_slot(73))
    assert {file: file.read_bytes() for file in other} == other
    assert captured.read_bytes() == originals[interrupted]
    assert json.loads(marker.read_text()) == {
        **claim, "targets": [{**claim["targets"][0], "resolved": True}],
    }


def pak(content, version, name=b"data.cdb"):
    stamp = bytes(64) if version else b""
    directory = stamp + bytes.fromhex("000101000000") + bytes((len(name),)) + name + bytes((2 if version else 0,))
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


def check_composed_workshop_export(exchange, home):
    # Independent bytes for the mixed wide-array, loot carry, masks and clear
    # cases still compared against the legacy exporter in the outer journey.
    document = (
        b'{"sheets":[{"name":"weapon","lines":[{"strikeChain":[{"power":[%d,%d,-1,-0.0]}]}]},'
        b'{"name":"level","lines":[{"baseLootLevel":%d,"nextLevels":'
        b'[{"gates":%d},{"gates":%d},{"gates":%d},{"gates":%d},{"gates":0}]}]},'
        b'{"name":"difficulty","lines":[{"exitsLocked":%s,"carriedInfection":%s},'
        b'{"exitsLocked":%s},{"opaque":null}]}]}'
    )
    wide = 1427247692705959881058285969449495136382746624  # 2**150
    # Clear only bits 0–8, preserving bit 9, signed wide values and opaque fields.
    original = document % (25, 9223372036854775809, 9223372036854775807,
                           wide + 1023, -wide + 1023, wide + 15, wide + 512, b"true", b"null", b"null")
    expected = document % (50, 18446744073709551618, 9223372036854775808,
                           wide + 512, -wide + 512, wide, wide + 512, b"false", b"0", b"0")
    source = home / "composed.pak"
    source.write_bytes(pak(original, 1))
    invalid = home / "nested-null.pak"
    invalid_bytes = pak(original.replace(b'"exitsLocked":null', b'"exitsLocked":[null]'), 1)
    invalid.write_bytes(invalid_bytes)
    destination = home / "composed-exports"
    destination.mkdir()

    def catalog(name, path):
        return request(name, "workshop_catalog", source=str(path))

    def export(name, path, changes):
        return request(name, "export_workshop", source=str(path), destination=str(destination), changes=changes)

    clear = {"openDifficultyExits": True, "removeCarriedMalaise": True}
    masks = {"runeGates": True, "bossGates": True}
    changes = {"weaponDamage": 2, "startingLootLevel": 1, **clear, **masks}
    offered, malformed, failed = exchange(
        catalog("composed-catalog", source), catalog("nested-null-catalog", invalid),
        export("composed-malformed", invalid, changes),
    )
    assert {row["id"] for row in result(offered)["rules"]} == changes.keys()
    refusal(malformed, "workshop_read_failed", "deadcells.workshop.readFailed")
    refusal(failed, "workshop_export_failed", "deadcells.workshop.exportFailed")
    assert not list(destination.iterdir()) and invalid.read_bytes() == invalid_bytes
    exported, = exchange(export("composed-export", source, changes))
    receipt = result(exported)
    assert receipt["changed"] == {"weaponDamage": 1, "startingLootLevel": 1, "runeGates": 3, "bossGates": 2,
                                  "openDifficultyExits": 2, "removeCarriedMalaise": 1}, exported
    folder = Path(receipt["folder"])
    output = folder / "res.pak"
    assert output.read_bytes() == pak(expected + b"\n", 0)
    readback, no_effect = exchange(catalog("composed-readback", output),
                                   export("composed-no-effect", output, {**clear, **masks}))
    assert {row["id"] for row in result(readback)["rules"]} == {"weaponDamage", "startingLootLevel"}
    refusal(no_effect, "workshop_export_failed", "deadcells.workshop.exportFailed")
    assert set(destination.iterdir()) == {folder}
    assert source.read_bytes() == pak(original, 1) and invalid.read_bytes() == invalid_bytes
    assert output.read_bytes() == pak(expected + b"\n", 0)


def check_workshop_numeric_operands(exchange, home):
    # Put the wide leaf first this time. Integer multiplication retains the low
    # bits, whereas a fractional factor promotes the operand to binary64.
    document = (
        b'{"sheets":[{"name":"weapon","lines":[{"strikeChain":[{"power":[%d,%d,%d,%d,0,-1,-0.0]}]}]},'
        b'{"name":"level","lines":[{"baseLootLevel":%d}]}]}'
    )
    original = pak(document % (2**150 + 9, 25, 27, 1, 2**63 - 2), 1)
    source = home / "wide-first.pak"
    source.write_bytes(original)
    destination = home / "numeric-exports"
    destination.mkdir()

    def export(name, scale, offset):
        reply, = exchange(request(name, "export_workshop", source=str(source), destination=str(destination),
                                  changes={"weaponDamage": scale, "startingLootLevel": offset}))
        assert source.read_bytes() == original
        return reply

    offered, = exchange(request("wide-first-catalog", "workshop_catalog", source=str(source)))
    assert {row["id"] for row in result(offered)["rules"]} == {"weaponDamage", "startingLootLevel"}

    # A valid sibling rule must not turn an invalid operand into a partial export.
    for name, scale, offset in (("boolean-scale", True, 1), ("fractional-add", 2, 1.5)):
        refusal(export(name, scale, offset), "workshop_export_failed", "deadcells.workshop.exportFailed")
        assert not list(destination.iterdir())

    # Halfway cases round to even in both directions; positive power stays at least one.
    outputs = {}
    for name, scale, offset, expected in (
        ("double", 2, 12, (2**151 + 18, 50, 54, 2, 2**63 + 10)),
        ("halve", 0.5, 1, (2**149, 12, 14, 1, 2**63 - 1)),
    ):
        receipt = result(export(name, scale, offset))
        assert receipt["changed"] == {"weaponDamage": 1, "startingLootLevel": 1}, receipt
        folder = Path(receipt["folder"])
        assert folder.parent == destination and folder not in outputs
        outputs[folder] = pak(document % expected + b"\n", 0)
        assert set(destination.iterdir()) == outputs.keys()
        for published, archive in outputs.items():
            assert (published / "res.pak").read_bytes() == archive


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
    assert missing["targetScope"] == {"kind": "independent"}

    rows = [
        {"id": "FixtureBlade", "name": "Same name", "group": 4, "gameplayDesc": " BLADE \n",
         "commonProps": {"count": 1}, "props": {"count": 3, "power": [5, 12], "prct": 0.2, "small": 0.125}},
        {"id": "FixtureMutation", "name": "Same name", "group": 12, "gameplayDesc": "MUTATION",
         "commonProps": {"cooldown": 0.4, "cooldownIncPerTier": 0.1}},
        {"id": "FixtureHead", "group": 14, "gameplayDesc": "IMAGE", "ambiantDesc": "HEAD"},
        {"id": "WithoutText", "group": 5},
        {"id": "NotEquipment", "group": 8, "gameplayDesc": "BLADE"},
    ]
    en = translations_mo({"BLADE": " Hit ::count::. {Strong@rare}\n\n::+power::% {icon@img}+::small::%.\n",
                          "MUTATION": "Recharge ::cooldown:: seconds.",
                          "IMAGE": "{icon@img}", "HEAD": "A warm light."}, "<")
    zh = translations_mo({"BLADE": "命中 ::count:: 次；::+power::％；{暴击@CC}：+::prct::％。", "HEAD": "备用文本。"}, ">")
    raw = descriptions_pak(rows, en, zh)
    archive.write_bytes(raw)
    valid, extra = exchange(request("descriptions", "item_description_catalog"),
                            request("descriptions-extra", "item_description_catalog", unexpected=True))
    assert result(valid)["itemDescriptions"] == {
        "FixtureBlade": {"en": "Hit 3. Strong\n\n…% +12.5%.", "zh-CN": "命中 3 次；…％；暴击：+20％。"},
        "FixtureMutation": {"en": "Recharge … seconds."},
        "FixtureHead": {"en": "A warm light.", "zh-CN": "备用文本。"},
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

    # Steam can keep the game in another library, for example on an external drive.
    external = home / "External/steamapps/common/Dead Cells/res.pak"
    external.parent.mkdir(parents=True)
    archive.rename(external)
    libraries = home / "Library/Application Support/Steam/steamapps/libraryfolders.vdf"
    libraries.write_text(f'"libraryfolders" {{ "1" {{ "path" "{home / "External"}" "apps" {{ "588650" "1" }} }} }}')
    moved, = exchange(request("descriptions-moved", "item_description_catalog"))
    assert result(moved) == result(valid), moved
    libraries.unlink()
    external.rename(archive)


def check_backup_members(exchange, roots, app_id):
    # Only live slots, presets and options of this app in numeric Steam
    # accounts belong to a whole-save backup. Lookalikes stay out of it.
    members = {
        ("local", "user_0.dat"): scalar_slot(7),
        ("local", "customGameData_0_customPreset_1.json"): b'{"preset":1}',
        ("steam", f"1234/{app_id}/remote/user_0.dat"): scalar_slot(8),
        ("steam", f"5678/{app_id}/remote/dc_options.json"): b'{"options":1}',
    }
    outside = {
        ("local", "user_backup.dat"): b"not a live slot",
        ("local", "user_0.dat.bak"): b"older backup",
        ("steam", f"1234/{app_id}/remote/customGameData_0_extra.json"): b"not a game settings name",
        ("steam", f"shared/{app_id}/remote/user_0.dat"): b"not a Steam account ID",
        ("steam", "1234/123/remote/user_0.dat"): b"another Steam app",
    }

    def path(key):
        return roots[key[0]] / key[1]

    def write(files):
        for key, data in files.items():
            path(key).parent.mkdir(parents=True, exist_ok=True)
            path(key).write_bytes(data)

    def snapshot(state, snapshot_id):
        row = next(row for row in state["snapshots"] if row["id"] == snapshot_id)
        files = Path(row["path"]) / "files"
        return {file.relative_to(files).as_posix(): file.read_bytes() for file in files.rglob("*") if file.is_file()}

    everything = {**members, **outside}
    write(everything)
    backup, = exchange(request("members-backup", "core.save.backup", name="Members"))
    saved = result(backup)["operation"]
    assert saved["valid"] is True and saved["fileCount"] == len(members), backup
    assert snapshot(result(backup), saved["id"]) == {f"{root}/{name}": data for (root, name), data in members.items()}

    unnamed, = exchange(request("members-unnamed-backup", "core.save.backup"))
    unnamed_saved = result(unnamed)["operation"]
    assert unnamed_saved["valid"] is True and unnamed_saved["fileCount"] == len(members), unnamed
    unnamed_row = next(row for row in result(unnamed)["snapshots"] if row["id"] == unnamed_saved["id"])
    assert unnamed_row["name"].endswith(" · 4 Save Files"), unnamed_row
    assert unnamed_row["nameDetails"] == ["Save Slot 0", "Game Settings", "1 Custom Preset"], unnamed_row
    assert unnamed_row["localizedPresentation"]["en"]["name"].endswith(" · 4 Save Files"), unnamed_row
    assert unnamed_row["localizedPresentation"]["en"]["details"] == [
        "Save Slot 0", "Game Settings", "1 Custom Preset",
    ], unnamed_row
    assert unnamed_row["localizedPresentation"]["zh-CN"]["name"].endswith(" · 4 个存档文件"), unnamed_row
    assert unnamed_row["localizedPresentation"]["zh-CN"]["details"] == [
        "存档槽 0", "游戏设置", "1 个自定义预设",
    ], unnamed_row

    # Restore replaces exactly the members and checkpoints what it replaced.
    write({key: b"changed-" + data for key, data in members.items()})
    restored, = exchange(request("members-restore", "core.save.restore", snapshotId=saved["id"]))
    receipt = result(restored)["operation"]
    assert receipt["restored"] is True and receipt["snapshotId"] == saved["id"], restored
    assert receipt["fileCount"] == len(members) and result(restored)["pendingRestore"] is None, restored
    assert {key: path(key).read_bytes() for key in everything} == everything
    assert snapshot(result(restored), receipt["previousSnapshotId"]) == {
        f"{root}/{name}": b"changed-" + data for (root, name), data in members.items()
    }


# Setting names, kinds and defaults of a detached Dead Cells configuration.
FLAGS = ("infiniteHealth", "stopGameTime", "noMalaise", "unlimitedJumps", "invincible", "noSkillCooldowns",
         "noKnockback", "unlimitedFlasks", "oneHitKills", "invisible", "rapidFire", "infiniteGold",
         "infiniteCells", "infiniteAmmo", "freeMovement", "ignoreDoorConditions", "revealHidden")
LEGACY_DEFAULTS = {**dict.fromkeys(FLAGS, False), "gameSpeed": 1.0, "movementSpeed": 1.0, "damageMultiplier": 1.0,
            "cellsMultiplier": 1, "equipmentDropChance": -1, "extraFoodDropChance": -1,
            "extraGemDropChance": -1, "blueprintDropChance": -1}


FACTORS = ("movementSpeed", "damageMultiplier", "cellsMultiplier")


def migrate_settings(settings):
    return {**settings, **{name + "Locked": settings[name] != 1 for name in FACTORS}}


DEFAULTS = migrate_settings(LEGACY_DEFAULTS)


def pack_control(feature):
    if feature.endswith("Locked"):
        return feature[:-2]
    return {"invincible": "invincibility", "stopGameTime": "freezeTimer", "unlimitedFlasks": "infiniteFlasks"}.get(feature, feature)


def pack_settings(reply):
    """Assert the actual declarative page: detached desired settings are not live readings."""
    payload = result(reply)
    page = payload["workbench"]
    settings = page["settings"]
    assert page["connected"] is False and not page.get("waiting", False), page
    assert settings.keys() == DEFAULTS.keys(), settings
    controls = page["controls"]
    assert controls["health"].get("value") is None and controls["health"].get("binding") is None, controls["health"]
    for feature, desired in settings.items():
        control = controls[pack_control(feature)]
        assert control["value"] == desired and control.get("binding") is None, (feature, control)
        if feature in FLAGS or feature.endswith("Locked"):
            assert type(desired) is bool and type(control["value"]) is bool and control["active"] is False, (feature, control)
        else:
            assert type(desired) in (int, float) and type(control["value"]) in (int, float), (feature, control)
    assert controls["gameSpeed"]["readback"] == {"kind": "setting"}, controls["gameSpeed"]
    # A loaded profile still carries its management metadata, with a matching page.
    if "desired" in payload:
        assert payload["desired"] == settings, reply
    return settings


def assert_loaded_profile(reply, settings, profiles, shortcuts):
    assert pack_settings(reply) == settings, reply
    assert {key: value for key, value in result(reply).items() if key != "workbench"} == {
        "desired": settings, "profiles": profiles, "shortcuts": shortcuts,
    }, reply


def check_recovered_settings(exchange):
    # Both lifecycle fixtures seed this complete preference map before connecting.
    for health_enabled in (False, True):
        snapshot = {**LEGACY_DEFAULTS, "movementSpeed": 1.25, "damageMultiplier": 1.25,
                    "cellsMultiplier": 2, "infiniteHealth": health_enabled}
        recovered, current = exchange(request("recover", "pack_restore", **snapshot), request("current", "pack_status"))
        assert pack_settings(recovered) == pack_settings(current) == migrate_settings(snapshot)
        assert recovered["targetScope"] == {"kind": "independent"}
        assert current["targetScope"] == {"kind": "observation"}
        for reply in (recovered, current):
            check_workbench_feature_types(pack_settings(reply))


def check_workbench_feature_types(features):
    assert type(features["movementSpeed"]) is float, features
    assert type(features["damageMultiplier"]) is float, features
    assert type(features["cellsMultiplier"]) is int, features


def check_detached_settings(exchange, home):
    # Each exchange starts a fresh worker. Nothing is observed, so status
    # reports no connection and only the desired settings.
    def setting(name, feature, value):
        return request(name, "pack_set_desired", control=pack_control(feature), value=value)

    status, health, speed, after = exchange(
        request("status", "pack_status"), setting("health", "infiniteHealth", True),
        setting("speed", "gameSpeed", 2.5), request("after", "pack_status"),
    )
    edited = {**DEFAULTS, "infiniteHealth": True, "gameSpeed": 2.5}
    assert status["targetScope"] == after["targetScope"] == {"kind": "observation"}, status
    assert pack_settings(status) == DEFAULTS, status
    assert pack_settings(health) == {**DEFAULTS, "infiniteHealth": True}, health
    assert pack_settings(speed) == pack_settings(after) == edited
    assert speed["targetScope"] == {"kind": "independent"}
    speed_page = result(speed)["workbench"]
    assert speed_page["shortcutFeedback"] == "deferred"
    assert speed_page["controls"]["gameSpeed"]["value"] == 2.5
    assert speed_page["controls"]["gameSpeed"]["readback"] == {"kind": "setting"}

    # The retired parity capture repeated every detached control in a
    # second Worker journey. Keep the semantic range/type witnesses here.
    probes = [(key, True if key in FLAGS else 2.675 if key in ("gameSpeed", "movementSpeed", "damageMultiplier") else 5)
              for key in LEGACY_DEFAULTS]
    cases = [request("edit-" + key, "pack_set_desired", control=pack_control(key), value=value)
             for key, value in probes]
    cases += [request("refuse-" + key, "pack_set_desired", control=pack_control(key), value=0 if key in FLAGS else True)
              for key, _ in probes]
    *replies, final = exchange(*cases, request("all-edits", "pack_status"))
    expected = LEGACY_DEFAULTS.copy()
    for (key, value), receipt in zip(probes, replies[:len(probes)], strict=True):
        expected[key] = 2.67 if type(value) is float else value
        assert pack_settings(receipt) == migrate_settings(expected), (key, receipt)
    for receipt in replies[len(probes):]:
        assert receipt["ok"] is False and receipt["error"]["code"] == "invalid_value", receipt
    assert pack_settings(final) == migrate_settings(expected)

    # Only a complete snapshot seeds a new worker; a refused one leaves it intact.
    seeded, partial, extra, invalid, again = exchange(
        request("seed", "pack_restore", **edited),
        request("partial", "pack_restore", infiniteHealth=False),
        request("one-shot", "pack_restore", **DEFAULTS, money=250),
        request("not-a-count", "pack_restore", **{**DEFAULTS, "cellsMultiplier": True}),
        request("seeded", "pack_status"),
    )
    assert pack_settings(seeded) == pack_settings(again) == pack_settings(after), (seeded, again)
    refusal(partial, "invalid_value", "deadcells.error.invalidValue")
    refusal(extra, "invalid_value", "deadcells.error.invalidValue")
    refusal(invalid, "invalid_value", "deadcells.error.cellsMultiplierRange")

    *refused, unchanged, slowest, fastest, connect = exchange(
        setting("fast", "gameSpeed", 10.5), setting("negative", "gameSpeed", -0.1),
        setting("just-below", "gameSpeed", 0.2499), setting("just-above", "gameSpeed", 3.0001),
        setting("bool-speed", "gameSpeed", True), setting("text-speed", "gameSpeed", "2"),
        setting("int-flag", "infiniteHealth", 1), request("control-id", "pack_set_desired", control="invincible", value=True),
        request("unchanged", "pack_status"), setting("slowest", "gameSpeed", 0.25),
        setting("fastest", "gameSpeed", 3), request("connect", "connect"),
    )
    for reply, presentation in zip(refused, ["gameSpeedRange"] * 4 + ["invalidValue"] * 4, strict=True):
        refusal(reply, "invalid_value", "deadcells.error." + presentation)
    assert pack_settings(unchanged) == DEFAULTS, unchanged
    assert [pack_settings(reply)["gameSpeed"] for reply in (slowest, fastest)] == [0.25, 3.0]
    # Preserve the observed decimal tie behavior, not an assumed scaled rounding rule.
    decimal_cases = [(1.125, 1.12), (1.135, 1.14), (1.005, 1.0)]
    decimals = exchange(*(setting(f"decimal-{index}", "gameSpeed", value)
                          for index, (value, _) in enumerate(decimal_cases)))
    assert [pack_settings(reply)["gameSpeed"] for reply in decimals] == [expected for _, expected in decimal_cases]
    # No bundled manifest or unknown name can reopen the retired Worker path.
    refusal(connect, "invalid_command", "deadcells.error.invalidCommand")
    *legacy, untouched = exchange(
        *(request(f"retired-{command}", command) for command in
          ("status", "set_desired", "restore_desired", "disable_all", "live_state", "live_set")),
        request("after-retired", "pack_status"),
    )
    for reply in legacy:
        refusal(reply, "invalid_command", "deadcells.error.invalidCommand")
    assert pack_settings(untouched) == DEFAULTS, untouched

    # A profile stores the desired settings; Disable All resets them.
    *_, saved, cleared, loaded, missing = exchange(
        setting("p-health", "infiniteHealth", True), setting("p-speed", "gameSpeed", 3.0),
        setting("p-gold", "infiniteGold", True), setting("p-move", "movementSpeed", 1.25),
        setting("p-damage", "damageMultiplier", 1.25), setting("p-cell-factor", "cellsMultiplier", 2),
        request("save", "save_profile", name="Speedrun"),
        request("clear", "pack_reset_desired"), request("load", "load_profile", name="Speedrun"),
        request("missing", "load_profile", name="Nope"),
    )
    profile = migrate_settings({**LEGACY_DEFAULTS, "infiniteHealth": True, "gameSpeed": 3.0, "infiniteGold": True,
               "movementSpeed": 1.25, "damageMultiplier": 1.25, "cellsMultiplier": 2})
    assert [row["name"] for row in result(saved)["profiles"]] == ["Speedrun"], saved
    # A committed detached edit has no native observation authority.
    for receipt in (health, speed, cleared, loaded):
        assert receipt["targetScope"] == {"kind": "independent"}, receipt
        pack_settings(receipt)
    assert set(result(cleared)) == {"workbench"}, cleared
    assert set(result(loaded)) == {"workbench", "desired", "shortcuts", "profiles"}, loaded
    assert pack_settings(cleared) == DEFAULTS and pack_settings(loaded) == profile, (cleared, loaded)
    refusal(missing, "profile_not_found", "deadcells.error.profileNotFound")

    # An unreadable profile is refused. The current settings stay desired and
    # the file stays as found; the same profile loads again once repaired.
    profiles = home / "Library/Application Support/MacGamingTrainer/deadcells/profiles"
    stored, = profiles.glob("*.json")
    original = stored.read_bytes()
    saved_features = json.loads(original)["features"]
    assert saved_features == profile, saved_features
    check_workbench_feature_types(saved_features)
    check_workbench_feature_types(pack_settings(loaded))
    stored.write_bytes(b"{")
    current, corrupt, kept = exchange(setting("current", "rapidFire", True),
                                      request("corrupt", "load_profile", name="Speedrun"), request("kept", "pack_status"))
    refusal(corrupt, "profile_read_failed", "deadcells.error.profileReadFailed")
    assert pack_settings(current) == pack_settings(kept) == {**DEFAULTS, "rapidFire": True}, kept
    assert stored.read_bytes() == b"{"
    stored.write_bytes(original)
    repaired, deleted, listed, diagnostics = exchange(
        request("repaired", "load_profile", name="Speedrun"), request("delete", "delete_profile", name="Speedrun"),
        request("list", "list_profiles"), request("diagnostics", "diagnostics"),
    )
    assert pack_settings(repaired) == profile, repaired
    assert result(deleted)["profiles"] == [] and result(listed)["profiles"] == [], (deleted, listed)
    # Diagnostics pass the session and profile store and warn that the game is unreachable.
    from diagnostics_report_contract import assert_diagnostic_report
    checks = {check["id"]: check for check in assert_diagnostic_report(diagnostics)["checks"]}
    assert list(checks) == ["backend_session", "game_connection", "profile_store"], checks
    assert checks["backend_session"]["ok"] is True and checks["profile_store"]["ok"] is True, checks
    assert checks["game_connection"]["status"] == "warning", checks
    assert checks["game_connection"]["detail"] == "deadcells.status.connectionUnavailable", checks


def check_profile_files(exchange, home):
    profiles = home / "Library/Application Support/MacGamingTrainer/deadcells/profiles"
    profiles.mkdir(parents=True)
    updated = "2026-01-01T00:00:00+00:00"
    shortcuts = {"_layoutVersion": 2, "rapidFire": {"keyCode": 1, "modifiers": 256, "keyLabel": "S"}}
    future = {"Later": 9, "OverInt": 2**63, "OverUInt": 2**64 + 1}

    def profile_path(name):
        return profiles / (sha256(name.encode()) + ".json")

    def seed(name, version, features, **extra):
        raw = {"name": name, "schemaVersion": version, "gameID": "deadcells",
               "features": features, "updatedAt": updated, **extra}
        profile_path(name).write_text(json.dumps(raw, ensure_ascii=False), encoding="utf-8")

    seed("Legacy", 1, {"infiniteHealth": True, "gameSpeed": 7.0, "movementSpeed": 1.125,
                       "damageMultiplier": 2.675, "cellsMultiplier": 2}, shortcuts=shortcuts)
    seed("Slow", 1, {"infiniteHealth": False, "gameSpeed": 0})
    seed("Invalid", 1, {"infiniteHealth": 1, "gameSpeed": 1})
    for name, version in future.items():
        seed(name, version, {})
    original = {path.name: path.read_bytes() for path in profiles.glob("*.json")}

    catalog = {
        "Legacy": {"name": "Legacy", "updatedAt": updated, "id": profile_path("Legacy").stem, "shortcuts": shortcuts},
        "Slow": {"name": "Slow", "updatedAt": updated, "id": profile_path("Slow").stem, "shortcuts": {}},
        **{name: {"name": name, "updatedAt": updated, "id": profile_path(name).stem,
                  "newerSchemaVersion": str(version)} for name, version in future.items()},
    }
    ordered = [catalog[name] for name in ["Later", "Legacy", "OverInt", "OverUInt", "Slow"]]

    listed, older, slower, invalid, unchanged = exchange(
        request("file-list", "list_profiles"),
        request("read-legacy", "load_profile", name="Legacy"),
        request("read-slow", "load_profile", name="Slow"),
        request("read-invalid", "load_profile", name="Invalid"),
        request("still-slow", "pack_status"),
    )
    fast = migrate_settings({**LEGACY_DEFAULTS, "infiniteHealth": True, "gameSpeed": 3.0, "movementSpeed": 1.12,
            "damageMultiplier": 2.67, "cellsMultiplier": 2})
    slow = {**DEFAULTS, "gameSpeed": 0.25}
    assert result(listed)["profiles"] == ordered, listed
    assert_loaded_profile(older, fast, ordered, shortcuts)
    check_workbench_feature_types(pack_settings(older))
    assert_loaded_profile(slower, slow, ordered, {})
    refusal(invalid, "profile_read_failed", "deadcells.error.profileReadFailed")
    assert pack_settings(unchanged) == slow, unchanged

    probes = [
        request(f"{name}-{command}", command, name=name)
        for name in future
        for command in ("load_profile", "save_profile", "delete_profile")
    ]
    seeded, *refused, kept, after_refusals = exchange(
        request("seed-intent", "pack_restore", **fast),
        *probes,
        request("still-fast", "pack_status"),
        request("profiles-after-refusals", "list_profiles"),
    )
    for reply in refused:
        refusal(reply, "profile_unsupported_schema", "deadcells.error.profileNewerFormat")
    assert pack_settings(kept) == pack_settings(seeded) == fast, (kept, seeded)
    assert result(after_refusals)["profiles"] == ordered, after_refusals
    assert {path.name: path.read_bytes() for path in profiles.glob("*.json")} == original

    # A Unicode name and shortcut survive crossing a real worker restart.
    # Refusing adjacent malformed saves must not publish another profile.
    _, saved, unsafe_name, invalid_shortcuts = exchange(
        request("handoff", "pack_restore", **fast),
        request("save-chord", "save_profile", name="  试验  ", shortcuts=shortcuts),
        request("invalid-name", "save_profile", name="../other"),
        request("invalid-shortcuts", "save_profile", name="Bad shortcuts", shortcuts=[]),
    )
    refusal(unsafe_name, "profile_invalid", "deadcells.error.profileInvalid")
    refusal(invalid_shortcuts, "invalid_value", "deadcells.error.invalidValue")
    current_path = profile_path("试验")
    current_bytes = current_path.read_bytes()
    current = json.loads(current_bytes)
    updated_current = current.pop("updatedAt")
    assert isinstance(updated_current, str) and updated_current
    assert current == {"name": "试验", "schemaVersion": 3, "gameID": "deadcells",
                       "features": fast, "shortcuts": shortcuts}, current
    expected_profiles = [*ordered, {"name": "试验", "id": current_path.stem,
                                   "updatedAt": updated_current, "shortcuts": shortcuts}]
    assert result(saved)["profiles"] == expected_profiles, saved
    fresh, reopened, diagnostics = exchange(
        request("fresh", "pack_status"),
        request("reopen-chord", "load_profile", name="试验"),
        request("file-diagnostics", "diagnostics"),
    )
    assert pack_settings(fresh) == DEFAULTS, fresh
    assert_loaded_profile(reopened, fast, expected_profiles, shortcuts)
    assert diagnostics["targetScope"] == {"kind": "observation"}, diagnostics
    observed = result(diagnostics)
    from diagnostics_report_contract import assert_diagnostic_report
    report = assert_diagnostic_report(diagnostics)
    assert observed["connected"] is False and observed["desired"] == fast, diagnostics
    assert observed["diagnostics"]["state"] == {"connected": False, "desired": fast}, diagnostics
    checks = report["checks"]
    assert [(row["id"], row["ok"]) for row in checks] == [
        ("backend_session", True), ("game_connection", False), ("profile_store", True),
    ], checks
    assert checks[1]["status"] == "warning" and checks[1]["detail"] == "deadcells.status.connectionUnavailable", checks
    assert checks[2]["detailArguments"] == ["6"], checks
    assert checks[1]["detailPresentation"] == {
        "key": "deadcells.diagnostics.connection.speedTarget", "arguments": [
            {"kind": "localized", "text": checks[1]["detail"]},
            {"kind": "factor", "number": fast["gameSpeed"]},
        ],
    }
    assert checks[2]["detailPresentation"] == {
        "key": "deadcells.diagnostics.profileStore.multiplierTargets", "arguments": [
            {"kind": "text", "text": "6"},
            *({"kind": "factor", "number": fast[key]} for key in FACTORS),
        ],
    }
    assert {path.name: path.read_bytes() for path in profiles.glob("*.json")} == {
        **original, current_path.name: current_bytes,
    }

    copy_id = profile_path("Copy").stem
    for name in ("Later", "OverInt", "OverUInt"):
        source_id = profile_path(name).stem
        source_bytes = original[profile_path(name).name]
        exported, copied, duplicate, bad_id = exchange(
            request(f"{name}-export", "manage_newer_profile", action="export", profileId=source_id),
            request(f"{name}-copy", "manage_newer_profile", action="copy", profileId=source_id, name="Copy"),
            request(f"{name}-dup", "manage_newer_profile", action="copy", profileId=source_id, name="Copy"),
            request(f"{name}-bad", "manage_newer_profile", action="export", profileId="../bad"),
        )
        assert base64.b64decode(result(exported)["profileBytes"]) == source_bytes, exported
        copy_entry = next(row for row in result(copied)["profiles"] if row["id"] == copy_id)
        assert copy_entry["name"] == "Copy" and copy_entry["newerSchemaVersion"] == str(future[name]), copy_entry
        assert json.loads(profile_path("Copy").read_bytes()) == {**json.loads(source_bytes), "name": "Copy"}
        refusal(duplicate, "profile_write_failed", "deadcells.error.profileWriteFailed")
        refusal(bad_id, "profile_invalid", "deadcells.error.profileInvalid")
        deleted, = exchange(request(f"{name}-delete", "manage_newer_profile", action="delete", profileId=copy_id))
        assert deleted["ok"] and not profile_path("Copy").exists(), deleted
        assert {row["name"] for row in result(deleted)["profiles"]} == {row["name"] for row in expected_profiles}

    assert {path.name: path.read_bytes() for path in profiles.glob("*.json")} == {
        **original, current_path.name: current_bytes,
    }

    # The previous strict schema (v2) fails closed without overwriting or quarantining.
    strict_cases = {
        "V2Fast": {**LEGACY_DEFAULTS, "gameSpeed": 7.0},
        "V2Slow": {**LEGACY_DEFAULTS, "gameSpeed": 0},
        "V2Extra": {**LEGACY_DEFAULTS, "unknownFlag": True},
        "V2Missing": {"infiniteHealth": False, "gameSpeed": 1.0},
    }
    strict_bytes = {}
    for name, features in strict_cases.items():
        seed(name, 2, features)
        strict_bytes[name] = profile_path(name).read_bytes()
    replies = exchange(
        request("before-v2", "load_profile", name="试验"),
        *(request(f"load-{name}", "load_profile", name=name) for name in strict_cases),
        request("after-v2", "pack_status"),
    )
    assert pack_settings(replies[0]) == pack_settings(replies[-1]) == fast, replies[-1]
    for name, reply in zip(strict_cases, replies[1:-1]):
        refusal(reply, "profile_read_failed", "deadcells.error.profileReadFailed")
        assert profile_path(name).read_bytes() == strict_bytes[name]
        assert not list(profiles.glob(profile_path(name).name + ".corrupt-*"))


def check_corrupt_profile_replacement(exchange, home):
    profiles = home / "Library/Application Support/MacGamingTrainer/deadcells/profiles"
    profiles.mkdir(parents=True)

    def profile_path(name):
        return profiles / (sha256(name.encode()) + ".json")

    def profile(name, **extra):
        raw = {"name": name, "schemaVersion": 1, "gameID": "deadcells",
               "features": {"infiniteHealth": False, "gameSpeed": 1}, "updatedAt": "2026-01-01", **extra}
        return json.dumps(raw, separators=(",", ":")).encode()

    def at_repair_limit(document, length):
        prefix = document[:-1]
        return prefix + b" " * (length - len(prefix))

    broken = profile_path("Repair")
    original = at_repair_limit(profile("Repair", shortcuts={"_layoutVersion": 2}), 64 * 1024)
    broken.write_bytes(original)
    # The deep file is genuinely valid JSON, not a broken truncation.
    deep = profile("Deep")[:-1] + b',"extra":' + b'[' * 1024 + b'0' + b']' * 1024 + b'}'
    protected = {
        "Deep": deep,
        "TooWide": at_repair_limit(profile("TooWide"), 64 * 1024 + 1),
        "EarlyEOF": b'{"name":"EarlyEOF","features":{',
        "WrongGame": profile("WrongGame", gameID="hades"),
        "UnknownVersionType": profile("UnknownVersionType", schemaVersion="1"),
        "UnknownField": profile("UnknownField", futureMetadata={"keep": True}),
        # A broad but small object must not cause a document scan per unknown key under the writer lock.
        "WideEnvelope": profile("WideEnvelope", **{f"k{i}": 0 for i in range(4096)})[:-1],
        "WrongName": profile("Other")[:-1],
        "FutureMissingBrace": profile("FutureMissingBrace", schemaVersion=9)[:-1],
        "FutureShortcuts": profile("FutureShortcuts", shortcuts={"_layoutVersion": 9})[:-1],
        "DuplicateSchema": b'{"schemaVersion":1,' + profile("DuplicateSchema")[1:-1],
        # A valid schema integer wider than binary64 can represent.
        "FutureWideNumber": b'{"schemaVersion":' + b'9' * 350 + b',"name":"FutureWideNumber"}',
    }
    for name, data in protected.items():
        profile_path(name).write_bytes(data)
    unreadable = profile_path("Unreadable")
    unreadable.mkdir()
    (unreadable / "owned").write_bytes(b"leave in place")

    listed, load, delete, unrelated, *refused = exchange(
        request("malformed-list", "list_profiles"),
        request("malformed-load", "load_profile", name="Repair"),
        request("malformed-delete", "delete_profile", name="Repair"),
        request("not-a-file", "save_profile", name="Unreadable"),
        *(request(f"protected-{name}", "save_profile", name=name) for name in protected),
    )
    assert result(listed)["profiles"] == [], listed
    for reply in (load, delete, *refused):
        refusal(reply, "profile_read_failed", "deadcells.error.profileReadFailed")
    refusal(unrelated, "profile_write_failed", "deadcells.error.profileWriteFailed")
    assert broken.read_bytes() == original
    assert all(profile_path(name).read_bytes() == data for name, data in protected.items())
    assert (unreadable / "owned").read_bytes() == b"leave in place"
    assert not list(profiles.glob("*.corrupt-*"))

    _, saved, loaded = exchange(
        request("set-recovery-speed", "pack_set_desired", control="gameSpeed", value=1.75),
        request("explicit-replacement", "save_profile", name="Repair", shortcuts={"_layoutVersion": 2}),
        request("read-replacement", "load_profile", name="Repair"),
    )
    receipt = result(saved)
    assert [item["name"] for item in receipt["profiles"]] == ["Repair"], receipt
    backup = Path(receipt["profileRecoveryPath"])
    assert backup.parent == profiles and backup.name.startswith(broken.name + ".corrupt-"), receipt
    assert backup.read_bytes() == original and stat.S_IMODE(backup.stat().st_mode) == 0o600
    assert pack_settings(loaded) == {**DEFAULTS, "gameSpeed": 1.75}
    assert json.loads(broken.read_bytes())["features"]["gameSpeed"] == 1.75

    saved_again, = exchange(request("ordinary-replacement", "save_profile", name="Repair"))
    assert "profileRecoveryPath" not in result(saved_again)
    assert set(profiles.glob("*.corrupt-*")) == {backup} and backup.read_bytes() == original
    assert all(profile_path(name).read_bytes() == data for name, data in protected.items())


def check_workshop_rules(exchange, home):
    data = {"sheets": [
        {"name": "hero", "lines": [{
            "id": "Beheaded", "props": {"heroLife": 100, "runSpd": 0.25},
            "skills": [
                {"skill": "DodgeRoll", "cooldown": 0.4, "props": {"power": 0.8}},
                {"skill": "HealFlask", "cooldown": 0.5, "props": {"power": 0.6}},
                {"skill": "JumpBeheaded", "props": {"power": 0.4}},
            ],
        }]},
        {"name": "weapon", "lines": [{"item": "TestBlade", "strikeChain": [{"power": [25, 35], "coolDown": 0.25}]}]},
        {"name": "item", "lines": [{"id": "TestFlame", "group": 3, "castCD": 12, "name": "Test Flame"},
                                   {"id": "TestOther", "group": 8, "castCD": 12, "name": "Test Other"}]},
        {"name": "difficulty", "lines": [{"goldRatio": 1, "cellDropMultiplier": 2, "fountainLockLevel": 3}]},
        {"name": "blueprintDrop", "lines": [{"chance": 0.2}]},
        {"name": "level", "lines": [{"tripleUps": 1, "doubleUps": 0}, {"tripleUps": 0, "doubleUps": 0}]},
    ]}
    source = home / "rules.pak"
    raw = pak(json.dumps(data).encode(), 0)
    source.write_bytes(raw)
    destination = home / "rule-exports"
    destination.mkdir()
    changes = {"health": 2.0, "flaskHealing": 2, "rollCooldown": 0.5, "jumpStrength": 1.5, "weaponDamage": 3,
               "skillCooldown": 0.5, "cells": 4, "openFountains": True, "blueprintDrops": 8, "normalScrolls": 2}

    def export(name, edits):
        return request(name, "export_workshop", source=str(source), destination=str(destination), changes=edits)

    catalog, exported, *refused = exchange(
        request("rules-catalog", "workshop_catalog", source=str(source)), export("rules-export", changes),
        export("rules-unchanged", {"health": 1}), export("rules-unknown", {"not_a_rule": 3}),
        export("rules-no-values", {"health": 2, "gravity": 1.5}),
    )
    assert {"health", "cells", "weaponDamage", "skillCooldown", "normalScrolls"} <= {
        row["id"] for row in result(catalog)["rules"]
    }, catalog
    assert set(result(exported)["changed"]) == set(changes), exported
    folder = Path(result(exported)["folder"])
    archive = (folder / "res.pak").read_bytes()
    _, _, start, size = struct.unpack_from("<3sBII", archive)
    content = archive[start:start + size]
    assert archive == pak(content, 0), archive[:start]
    sheets = {sheet["name"]: sheet["lines"] for sheet in json.loads(content)["sheets"]}
    assert sheets["hero"][0]["props"] == {"heroLife": 200, "runSpd": 0.25}
    dodge, flask, jump = sheets["hero"][0]["skills"]
    assert dodge == {"skill": "DodgeRoll", "cooldown": 0.2, "props": {"power": 0.8}}, dodge
    assert flask == {"skill": "HealFlask", "cooldown": 0.5, "props": {"power": 1.0}}, flask
    assert abs(jump["props"]["power"] - 0.6) < 1e-8, jump
    assert sheets["weapon"][0]["strikeChain"][0]["power"] == [75, 105]
    assert [row["castCD"] for row in sheets["item"]] == [6, 12]
    assert sheets["difficulty"][0]["cellDropMultiplier"] == 8 and sheets["difficulty"][0]["fountainLockLevel"] == 0
    assert sheets["blueprintDrop"][0]["chance"] == 1 and [row["tripleUps"] for row in sheets["level"]] == [3, 0]
    # No effect and an unknown rule are refused. The last export is refused only because this
    # source has no gravity value to change, even though its health change is valid.
    for reply in refused:
        refusal(reply, "workshop_export_failed", "deadcells.workshop.exportFailed")
    assert set(destination.iterdir()) == {folder} and source.read_bytes() == raw


def main(root, worker):
    manifest = json.loads((root / "module.json").read_bytes())
    scratch = root / "tmp"
    scratch.mkdir()
    claimed = 0

    def session(name):
        # A separate home keeps each group's saves, profiles and exports apart.
        home = root / name
        home.mkdir()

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
        return exchange, roots, home

    exchange, roots, home = session("home")
    check_saves(exchange, roots, manifest["steamAppId"], home)
    check_workshop(exchange, home)
    check_composed_workshop_export(exchange, home)
    check_workshop_numeric_operands(exchange, home)
    check_data_descriptions(exchange, home)
    exchange, roots, home = session("members")
    check_backup_members(exchange, roots, manifest["steamAppId"])
    exchange, roots, home = session("pending-recovery")
    check_interrupted_target_scope(exchange, roots, manifest["steamAppId"], home)
    exchange, _, home = session("settings")
    check_recovered_settings(exchange)
    check_detached_settings(exchange, home)
    check_workshop_rules(exchange, home)
    exchange, _, home = session("profile-files")
    check_profile_files(exchange, home)
    exchange, _, home = session("corrupt-profile-replacement")
    check_corrupt_profile_replacement(exchange, home)
    print(f"Dead Cells independent offline contract: {claimed} Swift Host replies")


if __name__ == "__main__":
    root = Path(__file__).resolve().parent
    main(root, Path(sys.argv[1]) if len(sys.argv) == 2 else root / "worker")
