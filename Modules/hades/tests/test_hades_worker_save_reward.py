"""Stage and apply native Hades I prophecy rewards through the offline worker editor."""

import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Backend"), str(Path(__file__).parent / "fixtures")]
from games.hades.save_document import HadesSaveDocument  # noqa: E402
from hades_save import Entries, build_save  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402

HARNESS = r'''
import Foundation

enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("module.json")
    static let identity = BackendProtocolExpectation(gameID: "hades", hostProtocolVersion: 1, moduleProtocolVersion: 1)
}

let base = WorkerConfiguration.manifestURL.deletingLastPathComponent(), saves = base.appendingPathComponent("saves")
let catalog = try HadesCatalog(directory: base.appendingPathComponent("backend"))
let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer"),
                            codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: { false })
func key(_ slot: Int) -> [String: String] { ["rootId": "main", "relativePath": "Profile\(slot).sav"] }
func open(_ source: Int, _ target: Int) throws -> SaveObject {
    try worker.hades("save_editor_open", params: ["source": key(source), "target": key(target)])
}
func request(_ operation: String, _ session: SaveObject, _ params: SaveObject = [:]) throws -> SaveObject {
    var input = params
    input["workspaceId"] = session["workspaceId"]
    input["baselineGeneration"] = session["baselineGeneration"]
    return try worker.hades("save_editor_" + operation, params: input)
}
func stage(_ session: SaveObject, _ id: String, _ value: HadesLuaValue) throws -> SaveObject {
    try request("stage", session, ["entryId": id, "operation": "set", "value": value.typed])
}
func refuse(line: UInt = #line, _ work: () throws -> SaveObject) throws {
    do { _ = try work(); fatalError("Unexpected staged operation at line \(line)") } catch is WorkerFailure {}
}
func require(_ condition: Bool, _ detail: String) { precondition(condition, detail) }

let sword = "questClaim:SwordHammerUpgrades", bow = "questClaim:BowHammerUpgrades"
let aspects = "questClaim:WeaponAspects", synergy = "questClaim:SynergyUpgrades"
let session = try open(1, 2)
let search = try request("query", session, ["domain": "narrative", "query": "The Stygian Blade", "language": "zh-CN"])
let rows = search["rows"] as! [SaveObject]
let claim = rows.first { $0["id"] as? String == sword }!
require(claim["name"] as? String == "发放奖励并标记已领取" && claim["editable"] as? Bool == true, "missing bilingual claim row")
let questPath = "p:\(session["baselineGeneration"]!):0/1/1/1"
try refuse { try stage(session, "questClaim:FirstClear", .boolean(true)) }  // Darkness has a native callback.
try refuse { try stage(session, synergy, .boolean(true)) }  // Unlocked, not complete.
try refuse { try stage(session, sword, .string(Data("true".utf8))) }
let statusOnly = try stage(session, questPath, .string(Data("CashedOut".utf8)))
require(statusOnly["count"] as? Int == 1 && statusOnly["effectCount"] as? Int == 0, "ordinary status edit granted a reward")
try refuse { try stage(session, sword, .boolean(true)) }
_ = try request("unstage", session, ["entryId": questPath])

let source = try Data(contentsOf: saves.appendingPathComponent("Profile1.sav"))
let initialTarget = try Data(contentsOf: saves.appendingPathComponent("Profile2.sav"))
let first = try stage(session, sword, .boolean(true))
require(first["effectCount"] as? Int == 3, "must preview status, balance and lifetime")
try refuse { try stage(session, questPath, .string(Data("CashedOut".utf8))) }
try refuse { try stage(session, "resource:Gems", .number(bits: Double(211).bitPattern)) }
let second = try stage(session, bow, .boolean(true))
let actions = second["actions"] as! [SaveObject]
let bowEffects = actions.last!["effects"] as! [SaveObject]
require(bowEffects.contains { $0["id"] as? String == "linked:balance:Gems" && $0["before"] as? String == "211"
                            && $0["after"] as? String == "411" }, "shared resource totals failed to accumulate")
let removed = try stage(session, sword, .boolean(false))
let remainingEffects = (removed["actions"] as! [SaveObject]).first!["effects"] as! [SaveObject]
require(removed["count"] as? Int == 1 && remainingEffects.contains { $0["after"] as? String == "211" }, "withdrawal did not replan")
_ = try stage(session, sword, .boolean(true))
_ = try stage(session, aspects, .boolean(true))
require(try Data(contentsOf: saves.appendingPathComponent("Profile2.sav")) == initialTarget, "staging wrote the target")
let applied = try request("apply", session)
require(applied["verified"] as? Bool == true && applied["changeCount"] as? Int == 3, "wrong apply receipt")
let backup = try worker.service.snapshot(applied["previousSnapshotId"] as! String)
let targetBackup = try backup.files.first { $0.key.relativePath == "Profile2.sav" }!.data()
require(targetBackup == initialTarget, "lost target before claim")
require(try Data(contentsOf: saves.appendingPathComponent("Profile1.sav")) == source, "claim modified read source")
let reopen = try open(2, 2)
let readonly = try request("query", reopen, ["domain": "narrative", "query": "The Stygian Blade"])
require((readonly["rows"] as! [SaveObject]).first { $0["id"] as? String == sword }?["editable"] as? Bool == false, "claim repeated after reopen")
try refuse { try stage(reopen, sword, .boolean(true)) }

let overflow = try open(3, 3)
_ = try stage(overflow, sword, .boolean(true))
try refuse { try stage(overflow, bow, .boolean(true)) }
let retained = try request("review", overflow)
require(retained["count"] as? Int == 1, "rejection replaced the earlier valid claim")
let duplicate = try open(4, 4)
try refuse { try stage(duplicate, sword, .boolean(true)) }
let duplicateCounter = try open(5, 5)
try refuse { try stage(duplicateCounter, sword, .boolean(true)) }
print("hades_offline_reward_claim_preview_apply_and_refusals_ok")
'''

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-reward-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
        (base / "module.json").write_text(json.dumps(manifest))
        saves = base / "saves"
        saves.mkdir()
        (base / "backend").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(MODULE / "backend" / name, base / "backend" / name)
        quests = {
            "SwordHammerUpgrades": "Complete", "BowHammerUpgrades": "Complete", "WeaponAspects": "Complete",
            "SynergyUpgrades": "Unlocked", "FirstClear": "Complete",
        }
        game = {"QuestStatus": quests, "Resources": {"Gems": 11}, "LifetimeResourcesGained": {"Gems": 19}}
        (saves / "Profile1.sav").write_bytes(build_save(state={"GameState": game, "CurrentRun": {"Untouched": 3}}))
        (saves / "Profile2.sav").write_bytes(build_save(13))
        (saves / "Profile3.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": quests, "Resources": {"Gems": 9_007_199_254_740_991 - 200},
        }}))
        (saves / "Profile4.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": Entries([("SwordHammerUpgrades", "Complete"), ("SwordHammerUpgrades", "Complete")]),
        }}))
        (saves / "Profile5.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": quests, "Resources": Entries([("Gems", 1), ("Gems", 2)]),
        }}))
        main, binary = base / "main.swift", base / "save-reward"
        main.write_text(HARNESS)
        backend, runtime, worker = ROOT / "Sources/Backend", ROOT / "Sources/Core/Runtime", MODULE / "worker"
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
            backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
            )),
            *sorted((backend / "Save").glob("*.swift")),
            worker / "HadesLuaBrowser.swift", worker / "HadesCatalog.swift",
            *sorted(worker.glob("HadesSave*.swift")),
            main,
        ])
        launch_fixture([binary, base], journey="hades.save_reward", provisional=True, env=dict(os.environ, HOME=str(base)), check=True)
        saved = HadesSaveDocument.load(saves / "Profile2.sav").lua_state
        state = saved["GameState"]
        assert dict(state["Resources"].items()) == {"Gems": 411, "SuperGems": 6}
        assert dict(state["LifetimeResourcesGained"].items()) == {"Gems": 419, "SuperGems": 6}
        assert dict(state["QuestStatus"].items()) == {
            **quests, "SwordHammerUpgrades": "CashedOut", "BowHammerUpgrades": "CashedOut", "WeaponAspects": "CashedOut",
        }
        assert dict(saved["CurrentRun"].items()) == {"Untouched": 3}
