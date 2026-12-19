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

    static let live = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-live", titleKey: "daveTheDiver.section.live", icon: .waves
    )
    static let features: [TrainerCheatDefinition] = [
        feature("oxygen", .bottle), feature("ammo", .charges), feature("slow", .hourglass), feature("fast", .speedometer)
    ]

    private static func feature(_ id: String, _ icon: TrainerSemanticIcon) -> TrainerCheatDefinition {
        .init(id: id, kind: .toggle, label: .key("daveTheDiver.live.\(id)"),
              help: .key("daveTheDiver.live.\(id).help"), icon: icon,
              action: .init(command: DaveTheDiverCommand.setFeature.rawValue))
    }

    static let saves = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-saves", titleKey: "daveTheDiver.section.saves", icon: .folder
    )
    static let management = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-management", titleKey: "daveTheDiver.section.management",
        icon: .settings, separatedFromPrevious: true
    )

    static func workbenchSections(model: DaveTheDiverModel) -> [TrainerWorkbenchSectionItem] {
        [live, saves, management]
    }

    static func workbenchSearch(model: DaveTheDiverModel) -> TrainerWorkbenchSearchCatalog? {
        TrainerWorkbenchSearchCatalog(
            query: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }),
            placeholderKey: "daveTheDiver.search.placeholder", emptyLabelKey: "daveTheDiver.search.empty"
        ) { query, localization in
            @MainActor func entry(_ key: String, _ section: TrainerWorkbenchSectionItem, _ icon: TrainerSemanticIcon,
                                  reason: TrainerTextToken? = nil) -> TrainerWorkbenchSearchCatalog.Result {
                .init(id: key, title: localization.string(key), detail: localization.string(section.titleKey),
                      icon: icon, sectionID: section.id, isAvailable: reason == nil,
                      unavailableReason: reason.map { localization.string($0) }, onNavigate: {})
            }
            let entries = features.map {
                entry($0.label.rawKey, live, $0.icon, reason: model.featureReason($0.id))
            } + [
                entry("daveTheDiver.saves.local", saves, .folder),
                entry("daveTheDiver.saves.steam", saves, .folder),
                entry("host.saveManagement", management, .archive,
                      reason: model.backendStatus.admissionIssue(for: DaveTheDiverCommand.status, connected: false)),
                entry("host.refreshStatus", management, .refresh, reason: model.unavailableReason(.status)),
                entry("daveTheDiver.diagnostics.export", management, .diagnostics,
                      reason: model.unavailableReason(.diagnostics))
            ]
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return entries }
            return TrainerWorkbenchSearch.matches(query, entries: entries) { item in
                let aliases = item.id == "host.saveManagement"
                    ? [localization.string("host.save.createBackup"), localization.string("host.restore")] : []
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
            diagnostics: .init(id: "diagnostics", title: localization.string("daveTheDiver.diagnostics.export"),
                               icon: .diagnostics, enabled: { model.unavailableReason(.diagnostics) == nil },
                               action: { model.exportDiagnostics() })
        )
    }
}
