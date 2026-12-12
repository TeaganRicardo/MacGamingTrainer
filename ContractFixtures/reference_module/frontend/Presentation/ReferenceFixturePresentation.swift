import Foundation
import SwiftUI
import TrainerCore

enum ReferenceFixturePresentation {
    private static let table = TrainerModuleStringTable(
        moduleID: ReferenceFixtureGameModule.descriptor.id,
        resolveArgumentKeys: true
    )

    static func text(
        _ key: String,
        arguments: [String] = [],
        language: TrainerPresentationLanguage
    ) -> String {
        table.string(key, language: language, arguments: arguments)
    }
}
