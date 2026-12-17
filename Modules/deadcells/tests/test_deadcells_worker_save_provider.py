"""Replay Dead Cells Save against independent expectations and the Python editor."""

import json
import os
import shutil
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core.module_manifest import GameModuleManifest, SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.save_resolution import SaveProviderContext, resolve_save_files  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
from deadcells_editor_vectors import prepare  # noqa: E402
from games.deadcells.editor.binary import SlotCodec  # noqa: E402
from games.deadcells.editor.workspace import make_settings_editor  # noqa: E402
from games.deadcells.save_provider import DeadCellsSaveProvider  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402

HARNESS = r'''
import Foundation
let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
struct Manifest: Decodable { let id, steamAppId: String; let saveManagement: SaveManagement }
let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: home.appendingPathComponent("module.json")))
let service = try CoreSaveService(gameID: manifest.id, spec: manifest.saveManagement, dataDirectory: home,
                                  home: home, provider: DeadCellsSaveProvider(), running: { true })
let members = try service.resolve().map { $0.key.identity }
let fixture = home.appendingPathComponent("fixture")
let spec = SaveManagement(roots: [.init(id: "local", path: fixture.path, include: ["*.dat", "*.json"])],
                          hotBackup: true, restorePolicy: "hotPreferred", stagedRestore: true)
let store = try CoreSaveService(gameID: manifest.id, spec: spec, dataDirectory: home.appendingPathComponent("swift"),
                                home: home, provider: DeadCellsSaveProvider(), running: { true })
let codec = try DeadCellsEditor(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
let editor = CoreSaveEditor(service: store, codec: codec)
func identity(_ name: String) -> [String:String] { ["rootId": "local", "relativePath": name] }
let slot = identity("user_0.dat"), options = identity("dc_options.json"), custom = identity("customGameData_0.json")
let second = identity("customGameData_1_customPreset_3.json")
func run(_ command: String, _ doc: SaveObject = [:], _ arguments: SaveObject = [:]) throws -> SaveObject {
    let base = doc.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
    return try editor.dispatch("save_editor_" + command, params: base.merging(arguments) { _, new in new })
}
func expect(_ code: String, _ operation: () throws -> SaveObject) throws {
    do { _ = try operation(); fatalError("Expected \(code)") }
    catch let failure as SaveFailure { precondition(failure.code == code, failure.description) }
}
func stage(_ doc: SaveObject, _ id: String, _ value: Any) throws -> SaveObject {
    try run("stage", doc, ["entryId": id, "operation": "set", "value": value])
}
// A Steam destination can disappear after staging. Its return must not
// silently authorize a write, even when the path and bytes match again.
do {
    let presets = CoreSaveEditor(service: service, codec: codec)
    let name = "customGameData_3.json"
    let local = SaveKey(rootID: "local", relativePath: name)
    let source = SaveKey(rootID: "steam", relativePath: "003/\(manifest.steamAppId)/remote/\(name)")
    let target = SaveKey(rootID: "steam", relativePath: "12/\(manifest.steamAppId)/remote/\(name)")
    let originals = [
        local: Data(#"{"startingMoney":42}"#.utf8),
        source: Data(#"{"startingMoney":17,"opaque":18446744073709551617}"#.utf8),
        target: Data(#"{"startingMoney":19}"#.utf8),
    ]
    for (key, bytes) in originals { try bytes.write(to: service.live(key).url) }
    let doc = try presets.dispatch("save_editor_open", params: ["source": source.identity, "target": target.identity])
    let context = doc.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
    func command(_ action: String, _ params: SaveObject = [:]) throws -> SaveObject {
        try presets.dispatch("save_editor_" + action, params: context.merging(params) { _, new in new })
    }
    let staged = try command("stage", ["entryId": "custom.startingMoney", "operation": "set", "value": 321])
    precondition(staged["count"] as? Int == 1)

    let account = service.roots["steam"]!.appendingPathComponent("12")
    let parked = home.appendingPathComponent("parked")
    try FileManager.default.moveItem(at: account, to: parked)
    try expect("save_target_changed") { try command("apply") }
    precondition(!FileManager.default.fileExists(atPath: account.path))
    try FileManager.default.moveItem(at: parked, to: account)
    try expect("invalid_request") { try command("apply") }
    let snapshots = try service.inventory()
    precondition(snapshots.isEmpty)
    func checkFiles(targetBytes: Data) throws {
        for (key, bytes) in originals {
            let current = try service.live(key).data()
            precondition(current == (key == target ? targetBytes : bytes))
        }
    }
    try checkFiles(targetBytes: originals[target]!)

    let selected = try command("target", ["target": target.identity])
    precondition((selected["review"] as! NSDictionary).isEqual(to: staged))
    let receipt = try command("apply")
    precondition(receipt["verified"] as? Bool == true && receipt["target"] as? [String:String] == target.identity)
    precondition(receipt["hot"] as? Bool == true && receipt["runtimeReloaded"] as? Bool == false)
    let checkpoint = receipt["previousSnapshotId"] as! String
    let saved = try service.read(target, snapshotID: checkpoint)
    precondition(saved == originals[target])
    let expected = Data(#"{"startingMoney":321,"opaque":18446744073709551617}"#.utf8)
    try checkFiles(targetBytes: expected)
}
let inventory = try run("inventory")
precondition(inventory["defaultSource"] as? [String:String] == slot)
let slotDoc = try run("open")
let optionsDoc = try run("open", [:], ["source": options, "target": slot])
let customDoc = try run("open", [:], ["source": custom, "target": options])
let previous = try store.backup(name: "Before")
let archived = try run("open", [:], ["source": options, "snapshotId": previous.id, "target": slot])
precondition(archived["target"] is NSNull)
var localized = [SaveObject]()
for (doc, expected) in [(slotDoc,slot), (optionsDoc,options), (customDoc,custom)] {
    precondition(doc["target"] as? [String:String] == expected)
    let key = SaveKey(rootID: "local", relativePath: expected["relativePath"]!)
    let bound = try codec.selected(for: key, snapshotID: nil)
    let source = try bound.decode(store.read(key, snapshotID: nil))
    for language in ["en","zh-CN"] {
        let page = try run("query", doc, ["language": language, "limit": 200])
        for key in ["workspaceId", "baselineGeneration"] {
            precondition(page[key] as! String == doc[key] as! String)
        }
        localized.append(page)
        let rows = bound.rows(source, language: language)
        let selected = [rows.last!["id"] as! String, "unknown"]
        let staged = bound.stagedRows(source, entryIDs: selected, generation: doc["baselineGeneration"] as! String,
                                      language: language)
        precondition((staged as NSArray).isEqual([rows.last!]))
    }
    for other in [slot,options,custom] where other != expected {
        try expect("invalid_request") { try run("target", doc, ["target": other]) }
    }
}
// A one-row page that starts inside a blueprint must return both of its fields.
let page = try run("query", slotDoc, ["language": "zh-CN", "query": "fixturesword", "offset": 1, "limit": 1])
let ids = (page["rows"] as! [SaveObject]).map { $0["id"] as! String }
precondition(ids == ["progression.blueprint.0.unlocked", "progression.blueprint.0.investedCells"])
precondition(page["offset"] as! Int == 0 && page["nextOffset"] as! Int == 2 && page["total"] as! Int == 2)
// Both the translated name and its English alias should find the same checkpoint row.
for term in ["金币", "GOLD"] {
    let answer = try run("query", slotDoc, ["language": "zh-CN", "query": term, "domain": "checkpoint"])
    let hits = (answer["rows"] as! [SaveObject]).map { $0["id"] as! String }
    precondition(hits == ["checkpoint.money"])
}
let other = try run("target", customDoc, ["target": second])
precondition(other["target"] as? [String:String] == second)
_ = try stage(customDoc, "custom.startingMoney", 42)
_ = try stage(slotDoc, "checkpoint.money", 321)
_ = try stage(optionsDoc, "assist.revealMap", true)
for doc in [optionsDoc,slotDoc,customDoc] {
    let receipt = try run("apply", doc)
    precondition(receipt["applied"] as? Bool == true && receipt["verified"] as? Bool == true)
    precondition(receipt["previousSnapshotId"] is String)
}
let savedOptions = try run("query", archived)
let archivedRows = savedOptions["rows"] as! [SaveObject]
precondition(archivedRows.first { $0["id"] as? String == "assist.revealMap" }?["value"] as? Bool == false)
// Force a failed readback after install, not a refusal before writing.
// Core must restore the selected member byte-for-byte and keep its siblings.
let captured = try store.resolve().map { ($0, try $0.data()) }
let selected = captured.first { $0.0.key.identity == options }!.0
let replacement = Data(#"{"showModsUI":false}"#.utf8)
try expect("restore_failed") {
    try store.replace([selected.key: replacement], expectedPaths: [selected.key: selected.physicalPath]) {
        let installed = try selected.data()
        precondition(installed == replacement)
        throw SaveFailure.restore("fixture verification fault")
    }
}
for (file, original) in captured {
    let restored = try file.data()
    precondition(restored == original)
}
// Eight documents total across all formats. Pin the first; touch the second;
// the ninth open must evict the third, leaving the pinned draft intact.
editor.close()
var docs = [try run("open", [:], ["source": slot])]
_ = try stage(docs[0], "checkpoint.money", 111)
for key in [options,custom,slot,options,custom,options,slot] {
    docs.append(try run("open", [:], ["source": key]))
}
_ = try run("query", docs[1])
_ = try run("open", [:], ["source": custom])
try expect("invalid_request") { try run("query", docs[2]) }
_ = try run("query", docs[1])
let pinned = try run("review", docs[0])
precondition(pinned["count"] as? Int == 1)
editor.close()
try expect("invalid_request") { try run("review", docs[0]) }
for key in [slot,options,custom,slot,options,custom,options,slot] {
    let doc = try run("open", [:], ["source": key])
    if key == slot { _ = try stage(doc, "checkpoint.money", 101) }
    if key == options { _ = try stage(doc, "assist.revealMap", false) }
    if key == custom { _ = try stage(doc, "custom.startingMoney", 55) }
}
try expect("workspace_limit") { try run("open", [:], ["source": custom]) }
var defaults = [Any]()
for names in [["user_1.dat","user_2.dat","dc_options.json"], ["user_1.dat","user_2.dat"],
              ["customGameData_0.json"], ["dc_options.json","user_1.dat"]] {
    let files = names.map { SaveFile(key: SaveKey(rootID: "local", relativePath: $0), url: fixture.appendingPathComponent($0)) }
    defaults.append(codec.defaultSource(files)?.relativePath as Any? ?? NSNull())
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: [members, localized, defaults]))
'''

