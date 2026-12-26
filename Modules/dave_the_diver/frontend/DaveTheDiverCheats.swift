import TrainerCore

extension DaveValue {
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
}

extension DaveGain {
    var rate: TrainerCheatDefinition {
        .init(id: rateID, kind: .value, label: .key("daveTheDiver.metric.\(rateID)"),
              icon: self == .moneyMultiplier ? .coin : .box,
              action: .init(command: DaveTheDiverCommand.setMultiplier.rawValue, valueParam: "value"))
    }
}

enum DaveTheDiverCheats {
    private static let initialToggles = [
        feature(.oxygen, .bottle), feature(.damage, .shield), feature(.ammo, .charges),
        feature(.infiniteDrones, .wingedShoe), feature(.infiniteTraps, .box),
        feature(.weightless, .chest), feature(.stealth, .eyeOff), feature(.perfectCatch, .fish)
    ]
    private static let serviceToggles = [
        feature(.infiniteWasabi, .sprout), feature(.infiniteStamina, .bolt), feature(.patientCustomers, .timerOff)
    ]
    private static let perfectService = feature(.perfectServiceResult, .starBase)
    private static let keepPortions = feature(.keepMenuPortions, .box)
    static let restaurantToggles = serviceToggles + [perfectService, keepPortions]
    // These rules follow their switch in every scene, on land as well.
    static let gainToggles = [
        DaveGain.moneyMultiplier: feature(.moneyMultiplier, .coin), .itemMultiplier: feature(.itemMultiplier, .box)
    ]
    static let keepMaterials = feature(.noMaterialConsume, .recycle)
    static let farmToggles = [feature(.fishFarmIgnoreDensity, .pool)]
    static let everywhere = Set(DaveGain.allCases.map(\.rawValue) + [keepMaterials.id] + farmToggles.map(\.id))
    static let farmActions = [
        action(.waterCrops, .water), action(.ripenCrops, .sprout), action(.breedFish, .fish)
    ]
    private static let extraDiveToggles = [
        feature(.autoHarpoon, .focus), feature(.freezeFish, .pause), feature(.infiniteItems, .box)
    ]
    private static let diveToggles = initialToggles + extraDiveToggles
    // These switches alter fish behaviour, rather than maintaining ordinary dive supplies.
    private static let fishingIDs: Set<String> = [DaveShortcut.stealth.rawValue, DaveShortcut.freezeFish.rawValue]
    static let commonToggles = diveToggles.filter { !fishingIDs.contains($0.id) }
    static let fishingToggles = diveToggles.filter { fishingIDs.contains($0.id) }
    // This order allocates default shortcut chords. The original switches keep theirs.
    static let toggles = diveToggles + serviceToggles + [perfectService] + farmToggles
        + DaveGain.allCases.map { gainToggles[$0]! } + [keepMaterials, keepPortions]
    static let catalog = TrainerCheatCatalog(definitions: toggles + farmActions
        + DaveValue.allCases.map(\.definition) + DaveGain.allCases.map(\.rate))

    private static func feature(_ action: DaveShortcut, _ icon: TrainerSemanticIcon) -> TrainerCheatDefinition {
        let id = action.rawValue
        return .init(id: id, kind: .toggle, label: .key("daveTheDiver.feature.\(id)"),
                     help: .key("daveTheDiver.feature.\(id).help"), icon: icon,
                     action: .init(command: DaveTheDiverCommand.setFeature.rawValue), shortcutID: id)
    }

    private static func action(_ command: DaveTheDiverCommand, _ icon: TrainerSemanticIcon) -> TrainerCheatDefinition {
        .init(id: "\(command)", kind: .oneShot, label: .key("daveTheDiver.feature.\(command)"),
              help: .key("daveTheDiver.feature.\(command).help"), icon: icon, action: .init(command: command.rawValue))
    }
}
