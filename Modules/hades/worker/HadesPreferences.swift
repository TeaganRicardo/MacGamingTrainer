import CoreFoundation
import Foundation

/// Current Hades settings and all previously shipped document shapes. Existing
/// files stay untouched: enumerating profiles must never migrate them on disk.
enum HadesPreferences {
    typealias Fields = [String: Any]
    static let versions = 1...6
    static let aliases = ["fullHealth": "infiniteHealth", "moneyNoDecrease": "infiniteMoney",
                          "rerollsNoDecrease": "infiniteRerolls", "forceRerolls": "forceEnableRerolls"]
    static let toggles: Set<String> = [
        "invincibility", "infiniteMoney", "infiniteRerolls", "fullGodGauge", "infiniteHealth",
        "infiniteAmmo", "forceEnableRerolls", "boonRarityEnabled", "moneyMultiplierEnabled", "resourceMultiplierEnabled",
    ]
    static let multipliers: Set<String> = [
        "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
    ]
    static let featureKeys = toggles.union(multipliers).union([
        "dashBonus", "moneyMultiplier", "resourceMultiplier",
    ])
    static let rarities: Set<String> = ["Common", "Rare", "Epic", "Heroic"]
    static let resources: Set<String> = [
        "MetaPoints", "Gems", "SuperGems", "LockKeys", "SuperLockKeys", "GiftPoints", "SuperGiftPoints",
    ]
    static var defaults: Fields {
        var values: Fields = [
            "dashBonus": 0, "moneyMultiplier": 2, "resourceMultiplier": 2, "boonRarityTarget": "Heroic",
            "boonForceLegendary": false, "boonForceDuo": false, "fishingChance": NSNull(),
            "chaosGateChance": NSNull(), "gameSpeed": 1, "healthLock": NSNull(), "moneyLock": NSNull(),
            "rerollsLock": NSNull(), "resourceLocks": Fields(),
        ]
        for key in toggles { values[key] = false }
        for key in multipliers { values[key] = 1 }
        return values
    }

    static func profiles(in root: URL) -> ProfileStore {
        ProfileStore(root: root, versions: versions, payloadKey: "features", gameID: "hades",
                     includeShortcuts: false, requireSupportedVersionForEdit: true, migrate: { raw, _ in
            guard var shortcuts = raw["shortcuts"] as? Fields else { return raw }
            for (old, current) in aliases {
                if let value = shortcuts.removeValue(forKey: old), shortcuts[current] == nil { shortcuts[current] = value }
            }
            var migrated = raw
            migrated["shortcuts"] = shortcuts
            return migrated
        }, normalize: normalize)
    }

    static func load(from store: VersionedDocumentStore) throws -> Fields {
        try existing(from: store) ?? defaults
    }

    // A missing document is not proof that defaults were successfully saved.
    static func existing(from store: VersionedDocumentStore) throws -> Fields? {
        do {
            guard let loaded = try store.load() else { return nil }
            guard let raw = loaded.document["features"] as? Fields else { throw BackendStorageError.malformed }
            return try normalize(raw, loaded.version)
        } catch { throw failure(error, writing: false) }
    }

    static func save(_ features: Fields, to store: VersionedDocumentStore) throws {
        try preserveLegacySettings(in: store.path.deletingLastPathComponent(), code: "preferences_failed")
        do { try store.save(["features": features], requireSupportedVersion: true) }
        catch { throw failure(error, writing: true) }
    }

    static func preserveLegacySettings(in home: URL, code: String) throws {
        do { try HadesLegacySettingsBackup.preserve(in: home) }
        catch {
            throw WorkerFailure(code, "hades.error.legacySettingsBackupFailed", diagnostic: String(describing: error))
        }
    }

    static func newerSchema(_ error: Error) -> Bool {
        switch error {
        case BackendStorageError.unsupportedVersion(let version): return version > versions.upperBound
        case BackendStorageError.oversizedVersion: return true
        default: return false
        }
    }

    private static func failure(_ error: Error, writing: Bool) -> WorkerFailure {
        if newerSchema(error) {
            return WorkerFailure("preferences_unsupported_schema", "hades.error.preferencesNewerFormat")
        }
        return WorkerFailure("preferences_failed", writing ? "hades.error.preferencesFailed" : "hades.error.preferencesReadFailed",
                             diagnostic: String(describing: error))
    }

    private static func shape(_ keys: Set<String>, _ version: Int) -> Bool {
        var required = Set(defaults.keys)
        if version < 6 {
            required.subtract(["moneyMultiplierEnabled", "resourceMultiplierEnabled", "moneyMultiplier",
                               "resourceMultiplier", "resourceLocks"])
        }
        if version < 5 { required.subtract(["fishingChance", "chaosGateChance"]) }
        if version < 4 { required.subtract(["boonForceLegendary", "boonForceDuo"]) }
        if version < 3 {
            for (old, current) in aliases { required.remove(current); required.insert(old) }
        }
        if keys == required { return true }
        guard version == 1 else { return false }
        required.subtract(["healthLock", "moneyLock", "rerollsLock"])
        let original: Set<String> = ["invincibility", "moneyNoDecrease", "rerollsNoDecrease", "fullGodGauge",
                                     "damageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier", "dashBonus"]
        return keys == required || keys == required.subtracting(["boonRarityTarget"]) ||
            keys == original || keys == original.union(["boonRarityEnabled"]) ||
            keys == original.union(["boonRarityEnabled", "gameSpeed"])
    }

