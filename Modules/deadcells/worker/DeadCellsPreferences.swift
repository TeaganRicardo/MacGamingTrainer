import Foundation

/// Persisted setting keys belong to the game adapter; control and shortcut IDs
/// (e.g. "invincibility") need not be identical to their setting ("invincible").
struct DeadCellsPreferences {
    typealias Fields = [String: Any]
    private enum Kind {
        case flag, multiplier, cellCount, chance

        var initial: Any {
            switch self {
            case .flag: return false
            case .multiplier: return 1.0
            case .cellCount: return 1
            case .chance: return -1
            }
        }
    }

    private static let kinds: [String: Kind] = [
        "gameSpeed": .multiplier, "movementSpeed": .multiplier, "damageMultiplier": .multiplier,
        "cellsMultiplier": .cellCount, "equipmentDropChance": .chance, "extraFoodDropChance": .chance,
        "extraGemDropChance": .chance, "blueprintDropChance": .chance,
        "infiniteHealth": .flag, "stopGameTime": .flag, "noMalaise": .flag, "unlimitedJumps": .flag,
        "invincible": .flag, "noSkillCooldowns": .flag, "noKnockback": .flag, "unlimitedFlasks": .flag,
        "oneHitKills": .flag, "invisible": .flag, "rapidFire": .flag, "infiniteGold": .flag, "infiniteCells": .flag,
        "infiniteAmmo": .flag, "freeMovement": .flag, "ignoreDoorConditions": .flag, "revealHidden": .flag,
    ]
    static let defaults = kinds.mapValues(\.initial)
    static let invalid = WorkerFailure("invalid_value", "deadcells.error.invalidValue")

    private(set) var desired = defaults
    private(set) var preferencesPending = false

    /// Replace a worker's detached state without treating it as a new player edit.
    mutating func restore(_ fields: Fields) throws -> WorkerReply {
        guard fields.keys == Self.defaults.keys else { throw Self.invalid }
        var restored = Fields()
        for (name, value) in fields { restored[name] = try Self.setting(name, value) }
        desired = restored
        return observation()
    }

    func observation(live: Fields? = nil) -> WorkerReply {
        var payload: Fields = ["connected": false, "desired": desired]
        payload["live"] = live
        return WorkerReply(payload, target: ["kind": "observation"])
    }

    mutating func set(_ params: Fields) throws -> WorkerReply {
        guard let name = params["feature"] as? String else { throw Self.invalid }
        var next = desired
        next[name] = try Self.setting(name, params["value"])
        return commit(next)
    }

    mutating func commit(_ settings: Fields, metadata: Fields = [:]) -> WorkerReply {
        desired = settings
        preferencesPending = true
        var payload = metadata
        payload["desired"] = settings
        return WorkerReply(payload)
    }

    static func normalizeProfile(_ payload: Fields, version: Int) throws -> Fields {
        guard payload["infiniteHealth"] != nil, payload["gameSpeed"] != nil, payload.keys.allSatisfy({ kinds[$0] != nil }) else {
            throw WorkerFailure("profile_read_failed", "deadcells.error.profileReadFailed",
                                diagnostic: "Profile features do not match the Dead Cells settings")
        }
        var normalized = defaults
        for (name, raw) in payload {
            var value = raw
            // Profiles written before the speed range was tightened accepted 0...10.
            if name == "gameSpeed", let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
               (0...10).contains(number.doubleValue) {
                value = min(3.0, max(0.25, number.doubleValue))
            }
            do { normalized[name] = try setting(name, value) }
            catch is WorkerFailure {
                throw WorkerFailure("profile_read_failed", "deadcells.error.profileReadFailed",
                                    diagnostic: "Profile feature value is invalid")
            }
        }
        return normalized
    }

    private static func setting(_ name: String, _ raw: Any?) throws -> Any {
        guard let kind = kinds[name] else { throw invalid }
        switch kind {
        case .chance:
            guard let value = BackendFiles.integer(raw), (-1...100).contains(value) else { throw invalid }
            return value
        case .cellCount:
            guard let value = BackendFiles.integer(raw), (1...20).contains(value) else {
                throw WorkerFailure("invalid_value", "deadcells.error.cellsMultiplierRange")
            }
            return value
        case .flag:
            guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw invalid }
            return value.boolValue
        case .multiplier:
            guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { throw invalid }
            guard (0.25...3.0).contains(value.doubleValue) else {
                throw WorkerFailure("invalid_value", "deadcells.error.\(name)Range")
            }
            // Round the original binary64 to hundredths, not an intermediate product by 100.
            return Double(String(format: "%.2f", value.doubleValue))!
        }
    }
}
