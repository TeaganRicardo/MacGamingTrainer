import CoreFoundation
import Foundation

/// The desired-state document and the desired member of a Profile share this
/// migration. Only fields with durable semantics cross this boundary.
enum Hades2Preferences {
    typealias Fields = [String: Any]
    static let versions = 0...16
    // BEGIN GENERATED DURABLE FEATURE TABLES
    static let toggles = [
        "invincibility", "infiniteHealth", "infiniteMana", "infiniteMoney",
        "infiniteRerolls", "instantCastCooldown", "hexAlwaysReady", "infiniteAmmo",
        "autoMiniGames", "boonRarityEnabled", "forceEnableRerolls", "moneyMultiplierEnabled",
        "resourceMultiplierEnabled",
    ]
    private static let multiplierSpecs: [String: (defaultValue: Double, bounds: ClosedRange<Double>)] = [
        "damageMultiplier": (1, 1...100),
        "moneyMultiplier": (2, 1...100),
        "resourceMultiplier": (2, 1...100),
        "gameSpeed": (1, 0...10),
    ]
    static let multipliers = multiplierSpecs.mapValues { $0.defaultValue }
    // END GENERATED DURABLE FEATURE TABLES
    private static let rarities = ["Common", "Rare", "Epic", "Heroic"]
    private static let gatheringFamilies = ["flora", "mining", "digging", "shades", "fishing"]
    private static let stats: [String: ClosedRange<Double>] = [
        "grasp": 0...999, "dodge": 0...100, "crit": 0...100, "chargeSpeed": 10...1000, "moveSpeed": 10...1000,
        "sprintSpeed": 10...1000, "dashSpeed": 10...1000, "attackSpeed": 10...1000,
        "manaRegen": 0...1000, "enemyDamage": 0...1000, "enemyHealth": 10...1000,
    ]
    private static let addedStats: [String: ClosedRange<Double>] = [
        "castRadius": 10...1000, "castDuration": 0.3...30, "attackRange": 10...1000, "specialRange": 10...1000,
        "dashInterval": 0.05...5, "manaCost": 0...1000, "enemyProjectileSpeed": 10...1000,
    ]

    private static let allowedKeys: Set<String> = Set(toggles)
        .union(multipliers.keys)
        .union(["boonRarity", "statLocks", "vitalLocks", "resourceLocks", "elementLocks",
                "biomeTimerFrozen", "rerollsLock", "gatheringProbabilities", "chaosGateProbability"])
    private static let elements: Set<String> = ["Fire", "Water", "Earth", "Air", "Aether"]

