"""Dead Cells first journey before launch: Host context, model and real backend.

The player can set desired values and profiles, discover the Save tools, and
use Workshop while live actions and observations are disconnected.
"""

import json
import os
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from build_swift_worker import build_worker  # noqa: E402
from cheat_catalog_contract import catalog_rows_contract  # noqa: E402
from deadcells_flow_journey_budgets import JOURNEY_BUDGETS  # noqa: E402
from fixtures.offline_contract import DEFAULTS  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test, main_actor_entrypoint  # noqa: E402

JOURNEY = r"""
func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func wait(_ message: String, for predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !predicate() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    if !predicate() { fail(message) }
}

NSApplication.shared.setActivationPolicy(.accessory)
let args = CommandLine.arguments
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
localization.language = .en
let session = TrainerBackendSession(client: BackendClient(process:
    BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])))
let shortcutDefaults = InMemoryDefaults()
let speedKey = "deadcells.shortcut.decreaseGameSpeed"
let layoutKey = "deadcells.shortcut.layoutVersion"
let legacySpeed = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.commandModifier, keyLabel: "F3")
shortcutDefaults.set(legacySpeed.payload, forKey: speedKey)
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session,
    backendScriptURL: URL(fileURLWithPath: args[2]),
    logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3]).appendingPathComponent("trainer.log")),
    localization: localization,
    makeModel: { DeadCellsModel(services: $0, defaults: shortcutDefaults as InMemoryDefaults) }
)
let model = context.model
wait("the backend did not start") { model.hostActionsEnabled }

// A partial settings report must never commit a draft in another section.
let settingsProbe = DeadCellsDesiredSettings()
settingsProbe.apply(["gameSpeed": 1.75, "infiniteHealth": true])
settingsProbe.apply(["infiniteHealth": false])
precondition(!settingsProbe.infiniteHealth && settingsProbe.acknowledgedGameSpeed == 1.75)
precondition(settingsProbe.acknowledgedSettings?["gameSpeed"] == nil)
model.equipment.equipmentSearch = "Ice"
model.runSelection.selectedMutationToAdd = "test"
model.applyBackendPayload(["diagnostics": ["checks": [[String: Any]]()]])
precondition(model.equipment.equipmentSearch == "Ice" && model.runSelection.selectedMutationToAdd == "test")
model.runSelection.clear()
precondition(model.equipment.equipmentSearch == "Ice" && model.runSelection.selectedMutationToAdd == nil)
model.equipment.equipmentSearch = ""

// Direct attachable mode: starting the trainer alone must not show it connected.
if model.connectionMode != .attachable || model.connected {
    fail("Dead Cells should offer an attachable connection and start disconnected")
}

// Health, Cells and Gold give the same reason in the page and in search.
let liveReason = localization.string(model.liveValueUnavailableReason)
if liveReason == model.liveValueUnavailableReason.key { fail("the module string table did not resolve") }
guard let search = DeadCellsGameModule.workbenchSearch(model: model) else { fail("search is missing") }
let results = search.search("", localization)
verifyCheatCatalog(searchIDs: results.map(\.id))
guard DeadCellsCheats.refreshShop.icon != DeadCellsCheats.restockShop.icon,
      DeadCellsCheats.infiniteFlasks.icon != DeadCellsCheats.refillFlasks.icon,
      DeadCellsCheats.infiniteAmmo.icon == DeadCellsWorkbench.ammo.icon,
      DeadCellsShortcutAction.restockShop.icon == DeadCellsCheats.restockShop.icon else {
    fail("workbench and shortcut glyphs must preserve the action or shared resource")
}
guard let workshop = results.first(where: { $0.id == "deadcells.search.workshop" }),
      workshop.isAvailable == model.hostActionsEnabled, workshop.canNavigate,
      workshop.sectionID == DeadCellsWorkbenchSection.management.id,
      !results.contains(where: { $0.id == "deadcells.search.goldMultiplier" }) else {
    fail("Workshop search or unimplemented destination")
}
for id in ["health", "cells", "gold"] {
    guard let result = results.first(where: { $0.id == "deadcells.search.\(id)" }) else { fail("no \(id) result") }
    if result.isAvailable || result.unavailableReason != liveReason { fail("\(id) is not unavailable: \(result)") }
}
if !search.search("Gold", localization).contains(where: { $0.id == "deadcells.search.gold" }) {
    fail("Gold is not found by its English name")
}

// Workbench rows stay discoverable and unavailable on the page before launch.
let offlineIDs = Set(DeadCellsCheats.catalog.definitions.filter {
    $0.kind == .toggle || $0.kind == .value
}.map(\.id))
for function in DeadCellsWorkbench.all {
    let matches = results.filter { $0.id == "deadcells.search.\(function.id)" }
    guard matches.count == 1, let result = matches.first else { fail("\(function.id) needs one search result") }
    if result.icon != function.icon { fail("search icon mismatch for \(function.id)") }
    if result.isAvailable != offlineIDs.contains(function.id) || !result.canNavigate
        || (!result.isAvailable && result.unavailableReason?.isEmpty != false)
        || result.sectionID != function.section.id {
        fail("\(function.id) search result is wrong: \(result)")
    }
    if function.section == .runActions && DeadCellsCheats.catalog.definition(id: function.id)?.kind == .oneShot {
        let reason = model.runActionUnavailableReason(function.id).map { localization.string($0) }
        guard result.unavailableReason == reason else {
            fail("\(function.id) disagreed with its Run Action")
        }
    }
}
if results.contains(where: { $0.id.hasPrefix("deadcells.search.saveEditor.") }) {
    fail("Search exposed a Save Editor field that is not mounted in the workbench")
}
// Search reveals a value under Expand.
if model.settings.numericControlsExpanded { fail("Values must start collapsed") }
results.first(where: { $0.id == "deadcells.search.brutality" })?.onNavigate()
if !model.settings.numericControlsExpanded { fail("search did not expand Values for Brutality") }
model.settings.numericControlsExpanded = false
// Resolve dynamic keys for every shipped destination in both languages.
let workbench = DeadCellsWorkbench.self
let withAction = workbench.mutations + workbench.progressionActions
    + workbench.equipment
var keys = workbench.all.map(\.titleKey) + workbench.all.compactMap(\.detailKey)
keys += withAction.map { $0.titleKey + ".action" }
keys += DeadCellsCheats.runActions.map { $0.label.rawKey + ".action" }
keys += DeadCellsCheats.catalog.definitions.compactMap { $0.help?.rawKey }
keys += ["deadcells.status.notLoaded"]
for language in [TrainerPresentationLanguage.en, .zhCN] {
    localization.language = language
    for key in keys where localization.string(key) == key {
        fail("\(key) has no \(language.rawValue) text")
    }
}
localization.language = .en

// Desired settings stay editable while disconnected, from the page and search.
for cheat in DeadCellsCheats.catalog.definitions where cheat.kind != .oneShot {
    guard let result = results.first(where: { $0.id == "deadcells.search.\(cheat.id)" }), result.isAvailable else {
        fail("\(cheat.id) is not available in search")
    }
}
// This window contains Values only: a same-named switch in Common Controls cannot
// accidentally make the assertions pass. No game or live observation is required.
enableNativeAccessibility()
let metricWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 1200),
                            styleMask: [.titled], backing: .buffered, defer: false)
metricWindow.isReleasedWhenClosed = false
let metricHost = NSHostingView(rootView: DeadCellsValuesSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
metricWindow.contentView = metricHost
func metricToggle(_ feature: TrainerCheatDefinition) -> NativeAccessibilityControl? {
    metricHost.layoutSubtreeIfNeeded()
    return namedNativeControl(metricHost, role: "AXCheckBox", name: feature.label.resolve(using: localization))
}
func metricOn(_ feature: TrainerCheatDefinition) -> Bool? {
    guard let toggle = metricToggle(feature) else { return nil }
    return (toggle.object.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? NSNumber)?.boolValue
}
model.settings.numericControlsExpanded = true
for lang in [TrainerPresentationLanguage.en, .zhCN] {
    localization.language = lang
    for feature in [DeadCellsCheats.infiniteHealth, DeadCellsCheats.infiniteCells, DeadCellsCheats.infiniteGold,
                    DeadCellsCheats.infiniteFlasks, DeadCellsCheats.noMalaise, DeadCellsCheats.freezeTimer] {
        wait("Values shows the shared effect, not an inert fixed lock: " + feature.id) {
            metricToggle(feature)?.enabled == true && metricOn(feature) == false
        }
    }
}
localization.language = .en
model.settings.numericControlsExpanded = false
let keepFull = DeadCellsCheats.infiniteHealth
wait("Health shortcut is mounted in English") { metricToggle(keepFull)?.enabled == true }
guard metricToggle(keepFull)?.press() == true else { fail("cannot pre-arm Keep Health Full from Values") }
guard model.featurePresentation(keepFull).trainerControlState(using: .standard, localization: localization).isOn else {
    fail("Values did not change the shared pending choice")
}
wait("acknowledged pre-arm is checked in Values") { !model.busy && model.settings.infiniteHealth && metricOn(keepFull) == true }
model.toggle(keepFull)
wait("turning the same feature off clears Values") { !model.busy && !model.settings.infiniteHealth && metricOn(keepFull) == false }
// Queue offline edits in a single turn, before any worker reply can be applied.
model.setInfiniteHealth(true)
model.setInfiniteHealth(false)
model.setInfiniteHealth(true)
model.setLocalMultiplier(.movementSpeed, 1.25)
model.setLocalMultiplier(.movementSpeed, 1.5)
model.setCellsMultiplier(4)
let queuedHealth = TrainerFeaturePresentation(
    enabled: true, supported: true, connected: false, active: false, dormant: false,
    activationPending: true, canActivate: false, canEditDesired: true, unavailableReason: nil
)
guard !model.settings.infiniteHealth, model.featurePresentation(DeadCellsCheats.infiniteHealth) == queuedHealth,
      model.localMultiplier(.movementSpeed) == 1.5, model.cellsMultiplier == 4 else {
    fail("queued edits were lost or prematurely acknowledged")
}
wait("Infinite Health was not acknowledged") { model.settings.infiniteHealth && !model.busy }
// Desired is not observed: the toggle shows the player's choice, never an active cheat.
wait("the acknowledged queued choice is visible in Values") { metricOn(keepFull) == true }
let health = model.featurePresentation(DeadCellsCheats.infiniteHealth)
let desiredOnly = TrainerFeaturePresentation(
    enabled: true, supported: true, connected: false, active: false, dormant: false,
    activationPending: false, canActivate: false, canEditDesired: true, unavailableReason: nil
)
if health != desiredOnly { fail("Infinite Health presentation is \(health)") }
guard model.localMultiplier(.movementSpeed) == 1.5, model.cellsMultiplier == 4 else {
    fail("settlement crossed settings")
}

model.toggleLiveFeature("infiniteGold")
wait("Infinite Gold prelaunch choice was not acknowledged") { model.liveTogglePresentation("infiniteGold") == desiredOnly && !model.busy }
guard let movementShortcut = model.runShortcutText("freeMovement"),
      movementShortcut != model.runShortcutText("noKnockback") else { fail("Free Movement is missing its own Run Actions shortcut") }
guard let revealShortcut = model.runShortcutText("revealHidden"),
      revealShortcut != model.runShortcutText("unlimitedJumps") else { fail("Reveal Hidden needs its own shortcut") }
model.toggleLiveFeature("revealHidden")
wait("Reveal Hidden did not stage offline") { model.liveTogglePresentation("revealHidden") == desiredOnly && !model.busy }
model.toggleLiveFeature("freeMovement")
wait("Free Movement prelaunch choice was not acknowledged") { model.liveTogglePresentation("freeMovement") == desiredOnly && !model.busy }
guard let doorShortcut = model.runShortcutText("ignoreDoorConditions"),
      let portalShortcut = model.runShortcutText("activateTeleporters"),
      doorShortcut != movementShortcut, portalShortcut != model.runShortcutText("revealMap") else {
    fail("Traversal shortcuts are missing or overlap")
}
model.toggleLiveFeature("ignoreDoorConditions")
wait("Door setting was not staged independently") {
    model.liveTogglePresentation("ignoreDoorConditions") == desiredOnly && !model.busy
}
model.toggleLiveFeature("invincibility")
model.toggleLiveFeature("infiniteFlasks")
wait("the aliased settings were not acknowledged") {
    !model.busy && model.liveTogglePresentation("invincibility") == desiredOnly
        && model.liveTogglePresentation("infiniteFlasks") == desiredOnly
}
model.toggleFreezeTimer()
wait("Freeze Timer prelaunch choice was not acknowledged") { model.freezeTimerPresentation == desiredOnly && !model.busy }

model.setLocalMultiplier(.movementSpeed, 1.75)
wait("Movement Speed was not staged independently") {
    !model.busy && model.localMultiplier(.movementSpeed) == 1.75 && model.gameSpeed == 1.0
}
model.setLocalMultiplier(.movementSpeed, 3.1)
if model.localMultiplier(.movementSpeed) != 1.75 { fail("Movement Speed above the visible range was sent") }

model.setLocalMultiplier(.damageMultiplier, 2.25)
wait("Damage Multiplier was not staged independently") {
    !model.busy && model.localMultiplier(.damageMultiplier) == 2.25
        && model.localMultiplier(.movementSpeed) == 1.75 && model.gameSpeed == 1.0
}
model.setLocalMultiplier(.damageMultiplier, 3.1)
if model.localMultiplier(.damageMultiplier) != 2.25 { fail("Out-of-range Damage Multiplier was sent") }

model.setCellsMultiplier(20)
wait("Enemy Cell Drops did not stage offline") { !model.busy && model.cellsMultiplier == 20 }
model.setCellsMultiplier(21)
if model.cellsMultiplier != 20 { fail("Out-of-range enemy cell drops were sent") }

if !model.setGameSpeed(2.5) { fail("Game Speed 2.5 was not sent") }
wait("Game Speed was not acknowledged") { model.settings.acknowledgedGameSpeed == 2.5 && !model.busy }
if model.setGameSpeed(10.5) { fail("Game Speed outside 0.25...3 was sent") }

model.setDropChance("blueprintDropChance", 20)
wait("Blueprint drop chance is staged offline") { !model.busy && model.dropChance("blueprintDropChance") == 20 }
model.setDropChance("blueprintDropChance", -1)
wait("Stock blueprint drop is restored") { !model.busy && model.dropChance("blueprintDropChance") == -1 }

let lootChances = ["equipmentDropChance": 0, "extraFoodDropChance": 57, "extraGemDropChance": 100]
for (field, percent) in lootChances { model.setDropChance(field, percent) }
wait("Loot probabilities were not staged independently") {
    !model.busy && lootChances.allSatisfy { model.dropChance($0.key) == $0.value }
}

// Unversioned overrides survive both startup and a second load.
guard model.shortcutText(.decreaseGameSpeed) == legacySpeed.displayText,
      shortcutDefaults.integer(forKey: layoutKey) == 1,
      DeadCellsShortcutStore(defaults: shortcutDefaults).chord(.decreaseGameSpeed) == legacySpeed
else { fail("lost unversioned speed binding") }
shortcutDefaults.set(2, forKey: layoutKey)
model.resetShortcuts()
model.applyBackendPayload(["shortcuts": ["_layoutVersion": 1]])
guard model.shortcutEditingUnavailableKey == "host.hotkeys.layoutUnavailable",
      model.profileSection.warning?.key == "host.hotkeys.layoutUnavailable",
      model.setShortcut(.decreaseGameSpeed, chord: legacySpeed) == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
      shortcutDefaults.integer(forKey: layoutKey) == 2,
      HotkeyChord(payload: shortcutDefaults.object(forKey: speedKey) as Any) == legacySpeed
else { fail("future local layout was writable or missing its warning") }
shortcutDefaults.set(1, forKey: layoutKey)
model.profileSection.clearWarning()

// The sheet help must describe saved settings, not just the original two controls.
let helpKey = "deadcells.profile.explanation"
let profileHelp: [(TrainerPresentationLanguage, String)] = [
    (.en, "A profile saves feature toggles, speed and other multipliers, drop rates, and shortcuts. It does not save run progress."),
    (.zhCN, "配置保存功能开关、速度和其他倍率、掉落概率及快捷键，不保存本局进度。"),
]
for (language, expected) in profileHelp {
    localization.language = language
    if localization.string(helpKey) != expected { fail("Profile help misstates what is saved for \(language)") }
}
localization.language = .en

// A profile keeps the settings and shortcuts; Disable All resets the settings.
var saved: Bool?
model.saveProfile("Speedrun") { saved = $0 }
precondition(model.profileSection.activity.busy == model.busy, "profile loading diverged from the coordinator")
wait("the profile was not saved") { saved == true && model.profileSection.entries.map(\.name) == ["Speedrun"] }
let savedSpeedDown = model.shortcutText(.decreaseGameSpeed)
let changedSpeedDown = HotkeyChord(
    keyCode: 3, modifiers: HotkeyChord.commandModifier | HotkeyChord.shiftModifier, keyLabel: "F"
)
if model.setShortcut(.decreaseGameSpeed, chord: changedSpeedDown) != .applied { fail("the shortcut was not set") }
if model.shortcutText(.decreaseGameSpeed) == savedSpeedDown { fail("the shortcut did not change") }
model.disableAll()
wait("Disable All did not reset") {
    !model.settings.infiniteHealth && !model.liveTogglePresentation("freeMovement").enabled
        && model.localMultiplier(.movementSpeed) == 1.0 && model.localMultiplier(.damageMultiplier) == 1.0
        && model.cellsMultiplier == 1
        && lootChances.keys.allSatisfy { model.dropChance($0) == -1 }
        && model.settings.acknowledgedGameSpeed == 1.0 && !model.busy
}
wait("Disable All clears the Values shortcut") { metricOn(keepFull) == false }
model.saveProfile("Stock") { saved = $0 }
wait("the second profile was not saved") { saved == true && Set(model.profileSection.entries.map(\.name)) == ["Speedrun", "Stock"] }
model.loadProfile("Speedrun")
wait("the profile did not restore the settings and shortcut") {
    model.settings.infiniteHealth && model.liveTogglePresentation("infiniteGold") == desiredOnly
        && model.liveTogglePresentation("freeMovement") == desiredOnly
        && model.localMultiplier(.movementSpeed) == 1.75 && model.localMultiplier(.damageMultiplier) == 2.25
        && model.cellsMultiplier == 20
        && lootChances.allSatisfy { model.dropChance($0.key) == $0.value }
        && model.freezeTimerPresentation == desiredOnly && model.settings.acknowledgedGameSpeed == 2.5 && !model.busy
        && model.shortcutText(.decreaseGameSpeed) == savedSpeedDown
}

wait("restoring the saved profile restores the Values shortcut") { metricOn(keepFull) == true }
metricWindow.close()

// Corrupt only the generated second profile. A refusal must leave the loaded
// settings and shortcut intact, and the same profile must work after repair.
let profileRoot = URL(fileURLWithPath: args[3]).appendingPathComponent(
    "home/Library/Application Support/MacGamingTrainer/deadcells/profiles"
)
let profileFiles = try FileManager.default.contentsOfDirectory(at: profileRoot, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "json" }
let stockFile = try profileFiles.first {
    let record = try JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as! [String: Any]
    return record["name"] as? String == "Stock"
}!
let stockBytes = try Data(contentsOf: stockFile)
let corrupt = Data("{".utf8)
try corrupt.write(to: stockFile)
model.loadProfile("Stock")
wait("malformed profile was not refused") {
    !model.busy && model.backendStatus.error == "deadcells.error.profileReadFailed"
}
precondition(!model.connected && model.live == nil &&
             model.liveTogglePresentation("infiniteGold") == desiredOnly &&
             model.localMultiplier(.movementSpeed) == 1.75 && model.settings.acknowledgedGameSpeed == 2.5 &&
             model.shortcutText(.decreaseGameSpeed) == savedSpeedDown)
let retained = try Data(contentsOf: stockFile)
precondition(retained == corrupt, "a refusal rewrote the unreadable profile")
precondition(model.profileSection.activity.error ==
             TrainerTextToken(key: model.backendStatus.error, arguments: model.backendStatus.errorArguments),
             "the profile section did not receive the original refusal")
try stockBytes.write(to: stockFile)
model.loadProfile("Stock")
wait("the repaired profile did not replace the desired settings") {
    !model.busy && model.backendStatus.error.isEmpty && !model.connected
        && !model.settings.infiniteHealth && model.settings.acknowledgedGameSpeed == 1.0 && model.cellsMultiplier == 1
        && model.localMultiplier(.movementSpeed) == 1.0
        && model.shortcutText(.decreaseGameSpeed) == changedSpeedDown.displayText
        && !model.liveTogglePresentation("infiniteGold").enabled
        && lootChances.keys.allSatisfy { model.dropChance($0) == -1 }
}

precondition(!model.profileSection.activity.busy && model.profileSection.activity.error == nil,
             "profile activity did not settle after the successful retry")
let sectionEntries = model.profileSection.entries
model.applyStaleBackendPayload(["profiles": [["notAProfile": true]]])
precondition(model.profileSection.entries == sectionEntries, "a malformed list erased the section's profiles")

let backupPath = profileRoot.appendingPathComponent("preset.json.corrupt-fixture").path
model.applyBackendPayload(["profileRecoveryPath": backupPath])
precondition(model.profileSection.warning?.key == "deadcells.profile.corruptCopySaved")
precondition(model.profileSection.warning?.arguments == [backupPath])
model.profileSection.clearWarning()
precondition(model.profileSection.warning == nil)

// Diagnostics pass the session and profile store and warn that the game is unreachable.
model.runDiagnostics()
wait("diagnostics did not report") { model.management.diagnostics.count == 3 }
for check in model.management.diagnostics {
    let expected: TrainerDiagnosticStatus = check.id == "game_connection" ? .warning : .passed
    if check.status != expected { fail("\(check.id) is \(check.status)") }
}
// Save actions are discoverable from this workbench. Actual Save transactions
// run in the independent Swift provider fixture.
let saveManagementTitle = localization.localized("host.saveManagement")
let saveEntry = search.search(saveManagementTitle, localization).first { $0.id == "deadcells.search.saveManagement" }
if saveEntry?.isAvailable != true || saveEntry?.sectionID != DeadCellsWorkbenchSection.management.id {
    fail("Save Management is not discoverable from the workbench")
}
let actions = context.managementGroups(localization: localization).flatMap(\.actions)
guard actions.contains(where: { $0.id == "saveManagement" && $0.isEnabled }) else {
    fail("Host Save Management action is missing")
}
let saveEditorTitle = localization.string("deadcells.saveEditor.title")
let saveEditorEntry = search.search(saveEditorTitle, localization).first { $0.id == "deadcells.search.saveEditor" }
if saveEditorEntry?.isAvailable != true || saveEditorEntry?.sectionID != DeadCellsWorkbenchSection.management.id {
    fail("Game Settings Editor is not discoverable from the workbench")
}
guard actions.contains(where: { $0.id == "saveEditor" && $0.isEnabled }) else {
    fail("Game Settings Editor action is missing")
}

// Workshop may open offline; Export needs a source archive, not just an open window.
wait("the backend is not ready for Workshop") { model.hostActionsEnabled }
enableNativeAccessibility()
let workshopTitle = localization.string("deadcells.workshop.title")
guard let workshopAction = actions.first(where: { $0.id == "workshop" }), workshopAction.isEnabled else {
    fail("Workshop Export action is missing")
}
workshopAction.perform()
wait("Workshop Export did not present its source and export buttons") {
    guard let root = NSApp.windows.first(where: { $0.title == workshopTitle })?.contentView else { return false }
    root.layoutSubtreeIfNeeded()
    let sourceTitle = localization.string("deadcells.workshop.chooseSource")
    let exportTitle = localization.string("deadcells.workshop.export")
    return namedNativeControl(root, role: "AXButton", name: sourceTitle)?.enabled == true
        && namedNativeControl(root, role: "AXButton", name: exportTitle)?.enabled == false
}
context.toolWindows.closeAll()

print("deadcells_model_flow_ok")
"""


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-flow-") as td:
        temp = Path(td).resolve()
        home = temp / "home"
        home.mkdir()
        harness = temp / "main.swift"
        controls = json.loads(Path(__file__).with_name("fixtures").joinpath("ui_controls.json").read_bytes())
        contract = catalog_rows_contract(controls, "DeadCells", "deadcells", [
            "disableAll", "decreaseGameSpeed", "increaseGameSpeed",
        ])
        worker = temp / "worker"
        build_worker("deadcells", worker, optimize=False)
        harness.write_text("import AppKit\nimport SwiftUI\n" + contract + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = temp / "deadcells-flow"
        compile_swift_test(
            games=("deadcells",),
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                harness,
            ],
            output=binary,
            cwd=temp,
        )
        result = launch_fixture(
            [str(binary), FixtureWorker(str(worker)), str(ROOT / "Modules/deadcells/module.json"), str(temp)],
            journey="deadcells.model_flow",
            budgets=JOURNEY_BUDGETS,
            cwd=temp,
            env={
                **os.environ,
                "HOME": str(home),
                "CFFIXED_USER_HOME": str(home),
                "TMPDIR": str(temp),
            },
            text=True,
            capture_output=True,
        )
        log = temp / "trainer.log"
        assert result.returncode == 0 and "deadcells_model_flow_ok" in result.stdout, (
            result.stdout,
            result.stderr,
            log.read_text(encoding="utf-8") if log.exists() else "",
        )
        profiles = home / "Library/Application Support/MacGamingTrainer/deadcells/profiles"
        records = [json.loads(path.read_bytes()) for path in profiles.glob("*.json")]
        settings = {item["name"]: item["features"] for item in records}
        assert settings["Stock"] == DEFAULTS
        assert all(settings["Speedrun"][key] is True for key in ("invincible", "unlimitedFlasks", "stopGameTime"))
    print("deadcells_model_flow_test_ok")


if __name__ == "__main__":
    main()
