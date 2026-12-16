"""Python snapshots → Swift Host/worker editor → Python reopen, with a synthetic hot install fault."""

import base64
from dataclasses import replace
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend"), str(ROOT / "tests"), str(FIXTURES)]
import build_swift_worker
from build_inputs import runtime_source_files
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_service import CoreSaveService
from core.save_resolution import SaveProviderContext
from games.hades2.save_advanced import AdvancedMutationError, typed_value
from games.hades2.save_arcana import CARDS, LAYOUT
from games.hades2.save_container import _view
from games.hades2.save_document import (
    AmbiguousLuaKeyError, Hades2SaveDocument, LuaTable, _MAX_DECOMPRESSED_BYTES, _encode_luabins,
)
from games.hades2.save_investigation import NativeDialogueInvestigation
from games.hades2.save_native_ids import RESOURCE_IDS
from games.hades2.save_provider import Hades2SaveProvider
from games.hades2.save_workspace import Hades2SaveWorkspace
from hades2_save import document, table
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module

HOST = r"""
typealias Object = [String: Any]
let args = CommandLine.arguments
let root = URL(fileURLWithPath: args[2]).deletingLastPathComponent()
let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
var replies = [String: Object]()
var exited = false
try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades2",
    onMessage: { replies[$0["id"] as! String] = $0 }, onProtocolError: { fatalError($0) },
    onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
// The outer journey watchdog bounds the full batch. A reply (including
// the final restore) must not inherit time consumed by earlier requests.
@MainActor @discardableResult func request(_ id: String, _ command: String, _ doc: Object = [:],
        _ params: Object = [:], failure: Bool = false) -> Object {
    var input = params
    for key in ["workspaceId", "baselineGeneration"] { input[key] = doc[key] }
    replies[id] = nil
    process.send(["id": id, "command": command, "params": input]) { error in precondition(error == nil) }
    let deadline = ContinuousClock.now + .seconds(5)
    while replies[id] == nil && !exited && ContinuousClock.now < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    guard let answer = replies[id] else {
        fatalError("\(exited ? "Worker exited" : "Timed out") waiting for \(command) [\(id)]")
    }
    guard answer["ok"] as? Bool == !failure else { fatalError("Invalid response for \(id): \(answer)") }
    if !failure { precondition((answer["targetScope"] as? [String: String]) == ["kind": "independent"]) }
    return answer[failure ? "error" : "result"] as! Object
}
func key(_ number: Int) -> [String: String] { ["rootId": "main", "relativePath": "Profile\(number).sav"] }
func set(_ name: String, _ value: Any) -> Object {
    ["entryId": "playerStat:" + name, "operation": "set", "value": value, "language": "en"]
}
func finish() throws {
    process.stop()
    let deadline = ContinuousClock.now + .seconds(5)
    while !exited && ContinuousClock.now < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    precondition(exited, "Worker did not exit")
    try JSONSerialization.data(withJSONObject: replies).write(to: root.appendingPathComponent("answers.json"))
}
if args[3] == "--transaction" {
    let slot = root.appendingPathComponent("saves/Profile16.sav")
    let doc = request("open", "save_editor_open", [:], ["source": key(16), "target": key(16)])
    let version = #"save-container:["header","game_version"]:0"#
    let owner = #"save-container:["main"]:2"#
    let added = #"advanced:["Added"]:new"#
    let gameplay: Object = ["entryId": #"advanced:["GameState","GameplayTime"]:0"#]
    request("header", "save_editor_stage", doc, ["entryId": version, "operation": "set", "value": 18])
    request("time", "save_editor_stage", doc, set("GameplayTime", 1.25))
    request("membership", "save_editor_stage", doc, ["entryId": owner, "operation": "addMembership",
        "value": ["key": ["luaType": "string", "value": "Added"], "value": ["luaType": "nil"]]])
    let page = request("main-query", "save_editor_query", doc, ["domain": "advanced", "language": "en"])
    let row = (page["items"] as! [Object]).first { $0["id"] as? String == owner }!
    precondition((row["mutationKinds"] as! [String]).contains("set"))
    let detail = Hades2SaveAdvancedDetail(request("prefill", "save_editor_detail", doc, ["entryId": owner]))!
    precondition(detail.editable && detail.mutationKinds.contains("set"))
    func submit(_ key: String, _ text: String, failure: Bool = false) {
        let node = Hades2SaveTypedValue(text: text)!
        request(key, "save_editor_stage", doc, ["entryId": owner, "operation": "set", "value": node.object],
                failure: failure)
    }
    let first = detail.value.json.replacingOccurrences(of: "leaf-first", with: "leaf-final")
    let revised = first.replacingOccurrences(of: "other-first", with: "other-final")
        .replacingOccurrences(of: "managed", with: "edited")
    submit("main-first", first)
    submit("main-revise", revised)
    request("main-undo", "save_editor_unstage", doc, ["entryId": owner])
    request("unwound", "save_editor_detail", doc, ["entryId": owner])
    submit("main-redo", revised)
    submit("overlap", revised.replacingOccurrences(of: "1.25", with: "2.25"), failure: true)
    submit("duplicate", revised.replacingOccurrences(of: "duplicate-a", with: "invalid"), failure: true)
    submit("rekey", revised.replacingOccurrences(of: "Keep", with: "OtherKey"), failure: true)
    let leaf = #"advanced:["Batch","First"]:0"#
    let keep = #"advanced:["Batch","Keep"]:1"#
    request("collision", "save_editor_stage", doc, ["entryId": leaf, "operation": "set", "value": "overlap"], failure: true)
    request("review", "save_editor_review", doc)
    request("proposed-root", "save_editor_detail", doc, ["entryId": owner])
    request("after-stage", "save_editor_detail", doc, gameplay)
    try Data(contentsOf: slot).write(to: root.appendingPathComponent("before-apply.sav"))
    try Data().write(to: root.appendingPathComponent("interrupt-layout-18"))
    let apply: Object = ["allowRunning": true, "draftEntryIds": ["playerStat:TotalTime", owner, added, leaf, keep, "playerStat:TotalTime"]]
    request("interrupted", "save_editor_apply", doc, apply, failure: true)
    try Data(contentsOf: slot).write(to: root.appendingPathComponent("rolled-back.sav"))
    request("retained", "save_editor_review", doc)
    request("after-rollback", "save_editor_detail", doc, gameplay)
    let committed = request("retry", "save_editor_apply", doc, apply)
    request("stale", "save_editor_apply", doc, apply, failure: true)
    request("clean", "save_editor_review", committed)
    request("close", "save_editor_close", committed)
    let reopened = request("reopen", "save_editor_open", [:], ["source": key(16)])
    request("reopened", "save_editor_detail", reopened, gameplay)
    request("installed-root", "save_editor_detail", reopened, ["entryId": owner])
    request("done", "save_editor_close", reopened)
    try finish()
    return
}
let snapshot: Object = ["snapshotId": args[3]]
request("inventory", "save_editor_inventory")
request("null-source", "save_editor_open", [:], ["source": NSNull()], failure: true)
request("null-snapshot", "save_editor_open", [:], ["snapshotId": NSNull()], failure: true)
request("managed", "save_editor_inventory", [:], snapshot)
let a = request("a", "save_editor_open", [:], snapshot)
let b = request("b", "save_editor_open", [:], ["source": key(1)])
let bad = request("bad", "save_editor_open", [:], ["source": key(4)])
request("duplicates", "save_editor_query", bad, ["domain": "playerStats", "language": "en"])
request("ambiguous", "save_editor_stage", bad, set("GameplayTime", 777), failure: true)
request("sibling", "save_editor_stage", bad, set("TotalTime", 123))
request("cancel", "save_editor_cancel", bad)
request("query", "save_editor_query", a, ["domain": "playerStats", "search": "", "path": [],
    "scope": "all", "offset": 0, "limit": 50, "language": "en", "stateFilter": "all"])
request("entities", "save_editor_query", a, ["domain": "entities", "scope": "records",
    "search": "Gameplay Time", "language": "zh-CN"])
request("bad-path", "save_editor_query", a, ["domain": "entities", "path": "not-a-path"], failure: true)
request("bad-target", "save_editor_target", a, ["target": key(1), "source": key(3)], failure: true)
request("target", "save_editor_target", a, ["target": key(3)])
request("noop", "save_editor_stage", a, set("GameplayTime", 100))
request("first", "save_editor_stage", a, set("GameplayTime", 20.125))
request("second", "save_editor_stage", b, set("TotalTime", 99))
request("bad-bool", "save_editor_stage", a, set("TotalTime", false), failure: true)
request("bad-fraction", "save_editor_stage", a, set("TotalRequiredEnemyKills", 1.25), failure: true)
request("bad-int", "save_editor_stage", a, set("TotalRequiredEnemyKills", 9007199254740992), failure: true)
request("bad-negative", "save_editor_stage", a, set("TotalTime", -1), failure: true)
request("third", "save_editor_stage", a, set("TotalRequiredEnemyKills", 9007199254740991))
let overview: Object = ["domain": "overview", "language": "en"]
request("summary", "save_editor_query", a, overview)
request("peer-summary", "save_editor_query", b, overview)
request("bad-filter", "save_editor_query", a, ["domain": "discover", "stateFilter": "future"], failure: true)
request("summary-cross", "save_editor_query",
    ["workspaceId": a["workspaceId"]!, "baselineGeneration": b["baselineGeneration"]!], overview, failure: true)
request("review", "save_editor_review", a, ["language": "en"])
request("unstage", "save_editor_unstage", a, ["entryId": "playerStat:TotalRequiredEnemyKills"])
func gift(_ who: String, _ what: String, _ value: Any) -> Object {
    ["entryId": "gift:" + who + ":" + what, "operation": "set", "value": value, "language": "en"]
}
let odysseus = gift("Odysseus", "GiftPoints", 12)
let hecate = gift("Hecate", "GiftPoints", 0)
let detailDoc = request("detail-open", "save_editor_open", [:], ["source": key(14), "target": key(3)])
let files = [14, 3].map { root.appendingPathComponent("saves/Profile\($0).sav") }
let originalBytes = try files.map { try Data(contentsOf: $0) }
request("reward-physical", "save_editor_query", detailDoc,
    ["domain": "resources", "language": "en", "search": "gains"])
let quantity = #"advanced:["GameState","GiftRecord","Odysseus","GiftPoints"]:0"#
let total = #"advanced:["GameState","GiftResourceRecord","GiftPoints"]:0"#
let absent = #"advanced:["GameState","GiftResourceRecord","FutureGift"]:new"#
let giftPaths = [["GameState", "GiftRecord", "Odysseus"], ["GameState", "GiftResourceRecord"]]
for phase in ["before", "draft", "repeat", "restored"] {
    if phase == "draft" {
        request("detail-stage", "save_editor_stage", detailDoc, odysseus)
        request("detail-create", "save_editor_stage", detailDoc, gift("Hecate", "FutureGift", 5))
        request("detail-cross", "save_editor_detail",
            ["workspaceId": detailDoc["workspaceId"]!, "baselineGeneration": a["baselineGeneration"]!],
            ["entryId": quantity], failure: true)
        for (i, id) in [String(quantity.dropLast()) + "1", String(total.dropLast()) + "new",
                        #"advanced:["GameState","GiftRecord","Hecate","Broken"]:3"#, "gift:Odysseus:GiftPoints"].enumerated() {
            request("detail-invalid-\(i)", "save_editor_detail", detailDoc, ["entryId": id], failure: true)
        }
        request("detail-no-write", "save_editor_stage", detailDoc,
            ["entryId": quantity, "operation": "set", "value": 42], failure: true)
    } else if phase == "restored" {
        request("detail-undo", "save_editor_unstage", detailDoc, ["entryId": odysseus["entryId"]!])
        request("detail-remove", "save_editor_unstage", detailDoc, ["entryId": "gift:Hecate:FutureGift"])
    }
    for (i, path) in giftPaths.enumerated() {
        request("query-\(phase)-\(i)", "save_editor_query", detailDoc, ["domain": "advanced", "path": path, "language": "en"])
    }
    for (i, id) in [quantity, total, absent].enumerated() {
        request("detail-\(phase)-\(i)", "save_editor_detail", detailDoc, ["entryId": id, "language": "en"])
    }
    request("review-\(phase)", "save_editor_review", detailDoc, ["language": "en"])
    let bytes = try files.map { try Data(contentsOf: $0) }
    precondition(bytes == originalBytes)
}
request("detail-close", "save_editor_close", detailDoc)
request("detail-expired", "save_editor_detail", detailDoc, ["entryId": total], failure: true)
request("gift-increase", "save_editor_stage", a, odysseus)
request("gift-combined", "save_editor_stage", a, hecate)
request("gift-underflow", "save_editor_unstage", a, ["entryId": odysseus["entryId"]!], failure: true)
request("gift-overflow", "save_editor_stage", a, gift("Hecate", "GiftPoints", 9007199254740991), failure: true)
request("gift-fraction", "save_editor_stage", a, gift("Hecate", "GiftPoints", 2.25), failure: true)
request("gift-boolean", "save_editor_stage", a, gift("Hecate", "GiftPoints", true), failure: true)
request("gift-duplicate", "save_editor_stage", a, gift("Hecate", "Broken", 1), failure: true)
request("gift-missing", "save_editor_stage", a, gift("Hecate", "Unknown", 1), failure: true)
request("gift-kept", "save_editor_review", a, ["language": "en"])
request("gift-undo", "save_editor_unstage", a, ["entryId": hecate["entryId"]!, "language": "en"])
request("gift-again", "save_editor_stage", a, hecate)
request("gift-rebuild", "save_editor_stage", a, gift("Hecate", "FutureGift", 5))
request("restage", "save_editor_stage", a, set("TotalRequiredEnemyKills", 12))
request("gift-zh", "save_editor_review", a, ["language": "zh-CN"])
let stampID = #"save-container:["header","timestamp"]:2"#
func stamp(_ value: Any) -> Object {
    ["entryId": stampID, "operation": "set", "value": value, "language": "en"]
}
request("stamp-noop", "save_editor_stage", a, stamp("000100"))
request("stamp-base64", "save_editor_stage", a,
    stamp(["luaType": "string", "encoding": "base64", "value": "MDAxMjM="]))
request("stamp-pad-bits", "save_editor_stage", a,
    stamp(["luaType": "string", "encoding": "base64", "value": "MR=="]))
request("stamp-undo", "save_editor_unstage", a, ["entryId": stampID, "language": "en"])
request("stamp-stage", "save_editor_stage", a,
    stamp(["luaType": "string", "value": "00018446744073709551614"]))
for (i, value) in (["", " 9", "+1", "1.0", "18446744073709551616", "１２", true, 9, String(repeating: "0", count: 4_301),
                    ["luaType": "number", "value": "7"]] as [Any]).enumerated() {
    request("stamp-invalid-\(i)", "save_editor_stage", a, stamp(value), failure: true)
}
for (i, malformed) in ["MTIz=", "MTIz====", "MTI==", "M=Iz"].enumerated() {
    request("stamp-padding-\(i)", "save_editor_stage", a,
        stamp(["luaType": "string", "encoding": "base64", "value": malformed]), failure: true)
}
request("stamp-stale", "save_editor_stage", a,
    ["entryId": String(stampID.dropLast()) + "3", "operation": "set", "value": "8"], failure: true)
request("stamp-query", "save_editor_query", a, ["domain": "advanced", "language": "en",
    "path": [["saveContainer": "header"]], "search": "timestamp"])
request("stamp-detail", "save_editor_detail", a, ["entryId": stampID, "language": "en"])
request("stamp-review", "save_editor_review", a, ["language": "zh-CN"])
let headerBatch = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("header.json"))) as! [Object]
for (index, edit) in headerBatch.enumerated() {
    request("header-\(index)", "save_editor_stage", a, edit)
}
let locationID = #"save-container:["header","location"]:3"#
request("header-undo", "save_editor_unstage", a, ["entryId": locationID, "language": "en"])
request("header-redo", "save_editor_stage", a, headerBatch.last!)
let invalidHeaders = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("invalid-headers.json"))) as! [Object]
for (index, edit) in invalidHeaders.enumerated() {
    request("header-bad-\(index)", "save_editor_stage", a, edit, failure: true)
}
for (index, id) in [#"save-container:["header","game_version"]:1"#,
                    #"save-container:["header","notable_lua_data"]:11"#].enumerated() {
    request("header-structural-\(index)", "save_editor_stage", a,
            ["entryId": id, "operation": "set", "value": 17], failure: true)
}
request("header-view", "save_editor_query", a, ["domain": "advanced", "language": "en",
    "path": [["saveContainer": "header"]], "search": "location"])
request("header-detail", "save_editor_detail", a, ["entryId": locationID, "language": "en"])
request("header-review", "save_editor_review", a, ["language": "zh-CN"])
let target = root.appendingPathComponent("saves/Profile3.sav")
let newer = try Data(contentsOf: root.appendingPathComponent("newer.sav"))
try newer.write(to: target, options: .atomic)
func extra(_ key: Int) -> String { #"save-container:["payload",\#(key)]:\#(key - 1)"# }
request("extra-hot", "save_editor_stage", a, field(extra(1), ["luaType": "boolean", "value": false] as Object))
request("child-hot", "save_editor_stage", a, field(#"save-container:["payload",3,"Child"]:0"#, "after"))
request("main-hot", "save_editor_stage", a, field(#"advanced:["GameState","AdvancedFixture","Text"]:2"#, "main"))
request("table-hot", "save_editor_stage", a, field(#"advanced:["GameState","AdvancedFixture","Empty"]:3"#,
    ["luaType": "table", "entries": [Object]()] as Object))
request("interrupted", "save_editor_apply", a, ["allowRunning": true], failure: true)
let afterRollback = try Data(contentsOf: target)
precondition(afterRollback == newer)
request("preserved", "save_editor_review", a, ["language": "en"])
let result = request("apply", "save_editor_apply", a, ["allowRunning": true,
    "draftEntryIds": ["playerStat:TotalTime", "playerStat:TotalTime", "unknown", "gift:Hecate:GiftPoints", stampID, locationID]])
// Keep this specific pre-edit image for the Python verification after
// the later synthetic installs cross the default retention count.
request("protect-first", "core.save.protect", [:], ["snapshotId": result["previousSnapshotId"]!, "protected": true])
try Data(contentsOf: target).write(to: root.appendingPathComponent("installed.sav"))
request("stale", "save_editor_query", a, ["domain": "playerStats"], failure: true)
request("stale-apply", "save_editor_apply", a, [:], failure: true)
request("clean", "save_editor_review", result, ["language": "en"])
request("summary-clean", "save_editor_query", result, overview)
let reopened = request("gift-open", "save_editor_open", [:], ["source": key(3)])
request("stamp-reopen", "save_editor_detail", reopened, ["entryId": stampID, "language": "en"])
request("location-reopen", "save_editor_detail", reopened, ["entryId": locationID, "language": "en"])
request("gift-reopen", "save_editor_stage", reopened, gift("Hecate", "GiftPoints", 1))
request("gift-cancel", "save_editor_cancel", reopened)
request("gift-close", "save_editor_close", reopened)
request("peer", "save_editor_review", b, ["language": "en"])
request("peer-untargeted", "save_editor_apply", b, [:], failure: true)
request("close", "save_editor_close", b)
request("expired", "save_editor_review", b, [:], failure: true)
// Format 0x11 omits cosmetics; the following physical suffixes move left.
let old = request("legacy-open", "save_editor_open", [:], ["source": key(15), "target": key(15)])
for (i, id) in [#"save-container:["header","cosmetics_points"]:8"#,
                #"save-container:["header","easy_mode"]:9"#].enumerated() {
    request("legacy-stale-\(i)", "save_editor_stage", old,
            ["entryId": id, "operation": "set", "value": 1], failure: true)
}
request("legacy-mode", "save_editor_stage", old,
        ["entryId": #"save-container:["header","easy_mode"]:8"#, "operation": "set", "value": 255])
request("legacy-map", "save_editor_stage", old,
        ["entryId": #"save-container:["header","map_name"]:11"#, "operation": "set", "value": "Cafe\u{301}"])
request("legacy-apply", "save_editor_apply", old, ["allowRunning": true])
try Data(contentsOf: root.appendingPathComponent("saves/Profile15.sav")).write(to: root.appendingPathComponent("legacy.sav"))
let formatID = #"save-container:["header","game_version"]:0"#
let cosmeticsID = #"save-container:["header","cosmetics_points"]:8"#
let flagsID = #"save-container:["header","save_flags"]:1"#
func field(_ id: String, _ value: Any) -> Object {
    ["entryId": id, "operation": "set", "value": value, "language": "en"]
}
func saveTree() throws -> [String: Data] {
    let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("saves"),
                                                           includingPropertiesForKeys: nil)
    return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
}
let slot = root.appendingPathComponent("saves/Profile16.sav")
var layout = request("layout-open", "save_editor_open", [:], ["source": key(16)])
for version in [16, 19] {
    request("format-bad-\(version)", "save_editor_stage", layout, field(formatID, version), failure: true)
}
request("format-cosmetics", "save_editor_stage", layout, field(cosmeticsID, 42))
request("format-conflict", "save_editor_stage", layout, field(formatID, 17), failure: true)
request("format-kept", "save_editor_review", layout, ["language": "en"])
request("format-clear", "save_editor_unstage", layout, ["entryId": cosmeticsID])
for version in [17, 18] {
    let prefix = "layout-\(version)"
    let mode = #"save-container:["header","easy_mode"]:\#(version == 17 ? 9 : 8)"#
    let map = #"save-container:["header","map_name"]:\#(version == 17 ? 12 : 11)"#
    if version == 18 {
        let conflicts = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("upgrade.json"))) as! [Object]
        for (i, other) in conflicts.enumerated() {
            let change = field(formatID, version)
            for (j, pair) in [[change, other], [other, change]].enumerated() {
                let key = "upgrade-\(i)-\(j)"
                let before = request(key + "-first", "save_editor_stage", layout, pair[0])
                request(key + "-invalid", "save_editor_stage", layout, pair[1], failure: true)
                let after = request(key + "-kept", "save_editor_review", layout, ["language": "en"])
                precondition((before as NSDictionary).isEqual(to: after))
                request(key + "-cancel", "save_editor_cancel", layout)
            }
        }
    }
    request(prefix + "-mode", "save_editor_stage", layout, field(mode, version))
    request(prefix + "-version", "save_editor_stage", layout, field(formatID, version))
    if version == 17 {
        request("format-reverse-conflict", "save_editor_stage", layout, field(cosmeticsID, 42), failure: true)
        request("format-missing", "save_editor_detail", layout, ["entryId": cosmeticsID, "language": "en"])
    }
    if version == 17 { request(prefix + "-map", "save_editor_stage", layout, field(map, prefix)) }
    request(prefix + "-target", "save_editor_target", layout, ["target": key(16)])
    request(prefix + "-review", "save_editor_review", layout, ["language": "zh-CN"])
    request(prefix + "-detail", "save_editor_detail", layout, ["entryId": mode, "language": "en"])
    request(prefix + "-query", "save_editor_query", layout,
            ["domain": "advanced", "language": "en", "path": [["saveContainer": "header"]], "search": "cosmetics"])
    request(prefix + "-undo", "save_editor_unstage", layout, ["entryId": formatID, "language": "en"])
    request(prefix + "-redo", "save_editor_stage", layout, field(formatID, version))
    let apply: Object = ["allowRunning": true, "draftEntryIds": [formatID, mode, map, flagsID, cosmeticsID]]
    var before = try saveTree()
    try Data().write(to: root.appendingPathComponent("interrupt-" + prefix))
    request(prefix + "-interrupted", "save_editor_apply", layout, apply, failure: true)
    let rolledBack = try saveTree()
    precondition(rolledBack == before)
    request(prefix + "-retained", "save_editor_review", layout, ["language": "en"])
    request(prefix + "-retained-detail", "save_editor_detail", layout, ["entryId": mode, "language": "en"])
    layout = request(prefix + "-apply", "save_editor_apply", layout, apply)
    let installed = try saveTree()
    before[slot.lastPathComponent] = try Data(contentsOf: root.appendingPathComponent("interrupted-" + prefix + ".sav"))
    precondition(installed == before)
    try Data(contentsOf: slot).write(to: root.appendingPathComponent(prefix + ".sav"))
    request(prefix + "-stale", "save_editor_stage", layout, field(mode, 2), failure: true)
}
request("layout-close", "save_editor_close", layout)
let names = request("names-open", "save_editor_open", [:], ["source": key(17), "target": key(17)])
func notable(_ key: Int) -> String { #"save-container:["header","notable_lua_data",\#(key)]:\#(key - 1)"# }
let namePath = root.appendingPathComponent("saves/Profile17.sav")
let namesID = #"save-container:["header","notable_lua_data"]:11"#
let payloadID = #"save-container:["payload"]:1"#
func removeMember(_ id: String, _ key: Any) -> Object {
    ["entryId": id, "operation": "removeMembership", "language": "en", "value": ["key": key]]
}
let deletion: Object = ["entryId": notable(3), "operation": "unset", "language": "en"]
request("names-third", "save_editor_stage", names, field(notable(3), "Cafe\u{301}"))
request("names-empty", "save_editor_stage", names, field(notable(2), ""))
request("names-overlap", "save_editor_stage", names, deletion, failure: true)
request("names-stale", "save_editor_stage", names,
        field(#"save-container:["header","notable_lua_data",2]:2"#, "bad"), failure: true)
request("names-invalid", "save_editor_stage", names, field(notable(2), ["luaType": "nil"]), failure: true)
request("names-query", "save_editor_query", names, ["domain": "advanced", "language": "en",
    "path": [["saveContainer": "header"], "notable_lua_data"] as [Any]])
request("names-detail", "save_editor_detail", names, ["entryId": notable(3), "language": "en"])
request("names-kept", "save_editor_review", names, ["language": "zh-CN"])
let renamed = request("names-apply", "save_editor_apply", names, ["allowRunning": true])
try Data(contentsOf: namePath).write(to: root.appendingPathComponent("renamed.sav"))
request("names-remove", "save_editor_stage", renamed, deletion)
request("names-reverse", "save_editor_stage", renamed, field(notable(2), "bad"), failure: true)
request("names-undo", "save_editor_unstage", renamed, ["entryId": notable(3), "language": "en"])
request("names-again", "save_editor_stage", renamed, removeMember(namesID, ["luaType": "number", "value": 3] as Object))
for (i, bad) in ([["luaType": "number", "value": 0], ["luaType": "number", "value": 6],
                  ["luaType": "number", "value": 1.5], ["luaType": "boolean", "value": true],
                  ["luaType": "number", "value": true], ["luaType": "string", "value": "3"], 3] as [Any]).enumerated() {
    request("names-member-bad-\(i)", "save_editor_stage", renamed, removeMember(namesID, bad), failure: true)
}
request("names-member-kept", "save_editor_review", renamed, ["language": "en"])
request("names-stat", "save_editor_stage", renamed, set("GameplayTime", 17))
request("names-format", "save_editor_stage", renamed, field(formatID, 17))
for key in [3, 5] {
    request("names-shifted-\(key)", "save_editor_detail", renamed, ["entryId": notable(key), "language": "en"])
}
request("names-compact", "save_editor_apply", renamed, ["allowRunning": true,
    "draftEntryIds": [notable(2), notable(3), notable(4), notable(5), flagsID, namesID,
                      #"save-container:["header","notable_lua_data",6]:new"#]])
try Data(contentsOf: namePath).write(to: root.appendingPathComponent("compact.sav"))
request("names-close", "save_editor_close", renamed)
do {
    let appending = request("append-open", "save_editor_open", [:], ["source": key(21), "target": key(21)])
    let edits = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("append.json"))) as! [Object]
    for (i, var edit) in edits.enumerated() {
        let verb = edit.removeValue(forKey: "verb") as! String
        let rejected = edit.removeValue(forKey: "rejected") != nil
        request("append-\(i)", "save_editor_" + verb, appending, edit, failure: rejected)
    }
    // Neither the parent command nor a guessed :new ID can grant a
    // write under a namespace root or stale physical slot.
    for (i, id) in [#"save-container:["main"]:1"#, #"advanced:["GameState"]:0"#,
                    #"save-container:["payload",8]:6"#].enumerated() {
        let member: Object = ["key": ["luaType": "string", "value": "Future"], "value": ["luaType": "nil"]]
        request("append-owner-\(i)", "save_editor_stage", appending,
                ["entryId": id, "operation": "addMembership", "value": member], failure: true)
    }
    for (i, id) in [#"advanced:["Future"]:new"#, #"advanced:["GameState","Future"]:new"#,
                    #"save-container:["header","Future"]:new"#,
                    #"save-container:["payload",8,"1"]:new"#, #"save-container:["payload",8,"\udc7f"]:new"#,
                    #"save-container:["payload",8,"\udcFE"]:new"#, #"save-container:["payload",8,"\ud800"]:new"#,
                    #"save-container:["payload",8,"\udcc3\udca9"]:new"#].enumerated() {
        request("append-direct-\(i)", "save_editor_stage", appending,
                field(id, ["luaType": "nil"] as Object), failure: true)
    }
    request("append-kept", "save_editor_review", appending, ["language": "zh-CN"])
    let aliases = ["8,2.0", "8.0,2", "8.0,2.0", "8,-0.0", "8,0.0", "8,3", "8,false"].map {
        #"save-container:["payload",\#($0)]:new"#
    }
    let published = request("append-apply", "save_editor_apply", appending,
            ["draftEntryIds": [namesID, payloadID, notable(1), extra(1),
                               #"save-container:["header","notable_lua_data",9]:new"#, #"save-container:["payload",10]:new"#] + aliases])
    for (i, path) in [["GameState", "AdvancedFixture", "Members"] as [Any], [["saveContainer": "payload"], 8]].enumerated() {
        request("append-reopen-\(i)", "save_editor_query", published, ["domain": "advanced", "language": "en", "path": path])
    }
    try Data(contentsOf: root.appendingPathComponent("saves/Profile21.sav")).write(to: root.appendingPathComponent("append.sav"))
    request("append-close", "save_editor_close", appending)
}
do {
    let whole = #"save-container:["header"]:0"#
    var header = request("whole-open", "save_editor_open", [:], ["source": key(22), "target": key(22)])
    let path = root.appendingPathComponent("saves/Profile22.sav")
    for version in [17, 18] {
        let prefix = "whole-\(version)"
        let edits = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(prefix + ".json"))) as! [Object]
        for (i, var edit) in edits.enumerated() {
            let verb = edit.removeValue(forKey: "verb") as! String
            let rejected = edit.removeValue(forKey: "rejected") != nil
            request("\(prefix)-\(i)", "save_editor_" + verb, header, edit, failure: rejected)
        }
        request(prefix + "-review", "save_editor_review", header, ["language": "zh-CN"])
        let drafts = [whole, flagsID, notable(1), payloadID, extra(1), "playerStat:TotalTime"]
        var before = try saveTree()
        header = request(prefix + "-apply", "save_editor_apply", header, ["allowRunning": true, "draftEntryIds": drafts])
        let installed = try saveTree()
        before[path.lastPathComponent] = installed[path.lastPathComponent]
        precondition(installed == before)
        try Data(contentsOf: path).write(to: root.appendingPathComponent(prefix + ".sav"))
        request(prefix + "-reopened", "save_editor_detail", header, ["entryId": whole, "language": "en"])
    }
    request("whole-close", "save_editor_close", header)
}
do {
    let session = request("root-open", "save_editor_open", [:], ["source": key(23), "target": key(23)])
    let rootID = #"save-container:["main"]:2"#
    for (i, key) in ["GameState", "CurrentRun", "Missing"].enumerated() {
        request("root-forbidden-\(i)", "save_editor_stage", session,
                removeMember(rootID, ["luaType": "string", "value": key]), failure: true)
    }
    request("root-set", "save_editor_stage", session,
            field(rootID, ["luaType": "table", "entries": [Object]()] as Object), failure: true)
    // A root value, a semantic action and an extra payload have separate ownership.
    let prefill = Hades2SaveAdvancedDetail(request("root-original", "save_editor_detail", session, ["entryId": rootID]))!
    let updatedText = prefill.value.json.replacingOccurrences(of: "\"old\"", with: "\"modified\"")
    request("root-batch", "save_editor_stage", session, field(rootID, Hades2SaveTypedValue(text: updatedText)!.object))
    request("root-extra", "save_editor_stage", session, field(extra(1), "new payload"))
    let mixed = request("root-semantic", "save_editor_stage", session, set("GameplayTime", 23))
    precondition(mixed["actionCount"] as? Int == 3)
    request("root-reset", "save_editor_cancel", session)
    let edits = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("root.json"))) as! [Object]
    for (i, var edit) in edits.enumerated() {
        let verb = edit.removeValue(forKey: "verb") as! String
        request("root-\(i)", "save_editor_" + verb, session, edit)
    }
    request("root-kept", "save_editor_review", session, ["language": "zh-CN"])
    var before = try saveTree()
    let drafts = [rootID, flagsID, extra(1), "playerStat:TotalTime", #"advanced:["Add"]:new"#,
                  #"advanced:["Keep"]:3"#, #"advanced:["Keep","fixed"]:0"#]
    let updated = request("root-apply", "save_editor_apply", session, ["allowRunning": true, "draftEntryIds": drafts])
    let installed = try saveTree()
    before["Profile23.sav"] = installed["Profile23.sav"]
    precondition(before == installed)
    try installed["Profile23.sav"]!.write(to: root.appendingPathComponent("root.sav"))
    request("root-read", "save_editor_detail", updated, ["entryId": rootID, "language": "en"])
    request("root-close", "save_editor_close", updated)

    // Missing reserved owners are not a repair invitation. Neither the
    // member command nor a direct absent-key ID may recreate them.
    let damaged = request("missing-open", "save_editor_open", [:], ["source": key(24)])
    let blank: Object = ["luaType": "table", "entries": [Object]()]
    for (i, key) in ["GameState", "CurrentRun"].enumerated() {
        let member: Object = ["key": ["luaType": "string", "value": key], "value": blank]
        request("missing-member-\(i)", "save_editor_stage", damaged,
                ["entryId": rootID, "operation": "addMembership", "value": member], failure: true)
        request("missing-direct-\(i)", "save_editor_stage", damaged, field(#"advanced:["\#(key)"]:new"#, blank), failure: true)
    }
    request("root-duplicate", "save_editor_stage", damaged,
            removeMember(rootID, ["luaType": "string", "value": "Duplicate"]), failure: true)
    let kept = request("missing-kept", "save_editor_review", damaged)
    precondition(kept["count"] as? Int == 0)
    request("missing-close", "save_editor_close", damaged)

    // A scalar in place of a namespace is not a descendant field.
    let malformed = request("namespace-open", "save_editor_open", [:], ["source": key(26)])
    let prior = request("namespace-prior", "save_editor_stage", malformed, set("GameplayTime", 12))
    let raw = request("namespace-root", "save_editor_detail", malformed, ["entryId": rootID])
    let changed = Hades2SaveAdvancedDetail(raw)!.value.json.replacingOccurrences(of: "reserved-run", with: "other")
    request("namespace-forbidden", "save_editor_stage", malformed,
            field(rootID, Hades2SaveTypedValue(text: changed)!.object), failure: true)
    let retained = request("namespace-kept", "save_editor_review", malformed, ["language": "en"])
    precondition((prior as NSDictionary).isEqual(to: retained))
    request("namespace-close", "save_editor_close", malformed)
}
let extras = request("extra-open", "save_editor_open", [:], ["source": key(18)])
// NSDecimalNumber sends a bare integer beyond UInt64 without rounding it in the Host.
let wide = NSDecimalNumber(string: "18446744073709551616")
let lossy = NSDecimalNumber(string: "18446744073709551617")
func nestedExtra(_ key: NSNumber, _ value: NSNumber) -> Object {
    let pair: Object = ["key": ["luaType": "number", "value": key] as Object,
                        "value": ["luaType": "number", "value": value] as Object]
    let outer: Object = ["key": ["luaType": "string", "value": "nested"],
                         "value": ["luaType": "table", "entries": [pair]] as Object]
    return field(extra(2), ["luaType": "table", "entries": [outer]] as Object)
}
for position in ["key", "value"] {
    let prefix = "extra-wide-" + position
    let valid = nestedExtra(wide, wide)
    let invalid = position == "key" ? nestedExtra(lossy, wide) : nestedExtra(wide, lossy)
    let receipt = request(prefix, "save_editor_stage", extras, valid)
    let conflict = request(prefix, "save_editor_stage", extras, invalid, failure: true)
    precondition(conflict["code"] as? String == "duplicate_conflict")
    let bad = request(prefix + "-bad", "save_editor_stage", extras, invalid, failure: true)
    let replay = request(prefix + "-bad", "save_editor_stage", extras, invalid, failure: true)
    precondition((bad as NSDictionary).isEqual(to: replay))
    let kept = request(prefix + "-kept", "save_editor_review", extras, ["language": "en"])
    precondition((receipt as NSDictionary).isEqual(to: kept))
}
let floating = NSNumber(value: Double(0x1p64))
request("extra-wide-mixed", "save_editor_stage", extras, nestedExtra(wide, floating))
let swapped = request("extra-wide-mixed", "save_editor_stage", extras, nestedExtra(floating, wide), failure: true)
precondition(swapped["code"] as? String == "duplicate_conflict")
request("extra-wide-clear", "save_editor_cancel", extras)
let extraPath = root.appendingPathComponent("saves/Profile18.sav")
let values = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("extras.json"))) as! [Object]
for (i, var edit) in values.enumerated() {
    let rejected = edit.removeValue(forKey: "rejected") != nil
    request("extra-edit-\(i)", "save_editor_stage", extras, edit, failure: rejected)
}
let removeExtra: Object = ["entryId": extra(4), "operation": "unset", "language": "en"]
request("extra-conflict", "save_editor_stage", extras, removeExtra, failure: true)
request("extra-query", "save_editor_query", extras, ["domain": "advanced", "language": "en",
    "path": [["saveContainer": "payload"]]])
request("extra-detail", "save_editor_detail", extras, ["entryId": extra(4), "language": "en"])
request("extra-target", "save_editor_target", extras, ["target": key(18)])
request("extra-review", "save_editor_review", extras, ["language": "zh-CN"])
// A valid sibling preserves run 1. A scalar in any RunHistory
// slot disables that semantic owner, not run 1's physical key.
let sibling = #"advanced:["GameState","RunHistory",8.0]:1"#
let draftKeys = (1...7).map(extra) + [#"save-container:["payload"]:1"#, notable(2), "history:run:1:GameplayTime",
    #"advanced:["GameState","RunHistory",1,"GameplayTime"]:0"#, "playerStat:TotalTime",
    #"save-container:["payload",8]:new"#]
request("sibling-table", "save_editor_stage", extras, field(sibling, ["luaType": "table", "entries": [Object]()] as Object))
let edited = request("extra-apply", "save_editor_apply", extras, ["allowRunning": true, "draftEntryIds": draftKeys])
try Data(contentsOf: extraPath).write(to: root.appendingPathComponent("extras.sav"))
request("extra-last", "save_editor_stage", edited, ["entryId": extra(7), "operation": "unset", "language": "en"])
request("extra-last-detail", "save_editor_detail", edited, ["entryId": extra(7), "language": "en"])
request("extra-cancel", "save_editor_cancel", edited)
request("extra-delete", "save_editor_stage", edited, removeExtra)
request("extra-reverse", "save_editor_stage", edited, field(extra(3), "bad"), failure: true)
request("extra-undo", "save_editor_unstage", edited, ["entryId": extra(4), "language": "en"])
request("extra-redo", "save_editor_stage", edited, removeMember(payloadID, ["luaType": "number", "value": 4] as Object))
for i in [4, 7] {
    request("extra-shift-\(i)", "save_editor_detail", edited, ["entryId": extra(i), "language": "en"])
}
request("extra-name", "save_editor_stage", edited, field(notable(2), "Second"))
request("sibling-leaf", "save_editor_stage", edited, field(sibling, ["luaType": "string", "value": "leaf"]))
request("extra-compact", "save_editor_apply", edited, ["allowRunning": true, "draftEntryIds": draftKeys])
try Data(contentsOf: extraPath).write(to: root.appendingPathComponent("extras-compact.sav"))
request("extra-close", "save_editor_close", edited)
let full = request("extra-limit-open", "save_editor_open", [:], ["source": key(19)])
request("extra-limit-exact", "save_editor_stage", full, field(extra(1), "B"))
request("extra-limit-over", "save_editor_stage", full, field(extra(1), "BC"), failure: true)
request("extra-limit-kept", "save_editor_review", full, ["language": "en"])
request("extra-limit-close", "save_editor_close", full)
do {
    let nested = request("child-open", "save_editor_open", [:], ["source": key(20)])
    func childPage(_ slot: Int, _ number: Any) -> Object {
        ["domain": "advanced", "language": "en", "path": [["saveContainer": "payload"], slot, number] as [Any]]
    }
    // Keep the signs even when the Host would serialize integral doubles as JSON integers.
    let positive = ["luaType": "number", "encoding": "ieee754", "value": "0000000000000000"]
    let negative = ["luaType": "number", "encoding": "ieee754", "value": "0000000000000080"]
    let keys: [(Int, Any, Any)] = [(2, UInt64(1) << 63, ["luaType": "number", "encoding": "ieee754", "value": "000000000000e043"]), (2, positive, negative),
                                   (3, negative, positive), (2, wide, floating)]
    for (i, tuple) in keys.enumerated() {
        let prefix = "child-key-\(i)"
        let (slot, number, alias) = tuple
        let page = request(prefix, "save_editor_query", nested, childPage(slot, number))
        let id = (page["items"] as! [Object])[0]["id"] as! String
        let stage = request(prefix + "-set", "save_editor_stage", nested, field(id, 99))
        request(prefix + "-detail", "save_editor_detail", nested, ["entryId": id, "language": "en"])
        if i == 3 {
            let reused = request(prefix, "save_editor_query", nested, childPage(slot, lossy), failure: true)
            precondition(reused["code"] as? String == "duplicate_conflict")
            request(prefix, "save_editor_query", nested, childPage(slot, number))
            request("child-lossy", "save_editor_query", nested, childPage(slot, lossy), failure: true)
            let tagged: Object = ["luaType": "number", "value": lossy]
            request("child-lossy-tag", "save_editor_query", nested, childPage(slot, tagged), failure: true)
        } else {
            let other = request(prefix + "-alias", "save_editor_query", nested, childPage(slot, alias))
            let alternate = (other["items"] as! [Object])[0]["id"] as! String
            precondition(id != alternate)
            let overlap = request(prefix + "-conflict", "save_editor_stage", nested, field(alternate, 100), failure: true)
            precondition(overlap["presentation"] as? String == "hades2.saveEditor.error.typedLuaConflict")
        }
        let review = request(prefix + "-review", "save_editor_review", nested, ["language": "en"])
        precondition((stage as NSDictionary).isEqual(to: review))
        request(prefix + "-clear", "save_editor_cancel", nested)
    }
    let zeros = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("zeros.json"))) as! [[Object]]
    for (i, pair) in zeros.enumerated() {
        for (j, var edit) in pair.enumerated() {
            let rejected = edit.removeValue(forKey: "rejected") != nil
            request("zero-\(i)-\(j)", "save_editor_stage", nested, edit, failure: rejected)
        }
        request("zero-\(i)-clear", "save_editor_cancel", nested)
    }
    let stat = #"advanced:["GameState","GameplayTime"]:1"#
    for rawFirst in [false, true] {
        let pair = [field(stat, 77), set("GameplayTime", 22)]
        let prefix = "main-owner-\(rawFirst)"
        request(prefix, "save_editor_stage", nested, pair[rawFirst ? 0 : 1])
        request(prefix + "-failed", "save_editor_stage", nested, pair[rawFirst ? 1 : 0], failure: true)
        request(prefix + "-kept", "save_editor_review", nested, ["language": "en"])
        request(prefix + "-cancel", "save_editor_cancel", nested)
    }
    // Selecting the semantic baseline after a raw type change withdraws
    // only the semantic intent. It must not read through the raw candidate.
    let rawType = field(stat, ["luaType": "string", "value": "raw"] as Object)
    request("main-type", "save_editor_stage", nested, rawType)
    request("main-noop", "save_editor_stage", nested, set("GameplayTime", 100))
    request("main-type-clear", "save_editor_cancel", nested)
    let mainEdits = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("main-edits.json"))) as! [Object]
    for (i, edit) in mainEdits.enumerated() {
        request("main-\(i)", "save_editor_stage", nested, edit)
        request("main-detail-\(i)", "save_editor_detail", nested, ["entryId": edit["entryId"]!, "language": "en"])
    }
    let first = mainEdits[0]["entryId"] as! String
    request("main-undo", "save_editor_unstage", nested, ["entryId": first, "language": "en"])
    request("main-redo", "save_editor_stage", nested, mainEdits[0])
    request("main-table-invalid", "save_editor_stage", nested,
            field(first, ["luaType": "table", "arraySize": 1, "entries": [Object]()] as Object), failure: true)
    request("main-stale", "save_editor_stage", nested, field(String(first.dropLast()) + "1", "x"), failure: true)
    request("main-pinned", "save_editor_query", nested,
            ["domain": "advanced", "path": ["GameState", "AdvancedFixture", "Members"], "language": "en"])
    @MainActor func replay(_ file: String, _ prefix: String) throws -> [Object] {
        let data = try Data(contentsOf: root.appendingPathComponent(file))
        let edits = try JSONSerialization.jsonObject(with: data) as! [Object]
        for (i, var edit) in edits.enumerated() {
            let rejected = edit.removeValue(forKey: "rejected") != nil
            let verb = edit.removeValue(forKey: "verb") as! String
            request("\(prefix)-\(i)", "save_editor_" + verb, nested, edit, failure: rejected)
        }
        return edits
    }
    let children = try replay("children.json", "child")
    request("child-query", "save_editor_query", nested,
            ["domain": "advanced", "language": "en", "path": [["saveContainer": "payload"], 1] as [Any]])
    request("child-target", "save_editor_target", nested, ["target": key(20)])
    request("child-review", "save_editor_review", nested, ["language": "zh-CN"])
    for i in [0, 1, 2, 3] {
        request("child-detail-\(i)", "save_editor_detail", nested, ["entryId": children[i]["entryId"]!, "language": "en"])
    }
    let replacements = try replay("tables.json", "replace")
    let table = replacements[0]["entryId"] as! String
    let member = replacements[1]["entryId"] as! String
    let counter = replacements[2]["entryId"] as! String
    for (i, id) in [table, member].enumerated() {
        request("replace-detail-\(i)", "save_editor_detail", nested, ["entryId": id, "language": "en"])
    }
    request("replace-pinned", "save_editor_query", nested,
            ["domain": "advanced", "language": "en", "path": ["GameState", "RunHistory"]])
    let drafts = children.prefix(5).map { $0["entryId"] as! String } + mainEdits.map { $0["entryId"] as! String }
        + ["playerStat:TotalTime", "playerStat:GameplayTime", table, member, counter,
           #"save-container:["payload",1,"\udcff","Future"]:new"#]
    let published = request("child-apply", "save_editor_apply", nested, ["allowRunning": true, "draftEntryIds": drafts])
    try Data(contentsOf: root.appendingPathComponent("saves/Profile20.sav")).write(to: root.appendingPathComponent("child.sav"))
    request("replace-reopen", "save_editor_detail", published, ["entryId": table, "language": "en"])
    request("replace-duplicate", "save_editor_stage", published,
            field(#"advanced:["GameState","RunHistory",1,"dup"]:5"#, "bad"), failure: true)
    request("child-stale", "save_editor_stage", published, field(drafts[2], 99), failure: true)
    request("child-close", "save_editor_close", published)
}
func resource(_ name: String, _ value: Any) -> Object {
    ["entryId": "resource:" + name, "operation": "set", "value": value, "language": "en"]
}
let empty = request("empty", "save_editor_open", [:], ["source": key(7), "target": key(7)])
let emptyPath = root.appendingPathComponent("saves/Profile7.sav")
let initial = try Data(contentsOf: emptyPath)
request("missing-balance", "save_editor_query", empty, ["domain": "discover", "search": "灰烬",
    "stateFilter": "absent", "language": "en"])
request("balances", "save_editor_query", empty, ["domain": "resources", "limit": 200, "language": "en"])
request("localized", "save_editor_query", empty, ["domain": "entities", "scope": "resources",
    "language": "en", "search": "灰烬"])
request("create", "save_editor_stage", empty, resource("MetaCurrency", 0))
request("undo", "save_editor_unstage", empty, ["entryId": "resource:MetaCurrency"])
let unchanged = try Data(contentsOf: emptyPath)
precondition(unchanged == initial)
request("recreate", "save_editor_stage", empty, resource("MetaCurrency", 0))
request("late", "save_editor_stage", empty, resource("WeaponPointsRare", 7))
request("run-only", "save_editor_stage", empty, resource("Money", 11), failure: true)
request("boolean", "save_editor_stage", empty, resource("GiftPoints", true), failure: true)
request("fraction", "save_editor_stage", empty, resource("GiftPoints", 0.5), failure: true)
request("overflow", "save_editor_stage", empty, resource("GiftPoints", 9007199254740992), failure: true)
let published = request("publish", "save_editor_apply", empty, ["draftEntryIds": ["resource:GiftPoints"]])
request("repeat", "save_editor_stage", published, resource("MetaCurrency", 0))
request("change", "save_editor_stage", published, resource("WeaponPointsRare", 11))
request("publish-again", "save_editor_apply", published)
try Data(contentsOf: emptyPath).write(to: root.appendingPathComponent("empty-edited.sav"))
let mixed = request("mixed", "save_editor_open", [:], ["source": key(8), "target": key(8)])
request("duplicate-balance", "save_editor_stage", mixed, resource("MetaCurrency", 1), failure: true)
request("typed-balance", "save_editor_stage", mixed, resource("GiftPoints", 1), failure: true)
request("future", "save_editor_stage", mixed, resource("Future", 1), failure: true)
request("sibling-balance", "save_editor_stage", mixed, resource("TrashPoints", 4))
let vectors = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("vectors.json"))) as! Object
for (i, var edit) in (vectors["edits"] as! [Object]).enumerated() {
    let rejected = edit.removeValue(forKey: "rejected") != nil
    let verb = edit.removeValue(forKey: "verb") as! String
    request("vector-\(i)", "save_editor_" + verb, mixed, edit, failure: rejected)
}
let local = vectors["drafts"] as! [String]
// Retarget an existing mixed draft after a newer publication replaced the source.
try newer.write(to: root.appendingPathComponent("saves/Profile8.sav"), options: .atomic)
var siblings = try saveTree()
request("vector-target", "save_editor_target", mixed, ["target": key(5)])
request("vector-query", "save_editor_query", mixed, ["domain": "advanced", "language": "en",
    "path": [["saveContainer": "payload"]]])
request("vector-review", "save_editor_review", mixed, ["language": "zh-CN"])
for (i, id) in local.dropLast().enumerated() {
    request("vector-detail-\(i)", "save_editor_detail", mixed, ["entryId": id, "language": "en"])
}
let vectorResult = request("sibling-apply", "save_editor_apply", mixed, ["draftEntryIds": local])
request("vector-reopen", "save_editor_detail", vectorResult, ["entryId": local[2], "language": "en"])
let installedTree = try saveTree()
siblings["Profile5.sav"] = installedTree["Profile5.sav"]
precondition(installedTree == siblings)
try installedTree["Profile5.sav"]!.write(to: root.appendingPathComponent("mixed-edited.sav"))
let redirected = request("vector-open-target", "save_editor_open", [:], ["source": key(5)])
request("vector-target-detail", "save_editor_detail", redirected, ["entryId": local[2], "language": "en"])
request("vector-close-target", "save_editor_close", redirected)
let records = request("records", "save_editor_open", [:], ["source": key(9)])
// Changing the underlying file must not change the open document or its generation.
try newer.write(to: root.appendingPathComponent("saves/Profile9.sav"), options: .atomic)
request("damaged-progress", "save_editor_query", records, ["domain": "progression", "language": "en", "search": "Quest"])
request("raw-discovery", "save_editor_query", records,
    ["domain": "discover", "search": "foo", "stateFilter": "editable", "language": "en"])
let pages = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("pages.json"))) as! [Object]
for (i, query) in pages.enumerated() {
    request("page-\(i)", "save_editor_query", records, query)
}
let edits = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("edits.json"))) as! [Object]
for (i, edit) in edits.enumerated() {
    request("edit-\(i)", "save_editor_stage", records, edit)
}
let advanced = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("advanced.json"))) as! [Object]
for (i, query) in advanced.enumerated() {
    request("advanced-\(i)", "save_editor_query", records, query)
}
let rawPage = request("raw-repeat", "save_editor_query", records,
    ["domain": "discover", "search": "Room_A", "language": "en"])
let rawID = (rawPage["items"] as! [Object])[0]["id"] as! String
request("raw-detail", "save_editor_detail", records, ["entryId": rawID, "language": "en"])
let ambiguousRaw = request("raw-ambiguous", "save_editor_query", records,
    ["domain": "discover", "search": "RawNeedle", "language": "en"])
for (i, row) in (ambiguousRaw["items"] as! [Object]).enumerated() {
    request("raw-denied-\(i)", "save_editor_detail", records, ["entryId": row["id"]!], failure: true)
}
// The file was replaced after Open. Header and extra payloads still come
// from the captured full document, not disk or a main-Lua-only reconstruction.
for (i, id) in [#"save-container:["header","timestamp"]:2"#, #"save-container:["payload"]:1"#,
                #"save-container:["payload",1,"\udcff","bytes"]:0"#,
                #"advanced:["GameState","RunHistory",1,"GameplayTime"]:0"#].enumerated() {
    request("pinned-\(i)", "save_editor_detail", records, ["entryId": id, "language": "en"])
}
request("ambiguous-path", "save_editor_query", records,
    ["domain": "advanced", "path": [["saveContainer": "payload"], 1, "dup"] as [Any]], failure: true)
request("main-alias", "save_editor_query", records,
    ["domain": "advanced", "path": [["saveContainer": "main"]]], failure: true)
for (id, operation, value) in [
    (#"advanced:["GameState","RawProbe","Twin","RawNeedle"]:0"#, "set", 1),
    (#"advanced:["GameState","RawProbe","DuoRaw"]:2"#, "set", 1),
    (#"advanced:["GameState","RunHistory",1,"GameplayTime"]:0"#, "set", 99),
    (#"save-container:["header","timestamp"]:2"#, "set", 99),
    ("history:run:01:GameplayTime", "set", 1), ("history:run:1:GameplayTime", "set", -1),
    ("history:run:1:GameplayTime", "set", 9007199254740993),
    ("history:collection:ExorcisedNames:KnownBoon", "set", 1),
    ("history:run:1:RunResult", "set", 2), ("history:run:1:RunResult", "setEnum", 999),
    ("history:run:1:trait:Missing", "set", 4), ("history:trait:KnownBoon:UseCount", "set", 4),
    ("history:gathering:fishing:FishingSuccesses", "set", 0), ("objective:UseSurfaceDoor", "set", -1),
    ("objective:UseSurfaceDoor", "set", 9007199254740992), ("objective:Missing", "set", 3)
] {
    request("invalid-\(id)-\(value)", "save_editor_stage", records,
            ["entryId": id, "operation": operation, "value": value], failure: true)
}
for size in [0, 70_000] {
    var edit: Object = ["entryId": "history:run:1:GameplayTime", "operation": "set", "value": wide,
                        "extra": lossy, "padding": String(repeating: " ", count: size)]
    let receipt = request("wide-\(size)", "save_editor_stage", records, edit)
    let actions = receipt["actions"] as! [Object]
    precondition(actions[0]["after"] as? Double == 0x1p64)
    edit["value"] = lossy
    let conflict = request("wide-\(size)", "save_editor_stage", records, edit, failure: true)
    precondition(conflict["code"] as? String == "duplicate_conflict")
    let error = request("lossy-\(size)", "save_editor_stage", records, edit, failure: true)
    precondition(error["presentation"] as? String == "hades2.saveEditor.error.typedLuaMutation")
    let replay = request("lossy-\(size)", "save_editor_stage", records, edit, failure: true)
    precondition((error as NSDictionary).isEqual(to: replay))
    edit["value"] = wide
    let reverse = request("lossy-\(size)", "save_editor_stage", records, edit, failure: true)
    precondition(reverse["code"] as? String == "duplicate_conflict")
    edit["value"] = Double(0x1p64)
    let changedKind = request("wide-\(size)", "save_editor_stage", records, edit, failure: true)
    precondition(changedKind["code"] as? String == "duplicate_conflict")
    let review = request("wide-kept-\(size)", "save_editor_review", records)
    precondition((review["actions"] as! [Object])[0]["after"] as? Double == 0x1p64)
    request("wide-undo-\(size)", "save_editor_stage", records, edits[0])
}
request("records-zh", "save_editor_review", records, ["language": "zh-CN"])
request("records-target", "save_editor_target", records, ["target": key(9)])
let applied = request("records-apply", "save_editor_apply", records,
    ["draftEntryIds": ["history:run:1:GameplayTime", "history:run:1:trait:Missing", "objective:UseSurfaceDoor",
                       "history:run:1:trait:Café", "history:run:1:trait:Cafe\u{0301}", "history:run:1:trait:Café"]])
try Data(contentsOf: root.appendingPathComponent("saves/Profile9.sav")).write(
    to: root.appendingPathComponent("records-edited.sav"))
request("records-stale", "save_editor_stage", records, edits[0], failure: true)
request("records-close", "save_editor_close", applied)
let saved = request("records-reopen", "save_editor_open", [:], ["source": key(9)])
request("records-repeat", "save_editor_stage", saved, edits[0])
request("records-clean", "save_editor_review", saved)
request("closed-query", "save_editor_query", records, pages[0], failure: true)
let quests = request("quests", "save_editor_open", [:], ["source": key(10), "target": key(10)])
let claim: Object = ["entryId": "questClaim:QuestHelpDora", "operation": "set", "value": true, "language": "en"]
let page: Object = ["domain": "quests", "language": "en", "search": "QuestHelpDora"]
let progress: Object = ["domain": "progression", "language": "en", "limit": 200]
for language in ["en", "zh-CN"] {
    for (index, term) in ["访客 first", "welcome 在这", "GuestVisit", "Encore", "Ignored", "GhostName", "Unrelated"].enumerated() {
        request("scene-\(language)-\(index)", "save_editor_query", quests,
            ["domain": "entities", "scope": "story", "language": language, "search": term])
    }
}
request("progress", "save_editor_query", quests, progress)
request("objective-discovery", "save_editor_query", quests,
    ["domain": "discover", "search": "UseSurfaceDoor", "stateFilter": "observed", "language": "en"])
request("absent-quest", "save_editor_query", quests,
    ["domain": "discover", "search": "QuestCatchFish", "stateFilter": "absent", "language": "zh-CN"])
request("reward", "save_editor_query", quests, page)
request("reward-search", "save_editor_query", quests, ["domain": "entities", "scope": "story", "search": "QuestUnlockMoros"])
request("reward-bad", "save_editor_stage", quests, ["entryId": claim["entryId"]!, "operation": "set", "value": 1], failure: true)
func status(_ quest: String, _ value: String) -> Object {
    ["entryId": "quest:" + quest, "operation": "setEnum", "value": value, "language": "en"]
}
let direct = status("QuestHelpDora", "CashedOut")
request("direct", "save_editor_stage", quests, direct)
request("progress-pending", "save_editor_query", quests, progress)
request("no-grant", "save_editor_stage", quests,
    ["entryId": claim["entryId"]!, "operation": "set", "value": false, "language": "en"])
request("direct-conflict", "save_editor_stage", quests, claim, failure: true)
request("direct-reset", "save_editor_stage", quests, status("QuestHelpDora", "Unlocked"))
let gains: Object = ["domain": "resources", "language": "en", "search": "gains"]
let gainPage = request("reward-gains", "save_editor_query", quests, gains)
request("reward-stage", "save_editor_stage", quests, claim)
request("reward-gains-pending", "save_editor_query", quests, gains)
for (i, row) in (gainPage["items"] as! [Object]).enumerated() {
    request("reward-detail-\(i)", "save_editor_detail", quests, ["entryId": row["id"]!, "language": "en"])
    request("reward-record-denied-\(i)", "save_editor_stage", quests,
        ["entryId": row["id"]!, "operation": "set", "value": 777], failure: true)
}
request("status-conflict", "save_editor_stage", quests, direct, failure: true)
request("marker-conflict", "save_editor_stage", quests,
    ["entryId": "questObservation:QuestsCompleted:QuestHelpDora", "operation": "set", "value": true], failure: true)
request("reward-direct", "save_editor_stage", quests,
    ["entryId": "resource:GiftPoints", "operation": "set", "value": 18], failure: true)
let content = root.appendingPathComponent("fixture-content")
let byCue: Object = ["domain": "entities", "scope": "story", "language": "en", "search": "welcome 在这"]
let byName: Object = ["domain": "entities", "scope": "story", "language": "en", "search": "GuestVisit"]
let saveBefore = try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav"))
request("scene-before", "save_editor_review", quests, ["language": "en"])
// Authored quest evidence describes the pinned record, even while the claim
// is pending or a changed script would block validating the draft.
let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("investigation.json"))) as! [Object]
for item in cases {
    let file = content.appendingPathComponent(item["file"] as! String)
    let original = try Data(contentsOf: file)
    if let data = item["data"] as? String { try Data(base64Encoded: data)!.write(to: file) }
    else { try FileManager.default.removeItem(at: file) }
    let doc = item["history"] as! Bool ? saved : quests
    request(item["key"] as! String, "save_editor_detail", doc, item["params"] as! Object)
    try original.write(to: file)
}
let questContext: Object = ["entryId": "investigate:quest:QuestHelpDora", "language": "en"]
request("context-duplicate-status", "save_editor_detail", saved, questContext)
request("context-removed", "save_editor_detail", quests, ["entryId": "investigate:quest:QuestCatchFish"], failure: true)
request("context-stale", "save_editor_detail", quests.merging(["baselineGeneration": "old"]) { _, new in new },
    questContext, failure: true)
request("context-readonly", "save_editor_stage", quests,
    ["entryId": questContext["entryId"]!, "operation": "set", "value": true], failure: true)
request("context-repeat", "save_editor_detail", quests, questContext)
let sceneContext: Object = ["entryId": "investigate:GuestVisit", "language": "en"]
let visitor = content.appendingPathComponent("Scripts/NPCData_Visitor.lua")
let visitorScript = try String(contentsOf: visitor, encoding: .utf8)
for (i, unsupported) in [
    visitorScript.replacingOccurrences(of: "GuestVisit = {", with: "GuestVisit = { Requirements = { { ChanceToPlay = DynamicChance() } },"),
    visitorScript.replacingOccurrences(of: "GuestVisit = {", with: "GuestVisit = { ['LineRequirements'] = {},"),
    "GuestTextLineSets = {\n GuestVisit = { GameStateRequirements = { { ChanceToPlay = DynamicChance() } } },\n}",
].enumerated() {
    try unsupported.write(to: visitor, atomically: true, encoding: .utf8)
    let error = request("scene-detail-condition-\(i)", "save_editor_detail", quests, sceneContext, failure: true)
    precondition(error["presentation"] as? String == "hades2.saveEditor.error.invalidQuery")
}
try visitorScript.write(to: visitor, atomically: true, encoding: .utf8)
request("scene-detail-repeat", "save_editor_detail", quests, sceneContext)
request("scene-detail-unknown", "save_editor_detail", quests, ["entryId": "investigate:UnknownScene"], failure: true)
request("scene-detail-stale", "save_editor_detail", quests.merging(["baselineGeneration": "old"]) { _, new in new },
    sceneContext, failure: true)
request("scene-detail-readonly", "save_editor_stage", quests,
    ["entryId": sceneContext["entryId"]!, "operation": "set", "value": true], failure: true)

let linkedScenes = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("story-scenes.json"))) as! [Object]
for (i, item) in linkedScenes.enumerated() {
    let file = (item["file"] as? String).map { content.appendingPathComponent($0) }
    let bytes = try file.map { try Data(contentsOf: $0) }
    if let file {
        if let data = item["data"] as? String { try Data(base64Encoded: data)!.write(to: file) }
        else { try FileManager.default.removeItem(at: file) }
    }
    let doc = item["history"] as! Bool ? saved : quests
    request("story-scenes-\(i)", "save_editor_query", doc, item["params"] as! Object)
    if let file, let bytes { try bytes.write(to: file) }
}
request("investigate-invalid", "save_editor_query", quests,
    ["domain": "investigate", "stateFilter": "editable"], failure: true)
for (i, pair) in ([("Shared", -1), ("Shared", 0.5), ("Shared", 1 << 53), ("Flag", 1), ("Twin", 2),
                    ("Bad", 1), ("Missing", true)] as [(String, Any)]).enumerated() {
    request("story-speech-denied-\(i)", "save_editor_stage", quests, field("speech:/VO/" + pair.0, pair.1), failure: true)
}
for (id, path) in [("text", "Game/Text/zh-CN/Scenes.sjson"), ("script", "Scripts/NPCData_Visitor.lua")] {
    let file = content.appendingPathComponent(path)
    let original = try Data(contentsOf: file)
    try FileManager.default.removeItem(at: file)
    request("scene-missing-" + id, "save_editor_query", quests, byCue)
    request("scene-name-" + id, "save_editor_query", quests, byName)
    if id == "script" {
        request("scene-event-only", "save_editor_query", quests,
            ["domain": "entities", "scope": "story", "language": "en", "search": "Encore"])
    }
    try original.write(to: file)
}
request("scene-restored", "save_editor_query", quests, byCue)
request("scene-after", "save_editor_review", quests, ["language": "en"])
let saveAfter = try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav"))
precondition(saveBefore == saveAfter)
let source = content.appendingPathComponent("Scripts/QuestData.lua")
let original = try String(contentsOf: source, encoding: .utf8)
try original.replacingOccurrences(of: "Amount = 3", with: "Amount = 03").write(to: source, atomically: true, encoding: .utf8)
request("reward-stale", "save_editor_review", quests, failure: true)
request("reward-stale-apply", "save_editor_apply", quests, failure: true)
for (i, condition) in [
    "UnlockGameStateRequirements = {{ OrRequirements = { DynamicCondition() } }}",
    "CompleteGameStateRequirements = {{ PathTrue = { DynamicName } }}",
    #"UnlockGameStateRequirements = {{ PathFalse = { "GameState", "X" }, Comparison = ">" }}"#,
    "SetupEvents = {{ FunctionName = RuntimeOnly() }}",
    "CompleteGameStateRequirements = {{ Value = 1, Value = 2 }}",
    "CompleteGameStateRequirements = {{ PathTrue = { true } }}",
    "UnlockGameStateRequirements = {{ OrRequirements = { Nested = {} } }}",
].enumerated() {
    try original.replacingOccurrences(of: "RewardResourceAmount = 3", with: condition)
        .write(to: source, atomically: true, encoding: .utf8)
    let error = request("context-conditions-\(i)", "save_editor_detail", quests, questContext, failure: true)
    precondition(error["presentation"] as? String == "hades2.saveEditor.error.invalidQuery")
}
let parent = #"InheritFrom = { "BaseGrant" }"#
for (i, quote) in ["\"", "'"].enumerated() {
    let variants = [
        original.replacingOccurrences(of: parent, with: "[\(quote)UnlockGameStateRequirements\(quote)] = {}"),
        original.replacingOccurrences(of: "RewardResourceAmount = 3", with: "[\(quote)CompleteGameStateRequirements\(quote)] = {}"),
        original.replacingOccurrences(of: parent, with: "[\(quote)InheritFrom\(quote)] = { \"Missing\" }"),
    ]
    for (j, variant) in variants.enumerated() {
        try variant.write(to: source, atomically: true, encoding: .utf8)
        let error = request("context-bracket-\(i)-\(j)", "save_editor_detail", quests, questContext, failure: true)
        precondition(error["presentation"] as? String == "hades2.saveEditor.error.invalidQuery")
    }
}
let metadata = #"["Data"] = { X=1, ["RewardResourceAmount"] = 77 }"#
let nested = #"Data = { ["Name"] = { X=1 }, ["RewardResourceAmount"] = 77 }"#
let decorated = original.replacingOccurrences(of: parent,
    with: parent + ", " + metadata + ", Other = { RewardResourceAmount = 2, RewardResourceAmount = 77 }")
try original.replacingOccurrences(of: parent, with: parent + ", " + nested).write(to: source, atomically: true, encoding: .utf8)
request("reward-nested", "save_editor_review", quests, ["language": "en"])
let quoted = decorated.replacingOccurrences(of: metadata, with: metadata + ", ['RewardResourceAmount']=77")
let duplicate = original + "\nOverwriteTableKeys(QuestData, { Other = {}; QuestHelpDora = {} })"
for (id, variant) in [("quoted", quoted), ("inline", duplicate)] {
    try variant.write(to: source, atomically: true, encoding: .utf8)
    request(id + "-stale", "save_editor_review", quests, failure: true)
    request(id + "-apply", "save_editor_apply", quests, failure: true)
    request(id + "-page", "save_editor_query", quests, page)
}
try original.write(to: source, atomically: true, encoding: .utf8)
let owner = content.appendingPathComponent("Scripts/ResourceLogic.lua")
let bytes = try Data(contentsOf: owner)
let questSave = root.appendingPathComponent("saves/Profile10.sav")
let beforeDenial = try Data(contentsOf: questSave)
let declaration = root.appendingPathComponent("hades2.installed_source_hashes.json")
let declarationBytes = try Data(contentsOf: declaration)
let authored: Object = ["domain": "entities", "scope": "story", "search": "BaseGrant"]
for variant in ["drift", "missing", "incomplete"] {
    if variant == "drift" {
        try Data("-- changed".utf8).write(to: owner)
        request("reward-denied", "save_editor_query", quests, page)
        request("reward-gains-drift", "save_editor_query", quests, gains)
    } else {
        try Data(contentsOf: root.appendingPathComponent(variant + ".json")).write(to: declaration)
    }
    request(variant + "-apply", "save_editor_apply", quests, failure: true)
    request(variant + "-review", "save_editor_review", quests, failure: true)
    request(variant + "-stage", "save_editor_stage", quests,
        ["entryId": "questClaim:QuestUnlockMoros", "operation": "set", "value": true], failure: true)
    for language in ["en", "zh-CN"] {
        var query = authored
        query["language"] = language
        request("authored-" + variant + "-" + language, "save_editor_query", quests, query)
    }
    let afterDenial = try Data(contentsOf: questSave)
    precondition(beforeDenial == afterDenial)
    try bytes.write(to: owner)
}
try declarationBytes.write(to: declaration)
let reset = content.appendingPathComponent("Scripts/StoryResetData.lua")
let resetBytes = try Data(contentsOf: reset)
try Data("-- changed reset".utf8).write(to: reset)
request("scene-unverified", "save_editor_query", quests, byCue)
request("authored-unverified", "save_editor_query", quests, authored)
request("reset-denied", "save_editor_review", quests, failure: true)
try resetBytes.write(to: reset)
try Data(contentsOf: root.appendingPathComponent("empty.json")).write(to: declaration)
request("authored-undeclared", "save_editor_query", quests, authored)
request("context-undeclared", "save_editor_detail", quests, questContext, failure: true)
request("empty-denied", "save_editor_review", quests, failure: true)
try declarationBytes.write(to: declaration)
let afterDenial = try Data(contentsOf: questSave)
precondition(beforeDenial == afterDenial)
try (decorated + "\nOverwriteTableKeys(QuestData, { Other = { QuestHelpDora = {} } })\n-- source comment").write(to: source, atomically: true, encoding: .utf8)
try Data("Id=\"Other\" DisplayName=\"Updated\"".utf8).write(to: content.appendingPathComponent("Game/Text/en/Other.sjson"))
request("reward-retry", "save_editor_review", quests, ["language": "en"])
request("reward-batch", "save_editor_stage", quests,
    ["entryId": "questClaim:QuestUnlockMoros", "operation": "set", "value": true])
request("shared-table", "save_editor_stage", quests, status("QuestCatchFish", "CashedOut"), failure: true)
request("separate-status", "save_editor_stage", quests, status("QuestCatchFish", "Unlocked"))
request("invalid-marker", "save_editor_stage", quests,
    ["entryId": "questObservation:QuestsCompleted:QuestCatchFish", "operation": "set", "value": false], failure: true)
request("viewed", "save_editor_stage", quests,
    ["entryId": "questObservation:QuestsViewed:QuestCatchFish", "operation": "set", "value": true])
let granted = request("reward-apply", "save_editor_apply", quests,
    ["draftEntryIds": ["questClaim:QuestHelpDora", "questClaim:Unknown", "resource:GiftPoints"]])
request("claimed", "save_editor_query", granted, page)
request("reward-gains-applied", "save_editor_query", granted, gains)
for (i, query) in ([
    ["language": "en", "search": "reward"], ["language": "zh-CN", "search": "Lifetime Nectar"],
    ["language": "en", "search": "奖励", "offset": 1, "limit": 1], ["language": "en", "search": ""],
] as [Object]).enumerated() {
    request("reward-entities-\(i)", "save_editor_query", granted,
        query.merging(["domain": "entities", "scope": "resources"]) { _, new in new })
}
request("progress-applied", "save_editor_query", granted,
    ["domain": "progression", "language": "zh-CN", "offset": 1, "limit": 5])
request("claimed-again", "save_editor_stage", granted, claim)
try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav")).write(to: root.appendingPathComponent("granted.sav"))
request("direct-cashed", "save_editor_stage", granted, status("QuestCatchFish", "CashedOut"))
request("unrecord", "save_editor_stage", granted, status("QuestHelpDora", "Unrecorded"))
let removed = request("unrecord-apply", "save_editor_apply", granted)
request("unrecorded", "save_editor_query", removed, page)
try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav")).write(to: root.appendingPathComponent("removed.sav"))
request("arcana", "save_editor_query", removed, ["domain": "arcana", "search": "CardDraw", "language": "en"])
request("growth", "save_editor_query", removed, ["domain": "entities", "scope": "growth", "language": "en"])
func card(_ id: String, _ value: Any) -> Object {
    ["entryId": "card:" + id, "operation": "set", "value": value, "language": "en"]
}
for (i, invalid) in ([true, 0, 4, 2.5] as [Any]).enumerated() {
    request("bad-card-\(i)", "save_editor_stage", removed, card("ChanneledCast:Level", invalid), failure: true)
}
let mixedCards = [card("HealthRegen:Level", 3), card("CardDraw:Equipped", true),
                  status("QuestUnlockMoros", "Unlocked"), gift("Hecate", "GiftPoints", 5)]
for (i, batch) in [mixedCards, Array(mixedCards.reversed())].enumerated() {
    for (j, params) in batch.enumerated() {
        request("mix-\(i)-\(j)", "save_editor_stage", removed, params)
    }
    request("mixed-\(i)", "save_editor_review", removed, ["language": "en"])
    request("cancel-mixed-\(i)", "save_editor_cancel", removed)
}
let malformed = request("bad-arcana", "save_editor_open", [:], ["source": key(4), "target": key(4)])
request("prior-gift", "save_editor_stage", malformed, gift("Hecate", "GiftPoints", 4))
request("gift-overlap", "save_editor_stage", malformed, claim, failure: true)
request("retained-gift", "save_editor_review", malformed, ["language": "en"])
request("prior-status", "save_editor_stage", malformed, status("QuestHelpDora", "Complete"))
request("duplicate-bonus", "save_editor_stage", malformed, card("ChanneledCast:Level", 3), failure: true)
request("original-level", "save_editor_stage", malformed, card("ChanneledCast:Level", 2))
request("retry-gift", "save_editor_stage", malformed, gift("Hecate", "GiftPoints", 5))
request("cancel-bad-cards", "save_editor_cancel", malformed)
try Data(contentsOf: root.appendingPathComponent("saves/Profile4.sav")).write(to: root.appendingPathComponent("bad-cards.sav"))
request("rank", "save_editor_stage", removed, card("ChanneledCast:Level", 3))
request("auto", "save_editor_stage", removed, card("CardDraw:Equipped", true))
request("opposed", "save_editor_stage", removed, card("MaxHealthPerRoom:Equipped", true), failure: true)
request("cards-kept", "save_editor_review", removed)
request("reassign", "save_editor_stage", removed, card("ChanneledCast:Equipped", false))
let cards = request("cards-apply", "save_editor_apply", removed)
request("loadout", "save_editor_query", cards, ["domain": "arcana", "language": "en"])
try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav")).write(to: root.appendingPathComponent("cards.sav"))
request("equipment", "save_editor_query", cards, ["domain": "weapons", "language": "en"])
func gear(_ id: String, _ value: Any, _ operation: String = "set") -> Object {
    ["entryId": id, "operation": operation, "value": value, "language": "zh-CN"]
}
let pet = gear("familiarSelected:CatFamiliar", true)
request("cat", "save_editor_stage", cards, pet)
request("opposed-pet", "save_editor_stage", cards, gear("familiarSelected:FrogFamiliar", true), failure: true)
request("pet-kept", "save_editor_review", cards)
request("cat-cleared", "save_editor_stage", cards, gear("familiarSelected:CatFamiliar", false))
for (i, params) in [
    gear("aspect:StaffClearCastAspect", true), gear("aspect:StaffClearCastAspect", 6),
    gear("tool:ToolShovel", 3), gear("toolSelection:ToolShovel", true), gear("familiarUpgrade:CatUses", 4),
    gear("weapon:WeaponStaffSwing", 1), gear("aspectSelection:WeaponStaffSwing", "StaffClearCastAspect"),
    gear("aspectSelection:WeaponStaffSwing", "DaggerBlockAspect", "setEnum")
].enumerated() {
    request("bad-gear-\(i)", "save_editor_stage", cards, params, failure: true)
}
for (i, params) in [
    gear("familiarUpgrade:CatUses", 3), gear("familiarSelection", "CatFamiliar", "setEnum"),
    gear("tool:ToolShovel", 2), gear("aspectSelection:WeaponStaffSwing", "StaffClearCastAspect", "setEnum"),
    gear("aspect:StaffClearCastAspect", 5)
].enumerated() {
    request("equip-\(i)", "save_editor_stage", cards, params)
}
let equipped = request("gear-apply", "save_editor_apply", cards)
request("equipped", "save_editor_query", equipped, ["domain": "entities", "scope": "growth", "language": "zh-CN"])
try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav")).write(to: root.appendingPathComponent("equipped.sav"))
request("retire-weapon", "save_editor_stage", equipped, gear("weapon:WeaponStaffSwing", false))
request("retire-pet", "save_editor_stage", equipped, gear("familiar:CatFamiliar", false))
request("retire-gear", "save_editor_apply", equipped)
try Data(contentsOf: root.appendingPathComponent("saves/Profile10.sav")).write(to: root.appendingPathComponent("retired.sav"))
let damaged = request("gear-owner", "save_editor_open", [:], ["source": key(11), "target": key(11)])
let choice = "aspectSelection:WeaponStaffSwing"
let remaining = [choice, "weapon:WeaponStaffSwing", "aspect:StaffClearCastAspect", "tool:ToolPickaxe"]
request("choose-staff", "save_editor_stage", damaged, gear(choice, "StaffClearCastAspect", "setEnum"))
request("raise-staff", "save_editor_stage", damaged, gear("aspect:StaffClearCastAspect", 4))
request("bad-selector", "save_editor_stage", damaged, gear("weapon:WeaponDagger", true), failure: true)
request("kept-staff", "save_editor_review", damaged)
request("repair-selector", "save_editor_stage", damaged, gear("aspectSelection:WeaponDagger", "DaggerBlockAspect", "setEnum"))
let repaired = request("gear-repaired", "save_editor_apply", damaged, ["draftEntryIds": remaining])
request("after-repair", "save_editor_query", repaired, ["domain": "weapons"])
request("bad-revoke", "save_editor_stage", repaired, gear("aspect:BaseStaffAspect", 0), failure: true)
try Data(contentsOf: root.appendingPathComponent("saves/Profile11.sav")).write(to: root.appendingPathComponent("repaired.sav"))
let duplicateRoot = request("duplicate-root", "save_editor_open", [:], ["source": key(13), "target": key(13)])
request("duplicate-default", "save_editor_query", duplicateRoot, ["domain": "discover", "limit": 200])
// Source-backed dialogue can move a duplicate flag beyond the first page.
let blockedFilter: Object = ["domain": "discover", "stateFilter": "readOnly", "limit": 200]
let blockedPage = request("duplicate-readonly", "save_editor_query", duplicateRoot, blockedFilter)
for offset in stride(from: 200, to: blockedPage["total"] as! Int, by: 200) {
    var filter = blockedFilter
    filter["offset"] = offset
    request("duplicate-readonly-\(offset)", "save_editor_query", duplicateRoot, filter)
}
let equipCard = card("ChanneledCast:Equipped", true)
let give = gift("Hecate", "GiftPoints", 8)
for (i, edits) in [[give, equipCard], [equipCard, give], [claim, equipCard], [equipCard, claim]].enumerated() {
    request("prior-\(i)", "save_editor_stage", duplicateRoot, edits[0])
    request("overlap-\(i)", "save_editor_stage", duplicateRoot, edits[1], failure: true)
    request("retained-\(i)", "save_editor_review", duplicateRoot, ["language": "en"])
    request("clear-\(i)", "save_editor_cancel", duplicateRoot)
}
try Data(contentsOf: root.appendingPathComponent("saves/Profile13.sav")).write(to: root.appendingPathComponent("duplicate.sav"))
let social = request("social-open", "save_editor_open", [:], ["source": key(12), "target": key(12)])
request("scene-detail-duplicate", "save_editor_detail", social, ["entryId": "investigate:NPC's\tline", "language": "en"])
for language in ["en", "zh-CN"] {
    for domain in ["investigate", "discover"] {
        request("scene-duplicate-\(domain)-\(language)", "save_editor_query", social,
            ["domain": domain, "language": language, "search": "NPC's", "stateFilter": "ambiguous"])
    }
    request("scene-spelling-\(language)", "save_editor_query", social,
        ["domain": "investigate", "language": language, "search": "Caf"])
}
request("flags", "save_editor_query", social, ["domain": "flags", "language": "zh-CN"])
request("dialogue", "save_editor_query", social, ["domain": "dialogue", "language": "en"])
request("scene", "save_editor_query", social, ["domain": "entities", "scope": "story", "language": "zh-CN", "search": "Café"])
for filter in ["readOnly", "editable"] {
    request("flag-\(filter)", "save_editor_query", social, ["domain": "discover", "search": "HasPinnedAnyBoon",
        "stateFilter": filter, "language": "en"])
}
request("social-list", "save_editor_query", social, ["domain": "relationships", "language": "en", "limit": 200])
request("story-gifts", "save_editor_query", social, ["domain": "entities", "scope": "story", "language": "en", "search": "Gift"])
request("story-alias", "save_editor_query", social, ["domain": "entities", "scope": "story", "language": "en", "search": "捉迷藏"])
let talk = "interaction:NPC_Hecate_01", excluded = "interaction:NPC_HorseAndChariot_01", raw = "interaction:Future"
for (i, params) in [
    gear(talk, 0), gear("interaction:NPC_Hecate_Story_01", 9), gear("specialInteraction:NPC_Hecate_01", 7),
    gear(excluded, 0), gear(raw, 0), gift("Hecate", "GiftPoints", 5),
    gear("flag:HasPinnedAnyBoon", false), gear("flag:New", false), gear("dialogue:Café", false),
    gear("dialogue:Cafe\u{301}", true), gear("dialogueChoice:Café", "  甲  "),
    gear("dialogueChoice:Cafe\u{301}", ""), gear("dialogueChoice:Other:Scene", "A"),
    gear("dialogue:Temporary", true), gear("dialogue:Temporary", false)
].enumerated() {
    request("social-\(i)", "save_editor_stage", social, params)
}
request("withdraw-scene", "save_editor_unstage", social, ["entryId": "dialogue:Temporary"])
request("no-op-flag", "save_editor_stage", social, gear("flag:UnknownFlag", false))
for (i, params) in [gear(talk, true), gear(talk, 1.5), gear("interaction:Absent", 1), gear(raw, false),
                    gear("flag:HasPinnedAnyBoon", 1), gear("dialogue:Café", "true"),
                    gear("dialogueChoice:Café", false), gear("dialogueReset:Café", false),
                    gear("flag:SeenUnityBoons", true), gear("dialogue:NPC's\tline", false),
                    gear("dialogueChoice:Hidden", "B"), gear("dialogue:Café", false, "unset")].enumerated() {
    request("bad-social-\(i)", "save_editor_stage", social, params, failure: true)
}
request("social-review", "save_editor_review", social, ["language": "en"])
request("social-apply", "save_editor_apply", social, ["draftEntryIds": [talk, excluded, raw,
    "dialogueChoice:Café", "dialogueChoice:Cafe\u{301}", "dialogueChoice:Hidden", "flag:New"]])
try Data(contentsOf: root.appendingPathComponent("saves/Profile12.sav")).write(to: root.appendingPathComponent("social.sav"))
// Paths used by linked commands are not reserved outside the actual batch.
do {
    let doc = request("fields", "save_editor_open", [:], ["source": key(25), "target": key(25)])
    func physical(_ parent: [String], _ name: String) -> String {
        let page = request("path-" + name, "save_editor_query", doc, ["domain": "advanced", "path": parent])
        let row = (page["items"] as! [Object]).first { $0["rawId"] as? String == name }!
        precondition(row["editable"] as! Bool && (row["mutationKinds"] as! [String]).contains("set"))
        return row["id"] as! String
    }
    let currency = physical(["GameState", "Resources"], "MetaCurrency")
    let health = physical(["CurrentRun", "Hero"], "Health")
    let cache = physical(["GameState"], "MaxMetaUpgradeCostCache")
    let traits = physical(["CurrentRun", "Hero"], "Traits")
    let giftTotal = physical(["GameState", "GiftResourceRecord"], "GiftPoints")
    let purchase = physical(["GameState", "WorldUpgradesAdded"], "ToolShovel")
    let level = physical(["GameState", "MetaUpgradeState", "ChanneledCast"], "Level")
    let lifetime = #"advanced:["GameState","LifetimeResourcesGained","GiftPoints"]:0"#
    let run = #"advanced:["CurrentRun","ResourcesGained","GiftPoints"]:0"#
    let conflicts: [(Object, Object)] = [
        (resource("MetaCurrency", 98), field(currency, 50)),
        (gift("Hecate", "GiftPoints", 80), field(giftTotal, 40)),
        (card("ChanneledCast:Level", 3), field(cache, 18)), // Capacity stays 10.
        (field("tool:ToolShovel", 2), field(purchase, false)), // Already purchased.
        (claim, ["entryId": traits, "operation": "unset", "language": "en"]),
        (claim, field(lifetime, 0)),
    ]
    for (i, (a, b)) in conflicts.enumerated() {
        for (j, (first, second)) in [(a, b), (b, a)].enumerated() {
            let id = "conflict-\(i)-\(j)"
            let prior = request(id, "save_editor_stage", doc, first)
            let error = request(id + "-reject", "save_editor_stage", doc, second, failure: true)
            precondition(error["presentation"] as? String == "hades2.saveEditor.error.typedLuaConflict", id)
            let retained = request(id + "-keep", "save_editor_review", doc, ["language": "en"])
            precondition((prior as NSDictionary).isEqual(to: retained), id)
            request(id + "-reset", "save_editor_cancel", doc)
        }
    }
    // A claim reads Traits, not the rest of Hero. A separate raw change
    // cannot leave a selected familiar locked after a semantic purchase.
    request("health", "save_editor_stage", doc, field(health, 71))
    request("health-claim", "save_editor_stage", doc, claim)
    request("health-reset", "save_editor_cancel", doc)
    request("upgrade", "save_editor_stage", doc, field("familiarUpgrade:CatUses", 2))
    request("revoke-selected", "save_editor_stage", doc,
            field(#"advanced:["GameState","FamiliarsUnlocked","HoundFamiliar"]:0"#, false), failure: true)
    request("upgrade-reset", "save_editor_cancel", doc)
    let add: Object = ["entryId": #"advanced:["GameState","Resources"]:0"#, "operation": "addMembership",
                        "value": ["key": ["luaType": "string", "value": "Future"],
                                  "value": ["luaType": "number", "value": 6] as Object]]
    request("fields-add", "save_editor_stage", doc, add)
    let batch = [field(health, 71), field(currency, 50), resource("GiftPoints", 15),
                 field(level, 3), field(lifetime, 333), field(run, 7), field("dialogue:WandererA", true),
                 field("speech:/VO/Shared", 0), field("speech:/VO/Flag", true)]
    for (i, edit) in batch.enumerated() { request("fields-\(i)", "save_editor_stage", doc, edit) }
    let review = request("fields-review", "save_editor_review", doc)
    precondition(review["actionCount"] as? Int == batch.count + 1)
    let updated = request("fields-apply", "save_editor_apply", doc)
    request("fields-close", "save_editor_close", updated)
    let opened = request("fields-reopen", "save_editor_open", [:], ["source": key(25)])
    for (i, edit) in batch.enumerated() {
        let clean = request("fields-again-\(i)", "save_editor_stage", opened, edit)
        precondition(clean["actionCount"] as? Int == 0, "field \(i) did not survive reload")
    }
    request("fields-done", "save_editor_close", opened)
    try Data(contentsOf: root.appendingPathComponent("saves/Profile25.sav")).write(to: root.appendingPathComponent("fields.sav"))
}
request("restore", "core.save.restore", [:], snapshot)
try finish()
"""


