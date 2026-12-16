"""Permanent collections and prophecy status through the Hades Swift save route."""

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

let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
let catalog = try HadesCatalog(directory: base.appendingPathComponent("backend"))
let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer"),
                            codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: { false })
func open(_ slot: Int) throws -> SaveObject {
    let key = ["rootId": "main", "relativePath": "Profile\(slot).sav"]
    return try worker.hades("save_editor_open", params: ["source": key, "target": key])
}
func request(_ operation: String, _ session: SaveObject, _ params: SaveObject = [:]) throws -> SaveObject {
    var input = params
    input["workspaceId"] = session["workspaceId"]
    input["baselineGeneration"] = session["baselineGeneration"]
    return try worker.hades("save_editor_" + operation, params: input)
}
func query(_ session: SaveObject, _ domain: String, _ text: String, _ language: String = "en") throws -> [SaveObject] {
    try request("query", session, ["domain": domain, "query": text, "language": language])["rows"] as! [SaveObject]
}
func stage(_ session: SaveObject, _ id: String, _ value: HadesLuaValue) throws -> SaveObject {
    try request("stage", session, ["entryId": id, "operation": "set", "value": value.typed])
}
func count(_ value: Double) -> HadesLuaValue { .number(bits: value.bitPattern) }
func status(_ value: String) -> HadesLuaValue { .string(Data(value.utf8)) }
func refuse(line: UInt = #line, _ work: () throws -> SaveObject) throws {
    do { _ = try work(); fatalError("Unexpected staged operation at line \(line)") } catch is WorkerFailure {}
}

let zeus = "traitTaken:ZeusWeaponTrait", athena = "traitTaken:AthenaWeaponTrait"
let first = "prophecyStatus:FirstClear", olympians = "prophecyStatus:MeetOlympians"
let firstViewed = "prophecyViewed:FirstClear", olympiansViewed = "prophecyViewed:MeetOlympians"
let session = try open(1)
let zh = try query(session, "progression", "Lightning Strike", "zh-CN")
precondition(zh.first { $0["id"] as? String == zeus }?["name"] as? String == "闪电攻击")
let absent = try query(session, "all", "神圣攻击")
precondition(absent.first { $0["id"] as? String == athena }?["displayValue"] as? String == "false")
let detail = try request("detail", session, ["entryId": athena])["row"] as! SaveObject
precondition(detail["id"] as? String == athena && detail["typedValue"] != nil)
let quests = try query(session, "narrative", "Distant Relatives", "zh-CN")
let missingQuest = quests.first { $0["id"] as? String == olympians }!
precondition((missingQuest["choices"] as! [SaveObject]).map { $0["name"] as! String } == ["未记录", "已解锁", "已完成", "已领取"])
precondition(quests.contains { $0["id"] as? String == olympiansViewed && $0["ownerId"] as? String == "prophecy:MeetOlympians" })
try refuse { try stage(session, zeus, count(0)) }
try refuse { try stage(session, zeus, count(1)) }
try refuse { try stage(session, "traitTaken:PoseidonWeaponTrait", .boolean(true)) }
try refuse { try stage(session, "traitTaken:InventedBoon", .boolean(true)) }
try refuse { try stage(session, "prophecyStatus:DefaultQuestItem", status("Complete")) }
try refuse { try stage(session, olympians, status("Pending")) }
try refuse { try stage(session, olympiansViewed, count(1)) }

_ = try stage(session, zeus, .boolean(false))
_ = try stage(session, athena, .boolean(true))
_ = try stage(session, first, .none)
_ = try stage(session, olympians, status("CashedOut"))
_ = try stage(session, firstViewed, .boolean(false))
let preview = try stage(session, olympiansViewed, .boolean(true))
precondition(preview["count"] as? Int == 6 && preview["effectCount"] as? Int == 0)
let firstStatusPath = "p:\(session["baselineGeneration"]!):0/1/3/1"
try refuse { try stage(session, firstStatusPath, status("Complete")) }
let saved = try request("apply", session)
precondition(saved["verified"] as? Bool == true && saved["changeCount"] as? Int == 6)

