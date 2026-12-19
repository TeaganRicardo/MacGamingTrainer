"""Independent deep Lua details and their expected v16 Save bytes."""

import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from hades_save import Entries, RawNumber, build_save, check_edited_save, root_state, roots

DEPTHS = (169, 170, 171, 200, 249)

HARNESS = r'''
import Foundation

struct Detail: Decodable { let row: HadesSaveEditorRow }
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for depth in [169, 170, 171, 200, 249] {
    let input = try String(contentsOf: directory.appendingPathComponent("\(depth).json"), encoding: .utf8)
    guard let envelope = try TrainerJSON.object(with: Data(input.utf8)) as? [String: Any],
          let result = envelope["result"] as? [String: Any] else { fatalError("wire depth \(depth)") }
    // The details consumer reserializes the decoded result before Decodable.
    let data = try JSONSerialization.data(withJSONObject: result)
    let detail = try JSONDecoder().decode(Detail.self, from: data)
    guard let value = detail.row.typedValue,
          let unchanged = HadesSaveValue.inputJSON(value.json), unchanged == value,
          let changed = HadesSaveValue.inputJSON(value.json.replacingOccurrences(of: "edit-me", with: "edited"))
    else { fatalError("typed prefill/edit depth \(depth)") }
    let request: [String: Any] = ["command": "save_editor_stage", "params": [
        "entryId": detail.row.id, "baselineGeneration": detail.row.baselineGeneration,
        "operation": "set", "value": changed.object]]
    let output: [String: Any] = ["depth": depth, "unchanged": unchanged.object, "request": request]
    print(String(data: try JSONSerialization.data(withJSONObject: output), encoding: .utf8)!)
}
'''


def _pairs(entries, array):
    return {"luaType": "table", "encoding": "pairs", "arraySize": array, "hashSize": len(entries) - array,
            "entries": [item for key, value in entries for item in (key, value)]}


def wire(node):
    if node is None:
        return {"luaType": "nil"}
    if isinstance(node, Entries):
        return _pairs([(wire(key), wire(value)) for key, value in node.entries], node.array)
    if isinstance(node, RawNumber):
        return {"luaType": "number", "encoding": "ieee754", "value": node.raw.hex()}
    if isinstance(node, bytes):
        return {"luaType": "string", "encoding": "base64", "value": base64.b64encode(node).decode("ascii")}
    if isinstance(node, bool):
        return {"luaType": "boolean", "value": node}
    if isinstance(node, (int, float)):
        return {"luaType": "number", "value": node}
    if isinstance(node, str):
        return {"luaType": "string", "value": node}
    raise TypeError(type(node))


def deep_value(depth, label="edit-me"):
    node = Entries([
        (1, label), ("same", True), ("same", False),
        ("zero", RawNumber("0000000000000080")), ("nan", RawNumber("010000000000f87f")),
        ("bytes", b"\xff\x00"), (True, 2 ** 100),
    ], array=1)
    for index in range(depth):
        node = Entries([("child-" + str(index), node)])
    return node


def run_deep_details(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades-deep-details-") as temporary:
        base = Path(temporary)
        for depth in DEPTHS:
            row = {"id": "p:fixture:1", "baselineGeneration": "fixture", "name": "Saved globals",
                   "englishName": "Saved globals", "group": "Global state", "groupId": "root:1",
                   "owner": "", "ownerId": "root:1", "valueType": "table", "displayValue": "1 entries",
                   "typedValue": wire(deep_value(depth)), "hasChildren": True, "editable": True, "operations": ["set"]}
            (base / f"{depth}.json").write_text(json.dumps({"ok": True, "result": {"row": row}}))

        output = subprocess.check_output([str(binary), str(base)], text=True)
        results = [json.loads(line) for line in output.splitlines()]
        assert [result["depth"] for result in results] == list(DEPTHS)
        for result in results:
            depth = result["depth"]
            assert result["unchanged"] == wire(deep_value(depth)), depth
            assert result["request"] == {
                "command": "save_editor_stage", "params": {
                    "entryId": "p:fixture:1", "baselineGeneration": "fixture", "operation": "set",
                    "value": wire(deep_value(depth, "edited")),
                }
            }, depth
    print("hades_deep_details_swift_edit_wire_ok")


def exercise(binary):
    from macos_fixture_policy import launch_fixture

    module = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="mgt-hades-deep-save-") as temporary:
        base = Path(temporary)
        saves = base / "saves"
        saves.mkdir()
        (base / "data").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(module / "data" / name, base / "data" / name)
        manifest = json.loads((module / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(saves)
        (base / "module.json").write_text(json.dumps(manifest))

        originals = {}
        for depth in DEPTHS:
            source = saves / f"Profile{depth}.sav"
            target = saves / f"Profile{depth}_Temp.sav"
            originals[depth] = build_save(extra=(deep_value(depth),))
            source.write_bytes(originals[depth])
            target.write_bytes(build_save(marker="not-the-source"))
            (base / f"edit-{depth}.json").write_text(json.dumps(wire(deep_value(depth, "edited"))))

        (base / "depths.json").write_text(json.dumps(DEPTHS))
        launch_fixture([binary, base, "deep"], journey="hades.save_deep", provisional=True,
                       env=dict(os.environ, HOME=str(base)), check=True)
        for depth in DEPTHS:
            assert json.loads((base / f"detail-{depth}.json").read_bytes()) == wire(deep_value(depth)), depth
            assert (saves / f"Profile{depth}.sav").read_bytes() == originals[depth], depth
            check_edited_save(saves / f"Profile{depth}_Temp.sav", roots(root_state(), deep_value(depth, "edited")))
    print("hades_deep_details_swift_edit_native_roundtrip_ok")
