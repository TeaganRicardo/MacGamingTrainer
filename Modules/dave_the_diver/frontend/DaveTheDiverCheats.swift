import TrainerCore

enum DaveValue: String, CaseIterable {
    case oxygenLevel, oxygenCapacity, rounds, magazine, swimSpeed, drones
    case traps, depthBonus, hitGrace, breathTime, gameSpeed
    case carryCapacity, gold, bei, chefFlame, followers, wasabi, stamina, lootPrice, cargoPrice
    case research, trust, serving, likes, charm, tips, otherSales, battery, damageMultiplier, itemCount

    var icon: TrainerSemanticIcon {
        switch self {
        case .oxygenLevel, .oxygenCapacity: .bottle
        case .rounds, .magazine: .charges
        case .swimSpeed: .waves
        case .damageMultiplier: .hit
        case .itemCount: .box
        case .drones: .wingedShoe
        case .traps: .box
        case .depthBonus: .level
        case .hitGrace: .medicalShield
        case .breathTime: .timer
        case .gameSpeed: .speedometer
        case .carryCapacity: .chest
        case .gold: .coin
        case .bei: .coinStacks
        case .chefFlame: .flame
        case .followers: .people
        case .wasabi: .sprout
        case .stamina, .battery: .bolt
        case .lootPrice: .fish
        case .cargoPrice: .exchange
        case .research: .book
        case .trust: .people
        case .serving: .wingedShoe
        case .likes: .starBase
        case .charm: .people
        case .tips: .coin
        case .otherSales: .coinStacks
        }
    }

    var definition: TrainerCheatDefinition {
        .init(id: rawValue, kind: .value, label: .key("daveTheDiver.metric.\(rawValue)"),
              help: .key("daveTheDiver.metric.\(rawValue).help"), icon: icon,
              action: .init(command: (self == .gameSpeed ? DaveTheDiverCommand.setGameSpeed : .setValue).rawValue,
                            valueParam: "value"))
    }

    var usesIntegers: Bool {
        switch self {
        case .oxygenLevel, .oxygenCapacity, .rounds, .magazine, .drones, .traps, .itemCount,
             .gold, .bei, .chefFlame, .followers, .wasabi, .research, .trust, .likes,
             .charm, .tips, .otherSales: true
        default: false
        }
    }
}

enum DaveTheDiverCheats {
    private static let initialToggles = [
        feature(.oxygen, .bottle), feature(.damage, .shield), feature(.ammo, .charges),
        feature(.infiniteDrones, .wingedShoe), feature(.infiniteTraps, .box),
        feature(.weightless, .chest), feature(.stealth, .eyeOff), feature(.perfectCatch, .fish),
        feature(.infiniteBattery, .bolt)
    ]
    static let restaurantToggles = [
        feature(.infiniteWasabi, .sprout), feature(.infiniteStamina, .bolt), feature(.patientCustomers, .timerOff)
    ]
    private static let extraDiveToggles = [
        feature(.autoHarpoon, .focus), feature(.freezeFish, .pause), feature(.infiniteItems, .box)
    ]
    private static let diveToggles = initialToggles + extraDiveToggles
    // These switches alter fish behaviour, rather than maintaining ordinary dive supplies.
    private static let fishingIDs: Set<String> = [DaveShortcut.stealth.rawValue, DaveShortcut.freezeFish.rawValue]
    static let commonToggles = diveToggles.filter { !fishingIDs.contains($0.id) }
    static let fishingToggles = diveToggles.filter { fishingIDs.contains($0.id) }
    // Keep the original catalog order: it allocates default shortcut chords.
    static let toggles = diveToggles + restaurantToggles
    static let catalog = TrainerCheatCatalog(definitions: toggles + DaveValue.allCases.map(\.definition))

    private static func feature(_ action: DaveShortcut, _ icon: TrainerSemanticIcon) -> TrainerCheatDefinition {
        let id = action.rawValue
        return .init(id: id, kind: .toggle, label: .key("daveTheDiver.feature.\(id)"),
                     help: .key("daveTheDiver.feature.\(id).help"), icon: icon,
                     action: .init(command: DaveTheDiverCommand.setFeature.rawValue), shortcutID: id)
    }
}
