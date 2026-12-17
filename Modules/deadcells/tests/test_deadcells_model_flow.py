"""Dead Cells first journey before launch: Host context, model and real backend.

The player can set desired values and profiles, use the save and Workshop tools,
and browse the workbench while live actions and observations are disconnected.
"""

import os
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from cheat_catalog_contract import catalog_contract
from deadcells_flow_journey_budgets import JOURNEY_BUDGETS  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test, main_actor_entrypoint  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]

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
    BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"])))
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
if model.numericControlsExpanded { fail("Values must start collapsed") }
results.first(where: { $0.id == "deadcells.search.brutality" })?.onNavigate()
if !model.numericControlsExpanded { fail("search did not expand Values for Brutality") }
model.numericControlsExpanded = false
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
guard !model.infiniteHealth, model.featurePresentation(DeadCellsCheats.infiniteHealth) == queuedHealth,
      model.localMultiplier(.movementSpeed) == 1.5, model.cellsMultiplier == 4 else {
    fail("queued edits were lost or prematurely acknowledged")
}
wait("Infinite Health was not acknowledged") { model.infiniteHealth && !model.busy }
// Desired is not observed: the toggle shows the player's choice, never an active cheat.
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
wait("Game Speed was not acknowledged") { model.acknowledgedGameSpeed == 2.5 && !model.busy }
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
    !model.infiniteHealth && !model.liveTogglePresentation("freeMovement").enabled
        && model.localMultiplier(.movementSpeed) == 1.0 && model.localMultiplier(.damageMultiplier) == 1.0
        && model.cellsMultiplier == 1
        && lootChances.keys.allSatisfy { model.dropChance($0) == -1 }
        && model.acknowledgedGameSpeed == 1.0 && !model.busy
}
model.saveProfile("Stock") { saved = $0 }
wait("the second profile was not saved") { saved == true && Set(model.profileSection.entries.map(\.name)) == ["Speedrun", "Stock"] }
model.loadProfile("Speedrun")
wait("the profile did not restore the settings and shortcut") {
    model.infiniteHealth && model.liveTogglePresentation("infiniteGold") == desiredOnly
        && model.liveTogglePresentation("freeMovement") == desiredOnly
        && model.localMultiplier(.movementSpeed) == 1.75 && model.localMultiplier(.damageMultiplier) == 2.25
        && model.cellsMultiplier == 20
        && lootChances.allSatisfy { model.dropChance($0.key) == $0.value }
        && model.freezeTimerPresentation == desiredOnly && model.acknowledgedGameSpeed == 2.5 && !model.busy
        && model.shortcutText(.decreaseGameSpeed) == savedSpeedDown
}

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
             model.localMultiplier(.movementSpeed) == 1.75 && model.acknowledgedGameSpeed == 2.5 &&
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
        && !model.infiniteHealth && model.acknowledgedGameSpeed == 1.0 && model.cellsMultiplier == 1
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
wait("diagnostics did not report") { model.diagnostics.count == 3 }
for check in model.diagnostics {
    let expected: TrainerDiagnosticStatus = check.id == "game_connection" ? .warning : .passed
    if check.status != expected { fail("\(check.id) is \(check.status)") }
}
// Save Management is Host-owned. Find it in Search, then use the actual
// management action and Create Backup button with a temporary on-disk save.
let saveManagementTitle = localization.localized("host.saveManagement")
let saveEntry = search.search(saveManagementTitle, localization).first { $0.id == "deadcells.search.saveManagement" }
if saveEntry?.isAvailable != true || saveEntry?.sectionID != DeadCellsWorkbenchSection.management.id {
    fail("Save Management is not discoverable from the workbench")
}
let actions = context.managementGroups(localization: localization).flatMap(\.actions)
guard let saveAction = actions.first(where: { $0.id == "saveManagement" }), saveAction.isEnabled else {
    fail("Host Save Management action is missing")
}
enableNativeAccessibility()
saveAction.perform()
var saveWindow: NSWindow?
wait("Save Management did not open") {
    saveWindow = NSApp.windows.first { $0.title == saveManagementTitle }
    return saveWindow?.contentView != nil && !context.saveManager.busy
}
guard let saveWindow, let root = saveWindow.contentView else { fail("Save Management window has no content") }
let backupTitle = localization.localized("host.save.createBackup")
wait("Create Backup was not available") {
    root.layoutSubtreeIfNeeded()
    return namedNativeControl(root, role: "AXButton", name: backupTitle)?.enabled == true
}
guard namedNativeControl(root, role: "AXButton", name: backupTitle)?.press() == true else {
    fail("Create Backup button did not dispatch")
}
wait("Create Backup did not store the fixture save") {
    !context.saveManager.busy && context.saveManager.snapshots.count == 1
}
context.toolWindows.closeAll()

