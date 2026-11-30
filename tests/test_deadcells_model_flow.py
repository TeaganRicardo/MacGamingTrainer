"""Exercise Dead Cells through the shared workbench and independent tools."""
import json
import os
import sys
import tempfile
from pathlib import Path

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[1]

if sys.platform != "darwin":
    raise SystemExit(0)

sys.path.insert(0, str(ROOT / "Backend"))
from games.deadcells.pak import workshop_pak  # noqa: E402


WORKER = r"""
from pathlib import Path
import sys
import time

sys.path.insert(0, BACKEND_ROOT)
from core import server
from core.adapter import AdapterError
from games.deadcells.live_fields import EDITABLE, FIELDS

make_adapter = server.create_adapter
make_router = server.JsonlRequestRouter


class Run:
    pid = 4141

    def __init__(self, home):
        self.home = home
        self.started = False
        self.mutations = []
        self.affixes = []
        self.revealed = False
        self.values = {
            "life": 65, "maxLife": 100, "money": 75, "cells": 1,
            "lifeLock": False, "stopGameTime": False, "gameSpeed": 1.0,
        }

    def launch(self):
        assert self.home.resolve() == Path(__file__).resolve().parent / "home"
        self.started = True
        return self.state()

    def state(self):
        if not self.started:
            return {"phase": "stopped", "rows": []}
        if not (self.home / "enter-run").exists():
            return {"phase": "waiting", "pid": self.pid, "rows": []}
        hold = self.home / "hold-observation"
        if hold.exists():
            (self.home / "observation-held").touch()
            deadline = time.monotonic() + 8
            while hold.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert not hold.exists()
        rows = [
            {**field.row(field.name, self.values.get(field.name, 0)), "editable": field.name in EDITABLE}
            for field in FIELDS if field.name != "heroInfection"
            and not (field.name == "gameSpeed" and (self.home / "omit-speed").exists())
        ]
        run_id = 2 if (self.home / "new-run").exists() else 1
        passage = (self.home / "enter-passage").exists()
        return {
            "phase": "ready", "pid": self.pid, "runId": run_id, "rows": rows,
            "mutations": self.mutations, "ownedDlc": ["TheBadSeed"],
            "loadout": [{"slot": "weapon1", "token": 1, "itemId": "FixtureSword", "level": 3,
                         "affixes": self.affixes, "inactiveAffixes": []}],
            "encounter": {"sceneId": 3 if passage else 2, "levelId": "T_Courtyard" if passage else "PrisonStart",
                          "remainingEnemies": 0 if passage else 25, "totalEnemies": 40, "mapRevealed": self.revealed},
        }

    def require_observed_run(self, run_id):
        state = self.state()
        assert state["runId"] == run_id
        return state

    def mutation(self, action, identifier):
        (self.mutations.append if action == "add" else self.mutations.remove)(identifier)
        return self.state()

    def affix(self, action, slot, token, identifier, choices):
        if action == "options":
            assert "FixtureAffix" in choices
            return {**self.state(), "affixOptions": {"slot": slot, "token": token, "ids": ["FixtureAffix"]}}
        (self.affixes.append if action == "add" else self.affixes.remove)(identifier)
        return self.state()

    def encounter(self, action, scene, identifier=None, elite=False):
        assert scene == self.state()["encounter"]["sceneId"]
        if action == "reveal":
            self.revealed = True
        elif action == "spawn":
            return {**self.state(), "spawnedEnemy": {"id": identifier, "elite": elite}}
        elif action == "clear":
            if (self.home / "deny-clear").exists():
                raise AdapterError("action_unavailable", "deadcells.live.actionUnavailable")
            return {**self.state(), "clearedEnemies": 2}
        elif action == "exit":
            return {**self.state(), "travelTo": identifier}
        return self.state()

    def change(self, field, value):
        if (self.home / "new-run").exists() and not (self.home / "reported").exists():
            (self.home / "reported").touch()
            raise AdapterError("stale_run", "deadcells.live.staleRun")
        self.values[field] = value
        return self.state()

    def spawn(self, item_id, level):
        if (self.home / "lose-reply").exists():
            raise AdapterError("outcome_unknown", "deadcells.live.unknownOutcome")
        raise AdapterError("spawn_unavailable", "deadcells.live.spawnUnavailable")

    def disable_effects(self):
        self.values.update(lifeLock=False, stopGameTime=False, gameSpeed=1.0)
        with (self.home / "disable-effects").open("a") as stream:
            stream.write("reset\n")
        return self.state()

    def close(self):
        pass

    def build_check(self):
        return False, "deadcells.live.installMissing", []


def create_adapter(game_id):
    adapter = make_adapter(game_id)
    adapter.live = Run(Path.home())
    return adapter


server.create_adapter = create_adapter
server.JsonlRequestRouter = lambda adapter: make_router(
    adapter, target_running_probe=lambda: (Path.home() / "enter-run").exists()
)
server.main()
"""


