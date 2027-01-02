import AppKit
import SwiftUI
import TrainerCore

/// Search is navigation, not dispatch, and uses the real declared section,
/// native controls, availability, semantic icons and both locale tables.
@MainActor
enum DeadCellsPackNavigation {
    static func run(context: TrainerPackContext, localization: TrainerLocalizationStore) {
        let model = context.model
        let search = context.resolvedWorkbenchSearch(localization: localization)!
        let expected: [(String, [String])] = [
            ("values", ["health", "maxHealth", "cells", "gold", "flasks", "brutality", "tactics", "survival", "curse", "malaise", "ammo", "ammoSecondary", "scrollFragments", "levelTime", "areaKills", "activeBossCells", "extraJumps", "damageMultiplier", "cellsMultiplier", "movementSpeed"]),
            ("common", ["invincibility", "infiniteHealth", "noSkillCooldowns", "infiniteAmmo", "rapidFire", "invisible", "infiniteGold", "infiniteCells", "noMalaise", "freezeTimer", "gameSpeed"]),
            ("runActions", ["infiniteFlasks", "unlimitedJumps", "revealHidden", "oneHitKills", "noKnockback", "freeMovement", "ignoreDoorConditions", "refillFlasks", "liftCurse", "clearMalaise", "addScroll", "revealMap", "activateTeleporters", "refreshShop", "teleportToExit", "restockShop", "equipmentDropChance", "extraFoodDropChance", "extraGemDropChance", "blueprintDropChance"]),
            ("mutations", ["removeMutation", "resetMutations", "acquireMutation"]),
            ("equipment", ["equipmentEditor", "equippedSlot", "gearLevelInput", "gearQualityInput", "modifierChoice",
                           "gearLevel", "quality", "makeLegendary", "setModifier", "reforge", "acquireEquipment", "wearOutfit", "wearHead"]),
            ("progression", ["bossStemCells", "forgeLevel", "forgeInvestedPlusPlus", "forgeInvestedS", "recyclingLevel", "goldReservesLevel", "unlockBlueprint", "unlockRune", "unlockOutfit", "collectorProgress"]),
        ]
        let management = ["refreshStatus", "saveEditor", "saveManagement", "disableAll", "profiles", "shortcuts",
                          "log", "diagnostics", "logHistory", "clearLogs"]
        let rules = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case let .metrics(metrics, _) = group { return metrics }; return []
        }
        let offline = Set(model.workbench.rows.filter { row in
            row.action.offline != nil
        }.map(\.id)).union(rules.filter { metric in
            metric.edit?.action.offline != nil
        }.map(\.id))
        precondition(!model.connected)
        let baseline = model.state

        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let results = search.search("", localization)
            precondition(Set(results.map(\.id)).count == results.count)
            for (section, ids) in expected {
                let actual = results.filter { $0.sectionID == section }
                precondition(actual.map(\.id) == ids.map { "control." + $0 }, "Wrong search inventory for \(section)")
                let sectionTitle = model.workbench.sections.first { $0.id == section }!.title
                for (id, result) in zip(ids, actual) {
                    let metric = rules.first { $0.id == id }
                    let maximumOwner = rules.first { $0.maximumEdit?.id == id }
                    let row = model.workbench.rows.first { $0.id == id }
                    let editor = model.workbench.editors.first {
                        $0.id == id || $0.inputs.contains { $0.id == id } || $0.rows.contains { $0.id == id }
                    }
                    let input = editor?.inputs.first { $0.id == id }
                    let title = metric?.title ?? maximumOwner?.maximumEdit?.title ?? row?.title ?? input?.title ?? editor!.title
                    let icon = metric?.icon ?? maximumOwner?.icon ?? row?.icon ?? editor!.icon
                    let isEditorEntry = editor?.id == id || input != nil
                    let qualifier = [
                        "gearLevel": "deadcells.feature.gearLevel",
                        "quality": "deadcells.feature.quality",
                        "setModifier": "deadcells.feature.setModifier",
                        "makeLegendary": "host.control.currentEquipment",
                    ][id]
                    let titleText = localization.string(title)
                    let expectedTitle = qualifier.map { localization.string($0) }.map {
                        $0 == titleText ? titleText : titleText + " · " + $0
                    } ?? titleText
                    let sectionText = localization.string(sectionTitle)
                    let editorText = editor.map { localization.string($0.title) }
                    let expectedDetail = editor?.id != id && editorText != nil && editorText != sectionText
                        ? sectionText + " · " + editorText! : sectionText
                    let reason = metric.map(model.unavailableReason)
                        ?? maximumOwner?.maximumEdit.flatMap(model.maximumIssue)
                        ?? row.map(model.unavailableReason) ?? nil
                    precondition(result.title == expectedTitle && result.icon == .declared(icon)
                                 && result.detail == expectedDetail && result.canNavigate
                                 && result.isAvailable == (reason == nil) && result.isAvailable == (isEditorEntry || offline.contains(id))
                                 && result.unavailableReason == reason.map { localization.string($0) })
                    let query = localization.string(title, language: alternate) + " " + localization.string(sectionTitle, language: language)
                    precondition(search.search(query, localization).contains { $0.id == result.id })
                }
            }
            MountedPackParity.checkManagementSearch(search, context: context, localization: localization,
                                                    alternate: alternate, expected: management)
            let cooldown = localization.string("deadcells.feature.invisible.help", language: alternate)
            precondition(search.search(cooldown, localization).contains { $0.id == "control.invisible" },
                         "The reveal cooldown explanation must find Invisible in either language")
            precondition(model.state == baseline)
            precondition(!results.contains { $0.id == "control.goldMultiplier" })
            for id in ["health", "cells", "gold"] {
                let row = results.first { $0.id == "control." + id }!
                precondition(!row.isAvailable && row.unavailableReason?.isEmpty == false)
            }
            for id in ["health", "ammo", "movementSpeed"] {
                model.expandedSections.remove("values")
                search.query.wrappedValue = "Values"
                search.reveal(results.first { $0.id == "control." + id }!) { section, target, _ in
                    precondition(section == "values" && target == id)
                }
                precondition(model.expandedSections.contains("values") && search.query.wrappedValue.isEmpty)
            }
            let values = TrainerPackGame.workbenchSections(model: model).first { $0.id == "values" }!
            model.expandedSections.remove("values")
            search.query.wrappedValue = "Values"
            search.selectSection(values, navigate: { precondition($0 == "values") })
            precondition(model.expandedSections.contains("values") && search.query.wrappedValue.isEmpty)
        }
        localization.language = .en
        precondition(model.state == baseline && !context.session.currentStatus.busy && !model.shortcutSettingsPresented)

        // All 17 cards with a feature or lock have header buttons. Both
        // ammunition cards share one feature.
        let host = NSHostingView(rootView: TrainerPackView(model: model)
            .frame(width: 1050).environmentObject(localization).trainerTheme(.standard))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1050, height: 1250),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.contentView = nil; window.close(); localization.language = .en }
        let locks = Set(["infiniteHealth", "infiniteCells", "infiniteGold", "infiniteFlasks", "noMalaise",
                         "infiniteAmmo", "freezeTimer", "unlimitedJumps", "brutalityLock", "tacticsLock",
                         "survivalLock", "curseLock", "scrollFragmentsLock", "movementSpeedLock",
                         "damageMultiplierLock", "cellsMultiplierLock"].map { "trainer.lock." + $0 })
        let expectedLockCount = 17
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                let matches = nativeAccessibilityControls(host).filter { $0.identifier.map(locks.contains) == true }
                if matches.count == expectedLockCount && matches.allSatisfy({ $0.role == "AXButton" }) { break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            let actual = nativeAccessibilityControls(host)
            let matches = actual.filter { $0.identifier.map(locks.contains) == true }
            precondition(Set(matches.compactMap(\.identifier)) == locks && matches.count == expectedLockCount
                         && matches.allSatisfy { $0.role == "AXButton" })
            let valuesTitle = localization.string(model.workbench.sections.first { $0.id == "values" }!.title)
            let commonTitle = localization.string(model.workbench.sections.first { $0.id == "common" }!.title)
            guard let values = actual.first(where: { $0.role == "AXStaticText" && $0.text == valuesTitle }),
                  let common = actual.first(where: { $0.role == "AXStaticText" && $0.text == commonTitle }) else {
                preconditionFailure("Missing numeric or Common heading")
            }
            let low = min(values.frame.midY, common.frame.midY), high = max(values.frame.midY, common.frame.midY)
            precondition(!actual.contains { $0.role == "AXCheckBox" && $0.frame.midY > low && $0.frame.midY < high })
        }
    }
}
