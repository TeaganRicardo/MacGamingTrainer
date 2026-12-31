import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// Mount the same signed independent pack and actual Worker in private HOME.
/// No game is launched, patched, attached or required by this journey.
@MainActor
enum VampireSurvivorsPackParity: MountedPackParityOwner {
    static func run(_ journey: MountedPackParity) throws {
        let context = journey.context("vampire_survivors"), model = context.model
        let workbench = model.workbench
        journey.require(context.identity.descriptor.displayName == "Vampire Survivors", "unexpected game title")

        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func metric(_ id: String) -> GamePackWorkbench.Metric {
            for section in workbench.sections {
                for group in section.groups {
                    if case .metrics(let cards, _, _) = group,
                       let found = cards.first(where: { $0.id == id }) { return found }
                }
            }
            journey.fail("missing metric " + id)
        }
        func settled(_ label: String, _ result: () -> Bool) {
            journey.wait(label) { !context.session.currentStatus.busy && result() }
        }

        journey.require(workbench.sections.map(\.id) == ["values", "common", "run", "equipment", "progression", "management"],
                        "declared section ordering changed")

        let expectedSlots: [String?] = [
            "invincibility", "keepHealth", "infiniteGold", "noWeaponCooldown",
            "oneHitKill", "freezeEnemies", "keepRevivals", "freezeStageTimer",
            "bestTreasure", "quickTreasureAnim",
            "decreaseGameSpeed", "increaseGameSpeed",
            "triggerLevelUp", "triggerVacuum", "clearEnemies", "triggerGoldFever",
            "triggerGoldFinger", "openMerchant",
            "spawnTreasureChest", "spawnPickup", "triggerRandomEvent",
            "keepRerolls", "keepSkips", "keepBanishes", "ignoreWalls",
            "preventWhiteHand", "disableAll",
        ]
        journey.require(workbench.shortcuts?.slots == expectedSlots &&
                        model.shortcuts.entries.map { $0.action.rawValue } == expectedSlots.compactMap { $0 },
                        "declared shortcut slot order changed")

        for id in ["damageMultiplier", "xpMultiplier", "coinMultiplier", "enemySpeedMultiplier", "stageTimerSpeed"] {
            let card = metric(id)
            journey.require(card.style == .percent && card.resetTitle == "vampireSurvivors.stat.resetMultiplier" &&
                            value(id)?.number == 1 && model.state?.controls[id]?.readback?.kind == .setting &&
                            model.state?.controls[id]?.readback?.value == nil,
                            "detached multiplier card lost resetTitle or setting readback: " + id)
        }
        journey.require(metric("adventureStars").id == "adventureStars", "missing Adventure Stars metric card")

        journey.require(!model.connected && context.canOpenSaveManagementFromHost,
                        "stopped Save management depends on live gameplay")

        let live = [
            "health", "maxHealth", "level", "coins", "adventureStars", "stageTime", "xp",
            "runCoins", "kills", "revivals", "rerolls", "skips", "banishes",
            "maxWeaponSlots", "maxPassiveSlots", "might", "cooldown", "defang",
        ]
        journey.require(live.allSatisfy { model.reading($0) == nil }, "detached module fabricated gameplay readings")

        let toggles = [
            "invincibility", "keepHealth", "infiniteGold", "noWeaponCooldown",
            "oneHitKill", "freezeEnemies", "keepRevivals", "freezeStageTimer",
            "bestTreasure", "quickTreasureAnim", "keepRerolls", "keepSkips",
            "keepBanishes", "ignoreWalls", "preventWhiteHand",
            "allowDuplicateWeapons", "allowDuplicatePassives", "unlimitedArcanas",
        ]
        journey.require(toggles.allSatisfy { model.state?.controls[$0]?.active != true && model.state?.controls[$0]?.binding == nil },
                        "detached toggle obtained a physical owner")

        let editors = workbench.editors.flatMap(\.inputs).filter { $0.kind == .choice }.map(\.id)
        journey.require(editors.allSatisfy { model.state?.choices($0).isEmpty != false },
                        "detached editor retained review examples rather than actual catalog choices")

        let configurable = Set(toggles + ["gameSpeed"])
        for row in workbench.rows where !configurable.contains(row.id) {
            journey.require(model.state?.controls[row.id]?.binding == nil && model.unavailableReason(row) != nil,
                            "detached action acquired an owner: " + row.id)
        }

        journey.require(value("gameSpeed")?.number == 1 && model.state?.controls["gameSpeed"]?.readback?.kind == .setting &&
                        model.state?.controls["gameSpeed"]?.readback?.value == nil,
                        "detached speed is not configured-only")

        let pickupChoices = model.state?.choices("pickupChoice") ?? []
        journey.require(!pickupChoices.isEmpty && pickupChoices.allSatisfy { $0.menu == nil && $0.section != nil },
                        "pickupChoice must use flat sections without nested submenus")
        let eventChoices = model.state?.choices("eventChoice") ?? []
        journey.require(!eventChoices.isEmpty && eventChoices.allSatisfy {
            let zh = $0.names?["zh-CN"] ?? ""
            return zh != $0.id && !zh.isEmpty
        }, "eventChoice contained raw English enum ID fallback")

        // Detached speed, shortcuts, toggle, profile save/restore, and Disable All round-trip.
        journey.type("150", in: "trainer.speed.gameSpeed.field")
        settled("actual detached 150% speed target") {
            value("gameSpeed")?.number == 1.5 && model.state?.controls["gameSpeed"]?.readback?.kind == .setting &&
                model.state?.controls["gameSpeed"]?.readback?.value == nil
        }
        journey.require(!model.connected, "offline speed intent connected the game")

        var deferredOn = false
        model.performShortcut("invincibility", play: { if case .deferred = $0 { deferredOn = true } })
        settled("toggle shortcut is deferred when detached ON") {
            deferredOn && value("invincibility") == .bool(true) &&
                model.state?.controls["invincibility"]?.active != true &&
                model.state?.controls["invincibility"]?.binding == nil
        }

        var disabledOff = false
        model.performShortcut("invincibility", play: { if case .disabled = $0 { disabledOff = true } })
        settled("detached toggle OFF reports disabled feedback") {
            disabledOff && value("invincibility") == .bool(false)
        }

        journey.press("trainer.toggle.preventWhiteHand")
        settled("preventWhiteHand is configured only when detached") {
            value("preventWhiteHand") == .bool(true) &&
                model.state?.controls["preventWhiteHand"]?.active != true &&
                model.state?.controls["preventWhiteHand"]?.binding == nil
        }

        var saved = false
        model.saveProfile("VS mounted preset") { saved = $0 }
        settled("actual detached preset saved") { saved }

        model.disableAll()
        settled("Disable All clears detached preferences") {
            value("gameSpeed")?.number == 1 && value("preventWhiteHand") == .bool(false)
        }

        model.loadProfile("VS mounted preset")
        settled("restored preset remains deferred") {
            value("gameSpeed")?.number == 1.5 && model.state?.controls["gameSpeed"]?.readback?.value == nil &&
                value("preventWhiteHand") == .bool(true) && model.state?.controls["preventWhiteHand"]?.active != true
        }

        model.disableAll()
        settled("neutral preferences before quit") {
            value("gameSpeed")?.number == 1 && value("preventWhiteHand") == .bool(false)
        }

        model.runDiagnostics()
        settled("actual Vampire Survivors diagnostics inventory") { model.management.checks.count == 3 }

        let bulkIDs: Set<String> = [
            "maxAllPowerUps", "unlockAllCharacters", "unlockAllStages",
            "unlockAllArcanas", "unlockAllCollection", "unlockAllSecrets",
        ]
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            for id in bulkIDs {
                guard let row = workbench.rows.first(where: { $0.id == id }),
                      let conf = row.confirmation else {
                    journey.fail("bulk action missing confirmation: " + id)
                }
                let title = journey.localization.string(conf.title)
                let message = journey.localization.string(conf.message)
                journey.require(!title.isEmpty && title != conf.title && !message.isEmpty && message != conf.message,
                                "unresolved bulk confirmation text for " + id)
                journey.require(!row.shortcut, "bulk action must not bind a shortcut: " + id)
            }
        }
        journey.changeLanguage(.en)