    private static func boolean(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    private static func number(_ raw: Any?, _ bounds: ClosedRange<Double>? = nil) -> Double? {
        BackendFiles.number(raw, in: bounds)
    }

    private static func amount(_ raw: Any?) -> Int? {
        number(raw, 0...999999).flatMap(Int.init(exactly:))
    }

    private static func vitalLocks(_ input: Fields) -> Fields {
        var locks = Fields()
        for key in ["health", "mana", "armor", "primedMana"] {
            let bounds = (key == "health" ? 1.0 : 0.0)...999999
            guard let row = input[key] as? Fields, let current = number(row["current"], bounds) else { continue }
            if key == "armor" || key == "primedMana" { locks[key] = ["current": current] }
            else if let max = number(row["max"], bounds) { locks[key] = ["current": min(current, max), "max": max] }
        }
        return locks
    }

    private static func strictVitals(_ raw: Any?) throws -> Fields {
        guard let input = raw as? Fields else { throw BackendStorageError.invalidPayload }
        var locks = Fields()
        for (key, value) in input {
            let bounds = (key == "health" ? 1.0 : 0.0)...999999
            guard let row = value as? Fields else { throw BackendStorageError.invalidPayload }
            if key == "armor" || key == "primedMana" {
                guard Set(row.keys) == ["current"], let current = number(row["current"], bounds) else {
                    throw BackendStorageError.invalidPayload
                }
                locks[key] = ["current": current]
            } else if key == "health" || key == "mana" {
                guard Set(row.keys) == ["current", "max"],
                      let current = number(row["current"], bounds),
                      let max = number(row["max"], bounds),
                      current <= max else { throw BackendStorageError.invalidPayload }
                locks[key] = ["current": current, "max": max]
            } else {
                throw BackendStorageError.invalidPayload
            }
        }
        return locks
    }

    private static func strictNormalize(_ raw: Fields) throws -> Fields {
        guard allowedKeys.isSuperset(of: raw.keys) else { throw BackendStorageError.invalidPayload }
        var result = Fields()
        for key in toggles {
            if let value = raw[key] {
                guard let flag = boolean(value) else { throw BackendStorageError.invalidPayload }
                result[key] = flag
            } else {
                result[key] = false
            }
        }
        for (key, neutral) in multipliers {
            if let value = raw[key] {
                guard let parsed = number(value, multiplierSpecs[key]!.bounds) else { throw BackendStorageError.invalidPayload }
                result[key] = parsed
            } else {
                result[key] = neutral
            }
        }
        if let rawBoon = raw["boonRarity"] {
            guard let boon = rawBoon as? Fields,
                  Set(["target", "multiplier", "forceLegendary", "forceDuo"]).isSuperset(of: boon.keys),
                  let target = boon["target"] as? String, rarities.contains(target),
                  let legendary = boolean(boon["forceLegendary"]),
                  let duo = boolean(boon["forceDuo"]) else {
                throw BackendStorageError.invalidPayload
            }
            if let mult = boon["multiplier"], number(mult) == nil { throw BackendStorageError.invalidPayload }
            result["boonRarity"] = [
                "target": target, "multiplier": 100.0, "forceLegendary": legendary, "forceDuo": duo,
            ] as Fields
        } else {
            result["boonRarity"] = [
                "target": "Heroic", "multiplier": 100.0, "forceLegendary": false, "forceDuo": false,
            ] as Fields
        }
        var statLocksResult = Fields()
        if let rawStats = raw["statLocks"] {
            guard let entries = rawStats as? Fields else { throw BackendStorageError.invalidPayload }
            for (key, value) in entries {
                guard let range = self.stats[key] ?? self.addedStats[key],
                      let parsed = number(value, range) else { throw BackendStorageError.invalidPayload }
                if key == "grasp" {
                    guard let exact = BackendFiles.integer(value) ?? Int(exactly: parsed) else {
                        throw BackendStorageError.invalidPayload
                    }
                    statLocksResult[key] = exact
                } else {
                    statLocksResult[key] = parsed
                }
            }
        }
        result["statLocks"] = statLocksResult
        result["vitalLocks"] = try raw["vitalLocks"].map(strictVitals) ?? Fields()
        var resourceLocksResult = [String: Int]()
        if let rawResources = raw["resourceLocks"] {
            guard let entries = rawResources as? Fields else { throw BackendStorageError.invalidPayload }
            for (key, value) in entries {
                guard !key.isEmpty, let count = amount(value) else { throw BackendStorageError.invalidPayload }
                resourceLocksResult[key] = count
            }
        }
        if result["infiniteMoney"] as? Bool == true { resourceLocksResult["Money"] = nil }
        result["resourceLocks"] = resourceLocksResult
        var elementLocksResult = [String: Int]()
        if let rawElements = raw["elementLocks"] {
            guard let entries = rawElements as? Fields else { throw BackendStorageError.invalidPayload }
            for (key, value) in entries {
                guard elements.contains(key), let count = amount(value) else { throw BackendStorageError.invalidPayload }
                elementLocksResult[key] = count
            }
        }
        result["elementLocks"] = elementLocksResult
        if let rawTimer = raw["biomeTimerFrozen"] {
            guard let flag = boolean(rawTimer) else { throw BackendStorageError.invalidPayload }
            result["biomeTimerFrozen"] = flag
        } else {
            result["biomeTimerFrozen"] = false
        }
        if let rawRerolls = raw["rerollsLock"], !(rawRerolls is NSNull) {
            guard let count = amount(rawRerolls) else { throw BackendStorageError.invalidPayload }
            result["rerollsLock"] = result["infiniteRerolls"] as? Bool == true ? NSNull() : count
        } else {
            result["rerollsLock"] = NSNull()
        }
        var gatheringResult = [String: Double]()
        if let rawGathering = raw["gatheringProbabilities"] {
            guard let entries = rawGathering as? Fields else { throw BackendStorageError.invalidPayload }
            for (key, value) in entries {
                guard gatheringFamilies.contains(key),
                      let pct = number(value, 0...100) else { throw BackendStorageError.invalidPayload }
                gatheringResult[key] = pct
            }
        }
        result["gatheringProbabilities"] = gatheringResult
        if let rawChaos = raw["chaosGateProbability"], !(rawChaos is NSNull) {
            guard let pct = number(rawChaos, 0...100) else { throw BackendStorageError.invalidPayload }
            result["chaosGateProbability"] = pct
        } else {
            result["chaosGateProbability"] = NSNull()
        }
        return result
    }

    static func normalize(_ raw: Fields, _ version: Int) throws -> Fields {
        // v15 introduced strict validation. Only v16 may carry an explicit
        // gate. Earlier releases applied every non-neutral damage factor.
        var payload = raw
        let flag = version >= 16 ? payload.removeValue(forKey: "damageMultiplierLocked") : nil
        var result = version >= 15 ? try strictNormalize(payload) : lenientNormalize(payload, version)
        if let flag {
            guard let locked = boolean(flag) else { throw BackendStorageError.invalidPayload }
            result["damageMultiplierLocked"] = locked
        } else {
            result["damageMultiplierLocked"] = number(result["damageMultiplier"]) != 1
        }
        return result
    }

    static func sanitize(_ raw: Fields, _ version: Int = versions.upperBound) -> Fields {
        var result = lenientNormalize(raw, version)
        result["damageMultiplierLocked"] = boolean(raw["damageMultiplierLocked"]) ?? (number(result["damageMultiplier"]) != 1)
        return result
    }

    private static func lenientNormalize(_ raw: Fields, _ version: Int) -> Fields {
        var result = Fields()
        for key in toggles { result[key] = boolean(raw[key]) ?? false }
        if version < 5, let god = boolean(raw["godMode"]) { result["invincibility"] = god }
        if version < 8 { result["forceEnableRerolls"] = false }
        if version < 10 { result["infiniteMoney"] = false; result["infiniteRerolls"] = false }
        for (key, neutral) in multipliers {
            let value = number(raw[key], multiplierSpecs[key]!.bounds)
            if key == "damageMultiplier", version < 13, let enabled = boolean(raw["damageEnabled"]) {
                result[key] = enabled ? (value ?? 2.0) : 1.0
            } else { result[key] = value ?? neutral }
        }

        let boon = raw["boonRarity"] as? Fields ?? [:]
        let target = boon["target"] as? String ?? ""
        let prefix = version == 2 ? "allow" : "force"
        result["boonRarity"] = [
            "target": rarities.contains(target) ? target : "Heroic",
            "multiplier": 100.0,
            "forceLegendary": version >= 2 && boolean(boon[prefix + "Legendary"]) == true,
            "forceDuo": version >= 2 && boolean(boon[prefix + "Duo"]) == true,
        ] as Fields
        var stats = Fields()
        for (key, raw) in raw["statLocks"] as? Fields ?? [:] {
            guard let range = self.stats[key] ?? (version >= 14 ? addedStats[key] : nil),
                  let value = number(raw, range) else { continue }
            if key == "grasp" { stats[key] = Int(exactly: value) }
            else { stats[key] = value }
        }
        result["statLocks"] = stats
        result["vitalLocks"] = vitalLocks(raw["vitalLocks"] as? Fields ?? [:])
        var resources = (raw["resourceLocks"] as? Fields ?? [:]).filter { !$0.key.isEmpty }.compactMapValues(amount)
        if result["infiniteMoney"] as? Bool == true { resources["Money"] = nil }
        result["resourceLocks"] = resources
        result["elementLocks"] = (raw["elementLocks"] as? Fields ?? [:])
            .filter { ["Fire", "Water", "Earth", "Air", "Aether"].contains($0.key) }.compactMapValues(amount)
        result["biomeTimerFrozen"] = boolean(raw["biomeTimerFrozen"]) ?? false
        let rerolls = result["infiniteRerolls"] as? Bool == true ? nil : amount(raw["rerollsLock"])
        result["rerollsLock"] = rerolls as Any? ?? NSNull()
        let gathering = version >= 6 ? raw["gatheringProbabilities"] as? Fields : nil
        result["gatheringProbabilities"] = (gathering ?? [:])
            .filter { gatheringFamilies.contains($0.key) }
            .compactMapValues { number($0, 0...100) }
        let chaos = version >= 7 ? number(raw["chaosGateProbability"], 0...100) : nil
        result["chaosGateProbability"] = chaos as Any? ?? NSNull()
        return result
    }

    /// Commands reject malformed input; document migration instead recovers
    /// valid fields. Both use the same canonical values and lock exclusions.
    static func applying(_ action: SelectedWorkerCommand, _ params: Fields, to values: Fields) throws -> Fields {
        func invalid(_ key: String) -> WorkerFailure { WorkerFailure("invalid_request", "hades2.error." + key) }
        var next = values
        switch action {
        case .resetDesired:
            next = [:]
        case .setDesired:
            guard let key = params["feature"] as? String else { throw invalid("unknownFeature") }
            if toggles.contains(key) || key == "damageMultiplierLocked" {
                guard let value = boolean(params["value"]) else { throw invalid("featureToggleBoolean") }
                if key == "infiniteMoney", value == true, var resources = next["resourceLocks"] as? Fields {
                    resources.removeValue(forKey: "Money")
                    next["resourceLocks"] = resources
                }
                if key == "infiniteRerolls", value == true {
                    next["rerollsLock"] = NSNull()
                }
                next[key] = value
            } else if multipliers[key] != nil {
                guard let value = number(params["value"]) else { throw invalid("multiplierFinite") }
                guard multiplierSpecs[key]!.bounds.contains(value) else {
                    throw invalid(key == "gameSpeed" ? "gameSpeedRange" : "multiplierRange")
                }
                next[key] = value
                if key == "damageMultiplier" { next["damageMultiplierLocked"] = value != 1 }
            } else { throw invalid("unknownFeature") }
        case .setBoonRarityDesired:
            guard params["multiplier"] == nil else { throw invalid("invalidRarityMultiplier") }
            guard let target = params["target"] as? String, rarities.contains(target) else {
                throw invalid("invalidRarityTarget")
            }
            guard boolean(params["forceLegendary"]) != nil, boolean(params["forceDuo"]) != nil else {
                throw invalid("invalidLegendaryDuo")
            }
            next["boonRarity"] = params
        case .setGatheringDesired, .setChaosGateDesired:
            // Explicit null clears the selected probability. Absence is invalid.
            guard let raw = params["probability"] else { throw invalid("percentRange") }
            if action == .setGatheringDesired {
                guard let family = params["family"] as? String, gatheringFamilies.contains(family) else {
                    throw invalid("selectGatheringFamily")
                }
                var probabilities = values["gatheringProbabilities"] as! Fields
                probabilities[family] = raw is NSNull ? nil : raw
                next["gatheringProbabilities"] = probabilities
            } else {
                next["chaosGateProbability"] = raw
            }
            guard raw is NSNull || number(raw, 0...100) != nil else { throw invalid("percentRange") }
        default: preconditionFailure("Not a desired-state command")
        }
        return try normalize(next, versions.upperBound)
    }

    static let inactiveFeatures = Dictionary(uniqueKeysWithValues:
        (toggles + ["damageMultiplier", "gameSpeed"]).map { ($0, false) })

    static let disconnectedCapabilities: [String: Bool] = {
        var capabilities = Dictionary(uniqueKeysWithValues: [
            "setFeature", "setHealth", "setMana", "setArmor", "setPrimedMana", "setRerolls", "setSpellCharge", "setBiomeTime",
            "setResource", "setStats", "setElements", "matureGarden", "traitInventory", "traitMutation", "roomContext",
            "sellTraits", "specialChoice", "acquireExactReward", "acquireChaosPair", "spawnReward", "hotRestore",
        ].map { ($0, false) })
        capabilities["diagnostics"] = true
        capabilities["hotBackup"] = true
        return capabilities
    }()

    static func detached(_ values: Fields, version: String, recovery: Fields?) -> Fields {
        let features = values.filter { toggles.contains($0.key) }
        var state: Fields = [
            "connected": false, "version": version, "status": recovery == nil || recovery?["outcome"] as? String == "unconfirmed" ? "disconnected" : "restart_required",
            "scene": "unknown", "worldActions": ["exits": [Fields]()], "desiredFeatures": features,
            "activeFeatures": inactiveFeatures, "featureSupport": ["gameSpeed": true], "capabilities": disconnectedCapabilities,
            "recovery": recovery as Any? ?? NSNull(),
            "desiredLocks": ["damageMultiplier": values["damageMultiplierLocked"]!,
                             "stats": values["statLocks"]!, "vitals": values["vitalLocks"]!,
                             "resources": values["resourceLocks"]!, "elements": values["elementLocks"]!,
                             "rerolls": values["rerollsLock"]!, "biomeTime": values["biomeTimerFrozen"]!],
        ]
        for key in toggles + Array(multipliers.keys) + ["boonRarity", "gatheringProbabilities", "chaosGateProbability"] {
            state[key] = values[key]
        }
        for key in ["resources", "elements", "currentRunTraits", "facilityOptions", "facilityChoices"] {
            state[key] = [Fields]()
        }
        for key in ["stats", "statSupport", "statAvailable", "gatheringTargets", "dormantFeatures",
                    "featureErrors", "featureErrorPresentations"] { state[key] = Fields() }
        for key in ["health", "mana", "armor", "primedMana", "money", "rerolls", "biomeTime"] { state[key + "Locked"] = false }
        for key in ["pid", "gardenScopeToken", "facilityReason", "health", "maxHealth", "mana", "maxMana",
                    "availableMana", "totalMaxMana", "armor", "primedMana", "spellCharge", "spellChargeCost", "biomeTime",
                    "money", "rerolls", "runCount", "currentRunTraitsReason", "chaosGateTarget", "lastAction",
                    "runtimeDiagnostics", "healthLock", "manaLock", "armorLock", "primedManaLock"] { state[key] = NSNull() }
        return state
    }
}
