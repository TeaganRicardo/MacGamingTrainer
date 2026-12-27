import AppKit
import Foundation
import SwiftUI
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
        let identity = context.identity, appearance = identity.presentation()
        journey.require(identity.descriptor.displayName == "DAVE THE DIVER" && appearance.sidebarIcon(displayScale: 1) != nil,
                        "declared Dave identity lost its real sidebar icon")
        let theme = TrainerTheme.standard
        func headerHeight(_ width: CGFloat) -> CGFloat {
            let token = TrainerTextToken(key: "host.connectGame")
            let card = TrainerSidebarCard(descriptor: identity.descriptor, presentation: appearance,
                connected: false, busy: false, targetRunning: false, operationToken: token,
                statusToken: token, detailToken: token, selected: false) { EmptyView() }
                .frame(width: width).trainerTheme(theme).environmentObject(journey.localization)
            return NSHostingView(rootView: card).fittingSize.height
        }
        let normalHeader = headerHeight(theme.sidebarWidth - 2 * theme.sidebarPadding)
        let wideHeader = headerHeight(theme.sidebarWidth * 2)
        journey.require(wideHeader > 0 && normalHeader == wideHeader, "Dave header wraps at the product sidebar width")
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
        verifyShortcutMigration(model.workbench, journey: journey)

        journey.wait("visible oxygen card and unavailable gold lock") {
            journey.shows("Oxygen") && journey.control("trainer.lock.goldLock")?.enabled == false
        }
        let gold = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let cards, _, _) = group { return cards }; return []
        }.first { $0.id == "gold" }!
        journey.require(model.metricEditIssue(gold) != nil, "offline gold has no admitted numeric owner")
        model.set(gold, to: 500, generation: model.controlGeneration(gold.id))
        model.toggle(gold.lock!, title: gold.title, generation: model.controlGeneration(gold.lock!.id))
        journey.require(model.pendingMetricTarget(gold.id) == nil && !model.lockPresentation(gold.lock!).enabled,
                        "explicitly unavailable gold was staged for a future owner")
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
        verifySearch(search, journey: journey)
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

    /// The legacy storage names survive as data understood by the same actual
    /// Core shortcut store, including a retired slot and future-version refusal.
    private static func verifyShortcutMigration(_ workbench: GamePackWorkbench, journey: MountedPackParity) {
        let defaults = InMemoryDefaults(), prefix = "dave_the_diver.shortcut."
        let old = prefix + "infiniteBattery"
        let tools = TrainerPackShortcut(rawValue: "infiniteItems")
        let harpoon = TrainerPackShortcut(rawValue: "autoHarpoon")
        let custom = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
        let preferred = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        func shortcuts() -> TrainerPackShortcuts {
            TrainerPackShortcuts(workbench, gameID: "dave_the_diver", defaults: defaults)
        }
        let original = shortcuts()
        journey.require(original.store.chord(harpoon).keyLabel == "0" && original.store.chord(tools).keyLabel == "W",
                        "the retired battery slot shifted the default shortcuts")
        defaults.set(custom.payload, forKey: old)
        var migrated = shortcuts()
        journey.require(migrated.store.chord(tools) == custom && defaults.object(forKey: old) == nil &&
                        shortcuts().store.chord(tools) == custom, "the legacy battery shortcut was lost")
        journey.require(migrated.store.set(tools, chord: preferred) == .applied, "canonical shortcut assignment failed")
        defaults.set(custom.payload, forKey: old)
        migrated = shortcuts()
        journey.require(migrated.store.chord(tools) == preferred && migrated.store.reset(),
                        "the legacy alias displaced the canonical shortcut")
        journey.require(shortcuts().store.chord(tools) == original.store.chord(tools), "reset did not restore the physical layout")
        defaults.set(2, forKey: prefix + "layoutVersion")
        defaults.set(custom.payload, forKey: old)
        journey.require(!shortcuts().store.canEdit && defaults.object(forKey: old) != nil &&
                        defaults.object(forKey: prefix + "infiniteItems") == nil,
                        "an unknown storage version was rewritten")
    }

    private static func verifySearch(_ search: TrainerWorkbenchSearchCatalog, journey: MountedPackParity) {
        let context = journey.context("dave_the_diver"), model = context.model
        let localization = journey.localization
        let expected = [
            "oxygen", "damage", "ammo", "infiniteDrones", "infiniteTraps", "weightless", "stealth",
            "perfectCatch", "autoHarpoon", "freezeFish", "infiniteItems", "infiniteWasabi", "infiniteStamina",
            "patientCustomers", "perfectServiceResult", "fishFarmIgnoreDensity", "moneyMultiplier",
            "itemMultiplier", "noMaterialConsume", "keepMenuPortions", "waterCrops", "ripenCrops", "breedFish",
            "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "swimSpeed", "drones", "traps", "depthBonus",
            "hitGrace", "breathTime", "gameSpeed", "carryCapacity", "gold", "bei", "chefFlame", "followers",
            "wasabi", "stamina", "lootPrice", "cargoPrice", "research", "trust", "serving", "likes", "charm",
            "tips", "otherSales", "battery", "damageMultiplier", "itemCount", "moneyMultiplierRate", "itemMultiplierRate"
        ]
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let results = search.search("", localization)
            let ids = results.map(\.id)
            journey.require(Set(ids).count == ids.count &&
                            expected.allSatisfy { ids.contains("control." + $0) } &&
                            results.allSatisfy(\.canNavigate), "a Dave workbench destination was duplicated or lost")
            for (alias, feature) in [("currency", "gold"), ("currency", "bei"), ("threeStars", "perfectCatch"),
                                     ("condiment", "infiniteWasabi"), ("portions", "keepMenuPortions")] {
                let query = localization.string("daveTheDiver.search." + alias, language: alternate)
                journey.require(search.search(query, localization).contains { $0.id == "control." + feature },
                                "alternate-language alias missing: " + alias)
            }
            let common = ["oxygen", "damage", "ammo", "infiniteDrones", "infiniteTraps", "weightless",
                          "perfectCatch", "autoHarpoon", "infiniteItems", "gameSpeed"]
            let fishing = ["stealth", "freezeFish"]
            let service = ["infiniteWasabi", "infiniteStamina", "patientCustomers", "perfectServiceResult", "keepMenuPortions"]
            for (section, controls) in [("common", common), ("fishing", fishing), ("restaurant", service)] {
                journey.require(results.filter { $0.sectionID == section }.map(\.id) == controls.map { "control." + $0 },
                                "Dave search section layout changed: " + section)
            }
            let goldKey = "daveTheDiver.metric.gold"
            let query = localization.string(goldKey, language: alternate) + " " + localization.string("host.section.values")
            let gold = search.search(query, localization).first { $0.id == "control.gold" }
            journey.require(gold?.title == localization.string(goldKey) && gold?.isAvailable == false &&
                            gold?.canNavigate == true && gold?.unavailableReason?.isEmpty == false,
                            "offline Gold lost its navigable reason")
            let diagnosticsHelp = search.search(language == .en ? "cache" : "缓存", localization)
            journey.require(diagnosticsHelp.count == 1 && diagnosticsHelp[0].id == "management.diagnostics" &&
                            diagnosticsHelp[0].canNavigate, "declared diagnostic help disappeared from bilingual search")
            let actions = context.managementGroups(localization: localization).flatMap(\.actions)
            let projected = results.filter { $0.sectionID == "management" }
            journey.require(actions.map(\.id) == ["refreshStatus", "saveManagement", "disableAll", "shortcuts", "log",
                            "diagnostics", "logHistory", "clearLogs", "maintenance.prepare", "maintenance.restore"],
                            "a legacy Dave management action was retired")
            journey.require(projected.map(\.id) == actions.map { "management." + $0.id },
                            "search management inventory disagrees with the rendered actions")
            for (result, action) in zip(projected, actions) {
                journey.require(result.title == action.title && result.icon == action.icon &&
                                result.isAvailable == action.isEnabled && result.canNavigate &&
                                result.unavailableReason == (action.isEnabled ? nil : action.searchUnavailableReason.map { localization.string($0) }),
                                "management search disagrees with action " + action.id)
                guard let key = action.searchTitleKey else { journey.fail("management search key absent: " + action.id) }
                journey.require(search.search(localization.string(key, language: alternate), localization).contains { $0.id == result.id },
                                "alternate-language management search missing " + action.id)
                search.query.wrappedValue = result.title
                search.reveal(result, navigate: { journey.require($0 == "management", "incorrect management section") })
                journey.require(search.query.wrappedValue.isEmpty, "management detour retained the query")
            }
            journey.require(!context.session.currentStatus.busy && !model.management.diagnosticsPresented &&
                            !model.shortcutSettingsPresented && model.management.confirming == nil,
                            "navigation performed a management action")
        }
        journey.changeLanguage(.en)
        model.expandedSections.remove("values")
        search.query.wrappedValue = "Values"
        let valuesSection = TrainerPackGame.workbenchSections(model: model).first { $0.id == "values" }!
        search.selectSection(valuesSection, navigate: { journey.require($0 == "values", "wrong values section") })
        journey.require(model.expandedSections.contains("values") && search.query.wrappedValue.isEmpty,
                        "section selection failed to reveal numerical values")
        model.expandedSections.remove("values")
    }
}
