import Foundation

/// One game command. The recovery journal keeps it whole, so a replacement
/// Worker judges a retained receipt by the same rules as the one that sent it.
struct VampireSurvivorsRequest: Codable, Equatable {
    typealias Key = VampireSurvivorsSettings.Key

    let method: String
    let packet: String
    /// Settings the player chose with this command. They are saved once its
    /// receipt settles, whichever Worker settles it.
    var preferences: [String: Int]? = nil

    // MARK: Settings

    static func effect(_ delta: VampireSurvivorsSettings.Delta, method: String) -> Self {
        .init(method: method, packet: "set_effect:\(delta.key.controlID):\(delta.points)",
              preferences: [delta.key.rawValue: delta.points])
    }

    /// One receipt for every setting that differs from the game.
    static func restore(_ plan: [VampireSurvivorsSettings.Delta], preferences: VampireSurvivorsSettings? = nil) -> Self? {
        guard !plan.isEmpty else { return nil }
        let list = plan.map { "\($0.key.controlID)=\($0.points)" }.joined(separator: ",")
        return .init(method: "restore_preferences", packet: "restore_preferences:" + list,
                     preferences: preferences?.points)
    }

    /// Disconnecting ends the effects and keeps the saved settings; Disable All
    /// and Quit reset both.
    static func clear(resettingPreferences: Bool) -> Self {
        .init(method: "clear_effects", packet: "clear_effects",
              preferences: resettingPreferences ? VampireSurvivorsSettings().points : nil)
    }

    // MARK: Values and actions

    init(method: String, packet: String, preferences: [String: Int]? = nil) {
        self.method = method
        self.packet = packet
        self.preferences = preferences
    }

