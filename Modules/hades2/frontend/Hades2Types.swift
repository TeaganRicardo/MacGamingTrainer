import Foundation

struct MaterialResource: Identifiable, Equatable {
    struct Definition: Identifiable, Equatable {
        let id: String
        let name: String
        let englishName: String
        let sectionID: String
        let sectionTitle: String
        let englishSectionTitle: String
        let sortOrder: Int
        let officialDescription: [String: Hades2OfficialDescription]
    }

    let definition: Definition
    let count: Double
    let locked: Bool

    var id: String { definition.id }
}

struct Hades2OccurrenceTarget: Identifiable, Equatable {
    let id: String
    let kind: String
    let sourceID: String

    var titleKey: String { "hades2.occurrence.target.\(sourceID)" }
}

/// A catalog presentation identity, separate from acquisition and sorting.
struct Hades2BoonSourceGroup: Decodable, Equatable, Sendable {
    let id: String
    let title: String
    let englishTitle: String
}

/// Official text is independent from trainer-owned notes and row labels.
struct Hades2OfficialDescription: Equatable, Sendable {
    let text: String
    let unavailableValues: Bool

    static func decode(_ value: Any?) -> [String: Self] {
        guard let values = value as? [String: [String: Any]] else { return [:] }
        return values.compactMapValues { row in
            guard let text = row["text"] as? String, !text.isEmpty else { return nil }
            return Self(text: text, unavailableValues: row["unavailableValues"] as? Bool ?? false)
        }
    }
}

struct BoonOption: Identifiable, Equatable {
    let id: String
    let name: String
    let englishName: String
    let category: String
    let englishCategory: String
    let kind: String
    let group: String
    /// Stable language-neutral target identity. For exact trait acquisition this
    /// is the TraitData id; otherwise it falls back to the catalog row id.
    let targetID: String
    /// Whether `name` came from the supported build's official localization.
    let officialName: Bool
    let sectionTitle: String
    let englishSectionTitle: String
    let sourceId: String
    let sourceName: String
    let sourceEnglishName: String
    let nativeChoice: Bool
    let nativeChoiceTitle: String
    let nativeChoiceEnglishTitle: String
    /// Language-neutral resident strategy identity for exact acquisition.
    /// Empty for ordinary reward rows and synthetic native-choice actions.
    let acquisitionMode: String
    /// Catalog definitions from build data, not the current inventory, offers or
    /// equipped weapon. Keep unfamiliar acquisition modes runtime-scoped.
    var browsableWithoutRuntime: Bool {
        switch (group, acquisitionMode) {
        case ("pickup", ""):
            // The Well's curated trait rows are definitions, not rolled offers.
            return kind == "loot" || kind == "consumable" || kind == "trait"
        case ("olympian", ""), ("special", ""):
            return kind == "loot" || kind == "consumable"
        case ("exact", "ordinaryNative"), ("exact", "chaosBlessing"), ("exact", "chaosCurse"),
             ("exact", "seleneSpell"), ("exact", "direct"), ("exact", "costume"),
             ("exact", "keepsake"), ("exact", "storeTrait"), ("exact", "standaloneEffect"),
             ("exact", "weaponBase"), ("exact", "weaponAspect"), ("exact", "arcana"),
             ("exact", "familiar"), ("exact", "biomeState"):
            return true
        default:
            return false
        }
    }
    var supportsForceAcquisition: Bool { ["keepsake", "weaponAspect", "arcana"].contains(acquisitionMode) }
    /// The rarities an exact acquisition of this target accepts, in native
    /// order: one entry is a fixed rarity, none means it takes no rarity.
    let rarities: [String]
    /// Whether an exact acquisition of this target accepts a level above 1.
    let supportsLevel: Bool
    let sortSection: Int
    let sortGroup: Int
    let sortOrder: Int
    var sourceGroup: Hades2BoonSourceGroup? = nil
    var officialDescription: [String: Hades2OfficialDescription] = [:]
}

extension Sequence where Element == BoonOption {
    /// The resident catalog's section, source and item order.
    func catalogOrdered() -> [BoonOption] {
        sorted {
            if $0.sortSection != $1.sortSection { return $0.sortSection < $1.sortSection }
            if $0.sortGroup != $1.sortGroup { return $0.sortGroup < $1.sortGroup }
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.id < $1.id
        }
    }
}

/// The rarity and level one exact acquisition request carries. A nil rarity
/// is omitted: the target takes none.
enum Hades2AcquisitionTarget: String, Equatable {
    case exact
    case chaos
}