def build(root):
    def files(checkout, directory):
        for path in runtime_source_files(checkout, directory):
            yield FIXTURES / "Hades2SaveEntry.swift" if path.name == "Hades2WorkerEntry.swift" else path

    with patch.object(build_swift_worker, "runtime_source_files", files):
        build_swift_worker.build_worker("hades2", root / "worker", optimize=False)
    main = root / "main.swift"
    main.write_text("import Foundation\n" + main_actor_entrypoint(HOST))
    core = portable_runtime_core_module(ROOT)
    core = replace(core, sources=(*core.sources, ROOT / "Sources/Core/Input/TrainerJSONNumericInput.swift"))
    compile_swift_test(modules=[core], harness_sources=[main, MODULE / "frontend/Hades2SaveAdvancedValue.swift"],
                       output=root / "host")
    manifest = json.loads((MODULE / "module.json").read_bytes())
    manifest["saveManagement"]["roots"][0]["path"] = "~/saves"
    (root / "module.json").write_text(json.dumps(manifest))


def record_queries():
    for language in ("en", "zh-CN"):
        for search, offset, limit in [("", 0, 100), ("Run", 1, 1), ("Objective", 0, 100),
                                      ("Future", 0, 5), ("月辉", 0, 5), ("Fishing", 0, 5)]:
            yield dict(domain="entities", scope="records", language=language, search=search, offset=offset, limit=limit)