    init(_ command: SelectedWorkerCommand, params: BackendFields, catalog: VampireSurvivorsCatalog) throws {
        var fields = params
        func invalid() -> WorkerFailure { .invalid("Invalid parameters for \(command.rawValue).") }
        func text(_ key: String) throws -> String {
            guard case .string(let value) = fields.removeValue(forKey: key) else { throw invalid() }
            return value
        }
        func owner(_ key: String) throws -> String {
            let token = try text(key)
            guard VampireSurvivorsNativeStatus.validOwner(token) else { throw invalid() }
            return token
        }
        func whole(_ key: String, _ bounds: ClosedRange<Int>) throws -> Int {
            guard let value = fields.removeValue(forKey: key)?.number.flatMap(Int.init(exactly:)),
                  bounds.contains(value) else { throw invalid() }
            return value
        }
        func entry(_ key: String, in list: [String: VampireSurvivorsCatalog.Entry]) throws -> String {
            let id = try text(key)
            guard list[id] != nil else { throw invalid() }
            return id
        }
        func value(_ rows: [VampireSurvivorsValue]) throws -> [String] {
            let id = try text("field")
            guard let row = rows.first(where: { $0.id == id }), let bounds = row.bounds,
                  let number = fields.removeValue(forKey: "value")?.number, bounds.contains(number),
                  !row.whole || number == number.rounded() else { throw invalid() }
            return [id, row.whole ? String(Int(number)) : String(number)]
        }

        let parts: [String]
        switch command {
        case .setRunValue:
            parts = ["run_value", try owner("runOwner")] + (try value(VampireSurvivorsValue.run))
        case .setProfileValue:
            parts = ["profile_value", try owner("profileOwner")] + (try value(VampireSurvivorsValue.profile))
        case .runAction:
            let run = try owner("runOwner"), action = try text("action")
            guard VampireSurvivorsProjection.runActions.contains(action) else { throw invalid() }
            parts = ["run_action", run, action]
        case .spawnTreasure:
            let run = try owner("runOwner"), chest = try text("chest")
            guard VampireSurvivorsProjection.chests.contains(chest) else { throw invalid() }
            parts = ["spawn_treasure", run, chest]
        case .spawnPickup:
            let run = try owner("runOwner"), pickup = try text("pickup")
            guard VampireSurvivorsCatalog.curatedPickupIDs.contains(pickup) else { throw invalid() }
            parts = ["spawn_pickup", run, pickup]
        case .triggerRandomEvent:
            let run = try owner("runOwner"), event = try text("event")
            guard VampireSurvivorsCatalog.curatedEventIDs.contains(event) else { throw invalid() }
            parts = ["trigger_random_event", run, event]
        case .setEquipmentLevel, .maxEquipmentLevel, .removeEquipment:
            let run = try owner("runOwner"), instance = try text("instance")
            let row = instance.split(separator: ":", omittingEmptySubsequences: false)
            guard row.count == 3, let item = catalog.weapons[String(row[2])], Int(row[1]) != nil else { throw invalid() }
            switch command {
            case .removeEquipment: parts = ["remove_equipment", run, instance]
            case .setEquipmentLevel: parts = ["set_equipment_level", run, instance, String(try whole("level", 1...99))]
            default: parts = ["set_equipment_level", run, instance, String(item.maxLevel ?? 1)]
            }
        case .acquireEquipment:
            let run = try owner("runOwner"), id = try entry("item", in: catalog.weapons)
            parts = ["acquire_equipment", run, catalog.weapons[id]?.kind == "passive" ? "passive" : "weapon", id,
                     String(try whole("level", 1...catalog.highestLevel))]
        case .grantArcana:
            parts = ["grant_arcana", try owner("runOwner"), try entry("arcana", in: catalog.arcanas)]
        case .setPowerupRank:
            let profile = try owner("profileOwner"), id = try entry("powerup", in: catalog.powerups)
            parts = ["set_powerup_rank", profile, "\(id)=\(try whole("rank", 0...catalog.powerUpMaxRank(id)))"]
        case .maxPowerupRank:
            let profile = try owner("profileOwner"), id = try entry("powerup", in: catalog.powerups)
            parts = ["set_powerup_rank", profile, "\(id)=\(catalog.powerUpMaxRank(id))"]
        case .maxAllPowerups:
            let all = catalog.powerups.keys.sorted().map { "\($0)=\(catalog.powerUpMaxRank($0))" }
            parts = ["set_powerup_rank", try owner("profileOwner"), all.joined(separator: ",")]
        case .addGoldenEggs:
            parts = ["add_golden_eggs", try owner("profileOwner"), try entry("character", in: catalog.characters),
                     String(try whole("amount", 1...1_000_000))]
        case .clearCharacterEggs:
            parts = ["clear_character_eggs", try owner("profileOwner"), try entry("character", in: catalog.characters)]
        case .unlockSingle:
            let profile = try owner("profileOwner"), category = try text("category")
            guard let list = catalog.unlockable(category) else { throw invalid() }
            parts = ["unlock_single", profile, category, try entry("target", in: list)]
        case .bulkProgression:
            let profile = try owner("profileOwner"), group = try text("category")
            guard VampireSurvivorsCatalog.unlockCategories.contains(group) else { throw invalid() }
            parts = ["bulk_progression", profile, group]
        default:
            throw WorkerFailure.invalid("Unsupported live command.")
        }
        guard fields.isEmpty else { throw invalid() }
        self.init(method: command.rawValue, packet: parts.joined(separator: ":"))
    }

    // MARK: Proof

    private var parts: [String] { packet.split(separator: ":", omittingEmptySubsequences: false).map(String.init) }

    /// The settings a packet carries, by control ID.
    private var settings: [(Key, Int)]? {
        func setting(_ name: String, _ points: String) -> (Key, Int)? {
            guard let key = Key.allCases.first(where: { $0.controlID == name }), let value = Int(points),
                  key.valid(value) else { return nil }
            return (key, value)
        }
        let parts = parts
        switch parts.first {
        case "set_effect" where parts.count == 3:
            return setting(parts[1], parts[2]).map { [$0] }
        case "restore_preferences" where parts.count == 2:
            let rows = parts[1].split(separator: ",", omittingEmptySubsequences: false).compactMap { row -> (Key, Int)? in
                let pair = row.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
                return pair.count == 2 ? setting(pair[0], pair[1]) : nil
            }
            return rows.count == parts[1].split(separator: ",", omittingEmptySubsequences: false).count ? rows : nil
        case "clear_effects":
            return Key.allCases.map { ($0, $0.neutral) }
        default:
            return nil
        }
    }

    private func admits(_ status: VampireSurvivorsNativeStatus) -> Bool {
        guard status.runtimeReady else { return false }
        if packet == "clear_effects" { return true }
        if let settings { return settings.allSatisfy { $0.0.admits($0.1, status) } }
        return status.offlinePlay && owns(status)
    }