struct Hades2Acquisition: Equatable {
    let rarity: String?
    let level: Int
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    // Declaration order mirrors the workbench for diagnostics. The canonical
    // allocation and presentation order is Hades2WorkbenchCatalog.orderedShortcutActions.
    case invincibility, infiniteHealth, infiniteMana, infiniteMoney, infiniteRerolls
    case forceEnableRerolls, instantCastCooldown, hexAlwaysReady, infiniteAmmo, autoMiniGames
    case decreaseGameSpeed, increaseGameSpeed
    case boonRarityEnabled, acquireChaosPair, acquireExactBoon, openSellTraits
    case moneyMultiplierEnabled, resourceMultiplierEnabled
    case generateFlora, generateMining, generateDigging, generateShades, generateFishing, matureGarden
    case applyWorldExit
    case applyNextOccurrence, generateChamberFacility, generateChaosGate
    case spawnOlympian, spawnPickup, spawnSpecial
    case disableAll

    /// Stable legacy subset used only to interpret the v3 numeric layout.
    /// The retired damage toggle remains recognized as legacy data by the
    /// migration store, but is no longer a current shortcut action.
    static let legacyDigitActions: [ShortcutAction] = [
        .invincibility, .infiniteHealth, .infiniteMana, .instantCastCooldown, .hexAlwaysReady,
        .infiniteAmmo, .autoMiniGames, .moneyMultiplierEnabled, .disableAll,
    ]

    var id: String { rawValue }
    var featureKey: Hades2FeatureKey? { Hades2FeatureKey(rawValue: rawValue) }

    var isSpeedAdjustment: Bool { self == .decreaseGameSpeed || self == .increaseGameSpeed }


    var commonFeatureHelpKey: String? {
        switch self {
        case .infiniteMoney: "hades2.feature.infiniteMoney.help"
        case .infiniteRerolls: "hades2.feature.infiniteRerolls.help"
        default: nil
        }
    }

    var gatheringFamily: Hades2GatheringFamily? {
        switch self {
        case .generateFlora: .flora
        case .generateMining: .mining
        case .generateDigging: .digging
        case .generateShades: .shades
        case .generateFishing: .fishing
        default: nil
        }
    }

    /// Presentation key for this action's label. Resolved by the presentation
    /// boundary so a language switch updates the shortcut sheet live.
    var presentationKey: String {
        switch self {
        case .invincibility: return "hades2.feature.invincibility"
        case .infiniteHealth: return "hades2.feature.infiniteHealth"
        case .infiniteMana: return "hades2.feature.infiniteMana"
        case .infiniteMoney: return "hades2.feature.infiniteMoney"
        case .infiniteRerolls: return "hades2.feature.infiniteRerolls"
        case .instantCastCooldown: return "hades2.feature.instantCastCooldown"
        case .hexAlwaysReady: return "hades2.feature.hexAlwaysReady"
        case .infiniteAmmo: return "hades2.feature.infiniteAmmo"
        case .autoMiniGames: return "hades2.feature.autoMiniGames"
        case .decreaseGameSpeed: return "hades2.shortcut.decreaseGameSpeed"
        case .increaseGameSpeed: return "hades2.shortcut.increaseGameSpeed"
        case .matureGarden: return "hades2.garden.title"
        case .forceEnableRerolls: return "hades2.feature.forceEnableRerolls"
        case .boonRarityEnabled: return "hades2.feature.boonRarity"
        case .moneyMultiplierEnabled: return "hades2.feature.moneyMultiplier"
        case .resourceMultiplierEnabled: return "hades2.feature.resourceMultiplier"
        case .generateFlora: return "hades2.shortcut.generateFlora"
        case .generateMining: return "hades2.shortcut.generateMining"
        case .generateDigging: return "hades2.shortcut.generateDigging"
        case .generateShades: return "hades2.shortcut.generateShades"
        case .generateFishing: return "hades2.shortcut.generateFishing"
        case .spawnOlympian: return "hades2.shortcut.spawnOlympian"
        case .spawnPickup: return "hades2.shortcut.spawnPickup"
        case .spawnSpecial: return "hades2.shortcut.spawnSpecial"
        case .acquireChaosPair: return "hades2.shortcut.acquireChaosPair"
        case .acquireExactBoon: return "hades2.shortcut.acquireExactBoon"
        case .openSellTraits: return "hades2.shortcut.openPurgingPool"
        case .applyWorldExit: return "hades2.shortcut.applyWorldExit"
        case .applyNextOccurrence: return "hades2.shortcut.applyNextOccurrence"
        case .generateChamberFacility: return "hades2.facility.title"
        case .generateChaosGate: return "hades2.chaosGate.generate"
        case .disableAll: return "host.disableAll"
        }
    }
}
struct ElementCount: Identifiable, Equatable {
    static let ids = ["Fire", "Water", "Earth", "Air", "Aether"]

    let id: String
    let name: String
    let count: Double?
    var locked: Bool

    static func inDisplayOrder(_ observations: [ElementCount]) -> [ElementCount] {
        ids.map { id in
            observations.first { $0.id == id }
                ?? ElementCount(id: id, name: id, count: nil, locked: false)
        }
    }
}

