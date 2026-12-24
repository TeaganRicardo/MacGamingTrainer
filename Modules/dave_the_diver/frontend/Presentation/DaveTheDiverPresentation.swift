import TrainerCore

enum DaveTheDiverPresentation {
    static let configuration = TrainerGamePresentation(
        moduleID: DaveTheDiverGameModule.descriptor.id,
        sidebarIconResource: "SidebarIcon.icns", sidebarIconIsPixelArt: true
    )
    private static let strings = TrainerModuleStringTable(moduleID: DaveTheDiverGameModule.descriptor.id)

    static func text(_ key: String, arguments: [String], language: TrainerPresentationLanguage) -> String {
        strings.string(key, language: language, arguments: arguments)
    }
}
