import CoreFoundation
import Foundation

/// Current Hades settings and all previously shipped document shapes. Existing
/// files stay untouched: enumerating profiles must never migrate them on disk.
enum HadesPreferences {
    typealias Fields = [String: Any]
    static let versions = 1...12
    static let aliases = ["fullHealth": "infiniteHealth", "moneyNoDecrease": "infiniteMoney",
                          "rerollsNoDecrease": "infiniteRerolls", "forceRerolls": "forceEnableRerolls"]
    static let toggles: Set<String> = [
        "invincibility", "infiniteMoney", "infiniteRerolls", "fullGodGauge", "infiniteHealth",
        "autoFishing", "freezeTightDeadline",
        "infiniteAmmo", "infiniteCast", "forceEnableRerolls", "boonRarityEnabled", "moneyMultiplierEnabled", "resourceMultiplierEnabled",
    ]
    static let multipliers: Set<String> = [
        "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier", "dashIntervalMultiplier",
        "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier",
        "attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
        "chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier",
    ]
    static let metricFeatures = multipliers.union(["dashBonus", "dodgeBonus", "criticalBonus"])
    /// Configured values remain when their native contribution is released.
    static func metricGate(_ name: String) -> String { name + "Locked" }
    static let metricGates = Set(metricFeatures.map(metricGate))
    /// The Tight Deadline lock keeps its saved key from when it was a switch.
    static let deadlineLock = "freezeTightDeadline"
    static let lockControls = Dictionary(uniqueKeysWithValues: metricFeatures.map { (metricGate($0), $0 + "Lock") } +
        [(deadlineLock, "biomeTimeLock")])
    static let featureKeys = toggles.union(metricFeatures).union(metricGates).union(["moneyMultiplier", "resourceMultiplier"])
    static let rarities: Set<String> = ["Common", "Rare", "Epic", "Heroic"]
    static let resources: Set<String> = [
        "MetaPoints", "Gems", "SuperGems", "LockKeys", "SuperLockKeys", "GiftPoints", "SuperGiftPoints",
    ]
    static var defaults: Fields {
        var values: Fields = [
            "dashBonus": 0, "dodgeBonus": 0, "criticalBonus": 0, "moneyMultiplier": 2, "resourceMultiplier": 2, "boonRarityTarget": "Heroic",
            "boonForceLegendary": false, "boonForceDuo": false, "fishingChance": NSNull(),
            "chaosGateChance": NSNull(), "gameSpeed": 1, "healthLock": NSNull(), "moneyLock": NSNull(),
            "rerollsLock": NSNull(), "resourceLocks": Fields(),
        ]
        for key in toggles.union(metricGates) { values[key] = false }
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
            throw WorkerFailure(code, "hades.error.legacySettingsBackupFailed", diagnostic: BackendDiagnostic.detail(for: error))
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
                             diagnostic: BackendDiagnostic.detail(for: error))
    }

    private static func shape(_ keys: Set<String>, _ version: Int) -> Bool {
        var required = Set(defaults.keys)
        if version < 12 {
            let added = ["chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier"]
            required.subtract(added + added.map(metricGate) + ["infiniteCast"])
        }
        if version < 11 { required.subtract(metricGates) }
        if version < 10 { required.subtract(["attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier"]) }
        if version < 9 { required.subtract(["criticalBonus", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier"]) }
        if version < 8 { required.subtract(["dodgeBonus", "dashIntervalMultiplier"]) }
        if version < 7 { required.subtract(["autoFishing", "freezeTightDeadline"]) }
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

    static func receiptBool(_ value: Any?) -> Bool? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    /// An enabled raw lock confirms its actual captured target, not just its
    /// selected flag. Disabled receipts must no longer carry a lock target.
    static func matchesRawLock(_ id: String, locked: Bool, receipt: Fields) -> Bool {
        guard receiptBool(receipt[id + "ed"]) == locked else { return false }
        guard locked else { return receipt[id] == nil || receipt[id] is NSNull }
        if id == "healthLock" {
            guard let pair = receipt[id] as? Fields,
                  let current = BackendFiles.number(pair["current"]),
                  let maximum = BackendFiles.number(pair["max"]),
                  current >= 1, maximum >= current else { return false }
            return BackendFiles.number(receipt["health"]) == current && BackendFiles.number(receipt["maxHealth"]) == maximum
        }
        guard id == "moneyLock" || id == "rerollsLock", let value = BackendFiles.number(receipt[id]) else { return false }
        return BackendFiles.number(receipt[String(id.dropLast(4))]) == value
    }

    /// Native configuration and the actual reported release are separate.
    /// Accept either resident alias spelling or its canonical projection.
    static func residentEffectsCleared(_ receipt: Fields) -> Bool {
        guard let features = receipt["features"] as? Fields,
              let active = receipt["activeFeatures"] as? Fields,
              let locks = try? resourceLocks(receipt["resourceLocks"]), locks.isEmpty,
              receiptBool(receipt["invincible"]) == false,
              receipt["boonRarityTarget"] as? String == "Heroic",
              receiptBool(receipt["boonForceLegendary"]) == false,
              receiptBool(receipt["boonForceDuo"]) == false,
              ["fishingChance", "chaosGateChance"].allSatisfy({ receipt[$0] == nil || receipt[$0] is NSNull }),
              ["healthLock", "moneyLock", "rerollsLock"].allSatisfy({
                  matchesRawLock($0, locked: false, receipt: receipt)
              }) else { return false }
        let neutral = defaults
        for name in featureKeys {
            let legacy = aliases.first(where: { $0.value == name })?.key ?? name
            let expected = neutral[name]
            let current = features[legacy] ?? features[name]
            if let flag = receiptBool(expected) {
                guard receiptBool(current) == flag,
                      receiptBool(active[legacy] ?? active[name]) == false else { return false }
            } else if BackendFiles.number(current) != BackendFiles.number(expected) { return false }
        }
        if let applied = receipt["metricApplied"] as? Fields {
            for name in metricFeatures where applied[name] != nil {
                guard BackendFiles.number(applied[name]) == BackendFiles.number(neutral[name]) else { return false }
            }
        }
        return true
    }

    static func number(_ value: Any?, _ range: ClosedRange<Double>, integral: Bool = false) throws -> Double {
        guard let number = BackendFiles.number(value, in: range),
              !integral || number.rounded() == number
        else { throw BackendStorageError.malformed }
        return number
    }

    /// The native clock stores Float32. Keep its shortest decimal round-trip
    /// in settings and display rather than the expanded binary Double.
    static func speedCoefficient(_ value: Double) -> Double {
        let native = Float(value)
        return native == 0 ? 0 : Double(String(native))!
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
        for name in toggles.union(metricGates).union(["boonForceLegendary", "boonForceDuo"]) {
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
        values["gameSpeed"] = speedCoefficient(try number(values["gameSpeed"], 0...10))
        values["dashBonus"] = Int(try number(values["dashBonus"], 0...20, integral: true))
        values["dodgeBonus"] = try number(values["dodgeBonus"], 0...100)
        values["criticalBonus"] = try number(values["criticalBonus"], 0...100)
        // Previously every non-neutral setting was always applied. Preserve
        // that effect when reading a v1–v10 preference or profile.
        if version < 11 {
            for name in metricFeatures {
                values[metricGate(name)] = (values[name] as? NSNumber)?.doubleValue != (multipliers.contains(name) ? 1 : 0)
            }
        }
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
            // Preserve the previous immediate effect of editing a non-neutral
            // metric. Editing the neutral target does not secretly flip the
            // explicit effect lock; releasing it never discards this target.
            if metricFeatures.contains(key),
               let target = params["value"] as? NSNumber,
               target.doubleValue != (multipliers.contains(key) ? 1 : 0) {
                next[metricGate(key)] = true
            }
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

/// Preserve the last published Hades I format before a newer writer makes it
/// unreadable. Only preferences and profiles participate; this never restores.
private enum HadesLegacySettingsBackup {
    private static let release = "v0.5.1"
    private static let preference = "preferences.json"
    private static let profiles = "profiles"
    static func preserve(in home: URL) throws {
        // Both current writers check this before publishing an incompatible
        // document. The old release must be closed during a version switch.
        try BackendFiles.withLock(at: home.appendingPathComponent(".legacy-settings.lock")) {
            guard try legacyData(in: home) else { return }
            let backup = home.appendingPathComponent("legacy-settings/\(release)", isDirectory: true)
            let snapshot = PrivateSettingsSnapshot(root: home, backup: backup, preference: preference, release: release)
            if try snapshot.validateExisting() { return }
            let original = try snapshot.preferenceBytes(in: home)
            try snapshot.publish(original: original, sourceStillCurrent: {
                try snapshot.preferenceBytes(in: home) == original
            }, compatible: { staging, _ in try legacyData(in: staging) })
        }
    }

    private static func isLegacy(_ data: Data) -> Bool {
        do { return try BackendFiles.schemaVersion(BackendFiles.json(data)) == 1 }
        catch { return false } // An unreadable envelope isn't a v0.5.1 rollback candidate.
    }

    private static func legacyData(in home: URL) throws -> Bool {
        let prefs = home.appendingPathComponent(preference)
        let directory = home.appendingPathComponent(profiles, isDirectory: true)
        var found = false
        if try PrivateSettingsSnapshot.kind(prefs) != nil {
            guard try isLegacy(PrivateSettingsSnapshot.bytes(prefs)) else { return false }
            found = true
        }
        guard let profileKind = try PrivateSettingsSnapshot.kind(directory) else { return found }
        guard profileKind == .typeDirectory else { throw BackendStorageError.malformed }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where url.pathExtension == "json" {
            guard try isLegacy(PrivateSettingsSnapshot.bytes(url)) else { return false }
            found = true
        }
        return found
    }

}