def advanced_queries():
    for language in ("en", "zh-CN"):
        for term, state in [("RawNeedle", "all"), ("DuoRaw", "ambiguous"), ("Room_A", "all"),
                            ("STRASSE", "unknown"), ("GameplayTime", "unknown"), (" key ", "unknown"),
                            ("QuietNaN", "unknown"), ("Binary", "unknown"), ("foo", "unknown"), ("Caf", "unknown")]:
            yield dict(domain="discover", language=language, search=term, stateFilter=state)
        # The Base64 display spelling is not a search alias. Neither a
        # replacement character nor a match spanning the bad byte is valid.
        for term in ("KEYSTRASSE", "键尾", "VALSTRASSE", "值尾", "KEYSTRASSE键尾", "base64:", "�"):
            yield dict(domain="discover", language=language, search=term, stateFilter="unknown")
        yield dict(domain="discover", language=language, search="RawNeedle", stateFilter="readOnly", offset=1, limit=1)
    header = {"saveContainer": "header"}
    payload = {"saveContainer": "payload"}
    binary = {"luaType": "string", "encoding": "base64", "value": "/w=="}
    fixture = ["GameState", "AdvancedFixture"]
    for path in ([], [header], [header, "notable_lua_data"],
                 [header, {"luaType": "string", "value": "notable_lua_data"}], [payload], [payload, 1],
                 [payload, 1, binary], [payload, 1, True], [payload, 1, 1],
                 [payload, 1, {"luaType": "number", "encoding": "ieee754", "value": "000000000000f03f"}],
                 [*fixture, "Members"], [*fixture, "Precision"], [*fixture, "Precision", "FloatBits"],
                 ["GameState", "RunHistory", 1]):
        yield dict(domain="advanced", language="en", path=path)
    yield dict(domain="advanced", language="en", path=[payload, 1], search="9007199254740994.0")
    yield dict(domain="advanced", language="zh-CN", path=[header], search="关键")
    yield dict(domain="advanced", language="zh-CN", path=[payload, 1], search="dup", offset=1, limit=1)


