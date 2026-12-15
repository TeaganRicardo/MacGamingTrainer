"""Swift slot and settings codecs against generated fixtures. No real game data or Save service."""

import json
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))
import deadcells_save_vectors as vectors  # noqa: E402
from deadcells_save_vectors import check_scalar_edit, envelope, scalar_slot  # noqa: E402
from games.deadcells.editor.binary import SlotCodec  # noqa: E402
from games.deadcells.editor.settings import SettingsCodec, SettingsFormatError  # noqa: E402
from games.deadcells.editor.binary.save_container import SaveContainer, SaveFormatError  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402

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


# One set of generated inputs for two oracles: the Python codecs below, and the
# independently written outcomes that deadcells_save_vectors.py replays alone.
inputs = [raw for raw, _ in vectors.container_vectors()]
cases = [(envelope(chunks), edits) for chunks, edits, _ in vectors.slot_vectors()]
changes = [(name, raw, edits) for name, raw, edits, _ in vectors.settings_vectors()]
scalar_input = scalar_slot(17)
options, opaque = vectors.OPTIONS, vectors.OPAQUE_SETTINGS
fields = ROOT / "Modules/deadcells/backend/editor/settings_fields.json"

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
    # #1530: replay the independent outcomes with only the prebuilt probe and stdlib.
    launch_fixture([sys.executable, "-I", "-S", vectors.__file__, binary, layouts, fields],
                   journey="deadcells_swift_slot", provisional=True, check=True)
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
