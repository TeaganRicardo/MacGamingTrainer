"""Exercise the real Dead Cells workbench without a game, real profile or foreground input."""
import json
import os
import shutil
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
if sys.platform != "darwin":
    raise SystemExit(0)

from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint
from test_deadcells_model_flow import WORKER, workshop_pak

ROOT = Path(__file__).resolve().parents[1]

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
    session: session, backendScriptURL: URL(fileURLWithPath: args[1]),
    logSink: TrainerLogSink(url: home.appendingPathComponent("test.log")),
    targetMonitor: monitor, localization: localization
)
let model = context.model
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.finishLaunching()
enableNativeAccessibility()
model.numericControlsExpanded = true
struct FixtureWorkbench: View {
    @ObservedObject var context: TrainerGameContext<DeadCellsGameModule>
    @EnvironmentObject var localization: TrainerLocalizationStore

    var body: some View {
        ScrollView {
            DeadCellsGameModule.makeContent(model: context.model)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.trainerManagementGroups, context.managementGroups(localization: localization))
        }
    }
}
let host = NSHostingView(rootView: FixtureWorkbench(context: context).environmentObject(localization))
let window = NSPanel(contentRect: NSRect(x: -4800, y: 20, width: 760, height: 2400),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.contentView = host
window.orderBack(nil)

func wait(_ label: String, until ready: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !ready() && Date() < deadline {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.015))
    }
    guard ready() else { fail(label) }
}
func fail(_ reason: String) -> Never {
    let controls = nativeAccessibilityControls(host).filter { ["AXButton", "AXPopUpButton"].contains($0.role) }
    let tree = controls.map { "\($0.role ?? "-"): \($0.label ?? "-") = \($0.valueText ?? "-") enabled=\($0.enabled)" }
    FileHandle.standardError.write(Data(([reason] + tree).joined(separator: "\n").utf8))
    exit(1)
}
func settle() {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    host.layoutSubtreeIfNeeded()
}
func mark(_ name: String) { try! Data().write(to: home.appendingPathComponent(name)) }
func fields(in view: NSView) -> [NSTextField] {
    if let field = view as? NSTextField { return [field] }
    return view.subviews.flatMap { fields(in: $0) }
}
func button(_ label: String) -> NativeAccessibilityControl? {
    namedNativeControl(host, role: "AXButton", name: label)
}
func press(_ label: String) {
    wait("action did not become available: " + label) { button(label)?.enabled == true }
    guard button(label)?.press() == true else { fail("native AX press failed: " + label) }
}
func containsText(_ text: String) -> Bool {
    nativeAccessibilityControls(host).contains { $0.text == text || $0.label == text }
}
let keys = ["deadcells.mutation.add", "deadcells.affix.add", "deadcells.live.spawnEquipment",
            "deadcells.encounter.reveal", "deadcells.encounter.travel", "deadcells.encounter.spawn",
            "deadcells.encounter.clear"]
