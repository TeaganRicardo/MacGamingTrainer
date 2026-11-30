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

    static func makeModel(services: TrainerModuleServices) -> DeadCellsModel {
        DeadCellsModel(services: services)
    }

    static func makeContent(model: DeadCellsModel) -> DeadCellsView {
        DeadCellsView(model: model)
    }

    static func workbenchSections(model: DeadCellsModel) -> [TrainerWorkbenchSectionItem] {
        [
            .init(id: "deadcells.live", titleKey: "deadcells.live.title", icon: TrainerSemanticIcon.Section.effects),
            .init(id: "deadcells.workshop", titleKey: "deadcells.mod.title", icon: TrainerSemanticIcon.Section.effects),
            .init(id: "deadcells.save", titleKey: "deadcells.save.title", icon: TrainerSemanticIcon.Tool.saveEditor),
        ]
    }

    static func makeManagementCatalog(
        model: DeadCellsModel, localization: TrainerLocalizationStore, toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization, enabled: { model.hostActionsEnabled },
                           action: model.refreshFromHost)
        )
    }
}
