import SwiftUI
import TrainerCore

struct DaveTheDiverGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation(moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns")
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
    static let management = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-management", titleKey: "daveTheDiver.section.management",
        icon: .settings, separatedFromPrevious: true
    )

    static func workbenchSections(model: DaveTheDiverModel) -> [TrainerWorkbenchSectionItem] {
        [values, common, management]
    }

    static func workbenchSearch(model: DaveTheDiverModel) -> TrainerWorkbenchSearchCatalog? {
        TrainerWorkbenchSearchCatalog(
            query: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }),
            placeholderKey: "daveTheDiver.search.placeholder", emptyLabelKey: "daveTheDiver.search.empty"
        ) { query, localization in
            @MainActor func entry(_ key: String, _ section: TrainerWorkbenchSectionItem, _ icon: TrainerSemanticIcon,
                                  id: String? = nil, reason: TrainerTextToken? = nil) -> TrainerWorkbenchSearchCatalog.Result {
                .init(id: id ?? key, title: localization.string(key), detail: localization.string(section.titleKey),
                      icon: icon, sectionID: section.id, isAvailable: reason == nil,
                      unavailableReason: reason.map { localization.string($0) }, onNavigate: {
                          if section.id == values.id { model.numericControlsExpanded = true }
                      })
            }
            let numeric = DaveValue.allCases.map { field in
                entry(field.definition.label.rawKey, field == .gameSpeed ? common : values, field.icon,
                      id: "daveTheDiver.search." + field.rawValue, reason: model.valueReason(field))
            }
            let toggles = DaveTheDiverCheats.toggles.map {
                entry($0.label.rawKey, common, $0.icon, id: "daveTheDiver.search." + $0.id,
                      reason: model.featureReason($0.id))
            }
            let entries = numeric + toggles + [
                entry("host.saveManagement", management, .archive,
                      reason: model.backendStatus.admissionIssue(for: DaveTheDiverCommand.status, connected: false)),
                entry("host.refreshStatus", management, .refresh, reason: model.unavailableReason(.status)),
                entry("daveTheDiver.manage.prepare", management, .hammer, reason: model.setupReason(.prepare)),
                entry("daveTheDiver.manage.restore", management, .undo, reason: model.setupReason(.restore)),
                entry("host.disableAll", management, TrainerSemanticIcon.Tool.disableAll, reason: model.disableAllReason),
                entry("host.shortcutSettings", management, TrainerSemanticIcon.Tool.shortcuts),
                entry("daveTheDiver.diagnostics.export", management, .diagnostics,
                      reason: model.unavailableReason(.diagnostics))
            ]
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return entries }
            return TrainerWorkbenchSearch.matches(query, entries: entries) { item in
                let aliases = item.id == "host.saveManagement"
                    ? [localization.string("host.save.createBackup"), localization.string("host.restore"),
                       localization.string("daveTheDiver.saves.steam"), localization.string("daveTheDiver.saves.local")] : []
                return [item.title, item.detail] + aliases
            }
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
            diagnostics: .init(id: "diagnostics", title: localization.string("daveTheDiver.diagnostics.export"),
                               icon: .diagnostics, enabled: { model.unavailableReason(.diagnostics) == nil },
                               action: { model.exportDiagnostics() }),
            additionalMaintenance: [
                .init(id: "prepare", title: localization.string("daveTheDiver.manage.prepare"), icon: .hammer,
                      enabled: { model.setupReason(.prepare) == nil }) { model.confirmSetup = .prepare },
                .init(id: "restore", title: localization.string("daveTheDiver.manage.restore"), icon: .undo,
                      enabled: { model.setupReason(.restore) == nil }) { model.confirmSetup = .restore }
            ]
        )
    }
}