var orderBySize: [String: [String]] = [:]
func check(_ phase: String, enabled: Set<String> = []) {
    for language in [TrainerPresentationLanguage.en, .zhCN] {
        localization.language = language
        for width: CGFloat in [760, 1100] {
            window.setContentSize(NSSize(width: width, height: 2400))
            settle()
            let tree = nativeAccessibilityControls(host)
            for key in ["host.manage.daily", "host.saveManagement", "host.shortcutSettings"] {
                let label = localization.string(key)
                guard label != key, tree.contains(where: { $0.label == label || $0.text == label }) else {
                    fail("shared management label did not render: \(key)")
                }
            }
            var found: [String: NativeAccessibilityControl] = [:]
            for key in ["deadcells.live.noObservation", "deadcells.mutation.equipped", "deadcells.affix.catalog",
                        "deadcells.encounter.currentBiome"] where localization.string(key) == key {
                fail("untranslated module key " + key)
            }
            let whereTested = "\(phase) / \(language.rawValue) / \(width)"
            for key in keys {
                let title = localization.string(key)
                guard let node = tree.first(where: { $0.role == "AXButton" && $0.label == title }),
                      node.enabled == enabled.contains(key), !node.frame.isEmpty else {
                    fail("missing, unlaid-out or wrong availability for \(key) at \(whereTested)")
                }
                found[key] = node
            }
            let order = keys.sorted { found[$0]!.frame.midY > found[$1]!.frame.midY }
            let size = "\(language.rawValue) / \(width)"
            if let baseline = orderBySize[size], order != baseline { fail("action order changed at \(whereTested)") }
            orderBySize[size] = order
            let unavailableRun = ["stopped", "external", "menu"].contains(phase)
            if unavailableRun {
                let pickers = tree.filter { $0.role == "AXPopUpButton" && $0.enabled }
                for key in ["deadcells.mutation.catalog", "deadcells.affix.catalog", "deadcells.live.equipment",
                            "deadcells.encounter.enemies"] {
                    guard pickers.contains(where: { $0.label == localization.string(key) }) else {
                        fail("missing browsable \(key) at \(whereTested)")
                    }
                }
            }
            guard containsText(localization.string(unavailableRun ? "deadcells.live.noObservation" : "deadcells.mutation.none"))
                else { fail("unknown and empty observations must remain distinct at \(whereTested)") }
            for key in ["deadcells.mutation.remove", "deadcells.affix.remove"] {
                guard button(localization.string(key)) == nil else {
                    fail("empty roster showed a removal action at \(whereTested)")
                }
            }
            let speed = localization.string(DeadCellsRunField.gameSpeed.titleKey)
            let speedAvailable = !unavailableRun && phase != "unsupported-speed"
            guard fields(in: host).contains(where: { $0.accessibilityLabel() == speed && $0.isEnabled == speedAvailable })
                else { fail("speed input did not follow the field capability at \(whereTested)") }
            let timer = localization.string(DeadCellsRunField.gameTimeS.titleKey)
            guard fields(in: host).contains(where: { $0.accessibilityLabel() == timer && !$0.isEnabled })
                else { fail("run clock looked editable at \(whereTested)") }
            let malaise = localization.string(DeadCellsRunField.heroInfection.titleKey)
            guard fields(in: host).contains(where: { $0.accessibilityLabel() == malaise && !$0.isEnabled && !$0.bounds.isEmpty })
                else { fail("missing disabled Malaise editor at \(whereTested)") }
            for id in ["saveEditor", "saveManagement", "deadcells-workshop", "shortcuts", "diagnostics"] {
                let identifier = "trainer.management." + id
                guard tree.contains(where: { $0.identifier == identifier && $0.enabled && !$0.frame.isEmpty }) else {
                    fail("offline-safe tool was hidden or disabled at \(whereTested): \(id)")
                }
            }
            let secondRow = [DeadCellsRunField.healings, .brutalityTier, .tacticTier, .survivalTier]
            let allFields = fields(in: host)
            let baselines = secondRow.compactMap { field in
                allFields.first(where: { $0.accessibilityLabel() == localization.string(field.titleKey) })
                    .map { $0.convert($0.bounds, to: host).midY }
            }
            guard baselines.count == secondRow.count, baselines.max()! - baselines.min()! <= 1 else {
                fail("expanded stat cards do not share a baseline at \(whereTested): \(baselines)")
            }
            let rightEdges = found.values.map(\.frame.maxX)
            guard rightEdges.max()! - rightEdges.min()! <= 2 else {
                fail("picker and action columns drifted at \(whereTested): \(found.mapValues { $0.frame.maxX })")
            }
        }
    }
}
wait("load synthetic catalog") { model.backendReady && model.catalog != nil && model.hostActionsEnabled }
check("stopped")
target = TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 9000)
monitor.refresh()
check("external")
target = TrainerTargetObservation(isRunning: false, launchGeneration: 1)
monitor.refresh()
wait("usable launch card after external exit") { context.connectionStatusCard(onLaunch: model.launchActionFromHost).primaryActionEnabled }
context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
wait("fixture main menu") { model.connected && model.live?.phase == .waiting }
check("menu")
target = TrainerTargetObservation(isRunning: true, launchGeneration: 2, processIdentifier: 4141)
monitor.refresh()
mark("enter-run")
wait("workbench reads compatible affixes") {
    guard let item = model.equipment(in: .weapon1) else { return false }
    return model.canMutate && model.compatibleAffixes(for: item) == ["FixtureAffix"]
}
let live: Set<String> = ["deadcells.mutation.add", "deadcells.affix.add", "deadcells.live.spawnEquipment",
                         "deadcells.encounter.reveal", "deadcells.encounter.spawn", "deadcells.encounter.clear"]
check("ready", enabled: live)
for language in [TrainerPresentationLanguage.en, .zhCN] {
    localization.language = language
    settle()
    let mutation = model.catalog!.itemName("FixtureMutation", language: language)
    press(localization.string("deadcells.mutation.add"))
    wait("observed mutation displayed in roster") { model.live?.mutations == ["FixtureMutation"] && containsText(mutation) }
    press(localization.string("deadcells.mutation.remove") + " " + mutation)
    wait("observed mutation removed") { model.live?.mutations == [] }
    let affixNames = model.catalog!.affixes!.first { $0.id == "FixtureAffix" }!.names
    let affix = affixNames[language.rawValue] ?? affixNames["en"] ?? "FixtureAffix"
    press(localization.string("deadcells.affix.add"))
    wait("observed equipment affix displayed in roster") { model.equipment(in: .weapon1)?.affixes == ["FixtureAffix"] && containsText(affix) }
    press(localization.string("deadcells.affix.remove") + " " + affix)
    wait("observed affix removed") { model.equipment(in: .weapon1)?.affixes == [] }
    press(localization.string("deadcells.encounter.spawn"))
    let names = model.catalog!.enemies!.first { $0.id == "FixtureEnemy" }!.names
    let enemy = names[language.rawValue] ?? names["en"] ?? "FixtureEnemy"
    let receipt = localization.string("deadcells.encounter.spawned", arguments: [enemy])
    wait("confirmed spawn receipt") { model.lastSpawnedEnemy?.id == "FixtureEnemy" && containsText(receipt) }
    press(localization.string("deadcells.encounter.clear"))
    let cleared = localization.string("deadcells.encounter.cleared", arguments: ["2"])
    wait("confirmed clear replaces spawn receipt") { model.lastClearedEnemies == 2 && containsText(cleared) && !containsText(receipt) }
}
let clear = localization.string("deadcells.encounter.clear")
mark("deny-clear")
press(clear)
wait("a rejected action discards the previous receipt") {
    model.canEditEncounter && model.lastClearedEnemies == nil
}
guard !containsText(localization.string("deadcells.encounter.cleared", arguments: ["2"]))
    else { fail("old clear success remained visible after rejection") }