    static func number(_ value: Any?, _ range: ClosedRange<Double>, integral: Bool = false) throws -> Double {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              range.contains(n.doubleValue), !integral || n.doubleValue.rounded() == n.doubleValue
        else { throw BackendStorageError.malformed }
        return n.doubleValue
    }

    static func resourceLocks(_ raw: Any?) throws -> [String: Int] {
        guard let locks = raw as? Fields, resources.isSuperset(of: locks.keys) else {
            throw BackendStorageError.malformed
        }
        return try locks.mapValues { Int(try number($0, 0...1_000_000_000, integral: true)) }
    }

    static func normalize(_ raw: Fields, _ version: Int) throws -> Fields {
        guard shape(Set(raw.keys), version) else { throw BackendStorageError.malformed }
        var values = defaults
        for (name, value) in raw { values[aliases[name] ?? name] = value }
        for name in toggles.union(["boonForceLegendary", "boonForceDuo"]) {
            guard let field = values[name] as? NSNumber, CFGetTypeID(field) == CFBooleanGetTypeID()
            else { throw BackendStorageError.malformed }
        }
        guard let rarity = values["boonRarityTarget"] as? String, rarities.contains(rarity) else {
            throw BackendStorageError.malformed
        }
        for name in multipliers { _ = try number(values[name], 0.1...100) }
        for name in ["moneyMultiplier", "resourceMultiplier"] { _ = try number(values[name], 1...100) }
        for name in ["fishingChance", "chaosGateChance"] where !(values[name] is NSNull) {
            values[name] = try number(values[name], 0...100)
        }
        _ = try number(values["gameSpeed"], 0...10)
        values["dashBonus"] = Int(try number(values["dashBonus"], 0...20, integral: true))
        if !(values["healthLock"] is NSNull) {
            guard let pair = values["healthLock"] as? Fields, pair.count == 2 else { throw BackendStorageError.malformed }
            let max = try number(pair["max"], 1...Double.greatestFiniteMagnitude)
            _ = try number(pair["current"], 1...max)
        }
        for (key, toggle) in [("moneyLock", "infiniteMoney"), ("rerollsLock", "infiniteRerolls")]
        where !(values[key] is NSNull) {
            guard values[toggle] as? Bool == false else { throw BackendStorageError.malformed }
            values[key] = Int(try number(values[key], 0...1_000_000_000, integral: true))
        }
        values["resourceLocks"] = try resourceLocks(values["resourceLocks"])
        return values
    }

    static func edit(_ values: Fields, action: SelectedWorkerCommand, params: Fields) throws -> Fields {
        var next = values
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        switch action {
        case .setFeature:
            guard let key = params["feature"] as? String, featureKeys.contains(key) || key == "gameSpeed"
            else { throw invalid }
            next[key] = params["value"]
            if params["value"] as? Bool == true {
                if key == "infiniteMoney" { next["moneyLock"] = NSNull() }
                if key == "infiniteRerolls" { next["rerollsLock"] = NSNull() }
            }
        case .setBoonRarity:
            next["boonRarityTarget"] = params["target"]
            next["boonForceLegendary"] = params["forceLegendary"]
            next["boonForceDuo"] = params["forceDuo"]
        case .setFishingChance, .setChaosGateChance:
            // An explicit null clears the override. A missing key fails the document shape check.
            next[action == .setFishingChance ? "fishingChance" : "chaosGateChance"] = params["chance"]
        default: preconditionFailure("Not a preference edit")
        }
        do { return try normalize(next, versions.upperBound) }
        catch BackendStorageError.malformed { throw invalid }
    }

    // The resident owns feature readback, not the native clock.
    static func unobservedSpeed(_ desired: Double) -> Fields {
        ["desired": desired, "actual": NSNull(), "active": NSNull(),
         "errorPresentation": NSNull(), "errorArguments": [String]()]
    }

    static func detached(_ values: Fields) -> Fields {
        var features = values.filter { featureKeys.contains($0.key) }
        features["gameSpeed"] = unobservedSpeed((values["gameSpeed"] as! NSNumber).doubleValue)
        var state: Fields = ["connected": false, "heroReady": false, "resourcesReady": false, "invincible": false,
                             "health": 0, "maxHealth": 0, "money": 0, "pid": NSNull(), "scene": "unknown",
                             "roomName": NSNull(), "runtimeRevision": NSNull(), "dormantFeatures": Fields(),
                             "canOpenSellTraits": false, "features": features]
        for name in ["resourceLocks", "boonRarityTarget", "boonForceLegendary", "boonForceDuo",
                     "fishingChance", "chaosGateChance"] { state[name] = values[name] }
        for key in ["healthLock", "moneyLock", "rerollsLock"] {
            state[key] = values[key]
            state[key + "ed"] = !(values[key] is NSNull)
        }
        return state
    }
}