JOURNEY = r"""
let args = CommandLine.arguments
let home = URL(fileURLWithPath: args[3], isDirectory: true)
let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
    executableURL: URL(fileURLWithPath: args[2])
)))
var target = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
let monitor = TrainerTargetProcessMonitor(snapshot: { target })
let localization = TrainerLocalizationStore()
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session,
    backendScriptURL: URL(fileURLWithPath: args[1]),
    logSink: TrainerLogSink(url: home.appendingPathComponent("test.log")),
    targetMonitor: monitor,
    localization: localization
)
let model = context.model
func wait(_ label: String, until predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !predicate() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    if !predicate() {
        let details = try? String(contentsOf: home.appendingPathComponent("test.log"), encoding: .utf8)
        fatalError(label + " " + (details ?? ""))
    }
}
func write(_ name: String) {
    try! Data().write(to: home.appendingPathComponent(name))
}

wait("backend startup") { model.backendReady && model.catalog != nil && model.hostActionsEnabled }
precondition(!model.connected)
precondition(DeadCellsGameModule.workbenchSections(model: model).map(\.id) == [
    "deadcells-workbench-values", "deadcells-workbench-common", "deadcells-workbench-mutations",
    "deadcells-workbench-equipment", "deadcells-workbench-encounters", "deadcells-workbench-management"
])
let search = DeadCellsGameModule.workbenchSearch(model: model)!
let curse = search.search("诅咒", localization).first!
precondition(curse.id == "deadcells.field.curseCounter" && curse.sectionID == DeadCellsWorkbenchSection.values.id)
precondition(curse.targetID == "deadcells-control-curseCounter")
curse.onNavigate()
precondition(model.numericControlsExpanded)
precondition(search.search("curse", localization).map(\.id) == [curse.id])
let affix = search.search("词缀", localization).first!
precondition(affix.sectionID == DeadCellsWorkbenchSection.equipment.id && affix.targetID == "deadcells-control-affixes")
precondition(search.search("Generate Equipment", localization).first?.targetID == "deadcells-control-equipmentDrop")
precondition(search.search("添加突变", localization).first?.targetID == "deadcells-control-addMutation")
precondition(search.search("Save Editor", localization).first?.targetID == "trainer-management-saveEditor")
precondition(search.search("Workshop Mod", localization).first?.targetID == "trainer-management-deadcells-workshop")
let offlineEnemy = search.search("spawn enemy", localization).first!
precondition(offlineEnemy.sectionID == DeadCellsWorkbenchSection.encounters.id)
precondition(!offlineEnemy.canNavigate)
precondition(localization.string("deadcells.status.process", arguments: ["4141"], language: .en) == "Connected to process 4141")
precondition(localization.string("deadcells.live.noObservation", language: .en) == "Available during a run")
precondition(localization.string("deadcells.live.noObservation", language: .zhCN) == "进入一局后可用")
let management = context.resolvedManagementCatalog(localization: localization)!
precondition(management.saveEditor != nil && management.saveManagement != nil
             && management.shortcuts != nil && management.diagnostics != nil)
precondition(DeadCellsGameModule.managedBackupEditor != nil)
model.runDiagnostics()
wait("diagnostics separated available assets from the supported build") { model.diagnostics.count == 2 && model.canExportDiagnostics }
precondition(model.diagnostics.map(\.ok) == [true, false])

let workshop = model.makeWorkshopModel()
let workshopRule = workshop.catalog!.rules.first(where: { $0.id == "health" })!
precondition(workshopRule.parse("NaN") == nil)
workshop.change(workshopRule, value: .number(1))
precondition(workshop.draft.isEmpty)
workshop.change(workshopRule, value: .number(2))
workshop.export(to: home)
wait("Workshop export") { workshop.exportFolder != nil && !workshop.busy && model.hostActionsEnabled }
let exported = workshop.exportFolder!
precondition(FileManager.default.fileExists(atPath: exported.appendingPathComponent("res.pak").path))
let badDestination = home.appendingPathComponent("not-a-folder")
write("not-a-folder")
workshop.export(to: badDestination)
wait("failed re-export keeps the draft but retires the previous receipt") {
    workshop.error != nil && workshop.exportFolder == nil && !workshop.busy
}
precondition(workshop.draft["health"] == .number(2))
let originalArchive = URL(fileURLWithPath: workshop.catalog!.sourcePath)
let alternate = home.appendingPathComponent("alternate")
try! FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: true)
let alternateArchive = alternate.appendingPathComponent("res.pak")
try! FileManager.default.copyItem(at: originalArchive, to: alternateArchive)
precondition(workshop.requiresDiscardConfirmation(for: alternateArchive))
precondition(!workshop.requiresDiscardConfirmation(for: originalArchive))
workshop.load(from: alternateArchive)
precondition(!workshop.busy && workshop.draft["health"] == .number(2))
workshop.load(from: home.appendingPathComponent("missing/res.pak"), discardDraft: true)
wait("failed source read leaves the current changes intact") {
    workshop.error != nil && !workshop.busy
}
precondition(workshop.draft["health"] == .number(2) && workshop.catalog?.sourcePath == originalArchive.path)
workshop.load(from: alternateArchive, discardDraft: true)
wait("confirmed source change commits only once the new archive has loaded") {
    workshop.catalog?.sourcePath.hasSuffix("alternate/res.pak") == true && !workshop.busy
}
precondition(workshop.draft.isEmpty && workshop.exportFolder == nil && workshop.error == nil)

let editor = model.makeSaveEditorModel()
editor.refreshInventory()
wait("load the one current file in the Save Editor") { editor.workspace != nil && !editor.busy }
let start = editor.workspace!.baselineGeneration
editor.stage(.boolean(true), fieldID: "assist.revealMap", baseline: start)
wait("stage settings change") { editor.workspace?.pendingCount == 1 && editor.canApply }
editor.apply()
wait("apply settings change") { editor.workspace?.receipt != nil && !editor.busy }
precondition(editor.workspace?.baselineGeneration != start)
precondition(editor.workspace?.rows.first(where: { $0.id == "assist.revealMap" })?.value == .boolean(true))

let backup = model.makeSaveEditorModel(snapshotID: editor.workspace!.receipt!.previousSnapshotId)
backup.refreshInventory()
wait("load a managed backup") { backup.workspace != nil && !backup.busy }
precondition(backup.workspace?.target == nil)
precondition(backup.workspace?.rows.first(where: { $0.id == "assist.revealMap" })?.value == .boolean(false))
backup.stage(.number(0.5), fieldID: "assist.enemyHealth", baseline: backup.workspace?.baselineGeneration)
wait("stage a change in the backup") { backup.workspace?.pendingCount == 1 && !backup.busy }
precondition(!backup.canApply)
backup.selectTarget(backup.matchingTargets[0].id)
wait("select a current target for the backup") { backup.canApply }
backup.apply()
wait("write the edited backup to its explicit target") { backup.workspace?.receipt != nil && !backup.busy }
backup.close()
editor.close()
wait("close the two workspaces") { model.hostActionsEnabled }

target = TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 9000)
monitor.refresh()
let externalCard = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
precondition(externalCard.primaryActionTitleKey == "deadcells.status.exitBeforeLaunch")
precondition(!externalCard.primaryActionEnabled)
externalCard.performPrimaryAction()
precondition(!model.connected && model.hostActionsEnabled)
target = TrainerTargetObservation(isRunning: false, launchGeneration: 1)
monitor.refresh()
wait("exit leaves a usable launch action") {
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).primaryActionEnabled
}
let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
precondition(card.primaryActionTitleKey == "host.launchGame")
card.performPrimaryAction()
wait("sidebar launched the runtime, which is waiting for a run") {
    model.connected && model.live?.phase == .waiting
}
precondition(!model.canMutate && model.field(.money) == nil)
target = TrainerTargetObservation(isRunning: true, launchGeneration: 2, processIdentifier: 4141)
monitor.refresh()
write("enter-run")
wait("automatically observed an active run without a manual refresh") { model.canMutate && model.field(.money)?.value == .integer(75) }
model.editMutation(.add, id: "FixtureMutation")
wait("native inventory confirms mutation addition") { model.canMutate && model.live?.mutations == ["FixtureMutation"] }
model.editMutation(.remove, id: "FixtureMutation")
wait("native inventory confirms mutation removal") { model.canMutate && model.live?.mutations == [] }
let sword = model.equipment(in: .weapon1)!
precondition(model.requestAffixChoices(for: sword))
wait("observed equipment has compatible affixes") { model.canMutate && model.compatibleAffixes(for: sword) == ["FixtureAffix"] }
model.editAffix(.add, id: "FixtureAffix", on: sword)
wait("native equipment readback confirms the edit") {
    model.canMutate && model.equipment(in: .weapon1)?.affixes == ["FixtureAffix"]
}
precondition(model.compatibleAffixes(for: sword) == nil)
model.editAffix(.remove, id: "FixtureAffix", on: model.equipment(in: .weapon1)!)
wait("native equipment readback confirms removal") { model.canEditEncounter && model.equipment(in: .weapon1)?.affixes == [] }

precondition(search.search("spawn enemy", localization).first?.canNavigate == true)
precondition(search.search("malaise", localization).first?.canNavigate == false)
let startingBiome = model.live!.encounter!
model.revealMap(in: startingBiome)
wait("map is revealed") { model.canEditEncounter && model.live?.encounter?.mapRevealed == true }
model.spawnEnemy("FixtureEnemy", elite: true, in: startingBiome)
wait("observed elite enemy") { model.canEditEncounter && model.lastSpawnedEnemy?.elite == true }
model.clearEncounterRoom(startingBiome)
wait("observed room clear") { model.canEditEncounter && model.lastClearedEnemies == 2 && model.lastSpawnedEnemy == nil }
model.takeExit("T_Courtyard", from: startingBiome)
wait("travel request acknowledged while still in initial biome") { model.travelDestination == "T_Courtyard" }
precondition(!model.canEditEncounter && model.live?.encounter?.levelId == "PrisonStart")
write("enter-passage")
wait("periodic read observes arrival") { model.canEditEncounter && model.live?.encounter?.levelId == "T_Courtyard" }
precondition(model.travelDestination == nil && model.lastClearedEnemies == nil)
precondition(search.search("spawn enemy", localization).first?.canNavigate == false)

let oldScope = model.targetScope
precondition(model.spawnableEquipment.contains("OwnedEquipment") && !model.spawnableEquipment.contains("UnownedEquipment"))
model.toggle(.lifeLock)
wait("game confirmed health lock") { model.canMutate && model.enabled(.lifeLock) }
model.spawnEquipment("FixtureSword", level: 3)
wait("known action rejection") { session.currentStatus.errorCode == "spawn_unavailable" }
precondition(model.connected && model.enabled(.lifeLock))
write("hold-observation")
wait("a periodic observation is held") {
    FileManager.default.fileExists(atPath: home.appendingPathComponent("observation-held").path)
}
precondition(model.canMutate && session.currentStatus.errorCode == "spawn_unavailable")
precondition(model.change(.money, value: .integer(76)))
precondition(!model.change(.cells, value: .integer(9)))
try FileManager.default.removeItem(at: home.appendingPathComponent("hold-observation"))
wait("queued foreground edit sends once after read") {
    model.canMutate && model.field(.money)?.value == .integer(76)
}
precondition(model.change(.money, value: .integer(75)))
wait("restore fixture money for later tests") { model.canMutate && model.field(.money)?.value == .integer(75) }

context.performConnectionAction()
wait("disconnect disabled active effects") { !model.connected && model.detachedByUser && model.hostActionsEnabled }
precondition(FileManager.default.fileExists(atPath: home.appendingPathComponent("disable-effects").path))
context.performConnectionAction()
wait("manual connect reacquired the same process") { model.canMutate && !model.enabled(.lifeLock) }
precondition(!model.change(.money, value: .integer(200), scope: oldScope))
precondition(model.field(.money)?.value == .integer(75))

let staleRunScope = model.targetScope
let heldMarker = home.appendingPathComponent("observation-held")
try FileManager.default.removeItem(at: heldMarker)
write("hold-observation")
wait("a new periodic read is held before changing runs") {
    FileManager.default.fileExists(atPath: heldMarker.path)
}
precondition(model.change(.money, value: .integer(200), scope: staleRunScope))
write("new-run")
try FileManager.default.removeItem(at: home.appendingPathComponent("hold-observation"))
wait("a queued edit does not cross into a new run in the same process") {
    model.live?.runId == 2 && model.targetScope != staleRunScope && model.canMutate
}
precondition(!FileManager.default.fileExists(atPath: home.appendingPathComponent("reported").path))
precondition(model.field(.money)?.value == .integer(75))

write("lose-reply")
model.spawnEquipment("FixtureSword", level: 3)
wait("lost action results block the existing target lifetime") { session.currentStatus.requiresTargetRestart }
precondition(!model.canMutate && !model.connected)
let restartCard = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
precondition(restartCard.primaryActionTitleKey == "deadcells.status.restartRequired")
precondition(!restartCard.primaryActionEnabled)

var stopped = false
context.beginTermination()
context.prepareForTermination { stopped = true }
wait("backend shutdown") { stopped && !session.isStarted }
print("deadcells_model_flow_ok")
"""


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-model-") as td:
        root = Path(td)
        source = root / "main.swift"
        source.write_text("import AppKit\nimport Foundation\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = root / "model-flow"
        compile_swift_test(games=("deadcells",), harness_sources=[source], output=binary, cwd=ROOT)

        worker = root / "worker.py"
        worker.write_text(f"BACKEND_ROOT = {str(ROOT / 'Backend')!r}\n" + WORKER, encoding="utf-8")
        home = root / "home"
        game = home / "Library/Application Support/Steam/steamapps/common/Dead Cells"
        save = game / "save/dc_options.json"
        save.parent.mkdir(parents=True)
        save.write_text('{"savedAssistMode":{"revealMap":false,"enemyHealth":1},"keyBindings":[17]}', encoding="utf-8")
        (game / "res.pak").write_bytes(
            workshop_pak(
                "data.cdb",
                json.dumps({
                    "sheets": [
                        {"name": "hero", "lines": [{"id": "fixture", "props": {"heroLife": 100}}]},
                        {"name": "item", "lines": [{"id": "FixtureSword", "name": "Fixture Sword",
                                                   "group": 4, "droppable": True},
                                                  {"id": "FixtureMutation", "name": "Fixture Mutation", "group": 12},
                                                  {"id": "OwnedEquipment", "group": 6, "droppable": True,
                                                   "dlc": "TheBadSeed"},
                                                  {"id": "UnownedEquipment", "group": 6, "droppable": True,
                                                   "dlc": "Purple"}]},
                        {"name": "affix", "lines": [{"id": "FixtureAffix", "group": 2, "desc": "Fixture effect"}]},
                        {"name": "level", "lines": [
                            {"id": "PrisonStart", "group": 0, "mobs": ["FixtureEnemy"],
                             "nextLevels": [{"level": "T_Courtyard"}]},
                            {"id": "T_Courtyard", "group": 1},
                        ]},
                        {"name": "mob", "lines": [
                            {"id": "FixtureEnemy", "group": 0, "active": True, "canBeElite": True},
                        ]},
                    ]
                }).encode(),
            )
        )
        env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "MGT_MODULE_RESOURCES_ROOT": str(root)}
        result = launch_fixture(
            [str(binary), str(worker), sys.executable, str(home)], journey="deadcells.model_flow",
            budgets={"deadcells.model_flow": 60.0}, cwd=ROOT, env=env, capture_output=True, text=True,
        )
        if result.returncode != 0:
            raise SystemExit(result.stdout + result.stderr)
        assert "deadcells_model_flow_ok" in result.stdout
        assert json.loads(save.read_bytes()) == {"savedAssistMode": {"revealMap": False, "enemyHealth": 0.5},
                                                  "keyBindings": [17]}
    print("deadcells_model_flow_ok")


if __name__ == "__main__":
    main()
