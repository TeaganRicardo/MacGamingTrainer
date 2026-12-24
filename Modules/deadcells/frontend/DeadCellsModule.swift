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
        DeadCellsWorkbenchSection.allCases.map(\.item)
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
            placeholderKey: "deadcells.workbench.search",
            emptyLabelKey: "deadcells.workbench.searchEmpty"
        ) { query, localization in
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let management = DeadCellsWorkbenchSection.management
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
                    unavailableReason: reason.map { localization.string($0) }, onNavigate: {
                        if DeadCellsWorkbench.expandedValues.contains(where: { $0.id == function.id }) {
                            model.settings.numericControlsExpanded = true
                        }
                    })
            }
            let managementUnavailableKey = model.backendActionUnavailableKey
            // Match the Host Save action: the window may open while other commands are busy.
            let admission = model.admission
            let saveUnavailableKey: String? = if !admission.backendAvailable {
                "host.backend.error.unavailable"
            } else if !admission.protocolCompatible {
                "host.backend.error.protocolMismatch"
            } else {
                nil
            }
            let managementReason = managementUnavailableKey.map { localization.string($0) }
            let managementResults = [
                entry(id: "deadcells.search.workshop", titleKey: "deadcells.workshop.title", detailKey: management.titleKey,
                    icon: .workshop, sectionID: management.id, isAvailable: managementUnavailableKey == nil, unavailableReason: managementReason),
                entry(id: "deadcells.search.saveEditor", titleKey: "deadcells.saveEditor.title", detailKey: management.titleKey,
                    icon: TrainerSemanticIcon.Tool.saveEditor, sectionID: management.id, isAvailable: managementUnavailableKey == nil, unavailableReason: managementReason),
                entry(id: "deadcells.search.diagnostics", titleKey: "deadcells.manage.diagnostics", detailKey: management.titleKey,
                    icon: TrainerSemanticIcon.Tool.diagnostics, sectionID: management.id, isAvailable: managementUnavailableKey == nil, unavailableReason: managementReason),
                entry(id: "deadcells.search.saveManagement", titleKey: "host.saveManagement", detailKey: management.titleKey,
                    icon: TrainerSemanticIcon.Tool.saveManagement, sectionID: management.id,
                    isAvailable: saveUnavailableKey == nil && model.canAcceptManagementActionsFromHost,
                    unavailableReason: saveUnavailableKey.map { localization.string($0) }),
            ]
            let results = destinations + managementResults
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
        return TrainerManagementCatalog(
            refresh: .init(
                .refreshStatus,
                localization: localization,
                enabled: canStartBackendAction,
                action: model.refreshFromHost
            ),
            disableAll: .init(
                .disableAll,
                localization: localization,
                enabled: { model.disableAllUnavailableReason == nil },
                action: model.disableAll
            ),
            profiles: .init(
                id: "profiles",
                title: localization.string("deadcells.manage.profiles"),
                icon: TrainerSemanticIcon.Tool.profiles,
                enabled: canStartBackendAction
            ) {
                model.profileSection.isPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) {
                model.management.shortcutSettingsPresented = true
            },
            diagnostics: .init(
                id: "diagnostics",
                title: localization.string("deadcells.manage.diagnostics"),
                icon: TrainerSemanticIcon.Tool.diagnostics,
                enabled: canStartBackendAction,
                action: model.openDiagnostics
            ),
            saveEditor: .init(
                id: "saveEditor", title: localization.string("deadcells.saveEditor.title"),
                icon: TrainerSemanticIcon.Tool.saveEditor, enabled: canStartBackendAction
            ) {
                toolWindows.open("deadcells-save-editor", localization.string("deadcells.saveEditor.title")) {
                    model.makeSettingsEditor()
                }
            },
            additionalMaintenance: [.init(
                id: "workshop",
                title: localization.string("deadcells.workshop.title"),
                icon: .workshop,
                enabled: canStartBackendAction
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
