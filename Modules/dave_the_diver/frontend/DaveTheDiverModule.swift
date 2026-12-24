import SwiftUI
import TrainerCore

struct DaveTheDiverGameModule: TrainerGameModule {
    static let quitResetSettingsPaths = ["\(descriptor.id)/dave-settings.json"]
    // The worker settles a lost worker's request from the game's kept mailbox receipt.
    static let recoversLostOutcomes = true
    static let presentation = TrainerGamePresentation(
        moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns", sidebarIconIsPixelArt: true
    )
    static let presentationKeyPrefix = "daveTheDiver."
    private static let strings = TrainerModuleStringTable(moduleID: descriptor.id)

    static func presentationText(
        key: String, arguments: [String], language: TrainerPresentationLanguage
    ) -> String {
        strings.string(key, language: language, arguments: arguments)
    }

    static func makeModel(services: TrainerModuleServices) -> DaveTheDiverModel {
        DaveTheDiverModel(services: services)
    }

    static func makeContent(model: DaveTheDiverModel) -> DaveTheDiverView {
        DaveTheDiverView(model: model)
    }

    static let values = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-values", titleKey: "daveTheDiver.section.values", icon: TrainerSemanticIcon.Section.metrics
    )
    static let common = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-common", titleKey: "daveTheDiver.section.common", icon: TrainerSemanticIcon.Section.general
    )
    static let fishing = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-fishing", titleKey: "daveTheDiver.section.fishing", icon: .fish
    )
    static let restaurant = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-restaurant", titleKey: "daveTheDiver.section.restaurant", icon: .fork
    )
    static let farm = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-farm", titleKey: "daveTheDiver.section.farm", icon: .sprout
    )
    static let items = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-items", titleKey: "daveTheDiver.section.items", icon: .chest
    )
    static let management = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-management", titleKey: "daveTheDiver.section.management",
        icon: TrainerSemanticIcon.Section.settings, separatedFromPrevious: true
    )

    static func workbenchSections(model: DaveTheDiverModel) -> [TrainerWorkbenchSectionItem] {
        [values, common, fishing, restaurant, farm, items, management]
    }

    static func workbenchSearch(model: DaveTheDiverModel) -> TrainerWorkbenchSearchCatalog? {
        TrainerWorkbenchSearchCatalog(
            query: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }),
            placeholderKey: "daveTheDiver.search.placeholder", emptyLabelKey: "daveTheDiver.search.empty"
        ) { query, localization in
            var searchKeys: [String: [String]] = [:]
            @MainActor func entry(_ key: String, _ section: TrainerWorkbenchSectionItem, _ icon: TrainerSemanticIcon,
                                  id: String? = nil, reason: TrainerTextToken? = nil) -> TrainerWorkbenchSearchCatalog.Result {
                searchKeys[id ?? key] = [key, section.titleKey]
                return .init(id: id ?? key, title: localization.string(key), detail: localization.string(section.titleKey),
                      icon: icon, sectionID: section.id, isAvailable: reason == nil, canNavigate: true,
                      unavailableReason: reason.map { localization.string($0) }, onNavigate: {
                          if section.id == values.id { model.numericControlsExpanded = true }
                      })
            }
            let numeric = DaveValue.allCases.filter { $0 != .gameSpeed }.map { field in
                entry(field.definition.label.rawKey, values, field.icon,
                      id: "daveTheDiver.search." + field.rawValue, reason: model.valueReason(field))
            }
            @MainActor func toggles(_ definitions: [TrainerCheatDefinition], in section: TrainerWorkbenchSectionItem)
                -> [TrainerWorkbenchSearchCatalog.Result] {
                definitions.map {
                    entry($0.label.rawKey, section, $0.icon, id: "daveTheDiver.search." + $0.id,
                          reason: model.featureReason($0.id))
                }
            }
            let commonControls = toggles(DaveTheDiverCheats.commonToggles, in: common)
            let fishingControls = toggles(DaveTheDiverCheats.fishingToggles, in: fishing)
            let restaurantControls = toggles(DaveTheDiverCheats.restaurantToggles, in: restaurant)
            let speed = entry(DaveValue.gameSpeed.definition.label.rawKey, common, DaveValue.gameSpeed.icon,
                              id: "daveTheDiver.search.gameSpeed", reason: model.valueReason(.gameSpeed))
            let farmControls = DaveTheDiverCheats.farmActions.map {
                entry($0.label.rawKey, farm, $0.icon, id: "daveTheDiver.search." + $0.id, reason: model.actionReason($0))
            } + toggles(DaveTheDiverCheats.farmToggles, in: farm)
            let itemControls = toggles(
                DaveGain.allCases.map { DaveTheDiverCheats.gainToggles[$0]! } + [DaveTheDiverCheats.keepMaterials], in: items
            ) + DaveGain.allCases.map {
                entry($0.rate.label.rawKey, items, $0.rate.icon, id: "daveTheDiver.search." + $0.rateID,
                      reason: model.featureReason($0.rawValue))
            } + [entry("daveTheDiver.metric.ownedItems", items, .chest, reason: model.storageReason)]
            let sceneControls = commonControls + [speed] + fishingControls + restaurantControls
            let entries = numeric + sceneControls + farmControls + itemControls + [
                entry("host.saveManagement", management, .archive,
                      reason: model.admission.issue(for: DaveTheDiverCommand.status, connected: false)),
                entry("host.refreshStatus", management, .refresh, reason: model.unavailableReason(.status)),
                entry("daveTheDiver.manage.prepare", management, .hammer, reason: model.setupReason(.prepare)),
                entry("daveTheDiver.manage.restore", management, .undo, reason: model.setupReason(.restore)),
                entry("host.disableAll", management, TrainerSemanticIcon.Tool.disableAll, reason: model.disableAllReason),
                entry("host.shortcutSettings", management, TrainerSemanticIcon.Tool.shortcuts),
                entry("daveTheDiver.diagnostics.title", management, TrainerSemanticIcon.Tool.diagnostics,
                      reason: model.unavailableReason(.diagnostics))
            ]
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return entries }
            return TrainerWorkbenchSearch.matches(query, entries: entries) { item in
                ((searchKeys[item.id] ?? []) + searchAliases(item.id)).flatMap { key in
                    TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                }
            }
        }
    }

    private static func searchAliases(_ id: String) -> [String] {
        if id == "daveTheDiver.diagnostics.title" { return ["daveTheDiver.diagnostics.export"] }
        if id == "host.saveManagement" {
            return ["host.save.createBackup", "host.restore", "daveTheDiver.saves.steam", "daveTheDiver.saves.local"]
        }
        let prefix = "daveTheDiver.search."
        guard id.hasPrefix(prefix) else { return [] }
        switch String(id.dropFirst(prefix.count)) {
        case "gold", "moneyMultiplier":
            return ["daveTheDiver.search.currency"]
        case "bei":
            return ["daveTheDiver.search.currency", "daveTheDiver.search.seaPeople"]
        case "trust":
            return ["daveTheDiver.search.seaPeople"]
        case "research", "hitGrace":
            return [id]
        case "drones", "infiniteDrones":
            return ["daveTheDiver.search.drones"]
        case "chefFlame", "followers", "stamina", "serving", "likes", "charm", "tips", "otherSales":
            return [restaurant.titleKey]
        case "wasabi", "infiniteWasabi":
            return [restaurant.titleKey, "daveTheDiver.search.condiment"]
        case "damageMultiplier":
            return ["daveTheDiver.search.attack"]
        case "autoHarpoon":
            return ["daveTheDiver.search.harpoon"]
        case "freezeFish":
            return ["daveTheDiver.search.freeze"]
        case "infiniteItems", "itemCount":
            return ["daveTheDiver.search.items"]
        case "perfectCatch":
            return ["daveTheDiver.search.threeStars"]
        default:
            return []
        }
    }

    static func makeManagementCatalog(
        model: DaveTheDiverModel, localization: TrainerLocalizationStore, toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization,
                           enabled: { model.canRefreshFromHost }, action: model.refreshFromHost),
            disableAll: .init(.disableAll, localization: localization,
                              enabled: { model.disableAllReason == nil }, action: model.disableAll),
            shortcuts: .init(.shortcuts, localization: localization) { model.showShortcuts = true },
            diagnostics: .init(id: "diagnostics", title: localization.string("daveTheDiver.diagnostics.title"),
                               icon: TrainerSemanticIcon.Tool.diagnostics,
                               enabled: { model.unavailableReason(.diagnostics) == nil }, action: model.openDiagnostics),
            additionalMaintenance: [
                .init(id: "prepare", title: localization.string("daveTheDiver.manage.prepare"), icon: .hammer,
                      enabled: { model.setupReason(.prepare) == nil }) { model.confirmSetup = .prepare },
                .init(id: "restore", title: localization.string("daveTheDiver.manage.restore"), icon: .undo,
                      enabled: { model.setupReason(.restore) == nil }) { model.confirmSetup = .restore }
            ]
        )
    }
}
