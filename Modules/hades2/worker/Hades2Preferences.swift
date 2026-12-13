import CoreFoundation
import Foundation

/// The desired-state document and the desired member of a Profile share this
/// migration. Only fields with durable semantics cross this boundary.
enum Hades2Preferences {
    typealias Fields = [String: Any]
    static let versions = 0...14
    static let toggles = [
        "invincibility", "infiniteHealth", "infiniteMana", "infiniteMoney", "infiniteRerolls",
        "instantCastCooldown", "hexAlwaysReady", "infiniteAmmo", "autoMiniGames", "boonRarityEnabled",
        "forceEnableRerolls", "moneyMultiplierEnabled", "resourceMultiplierEnabled",
    ]
    static let multipliers = ["damageMultiplier": 1.0, "moneyMultiplier": 2.0, "resourceMultiplier": 2.0, "gameSpeed": 1.0]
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

    private static func boolean(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    private static func multiplierBounds(_ key: String) -> ClosedRange<Double> {
        key == "gameSpeed" ? 0...10 : 1...100
    }

    private static func number(_ raw: Any?, _ bounds: ClosedRange<Double>? = nil) -> Double? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        if let bounds, !bounds.contains(value.doubleValue) { return nil }
        return value.doubleValue
    }

    private static func amount(_ raw: Any?) -> Int? {
        number(raw, 0...999999).flatMap(Int.init(exactly:))
    }

    private static func vitalLocks(_ input: Fields) -> Fields {
        var locks = Fields()
        for key in ["health", "mana", "armor"] {
            let bounds = (key == "health" ? 1.0 : 0.0)...999999
            guard let row = input[key] as? Fields, let current = number(row["current"], bounds) else { continue }
            if key == "armor" { locks[key] = ["current": current] }
            else if let max = number(row["max"], bounds) { locks[key] = ["current": min(current, max), "max": max] }
        }
        return locks
    }

    static func normalize(_ raw: Fields, _ version: Int) -> Fields {
        var result = Fields()
        for key in toggles { result[key] = boolean(raw[key]) ?? false }
        if version < 5, let god = boolean(raw["godMode"]) { result["invincibility"] = god }
        if version < 8 { result["forceEnableRerolls"] = false }
        if version < 10 { result["infiniteMoney"] = false; result["infiniteRerolls"] = false }
        for (key, neutral) in multipliers {
            let value = number(raw[key], multiplierBounds(key))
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
            if toggles.contains(key) {
                guard let value = boolean(params["value"]) else { throw invalid("featureToggleBoolean") }
                next[key] = value
            } else if multipliers[key] != nil {
                guard let value = number(params["value"]) else { throw invalid("multiplierFinite") }
                guard multiplierBounds(key).contains(value) else {
                    throw invalid(key == "gameSpeed" ? "gameSpeedRange" : "multiplierRange")
                }
                next[key] = value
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
        return normalize(next, versions.upperBound)
    }

    static let inactiveFeatures = Dictionary(uniqueKeysWithValues:
        (toggles + ["damageMultiplier", "gameSpeed"]).map { ($0, false) })

    static let disconnectedCapabilities: [String: Bool] = {
        var capabilities = Dictionary(uniqueKeysWithValues: [
            "setFeature", "setHealth", "setMana", "setArmor", "setRerolls", "setSpellCharge", "setBiomeTime",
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
            "connected": false, "version": version, "status": recovery == nil ? "disconnected" : "restart_required",
            "scene": "unknown", "worldActions": ["exits": [Fields]()], "desiredFeatures": features,
            "activeFeatures": inactiveFeatures, "featureSupport": ["gameSpeed": true], "capabilities": disconnectedCapabilities,
            "recovery": recovery as Any? ?? NSNull(),
            "desiredLocks": ["stats": values["statLocks"]!, "vitals": values["vitalLocks"]!,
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
        for key in ["health", "mana", "armor", "money", "rerolls", "biomeTime"] { state[key + "Locked"] = false }
        for key in ["pid", "gardenScopeToken", "facilityReason", "health", "maxHealth", "mana", "maxMana",
                    "availableMana", "totalMaxMana", "armor", "spellCharge", "spellChargeCost", "biomeTime",
                    "money", "rerolls", "runCount", "currentRunTraitsReason", "chaosGateTarget", "lastAction",
                    "runtimeDiagnostics", "healthLock", "manaLock", "armorLock"] { state[key] = NSNull() }
        return state
    }
}
