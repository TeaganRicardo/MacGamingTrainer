import AppKit
import Foundation
import TrainerCore

/// The real standalone Dave Worker and Core page, with no game process and
/// no built-in frontend. Scene, save-owner and mailbox behavior is tested by
/// the module's existing native Worker/runtime fixture.
@MainActor
enum DavePackParity: MountedPackParityOwner {
    static func run(_ journey: MountedPackParity) throws {
        let context = journey.context("dave_the_diver"), model = context.model
        let save = journey.home.appendingPathComponent("Library/Application Support/com.nexon.dave/SteamSData/90001/GameSave_00_GD.sav")
        let original = try Data(contentsOf: save)
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func settled(_ message: String, _ result: () -> Bool) {
            journey.wait(message) { !context.session.currentStatus.busy && result() }
        }
        journey.require(!model.connected && model.connectionMode == .offlineOnly && model.canRefreshFromHost
                        && model.launchActionFromHost == nil && context.canOpenSaveManagementFromHost,
                        "offline inventory depends on game connection")
        journey.require(value("gold") == nil && value("oxygenLevel") == nil && value("oxygenCapacity") == nil
                        && value("gameSpeed")?.number == 1 && value("moneyMultiplierRate")?.number == 2
                        && value("oxygen") == .bool(false) && value("keepMenuPortions") == .bool(false),
                        "fabricated gameplay or missing desired settings")
        journey.require(model.workbench.sections.map(\.id) == ["values", "common", "fishing", "restaurant", "farm", "items", "management"],
                        "Dave section order")
        let slots = ["oxygen", "damage", "ammo", "infiniteDrones", "infiniteTraps", "weightless", "stealth", "perfectCatch",
                     "infiniteBattery", "autoHarpoon", "freezeFish", "infiniteItems", "infiniteWasabi", "infiniteStamina",
                     "patientCustomers", "perfectServiceResult", "fishFarmIgnoreDensity", "moneyMultiplier", "itemMultiplier",
                     "noMaterialConsume", "keepMenuPortions", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"]
        let actions = slots.filter { $0 != "infiniteBattery" }
        journey.require(model.shortcuts.entries.map(\.action.rawValue) == actions, "former battery slot became an action")
        let layout = TrainerHotkeyLayout.defaultLayout(orderedActions: slots, dedicated: [
            "decreaseGameSpeed": TrainerHotkeyLayout.decreaseSpeedChord, "increaseGameSpeed": TrainerHotkeyLayout.increaseSpeedChord,
            "disableAll": TrainerHotkeyLayout.disableAllChord
        ])
        journey.require(actions.allSatisfy { model.shortcutText($0) == layout[$0]?.displayText }, "legacy shortcut chords shifted")

        journey.wait("visible oxygen card and unavailable gold lock") {
            journey.shows("Oxygen") && journey.control("trainer.lock.goldLock")?.enabled == false
        }
        journey.press("trainer.lock.oxygen")
        settled("offline requested oxygen") { value("oxygen") == .bool(true) }
        journey.require(model.state?.controls["oxygen"]?.active == false && value("oxygenLevel") == nil, "requested oxygen became observed")
        journey.press("trainer.toggle.keepMenuPortions")
        settled("new restaurant toggle") { value("keepMenuPortions") == .bool(true) }
        journey.type("150", in: "trainer.speed.gameSpeed.field")
        settled("real desired speed receipt") { value("gameSpeed")?.number == 1.5 }
        journey.require(model.state?.controls["gameSpeed"]?.readback?.value == nil, "offline speed reported a live coefficient")
        journey.type("250", in: "moneyMultiplierRate")
        settled("real independent gain rate") { value("moneyMultiplierRate")?.number == 2.5 }
        journey.require(value("moneyMultiplier") == .bool(false), "configuring a gain changed its toggle")

        // Expand the real numerical section. The tool lock belongs to uses
        // when no battery is selected; it is not two persistent buttons.
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization),
              let item = search.search("", journey.localization).first(where: { $0.id == "control.itemCount" }) else {
            journey.fail("missing expandable Dave values destination")
        }
        search.reveal(item, navigate: { _ in })
        journey.wait("one shared tool lock") { journey.control("trainer.lock.infiniteItems") != nil }
        journey.require(!model.expandedSections.isEmpty, "search did not reveal collapsed metrics")
        let editorID = "trainer.resource.ownedItems"
        journey.wait("714 shipped offline catalog entries") {
            journey.options(editorID + ".item").count == 714 && journey.field(editorID + ".amount")?.isEnabled == false
        }
        journey.require(journey.options(editorID + ".item").contains { $0.representedObject as? String == "ingredients/1020201" },
                        "actual catalog native address absent")
        journey.pick("ingredients/1020201", in: editorID + ".item")
        journey.wait("genuine localized item, no fake count") { journey.picked(editorID + ".item")?.contains("Fanged Cod") == true }
        journey.changeLanguage(.zhCN)
        journey.wait("same item bilingual without new catalog") { journey.picked(editorID + ".item")?.contains("尖牙鳕鱼") == true }
        let toolAlias = search.search("Unlimited Battery", journey.localization)
        journey.require(toolAlias.contains { $0.id == "control.infiniteItems" && $0.title == "无限工具" },
                        "legacy bilingual tool alias omitted")
        journey.changeLanguage(.en)
        // Paired values remain searchable as themselves, not aliases for the
        // surrounding card or switch.
        let searchIDs = Set(search.search("", journey.localization).map(\.id))
        journey.require(["oxygenCapacity", "magazine", "moneyMultiplierRate", "itemMultiplierRate"].allSatisfy {
            searchIDs.contains("control." + $0)
        }, "paired value search destinations lost")
        let generation = model.generation
        context.restartBackend()
        settled("real persisted Dave choices after Worker restart") {
            model.generation != generation && value("oxygen") == .bool(true) &&
                value("keepMenuPortions") == .bool(true) && value("gameSpeed")?.number == 1.5 &&
                value("moneyMultiplierRate")?.number == 2.5
        }
        journey.require(!model.connected && value("gold") == nil, "old live reading survived restart")
        model.runDiagnostics()
        settled("actual Dave diagnostics inventory") { model.management.checks.count == 2 }

        let manager = context.saveManager
        manager.backup(name: "Before Dive")
        journey.wait("actual four-file backup") { !manager.busy && manager.snapshots.count == 1 }
        let snapshot = manager.snapshots[0]
        journey.require(snapshot.valid && snapshot.fileCount == 4 && !snapshot.hot && snapshot.name == "Before Dive",
                        "backup does not describe the opaque local+Steam save set")
        try Data("changed".utf8).write(to: save)
        manager.restore(id: snapshot.id, preserveCurrent: true)
        journey.wait("actual verified restore with pre-restore checkpoint") { !manager.busy && manager.snapshots.count == 2 }
        let restored = try Data(contentsOf: save)
        journey.require(restored == original, "restore did not restore actual bytes")
        journey.require(manager.snapshots.contains { $0.origin == "preRestore" && $0.valid && $0.protected },
                        "pre-restore checkpoint missing")

        model.disableAll()
        settled("disable all resets offline preference") {
            value("oxygen") == .bool(false) && value("keepMenuPortions") == .bool(false) &&
                value("gameSpeed")?.number == 1 && value("moneyMultiplierRate")?.number == 2
        }
        // Leave a real nondefault setting for the shared final quit journey to
        // reset; the module's Worker owns this combined quit operation.
        journey.press("trainer.lock.oxygen")
        settled("desired setting before global quit") { value("oxygen") == .bool(true) }
    }
}