struct Hades2DiagnosticCheck: Identifiable, Equatable {
    let id: String
    let name: String
    let nameArguments: [String]
    let ok: Bool
    let status: String?
    let detail: String
    let detailArguments: [String]

    static func decode(_ row: [String: Any]) -> Hades2DiagnosticCheck? {
        guard let name = row["name"] as? String, !name.isEmpty else { return nil }
        let nameArguments = (row["nameArguments"] as? [Any])?.map { String(describing: $0) } ?? []
        let detail = row["detail"] as? String ?? row["detail"].map { String(describing: $0) } ?? ""
        let detailArguments = (row["detailArguments"] as? [Any])?.map { String(describing: $0) } ?? []
        let id = (row["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ([name] + nameArguments).joined(separator: ":")
        return Hades2DiagnosticCheck(
            id: id,
            name: name,
            nameArguments: nameArguments,
            ok: row["ok"] as? Bool ?? false,
            status: row["status"] as? String,
            detail: detail,
            detailArguments: detailArguments
        )
    }
}

// MARK: - Current-run trait/buff inventory
//
// A row projected from live runtime state, never from the acquisition catalog
// and never from desired state. generation/run/instance identifiers form one
// ephemeral target snapshot; every mutation is re-resolved by the resident
// runtime before applying any game-owned operation.

enum TraitLevelCapability: String, Codable, Equatable, Sendable {
    case none
    case increaseOne
}

enum TraitRarityCapability: String, Codable, Equatable, Sendable {
    case none
    case setExact
}

enum TraitRemovalCapability: String, Codable, Equatable, Sendable {
    case none
    case singleInstanceForce
}

struct CurrentRunTrait: Identifiable, Equatable, Sendable {
    /// Ephemeral resident/run identity. None of these values are durable.
    let generationID: String
    let runID: String
    let instanceID: String

    /// Language-neutral runtime identity plus official localized presentation.
    let name: String
    let displayName: String
    let englishName: String
    let family: String
    let sourceID: String
    let sourceName: String
    let sourceEnglishName: String

    let level: Int
    let rarity: String
    let availableRarities: [String]
    let sameNameCount: Int
    let remainingUses: Double?
    let lifecycleState: String
    let linkedTrait: String
    let linkedDisplayName: String
    let linkedEnglishName: String
    let canAdvanceLifecycle: Bool
    let canSetRemainingUses: Bool
    let canExpire: Bool

    let levelCapability: TraitLevelCapability
    let levelReason: String
    let rarityCapability: TraitRarityCapability
    let rarityReason: String
    let removalCapability: TraitRemovalCapability
    let removalReason: String
    let removalScopeAllMatching: Bool
    let deferredIssue: Int?
    var sourceGroup: Hades2BoonSourceGroup? = nil
    var officialDescription: [String: Hades2OfficialDescription] = [:]

    var id: String { "\(generationID):\(runID):\(instanceID)" }
    var hasTemporaryContextualControls: Bool {
        family == "temporary"
            && (remainingUses != nil || canSetRemainingUses || canExpire)
    }
    var hasContextualControls: Bool {
        hasTemporaryContextualControls || canAdvanceLifecycle
    }
    var canIncreaseLevel: Bool { levelCapability == .increaseOne }
    var canSetRarity: Bool { rarityCapability == .setExact }
    var canRemove: Bool { removalCapability != .none }
}

/// The identity scope the runtime reported, carried so the UI cannot imply more
/// than the backend proved.
struct CurrentRunTraitScope: Equatable, Sendable {
    let identityScope: String
    let isPersistent: Bool

    static let currentRun = CurrentRunTraitScope(
        identityScope: "currentRunInstance",
        isPersistent: false
    )
}

/// Hades wire families. Native generation and collection strategy stays in Lua.
enum Hades2GatheringFamily: String, CaseIterable, Identifiable {
    case flora, mining, digging, shades, fishing
    var id: String { rawValue }
    var titleKey: String { "hades2.gathering.family.\(rawValue)" }
    var collectionKey: String { "hades2.gathering.collection.\(rawValue)" }

    var shortcutAction: ShortcutAction {
        switch self {
        case .flora: .generateFlora
        case .mining: .generateMining
        case .digging: .generateDigging
        case .shades: .generateShades
        case .fishing: .generateFishing
        }
    }
}

struct Hades2GatheringTarget {
    let available: Bool
    let scopeToken: String?
    let reason: String?
}

/// The resident reports either a current-room placement token or the reason it cannot place this facility.
struct Hades2ChamberFacility: Identifiable, Equatable {
    var officialDescription: [String: Hades2OfficialDescription] = [:]
    let id: String
    let labelKey: String
    let scopeToken: String?
    let reason: String?
}
