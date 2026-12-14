"""Swift slot and settings codecs against generated Python fixtures. No real game data or Save service."""

import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
import zlib

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))
from games.deadcells.editor.binary import SlotCodec, hxbit  # noqa: E402
from games.deadcells.editor.settings import SettingsCodec, SettingsFormatError  # noqa: E402
from games.deadcells.editor.binary.save_container import SaveContainer, SaveFormatError  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402
from test_deadcells_binary_editor import _hxs, _int, _save, _string, check_scalar_edit, scalar_slot, slot  # noqa: E402

HARNESS = r'''
import Foundation
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let count = Int(CommandLine.arguments[2])!
var observations = [String]()
for i in 0..<count {
    let data = try Data(contentsOf: directory.appendingPathComponent("in-\(i)"))
    do {
        let decoded = try DeadCellsSaveContainer(data)
        let unchanged = try decoded.encoded(replacing: decoded.chunks)
        precondition(unchanged == data)
        let result = try decoded.encoded(replacing: [1: decoded.chunks[1]! + Data([0x0, 0xde, 0xad])])
        try result.write(to: directory.appendingPathComponent("out-\(i)"))
        observations.append("ok")
    } catch let error as DeadCellsSaveError {
        observations.append(error.description)
    }
}
let layouts = try DeadCellsHXS.EnumLayouts(data: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
let changes = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("edits"))) as! [[[Any]]]
var reports = [[String: Any]]()
for (i, edits) in changes.enumerated() {
    let original = try Data(contentsOf: directory.appendingPathComponent("slot-\(i)"))
    do {
        let slot = try DeadCellsSlot(original, layouts: layouts)
        let candidate = try slot.applying(edits.map { ($0[0] as! String, $0[1] as! NSNumber) })
        let entries: [[Any]] = candidate.entries.map { [$0.id, $0.value, $0.nativeName ?? ""] }
        try candidate.bytes.write(to: directory.appendingPathComponent("edited-\(i)"))
        reports.append(["entries": entries])
    } catch let error as DeadCellsSaveError {
        reports.append(["error": error.description])
    }
}
let fieldData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4]))
let fields = try JSONDecoder().decode(DeadCellsSettings.Fields.self, from: fieldData)
let requests = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("changes"))) as! [[Any]]
var settings = [[String: Any]]()
for (i, request) in requests.enumerated() {
    let original = try Data(contentsOf: directory.appendingPathComponent("settings-\(i)"))
    do {
        let family: DeadCellsSettings.Family = request[0] as! Bool ? .options : .custom
        let document = try DeadCellsSettings(original, family: family, fields: fields)
        precondition(document.bytes == original)
        let edits = request[1] as! [[Any]]
        let result = try document.applying(edits.map { ($0[0] as! String, $0[1] as! NSNumber) })
        let entries: [[Any]] = result.entries.map { [$0.id, $0.path, $0.field.kind.rawValue, $0.value] }
        try result.bytes.write(to: directory.appendingPathComponent("result-\(i)"))
        settings.append(["entries": entries])
    } catch let error as DeadCellsSaveError {
        settings.append(["error": error.description])
    }
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: [observations, reports, settings]))
'''


def signed(flags, compressed):
    raw = _save({1: b""})[:5] + bytes(20) + _save({1: b""})[25:55] + struct.pack("<I", flags) + compressed
    return raw[:5] + hashlib.sha1(raw).digest() + raw[25:]


def blueprint_graph(same_record, first="SameID", second="SameID"):
    item = ("tool.ItemProgress", [("itemId", b"\x04"), ("unlocked", b"\x03")])
    meta = ("tool.ItemMetaManager", [("itemProgress", b"\x09\x06" + _string(item[0]))])
    user = ("User", [("deathMoney", b"\x01"), ("itemMeta", b"\x06" + _string(meta[0]))])
    row = _string(first) + b"\x01"
    tail = _int(3) if same_record else _int(4) + _string(second) + b"\x01"
    return _save({1: _hxs((user, meta, item), b"\x01\x32\x02\x03\x03" + row + tail)})


