import SwiftUI
import TrainerCore

struct DeadCellsGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation(sidebarIconSystemName: "flame.fill")
    static let presentationKeyPrefix = "deadcells."
    private static let table = TrainerModuleStringTable(moduleID: "deadcells")

    static func presentationText(
        key: String, arguments: [String], language: TrainerPresentationLanguage
    ) -> String {
        table.string(key, language: language, arguments: arguments)
    }

    static func makeModel(services: TrainerModuleServices) -> DeadCellsTrainerModel {
        DeadCellsTrainerModel(services: services)
    }

    static func makeContent(model: DeadCellsTrainerModel) -> DeadCellsTrainerView {
        DeadCellsTrainerView(model: model)
    }

    static func workbenchSections(model: DeadCellsTrainerModel) -> [TrainerWorkbenchSectionItem] {
        DeadCellsWorkbenchSection.allCases.map { section in
            TrainerWorkbenchSectionItem(id: section.id, titleKey: section.titleKey, icon: section.icon,
                                        separatedFromPrevious: section == .management) { model.showWorkbenchSection(section) }
        }
    }

    static func workbenchSearch(model: DeadCellsTrainerModel) -> TrainerWorkbenchSearchCatalog? {
        TrainerWorkbenchSearchCatalog(
            query: Binding(get: { model.workbenchSearch }, set: { model.workbenchSearch = $0 }),
            placeholderKey: "deadcells.workbench.search",
            emptyLabelKey: "deadcells.workbench.searchEmpty",
            search: { query, localization in
                DeadCellsWorkbenchCatalog.matches(query) { key in
                    TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                }.map { entry in
                    let reason = model.searchBlockReason(for: entry.titleKey)
                    return TrainerWorkbenchSearchCatalog.Result(
                        id: entry.id, title: localization.string(entry.titleKey),
                        detail: localization.string(reason ?? entry.section.titleKey),
                        icon: entry.icon, sectionID: entry.section.id, canNavigate: reason == nil,
                        targetID: entry.searchAnchor,
                        onNavigate: { model.showWorkbenchSection(entry.section) }
                    )
                }
            }
        )
    }

    static func makeManagementCatalog(
        model: DeadCellsTrainerModel, localization: TrainerLocalizationStore, toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization,
                           enabled: { model.hostActionsEnabled }, action: model.refreshFromHost),
            disableAll: .init(.disableAll, localization: localization,
                              enabled: { model.canMutate }, action: model.disableAll),
            shortcuts: .init(.shortcuts, localization: localization,
                             enabled: { model.canAcceptManagementActionsFromHost },
                             action: { model.shortcutSettingsPresented = true }),
            diagnostics: .init(id: "diagnostics", title: localization.string("deadcells.diagnostics.title"),
                                icon: TrainerSemanticIcon.Tool.diagnostics, enabled: { model.backendReady }) {
                model.diagnosticsPresented = true
            },
            saveEditor: .init(id: "saveEditor", title: localization.string("deadcells.save.title"),
                              icon: TrainerSemanticIcon.Tool.saveEditor, enabled: { model.backendReady }) {
                toolWindows.open("deadcells-save-editor", localization.string("deadcells.save.title")) {
                    makeSaveEditorWindow(model: model)
                }
            },
            additionalMaintenance: [
                .init(id: "deadcells-workshop", title: localization.string("deadcells.mod.title"),
                      icon: TrainerSemanticIcon.Concept.controls, enabled: { model.backendReady }) {
                    toolWindows.open("deadcells-workshop", localization.string("deadcells.mod.title")) {
                        let workshop = model.makeWorkshopModel()
                        return TrainerToolWindowContent(canClose: { !workshop.busy }) {
                            DeadCellsWorkshopView(model: workshop)
                        }
                    }
                }
            ]
        )
    }

    static var managedBackupEditor: (@MainActor (DeadCellsTrainerModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in makeSaveEditorWindow(model: model, snapshotID: snapshot.id) }
    }

    @MainActor
    static func makeSaveEditorWindow(model: DeadCellsTrainerModel, snapshotID: String? = nil) -> TrainerToolWindowContent {
        let editor = model.makeSaveEditorModel(snapshotID: snapshotID)
        return TrainerToolWindowContent(canClose: { !editor.busy }, onClose: editor.close) {
            DeadCellsSaveEditorView(model: editor)
        }
    }
}