def record_edits():
    for entry, value in [
        ("history:run:1:GameplayTime", 11.25), ("objective:UseSurfaceDoor", 0),
        ("objective:TimeChallengeValue", 7), ("objective:ActivateCatFamiliar", 9007199254740991),
        ("history:run:1:RunResult", "3"), ("history:run:8:RunResult", 4),
        ("history:run:1:trait:FutureTrait", 5), ("objective:FutureObjective", 0),
        ("objective:\u0301foo", 53),
        ("history:run:1:trait:KnownBoon", 9), ("history:trait:KnownBoon:ClearCount", 3),
        ("history:run:1:EndingRoomName", "Room_B"), ("history:gathering:fishing:FishingFails", 0),
        ("history:collection:ExorcisedNames:KnownBoon", False),
        ("history:run:1:trait:Café", 7), ("history:run:1:trait:Cafe\u0301", 8),
    ]:
        yield dict(entryId=entry, operation="setEnum" if entry.endswith(":RunResult") else "set",
                   value=value, language="en")


STAMP_ID = 'save-container:["header","timestamp"]:2'


HEADER_EDITS = [
    ("save_flags", 1, {"luaType": "number", "encoding": "ieee754", "value": "0000000000000080"}),
    ("save_flags", 1, 0), ("save_flags", 1, {"luaType": "integer", "value": 65535}),
    ("completed_runs", 4, 4294967295), ("accumulated_meta_points", 5, 42),
    ("active_shrine_points", 6, {"luaType": "number", "encoding": "ieee754", "value": "000000000000f03f"}),
    ("meta_upgrade_level", 7, 123), ("cosmetics_points", 8, 321),
    ("easy_mode", 9, 255), ("hard_mode", 10, 1), ("map_name", 12, ""),
    ("next_map_name", 13, {"luaType": "string", "encoding": "base64", "value": "YWJj"}),
    ("location", 3, "长地点 · Café 🌙\0尾"),
]


INVALID_HEADERS = [
    ("save_flags", 1, 65536), ("completed_runs", 4, 4294967296), ("active_shrine_points", 6, -1),
    ("meta_upgrade_level", 7, 1.25), ("cosmetics_points", 8, True), ("hard_mode", 10, 256),
    ("easy_mode", 9, "1"), ("location", 3, False),
    ("location", 3, {"luaType": "string", "encoding": "base64", "value": "/w=="}),
    ("map_name", 12, {"luaType": "string", "encoding": "base64", "value": "MTIz="}),
    ("map_name", 12, "月" * 349526),
]


def header_edits(cases):
    return [dict(entryId=f'save-container:["header","{key}"]:{index}', operation="set", value=value, language="en")
            for key, index, value in cases]


VERSION_ID = 'save-container:["header","game_version"]:0'
WRITABLE_HEADER_IDS = {STAMP_ID, VERSION_ID, 'save-container:["header","easy_mode"]:8', *(item["entryId"] for item in header_edits(HEADER_EDITS))}


NAME_VECTOR = 'save-container:["header","notable_lua_data"]:11'
EXTRA_VECTOR = 'save-container:["payload"]:1'


def writable_advanced(row):
    if row["id"] in (MAIN_ROOT, WHOLE_HEADER, NAME_VECTOR, EXTRA_VECTOR, 'save-container:["header","notable_lua_data"]:10'):
        return True
    if row["id"].startswith("advanced:"):
        return row["path"] not in (["GameState"], ["CurrentRun"])
    if len(row["path"]) >= 2 and row["path"][0] == {"saveContainer": "payload"}:
        return True
    return row["id"] in WRITABLE_HEADER_IDS or row["id"].startswith('save-container:["header","notable_lua_data",')


def check_detail(actual, editor, generation):
    row = editor.investigate(actual["entryId"], language="en")
    row["baselineGeneration"] = generation
    if not writable_advanced(row):
        row.update(editable=False, mutationKinds=[],
                   readOnlyReason="Native Save Editor can currently only display this record.")
    assert actual == row, actual["entryId"]


def check_reward_records(actual, editor, **params):
    expected = editor.query(**params)
    rows = expected.get("items", []) + [row for e in expected.get("entities", []) for row in e["items"]]
    assert any(row["domain"] == "advanced" for row in rows)
    for key in expected.keys() - {"profile", "relativePath"}:
        assert actual[key] == expected[key], (key, params)


def check_gift_details(answers, editor):
    generation = answers["detail-open"]["baselineGeneration"]
    check_reward_records(answers["reward-physical"], editor, domain="resources", language="en", search="gains")
    physical = answers["reward-physical"]["items"]
    assert len(physical) == 5 and [r["pathAmbiguous"] for r in physical] == [False, False, True, True, False]
    for phase in ("before", "draft", "repeat", "restored"):
        if phase == "draft":
            editor.stage("gift:Odysseus:GiftPoints", "set", 12)
            editor.stage("gift:Hecate:FutureGift", "set", 5)
        elif phase == "restored":
            editor.unstage("gift:Odysseus:GiftPoints")
            editor.unstage("gift:Hecate:FutureGift")
        assert answers[f"review-{phase}"] == dict(editor.review(language="en"), baselineGeneration=generation)
        for i in range(2):
            assert answers[f"query-{phase}-{i}"] == answers[f"query-before-{i}"]
        for i in range(3):
            row = answers[f"detail-{phase}-{i}"]
            check_detail(row, editor, generation)
            if i < 2:
                assert row["id"] == answers[f"query-before-{i}"]["items"][0]["id"]
                assert row["value"] == 3 and row["sourcePresent"] and row["effectivePresent"]
            else:
                assert not row["sourcePresent"] and row["effectivePresent"] == (phase in ("draft", "repeat"))
            if phase in ("draft", "repeat"):
                assert row["typedValue"]["value"] == (12, 12, 6)[i]
            else:
                assert row == answers[f"detail-before-{i}"]