def opaque_fields():
    # An unrelated vector, string map, nullable, self-reference and no-save
    # descriptor precede the two editable scalar leaves.
    user = ("User", [
        ("list", b"\x0c\x01"), ("map", b"\x08\x04\x01"), ("option", b"\x0d\x01"),
        ("self", b"\x06" + _string("User")), ("ignored", b"\x16\x01"),
        ("deathMoney", b"\x10"), ("deathCells", b"\x0b\x01"),
    ])
    data = b"\x01\x02\x2a\x02" + _string("Key") + b"\x01\x01\x09\x01" + struct.pack("<q", 2**53 + 1) + _int(50)
    return _save({1: _hxs((user,), data), 128: b"\0unchanged\xff"})


def inline_fields():
    # The interface is first defined with its big-endian runtime class hash.
    # An inline value carries both nullable and mandatory properties.
    child = ("TestChild", [("flag", b"\x11\x01")])
    interface = b"\x13" + _string("TestInterface")
    inline = b"\x0a\x03\x04" + _string("title") + b"\x00\x04\x03\x00\x01"
    user = ("User", [
        ("child", interface), ("again", interface), ("inline", inline),
        ("raw", b"\x05"), ("deathCells", b"\x15\x01"),
    ])
    data = _int(1) + _int(2) + struct.pack(">H", hxbit.class_hash(child[0])) + _int(3) + _int(2)
    data += _int(2) + _string("中文") + _int(-3) + b"\x04abc" + _int(0)
    return _save({1: _hxs((user, child), data)})


def scalar_field(descriptor, value):
    return _save({1: _hxs((("User", [("deathCells", descriptor)]),), _int(1) + value)})


