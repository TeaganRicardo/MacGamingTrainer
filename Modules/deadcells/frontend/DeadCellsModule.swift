import Foundation
import SwiftUI
import TrainerCore

struct DeadCellsGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation(moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns")
    // The worker settles a lost worker's request from the game's kept mailbox receipt.
    static let recoversLostOutcomes = true

    static func makeModel(services: TrainerModuleServices) -> DeadCellsModel {
        DeadCellsModel(services: services)
    }

    static func makeContent(model: DeadCellsModel) -> DeadCellsView {
        DeadCellsView(model: model)
    }

    static func workbenchSections(model: DeadCellsModel) -> [TrainerWorkbenchSectionItem] {
        DeadCellsWorkbenchSection.allCases.map { section in
            var item = section.item
            if section == .values { item.onSelect = { model.settings.numericControlsExpanded = true } }
            return item
        }
    }

    /// Search only navigates. Each result reads the same reason as its
    /// control, inside the closure so building the catalog reads no state.
    static func workbenchSearch(model: DeadCellsModel) -> TrainerWorkbenchSearchCatalog? {
        let queryBinding = Binding(
            get: { model.searchQuery },
            set: { model.searchQuery = $0 }
        )
        return TrainerWorkbenchSearchCatalog(
            query: queryBinding,
            management: .init(sectionID: DeadCellsWorkbenchSection.management.id,
                              titleKey: DeadCellsWorkbenchSection.management.titleKey, resultIDPrefix: presentationKeyPrefix + "search.")
        ) { query, localization in
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var searchKeys: [String: [String]] = [:]
            @MainActor func entry(id: String, titleKey: String, detailKey: String, icon: TrainerSemanticIcon,
                                  sectionID: String, isAvailable: Bool, unavailableReason: String?,
                                  onNavigate: @escaping @MainActor () -> Void = {}) -> TrainerWorkbenchSearchCatalog.Result {
                searchKeys[id] = [titleKey, detailKey]
                return .init(id: id, title: localization.string(titleKey), detail: localization.string(detailKey),
                    icon: icon, sectionID: sectionID, isAvailable: isAvailable, canNavigate: true,
                    unavailableReason: unavailableReason, onNavigate: onNavigate)
            }
            let destinations = DeadCellsWorkbench.all.map { function in
                let reason = model.workbenchUnavailableReason(function)
                return entry(id: "deadcells.search.\(function.id)", titleKey: function.titleKey,
                    detailKey: function.detailKey ?? function.section.titleKey, icon: function.icon,
                    sectionID: function.section.id, isAvailable: reason == nil,
                    unavailableReason: reason.map { localization.string($0) })
            }
            let results = destinations
            guard !normalized.isEmpty else { return results }
            return TrainerWorkbenchSearch.matches(normalized, entries: results) { result in
                (searchKeys[result.id] ?? []).flatMap { key in
                    TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                }
            }
        }
    }

    static func makeManagementCatalog(
        model: DeadCellsModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        let canStartBackendAction = { model.hostActionsEnabled }
        let backendReason = { model.backendActionUnavailableKey.map { TrainerTextToken(key: $0) } }
        return TrainerManagementCatalog(
            refresh: .init(
                .refreshStatus,
                localization: localization,
                searchUnavailableReason: backendReason,
                enabled: canStartBackendAction,
                action: model.refreshFromHost
            ),
            disableAll: .init(
                .disableAll,
                localization: localization,
                searchUnavailableReason: { model.disableAllUnavailableReason },
                enabled: { model.disableAllUnavailableReason == nil },
                action: model.disableAll
            ),
            profiles: .init(
                .profiles, localization: localization,
                searchUnavailableReason: backendReason, enabled: canStartBackendAction
            ) {
                model.profileSection.isPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) {
                model.management.shortcutSettingsPresented = true
            },
            diagnostics: .init(
                .diagnostics, localization: localization,
                searchUnavailableReason: backendReason,
                enabled: canStartBackendAction,
                action: model.openDiagnostics
            ),
            saveEditor: .init(
                .saveEditor, localization: localization,
                searchUnavailableReason: backendReason, enabled: canStartBackendAction
            ) {
                toolWindows.open("deadcells-save-editor", localization.string("host.saveEditor.title")) {
                    model.makeSettingsEditor()
                }
            },
            additionalMaintenance: [.init(
                id: "workshop",
                title: localization.string("deadcells.workshop.title"),
                icon: .workshop, searchTitleKey: "deadcells.workshop.title",
                searchUnavailableReason: backendReason, enabled: canStartBackendAction
            ) {
                toolWindows.open("deadcells-workshop", localization.string("deadcells.workshop.title")) {
                    let export = DeadCellsWorkshopWindowState(model: model)
                    return TrainerToolWindowContent(canClose: { !export.busy }) {
                        DeadCellsWorkshopWindow(state: export)
                    }
                }
            }]
        )
    }

    static var managedBackupEditor: (@MainActor (DeadCellsModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in model.makeSettingsEditor(snapshotID: snapshot.id) }
    }

    // A module owns its own key namespace and resolves its packaged string
    // table through Core's TrainerModuleStringTable without touching Core.
    static let presentationKeyPrefix = "deadcells."

    static func presentationText(
        key: String,
        arguments: [String],
        language: TrainerPresentationLanguage
    ) -> String {
        DeadCellsPresentation.text(key, arguments: arguments, language: language)
    }
}
