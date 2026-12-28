import CoreFoundation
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
        "movementSpeedLocked": .flag, "damageMultiplierLocked": .flag, "cellsMultiplierLocked": .flag,
        "gameSpeed": .multiplier, "movementSpeed": .multiplier, "damageMultiplier": .multiplier,
        "cellsMultiplier": .cellCount, "equipmentDropChance": .chance, "extraFoodDropChance": .chance,
        "extraGemDropChance": .chance, "blueprintDropChance": .chance,
        "infiniteHealth": .flag, "stopGameTime": .flag, "noMalaise": .flag, "unlimitedJumps": .flag,
        "invincible": .flag, "noSkillCooldowns": .flag, "noKnockback": .flag, "unlimitedFlasks": .flag,
        "oneHitKills": .flag, "invisible": .flag, "rapidFire": .flag, "infiniteGold": .flag, "infiniteCells": .flag,
        "infiniteAmmo": .flag, "freeMovement": .flag, "ignoreDoorConditions": .flag, "revealHidden": .flag,
    ]
    static let defaults = kinds.mapValues(\.initial)
    private static let factors = DeadCellsMetricLocks.factors
    private static let legacyKeys = Set(defaults.keys).subtracting(factors.map { $0 + "Locked" })

    private static func inferGate(_ name: String, in settings: inout Fields) {
        if factors.contains(name), let factor = settings[name] as? NSNumber {
            settings[name + "Locked"] = factor.doubleValue != 1
        }
    }

    /// An unlocked target remains editable and saved, while the game gets its
    /// stock factor on reconnect.
    var effective: Fields {
        var values = desired
        for field in Self.factors where desired[field + "Locked"] as? Bool == false {
            values[field] = Self.defaults[field]
        }
        return values
    }
    static let invalid = WorkerFailure("invalid_value", "deadcells.error.invalidValue")

    private(set) var desired = defaults
    private(set) var preferencesPending = false

    /// Replace a worker's detached state without treating it as a new player edit.
    mutating func restore(_ fields: Fields) throws -> WorkerReply {
        let legacy = Set(fields.keys) == Self.legacyKeys
        guard legacy || fields.keys == Self.defaults.keys else { throw Self.invalid }
        var restored = Fields()
        for (name, value) in fields { restored[name] = try Self.setting(name, value) }
        if legacy { for field in Self.factors { Self.inferGate(field, in: &restored) } }
        desired = restored
        return observation()
    }

    func observation(live: Fields? = nil, independent: Bool = false) -> WorkerReply {
        var payload: Fields = ["connected": false, "desired": desired]
        payload["live"] = live
        return WorkerReply(payload, target: ["kind": independent ? "independent" : "observation"])
    }

    /// True when every committed setting equals its stock default.
    static func isDefault(_ settings: Fields) -> Bool {
        guard settings.keys == defaults.keys else { return false }
        for (name, value) in settings {
            guard let kind = kinds[name], let expected = defaults[name] else { return false }
            switch kind {
            case .flag:
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID(),
                      let target = expected as? Bool, number.boolValue == target else { return false }
            case .multiplier:
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let target = expected as? Double, number.doubleValue == target else { return false }
            case .cellCount, .chance:
                guard let actual = BackendFiles.integer(value), let target = expected as? Int,
                      actual == target else { return false }
            }
        }
        return true
    }

    /// The desired feature that stores one observed live field, if any.
    private static let featureByField: [String: String] = Dictionary(uniqueKeysWithValues: defaults.keys.map {
        ($0 == "infiniteHealth" ? "lifeLock" : $0, $0)
    })

    /// Whether writing this live field also changes a desired setting.
    static func tracks(field: String) -> Bool { featureByField[field] != nil }

    static func desiredKey(forLiveField field: String) -> String? { featureByField[field] }

    /// Replace the desired setting that tracks an observed live field.
    @discardableResult
    mutating func syncObserved(field: String, value: Any) throws -> Bool {
        guard let feature = Self.featureByField[field] else { return false }
        var next = desired
        next[feature] = try Self.setting(feature, value)
        Self.inferGate(feature, in: &next)
        desired = next
        return true
    }

    /// Set whether desired settings still wait for the game to apply them.
    mutating func markPending(_ pending: Bool) {
        preferencesPending = pending
    }

    /// Clear the pending marker after APPLY_PREFERENCES confirmed the desired settings.
    mutating func applied() {
        preferencesPending = false
    }

    /// Recompute whether the committed settings differ from the defaults.
    mutating func refreshPending() {
        preferencesPending = !Self.isDefault(desired)
    }

    /// Reset committed settings to the stock defaults after disabling effects.
    mutating func resetDesired() {
        desired = Self.defaults
        refreshPending()
    }

    mutating func set(_ params: Fields) throws -> WorkerReply {
        guard let name = params["feature"] as? String else { throw Self.invalid }
        var next = desired
        next[name] = try Self.setting(name, params["value"])
        Self.inferGate(name, in: &next)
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
            throw BackendStorageError.invalidPayload
        }
        let keys = Set(payload.keys)
        if (version < 2 && !keys.isSubset(of: legacyKeys)) || (version == 2 && keys != legacyKeys)
            || (version >= 3 && payload.keys != defaults.keys) {
            throw BackendStorageError.invalidPayload
        }
        var normalized = defaults
        for (name, raw) in payload {
            var value = raw
            // Profiles written before the v2 schema tightened the speed range accepted 0...10.
            if version < 2, name == "gameSpeed", let number = BackendFiles.number(raw, in: 0...10) {
                value = min(3.0, max(0.25, number))
            }
            do { normalized[name] = try setting(name, value) }
            catch is WorkerFailure { throw BackendStorageError.invalidPayload }
        }
        if version < 3 { for field in factors { inferGate(field, in: &normalized) } }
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
            guard let doubleValue = BackendFiles.number(raw) else { throw invalid }
            guard (0.25...3.0).contains(doubleValue) else {
                throw WorkerFailure("invalid_value", "deadcells.error.\(name)Range")
            }
            // Round the original binary64 to hundredths, not an intermediate product by 100.
            return Double(String(format: "%.2f", doubleValue))!
        }
    }
}