progression = {
    "progression.rune.TeleportKey": False, "progression.rune.LadderKey": True,
    "progression.unlockedBossCells": 3, "progression.bossRuneActivated": 3,
    "progression.blueprint.0.unlocked": False, "progression.blueprint.0.investedCells": 24,
    "progression.deathMoney": 127, "progression.deathCells": 128,
}
checkpoint = {
    "checkpoint.money": 4321, "checkpoint.cells": 22, "checkpoint.life": 120, "checkpoint.maxLife": 200,
}
scalar_input = scalar_slot(17)
cases = [
    (scalar_input, {"progression.deathCells": 300}),
    (inline_fields(), {"progression.deathCells": 99999}),
    (scalar_field(b"\x01", _int(2) + bytes(8)), {"progression.deathCells": 3}),
    (scalar_field(b"\x01", _int(2) + b"\x99"), {}),
    (scalar_field(b"\x0b" * 97 + b"\x01", b"\x00"), {}),
    (scalar_field(b"\x09\x01", _int(200_001)), {}),
    (scalar_field(b"\x10", bytes(3)), {}),
    (scalar_field(b"\x06" + _string("Unknown"), _int(2)), {}),
    (scalar_field(b"\x07" + _string("Unknown"), _int(1)), {}),
    (scalar_field(b"\xff", _int(1)), {}),
    (slot(), {}), (slot(active_scene=True), checkpoint), (slot(), checkpoint),
    (slot(opaque_game=True), progression), (slot(checkpoint=False), progression),
    (slot(forge=((0, 17), (1, 125), (2, 41), (3, 53))), {**progression, "progression.forge.1": 333}),
    (slot(forge=((1, 1), (1, 2), (3, 3))), {"progression.forge.3": 0}),
    (slot(forge=((1, 1), (1, 2))), {"progression.forge.1": 4}),
    (opaque_fields(), {"progression.deathMoney": 54321, "progression.deathCells": 255}),
    # Distinct native strings may render identically. Only a true duplicate is ambiguous.
    (blueprint_graph(False, "Caf\u00e9", "Cafe\u0301"), {}),
    (blueprint_graph(True), {"progression.blueprint.0.unlocked": False}),
    (blueprint_graph(False), {}), (blueprint_graph(False), {"progression.blueprint.0.unlocked": False}),
    (slot(), {"checkpoint.life": 101}), (slot(), {"progression.bossRuneActivated": 1}),
    (slot(), {"progression.deathMoney": True}), (slot(), {"progression.rune.Unknown": True}),
    (slot(), {"progression.blueprint.0.unlocked": 0}), (slot(), {"progression.deathCells": 100_000}),
    (slot(forge=((1, 4),)), {"progression.forge.1": -1}), (slot(), {"checkpoint.life": 0}),
    (slot(opaque_game=True), checkpoint), (_save({1: b"invalid"}), {}), (_save({1: b"\x04HXS\x01"}), {}),
]
header = struct.pack("<I", 3)
data = zlib.compress(header + b"abc")
inputs = [
    slot(), slot(opaque_game=True), slot(checkpoint=False), slot(active_scene=True),
    _save({1: bytes(range(256)) * 513, 2: b"opaque", 4: b"", 8: b"more", 128: b"future", 256: b"tail"}),
    b"", slot()[:-1], signed(0, data), signed(0x201, data), signed(1, data[:-1]), signed(1, data + data),
    signed(1, b"xyz"), signed(1, zlib.compress(b"")), signed(1, zlib.compress(header)),
    signed(1, zlib.compress(header + b"abcd")), signed(1, zlib.compress(struct.pack("<I", 2**32 - 1))),
]
options, custom = "dc_options.json", "customGameData_3_customPreset_12.json"
editor = ROOT / "Modules/deadcells/backend/editor"
fields = editor / "settings_fields.json"
specs = json.loads(fields.read_bytes())
assist = {row["name"]: False if row["kind"] == "boolean" else row["minimum"] for row in specs["assist"]}
presets = {row["name"]: False if row["kind"] == "boolean" else row["minimum"] for row in specs["custom"]}
option_data = json.dumps({
    "assistMode": assist, "savedAssistMode": dict(reversed(list(assist.items()))),
    "showModsUI": False, "startingMoney": 123,
}).encode()
custom_data = json.dumps({"showModsUI": True, **presets}).encode()
opaque = rb'{"unknown":[{},1.2300,-0.0,9007199254740993,"\u4e2d,:\""], "showModsUI" : false}'
changes = [
    (options, option_data, {}), (custom, custom_data, {}),
    (options, opaque, {"options.showModsUI": True}),
    (options, option_data, {"assist.revealMap": True, "assistCurrent.enemyHealth": 0.75}),
    (options, option_data, {"assist.gameContinue": 1.0}), (options, option_data, {"assist.enemyHealth": False}),
    (options, option_data, {"assist.enemyHealth": 0.19}), (options, option_data, {"assist.gameContinue": 7}),
    (custom, custom_data, {"custom.fixedSeed": 2**31}), (custom, custom_data, {"custom.fixedSeed": True}),
    (custom, custom_data, {"custom.randomHead": 1}), (custom, custom_data, {"options.showModsUI": False}),
    (options, b'{"assistMode": null, "enabled": true}', {}),
    (options, b'{"savedAssistMode":{"enabled":1},"showModsUI":0}', {}),
    (options, b'{"showModsUI":true,"extra": [{"a":1,"\\u0061":2}]}', {}),
    *((options, malformed, {}) for malformed in (
        b'[]', b'{', b'{"showModsUI":true,}', b'{"showModsUI":true,"other": [1, ]}',
        b'{"showModsUI":true,"x":1e999}', b'{"showModsUI":true,"x":NaN}', b'{"showModsUI":true,"x":-Infinity}',
        b'{"showModsUI":true,"x":01}', b'{"showModsUI":false,"showModsUI":true}',
    )),
]
for domain, name in (("assist", "assist"), ("assistCurrent", "assist"), ("options", "options"), ("custom", "custom")):
    path, raw = (custom, custom_data) if name == "custom" else (options, option_data)
    for row in specs[name]:
        value = True if row["kind"] == "boolean" else row["maximum"]
        changes.append((path, raw, {domain + "." + row["name"]: value}))

