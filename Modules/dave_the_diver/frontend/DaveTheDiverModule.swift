import SwiftUI
import TrainerCore

struct DaveTheDiverGameModule: TrainerGameModule {
    static let quitResetSettingsPaths = ["\(descriptor.id)/dave-settings.json"]
    // The worker settles a lost worker's request from the game's kept mailbox receipt.
    static let recoversLostOutcomes = true
    static let presentation = DaveTheDiverPresentation.configuration
    static let presentationKeyPrefix = "daveTheDiver."

    static func presentationText(
        key: String, arguments: [String], language: TrainerPresentationLanguage
    ) -> String {
        DaveTheDiverPresentation.text(key, arguments: arguments, language: language)
    }

    static func makeModel(services: TrainerModuleServices) -> DaveTheDiverModel {
        DaveTheDiverModel(services: services)
    }

    static func makeContent(model: DaveTheDiverModel) -> DaveTheDiverView {
        DaveTheDiverView(model: model)
    }

    static let values = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-values", titleKey: "host.section.values", icon: TrainerSemanticIcon.Section.metrics
    )
    static let common = TrainerWorkbenchSectionItem(
        id: "\(descriptor.id)-workbench-common", titleKey: "host.section.common", icon: TrainerSemanticIcon.Section.general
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
        id: "\(descriptor.id)-workbench-management", titleKey: "host.section.management",
        icon: TrainerSemanticIcon.Section.settings, separatedFromPrevious: true
    )
}