try! FileManager.default.removeItem(at: home.appendingPathComponent("deny-clear"))
press(clear)
wait("clear produces a new receipt after retry") { model.lastClearedEnemies == 2 }
let lastScene = model.live?.encounter?.sceneId
let lastScope = model.targetScope
mark("new-run")
mark("omit-speed")
wait("a new run can reuse the scene identifier") {
    model.targetScope != lastScope && model.live?.encounter?.sceneId == lastScene
        && model.field(.gameSpeed) == nil && model.canMutate
}
guard model.lastClearedEnemies == nil && model.lastSpawnedEnemy == nil
    else { fail("encounter receipts survived the run that owned them") }
check("unsupported-speed", enabled: live)
precondition(model.searchBlockReason(for: DeadCellsRunField.gameSpeed.titleKey) == "deadcells.live.valueUnavailable")
try! FileManager.default.removeItem(at: home.appendingPathComponent("omit-speed"))
mark("enter-passage")
wait("noncombat passage") { model.canEditEncounter && !model.encounterOffersCombat && model.canEdit(.gameSpeed) }
check("passage", enabled: live.subtracting(["deadcells.encounter.spawn", "deadcells.encounter.clear"]))
window.orderOut(nil)
context.beginTermination()
var stopped = false
context.prepareForTermination { stopped = true }
wait("fixture ended") { stopped }
print("deadcells_workbench_native_ok")
"""


def write_test_catalog(home: Path) -> None:
    game = home / "Library/Application Support/Steam/steamapps/common/Dead Cells"
    game.mkdir(parents=True)
    sheets = {
        "hero": [{"id": "fixture", "props": {"heroLife": 100}}],
        "item": [
            {"id": "FixtureSword", "name": "Fixture Sword", "group": 4, "droppable": True},
            {"id": "FixtureMutation", "name": "Fixture Mutation", "group": 12},
        ],
        "affix": [{"id": "FixtureAffix", "group": 2, "desc": "Fixture effect"}],
        "level": [
            {"id": "PrisonStart", "group": 0, "mobs": ["FixtureEnemy"], "nextLevels": [{"level": "T_Courtyard"}]},
            {"id": "T_Courtyard", "group": 1},
        ],
        "mob": [{"id": "FixtureEnemy", "group": 0, "active": True, "canBeElite": True}],
    }
    data = json.dumps({"sheets": [{"name": key, "lines": items} for key, items in sheets.items()]}).encode()
    (game / "res.pak").write_bytes(workshop_pak("data.cdb", data))


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-dc-workbench-native-") as folder:
        root = Path(folder)
        home, tmp = root / "home", root / "tmp"
        tmp.mkdir()
        write_test_catalog(home)
        for language in ("en", "zh-CN"):
            lproj = root / f"{language}.lproj"
            lproj.mkdir()
            shutil.copy2(ROOT / "Resources/Localization" / lproj.name / "Host.strings", lproj / "Host.strings")
        worker = root / "worker.py"
        worker.write_text(f"BACKEND_ROOT={str(ROOT / 'Backend')!r}\n" + WORKER, encoding="utf-8")
        source = root / "main.swift"
        source.write_text("import AppKit\nimport Foundation\nimport SwiftUI\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = root / "workbench-native"
        compile_swift_test(games=("deadcells",), harness_sources=[source, ROOT / "tests/fixtures/swift/NativeAccessibility.swift"],
                           output=binary, cwd=ROOT)
        env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home),
               "TMPDIR": str(tmp), "MGT_MODULE_RESOURCES_ROOT": str(root)}
        result = launch_fixture([str(binary), str(worker), FixtureWorker(sys.executable), str(home)],
                                journey="deadcells.workbench_native", provisional=True, cwd=ROOT, env=env,
                                capture_output=True, text=True)
        if result.returncode != 0:
            raise SystemExit(result.stdout + result.stderr)
        assert "deadcells_workbench_native_ok" in result.stdout
        print("deadcells_workbench_native_ok")


if __name__ == "__main__":
    main()
