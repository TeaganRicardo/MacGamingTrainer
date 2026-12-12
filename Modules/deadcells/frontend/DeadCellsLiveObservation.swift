import Foundation

struct DeadCellsLiveExit: Decodable, Equatable, Identifiable {
    let id: String
    let title: String
    let names: [String: String]?
}

struct DeadCellsLiveChoice: Decodable, Equatable, Identifiable {
    let id: String
    let title: String
    let names: [String: String]?
    let category: String?
}

/// A game-side reply, separate from the player's persisted desired settings.
struct DeadCellsLiveObservation: Decodable, Equatable {
    enum Phase: String, Decodable { case stopped, waiting, ready, stale }

    struct Encounter: Decodable, Equatable {
        let sceneId: Int
    }

    struct Row: Decodable, Equatable {
        enum Value: Decodable, Equatable {
            case boolean(Bool)
            case number(Double)

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let boolean = try? container.decode(Bool.self) {
                    self = .boolean(boolean)
                } else {
                    self = .number(try container.decode(Double.self))
                }
            }
        }

        let id: String
        let value: Value
    }

    let phase: Phase
    let pid: Int32?
    let runId: Int?
    let rows: [Row]
    let encounter: Encounter?
    let mutations: [String]?
    let mutationChoices: [DeadCellsLiveChoice]?
    let activeMutations: [DeadCellsLiveChoice]?
    let equipment: [DeadCellsLiveEquipment]?
    let spawnChoices: [DeadCellsLiveChoice]?
    let ammunition: [String: Ammunition]?
    private(set) var compatibleAffixes: DeadCellsLiveCompatibleAffixes?
    private let exitChoices: [DeadCellsLiveExit]?
    let permanentRunes: PermanentRunes?
    let wardrobeWitness: WardrobeWitness?
    private(set) var outfitSelection: WardrobeSelection?
    private(set) var headSelection: WardrobeSelection?
    let collectorSelection: CollectorSelection?
    private(set) var blueprintDiscovery: BlueprintDiscovery?

    var availableMutations: [DeadCellsLiveChoice] {
        let activeIDs = Set((activeMutations ?? []).map(\.id))
        return (mutationChoices ?? []).filter { !activeIDs.contains($0.id) }
    }

    struct BlueprintDiscovery: Decodable, Equatable {
        let choices: [DeadCellsLiveChoice]
    }

    struct CollectorSelection: Decodable, Equatable {
        let menuID: Int
        let id: String
        let cost: Int
        let investedCells: Int
        let unlocked: Bool
        let available: Bool
        let choice: DeadCellsLiveChoice?
    }

    struct Ammunition: Decodable, Equatable {
        let current: Int
        let capacity: Int

        var display: String { "\(current) / \(capacity)" }
    }

    struct WardrobeWitness: Decodable, Hashable {
        let kind: DeadCellsWardrobeKind
        let menuID: Int
        let outfitID: String
        let headID: String
    }

    struct WardrobeSelection: Decodable, Equatable {
        let menuID: Int?
        let currentID: String
        let current: DeadCellsLiveChoice?
        let choices: [DeadCellsLiveChoice]
    }

    struct PermanentRunes: Decodable, Equatable {
        let profileGeneration: Int
        let grants: [Grant]

        struct Grant: Decodable, Equatable {
            let id: String
            let available: Bool
            let owned: Bool
            let active: Bool
            let choice: DeadCellsLiveChoice?
        }
    }

    mutating func retainAffixChoices(from previous: Self) {
        guard compatibleAffixes == nil, let loaded = previous.compatibleAffixes,
              phase == .ready, previous.phase == .ready,
              let pid, pid == previous.pid, let runId, runId == previous.runId,
              let item = equipment?.first(where: { $0.slot == loaded.slot && $0.token == loaded.token }),
              previous.equipment?.contains(item) == true else { return }
        compatibleAffixes = loaded
    }

    mutating func retainProfileChoices(from previous: Self) {
        guard phase == .ready, previous.phase == .ready,
              let pid, pid == previous.pid, let runId, runId == previous.runId,
              let profile = permanentRunes?.profileGeneration,
              profile == previous.permanentRunes?.profileGeneration else { return }
        // Discovery is profile-owned, not tied to an open wardrobe or Collector.
        // A present list, including an empty one, always replaces the old one.
        if blueprintDiscovery == nil { blueprintDiscovery = previous.blueprintDiscovery }

        guard let witness = wardrobeWitness, witness == previous.wardrobeWitness else { return }
        switch witness.kind {
        case .outfit:
            if outfitSelection == nil, let loaded = previous.outfitSelection,
               loaded.menuID == witness.menuID, loaded.currentID == witness.outfitID {
                outfitSelection = loaded
            }
        case .head:
            if headSelection == nil, let loaded = previous.headSelection,
               loaded.menuID == witness.menuID, loaded.currentID == witness.headID {
                headSelection = loaded
            }
        }
    }

    mutating func clearProfileChoices() {
        blueprintDiscovery = nil
        clearWardrobeChoices()
    }

    mutating func clearWardrobeChoices() {
        outfitSelection = nil
        headSelection = nil
    }

    var exits: [DeadCellsLiveExit] { exitChoices ?? [] }

    var effectsCleared: Bool {
        flag("lifeLock") == false && flag("stopGameTime") == false && value("gameSpeed") == 1
            && DeadCellsLocalMultiplier.allCases.allSatisfy { (value($0.rawValue) ?? 1) == 1 }
            && (value("cellsMultiplier") ?? 1) == 1
            && !hasDropOverride
            && !additionalEffects.contains { flag($0) == true }
    }

    var hasActiveEffects: Bool {
        flag("lifeLock") == true || flag("stopGameTime") == true || value("gameSpeed").map { $0 != 1 } == true
            || DeadCellsLocalMultiplier.allCases.contains { value($0.rawValue).map { $0 != 1 } == true }
            || value("cellsMultiplier").map { $0 != 1 } == true
            || hasDropOverride
            || additionalEffects.contains { flag($0) == true }
    }

    private var hasDropOverride: Bool {
        DeadCellsCheats.runSettings.contains { (value($0.id) ?? -1) >= 0 }
    }

    private var additionalEffects: [String] { ["noMalaise", "unlimitedJumps", "freeMovement", "invincible", "unlimitedFlasks", "noSkillCooldowns", "noKnockback", "oneHitKills", "invisible", "rapidFire", "infiniteGold", "infiniteCells", "infiniteAmmo"] }

    func value(_ id: String) -> Double? {
        guard case .number(let value) = rows.first(where: { $0.id == id })?.value else { return nil }
        return value
    }

    func flag(_ id: String) -> Bool? {
        guard case .boolean(let enabled) = rows.first(where: { $0.id == id })?.value else { return nil }
        return enabled
    }
}
