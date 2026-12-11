import Foundation
import SwiftUI
import TrainerCore

struct DeadCellsGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation(moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns")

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
            let common = DeadCellsWorkbenchSection.common
            let management = DeadCellsWorkbenchSection.management
            let plannedResults = DeadCellsPlannedFunctions.all.map { function in
                let reason = model.workbenchUnavailableReason(function)
                return TrainerWorkbenchSearchCatalog.Result(
                    id: "deadcells.search.\(function.id)",
                    title: localization.string(function.titleKey),
                    detail: localization.string(function.detailKey ?? function.section.titleKey),
                    icon: function.icon,
                    sectionID: function.section.id,
                    isAvailable: reason == nil,
                    canNavigate: true,
                    unavailableReason: reason.map { localization.string($0) },
                    onNavigate: {
                        if DeadCellsPlannedFunctions.expandedValues.contains(where: { $0.id == function.id }) {
                            model.numericControlsExpanded = true
                        }
                    }
                )
            }
            let desiredReason = model.desiredUnavailableReason.map { localization.string($0) }
            let commonResults = DeadCellsCheats.catalog.definitions.map { cheat in
                TrainerWorkbenchSearchCatalog.Result(
                    id: "deadcells.search.\(cheat.id)",
                    title: cheat.label.resolve(using: localization),
                    detail: localization.string(common.titleKey),
                    icon: cheat.icon,
                    sectionID: common.id,
                    isAvailable: desiredReason == nil,
                    unavailableReason: desiredReason,
                    onNavigate: {}
                )
            }
            let diagnosticsUnavailableKey = model.backendActionUnavailableKey
            // Match the Host Save action: the window may open while other commands are busy.
            let admission = model.admission
            let saveUnavailableKey: String? = if !admission.backendAvailable {
                "host.backend.error.unavailable"
            } else if !admission.protocolCompatible {
                "host.backend.error.protocolMismatch"
            } else {
                nil
            }
            let managementResults = [
                TrainerWorkbenchSearchCatalog.Result(
                    id: "deadcells.search.saveEditor",
                    title: localization.string("deadcells.saveEditor.title"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.saveEditor,
                    sectionID: management.id, isAvailable: diagnosticsUnavailableKey == nil,
                    canNavigate: true,
                    unavailableReason: diagnosticsUnavailableKey.map { localization.string($0) },
                    onNavigate: {}
                ),
                TrainerWorkbenchSearchCatalog.Result(
                    id: "deadcells.search.diagnostics",
                    title: localization.string("deadcells.manage.diagnostics"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.diagnostics,
                    sectionID: management.id,
                    isAvailable: diagnosticsUnavailableKey == nil,
                    unavailableReason: diagnosticsUnavailableKey.map { localization.string($0) },
                    // Search reveals the Management entry; the player opens the sheet.
                    onNavigate: {}
                ),
                TrainerWorkbenchSearchCatalog.Result(
                    id: "deadcells.search.saveManagement",
                    title: localization.string("host.saveManagement"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.saveManagement,
                    sectionID: management.id,
                    isAvailable: saveUnavailableKey == nil && model.canAcceptManagementActionsFromHost,
                    unavailableReason: saveUnavailableKey.map { localization.string($0) },
                    onNavigate: {}
                ),
            ]
            let results = plannedResults + commonResults + managementResults
            guard !normalized.isEmpty else { return results }
            return TrainerWorkbenchSearch.matches(normalized, entries: results) {
                [$0.title, $0.detail]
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
                enabled: { model.unavailableReason(.disableAll) == nil },
                action: model.disableAll
            ),
            profiles: .init(
                id: "profiles",
                title: localization.string("deadcells.manage.profiles"),
                icon: TrainerSemanticIcon.Tool.profiles,
                enabled: canStartBackendAction
            ) {
                model.profilesPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) {
                model.shortcutSettingsPresented = true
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
                icon: TrainerSemanticIcon.Section.settings,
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