with tempfile.TemporaryDirectory(prefix="mgt-deadcells-member-") as temporary:
    home = Path(temporary)
    manifest = GameModuleManifest.load(ROOT / "Modules/deadcells/module.json", layout="source")
    module = manifest.source_path.parent
    fixture = prepare(home, module)
    provider = DeadCellsSaveProvider(SaveProviderContext(module))
    with patch.dict(os.environ, {"HOME": temporary}):
        expected = resolve_save_files(manifest.save_management, lambda _: provider)
    spec = SaveManagementSpec((SaveRootSpec("local", str(fixture), ("*.dat", "*.json")),), provider=None,
                              hot_backup=True, restore_policy="hotPreferred", staged_restore=True)
    service = CoreSaveService("deadcells", spec, home / "python", lambda: True)
    editor = make_settings_editor(lambda: service).handle
    oracle = []
    for name in ("user_0.dat", "dc_options.json", "customGameData_0.json"):
        opened = editor("save_editor_open", {"source": {"rootId": "local", "relativePath": name}})
        for language in ("en", "zh-CN"):
            oracle.append(editor("save_editor_query", {"workspaceId": opened["workspaceId"], "language": language, "limit": 200}))

    harness, binary = home / "main.swift", home / "provider"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Backend/State/BackendFiles.swift",
        *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
        *sorted((ROOT / "Modules/deadcells/worker/Save").glob("*.swift")),
        ROOT / "Modules/deadcells/worker/DeadCellsJSON.swift",
        ROOT / "Modules/deadcells/worker/DeadCellsSaveProvider.swift", harness,
    ])
    isolated = home / "isolated"
    for resource in ("module.json", "data/editor/labels.json", "data/editor/settings_fields.json",
                     "data/editor/binary/enum_layouts.json"):
        (isolated / resource).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(module / resource, isolated / resource)
    driver = shutil.copy2(Path(__file__).with_name("deadcells_editor_vectors.py"), isolated)
    shutil.copy2(Path(__file__).with_name("deadcells_save_vectors.py"), isolated)
    launch_fixture([sys.executable, "-I", "-S", driver, binary, isolated],
                   journey="deadcells_worker_save_provider", provisional=True, check=True)
    result = launch_fixture([binary, home, module / "data/editor"],
                            journey="deadcells_worker_save_provider",
                            provisional=True, capture_output=True, check=True)
    assert len(expected) == 15
    members, replies, defaults = json.loads(result.stdout)
    assert members == [{"rootId": f.root_id, "relativePath": f.relative_path} for f in expected]
    assert defaults == ["dc_options.json", None, "customGameData_0.json", "user_1.dat"]
    assert len(replies) == len(oracle)
    for actual, baseline in zip(replies, oracle):
        for result in (actual, baseline):
            result.pop("workspaceId")
            generation = result.pop("baselineGeneration")
            for row in result["rows"]:
                assert row.pop("baselineGeneration") == generation
        assert actual.keys() == baseline.keys(), (actual.keys(), baseline.keys())
        for key, expected_value in baseline.items():
            if key != "rows":
                assert actual[key] == expected_value, (key, actual[key], expected_value)
        assert len(actual["rows"]) == len(baseline["rows"])
        for actual_row, expected_row in zip(actual["rows"], baseline["rows"]):
            assert actual_row == expected_row, (actual_row, expected_row)
    assert SlotCodec("user_0.dat").load(fixture / "user_0.dat").entries["checkpoint.money"].value == 321
    assert json.loads((fixture / "dc_options.json").read_bytes())["savedAssistMode"]["revealMap"] is True
    assert json.loads((fixture / "customGameData_0.json").read_bytes())["startingMoney"] == 1
    assert json.loads((fixture / "customGameData_1_customPreset_3.json").read_bytes()) == {
        "startingMoney": 42, "legendary": True, "unknown": 99,
    }
    print("Dead Cells Swift Save: 15 members, 6 bilingual queries, 4 hot applies, missing account, rollback and mixed MRU")