// The Game Settings Editor reads a native settings document without requiring
// a running game. Keep progression entries on their own workbench section.
let saveEditorTitle = localization.string("deadcells.saveEditor.title")
let saveEditorEntry = search.search(saveEditorTitle, localization).first { $0.id == "deadcells.search.saveEditor" }
if saveEditorEntry?.isAvailable != true || saveEditorEntry?.sectionID != DeadCellsWorkbenchSection.management.id {
    fail("Game Settings Editor is not discoverable from the workbench")
}
guard let editorAction = actions.first(where: { $0.id == "saveEditor" }), editorAction.isEnabled else {
    fail("Game Settings Editor action is missing")
}
editorAction.perform()
wait("Game Settings Editor did not read native options") {
    guard let root = NSApp.windows.first(where: { $0.title == saveEditorTitle })?.contentView else { return false }
    root.layoutSubtreeIfNeeded()
    return nativeAccessibilityControls(root).contains { $0.text == "Show the mod selection menu" }
}
context.toolWindows.closeAll()

// Workshop may open offline; Export needs a source archive, not just an open window.
wait("closing the Game Settings Editor left the backend busy") { model.hostActionsEnabled }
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
        slot = home / "Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat"
        slot.parent.mkdir(parents=True)
        original = b"isolated Dead Cells slot\x00\xff"
        slot.write_bytes(original)
        # With more than one slot, the Settings Editor selects dc_options.json
        # instead of implicitly picking one slot to open.
        other_slot = slot.with_name("user_1.dat")
        other_slot.write_bytes(original + b"1")
        options = slot.with_name("dc_options.json")
        settings = b'{"showModsUI":false,"opaque":"keep"}'
        options.write_bytes(settings)
        harness = temp / "main.swift"
        sys.path.insert(0, str(ROOT / "Backend"))
        from games.deadcells.cheats import DEAD_CELLS_CHEAT_CATALOG

        contract = catalog_contract(
            DEAD_CELLS_CHEAT_CATALOG, "DeadCells", "deadcells", ["disableAll", "decreaseGameSpeed", "increaseGameSpeed"]
        )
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
            [str(binary), FixtureWorker(sys.executable), str(ROOT / "Backend/core/server.py"), str(temp)],
            journey="deadcells.model_flow",
            budgets=JOURNEY_BUDGETS,
            cwd=temp,
            env={
                **os.environ,
                "HOME": str(home),
                "CFFIXED_USER_HOME": str(home),
                "TMPDIR": str(temp),
                "PYTHONDONTWRITEBYTECODE": "1",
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
        archives = list(home.glob("**/snap-*/files/local/user_0.dat"))
        assert len(archives) == 1 and archives[0].read_bytes() == original, archives
        assert archives[0].with_name(options.name).read_bytes() == settings
        assert archives[0].with_name(other_slot.name).read_bytes() == original + b"1"
        assert slot.read_bytes() == original, "Backup changed the source save"
        assert options.read_bytes() == settings, "The read-only journey changed native options"
    print("deadcells_model_flow_test_ok")


if __name__ == "__main__":
    main()
