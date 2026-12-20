import TrainerCore

extension DaveValue {
    var icon: TrainerSemanticIcon {
        switch self {
        case .oxygenLevel, .oxygenCapacity: .bottle
        case .rounds, .magazine: .charges
        case .swimSpeed: .waves
        case .damageMultiplier: .hit
        case .itemCount, .itemMultiplier: .box
        case .moneyMultiplier: .coin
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
}

enum DaveTheDiverCheats {
    private static let initialToggles = [
        feature(.oxygen, .bottle), feature(.damage, .shield), feature(.ammo, .charges),
        feature(.infiniteDrones, .wingedShoe), feature(.infiniteTraps, .box),
        feature(.weightless, .chest), feature(.stealth, .eyeOff), feature(.perfectCatch, .fish),
        feature(.infiniteBattery, .bolt)
    ]
    static let restaurantToggles = [
        feature(.infiniteWasabi, .sprout), feature(.infiniteStamina, .bolt), feature(.patientCustomers, .timerOff),
        feature(.perfectServiceResult, .starBase)
    ]
    private static let extraDiveToggles = [
        feature(.autoHarpoon, .focus), feature(.freezeFish, .pause), feature(.infiniteItems, .box),
        feature(.noMaterialConsume, .shield)
    ]
    private static let diveToggles = initialToggles + extraDiveToggles
    // Keep common toggles focused on core survival & supplies (10 rows total with multipliers + speed).
    private static let fishingIDs: Set<String> = [
        DaveShortcut.infiniteDrones.rawValue,
        DaveShortcut.infiniteTraps.rawValue,
        DaveShortcut.stealth.rawValue,
        DaveShortcut.perfectCatch.rawValue,
        DaveShortcut.autoHarpoon.rawValue,
        DaveShortcut.freezeFish.rawValue,
    ]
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