    /// A run or profile command names the owner it was shown for.
    private func owns(_ status: VampireSurvivorsNativeStatus) -> Bool {
        let parts = parts
        return parts.count > 2 &&
            (Self.profileCommands.contains(parts[0]) ? status.profile?.owner : status.run?.owner) == parts[1]
    }

    private static let profileCommands: Set<String> = [
        "profile_value", "set_powerup_rank", "add_golden_eggs", "clear_character_eggs", "unlock_single", "bulk_progression",
    ]

    /// The game library already read back what it wrote. This checks that the
    /// reading that arrives with the receipt is the same owner's and, wherever
    /// it can, that it shows the result.
    private func proved(_ receipt: VampireSurvivorsNativeReceipt) -> Bool {
        let parts = parts, status = receipt.status
        func same(_ actual: Double?, _ target: String) -> Bool {
            guard let actual, let target = Double(target) else { return false }
            return abs(actual - target) <= max(1e-3, abs(target) * 1e-6)
        }
        if packet == "clear_effects" {
            return Key.allCases.allSatisfy { key in
                key == .speedPoints ? status.speed == nil || status.speed == 1 : key.observedPoints(status) == key.neutral
            }
        }
        if let settings {
            let outcomes = receipt.entries
            if parts[0] == "restore_preferences" {
                guard let outcomes, Set(outcomes.keys) == Set(settings.map(\.0.controlID)) else { return false }
            }
            return settings.allSatisfy { key, points in
                switch outcomes?[key.controlID] ?? "confirmed" {
                case "confirmed": key.observedPoints(status) == points
                case "not_started": true
                default: false
                }
            }
        }
        guard owns(status) else { return false }
        switch parts[0] {
        case "run_value": return same(status.run?.values[parts[2]], parts[3])
        case "profile_value": return same(status.profile?.values[parts[2]], parts[3])
        case "set_powerup_rank":
            guard let ranks = status.profile?.powerUps else { return false }
            return parts[2].split(separator: ",").allSatisfy { row in
                let pair = row.split(separator: "=").map(String.init)
                return pair.count == 2 && (ranks[pair[0]] ?? 0) == Int(pair[1])
            }
        case "clear_character_eggs": return status.profile?.eggs.map { $0[parts[2]] == nil } == true
        case "add_golden_eggs":
            guard let eggs = status.profile?.eggs?[parts[2]], let added = Double(parts[3]) else { return false }
            return eggs >= added
        case "acquire_equipment":
            guard let level = Int(parts[4]),
                  let item = status.run?.equipment?.first(where: { $0.kind == parts[2] && $0.id == parts[3] }) else { return false }
            return item.level >= min(level, item.maxLevel)
        case "set_equipment_level":
            let instance = parts[2...4].joined(separator: ":")
            return status.run?.equipment?.contains { $0.instance == instance && $0.level == Int(parts[5]) } == true
        // Later items move up by one, so the list alone cannot tell which one left.
        case "remove_equipment": return status.run?.equipment != nil
        default: return true
        }
    }

    func mutation() throws -> VampireSurvivorsMutation {
        let speed = settings?.count == 1 && settings?.first?.0 == .speedPoints
        return .init(
            method: method, packet: Data(packet.utf8), proofContext: try JSONEncoder().encode(self),
            refusal: WorkerFailure("not_ready", speed ? "vampireSurvivors.issue.speedUnavailable"
                                                      : "vampireSurvivors.issue.refused"),
            packetTimeout: ["restore_preferences", "bulk_progression"].contains(parts[0]) ? 8 : 2,
            admits: admits,
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(VampireSurvivorsNativeReceipt.self, from: data),
                      receipt.command == parts[0], receipt.confirmed, receipt.status.consistent,
                      receipt.status.runtimeReady, proved(receipt) else { return nil }
                return .init(status: receipt.status, proof: ["packet": packet, "entries": receipt.entries ?? [:]])
            })
    }

    static func recovered(method: String, context: Data) -> Self? {
        guard let request = try? JSONDecoder().decode(Self.self, from: context), request.method == method else { return nil }
        return request
    }
}