        verifySearch(journey, context: context, model: model)

        journey.checkEditorLayouts(model, state: "detached", lines: [
            "equipmentEditor": [["title", "equippedItem", "search"],
                                ["equippedLevel", "setEquipmentLevel", "maxEquipmentLevel", "removeEquipment"]],
            "powerUpEditor": [["title", "powerUpSubject", "search"],
                              ["powerUpRank", "setPowerUpRank", "maxPowerUpRank"]],
            "goldenEggEditor": [["title", "eggCharacter", "search"],
                                ["eggAddCount", "addGoldenEggs", "clearCharacterEggs"]],
            "singleUnlockEditor": [["title", "search"],
                                   ["unlockCategory", "unlockTarget", "unlockSingle"]],
        ])

        try captureIfRequested(journey, model: model)
        try save(journey, context: context, model: model)
    }

    private static func captureIfRequested(_ journey: MountedPackParity, model: TrainerPackModel) throws {
        guard let path = ProcessInfo.processInfo.environment["MGT_VS_CAPTURE_DIR"] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let previous = model.expandedSections
        defer { model.expandedSections = previous; journey.changeLanguage(.en) }

        func render(_ filename: String, language: TrainerPresentationLanguage, width: CGFloat,
                    sections: Set<String>, scrollOffset: CGFloat = 0) throws {
            journey.changeLanguage(language)
            model.expandedSections = sections
            let viewHeight: CGFloat = 900
            let rootView = VStack(alignment: .leading, spacing: 0) {
                TrainerPackView(model: model)
                    .padding(16)
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: -scrollOffset)
            }
            .frame(width: width, height: viewHeight, alignment: .top)
            .clipped()
            .background(Color(nsColor: .windowBackgroundColor))
            .environmentObject(journey.localization)
            .trainerTheme(.standard)
            let host = NSHostingView(rootView: rootView)
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: viewHeight),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.orderBack(nil)
            host.frame = NSRect(x: 0, y: 0, width: width, height: viewHeight)
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                window.contentView = nil
                window.close()
                journey.fail("could not capture bitmap for " + filename)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                window.contentView = nil
                window.close()
                journey.fail("could not encode PNG for " + filename)
            }
            try png.write(to: root.appendingPathComponent(filename))
            window.contentView = nil
            window.close()
        }

        let defaultSections: Set<String> = ["common", "run", "equipment", "progression", "management"]
        let allSections = Set(model.workbench.sections.map(\.id))
        try render("VampireSurvivors-zh-top.png", language: .zhCN, width: 843, sections: defaultSections, scrollOffset: 0)
        try render("VampireSurvivors-zh-values-expanded.png", language: .zhCN, width: 843, sections: allSections, scrollOffset: 0)
        try render("VampireSurvivors-zh-run-spawners.png", language: .zhCN, width: 843, sections: defaultSections, scrollOffset: 900)
        try render("VampireSurvivors-en-top.png", language: .en, width: 843, sections: defaultSections, scrollOffset: 0)
        try render("VampireSurvivors-en-values-expanded.png", language: .en, width: 843, sections: allSections, scrollOffset: 0)
        try render("VampireSurvivors-en-narrow.png", language: .en, width: 760, sections: defaultSections, scrollOffset: 0)
    }

    private static func save(_ journey: MountedPackParity, context: TrainerPackContext,
                             model: TrainerPackModel) throws {
        let root = journey.home.appendingPathComponent("Library/Application Support/Steam/userdata")
        let first = "10001/1794680/remote/SaveData", sibling = "10001/1794680/remote/SaveData2"
        let source = root.appendingPathComponent(first), other = root.appendingPathComponent(sibling)
        let original = try Data(contentsOf: source), siblingOriginal = try Data(contentsOf: other)

        let editor = model.makeSaveEditorModel()
        editor.open(language: .en)
        journey.wait("actual independent Save inventory", timeout: 20) { !editor.busy && editor.sources.count == 2 }
        journey.require(Set(editor.sources.map(\.relativePath)) == [first, sibling] &&
                        editor.workspaceID == nil && editor.selectedSourceID.isEmpty,
                        "one physical save was guessed before user selection")

        let member = "steam/" + first
        editor.selectedSourceID = member
        editor.openSelection()
        journey.wait("chosen physical SaveData opens", timeout: 20) {
            editor.source?.relativePath == first && editor.workspaceID != nil && !editor.busy && !editor.queryLoading
        }

        editor.selectTarget(member, baseline: editor.baselineGeneration)
        journey.wait("same physical target selected") { editor.selectedTargetID == member && !editor.busy }

        editor.selectDomain("currencies")
        journey.wait("actual Gold Coins and Adventure Stars readback") {
            !editor.queryLoading &&
                editor.rows.contains { $0.id == "coins" && $0.displayValue == "1234" && $0.editable } &&
                editor.rows.contains { $0.id == "adventureStars" && $0.displayValue == "7" && $0.editable }
        }

        journey.changeLanguage(.zhCN)
        editor.setLanguage(.zhCN)
        journey.wait("bilingual Adventure Stars row") {
            !editor.queryLoading &&
                editor.rows.contains { $0.id == "adventureStars" && $0.name == "冒险星" && $0.displayValue == "7" }
        }

        guard let row = editor.rows.first(where: { $0.id == "coins" }) else {
            journey.fail("actual Coins row missing")
        }
        var staged: Bool?
        editor.stage(row.id, operation: "set", value: 98765, workspace: editor.workspaceID,
                     baseline: row.baselineGeneration, accepted: { staged = $0 })
        journey.wait("stopped physical Save preview") { staged == true && editor.review.count == 1 && editor.canApply }
        let preview = try Data(contentsOf: source)
        journey.require(preview == original, "Save preview wrote disk")

        editor.apply(baseline: editor.baselineGeneration)
        journey.wait("verified exact stopped Save receipt", timeout: 20) {
            editor.receipt?.verified == true && !editor.busy && !editor.queryLoading
        }
        journey.require(editor.receipt?.hot == false && editor.receipt?.runtimeReloaded == false &&
                        editor.receipt?.target.id == member && editor.receipt?.previousSnapshotId != nil,
                        "disk receipt claimed live reload or omitted prior snapshot")
        let siblingAfter = try Data(contentsOf: other)
        journey.require(siblingAfter == siblingOriginal, "editing one Save changed sibling")
        journey.wait("updated Coins readback") {
            editor.rows.contains { $0.id == "coins" && $0.displayValue == "98765" && $0.editable }
        }

        editor.close()
        journey.wait("actual Save workspace retired") { editor.workspaceID == nil && !context.session.currentStatus.busy }
        journey.changeLanguage(.en)
    }

    private static func verifySearch(_ journey: MountedPackParity, context: TrainerPackContext,
                                     model: TrainerPackModel) {
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization) else {
            journey.fail("no Vampire Survivors Workbench catalog")
        }
        let localization = journey.localization
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let entries = search.search("", localization)
            let ids = entries.map(\.id)
            journey.require(Set(ids).count == ids.count && entries.allSatisfy(\.canNavigate),
                            "duplicate or non-navigable workbench search destination")
            journey.require(search.search("speedhack", localization).contains { $0.id == "control.gameSpeed" },
                            "speedhack alias missing from search")
            journey.require(search.search("白死神", localization).contains { $0.id == "control.preventWhiteHand" },
                            "preventWhiteHand Chinese search missing")
            journey.require(search.search("冒险星", localization).contains { $0.id == "control.adventureStars" },
                            "adventureStars Chinese search missing")
            MountedPackParity.checkManagementSearch(search, context: context, localization: localization,
                alternate: alternate, expected: ["refreshStatus", "saveEditor", "saveManagement", "disableAll",
                                                "profiles", "shortcuts", "log", "diagnostics", "logHistory",
                                                "clearLogs", "maintenance.prepare", "maintenance.restore"])
        }
        journey.changeLanguage(.en)
        guard let stars = search.search("", localization).first(where: { $0.id == "control.adventureStars" }) else {
            journey.fail("missing collapsed adventureStars search destination")
        }
        model.expandedSections.remove("values")
        search.reveal(stars, navigate: { _ in })
        journey.require(model.expandedSections.contains("values"), "search did not expand collapsed values")
        model.expandedSections.remove("values")
    }
}