with tempfile.TemporaryDirectory(prefix="mgt-slot-codec-") as temporary:
    directory = Path(temporary)
    for i, payload in enumerate(inputs):
        (directory / f"in-{i}").write_bytes(payload)
    for i, (payload, _) in enumerate(cases):
        (directory / f"slot-{i}").write_bytes(payload)
    (directory / "edits").write_text(json.dumps([list(edits.items()) for _, edits in cases]))
    for i, (_, raw, _) in enumerate(changes):
        (directory / f"settings-{i}").write_bytes(raw)
    (directory / "changes").write_text(json.dumps([[path == options, list(edits.items())] for path, _, edits in changes]))
    harness, binary = directory / "main.swift", directory / "codec"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        *(ROOT / f"Modules/deadcells/worker/Save/DeadCells{name}.swift" for name in ("SaveContainer", "HXS", "Slot", "Settings")),
        ROOT / "Modules/deadcells/worker/DeadCellsJSON.swift",
        harness,
    ])
    layouts = ROOT / "Modules/deadcells/backend/editor/binary/enum_layouts.json"
    response = launch_fixture([binary, directory, str(len(inputs)), layouts, fields], journey="deadcells_swift_slot",
                              provisional=True, capture_output=True, check=True)
    observed, reports, settings = json.loads(response.stdout)
    assert len(observed) == len(inputs)
    for i, payload in enumerate(inputs):
        try:
            original = SaveContainer.decode(payload)
        except SaveFormatError as error:
            assert observed[i] == str(error), (i, observed[i], error)
            continue
        assert observed[i] == "ok", (i, observed[i])
        output = (directory / f"out-{i}").read_bytes()
        assert output[:5] == payload[:5] and output[25:59] == payload[25:59]
        expected = {**original.chunks, 1: original.chunks[1] + b"\0\xde\xad"}
        assert SaveContainer.decode(output).chunks == expected
    codec = SlotCodec("user_0.dat")
    assert len(reports) == len(cases)
    accepted = 0
    for i, (payload, edits) in enumerate(cases):
        try:
            candidate = codec.decode(payload).stage(edits)
        except (SaveFormatError, SettingsFormatError) as error:
            assert reports[i] == {"error": str(error)}, (i, error, reports[i])
            assert not (directory / f"edited-{i}").exists()
            continue
        accepted += 1
        entries = [[key, entry.value, entry.native_name or ""] for key, entry in candidate.entries.items()]
        assert reports[i] == {"entries": entries}, (i, reports[i], entries)
        output = (directory / f"edited-{i}").read_bytes()
        if not edits:
            assert output == payload
        # Includes both checkpoint copies, opaque scene suffix and unknown chunks.
        assert SaveContainer.decode(output).chunks == candidate.container.chunks, i
        if payload == scalar_input:
            check_scalar_edit(output)
    assert accepted == 14
    assert len(settings) == len(changes)
    for i, (path, payload, edits) in enumerate(changes):
        try:
            candidate = SettingsCodec(path).decode(payload).stage(edits)
        except SettingsFormatError as error:
            assert settings[i] == {"error": str(error)}, (i, error, settings[i])
            assert not (directory / f"result-{i}").exists()
            continue
        entries = [[key, list(entry.path), entry.field.kind, entry.value] for key, entry in candidate.entries.items()]
        assert settings[i] == {"entries": entries}, (i, settings[i], entries)
        output = (directory / f"result-{i}").read_bytes()
        assert json.loads(output) == json.loads(candidate.raw), i
        if payload == opaque:
            assert output == opaque.replace(b"false", b"true")
    print(f"Dead Cells: {len(inputs)} container, {len(cases)} HXS slot and {len(changes)} settings comparisons match Python")
