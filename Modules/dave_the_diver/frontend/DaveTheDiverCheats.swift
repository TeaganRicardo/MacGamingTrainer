import TrainerCore

enum DaveValue: String, CaseIterable {
    case oxygenLevel, oxygenCapacity, rounds, magazine, swimSpeed, drones
    case traps, depthBonus, hitGrace, breathTime, gameSpeed

    var icon: TrainerSemanticIcon {
        switch self {
        case .oxygenLevel, .oxygenCapacity: .bottle
        case .rounds, .magazine: .charges
        case .swimSpeed: .waves
        case .drones: .wingedShoe
        case .traps: .box
        case .depthBonus: .level
        case .hitGrace: .medicalShield
        case .breathTime: .timer
        case .gameSpeed: .speedometer
        }
    }

    var definition: TrainerCheatDefinition {
        .init(id: rawValue, kind: .value, label: .key("daveTheDiver.metric.\(rawValue)"),
              help: .key("daveTheDiver.metric.\(rawValue).help"), icon: icon,
              action: .init(command: DaveTheDiverCommand.setValue.rawValue, valueParam: "value"))
    }

    var usesIntegers: Bool {
        switch self {
        case .oxygenLevel, .oxygenCapacity, .rounds, .magazine, .drones, .traps: true
        default: false
        }
    }
}

enum DaveTheDiverCheats {
    static let toggles = [
        feature(.oxygen, .bottle), feature(.damage, .shield), feature(.ammo, .charges),
        feature(.infiniteDrones, .wingedShoe), feature(.infiniteTraps, .box)
    ]
    static let catalog = TrainerCheatCatalog(definitions: toggles + DaveValue.allCases.map(\.definition))

    private static func feature(_ action: DaveShortcut, _ icon: TrainerSemanticIcon) -> TrainerCheatDefinition {
        let id = action.rawValue
        return .init(id: id, kind: .toggle, label: .key("daveTheDiver.feature.\(id)"),
                     help: .key("daveTheDiver.feature.\(id).help"), icon: icon,
                     action: .init(command: DaveTheDiverCommand.setFeature.rawValue), shortcutID: id)
    }
}
