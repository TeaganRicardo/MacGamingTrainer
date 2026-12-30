import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// One set of actual Dead Cells assertions drives the standalone pack and
/// the four-pack residency journey. Neither starts nor attaches to a game.
@MainActor
enum DeadCellsPackAssertions {
    private static let speedKey = "deadcells.shortcut.decreaseGameSpeed"
    private static let layoutKey = "deadcells.shortcut.layoutVersion"
    private static let legacySpeed = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.commandModifier, keyLabel: "F3")

    static func prepareDefaults(_ defaults: UserDefaults) {
        defaults.set(legacySpeed.payload, forKey: speedKey)
    }

    private static func fail(_ text: String) -> Never {
        fputs("FAIL [deadcells]: \(text)\n", stderr)
        exit(1)
    }

    private static func wait(_ message: String, _ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if predicate() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        fail("Timed out: " + message)
    }

    static func run(home: URL, context: TrainerPackContext,
                    localization: TrainerLocalizationStore, defaults: UserDefaults,
                    control: (String) -> NativeAccessibilityControl?, text: (String) -> Bool) throws {
        let model = context.model
        let save = home.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat")
        let originalSave = try Data(contentsOf: save)
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func press(_ id: String) {
            wait("the \(id) control") { control(id).map { $0.enabled && $0.press() } == true }
        }
        wait("real Worker's first offline report") { model.state != nil && !context.session.currentStatus.busy }
        DeadCellsPackNavigation.run(context: context, localization: localization)
        guard !model.connected, value("health") == nil, value("gold") == nil,
              value("gameSpeed")?.number == 1, value("infiniteHealth") == .bool(false),
              model.workbench.sections.map(\.id) == ["values", "common", "runActions", "mutations", "equipment", "progression", "management"] else {
            fail("Missing or fabricated baseline readings: \(String(describing: model.state))")
        }
        let expectedOrder = [
            "invincibility", "infiniteHealth", "noSkillCooldowns", "infiniteAmmo", "rapidFire", "invisible",
            "infiniteGold", "infiniteCells", "noMalaise", "freezeTimer", "decreaseGameSpeed", "increaseGameSpeed",
            "infiniteFlasks", "unlimitedJumps", "revealHidden", "oneHitKills", "noKnockback", "freeMovement",
            "ignoreDoorConditions", "refillFlasks", "liftCurse", "clearMalaise", "addScroll", "revealMap",
            "activateTeleporters", "refreshShop", "teleportToExit", "restockShop", "disableAll",
        ]
        guard model.shortcuts.entries.map(\.action.rawValue) == expectedOrder else { fail("Shortcut order or identities changed") }
        let dedicated = ["decreaseGameSpeed": TrainerHotkeyLayout.decreaseSpeedChord,
                         "increaseGameSpeed": TrainerHotkeyLayout.increaseSpeedChord,
                         "disableAll": TrainerHotkeyLayout.disableAllChord]
        let oldDefaults = TrainerHotkeyLayout.defaultLayout(
            orderedActions: expectedOrder.filter { dedicated[$0] == nil }, dedicated: dedicated)
        guard expectedOrder.filter({ $0 != "decreaseGameSpeed" }).allSatisfy({ model.shortcutText($0) == oldDefaults[$0]?.displayText }),
              model.shortcutText("decreaseGameSpeed") == legacySpeed.displayText,
              defaults.integer(forKey: layoutKey) == 1 else { fail("The legacy shortcut layout or saved override changed") }
        defaults.set(2, forKey: layoutKey)
        guard model.setShortcut("decreaseGameSpeed", chord: legacySpeed) == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
              defaults.integer(forKey: layoutKey) == 2,
              HotkeyChord(payload: defaults.object(forKey: speedKey) as Any) == legacySpeed else {
            fail("A future shortcut layout was changed")
        }
        defaults.set(1, forKey: layoutKey)
        wait("the original Health card") { text("Health") }
        press("trainer.lock.infiniteHealth")
        wait("the acknowledged offline lock") { value("infiniteHealth") == .bool(true) }
        guard model.state?.controls["infiniteHealth"]?.active == false, value("health") == nil else { fail("Requested health became observed gameplay") }
        // The old built-in mutation command is not a second pack admission path.
        var bypass: BackendFailure?
        context.session.send(commandName: "set_desired", connected: false,
                             params: ["feature": "infiniteHealth", "value": false], operation: "legacy bypass",
                             failed: { bypass = $0 })
        wait("the raw legacy command refusal") { bypass != nil && !context.session.currentStatus.busy }
        guard bypass?.code == "invalid_request", value("infiniteHealth") == .bool(true) else { fail("The legacy built-in command bypassed pack admission") }
        guard let speed = model.workbench.speed else { fail("No Game Speed") }
        model.set(speed, to: 1.5, generation: model.controlGeneration(speed.id))
        wait("the offline speed receipt") { value("gameSpeed")?.number == 1.5 && !context.session.currentStatus.busy }
        var profileSaved: Bool?
        model.saveProfile("Pack Profile") { profileSaved = $0 }
        wait("the real profile saved") { profileSaved == true && !context.session.currentStatus.busy }
        model.disableAll()
        wait("Disable All resets only desired settings") { value("infiniteHealth") == .bool(false) && value("gameSpeed")?.number == 1 }
        model.loadProfile("Pack Profile")
        wait("the actual profile loaded") { value("infiniteHealth") == .bool(true) && value("gameSpeed")?.number == 1.5 && !context.session.currentStatus.busy }
        let generation = model.generation
        context.restartBackend()
        wait("the new Worker's acknowledged settings restored") {
            model.generation != generation && value("infiniteHealth") == .bool(true) && value("gameSpeed")?.number == 1.5 && !context.session.currentStatus.busy
        }
        guard value("health") == nil, !model.connected else { fail("Offline restoration kept game readings") }
        model.runDiagnostics()
        wait("real diagnostic checks") { model.management.checks.count == 3 && !context.session.currentStatus.busy }
        localization.language = .zhCN
        wait("the bilingual module title") { text(localization.string("deadcells.vital.health")) }
        localization.language = .en

        // Open a real typed Dead Cells editor through Core, preserve an offline
        // staged draft, then verify the Worker-produced apply receipt and backup.
        let editor = model.makeSaveEditorModel()
        let tool = context.toolWindows.open(id: "pack-save-editor", title: "Save Editor",
                                            localization: localization, theme: .standard) { editor.windowContent() }
        _ = tool
        wait("the actual Dead Cells save rows") {
            !editor.busy && !editor.queryLoading && editor.rows.contains { $0.id == "progression.deathCells" }
        }
        guard let row = editor.rows.first(where: { $0.id == "progression.deathCells" }), row.value == .int(42) else {
            fail("The actual HXS field did not load")
        }
        _ = editor.commitText(row, text: "300", workspace: editor.workspaceID)
        wait("the staged typed edit") { editor.review.count == 1 && editor.canApply }
        guard try Data(contentsOf: save) == originalSave else { fail("A draft wrote the save") }
        editor.apply(baseline: editor.baselineGeneration)
        wait("the real Save receipt") { editor.receipt != nil && !editor.busy }
        guard try Data(contentsOf: save) != originalSave else { fail("A committed draft did not write") }
        context.toolWindows.closeAll()
        wait("Save workspace closed") { !context.toolWindows.hasOpenWindows && !context.session.currentStatus.busy }
        context.saveManager.refresh()
        wait("the verified pre-edit backup") { !context.saveManager.busy && context.saveManager.snapshots.contains(where: \.valid) }

        DeadCellsPackOfflineNumeric.run(model: model, context: context, localization: localization)
        DeadCellsPackNativeLayout.run(home: home, model: model, context: context, localization: localization)
        try DeadCellsPackLiveJourney.run(home: home, signed: context, localization: localization)
    }
}