let claim = try open(3)
let claimID = "questClaim:SwordHammerUpgrades"
let statusID = "prophecyStatus:SwordHammerUpgrades"
let reviewed = try stage(claim, claimID, .boolean(true))
precondition(reviewed["effectCount"] as? Int == 3)
try refuse { try stage(claim, statusID, status("CashedOut")) }
let retainedClaim = try request("review", claim)
precondition((retainedClaim["actions"] as! [SaveObject]).map { $0["id"] as? String } == [claimID])
_ = try request("unstage", claim, ["entryId": claimID])
let direct = try stage(claim, statusID, status("CashedOut"))
precondition(direct["effectCount"] as? Int == 0)
try refuse { try stage(claim, claimID, .boolean(true)) }
let retainedDirect = try request("review", claim)
precondition((retainedDirect["actions"] as! [SaveObject]).map { $0["id"] as? String } == [statusID])

let duplicate = try open(2)
try refuse { try stage(duplicate, zeus, .boolean(true)) }
print("hades_offline_permanent_collection_and_prophecy_progress_ok")

let gear = try open(4), fury = "companionLevel:FuryAssistTrait", shady = "companionLevel:SisyphusAssistTrait"
let mort = "companionLevel:ThanatosAssistTrait"
let equipment = try query(gear, "equipment", "")
let companions = equipment.filter { ($0["id"] as! String).hasPrefix("companionLevel:") }
precondition(companions.count == 4, "malformed and duplicate companion owners must be Advanced-only")
let battieRow = companions.first { $0["id"] as? String == fury }!
precondition(battieRow["displayValue"] as? String == "5")
precondition((battieRow["choices"] as! [SaveObject]).map { $0["name"] as! String } == ["1", "2", "3", "4", "5"])
let search = try query(gear, "equipment", "Shady", "zh-CN")
precondition(search.first { $0["id"] as? String == shady }?["displayValue"] as? String == "1")
let detailShady = try request("detail", gear, ["entryId": shady])["row"] as! SaveObject
precondition(detailShady["displayValue"] as? String == "1")
try refuse { try stage(gear, fury, count(0)) }
try refuse { try stage(gear, fury, count(6)) }
try refuse { try stage(gear, fury, count(2.5)) }
try refuse { try stage(gear, fury, .boolean(true)) }
try refuse { try stage(gear, "companionLevel:SkellyAssistTrait", count(3)) }
try refuse { try stage(gear, "companionLevel:DusaAssistTrait", count(3)) }
let defaultShady = try stage(gear, shady, count(1))
precondition(defaultShady["count"] as? Int == 0)
let storedZero = try request("detail", gear, ["entryId": mort])["row"] as! SaveObject
precondition(storedZero["displayValue"] as? String == "1")
let clearZero = try stage(gear, mort, count(1))
precondition(clearZero["count"] as? Int == 1, "explicit native zero must be removed")
_ = try stage(gear, fury, count(1))
let nativePath = "p:\(gear["baselineGeneration"]!):0/1/1/1"
try refuse { try stage(gear, nativePath, count(2)) }
let changed = try stage(gear, shady, count(4))
let actions = changed["actions"] as! [SaveObject]
precondition(actions.count == 3 && changed["effectCount"] as? Int == 0)
precondition(actions[0]["id"] as? String == mort)
precondition(actions[1]["before"] as? String == "5" && actions[1]["after"] as? String == "1")
precondition(actions[2]["before"] as? String == "1" && actions[2]["after"] as? String == "4")
let gearSaved = try request("apply", gear)
precondition(gearSaved["verified"] as? Bool == true && gearSaved["changeCount"] as? Int == 3)
let openedAgain = try open(4)
let present = try query(openedAgain, "equipment", "Shady")
precondition(present.first { $0["id"] as? String == shady }?["displayValue"] as? String == "4")
let alreadyAbsent = try stage(openedAgain, mort, count(1))
precondition(alreadyAbsent["count"] as? Int == 0)
print("hades_offline_native_companion_rank_offsets_and_preservation_ok")
'''

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-progress-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
        (base / "module.json").write_text(json.dumps(manifest))
        saves = base / "saves"
        saves.mkdir()
        (base / "backend").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(MODULE / "backend" / name, base / "backend" / name)
        current = {"Hero": {"Traits": [{"Name": "ZeusWeaponTrait"}]}, "Untouched": 3}
        state = {
            "TraitsTaken": {"ZeusWeaponTrait": True, "PoseidonWeaponTrait": 7, "FutureTrait": 9},
            "QuestStatus": {"FirstClear": "Unlocked", "UnknownProphecy": "Future"},
            "QuestsViewed": {"FirstClear": True},
            "Resources": {"MetaPoints": 12},
            "LifetimeResourcesGained": {"MetaPoints": 13},
        }
        (saves / "Profile1.sav").write_bytes(build_save(state={"GameState": state, "CurrentRun": current}))
        duplicate = {"GameState": {"TraitsTaken": Entries([("ZeusWeaponTrait", True), ("ZeusWeaponTrait", False)])}}
        (saves / "Profile2.sav").write_bytes(build_save(state=duplicate))
        (saves / "Profile3.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": {"SwordHammerUpgrades": "Complete"}, "Resources": {"Gems": 7},
        }}))

        (saves / "Profile4.sav").write_bytes(build_save(state={"GameState": {
            "AssistUnlocks": Entries([("FuryAssistTrait", 4), ("SkellyAssistTrait", False),
                                     ("DusaAssistTrait", 2), ("DusaAssistTrait", 3), ("FutureTrait", 6),
                                     ("ThanatosAssistTrait", 0)]),
            "Resources": {"SuperGiftPoints": 9}, "LastAssistTrait": "FuryAssistTrait",
            "Gift": {"NPC_Meg_01": {"Value": 7}},
        }, "CurrentRun": {"Hero": {"Traits": [{"Name": "FuryAssistTrait"}]}}}))

        main, binary = base / "main.swift", base / "save-progress"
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
        launch_fixture([binary, base], journey="hades.save_progress", provisional=True, env=dict(os.environ, HOME=str(base)), check=True)
        saved = HadesSaveDocument.load(saves / "Profile1.sav").lua_state
        state = saved["GameState"]
        assert dict(state["TraitsTaken"].items()) == {"AthenaWeaponTrait": True, "PoseidonWeaponTrait": 7, "FutureTrait": 9}
        assert dict(state["QuestStatus"].items()) == {"MeetOlympians": "CashedOut", "UnknownProphecy": "Future"}
        assert dict(state["QuestsViewed"].items()) == {"MeetOlympians": True}
        assert dict(state["Resources"].items()) == {"MetaPoints": 12}
        assert dict(state["LifetimeResourcesGained"].items()) == {"MetaPoints": 13}
        assert saved["CurrentRun"]["Hero"]["Traits"][1]["Name"] == "ZeusWeaponTrait"
        assert saved["CurrentRun"]["Untouched"] == 3
        equipment = HadesSaveDocument.load(saves / "Profile4.sav").lua_state
        game = equipment["GameState"]
        assert list(game["AssistUnlocks"].entries()) == [
            ("SkellyAssistTrait", False), ("DusaAssistTrait", 2), ("DusaAssistTrait", 3),
            ("FutureTrait", 6), ("SisyphusAssistTrait", 3),
        ]
        assert game["Resources"] == {"SuperGiftPoints": 9} and game["LastAssistTrait"] == "FuryAssistTrait"
        assert game["Gift"] == {"NPC_Meg_01": {"Value": 7}}
        assert equipment["CurrentRun"]["Hero"]["Traits"][1]["Name"] == "FuryAssistTrait"
