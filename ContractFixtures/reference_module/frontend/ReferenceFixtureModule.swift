import Foundation
import SwiftUI
import TrainerCore

struct ReferenceFixtureGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation(
        moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns"
    )

    // Keep conservative defaults for this offline template. A real game
    // module enables recoversLostOutcomes only when its Worker implements the
    // exact kept-receipt contract, and declares quitResetSettingsPaths only
    // for that module's own durable desired-settings files.

    static func makeModel(services: TrainerModuleServices) -> ReferenceFixtureModel {
        ReferenceFixtureModel(services: services)
    }

    static func makeContent(model: ReferenceFixtureModel) -> ReferenceFixtureContent {
        ReferenceFixtureContent(model: model)
    }

    static var managedBackupEditor: (@MainActor (ReferenceFixtureModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in model.makeSaveEditorWindow(snapshotID: snapshot.id) }
    }

    // A module owns its own key namespace and resolves its packaged string
    // table through Core's TrainerModuleStringTable without touching Core.
    static let presentationKeyPrefix = "referenceFixture."

    static func presentationText(
        key: String,
        arguments: [String],
        language: TrainerPresentationLanguage
    ) -> String {
        ReferenceFixturePresentation.text(key, arguments: arguments, language: language)
    }
}