def check_records(answers, editor, root):
    def fields(page):
        keys = ("id", "name", "englishName", "value", "valueType", "path", "ownerState", "choices", "choiceNames",
                "editable", "mutationKinds", "constraints", "beforePresent")
        return [(entity["id"], entity["name"], [tuple(row.get(key) for key in keys) for row in entity["items"]])
                for entity in page["entities"]]

    for i, query in enumerate(record_queries()):
        actual, expected = answers[f"page-{i}"], editor.query(**query)
        assert actual["baselineGeneration"] == answers["records"]["baselineGeneration"]
        assert (actual["total"], actual["hasMore"]) == (expected["total"], expected["hasMore"])
        assert fields(actual) == fields(expected), query
        if query["search"] == "月辉":
            assert actual["total"] > 0
    # Advanced reads are physical (including the pre-draft run time). Only
    # installed edit families may advertise mutation controls in the worker.
    for i, query in enumerate(advanced_queries()):
        page = editor.query(**query)
        for row in page["items"]:
            if row["editable"] and not writable_advanced(row):
                row.update(editable=False, mutationKinds=[], readOnlyReason=(
                    "原生存档编辑器暂时只支持查看这条记录。" if query["language"] == "zh-CN"
                    else "Native Save Editor can currently only display this record."))
        actual = answers[f"advanced-{i}"]
        assert actual["baselineGeneration"] == answers["records"]["baselineGeneration"]
        assert (actual["total"], actual["items"]) == (page["total"], page["items"]), query
        if query.get("search") == "Room_A" and query["language"] == "en":
            assert answers["raw-repeat"] == actual
    twins = answers["raw-ambiguous"]["items"]
    assert len(twins) == 2 and twins[0]["id"] != twins[1]["id"]
    assert [row["value"] for row in twins] == [1, 2]
    assert answers["raw-repeat"]["items"][0]["value"] == "Room_A"
    raw, = answers["raw-discovery"]["items"]
    assert [raw] == editor.query(domain="discover", search="foo", stateFilter="editable", language="en")["items"]
    assert raw["id"] == "objective:\u0301foo" and raw["rawTyped"] and raw["mutationKinds"] == ["set"]
    damaged = editor.query(domain="progression", search="Quest", language="en")["items"]
    assert answers["damaged-progress"]["items"] == damaged
    grants = [row for row in damaged if row["domain"] == "questRewards"]
    assert len(grants) == 2 and all(not row["editable"] for row in grants)
    generation = answers["records"]["baselineGeneration"]
    # The worker already has all history edits staged and its disk source was
    # replaced. Those edits cannot change the header or extra payloads. Compare
    # these to the pinned full Python document, not its Lua-only semantic draft.
    for i in range(3):
        check_detail(answers[f"pinned-{i}"], editor, generation)
    for i, edit in enumerate(record_edits()):
        review = editor.stage(edit["entryId"], edit["operation"], edit["value"], language="en")
        assert answers[f"edit-{i}"] == dict(review, baselineGeneration=generation), i
    # Query searches the baseline. Detail follows the same staged room edit as the worker.
    check_detail(answers["raw-detail"], editor, generation)
    assert answers["raw-detail"]["typedValue"] == {"luaType": "string", "value": "Room_B"}
    check_detail(answers["pinned-3"], editor, generation)
    assert answers["pinned-3"]["typedValue"] == {"luaType": "number", "value": 11.25}
    assert answers["records-zh"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
    assert answers["records-apply"]["continuousDraftEntryIds"] == [
        "history:run:1:GameplayTime", "objective:UseSurfaceDoor",
        "history:run:1:trait:Café", "history:run:1:trait:Cafe\u0301"]
    reference = Hades2SaveDocument.from_bytes(editor.document.to_bytes())
    editor._apply_and_validate_intents(reference, editor._pending.values())
    actual = Hades2SaveDocument.load(root / "records-edited.sav")
    assert actual.header == reference.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(reference.lua_values)
    assert answers["records-clean"]["count"] == 0


def reward_sources(root, game):
    content = game / "Contents/Resources/Content"
    (root / "fixture-content").symlink_to(content)
    scripts = content / "Scripts"
    scripts.mkdir()
    files = {
        "StoryResetData.lua": "StoryResetData = { TextLines = {} }",
        "QuestData.lua": """QuestData = {
          BaseGrant = { RewardResourceName = "GiftPoints", RewardResourceAmount = 3 },
          QuestHelpDora = { InheritFrom = { "BaseGrant" } },
        }
        OverwriteTableKeys(QuestData, {
          QuestUnlockMoros = { InheritFrom = { "BaseGrant" }, RewardResourceAmount = 5 },
        })""",
        "ResourceData.lua": """ResourceData = {
          GiftPoints = { OnAddedFunctionName = "OnGiftPointsAdded" },
        }""",
        "ResourceLogic.lua": "-- synthetic resource owner",
        "QuestLogLogic.lua": "-- synthetic claim owner",
    }
    for name, data in files.items():
        (scripts / name).write_text(data)
    hashes = {key: hashlib.sha256(value.encode()).hexdigest() for key, value in files.items()}
    reset = hashes.pop("StoryResetData.lua")
    del hashes["QuestData.lua"]
    owners = {"storyReset": {"files": {"StoryResetData.lua": reset}}}
    (root / "missing.json").write_text(json.dumps({"owners": owners}))
    for name, group in [
        ("empty.json", {}),
        ("incomplete.json", {k: v for k, v in hashes.items() if k != "ResourceLogic.lua"}),
        ("drift.json", {**hashes, "ResourceLogic.lua": hashlib.sha256(b"-- changed").hexdigest()}),
        ("hades2.installed_source_hashes.json", hashes),
    ]:
        (root / name).write_text(json.dumps({"owners": dict(owners, questRewardOwners={"files": group})}))

    (scripts / "NPCData_Visitor.lua").write_text("""
    GuestTextLineSets = {
        GuestVisit = {
            -- Cue = "/VO/Ignored"
            { Cue = "/VO/Second" }, { Cue = "/VO/First" }, { Cue = "/VO/Second" },
            InnerVoice = { Cue = "/VO/First" },
        },
    }
    GuestVoiceLines = {
        OtherVisit = { Cue = "/VO/Ignored" },
    }
    """)
    for language, label, opening, ending in [
        ("en", "Visitor", "Rest {#Emph} here.", "Welcome back!"),
        ("zh-CN", "访客", "在这歇会儿。", "欢迎回来！"),
    ]:
        title = "The Herald" if language == "en" else "使者"
        (content / "Game/Text" / language / "线索🌑.sjson").write_text(
            f'{{ Id = "QuestUnlockMoros" DisplayName = "{title}" }}')
        (content / "Game/Text" / language / "Scenes.sjson").write_text(
            f'{{ Id = "NPC_Visitor_01" DisplayName = "{label}" }}\n'
            f'{{ Id = "First" DisplayName = "{ending}" Extra = {{ Meta = true }} }}\n'
            f'{{ Id = "Second" Extra = {{ Meta = true }} DisplayName = "{opening}" /* DisplayName = "GhostName" */ }}\n'
            '{ Id = "Second" DisplayName = "GhostName" Meta = { Id = "Hidden" DisplayName = "GhostName" } }\n'
            '{ Id = "First" Id = "Second" DisplayName = "GhostName" }\n'
            '{ Id = "First" DisplayName = "V" Extra = { Id = Example DisplayName = "GhostName" } }\n'
            '{ Id = "Second" DisplayName = "GhostName" Extra = { Id = 123 } }\n'
            '{ Id = "Second" DisplayName = "GhostName" Extra = { Id /* metadata */ = "Hidden" } }\n'
            '{ Id = "Ignored" DisplayName = "Unrelated" }\n'
            '{ Id = "Alias" DisplayName = "Encore!" Event = "GuestVisit" Extra = { Meta = true } }')
    (scripts / "NPCData_Wanderer.lua").write_text("""
    WandererTextLineSets = {
        WandererB = {
            { Cue = "/VO/Twin" }, { Cue = "/VO/Bad" }, { Cue = "/VO/Unknown" },
        },
        WandererA = {
            { Cue = "/VO/Zero" }, { Cue = "/VO/Shared" }, { Cue = "/VO/Flag" },
        },
        WandererZ = {
            { Cue = "/VO/Shared" }, { Cue = "/VO/Shared" },
        },
    }""")
    for language, name, line in [("en", "Wanderer", "Meet at dusk"), ("zh-CN", "旅人", "黄昏再见")]:
        (content / "Game/Text" / language / "Wanderer.sjson").write_text(
            f'{{ Id = "NPC_Wanderer_01" DisplayName = "{name}" }}\n'
            f'{{ Id = "Shared" DisplayName = "{line}" }}\n'
            '{ Id = "Zero" DisplayName = "Not yet" }\n{ Id = "Flag" DisplayName = "Goodbye" }\n'
            '{ Id = "Twin" DisplayName = "Twice" }\n{ Id = "Bad" DisplayName = "Wrong" }\n'
            '{ Id = "Alternative" DisplayName = "Echo" Event = "WandererB" }')
    # Python orders original path components, not canonicalized Swift strings.
    for name in ("e\u0301", "z"):
        (scripts / (name + ".lua")).write_text("-- metadata")
        folder = content / "Game/Text/en" / name
        folder.mkdir()
        (folder / "Notes.sjson").write_text("{}")
    investigation = NativeDialogueInvestigation(game, expected_hash=reset)
    investigation.reward_owner_hashes = hashes
    return investigation


CONDITIONAL_SCENES = b"""WandererTextLineSets = {
    WandererB = { GameStateRequirements = { { PathTrue = { "GameState", "QuestStatus", "QuestHelpDora" } } } },
    OtherVisit = { GameStateRequirements = {} },
}"""


EVENT_SCENES = b"""WandererData = {
    WandererB = {
        { Cue = "/VO/Shared" },
    },
    WandererA = {
        { Cue = "/VO/Zero" },
    },
}"""


PLAYBACK_SCENES = b"""OtherTable = {
    AchillesTrueEnding01 = { Cue = "/VO/Zero" },
    NotAPlayback = { Cue = "/VO/Zero" },
}"""


NESTED_SCENES = b"""WandererData = {
    WandererB = {
        { Cue = "/VO/Shared" },
        WandererB = { Cue = "/VO/Zero" },
    },
    Unlinked = { Cue = "/VO/Zero" },
}
WandererTextLineSets = {
    PartnerVisit = { Partner = "AnotherScene" },
}"""


def investigation_cases(root, quests, history):
    scripts = root / "fixture-content/Scripts"
    quest, reset = scripts / "QuestData.lua", scripts / "StoryResetData.lua"
    original = quest.read_bytes()
    cases, expected = [], {}

    def check(key, file, data, name="QuestHelpDora", language="en", workspace=quests, *, scene=None):
        before = file.read_bytes()
        if data is None:
            file.unlink()
        else:
            file.write_bytes(data)
        entry = "investigate:" + (scene or "quest:" + name)
        expected[key] = workspace.investigate(entry, language)
        cases.append(dict(key=key, file=file.relative_to(scripts.parent).as_posix(),
                          data=base64.b64encode(data).decode() if data is not None else None,
                          history=workspace is history, params=dict(entryId=entry, language=language)))
        file.write_bytes(before)

    check("context-base", quest, original)
    # Each literal contributes a stored observation, not a predicate result.
    # Include an inherited group and reversed source order; Unlock comes first.
    paths = b"""QuestData = {
        QuestHelpDora = {
            InheritFrom = { "BaseGrant" },
            CompleteGameStateRequirements = {
                { PathTrue = { "GameState", "QuestStatus", "QuestHelpDora" } },
                { PathFalse = { "GameState", "QuestsCompleted" } },
                { PathTrue = { "CurrentRun", "ResourcesGained", "GiftPoints" } },
            },
            UnlockGameStateRequirements = {
                { PathTrue = { "GameState", "TextLinesRecord", "GuestVisit" } },
                { PathFalse = { "GameState", "QuestStatus", "Missing" } },
            },
        },
        BaseGrant = {
            UnlockGameStateRequirements = {},
            CompleteGameStateRequirements = {{ PathTrue = { "GameState", "Resources", "GiftPoints" } }},
        },
    }"""
    for language in ("en", "zh-CN"):
        check("context-paths-" + language, quest, paths, language=language)
    check("context-paths-history", quest, paths, workspace=history)
    compound = b"""QuestData = {
        QuestHelpDora = {
            InheritFrom = { "BaseGrant" },
            CompleteGameStateRequirements = { { OrRequirements = {
                { PathTrue = { "GameState", "TextLinesRecord", "GuestVisit" } },
                { NamedRequirements = { "AnotherStage" } },
            } } },
        },
        BaseGrant = {
            SetupEvents = {{ FunctionName = "OverwriteSelf", Args = {
                CompleteGameStateRequirements = {{ NamedRequirements = { "LaterStage" } }}
            } }},
        },
    }"""
    for language in ("en", "zh-CN"):
        check("context-compound-" + language, quest, compound, language=language)
    check("context-empty-setup", quest, original.replace(b"RewardResourceAmount = 3", b"SetupEvents = {}"))
    check("context-empty-or", quest, original.replace(b"RewardResourceAmount = 3",
          b"UnlockGameStateRequirements = {{ OrRequirements = {} }}"))
    check("context-english", quest, original, "QuestUnlockMoros")
    check("context-overwrite", quest, original, "QuestUnlockMoros", "zh-CN")
    assert expected["context-english"]["character"] == "The Herald"
    assert expected["context-overwrite"]["character"] == "使者"
    check("context-absent", quest, original + b"\nOverwriteTableKeys(QuestData, { QuestCatchFish = {} })",
          "QuestCatchFish", "zh-CN")
    check("context-duplicate", quest, original + b"\nOverwriteTableKeys(QuestData, { QuestHelpDora = {} })")
    check("context-cycle", quest, original.replace(b'"BaseGrant"', b'"QuestHelpDora"'))
    check("context-no-parent", quest, original.replace(b'"BaseGrant"', b'"UnknownBase"'))
    check("context-lost", quest, None)
    check("context-encoding", quest, b"\xff")
    check("context-missing", reset, None)
    check("context-mismatch", reset, b"-- changed reset")
    expected["context-duplicate-status"] = history.investigate("investigate:quest:QuestHelpDora", "en")

    script = scripts / "NPCData_Visitor.lua"
    text = scripts.parent / "Game/Text/en/Scenes.sjson"
    lua = script.read_bytes()
    check("scene-detail-base", script, lua, scene="GuestVisit")
    check("scene-detail-absent", script, lua, scene="WandererB", language="zh-CN")
    check("scene-detail-owner", script, lua, scene="GuestVisit", workspace=history)
    check("scene-detail-record", script, lua, scene="OtherVisit")
    check("scene-detail-script", script, None, scene="GuestVisit")
    check("scene-detail-text", text, None, scene="GuestVisit")
    check("scene-detail-invalid", text, b"\xff", scene="GuestVisit")
    check("scene-detail-event", text, text.read_bytes() + b'\n{ Id="First" DisplayName="Call" Event="CallOnly" }',
          scene="CallOnly")
    check("scene-detail-changed", text, text.read_bytes().replace(b"Welcome back!", b"Welcome home!")
          + b'\n{ Id="First" DisplayName="Again" Speaker="Visitor" Event="CallOnly" }', scene="GuestVisit")
    check("scene-detail-missing", reset, None, scene="GuestVisit")
    check("scene-detail-mismatch", reset, b"-- changed reset", scene="GuestVisit")
    requirements = b"""
    GuestTextLineSets = {
        GuestVisit = {
            GameStateRequirements = { { PathTrue = { "GameState", "QuestStatus", "QuestHelpDora" } } },
            { Cue = "/VO/Second",
              LineRequirements = { { PathFalse = { "GameState", "TextLinesRecord", "Missing" } } } },
        },
        GuestVisit = { Partner = "Wanderer" },
    }"""
    check("scene-detail-conditions", script, requirements, scene="GuestVisit")
    chance = requirements.replace(b'PathTrue = { "GameState", "QuestStatus", "QuestHelpDora" }', b"ChanceToPlay = 0.5")
    check("scene-detail-chance", script, chance, scene="GuestVisit")
    predicate = requirements.replace(b'PathTrue = { "GameState", "QuestStatus", "QuestHelpDora" }',
        b'Path = { "GameState", "Resources", "GiftPoints" }, Comparison = ">=", Value = 3')
    for language in ("en", "zh-CN"):
        check("scene-detail-predicate-" + language, script, predicate, scene="GuestVisit", language=language)
    observed = expected["scene-detail-predicate-en"]["definitions"][0]["requirements"][0]["tree"]
    leaf = observed["children"][0]["children"][0]
    assert leaf["evidence"] == "recorded" and leaf["text"].endswith("Comparison: >=, Value: 3")
    assert leaf["observation"] is not None
    wanderer = scripts / "NPCData_Wanderer.lua"
    check("scene-detail-index-linked", scripts / "z.lua", PLAYBACK_SCENES, scene="AchillesTrueEnding01")
    assert expected["scene-detail-index-linked"]["definitions"][0]["cueIDs"] == ["Zero"]
    check("scene-detail-index-only", wanderer, NESTED_SCENES, scene="AchillesTrueEnding01")
    assert expected["scene-detail-index-only"]["status"] == "notRecorded"
    check("scene-detail-nested", wanderer, NESTED_SCENES, scene="WandererB")
    nested = expected["scene-detail-nested"]
    assert [d["cueIDs"] for d in nested["definitions"]] == [["Shared", "Zero"], ["Zero"]]
    assert [r["cueId"] for r in nested["lines"]] == ["Shared", "Zero", "Alternative"]
    check("scene-detail-partner", wanderer, NESTED_SCENES, scene="PartnerVisit")
    owner, = expected["scene-detail-partner"]["definitions"]
    assert owner["partner"] and not owner["cueIDs"] and not expected["scene-detail-partner"]["lines"]
    check("scene-detail-linked", wanderer, EVENT_SCENES, scene="WandererB", language="zh-CN")
    assert [row["cueId"] for row in expected["scene-detail-linked"]["lines"]] == ["Shared", "Alternative"]
    check("scene-detail-conditional", wanderer, CONDITIONAL_SCENES, scene="WandererB", language="zh-CN")
    check("scene-detail-no-event", wanderer, CONDITIONAL_SCENES, scene="OtherVisit")
    check("scene-detail-event-only", wanderer, None, scene="WandererB", language="zh-CN")
    definition, = expected["scene-detail-conditional"]["definitions"]
    assert not definition["cueIDs"] and not definition["partner"] and definition["requirements"]
    assert expected["scene-detail-conditional"]["status"] == "notRecorded"
    assert expected["scene-detail-event-only"]["status"] == "unknown"
    assert expected["scene-detail-event-only"]["lines"] == expected["scene-detail-conditional"]["lines"]
    assert not expected["scene-detail-no-event"]["definitions"]
    assert expected["scene-detail-owner"]["status"] == "ambiguous"
    assert expected["scene-detail-event"]["status"] == "unknown"
    assert expected["scene-detail-absent"]["status"] == "notRecorded"
    assert expected["scene-detail-base"]["status"] == "recorded"
    assert expected["scene-detail-conditions"]["definitions"][1]["partner"]
    (root / "investigation.json").write_text(json.dumps(cases))
    return expected


def linked_scene_cases(root, quests, history):
    cases, expected = [], []

    def check(term="Wanderer", language="en", scope="story", file=None, data=None, workspace=quests,
              *, domain="entities", state="all", offset=0, limit=100):
        params = dict(domain=domain, scope=scope, language=language, search=term,
                      stateFilter=state, path=[], offset=offset, limit=limit)
        if file:
            path = root / "fixture-content" / file
            original = path.read_bytes()
            if data is None:
                path.unlink()
            else:
                path.write_bytes(data)
        page = workspace.query(**params)
        if file:
            path.write_bytes(original)
        cases.append(dict(params=params, file=file, data=base64.b64encode(data).decode() if data is not None else None,
                          history=workspace is history))
        expected.append(("records-reopen" if workspace is history else "quests", page))
        return page

    for language in ("en", "zh-CN"):
        check(language=language)
        check("旅人 dusk", language, "all")
        check("Echo", language)
        check("WandererA", language)
    for path in ("Game/Text/en/Wanderer.sjson", "Scripts/NPCData_Wanderer.lua", "Scripts/StoryResetData.lua"):
        check(file=path)
    chinese = "Game/Text/zh-CN/Wanderer.sjson"
    modified = (root / "fixture-content" / chinese).read_bytes().replace("黄昏再见".encode(), "明天再见".encode())
    for language in ("en", "zh-CN"):
        for scope in ("story", "all"):
            assert not check("黄昏", language, scope, chinese)["entities"]
            assert check("dusk", language, scope, chinese)["entities"]
            assert check("明天", language, scope, chinese, modified)["entities"]
            assert check("黄昏", language, scope)["entities"]
    # A named line set need not live in an NPCData file. A verified label
    # joins it to an NPC; a name fragment on its own is not that evidence.
    generic = "Scripts/z.lua"
    dawn = b"""WandererTextLineSets = {
        WandererAboutDawn = {
            { Cue = "/VO/Shared" },
        },
    }"""
    unnamed = dawn.replace(b"Wanderer", b"Unlisted")
    for language in ("en", "zh-CN"):
        for scope in ("story", "all"):
            speaker, = check("WandererAboutDawn", language, scope, generic, dawn)["entities"]
            assert speaker["id"] == "person:Wanderer"
            assert [row["id"] for row in speaker["items"]] == ["speech:/VO/Shared", "dialogue:WandererAboutDawn"]
            assert all(row["editable"] and row["mutationKinds"] == ["set"] for row in speaker["items"])
            check("Wanderer dusk", language, scope, generic, dawn)
            scene, = check("UnlistedAboutDawn", language, scope, generic, unnamed)["entities"]
            assert scene["id"] == "scene:UnlistedAboutDawn"
            assert [row["id"] for row in scene["items"]] == ["dialogue:UnlistedAboutDawn"]
        for missing in (None, b"\xff"):
            assert not check("WandererAboutDawn", language, file=generic, data=missing)["entities"]
            assert check("Wanderer dusk", language, file=generic, data=missing)["entities"]
    # An Event can supply content for an already known playback identity;
    # text alone must not invent one. The original cue owner remains visible.
    en = "Game/Text/en/Wanderer.sjson"
    source = (root / "fixture-content" / en).read_bytes()
    for language in ("en", "zh-CN"):
        for scope in ("story", "all"):
            for event in ("AchillesTrueEnding01", "UnverifiedTextOnly"):
                data = source.replace(b'Id = "Shared"', f'Id = "Shared" Event = "{event}"'.encode())
                groups = {g["id"]: g for g in check(event, language, scope, en, data)["entities"]}
                assert "person:Wanderer" in groups
                if event == "UnverifiedTextOnly":
                    assert set(groups) == {"person:Wanderer"}
                else:
                    row, = groups["scene:" + event]["items"]
                    assert row["id"] == "dialogue:" + event and row["editable"] and row["mutationKinds"] == ["set"]
    # The same cue-less scene used by Detail is discoverable through the
    # workbench only while both its definition and its Event are present.
    script = "Scripts/NPCData_Wanderer.lua"
    for term, language, scope in [("旅人 Echo", "zh-CN", "story"), ("WandererB Echo", "en", "all")]:
        entity, = check(term, language, scope, script, CONDITIONAL_SCENES)["entities"]
        assert entity["id"] == "person:Wanderer"
        assert [row["id"] for row in entity["items"]] == ["speech:/VO/Alternative", "dialogue:WandererB"]
        assert all(row["editable"] and row["mutationKinds"] == ["set"] for row in entity["items"])
    for language in ("en", "zh-CN"):
        assert check("WandererB Zero", language, "all", script, NESTED_SCENES)["entities"]
        assert not check("Unlinked Zero", language, "story", script, NESTED_SCENES)["entities"]
        assert not check("PartnerVisit", language, "story", script, NESTED_SCENES)["entities"]
        linked, = check("WandererB dusk", language, "story", script, EVENT_SCENES)["entities"]
        assert linked["id"] == "person:Wanderer"
        assert not check("WandererA Zero", language, "all", script, EVENT_SCENES)["entities"]
    assert not check("WandererB Echo", file=script)["entities"]
    comment = b"WandererTextLineSets = {\n WandererB = { -- GameStateRequirements = {}\n },\n}"
    assert not check("WandererB Echo", file=script, data=comment)["entities"]
    partner = b'WandererTextLineSets = {\n WandererB = { Partner = "AnotherScene" },\n}'
    assert check("WandererB Echo", "en", "all", script, partner)["entities"] == [entity]
    other, = check("OtherVisit", file=script, data=CONDITIONAL_SCENES)["entities"]
    assert other["id"] == "scene:OtherVisit"
    # Deliberate investigation searches authored and saved identities, including
    # unplayed and Event-only names. An empty search defaults to recorded rows.
    for language in ("en", "zh-CN"):
        def investigate(term, **kwargs):
            return check(term, language, domain="investigate", **kwargs)

        default = investigate("")
        assert len(default["items"]) == 4 and all(row["status"] == "recorded" for row in default["items"])
        assert investigate("", offset=1, limit=2)["items"] == default["items"][1:3]
        assert not investigate("", offset=20)["items"]
        recorded, = investigate("访客 first", state="recorded")["items"]
        assert recorded["id"] == "investigate:GuestVisit" and not recorded["canStage"]
        assert not investigate("访客 first", state="notRecorded")["items"]
        authored, = investigate("旅人 dusk", state="notRecorded")["items"]
        assert authored["id"] == "investigate:WandererA" and not authored["editable"]
        assert investigate("Echo", state="unknown", file=script)["items"][0]["status"] == "unknown"
        assert investigate("Echo", state="ambiguous", workspace=history)["items"]
        assert not investigate("黄昏", file=chinese)["items"]
        assert investigate("明天", file=chinese, data=modified)["items"]
        assert investigate("黄昏")["items"]
        assert investigate("GuestVisit", file="Scripts/StoryResetData.lua")["sourceStatus"] == "missing"
        assert investigate("GuestVisit", file="Scripts/StoryResetData.lua", data=b"-- changed")["sourceStatus"] == "mismatch"
        assert investigate("AchillesTrueEnding01", state="notRecorded")["items"][0]["playbackKnown"]
        linked, = investigate("AchillesTrueEnding01 Zero", file="Scripts/z.lua", data=PLAYBACK_SCENES)["items"]
        assert linked["playbackKnown"] and linked["entityId"] is None
        assert not investigate("NotAPlayback Zero", file="Scripts/z.lua", data=PLAYBACK_SCENES)["items"]
        partial = investigate("GuestVisit", file=chinese, data=b"\xff")
        assert partial["sourceErrors"] and partial["sourceIdentity"] != default["sourceIdentity"]
        assert partial["items"][0]["status"] == "recorded"
        assert investigate("") == default
        # Discovery must preserve investigation status and reason without
        # exposing a second raw identity for the same saved path.
        def discover(term, state, **kwargs):
            return check(term, language, domain="discover", state=state, **kwargs)["items"]

        observed, = discover("GuestVisit", "observed")
        assert observed["id"] == recorded["id"] and observed["reasonCode"] == recorded["blockReasonCode"]
        assert not discover("访客 first", "editable")
        assert discover("访客 first", "readOnly") == [observed]
        assert discover("旅人 dusk", "absent")[0]["id"] == authored["id"]
        assert discover("Echo", "unknown", file=script)[0]["id"] == "investigate:WandererB"
        assert discover("Echo", "ambiguous", workspace=history)[0]["status"] == "ambiguous"
        assert discover("GuestVisit", "all", file="Scripts/StoryResetData.lua")[0]["reasonCode"] == "sourceUnavailable"
    # Same installed text, different save: only the scene definitions survive.
    check(workspace=history)
    check()
    (root / "story-scenes.json").write_text(json.dumps(cases))
    return expected


def check_rewards(root, answers, workspace):
    assert "progression" in answers["quests"]["domains"]
    assert answers["progress"] == answers["progress-pending"]
    page = workspace.query(domain="progression", language="en", limit=200)

    def compare_page(reply, source, page):
        for key in ("profile", "relativePath"):
            assert answers["quests"][key] == page.pop(key)
        assert answers[reply] == dict(page, baselineGeneration=answers[source]["baselineGeneration"])

    for language in ("en", "zh-CN"):
        for i, term in enumerate(["访客 first", "welcome 在这", "GuestVisit", "Encore", "Ignored", "GhostName", "Unrelated"]):
            expected = workspace.query(domain="entities", scope="story", language=language, search=term)
            assert expected["total"] == int(i < 4)
            compare_page(f"scene-{language}-{i}", "quests", expected)
    for key in ("scene-missing-text", "scene-missing-script", "scene-unverified"):
        assert answers[key]["total"] == 0
    assert answers["scene-name-text"] == answers["scene-en-2"]
    assert answers["scene-name-script"]["entities"][0]["id"] == "scene:GuestVisit"
    assert answers["scene-event-only"] == answers["scene-name-script"]
    assert answers["scene-restored"] == answers["scene-en-1"]
    assert "investigate" in answers["quests"]["domains"]
    assert answers["investigate-invalid"]["presentation"] == "hades2.saveEditor.error.invalidQuery"
    assert answers["scene-before"] == answers["scene-after"]
    compare_page("progress", "quests", page)
    for key, term, state, language in [
        ("objective-discovery", "UseSurfaceDoor", "observed", "en"),
        ("absent-quest", "QuestCatchFish", "absent", "zh-CN"),
    ]:
        rows = workspace.query(domain="discover", search=term, stateFilter=state, language=language)["items"]
        assert answers[key]["items"] == rows and rows
    identity = "questClaim:QuestHelpDora"
    rows = workspace.query(domain="quests", language="en", search="QuestHelpDora")["items"]
    assert answers["reward"]["items"] == rows
    story = workspace.query(domain="entities", scope="story", language="zh-CN", search="QuestUnlockMoros")
    assert answers["reward-search"]["entities"] == story["entities"]

    def claim(key):
        return next(r for r in answers[key]["items"] if r["id"] == identity)

    baseline = answers["quests"]["baselineGeneration"]
    direct = workspace.stage("quest:QuestHelpDora", "setEnum", "CashedOut", language="en")
    assert answers["direct"] == answers["no-grant"] == dict(direct, baselineGeneration=baseline)
    assert [e["id"] for e in direct["actions"][0]["effects"]] == ["linked:quest:QuestHelpDora"]
    assert answers["direct-reset"]["actions"] == []
    workspace.cancel()
    gains = dict(domain="resources", language="en", search="gains")
    check_reward_records(answers["reward-gains"], workspace, **gains)
    assert answers["reward-gains"] == answers["reward-gains-pending"] == answers["reward-gains-drift"]
    first = workspace.stage(identity, "set", True, language="en")
    for i, value in enumerate((103, 7)):
        detail = answers[f"reward-detail-{i}"]
        check_detail(detail, workspace, baseline)
        assert detail["typedValue"]["value"] == value
    assert answers["reward-stage"] == answers["reward-nested"] == answers["reward-retry"] == dict(first, baselineGeneration=baseline)
    for name in ("reward-stale", "reward-stale-apply", "reward-direct", "status-conflict",
                 "direct-conflict", "marker-conflict", "shared-table", "invalid-marker"):
        assert answers[name]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    assert claim("quoted-page")["rewardAmount"] == 77
    assert not claim("inline-page")["editable"]
    for action in ("-stale", "-apply"):
        assert answers["quoted" + action]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
        assert answers["inline" + action]["presentation"] == "hades2.saveEditor.error.typedLuaMutation"
    assert not claim("reward-denied")["editable"]
    # The token occurs only in QuestData.lua. Both localized pages must still
    # find the authored quests while their separate grant actions are blocked.
    for variant in ("drift", "missing", "incomplete"):
        for verb in ("stage", "review", "apply"):
            assert answers[f"{variant}-{verb}"]["presentation"] == "hades2.saveEditor.error.typedLuaMutation"
        # Resolve the synthetic declaration through the Python owner verifier.
        with patch.object(workspace._investigation, "reward_owner_hashes", None), patch(
            "games.hades2.config.supported_reference_path", return_value=root / f"{variant}.json"
        ):
            for language in ("en", "zh-CN"):
                expected = workspace.query(domain="entities", scope="story", search="BaseGrant", language=language)
                actual = answers[f"authored-{variant}-{language}"]
                assert actual["total"] == expected["total"] == 2
                assert actual["entities"] == expected["entities"]
                assert actual["nativeEvidenceUnavailable"] is expected["nativeEvidenceUnavailable"] is False
                grants = [row for e in actual["entities"] for row in e["items"] if row["domain"] == "questRewards"]
                assert len(grants) == 2 and all(not row["editable"] and not row["mutationKinds"] for row in grants)
    assert answers["reset-denied"]["presentation"] == "hades2.saveEditor.error.typedLuaMutation"
    assert answers["empty-denied"]["presentation"] == "hades2.saveEditor.error.evidenceUnavailable"
    for key, warning in (("authored-unverified", False), ("authored-undeclared", True)):
        assert answers[key]["entities"] == [] and answers[key]["nativeEvidenceUnavailable"] is warning
    batch = workspace.stage("questClaim:QuestUnlockMoros", "set", True, language="zh-CN")
    assert answers["reward-batch"] == dict(batch, baselineGeneration=baseline)
    status = workspace.stage("quest:QuestCatchFish", "setEnum", "Unlocked", language="en")
    assert answers["separate-status"] == dict(status, baselineGeneration=baseline)
    viewed = workspace.stage("questObservation:QuestsViewed:QuestCatchFish", "set", True, language="zh-CN")
    assert answers["viewed"] == dict(viewed, baselineGeneration=baseline)
    assert answers["reward-apply"]["verified"] and not answers["claimed-again"]["actions"]
    assert answers["reward-apply"]["continuousDraftEntryIds"] == [identity, "resource:GiftPoints"]
    assert not claim("claimed")["editable"]
    actual = Hades2SaveDocument.load(root / "granted.sav")
    workspace.apply()
    page = workspace.query(domain="progression", language="zh-CN", offset=1, limit=5)
    compare_page("progress-applied", "reward-apply", page)
    check_reward_records(answers["reward-gains-applied"], workspace, **gains)
    assert [r["value"] for r in answers["reward-gains-applied"]["items"]] == [108, 12]
    for i, params in enumerate([
        dict(language="en", search="reward"), dict(language="zh-CN", search="Lifetime Nectar"),
        dict(language="en", search="奖励", offset=1, limit=1), dict(language="en", search=""),
    ]):
        check_reward_records(answers[f"reward-entities-{i}"], workspace, domain="entities", scope="resources", **params)
    expected = Hades2SaveDocument.load(root / "saves/Profile10.sav")
    assert actual.header == expected.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(expected.lua_values)
    state = actual.lua_state["GameState"]
    assert state["Resources"]["GiftPoints"] == 2 + 3 + 5
    assert state["QuestStatus"]["QuestCatchFish"] == "Unlocked" and "QuestCatchFish" not in state["QuestsCompleted"]
    cashed = workspace.stage("quest:QuestCatchFish", "setEnum", "CashedOut", language="en")
    assert answers["direct-cashed"] == dict(cashed, baselineGeneration=answers["reward-apply"]["baselineGeneration"])
    unrecord = workspace.stage("quest:QuestHelpDora", "setEnum", "Unrecorded", language="en")
    assert answers["unrecord"] == dict(unrecord, baselineGeneration=answers["reward-apply"]["baselineGeneration"])
    workspace.apply()
    removed = Hades2SaveDocument.load(root / "removed.sav")
    assert _encode_luabins(removed.lua_values) == _encode_luabins(workspace.document.lua_values)
    final = removed.lua_state["GameState"]
    assert final["Resources"]["GiftPoints"] == 10
    assert final["QuestStatus"]["QuestCatchFish"] == "CashedOut" and final["QuestsCompleted"]["QuestCatchFish"]
    assert "QuestHelpDora" not in final["QuestStatus"] and "QuestHelpDora" not in final["QuestsCompleted"]
    assert answers["unrecorded"]["items"] == workspace.query(domain="quests", language="en", search="QuestHelpDora")["items"]


def check_arcana(root, answers, workspace):
    baseline = answers["unrecord-apply"]["baselineGeneration"]
    assert answers["arcana"]["items"] == workspace.query(domain="arcana", search="CardDraw", language="en")["items"]
    growth = workspace.query(domain="entities", scope="growth", language="en")["entities"]
    assert answers["growth"]["entities"] == growth

    def stage(key, card, value):
        review = workspace.stage("card:" + card, "set", value, language="en")
        assert answers[key] == dict(review, baselineGeneration=baseline)

    mixed = [
        ("card:HealthRegen:Level", "set", 3), ("card:CardDraw:Equipped", "set", True),
        ("quest:QuestUnlockMoros", "setEnum", "Unlocked"), ("gift:Hecate:GiftPoints", "set", 5),
    ]
    for i, batch in enumerate((mixed, reversed(mixed))):
        for args in batch:
            workspace.stage(*args, language="en")
        assert answers[f"mixed-{i}"] == dict(workspace.review(language="en"), baselineGeneration=baseline)
        workspace.cancel()

    stage("rank", "ChanneledCast:Level", 3)
    stage("auto", "CardDraw:Equipped", True)
    try:
        workspace.stage("card:MaxHealthPerRoom:Equipped", "set", True, language="en")
    except ValueError as conflict:
        assert answers["opposed"]["presentation"] == conflict.presentation
        assert answers["opposed"]["arguments"] == conflict.arguments
    else:
        raise AssertionError("One-to-three and all five costs cannot both be required")
    assert answers["cards-kept"] == dict(workspace.review(language="zh-CN"), baselineGeneration=baseline)
    stage("reassign", "ChanneledCast:Equipped", False)
    workspace.apply()
    actual = Hades2SaveDocument.load(root / "cards.sav")
    assert actual.header == workspace.document.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(workspace.document.lua_values)
    cards = actual.lua_state["GameState"]["MetaUpgradeState"]
    assert "Equipped" not in cards["ChanneledCast"] and cards["ChanneledCast"]["Level"] == 3
    assert cards["CardDraw"]["Equipped"] and cards["HealthRegen"]["Equipped"]
    assert answers["loadout"]["items"] == workspace.query(domain="arcana", language="en")["items"]


def check_equipment(root, answers, workspace):
    baseline = answers["cards-apply"]["baselineGeneration"]
    assert answers["equipment"]["items"] == workspace.query(domain="weapons", language="en")["items"]

    def stage(key, entry, value, operation="set"):
        result = workspace.stage(entry, operation, value, language="zh-CN")
        assert answers[key] == dict(result, baselineGeneration=baseline), key

    def apply(name):
        workspace.apply()
        actual = Hades2SaveDocument.load(root / name)
        assert actual.header == workspace.document.header
        assert _encode_luabins(actual.lua_values) == _encode_luabins(workspace.document.lua_values)
        return actual.lua_state["GameState"]

    stage("cat", "familiarSelected:CatFamiliar", True)
    try:
        workspace.stage("familiarSelected:FrogFamiliar", "set", True, language="zh-CN")
    except ValueError as conflict:
        assert answers["opposed-pet"]["presentation"] == conflict.presentation
        assert answers["opposed-pet"]["arguments"] == conflict.arguments
    else:
        raise AssertionError("Only one familiar may be selected")
    assert answers["pet-kept"] == dict(workspace.review(language="zh-CN"), baselineGeneration=baseline)
    stage("cat-cleared", "familiarSelected:CatFamiliar", False)
    stage("equip-0", "familiarUpgrade:CatUses", 3)
    stage("equip-1", "familiarSelection", "CatFamiliar", "setEnum")
    stage("equip-2", "tool:ToolShovel", 2)
    stage("equip-3", "aspectSelection:WeaponStaffSwing", "StaffClearCastAspect", "setEnum")
    stage("equip-4", "aspect:StaffClearCastAspect", 5)
    equipped = apply("equipped.sav")
    assert equipped["FamiliarUpgrades"]["CatUses3"] and equipped["WeaponsUnlocked"]["StaffClearCastAspect5"]
    assert answers["equipped"]["entities"] == workspace.query(domain="entities", scope="growth", language="zh-CN")["entities"]
    baseline = answers["gear-apply"]["baselineGeneration"]
    stage("retire-weapon", "weapon:WeaponStaffSwing", False)
    stage("retire-pet", "familiar:CatFamiliar", False)
    retired = apply("retired.sav")
    assert "EquippedFamiliar" not in retired and "WeaponStaffSwing" not in retired["LastWeaponUpgradeName"]
    assert "CatUses3" not in retired["FamiliarUpgrades"] and "StaffClearCastAspect5" not in retired["WeaponsUnlocked"]
    assert retired["WorldUpgradesAdded"]["CatUses3"] and retired["WorldUpgradesAdded"]["StaffClearCastAspect5"]

    # Re-select the malformed slot without coercing it to a name. Acquiring
    # the staff exposes a duplicate sibling marker, so the *next* revoke is
    # unavailable; this does not discard the accepted selector or rank.
    assert answers["bad-selector"]["presentation"] == answers["bad-revoke"]["presentation"] == "hades2.saveEditor.error.invalidMutation"
    assert answers["kept-staff"] == answers["raise-staff"]
    assert answers["repair-selector"]["actions"][-1]["before"] == 3
    assert answers["gear-repaired"]["continuousDraftEntryIds"] == ["aspect:StaffClearCastAspect", "tool:ToolPickaxe"]
    assert "aspectSelection:WeaponStaffSwing" not in {row["id"] for row in answers["after-repair"]["items"]}
    repaired = Hades2SaveDocument.load(root / "repaired.sav").lua_state["GameState"]
    assert repaired["LastWeaponUpgradeName"]["WeaponStaffSwing"] == "StaffClearCastAspect"
    assert repaired["LastWeaponUpgradeName"]["WeaponDagger"] == "DaggerBlockAspect"
    assert repaired["WeaponsUnlocked"]["StaffClearCastAspect4"]


# Python's upgrade validator sees the uninitialized cosmetics field when a
# second container edit sorts after game_version, regardless of click order.
UPGRADE_CONFLICTS = header_edits([
    ("save_flags", 1, 9), ("timestamp", 2, "9"), ("location", 3, "New"),
    ("meta_upgrade_level", 7, 9), ("hard_mode", 9, 9), ("map_name", 11, "New"), ("next_map_name", 12, "New"),
]) + [dict(entryId='save-container:["payload",2]:1', operation="set", value=4, language="en")]


def extra_edits():
    replacements = LuaTable(1, 4, [(1, "number"), (True, "boolean"), ("1", "text"), ("dup", 7), ("dup", None)])
    edits = [(1, typed_value(-0.0)), (2, typed_value(replacements)), (3, "Cafe\u0301"), (4, typed_value(None)),
             (5, typed_value("\udcfe\x00")), (6, typed_value(float("nan"))),
             (6, {"luaType": "number", "encoding": "ieee754", "value": "020000000000f07f"})]
    bad = [(1, False), (1, {"luaType": "number", "encoding": "nonfinite", "value": "bad"}),
           (1, {"luaType": "string", "encoding": "base64", "value": "MTI=="}),
           (2, dict(typed_value(replacements), arraySize=True)),
           (2, {"luaType": "table", "entries": [{"key": typed_value(float("nan")), "value": typed_value(1)}]})]
    return [dict(entryId=f'save-container:["payload",{i}]:{i-1}', operation="set", value=value, **params)
            for items, params in [(edits, {"language": "en"}), (bad, {"rejected": True})] for i, value in items] + [
        dict(entryId='save-container:["payload",2]:0', operation="set", value=3, rejected=True)]


def check_extras(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile18.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    generation = answers["extra-open"]["baselineGeneration"]
    ids = [f'save-container:["payload",{i}]:{i-1}' for i in range(1, 8)]
    draft_ids = [*ids, EXTRA_VECTOR, 'save-container:["header","notable_lua_data",2]:1']

    def review(key, expected):
        assert answers[key] == dict(expected, baselineGeneration=generation), key

    for position in ("key", "value"):
        key = "extra-wide-" + position
        pair = {"key": typed_value(2**64), "value": typed_value(2**64)}
        nested = {"luaType": "table", "entries": [{"key": typed_value("nested"),
                  "value": {"luaType": "table", "entries": [pair]}}]}
        editor.stage(ids[1], "set", nested)
        pair[position]["value"] += 1
        try:
            editor.stage(ids[1], "set", nested)
        except AdvancedMutationError as error:
            assert answers[key + "-bad"]["presentation"] == error.presentation
        else:
            raise AssertionError(position)
        review(key + "-kept", editor.review())
    editor.cancel()
    for i, edit in enumerate(extra_edits()):
        key = f"extra-edit-{i}"
        try:
            result = editor.stage(edit["entryId"], "set", edit["value"])
        except AdvancedMutationError as error:
            assert (answers[key]["code"], answers[key]["presentation"]) == (error.code, error.presentation)
        else:
            review(key, result)
    query = editor.query(domain="advanced", path=[{"saveContainer": "payload"}], language="en")
    for item in query["items"]:
        assert writable_advanced(item)
    assert answers["extra-query"]["items"] == query["items"]
    check_detail(answers["extra-detail"], editor, generation)
    review("extra-review", editor.review(language="zh-CN"))
    for key in ("extra-conflict", "extra-reverse"):
        assert answers[key]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    sibling = 'advanced:["GameState","RunHistory",8.0]:1'
    local = ["history:run:1:GameplayTime", 'advanced:["GameState","RunHistory",1,"GameplayTime"]:0', "playerStat:TotalTime"]
    for suffix, answer in (("", "extra-apply"), ("-compact", "extra-compact")):
        if suffix:
            generation = answers["extra-apply"]["baselineGeneration"]
            review("extra-last", editor.stage(ids[6], "unset"))
            check_detail(answers["extra-last-detail"], editor, generation)
            editor.cancel()
            review("extra-delete", editor.stage(ids[3], "unset"))
            review("extra-undo", editor.unstage(ids[3]))
            review("extra-redo", editor.stage(EXTRA_VECTOR, "removeMembership", {"key": typed_value(4)}))
            for i in (4, 7):
                check_detail(answers[f"extra-shift-{i}"], editor, generation)
            editor.stage(draft_ids[-1], "set", "Second")
        editor.stage(sibling, "set", typed_value("leaf" if suffix else table({})))
        result = editor.apply(draft_entry_ids=draft_ids + local + ['save-container:["payload",8]:new'])
        assert answers[answer]["continuousDraftEntryIds"] == result["continuousDraftEntryIds"]
        assert [entry for entry in result["continuousDraftEntryIds"] if entry in local] == (local[1:] if suffix else local)
        actual = Hades2SaveDocument.load(root / f"extras{suffix}.sav")
        assert actual.header == editor.document.header
        assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)

    editor = Hades2SaveWorkspace.open(service, source=dict(source, relativePath="Profile19.sav"), game_path=game)
    generation = answers["extra-limit-open"]["baselineGeneration"]
    review("extra-limit-exact", editor.stage(ids[0], "set", "B"))
    try:
        editor.stage(ids[0], "set", "BC")
    except AdvancedMutationError as error:
        assert answers["extra-limit-over"]["presentation"] == error.presentation
    else:
        raise AssertionError("oversized luabins")
    review("extra-limit-kept", editor.review())


def zero_cases():
    def set_field(entry, value):
        return dict(entryId=entry, operation="set", value=value, language="en")

    for path, semantic in [
        ('"TotalTime"]:2', "playerStat:TotalTime"),
        ('"ObjectivesCompleted","UseSurfaceDoor"]:0', "objective:UseSurfaceDoor"),
        ('"NPCInteractions","NPC_Hecate_01"]:0', "interaction:NPC_Hecate_01"),
        ('"RunHistory",1,"GameplayTime"]:0', "history:run:1:GameplayTime"),
    ]:
        pair = [set_field('advanced:["GameState",' + path, 77), set_field(semantic, 0)]
        for first, second in (pair, pair[::-1]):
            # Unlike a player statistic, a stored history -0 has a tagged
            # descriptor. Setting +0 here is not a no-op.
            if semantic.startswith("history:"):
                second = dict(second, rejected=True)
            yield [first, second]
    yield [set_field("objective:TimeChallengeValue", 0), set_field("history:gathering:fishing:FishingFails", 0)]


def main_edits():
    def change(tail, value, operation="set"):
        return dict(entryId='advanced:["GameState","AdvancedFixture",' + tail, operation=operation, value=value, language="en")

    return [
        change('"Members",true]:0', "Boolean key"), change('"Members",1.0]:1', "Numeric key"),
        change('"Members","1"]:2', None, "unset"), change(r'"Members","\udcff"]:3', typed_value("\udcfe")),
        change('"Nil"]:9', typed_value(True)), change('"Text"]:2', typed_value(None)),
        change('"NumericZero"]:5', typed_value(-0.0)), change('"Boolean"]:1', False),
        dict(entryId='advanced:["GameState","GameplayTime"]:1', operation="unset", value=None, language="en"),
    ]


def vector_cases():
    name = 'save-container:["header","notable_lua_data",1]:0'
    child = 'save-container:["payload",1,"Child"]:0'
    edits = []

    def put(key, value, *, reject=False):
        item = dict(verb="stage", entryId=key, operation="set", value=typed_value(value), language="en")
        if reject:
            item["rejected"] = True
        edits.append(item)

    # 255 luabins slots include the mandatory main root. Re-selecting
    # the original vector withdraws the pending replacement.
    put(EXTRA_VECTOR, table({i: i for i in range(1, 255)}))
    put(EXTRA_VECTOR, LuaTable(1, 0, [(1, table({"Child": "original"}))]))
    for parent, member, final in (
        (NAME_VECTOR, name, LuaTable(0, 4, [(2, "Cafe\u0301"), (3, ""), (4, "Café"), (1, "Café")])),
        (EXTRA_VECTOR, child, LuaTable(1, 2, [(3, "\udcff"), (1, table({"Child": "new"})), (2, None)])),
    ):
        put(member, "solo")
        put(parent, final, reject=True)
        edits.append(dict(verb="unstage", entryId=member, language="en"))
        put(parent, table({}))
        edits.append(dict(verb="unstage", entryId=parent, language="en"))
        put(parent, final)
        put(member, "overlap", reject=True)
        for bad in (table({0: "x"}), table({2: "gap"}), table({True: "boolean"}), table({1.5: "fraction"}),
                    LuaTable(2, 0, [(1, "a"), (1, "b")])):
            put(parent, bad, reject=True)
    put(NAME_VECTOR, table({1: False}), reject=True)
    put(NAME_VECTOR, table({1: "\udcff"}), reject=True)
    put(EXTRA_VECTOR, table({i: i for i in range(1, 256)}), reject=True)
    put('advanced:["GameState","AdvancedFixture","Text"]:2', "retained")
    return dict(edits=edits, drafts=[NAME_VECTOR, name, EXTRA_VECTOR, child,
        'save-container:["header","notable_lua_data",9]:new', 'save-container:["payload",9]:new', "playerStat:TotalTime"])


def check_vectors(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile8.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    generation = answers["mixed"]["baselineGeneration"]
    editor.stage("resource:TrashPoints", "set", 4)
    cases = vector_cases()

    def review(key, expected):
        assert answers[key] == dict(expected, baselineGeneration=generation), key

    for i, item in enumerate(cases["edits"]):
        key = f"vector-{i}"
        try:
            expected = (editor.unstage(item["entryId"]) if item["verb"] == "unstage"
                        else editor.stage(item["entryId"], "set", item["value"]))
        except AdvancedMutationError as error:
            assert item.get("rejected") and answers[key]["presentation"] == error.presentation, key
        else:
            review(key, expected)
    (root / "saves/Profile8.sav").write_bytes((root / "newer.sav").read_bytes())
    target = editor.set_target({"rootId": "main", "relativePath": "Profile5.sav"})
    selected = answers["vector-target"]
    assert selected["baselineGeneration"] == generation
    for key in ("source", "sourceSHA256", "target", "pendingCount"):
        assert selected[key] == target[key], key
    review("vector-review", editor.review(language="zh-CN"))
    query = editor.query(domain="advanced", path=[{"saveContainer": "payload"}], language="en")
    for row in query["items"]:
        assert writable_advanced(row)
    assert answers["vector-query"]["items"] == query["items"]
    for i in range(len(cases["drafts"]) - 1):
        check_detail(answers[f"vector-detail-{i}"], editor, generation)
    result = editor.apply(draft_entry_ids=cases["drafts"])
    assert answers["sibling-apply"]["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == ["playerStat:TotalTime"]
    check_detail(answers["vector-reopen"], editor, answers["sibling-apply"]["baselineGeneration"])
    assert answers["sibling-apply"]["relativePath"] == "Profile5.sav"
    check_detail(answers["vector-target-detail"], editor, answers["vector-open-target"]["baselineGeneration"])
    actual = Hades2SaveDocument.load(root / "mixed-edited.sav")
    assert actual.header == editor.document.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)
    assert actual.lua_state["GameState"]["Resources"]["TrashPoints"] == 4


def table_edits():
    parent = 'advanced:["GameState","RunHistory",1.0]:0'
    member = 'advanced:["GameState","RunHistory",1,"GameplayTime"]:0'
    counter = "history:run:1:GameplayTime"
    replacement = typed_value(LuaTable(2, 5, [
        ("GameplayTime", 7.5), (True, "flag"), (1, "number"), ("1", "text"),
        ("\udcff", None), ("dup", -0.0), ("dup", "\udcfe"),
    ]))

    def stage(identifier, value, *, reject=False, operation="set"):
        item = dict(verb="stage", entryId=identifier, operation=operation, value=value, language="en")
        if reject:
            item["rejected"] = True
        return item

    def undo(identifier):
        return dict(verb="unstage", entryId=identifier, language="en")

    return [
        stage(parent, replacement), stage(member, 11, reject=True), stage(counter, 11, reject=True),
        stage(parent, None, operation="unset"), stage(parent, typed_value("leaf")), undo(parent),
        stage(member, 8), stage(parent, replacement, reject=True), undo(member),
        stage(counter, 9), stage(parent, replacement, reject=True), undo(counter),
        stage(parent, typed_value(table({"GameplayTime": -0.0}))),
        stage('advanced:["GameState","AdvancedFixture","Empty"]:3', typed_value(table({}))),
        stage(parent, replacement),
    ]


def child_edits():
    def edit(path, value=None, *, operation="set", rejected=False, verb="stage"):
        result = dict(verb=verb, entryId='save-container:["payload",1' + path, language="en")
        if verb == "stage":
            result.update(operation=operation, value=value)
        if rejected:
            result["rejected"] = True
        return result

    child = ',1.0,"N"]:0'
    parent = ',1.0]:0'
    return [
        edit(child, 11), edit(',"1"]:1', operation="unset"), edit(',true]:2', 22),
        edit(r',"\udcff","bytes"]:0', typed_value("\udcfb")), edit(r',"Caf\u00e9"]:6', typed_value(0)),
        edit(r',"Cafe\u0301"]:7', operation="unset"), edit(',1,"N"]:0', 12, rejected=True),
        edit(parent, operation="unset", rejected=True), edit(']:0', operation="unset", rejected=True),
        edit(',"dup"]:4', 2, rejected=True), edit(',"dup","N"]:0', 3, rejected=True),
        edit(',true]:1', 4, rejected=True), edit(child, verb="unstage"),
        edit(parent, typed_value(False)), edit(child, 13, rejected=True), edit(parent, verb="unstage"),
        edit(child, 14),
        edit(']:0', {"key": typed_value("dup")}, operation="removeMembership", rejected=True),
        edit(']:0', {"key": typed_value("missing")}, operation="removeMembership", rejected=True),
        edit(']:0', {"key": typed_value("1")}, operation="removeMembership"),
        edit(']:0', {"key": typed_value(True)}, operation="removeMembership"),
        edit(',true]:2', 22),
        edit(r',"\udcff"]:3', {"key": typed_value("bytes")}, operation="removeMembership"),
        edit(r',"\udcff","bytes"]:0', typed_value("\udcfb")),
        dict(verb="stage", entryId='advanced:["GameState","AdvancedFixture","Members"]:10', language="en",
             operation="removeMembership", value={"key": typed_value("1")}),
    ]


def check_children(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile20.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    generation = answers["child-open"]["baselineGeneration"]
    for i, (slot, number) in enumerate(((2, 2**63), (2, 0.0), (3, -0.0), (2, float(2**64)))):
        prefix = f"child-key-{i}"
        query = editor.query(domain="advanced", path=[{"saveContainer": "payload"}, slot, number], language="en")
        assert answers[prefix]["items"] == query["items"]
        expected = editor.stage(query["items"][0]["id"], "set", 99)
        assert answers[f"{prefix}-set"] == dict(expected, baselineGeneration=generation)
        check_detail(answers[f"{prefix}-detail"], editor, generation)
        editor.cancel()
    for i, pair in enumerate(zero_cases()):
        for j, edit in enumerate(pair):
            actual = answers[f"zero-{i}-{j}"]
            try:
                expected = editor.stage(edit["entryId"], "set", edit["value"])
            except AdvancedMutationError as error:
                assert edit.get("rejected") and actual["presentation"] == error.presentation
            else:
                assert actual == dict(expected, baselineGeneration=generation), (i, j)
        editor.cancel()
    for raw_first in (False, True):
        prefix = "main-owner-" + str(raw_first).lower()
        pair = [('advanced:["GameState","GameplayTime"]:1', 77), ("playerStat:GameplayTime", 22)]
        for i, (entry, value) in enumerate(pair if raw_first else reversed(pair)):
            try:
                expected = editor.stage(entry, "set", value)
            except AdvancedMutationError as error:
                assert i == 1 and answers[prefix + "-failed"]["presentation"] == error.presentation
            else:
                assert i == 0 and answers[prefix] == dict(expected, baselineGeneration=generation)
        assert answers[prefix + "-kept"] == dict(editor.review(language="en"), baselineGeneration=generation)
        editor.cancel()
    editor.stage('advanced:["GameState","GameplayTime"]:1', "set", typed_value("raw"))
    noop = editor.stage("playerStat:GameplayTime", "set", 100)
    assert answers["main-type"] == answers["main-noop"] == dict(noop, baselineGeneration=generation)
    editor.cancel()
    main = main_edits()
    for i, action in enumerate(main):
        expected = editor.stage(action["entryId"], action["operation"], action["value"])
        assert answers[f"main-{i}"] == dict(expected, baselineGeneration=generation), i
        check_detail(answers[f"main-detail-{i}"], editor, generation)
    first = main[0]
    assert answers["main-undo"] == dict(editor.unstage(first["entryId"]), baselineGeneration=generation)
    assert answers["main-redo"] == dict(editor.stage(first["entryId"], "set", first["value"]), baselineGeneration=generation)
    query = editor.query(domain="advanced", path=["GameState", "AdvancedFixture", "Members"], language="en")
    assert answers["main-pinned"]["items"] == query["items"]

    def replay(prefix, edits):
        for i, edit in enumerate(edits):
            actual = answers[f"{prefix}-{i}"]
            try:
                if edit["verb"] == "unstage":
                    expected = editor.unstage(edit["entryId"])
                else:
                    expected = editor.stage(edit["entryId"], edit["operation"], edit["value"])
            except (AdvancedMutationError, AmbiguousLuaKeyError) as error:
                assert edit.get("rejected") and actual["code"] == "invalid_request"
                if isinstance(error, AdvancedMutationError):
                    assert actual["presentation"] == error.presentation
            else:
                assert actual == dict(expected, baselineGeneration=generation), i

    edits = child_edits()
    replay("child", edits)
    query = editor.query(domain="advanced", path=[{"saveContainer": "payload"}, 1], language="en")
    for row in query["items"]:
        if row["editable"]:
            assert writable_advanced(row)
    assert answers["child-query"]["items"] == query["items"]
    assert answers["child-review"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
    for i in range(4):
        check_detail(answers[f"child-detail-{i}"], editor, generation)
    drafts = [edit["entryId"] for edit in edits[:5] + main] + ["playerStat:TotalTime", "playerStat:GameplayTime"]
    replacements = table_edits()
    replay("replace", replacements)
    for i in (0, 1):
        check_detail(answers[f"replace-detail-{i}"], editor, generation)
    page = editor.query(domain="advanced", path=["GameState", "RunHistory"], language="en")
    for row in page["items"]:
        assert writable_advanced(row)
    assert answers["replace-pinned"]["items"] == page["items"]
    # Replacement retains the exact raw child ID and semantic path on
    # disk, but neither can inherit a text draft from the previous table.
    drafts.extend(item["entryId"] for item in replacements[:3])
    drafts.append(r'save-container:["payload",1,"\udcff","Future"]:new')
    result = editor.apply(draft_entry_ids=drafts)
    check_detail(answers["replace-reopen"], editor, answers["child-apply"]["baselineGeneration"])
    assert answers["child-apply"]["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == [drafts[0], drafts[3], *drafts[5:7], *drafts[9:13], "playerStat:TotalTime", drafts[-1]]
    actual = Hades2SaveDocument.load(root / "child.sav")
    assert actual.header == editor.document.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)


def check_notable(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile17.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    generation = answers["names-open"]["baselineGeneration"]
    ids = [f'save-container:["header","notable_lua_data",{i}]:{i-1}' for i in range(1, 6)]
    third = ids[2]
    editor.stage(third, "set", "Cafe\u0301")
    editor.stage(ids[1], "set", "")
    query = editor.query(domain="advanced", path=[{"saveContainer": "header"}, "notable_lua_data"], language="en")
    assert answers["names-query"]["items"] == query["items"]
    check_detail(answers["names-detail"], editor, generation)
    assert answers["names-kept"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
    for key in ("names-overlap", "names-reverse"):
        assert answers[key]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    editor.apply()
    assert (root / "renamed.sav").read_bytes() == (root / "saves/Profile17.sav").read_bytes()
    generation = answers["names-apply"]["baselineGeneration"]
    assert answers["names-remove"] == dict(editor.stage(third, "unset"), baselineGeneration=generation)
    assert answers["names-undo"] == dict(editor.unstage(third), baselineGeneration=generation)
    removed = editor.stage(NAME_VECTOR, "removeMembership", {"key": typed_value(3)})
    assert answers["names-member-kept"] == answers["names-again"] == dict(removed, baselineGeneration=generation)
    editor.stage("playerStat:GameplayTime", "set", 17)
    assert answers["names-format"] == dict(editor.stage(VERSION_ID, "set", 17), baselineGeneration=generation)
    for key in (3, 5):
        check_detail(answers[f"names-shifted-{key}"], editor, generation)
    flags = 'save-container:["header","save_flags"]:1'
    result = editor.apply(draft_entry_ids=[*ids[1:], flags, NAME_VECTOR, 'save-container:["header","notable_lua_data",6]:new'])
    assert answers["names-compact"]["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == [ids[1], flags]
    actual = Hades2SaveDocument.load(root / "compact.sav")
    assert actual.header == editor.document.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)


def append_cases():
    def add(parent, i, value, *, reject=False):
        case = dict(verb="stage", entryId=parent, operation="addMembership",
                    value=dict(key=typed_value(i), value=typed_value(value)), language="en")
        if reject:
            case["rejected"] = True
        return case

    for parent, prefix in ((NAME_VECTOR, 'save-container:["header","notable_lua_data",'),
                           (EXTRA_VECTOR, 'save-container:["payload",')):
        child = prefix + "9]:new"
        yield add(parent, 8, "existing", reject=True)
        yield add(parent, 10, "gap", reject=True)
        yield add(parent, 9, "九" if parent == NAME_VECTOR else None)
        yield dict(verb="detail", entryId=child, language="en")
        yield dict(verb="stage", entryId=child, operation="set", language="en",
                   value=typed_value("revised" if parent == NAME_VECTOR else "\udcff"))
        yield dict(verb="unstage", entryId=child, language="en")
        yield add(parent, 9, "九" if parent == NAME_VECTOR else None)
        yield add(parent, 10, "ten" if parent == NAME_VECTOR else table({"value": True}))
        yield dict(verb="detail", entryId=parent, language="en")
        yield dict(verb="stage", entryId=parent, operation="set", language="en", value=typed_value(table({})), rejected=True)
        yield dict(verb="stage", entryId=parent, operation="removeMembership", value={"key": typed_value(1)},
                   language="en", rejected=True)
    yield add(NAME_VECTOR, 11, False, reject=True)
    yield add(EXTRA_VECTOR, 255, True, reject=True)
    main = 'advanced:["GameState","AdvancedFixture","Members"]:10'
    extra = 'save-container:["payload",8]:7'
    for parent, prefix in ((main, 'advanced:["GameState","AdvancedFixture","Members",'),
                           (extra, 'save-container:["payload",8,')):
        yield add(parent, "1", "exists", reject=True)
        # Foundation accepts extra padding, aliasing the existing "1"
        # or the valid binary key added below. Reject both before staging.
        yield dict(verb="stage", entryId=parent, operation="removeMembership", language="en", rejected=True,
                   value={"key": {"luaType": "string", "encoding": "base64", "value": "MQ==="}})
        malformed = add(parent, "\udcfe", 42, reject=True)
        malformed["value"]["key"]["value"] += "="
        yield malformed
        yield dict(verb="stage", entryId=parent, operation="removeMembership", language="en",
                   value={"key": {"luaType": "string", "encoding": "base64", "value": "MQ=="}})
        yield dict(verb="unstage", entryId=prefix + ('"1"]:2' if parent == main else '"1"]:0'), language="en")
        yield add(parent, False, None)
        yield dict(verb="stage", entryId=parent, operation="removeMembership", value={"key": typed_value(False)},
                   language="en", rejected=True)
        yield add(parent, 10, "ten")
        yield add(parent, 2, table({"nested": True}))
        for key in ("\udcfe", "x\udcfe", "\U000100fe\udc80", "\\udcfe"):
            yield add(parent, key, 42)
        yield dict(verb="detail", entryId=prefix + r'"\udcfe"]:new', language="en")
        yield add(parent, "Café", "\udcff")
        yield add(parent, "Cafe\u0301", "distinct")
        yield add(parent, float("inf"), -0.0)
        child = prefix + "false]:new"
        yield dict(verb="detail", entryId=child, language="en")
        yield dict(verb="stage", entryId=child, operation="set", value=typed_value("edited"), language="en")
        yield dict(verb="unstage", entryId=child, language="en")
        if parent == extra:
            yield add(parent, 0, 43)
        else:
            yield add(parent, False, None)
        yield dict(verb="stage", entryId=parent, operation="unset", value=None, language="en", rejected=True)
        yield dict(verb="detail", entryId=parent, language="en")


def check_appends(root, service, game, answers):
    key = {"rootId": "main", "relativePath": "Profile21.sav"}
    editor = Hades2SaveWorkspace.open(service, source=key, target=key, game_path=game)
    generation = answers["append-open"]["baselineGeneration"]
    for i, case in enumerate(append_cases()):
        actual = answers[f"append-{i}"]
        if case["verb"] == "detail":
            check_detail(actual, editor, generation)
            continue
        try:
            expected = (editor.unstage(case["entryId"]) if case["verb"] == "unstage"
                        else editor.stage(case["entryId"], case["operation"], case["value"]))
        except AdvancedMutationError as error:
            assert case.get("rejected") and actual["presentation"] == error.presentation, i
        else:
            assert actual == dict(expected, baselineGeneration=generation), i
    assert answers["append-kept"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
    drafts = [NAME_VECTOR, EXTRA_VECTOR, 'save-container:["header","notable_lua_data",1]:0',
              'save-container:["payload",1]:0', 'save-container:["header","notable_lua_data",9]:new',
              'save-container:["payload",10]:new']
    aliases = [f'save-container:["payload",{pair}]:new' for pair in ("8,2.0", "8.0,2", "8.0,2.0", "8,-0.0", "8,0.0", "8,3", "8,false")]
    result = editor.apply(draft_entry_ids=drafts + aliases)
    assert answers["append-apply"]["verified"] and answers["append-apply"]["baselineGeneration"] != generation
    assert answers["append-apply"]["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == drafts[:4] + aliases[-2:]
    for i, path in enumerate((["GameState", "AdvancedFixture", "Members"], [{"saveContainer": "payload"}, 8])):
        expected = editor.query(domain="advanced", path=path, language="en")
        assert answers[f"append-reopen-{i}"]["items"] == expected["items"], i
    actual = Hades2SaveDocument.load(root / "append.sav")
    assert actual.header == editor.document.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)


MAIN_ROOT = 'save-container:["main"]:2'


def root_cases():
    add = dict(verb="stage", entryId=MAIN_ROOT, operation="addMembership", language="en",
               value={"key": typed_value("Add"), "value": typed_value(None)})
    child = 'advanced:["Add"]:new'
    yield add
    yield dict(verb="detail", entryId=child, language="en")
    yield dict(verb="unstage", entryId=child, language="en")
    yield add
    yield dict(verb="stage", entryId=child, operation="set", value=typed_value(table({"future": "\udcff"})), language="en")
    yield dict(verb="stage", entryId=MAIN_ROOT, operation="removeMembership", value={"key": typed_value("Delete")}, language="en")
    yield dict(verb="stage", entryId="playerStat:GameplayTime", operation="set", value=24, language="en")
    yield dict(verb="detail", entryId=MAIN_ROOT, language="en")


def check_root(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile23.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    generation = answers["root-open"]["baselineGeneration"]
    for i, case in enumerate(root_cases()):
        actual = answers[f"root-{i}"]
        if case["verb"] == "detail":
            check_detail(actual, editor, generation)
            continue
        expected = (editor.unstage(case["entryId"]) if case["verb"] == "unstage"
                    else editor.stage(case["entryId"], case["operation"], case["value"]))
        assert actual == dict(expected, baselineGeneration=generation), i
    assert answers["root-kept"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
    drafts = [MAIN_ROOT, SAVE_FLAGS, 'save-container:["payload",1]:0', "playerStat:TotalTime", 'advanced:["Add"]:new',
              'advanced:["Keep"]:3', 'advanced:["Keep","fixed"]:0']
    result = editor.apply(draft_entry_ids=drafts)
    applied = answers["root-apply"]
    assert applied["verified"] and applied["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == drafts[:4] + drafts[-1:]
    check_detail(answers["root-read"], editor, applied["baselineGeneration"])
    actual = Hades2SaveDocument.load(root / "root.sav")
    assert actual.header == editor.document.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)


WHOLE_HEADER = 'save-container:["header"]:0'
SAVE_FLAGS = 'save-container:["header","save_flags"]:1'


def header_cases(version):
    document_ = Hades2SaveDocument.from_bytes(document(22, "whole"))
    header = document_.header
    header.game_version, header.cosmetics_points = version, (2**32 - 1 if version == 18 else None)
    header.timestamp, header.location = 2**64 - 1, f"地图 {version}"
    header.notable_lua_data = ("Café", "Cafe\u0301", "", "Café")
    items = dict(reversed(_view(document_)["header"].entries()))

    def put(values, reject=False):
        result = dict(verb="stage", entryId=WHOLE_HEADER, operation="set", value=typed_value(table(values)), language="en")
        if reject:
            result["rejected"] = True
        return result

    flag = dict(verb="stage", entryId=SAVE_FLAGS, operation="set", value=77, language="en")
    yield flag
    yield put(items, reject=True)
    yield dict(verb="unstage", entryId=SAVE_FLAGS, language="en")
    yield put(items)
    yield dict(verb="detail", entryId=WHOLE_HEADER, language="en")
    yield dict(verb="unstage", entryId=WHOLE_HEADER, language="en")
    yield put(items)
    yield dict(flag, rejected=True)
    for bad in (dict(items, extra=1), dict(items, timestamp=str(2**64)), dict(items, easy_mode=256),
                dict(items, location="\udcff"), dict(items, notable_lua_data=table({2: "gap"})),
                {k: v for k, v in items.items() if k != "map_name"},
                dict(items, cosmetics_points=0) if version == 17 else {k: v for k, v in items.items() if k != "cosmetics_points"}):
        yield put(bad, reject=True)
    if version == 18:
        yield dict(verb="stage", entryId="playerStat:GameplayTime", operation="set", value=12, language="en")
        yield dict(verb="stage", entryId='save-container:["payload",1]:0', operation="set", value=typed_value(None), language="en")


def check_headers(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile22.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    generation = answers["whole-open"]["baselineGeneration"]
    for version in (17, 18):
        prefix = f"whole-{version}"
        for i, case in enumerate(header_cases(version)):
            actual = answers[f"{prefix}-{i}"]
            if case["verb"] == "detail":
                check_detail(actual, editor, generation)
                continue
            try:
                expected = (editor.unstage(case["entryId"]) if case["verb"] == "unstage"
                            else editor.stage(case["entryId"], case["operation"], case["value"]))
            except AdvancedMutationError as error:
                assert case.get("rejected") and actual["presentation"] == error.presentation, (prefix, i)
            else:
                assert actual == dict(expected, baselineGeneration=generation), (prefix, i)
        assert answers[prefix + "-review"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
        drafts = [WHOLE_HEADER, SAVE_FLAGS, 'save-container:["header","notable_lua_data",1]:0',
                  EXTRA_VECTOR, 'save-container:["payload",1]:0', "playerStat:TotalTime"]
        result = editor.apply(draft_entry_ids=drafts)
        applied = answers[prefix + "-apply"]
        assert applied["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == drafts[3:]
        assert applied["verified"] and generation != applied["baselineGeneration"]
        generation = applied["baselineGeneration"]
        check_detail(answers[prefix + "-reopened"], editor, generation)
        installed = root / (prefix + ".sav")
        if version == 17:
            assert installed.read_bytes() == (root / "saves/Profile22.sav").read_bytes()
        actual = Hades2SaveDocument.load(installed)
        assert actual.header == editor.document.header
        assert _encode_luabins(actual.lua_values) == _encode_luabins(editor.document.lua_values)


def check_layout(root, service, game, answers):
    source = {"rootId": "main", "relativePath": "Profile16.sav"}
    editor = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    cosmetics = 'save-container:["header","cosmetics_points"]:8'
    flags = 'save-container:["header","save_flags"]:1'
    generation = answers["layout-open"]["baselineGeneration"]

    def rejected(key, name, value):
        try:
            editor.stage(name, "set", value)
        except AdvancedMutationError as error:
            assert (answers[key]["code"], answers[key]["presentation"]) == (error.code, error.presentation)
        else:
            raise AssertionError(name)

    for version in (16, 19):
        rejected(f"format-bad-{version}", VERSION_ID, version)
    editor.stage(cosmetics, "set", 42)
    rejected("format-conflict", VERSION_ID, 17)
    assert answers["format-kept"] == dict(editor.review(language="en"), baselineGeneration=generation)
    editor.unstage(cosmetics)
    for version in (17, 18):
        prefix = f"layout-{version}"
        mode = f'save-container:["header","easy_mode"]:{9 if version == 17 else 8}'
        map_id = f'save-container:["header","map_name"]:{12 if version == 17 else 11}'
        if version == 18:
            for i, other in enumerate(UPGRADE_CONFLICTS):
                change = (VERSION_ID, version)
                second = (other["entryId"], other["value"])
                for j, (first, last) in enumerate(((change, second), (second, change))):
                    editor.stage(first[0], "set", first[1])
                    rejected(f"upgrade-{i}-{j}-invalid", *last)
                    assert answers[f"upgrade-{i}-{j}-kept"] == dict(editor.review(), baselineGeneration=generation)
                    editor.cancel()
        editor.stage(mode, "set", version)
        receipt = editor.stage(VERSION_ID, "set", version)
        assert answers[prefix + "-version"] == dict(receipt, baselineGeneration=generation)
        if version == 17:
            rejected("format-reverse-conflict", cosmetics, 42)
            check_detail(answers["format-missing"], editor, generation)
            editor.stage(map_id, "set", prefix)
        assert answers[prefix + "-review"] == dict(editor.review(language="zh-CN"), baselineGeneration=generation)
        check_detail(answers[prefix + "-detail"], editor, generation)
        query = editor.query(domain="advanced", language="en", path=[{"saveContainer": "header"}], search="cosmetics")
        assert answers[prefix + "-query"]["items"] == query["items"]
        assert answers[prefix + "-undo"] == dict(editor.unstage(VERSION_ID), baselineGeneration=generation)
        receipt = editor.stage(VERSION_ID, "set", version)
        assert answers[prefix + "-redo"] == dict(receipt, baselineGeneration=generation)
        assert answers[prefix + "-interrupted"]["code"] == "restore_failed"
        assert answers[prefix + "-retained"] == answers[prefix + "-redo"]
        assert answers[prefix + "-retained-detail"] == answers[prefix + "-detail"]
        result = editor.apply(draft_entry_ids=[VERSION_ID, mode, map_id, flags, cosmetics])
        applied = answers[prefix + "-apply"]
        assert applied["hot"] and applied["verified"] and not applied["runtimeReloaded"]
        assert applied["baselineGeneration"] != generation
        assert applied["continuousDraftEntryIds"] == result["continuousDraftEntryIds"] == [VERSION_ID, flags]
        generation = applied["baselineGeneration"]
        assert (root / (prefix + ".sav")).read_bytes() == (root / "saves/Profile16.sav").read_bytes()


def exercise(root):
    saves = root / "saves"
    saves.mkdir()
    manifest = json.loads((root / "module.json").read_bytes())
    target = manifest["targetApplication"]
    name = target["processName"]
    game = root / "Library/Application Support/Steam/steamapps/common" / name / (name + ".app")
    for bundle in (game, root / "Running.app"):
        executable = bundle / "Contents/MacOS" / name
        executable.parent.mkdir(parents=True)
        executable.touch()
        (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": name, "CFBundleIdentifier": target["bundleIdentifier"],
        }))
    selected = root / "Running.app/Contents/Resources/Content/Game/Text/en/HelpText.sjson"
    selected.parent.mkdir(parents=True)
    selected.write_text('Id="MetaCurrency" DisplayName="Running copy"')
    for language, name in [("en", "Ashes"), ("zh-CN", "灰烬")]:
        location = game / "Contents/Resources/Content/Game/Text" / language
        location.mkdir(parents=True)
        boon = "Moonlight" if language == "en" else "月辉"
        point = "Nectar" if language == "en" else "琼浆"
        (location / "HelpText.sjson").write_text(
            f'{{ Id = "GiftPoints" DisplayName = "{point}" }}\n'
            f'{{ Id = "MetaCurrency" DisplayName = "{name}" }}\n{{ Id = "KnownBoon" DisplayName = "{boon}" }}')
    investigation = reward_sources(root, game)
    quests = Hades2SaveDocument.from_bytes(document(10, "quests"))
    quests.lua_state["GameState"]["GiftRecord"]["Hecate"] = table({"GiftPoints": 3})
    quests.lua_state["GameState"]["LifetimeResourcesGained"] = table({"GiftPoints": 100})
    quests.lua_state["CurrentRun"]["ResourcesGained"] = table({"GiftPoints": 4})
    quests.lua_state["GameState"]["ObjectivesCompleted"] = table({"UseSurfaceDoor": 0, "FutureObjective": "A"})
    quests.lua_state["GameState"]["TextLinesRecord"] = table({"GuestVisit": True, "InnerVoice": True, "OtherVisit": True})
    quests.lua_state["GameState"]["TextLinesRecord"]["WandererZ"] = True
    quests.lua_state["GameState"]["TextLinesChoiceRecord"] = table({"GuestVisit": "Yes", "WandererZ": "Late"})
    quests.lua_state["GameState"]["SpeechRecord"] = LuaTable(0, 7, [
        ("/VO/Shared", 3), ("/VO/Zero", 0), ("/VO/Flag", False), ("/VO/Twin", 1),
        ("/VO/Twin", 2), ("/VO/Bad", "wrong type"), ("/VO/Alternative", 4)])
    (saves / "Profile10.sav").write_bytes(quests.to_bytes())
    fields = Hades2SaveDocument.from_bytes(quests.to_bytes())
    fields.lua_state["CurrentRun"]["Hero"] = table({"Health": 99, "Traits": table({})})
    fields.lua_state["GameState"]["MaxMetaUpgradeCostCache"] = 10
    fields.lua_state["GameState"]["GiftResourceRecord"]["GiftPoints"] = 3
    fields.lua_state["GameState"]["WorldUpgradesAdded"]["ToolShovel"] = True
    (saves / "Profile25.sav").write_bytes(fields.to_bytes())
    for number in range(1, 4):
        (saves / f"Profile{number}.sav").write_bytes(document(10 * number, f"owner-{number}"))
    # The edited people sort after a full 200-row page. GiftPoints has a
    # stored total; FutureGift must reconstruct the untouched contributor too.
    gifts = Hades2SaveDocument.load(saves / "Profile2.sav")
    people = {f"A{i}": table({"Other": 1}) for i in range(201)}
    people["Hecate"] = LuaTable(1, 4, [(1, "GiftPoints"), ("GiftPoints", 7), ("FutureGift", 2),
                                         ("Broken", 1), ("Broken", 2)])
    people["Odysseus"] = table({"GiftPoints": 3, "FutureGift": 1})
    gifts.lua_state["GameState"]["GiftRecord"] = table(people)
    gifts.lua_state["GameState"]["GiftResourceRecord"] = table({"GiftPoints": 3, "Other": 201})
    gifts.lua_values.extend([12.5, "\udcfe", table({"Child": "before"})])
    (saves / "Profile2.sav").write_bytes(gifts.to_bytes())
    gifts.lua_state["GameState"]["LifetimeResourcesGained"] = LuaTable(0, 6, [
        (True, 1), ("Café", 2), ("Cafe\u0301", 3), ("Duplicate", 4), ("Duplicate", 5), ("Binary\udcff", 6)])
    (saves / "Profile14.sav").write_bytes(gifts.to_bytes())
    duplicate = Hades2SaveDocument.from_bytes(document(40, "owner-4"))
    # A direct status can share this malformed root with a gift if its
    # completion owner exists. A payout would add the last-resource field.
    duplicate.lua_state["GameState"]["QuestsCompleted"] = table({})
    duplicate.lua_state["GameState"]["GiftRecord"]["Hecate"] = table({"GiftPoints": 3})
    duplicate.lua_state["GameState"]["MetaUpgradeState"]["ChanneledCast"]["AdjacencyBonuses"] = LuaTable(
        0, 2, [("CustomMultiplier", 2), ("CustomMultiplier", 3)])
    fields = list(duplicate.lua_state["GameState"].entries()) + [("GameplayTime", 55.5)]
    duplicate.lua_state["GameState"] = LuaTable(0, len(fields), fields)
    (saves / "Profile4.sav").write_bytes(duplicate.to_bytes())
    damaged = Hades2SaveDocument.from_bytes(document(110, "damaged selector and sibling marker"))
    damaged.lua_state["GameState"]["LastWeaponUpgradeName"]["WeaponDagger"] = 3
    damaged.lua_state["GameState"]["WorldUpgradesAdded"] = LuaTable(
        0, 2, [("StaffRaiseDeadAspect", True), ("StaffRaiseDeadAspect", False)])
    (saves / "Profile11.sav").write_bytes(damaged.to_bytes())
    social = Hades2SaveDocument.from_bytes(document(120, "social"))
    social.lua_state["GameState"]["NPCInteractions"] = table({"NPC_Hecate_01": 1, "NPC_HorseAndChariot_01": 3, "Future": 8})
    social.lua_state["GameState"]["GiftRecord"]["Hecate"] = table({"GiftPoints": 3})
    for name in ("Café", "Cafe\u0301"):
        social.lua_state["GameState"]["GiftRecord"][name] = table({"GiftPoints": 2})
    state = social.lua_state["GameState"]
    state["Flags"] = table({"HasPinnedAnyBoon": True, "UnknownFlag": False, "SeenUnityBoons": 1})
    state["TextLinesRecord"] = LuaTable(0, 6, [("Café", True), ("Cafe\u0301", False), ("NPC's\tline", True),
                                                  ("NPC's\tline", False), (True, False), (1, True)])
    state["TextLinesChoiceRecord"] = table({"Café": "  A  ", "Cafe\u0301": "B", "Hidden": "\udcff\x00",
                                             "不可见\udcff": "text", "": -0.0})
    (saves / "Profile12.sav").write_bytes(social.to_bytes())
    # With an existing layout, only the two missing derived cost caches
    # would change the duplicated owner's key sequence during finalization.
    deck = Hades2SaveDocument.from_bytes(document(130, "duplicate root"))
    state = deck.lua_state["GameState"]
    state["GiftRecord"]["Hecate"] = table({"GiftPoints": 7})
    state["MetaUpgradeState"] = table({name: table({"Unlocked": True, "Level": 1}) for name in CARDS})
    state["MetaUpgradeCardLayout"] = table({i: table(dict(enumerate(row, 1))) for i, row in enumerate(LAYOUT, 1)})
    state["MetaUpgradeLimitLevel"] = state["MetaUpgradeMaxLevelCountCache"] = 0
    state["MetaUpgradeUnlockedCountCache"] = len(CARDS)
    state["Flags"] = LuaTable(0, 3, [("", True), ("HasPinnedAnyBoon", True), ("", False)])
    fields = [*state.entries(), ("Duplicate", 1), ("Duplicate", 2)]
    deck.lua_state["GameState"] = LuaTable(0, len(fields), fields)
    (saves / "Profile13.sav").write_bytes(deck.to_bytes())
    (saves / "Profile5.sav").write_bytes(b"corrupt but a replaceable target")
    (saves / "Profile5_Temp.sav").write_bytes(document(5, "untouched recovery"))
    (saves / "Profile5.v.sav").write_bytes(b"untouched marker")
    (saves / "Profile4.v.sav").write_bytes(b"marker")
    (saves / "Profile6_Future.sav").write_bytes(document(60, "variant"))
    (saves / "activeProfile").write_bytes(b"SGB1\x08\0\0\0Profile2")
    empty = Hades2SaveDocument.from_bytes(document(70, "missing owner"))
    del empty.lua_state["GameState"]["Resources"]
    (saves / "Profile7.sav").write_bytes(empty.to_bytes())
    mixed = Hades2SaveDocument.from_bytes(document(80, "mixed owner"))
    mixed.lua_state["GameState"]["Resources"] = LuaTable(0, 6, [
        ("MetaCurrency", 3), ("MetaCurrency", 4), ("GiftPoints", "later schema"), ("Future", "\udcff"),
        ("TrashPoints", 1), ("Money", 100),
    ])
    mixed.lua_values.append(table({"Child": "original"}))
    (saves / "Profile8.sav").write_bytes(mixed.to_bytes())
    (root / "vectors.json").write_text(json.dumps(vector_cases()))
    records = Hades2SaveDocument.from_bytes(document(90, "history"))
    state = records.lua_state["GameState"]
    state["RunHistory"] = table({8: table({"RunResult": 999}), 1: table({
        "GameplayTime": 0.5, "RunResult": 2, "EndingRoomName": "Room_A",
        "TraitCache": table({"FutureTrait": 1, "KnownBoon": 2, "Café": 1, "Cafe\u0301": 2})})})
    state["FishCaught"] = False
    state["ExorcisedNames"] = table({"KnownBoon": True})
    state["LifetimeTraitStats"] = table({"KnownBoon": LuaTable(0, 3, [
        ("UseCount", 5), ("UseCount", 7), ("ClearCount", 1)])})
    state["ObjectivesCompleted"] = LuaTable(1, 2, [("UseSurfaceDoor", 3), ("FutureObjective", 4), ("\u0301foo", 2)])
    state["QuestStatus"] = LuaTable(0, 3, [
        ("QuestHelpDora", "Complete"), ("QuestHelpDora", "Unlocked"), ("QuestUnlockMoros", "Unlocked")])
    state["QuestsCompleted"] = False
    state["RawProbe"] = LuaTable(0, 6, [
        ("Twin", table({"RawNeedle": 1})), ("Twin", table({"RawNeedle": 2})),
        ("DuoRaw", 1), ("DuoRaw", 2), ("独立", "Straße"),
        ("KeyStraße\udcff键尾", "ValStraße\udcfe值尾"),
    ])
    records.header.timestamp = 2**64 - 1
    records.lua_values.append(LuaTable(1, 8, [
        (1.0, table({"number": 3})), (True, table({"boolean": 4})), ("\udcff", table({"bytes": "\udcfb"})),
        ("dup", table({"first": True})), ("dup", table({"second": True})),
        (2.0**53, 1), (2.0**53 + 2, 2), (-9_999_999_999_999_998.0, 3), (1e16, 4),
    ]))
    edits = header_edits(HEADER_EDITS)
    invalid_headers = header_edits(INVALID_HEADERS)
    (root / "header.json").write_text(json.dumps(edits))
    (root / "upgrade.json").write_text(json.dumps(UPGRADE_CONFLICTS))
    (root / "invalid-headers.json").write_text(json.dumps(invalid_headers, ensure_ascii=False))
    legacy = Hades2SaveDocument.from_bytes(records.to_bytes())
    legacy.lua_values.append(1)
    legacy.header.game_version, legacy.header.cosmetics_points, legacy.header.map_name = 17, None, "Café"
    (saves / "Profile15.sav").write_bytes(legacy.to_bytes())
    legacy.header.game_version, legacy.header.cosmetics_points = 18, 5
    (saves / "Profile16.sav").write_bytes(legacy.to_bytes())
    (saves / "Profile16_Temp.sav").write_bytes(document(16, "untouched recovery"))
    (saves / "Profile16.v.sav").write_bytes(b"untouched marker")
    (saves / "saveinfo").write_bytes(b"untouched metadata")
    names = Hades2SaveDocument.from_bytes(document(17, "notable"))
    names.header.notable_lua_data = ("GameState", "Café", "Café", "Cafe\u0301", "CurrentRun")
    names.lua_values.extend([None, "\udcff"])
    (saves / "Profile17.sav").write_bytes(names.to_bytes())
    extras = Hades2SaveDocument.from_bytes(document(18, "payload"))
    extras.lua_state["GameState"]["RunHistory"] = table({1: table({"GameplayTime": 0.5}), 8: table({"RunResult": 999})})
    extras.lua_values.extend([0, None, "Café", "\udcff", table({"Original": True}), float("nan"),
                              LuaTable(0, 2, [("\udcfe", None), ("\udcfe", True)])])
    (saves / "Profile18.sav").write_bytes(extras.to_bytes())
    full = Hades2SaveDocument.from_bytes(document(19, "limit"))
    full.lua_values.extend(["A", ""])
    full.lua_values[-1] = "x" * (_MAX_DECOMPRESSED_BYTES - len(_encode_luabins(full.lua_values)))
    (saves / "Profile19.sav").write_bytes(full.to_bytes())
    nested = Hades2SaveDocument.from_bytes(document(20, "children"))
    counters = nested.lua_state["GameState"]
    counters["TotalTime"] = -0.0
    counters["ObjectivesCompleted"]["UseSurfaceDoor"] = 0
    counters["NPCInteractions"]["NPC_Hecate_01"] = 0
    counters["RunHistory"] = table({1: table({"GameplayTime": -0.0})})
    (root / "zeros.json").write_text(json.dumps(list(zero_cases())))
    nested.lua_values.append(LuaTable(2, 6, [
        (1, table({"N": 1})), ("1", 3), (True, 2), ("\udcff", table({"bytes": "\udcfe"})),
        ("dup", table({"N": 1})), ("dup", table({"N": 2})), ("Café", None), ("Cafe\u0301", 7),
    ]))
    nested.lua_values.extend([
        LuaTable(0, 3, [(key, table({"N": 3})) for key in (2**63, 2**64, -0.0)]),
        table({0.0: table({"N": 4})}),
    ])
    (saves / "Profile20.sav").write_bytes(nested.to_bytes())
    appending = Hades2SaveDocument.from_bytes(document(21, "append"))
    appending.header.notable_lua_data = tuple(str(i) for i in range(1, 9))
    appending.lua_values.extend(range(1, 8))
    appending.lua_values.append(table({"1": "text", True: "boolean"}))
    (saves / "Profile21.sav").write_bytes(appending.to_bytes())
    whole = Hades2SaveDocument.from_bytes(document(22, "whole"))
    whole.lua_values.extend([12.5, "\udcfe", -0.0])
    (saves / "Profile22.sav").write_bytes(whole.to_bytes())
    for version in (17, 18):
        (root / f"whole-{version}.json").write_text(json.dumps(list(header_cases(version))))
    roots = Hades2SaveDocument.from_bytes(document(23, "root"))
    roots.lua_state["Delete"] = "old"
    roots.lua_state["Keep"] = table({"fixed": 42})
    roots.lua_values.append("unrelated")
    (saves / "Profile23.sav").write_bytes(roots.to_bytes())
    roots.lua_values[0] = LuaTable(0, 2, [("Duplicate", "a"), ("Duplicate", "b")])
    (saves / "Profile24.sav").write_bytes(roots.to_bytes())
    roots = Hades2SaveDocument.from_bytes(document(26, "namespace"))
    roots.lua_state["CurrentRun"] = "reserved-run"
    (saves / "Profile26.sav").write_bytes(roots.to_bytes())
    (root / "root.json").write_text(json.dumps(list(root_cases())))
    (root / "append.json").write_text(json.dumps(list(append_cases())))
    (root / "tables.json").write_text(json.dumps(table_edits()))
    (root / "main-edits.json").write_text(json.dumps(main_edits()))
    (root / "children.json").write_text(json.dumps(child_edits()))
    (root / "extras.json").write_text(json.dumps(extra_edits(), allow_nan=False))
    legacy.header.game_version, legacy.header.cosmetics_points = 17, None
    (root / "advanced.json").write_text(json.dumps(list(advanced_queries())))
    (root / "edits.json").write_text(json.dumps(list(record_edits())))
    (saves / "Profile9.sav").write_bytes(records.to_bytes())
    (root / "pages.json").write_text(json.dumps(list(record_queries())))
    (root / "newer.sav").write_bytes(document(900, "newer"))
    initial = {file.name: file.read_bytes() for file in saves.iterdir()}
    spec = SaveManagementSpec((SaveRootSpec("main", str(saves), ("Profile*.sav", "activeProfile", "saveinfo")),),
                              "games.hades2.save_provider:Hades2SaveProvider", True, "hotPreferred", True)
    data = root / "Library/Application Support/MacGamingTrainer"
    service = CoreSaveService("hades2", spec, data, lambda: True,
        provider_loader=lambda _: Hades2SaveProvider(SaveProviderContext(MODULE, game_path=game)))
    snapshot = service.backup()["id"]
    (saves / "activeProfile").write_bytes(b"SGB1\x08\0\0\0Profile1")
    (saves / "Profile2.sav").write_bytes(document(200, "after-backup"))
    expected = Hades2SaveWorkspace.open(service, snapshot_id=snapshot, game_path=game)
    details = Hades2SaveWorkspace.open(service, source={"rootId": "main", "relativePath": "Profile14.sav"},
                                       target={"rootId": "main", "relativePath": "Profile3.sav"}, game_path=game)
    source = {"rootId": "main", "relativePath": "Profile7.sav"}
    resources = Hades2SaveWorkspace.open(service, source=source, target=source, game_path=game)
    records_source = {"rootId": "main", "relativePath": "Profile9.sav"}
    history = Hades2SaveWorkspace.open(service, source=records_source, game_path=game)
    quest_key = {"rootId": "main", "relativePath": "Profile10.sav"}
    quests = Hades2SaveWorkspace.open(service, source=quest_key, target=quest_key, game_path=game)
    history._investigation = quests._investigation = investigation
    evidence = investigation_cases(root, quests, history)
    linked_scenes = linked_scene_cases(root, quests, history)
    live_inventory = Hades2SaveWorkspace.inventory(service)
    managed_inventory = Hades2SaveWorkspace.inventory(service, snapshot_id=snapshot)
    watch = launch_fixture([root / "host", FixtureWorker(str(root / "worker")), root / "module.json", snapshot],
        env=dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root)),
        journey="hades2.worker.save", provisional=True, text=True, capture_output=True)
    assert watch.returncode == 0, watch.stderr[:3000]
    replies = json.loads((root / "answers.json").read_bytes())
    answers = {k: v["result"] if v["ok"] else v["error"] for k, v in replies.items()}
    for index, (doc, page) in enumerate(linked_scenes):
        actual = answers[f"story-scenes-{index}"]
        page.pop("profile")
        page.pop("relativePath")
        assert actual == dict(page, baselineGeneration=answers[doc]["baselineGeneration"]), index
    assert answers["story-scenes-0"] == answers[f"story-scenes-{len(linked_scenes) - 1}"]
    isolated = answers[f"story-scenes-{len(linked_scenes) - 2}"]["entities"][0]["items"]
    assert [row["id"] for row in isolated] == ["dialogue:WandererA", "dialogue:WandererB", "dialogue:WandererZ"]
    assert all(row["value"] is None and row["editable"] for row in isolated)
    linked = answers["story-scenes-0"]["entities"][0]["items"]
    assert [row["id"] for row in linked] == [
        "dialogue:WandererZ", "dialogueChoice:WandererZ", "speech:/VO/Shared", "speech:/VO/Zero",
        "speech:/VO/Flag", "speech:/VO/Twin", "speech:/VO/Bad", "speech:/VO/Alternative",
        "dialogue:WandererA", "dialogue:WandererB"]
    assert all(row["editable"] and row["mutationKinds"] == ["set"] for row in linked[:5] + linked[7:])
    assert all(not row["editable"] and not row["mutationKinds"] for row in linked[5:7])
    for key, row in evidence.items():
        doc = "records-reopen" if key in ("context-duplicate-status", "context-paths-history", "scene-detail-owner") else "quests"
        assert not row["canStage"] and not row["stageID"]
        assert answers[key] == dict(row, baselineGeneration=answers[doc]["baselineGeneration"]), key
    assert answers["scene-detail-repeat"] == answers["scene-detail-base"]
    assert answers["scene-detail-unknown"]["presentation"] == "hades2.saveEditor.error.invalidQuery"
    assert answers["scene-detail-stale"]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    assert answers["context-repeat"] == answers["context-base"]
    assert answers["context-undeclared"]["presentation"] == "hades2.saveEditor.error.evidenceUnavailable"
    assert answers["context-removed"]["presentation"] == "hades2.saveEditor.error.invalidQuery"
    assert answers["context-stale"]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    # The Swift worker implements recovery; compare the legacy fields as
    # before and assert the exact extra metadata for the damaged Profile5.
    damaged_slot = {"rootId": "main", "relativePath": "Profile5.sav"}
    recovery = {
        "sourceIssues": [dict(damaged_slot, code="save_invalid_format",
                              presentation="hades2.saveEditor.error.invalidFormat")],
        "recoveryTargets": [dict(damaged_slot, profile="Profile5", variant="profile")],
    }
    for key, legacy_inventory in (("inventory", live_inventory), ("managed", managed_inventory)):
        expected_inventory = dict(legacy_inventory, **recovery)
        assert answers[key] == expected_inventory, (key, {
            field: (answers[key].get(field), expected_inventory.get(field))
            for field in answers[key].keys() | expected_inventory.keys()
            if answers[key].get(field) != expected_inventory.get(field)
        })
    for key in ("source", "target", "profile", "relativePath", "sourceSHA256"):
        assert answers["a"][key] == expected.summary()[key]
    assert answers["b"]["target"] is None and answers["noop"]["actions"] == []
    assert answers["target"]["target"]["relativePath"] == "Profile3.sav"
    assert answers["query"]["items"] == expected.query(domain="playerStats", language="en")["items"]
    assert answers["entities"]["entities"] == expected.query(domain="entities", scope="records",
        search="Gameplay Time", language="zh-CN")["entities"]
    assert answers["duplicates"]["items"][0]["ownerState"] == "ambiguous"
    assert answers["cancel"]["count"] == 0
    expected.stage("playerStat:GameplayTime", "set", 20.125)
    expected.stage("playerStat:TotalRequiredEnemyKills", "set", 9007199254740991)
    assert answers["review"]["actions"] == expected.review()["actions"]
    assert answers["summary"]["items"] == expected.query(domain="overview", language="en")["items"]
    assert answers["peer-summary"]["items"][-1]["value"] == 1
    assert answers["summary-clean"]["items"][-1]["value"] == 0
    check_gift_details(answers, details)
    check_records(answers, history, root)
    expected.unstage("playerStat:TotalRequiredEnemyKills")

    def compare_gifts(name, review):
        assert answers[name] == dict(review, baselineGeneration=answers["a"]["baselineGeneration"])

    compare_gifts("gift-increase", expected.stage("gift:Odysseus:GiftPoints", "set", 12))
    compare_gifts("gift-combined", expected.stage("gift:Hecate:GiftPoints", "set", 0))
    compare_gifts("gift-kept", expected.review())
    compare_gifts("gift-undo", expected.unstage("gift:Hecate:GiftPoints"))
    compare_gifts("gift-again", expected.stage("gift:Hecate:GiftPoints", "set", 0))
    compare_gifts("gift-rebuild", expected.stage("gift:Hecate:FutureGift", "set", 5))
    expected.stage("playerStat:TotalRequiredEnemyKills", "set", 12)
    compare_gifts("restage", expected.review())
    compare_gifts("gift-zh", expected.review(language="zh-CN"))
    assert answers["gift-zh"]["actions"][2]["effects"][0]["name"] == "赠礼资源累计 · 琼浆"
    assert answers["gift-reopen"]["actions"][0]["before"] == 0
    assert answers["gift-reopen"]["actions"][0]["effects"][0]["before"] == 5
    assert answers["gift-cancel"]["actionCount"] == 0
    compare_gifts("stamp-noop", expected.stage(STAMP_ID, "set", "000100"))
    compare_gifts("stamp-base64", expected.stage(STAMP_ID, "set", "123"))
    compare_gifts("stamp-pad-bits", expected.stage(STAMP_ID, "set", "1"))
    compare_gifts("stamp-undo", expected.unstage(STAMP_ID))
    compare_gifts("stamp-stage", expected.stage(STAMP_ID, "set", "18446744073709551614"))
    compare_gifts("stamp-review", expected.review(language="zh-CN"))
    check_detail(answers["stamp-detail"], expected, answers["a"]["baselineGeneration"])
    assert answers["stamp-query"]["items"] == expected.query(
        domain="advanced", language="en", path=[{"saveContainer": "header"}], search="timestamp")["items"]
    assert answers["stamp-reopen"]["value"] == "18446744073709551614"
    for index, edit in enumerate(edits):
        compare_gifts(f"header-{index}", expected.stage(edit["entryId"], "set", edit["value"]))
    location = edits[-1]
    compare_gifts("header-undo", expected.unstage(location["entryId"]))
    compare_gifts("header-redo", expected.stage(location["entryId"], "set", location["value"]))
    for index, edit in enumerate(invalid_headers):
        try:
            expected.stage(edit["entryId"], "set", edit["value"])
        except AdvancedMutationError as error:
            actual = answers[f"header-bad-{index}"]
            assert (actual["code"], actual["presentation"]) == (error.code, error.presentation)
        else:
            raise AssertionError(edit["entryId"])
    compare_gifts("header-review", expected.review(language="zh-CN"))
    check_detail(answers["header-detail"], expected, answers["a"]["baselineGeneration"])
    assert answers["header-view"]["items"] == expected.query(
        domain="advanced", language="en", path=[{"saveContainer": "header"}], search="location")["items"]
    assert answers["location-reopen"]["value"] == location["value"]
    compare_gifts("extra-hot", expected.stage('save-container:["payload",1]:0', "set", typed_value(False)))
    compare_gifts("child-hot", expected.stage('save-container:["payload",3,"Child"]:0', "set", "after"))
    compare_gifts("main-hot", expected.stage('advanced:["GameState","AdvancedFixture","Text"]:2', "set", "main"))
    compare_gifts("table-hot", expected.stage('advanced:["GameState","AdvancedFixture","Empty"]:3', "set", typed_value(table({}))))
    assert answers["preserved"]["actions"] == expected.review()["actions"]
    assert answers["interrupted"]["code"] == "restore_failed"
    assert answers["clean"]["count"] == 0 and answers["peer"]["actions"] == answers["second"]["actions"]
    result = answers["apply"]
    assert result["hot"] and not result["runtimeReloaded"] and result["verified"] and result["changeCount"] == 21
    assert result["baselineGeneration"] != answers["a"]["baselineGeneration"]
    assert result["continuousDraftEntryIds"] == ["playerStat:TotalTime", "gift:Hecate:GiftPoints", STAMP_ID, location["entryId"]]
    previous = service.store.load_verified_snapshot(result["previousSnapshotId"])
    assert (previous["root"] / "files/main/Profile3.sav").read_bytes() == (root / "newer.sav").read_bytes()
    actual = Hades2SaveDocument.load(root / "installed.sav")
    original = Hades2SaveDocument.from_bytes(initial["Profile2.sav"])
    original.lua_values[1] = False
    original.lua_values[3]["Child"] = "after"
    original.header.timestamp = 2**64 - 2
    original.header.save_flags, original.header.completed_runs = 65535, 4294967295
    original.header.accumulated_meta_points, original.header.active_shrine_points = 42, 1
    original.header.meta_upgrade_level, original.header.cosmetics_points = 123, 321
    original.header.easy_mode, original.header.hard_mode = 255, 1
    original.header.location, original.header.map_name, original.header.next_map_name = location["value"], "", "abc"
    legacy.header.easy_mode, legacy.header.map_name = 255, "Cafe\u0301"
    assert (root / "legacy.sav").read_bytes() == legacy.to_bytes()
    original.lua_state["GameState"]["GameplayTime"] = 20.125
    original.lua_state["GameState"]["TotalRequiredEnemyKills"] = 12
    state = original.lua_state["GameState"]
    state["AdvancedFixture"]["Text"] = "main"
    state["AdvancedFixture"]["Empty"] = table({})
    state["GiftRecord"]["Hecate"]["GiftPoints"] = 0
    state["GiftRecord"]["Odysseus"]["GiftPoints"] = 12
    state["GiftRecord"]["Hecate"]["FutureGift"] = 5
    state["GiftResourceRecord"]["GiftPoints"] = 5
    state["GiftResourceRecord"]["FutureGift"] = 6
    assert actual.header == original.header
    assert _encode_luabins(actual.lua_values) == _encode_luabins(original.lua_values)
    rows = resources.query(domain="resources", language="en", limit=200)["items"]
    balances = [row for row in rows if row["domain"] == "resources"]
    assert {row["rawId"] for row in balances} == RESOURCE_IDS
    assert answers["balances"]["items"] == balances
    assert answers["missing-balance"]["items"] == resources.query(
        domain="discover", stateFilter="absent", search="灰烬", language="en")["items"]
    assert answers["localized"]["entities"] == resources.query(
        domain="entities", scope="resources", language="en", search="灰烬")["entities"]
    assert answers["localized"]["entities"][0]["name"] == "Ashes"
    resources.stage("resource:MetaCurrency", "set", 0)
    assert answers["create"]["actions"] == resources.review()["actions"]
    assert answers["undo"]["actions"] == [] and answers["repeat"]["actions"] == []
    resources.stage("resource:WeaponPointsRare", "set", 7)
    assert answers["late"]["actions"] == resources.review()["actions"]
    assert answers["publish"]["continuousDraftEntryIds"] == ["resource:GiftPoints"]
    assert answers["change"]["actions"][0]["beforePresent"] and answers["change"]["actions"][0]["before"] == 7
    empty.lua_state["GameState"]["Resources"] = LuaTable(0, 2, [("MetaCurrency", 0), ("WeaponPointsRare", 11)])
    edited = Hades2SaveDocument.load(root / "empty-edited.sav")
    assert edited.header == empty.header
    assert _encode_luabins(edited.lua_values) == _encode_luabins(empty.lua_values)
    assert answers["restore"]["operation"]["restored"] and answers["restore"]["operation"]["hot"]
    assert {file.name: file.read_bytes() for file in saves.iterdir()} == initial
    assert all(row["valid"] for row in service.list_state()["snapshots"])
    check_rewards(root, answers, quests)
    for i in range(4):
        assert answers[f"overlap-{i}"]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
        assert answers[f"prior-{i}"] == answers[f"retained-{i}"]
    observed = {row["id"] for row in answers["duplicate-default"]["items"]}
    assert "flag:HasPinnedAnyBoon" in observed and "flag:" not in observed
    first = answers["duplicate-readonly"]
    blocked_rows = list(first["items"])
    for offset in range(200, first["total"], 200):
        blocked_rows.extend(answers[f"duplicate-readonly-{offset}"]["items"])
    assert len(blocked_rows) == first["total"]
    blocked, = [row for row in blocked_rows if row["id"] == "flag:"]
    assert blocked["state"] == "ambiguous" and blocked["reasonCode"] == "ambiguousOwner"
    assert not blocked["editable"] and not blocked["mutationKinds"] and blocked["value"] is None
    assert (root / "duplicate.sav").read_bytes() == initial["Profile13.sav"]
    assert answers["gift-overlap"]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    assert answers["prior-gift"] == answers["retained-gift"]
    assert answers["duplicate-bonus"]["presentation"] == "hades2.saveEditor.error.invalidMutation"
    assert answers["original-level"] == answers["prior-status"]
    assert [row["after"] for row in answers["retry-gift"]["actions"]] == [5, "Complete"]
    assert (root / "bad-cards.sav").read_bytes() == initial["Profile4.sav"]
    check_arcana(root, answers, quests)
    check_equipment(root, answers, quests)
    key = {"rootId": "main", "relativePath": "Profile12.sav"}
    social = Hades2SaveWorkspace.open(service, source=key, target=key, game_path=game)
    social._investigation = investigation
    duplicate = social.investigate("investigate:NPC's\tline", "en")
    assert duplicate["status"] == "ambiguous" and not duplicate["canStage"]
    assert answers["scene-detail-duplicate"] == dict(duplicate, baselineGeneration=answers["social-open"]["baselineGeneration"])
    for language in ("en", "zh-CN"):
        for domain in ("investigate", "discover"):
            page = social.query(domain=domain, language=language, search="NPC's", stateFilter="ambiguous")
            row, = page["items"]
            assert row["status"] == "ambiguous" and not row["editable"]
            assert answers[f"scene-duplicate-{domain}-{language}"]["items"] == page["items"]
        page = social.query(domain="investigate", language=language, search="Caf")
        assert [row["rawId"] for row in page["items"]] == ["Café", "Cafe\u0301"]
        assert answers[f"scene-spelling-{language}"]["items"] == page["items"]
    assert answers["flags"]["items"] == social.query(domain="flags", language="zh-CN")["items"]
    dialogue = social.query(domain="dialogue", language="en")["items"]
    assert answers["dialogue"]["items"] == dialogue
    entities = answers["scene"]["entities"]
    assert {row["id"] for row in entities} == {"scene:Café", "person:Café"}
    scene = next(row for row in entities if row["id"] == "scene:Café")
    assert [row["value"] for row in scene["items"]] == [True, "  A  "]
    assert all(row["editable"] and row["mutationKinds"] == ["set"] for row in scene["items"])
    assert not answers["flag-readOnly"]["items"]
    flag, = answers["flag-editable"]["items"]
    assert flag["id"] == "flag:HasPinnedAnyBoon" and flag["reasonCode"] == "editable" and flag["value"] is True
    assert answers["social-list"]["items"] == social.query(domain="relationships", language="en", limit=200)["items"]
    gifts = social.query(domain="entities", scope="story", language="en", search="Gift")
    assert answers["story-gifts"]["entities"] == gifts["entities"]
    story = social.query(domain="entities", scope="story", language="en", search="捉迷藏")
    assert answers["story-alias"]["entities"] == story["entities"] and story["total"] > 0
    talk, raw = "interaction:NPC_Hecate_01", "interaction:Future"
    for entry, value in [(talk, 0), ("interaction:NPC_Hecate_Story_01", 9), ("specialInteraction:NPC_Hecate_01", 7),
                         ("interaction:NPC_HorseAndChariot_01", 0), (raw, 0), ("gift:Hecate:GiftPoints", 5),
                         ("flag:HasPinnedAnyBoon", False), ("flag:New", False), ("dialogue:Café", False),
                         ("dialogue:Cafe\u0301", True), ("dialogueChoice:Café", "  甲  "),
                         ("dialogueChoice:Cafe\u0301", ""), ("dialogueChoice:Other:Scene", "A")]:
        social.stage(entry, "set", value, language="en")
    baseline = answers["social-open"]["baselineGeneration"]
    assert answers["social-review"] == dict(social.review(language="en"), baselineGeneration=baseline)
    assert answers["social-apply"]["continuousDraftEntryIds"] == [
        talk, raw, "dialogueChoice:Café", "dialogueChoice:Cafe\u0301", "flag:New"]
    social.apply()
    applied = Hades2SaveDocument.load(root / "social.sav")
    assert _encode_luabins(applied.lua_values) == _encode_luabins(social.document.lua_values)
    counts = applied.lua_state["GameState"]["NPCInteractions"]
    assert "NPC_Hecate_01" not in counts and "NPC_HorseAndChariot_01" not in counts and counts["Future"] == 0
    check_vectors(root, service, game, answers)
    check_children(root, service, game, answers)
    check_extras(root, service, game, answers)
    check_notable(root, service, game, answers)
    check_appends(root, service, game, answers)
    assert answers["fields-apply"]["verified"]
    fields = Hades2SaveDocument.load(saves / "Profile25.sav")
    current = fields.lua_state["CurrentRun"]
    current["Hero"]["Health"] = 71
    current["ResourcesGained"]["GiftPoints"] = 7
    state = fields.lua_state["GameState"]
    state["Resources"]["MetaCurrency"] = 50
    state["Resources"]["GiftPoints"] = 15
    state["Resources"]["Future"] = 6
    state["LifetimeResourcesGained"]["GiftPoints"] = 333
    state["MetaUpgradeState"]["ChanneledCast"]["Level"] = 3
    state["TextLinesRecord"]["WandererA"] = True
    state["SpeechRecord"]["/VO/Shared"] = 0
    state["SpeechRecord"]["/VO/Flag"] = True
    reopened = Hades2SaveDocument.load(root / "fields.sav")
    assert reopened.header == fields.header
    assert _encode_luabins(reopened.lua_values) == _encode_luabins(fields.lua_values)
    check_headers(root, service, game, answers)
    check_root(root, service, game, answers)
    check_layout(root, service, game, answers)
    print(f"Hades II Save: {len(replies)} Host receipts; Python↔Swift snapshots, independent drafts, hot rollback/apply/restore")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-h2-editor-") as directory:
        base = Path(directory).resolve()
        build(base)
        # Stage only stdlib fixture code beside the prebuilt Swift pair.
        for script in ("hades2_raw_corpus.py", "hades2_save_transaction.py"):
            shutil.copy2(MODULE / "tests" / script, base / script)
        launch_fixture([sys.executable, "-I", "-S", base / "hades2_save_transaction.py",
                        base / "host", FixtureWorker(str(base / "worker")), base / "module.json"],
                       journey="hades2.save_transaction", provisional=True, check=True)
        exercise(base)
