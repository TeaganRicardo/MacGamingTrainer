import Foundation
import TrainerCore

enum DeadCellsPresentation {
    private static let table = TrainerModuleStringTable(
        moduleID: DeadCellsGameModule.descriptor.id,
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
