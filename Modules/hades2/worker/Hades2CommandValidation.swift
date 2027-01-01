import CoreFoundation
import Foundation

/// Exact Host -> Hades II backend input validators mirroring `command_contract.py` and `schema.py`.
enum Hades2CommandValidation {
    typealias Object = [String: Any]

    static let maxAmount = 999_999
    static let maxTraitLevel = 999_999
    static let vitals: Set<String> = ["health", "mana", "armor", "primedMana"]
    static let elements: Set<String> = ["Fire", "Water", "Earth", "Air", "Aether"]
    private static let traitRarityTargets: Set<String> = ["Common", "Rare", "Epic", "Heroic", "Legendary"]
    static let gatheringFamilies: Set<String> = ["flora", "mining", "digging", "shades", "fishing"]

    struct StatRule {
        let min: Double
        let max: Double
        let integer: Bool
        let errorKey: String
        let diagnostic: String
    }

    static let statRules: [String: StatRule] = [
        "grasp": StatRule(min: 0, max: 999, integer: true, errorKey: "hades2.error.graspRange", diagnostic: "Grasp must be an integer from 0 to 999."),
        "dodge": StatRule(min: 0, max: 100, integer: false, errorKey: "hades2.error.percentRange", diagnostic: "Probability must be between 0 and 100."),
        "crit": StatRule(min: 0, max: 100, integer: false, errorKey: "hades2.error.percentRange", diagnostic: "Probability must be between 0 and 100."),
        "chargeSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "Speed multiplier must be between 10% and 1000%."),
        "moveSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "Speed multiplier must be between 10% and 1000%."),
        "sprintSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "Speed multiplier must be between 10% and 1000%."),
        "dashSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "Speed multiplier must be between 10% and 1000%."),
        "attackSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "Speed multiplier must be between 10% and 1000%."),
        "castRadius": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.castRadiusRange", diagnostic: "Cast radius multiplier must be between 10% and 1000%."),
        "castDuration": StatRule(min: 0.3, max: 30, integer: false, errorKey: "hades2.error.castDurationRange", diagnostic: "Cast duration must be between 0.3 and 30 seconds."),
        "attackRange": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.weaponAreaRange", diagnostic: "Weapon area multiplier must be between 10% and 1000%."),
        "specialRange": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.weaponAreaRange", diagnostic: "Weapon area multiplier must be between 10% and 1000%."),
        "dashInterval": StatRule(min: 0.05, max: 5, integer: false, errorKey: "hades2.error.dashIntervalRange", diagnostic: "Dash interval must be between 0.05 and 5 seconds."),
        "manaCost": StatRule(min: 0, max: 1000, integer: false, errorKey: "hades2.error.manaCostRange", diagnostic: "Omega Magick cost multiplier must be between 0% and 1000%."),
        "enemyProjectileSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.enemyProjectileSpeedRange", diagnostic: "Enemy projectile speed multiplier must be between 10% and 1000%."),
        "manaRegen": StatRule(min: 0, max: 1000, integer: false, errorKey: "hades2.error.manaRegenRange", diagnostic: "Bonus Magick regeneration must be between 0 and 1000 per second."),
        "enemyDamage": StatRule(min: 0, max: 1000, integer: false, errorKey: "hades2.error.enemyDamageRange", diagnostic: "Enemy damage multiplier must be between 0% and 1000%."),
        "enemyHealth": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.enemyHealthRange", diagnostic: "Enemy Life multiplier must be between 10% and 1000%."),
    ]

    static func boolValue(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    static func intValue(_ raw: Any?) -> Int? {
        BackendFiles.integer(raw)
    }

    static func finiteNumber(_ raw: Any?) -> Double? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    static func validateSetVital(_ params: Object) throws -> Object {
        guard let vital = params["vital"] as? String, vitals.contains(vital),
              let field = params["field"] as? String, field == "current" || field == "max"
        else {
            throw WorkerFailure("invalid_request", "hades2.error.vitalField", diagnostic: "Invalid current-run vital field.")
        }
        if vital == "primedMana" && field != "current" {
            throw WorkerFailure("invalid_request", "hades2.error.vitalField", diagnostic: "Primed Magick has no editable maximum.")
        }
        if vital == "armor" && field != "current" {
            throw WorkerFailure("invalid_request", "hades2.error.armorNoMaximum", diagnostic: "Armor has a current value but no editable maximum.")
        }
        guard let value = finiteNumber(params["value"]), value >= 0, value <= Double(maxAmount) else {
            throw WorkerFailure("invalid_request", "hades2.error.vitalRange",
                                diagnostic: "Current-run vital must be between 0 and \(maxAmount).", arguments: [String(maxAmount)])
        }
        if vital == "health" && value < 1 {
            throw WorkerFailure("invalid_request", "hades2.error.healthMinimum", diagnostic: "Life must be at least 1.")
        }
        return params
    }

    static func validateSetCounter(_ params: Object) throws -> Object {
        guard let counter = params["counter"] as? String, counter == "spellCharge" || counter == "biomeTime" else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownCounter", diagnostic: "Unknown current-run counter.")
        }
        guard let value = finiteNumber(params["value"]), value >= 0, value <= Double(maxAmount) else {
            if counter == "biomeTime" {
                throw WorkerFailure("invalid_request", "hades2.error.biomeTimeRange", diagnostic: "Region countdown must be between 0 and 999999 seconds.")
            }
            throw WorkerFailure("invalid_request", "hades2.error.spellChargeRange",
                                diagnostic: "Hex charge must be between 0 and \(maxAmount).", arguments: [String(maxAmount)])
        }
        if counter == "biomeTime" && value.truncatingRemainder(dividingBy: 1) != 0 {
            throw WorkerFailure("invalid_request", "hades2.error.biomeTimeWholeSeconds", diagnostic: "Region countdown must use whole seconds.")
        }
        return params
    }

    static func validateLockBiomeTime(_ params: Object) throws -> Object {
        guard let locked = boolValue(params["locked"]) else {
            throw WorkerFailure("invalid_request", "hades2.error.biomeTimeLockedBoolean", diagnostic: "Region countdown lock state must be a Boolean.")
        }
        return ["locked": locked]
    }

    static func validateLockVital(_ params: Object) throws -> Object {
        guard let vital = params["vital"] as? String, vitals.contains(vital) else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownVital", diagnostic: "Unknown current-run vital.")
        }
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "Lock state must be a Boolean.")
        }
        return params
    }

    static func validateSetStat(_ params: Object) throws -> Object {
        guard let stat = params["stat"] as? String, let rule = statRules[stat] else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownStat", diagnostic: "Unknown stat.")
        }
        let hasLocked = params["locked"] != nil
        let locked = boolValue(params["locked"])
        if hasLocked && locked == nil {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "Lock state must be a Boolean.")
        }
        let hasPreserve = params["preserveValue"] != nil
        let preserveValue = hasPreserve ? boolValue(params["preserveValue"]) : false
        guard let preserveValue, !preserveValue || locked == false else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "Lock state must be a Boolean.")
        }
        let hasValue = params["value"] != nil
        if locked == false && hasValue {
            throw WorkerFailure("invalid_request", "hades2.error.statUnlockValue", diagnostic: "Do not supply a stat value when unlocking a stat.")
        }
        if locked != false && !(locked == true && !hasValue) {
            guard let numeric = finiteNumber(params["value"]) else {
                throw WorkerFailure("invalid_request", "hades2.error.statFinite", diagnostic: "Stat value must be a finite number.")
            }
            if rule.integer && intValue(params["value"]) == nil {
                throw WorkerFailure("invalid_request", rule.errorKey, diagnostic: rule.diagnostic)
            }
            if numeric < rule.min || numeric > rule.max {
                throw WorkerFailure("invalid_request", rule.errorKey, diagnostic: rule.diagnostic)
            }
        }
        return params
    }

    static func validateSetElement(_ params: Object) throws -> Object {
        guard let element = params["element"] as? String, elements.contains(element) else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownElement", diagnostic: "Unknown element.")
        }
        guard let amount = intValue(params["amount"]), (0...maxAmount).contains(amount) else {
            throw WorkerFailure("invalid_request", "hades2.error.elementRange",
                                diagnostic: "Element quantity must be an integer from 0 to \(maxAmount).", arguments: [String(maxAmount)])
        }
        return params
    }

    static func validateLockElement(_ params: Object) throws -> Object {
        guard let element = params["element"] as? String, elements.contains(element) else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownElement", diagnostic: "Unknown element.")
        }
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "Lock state must be a Boolean.")
        }
        return params
    }

    static func validateSetResource(_ params: Object) throws -> Object {
        guard let amount = intValue(params["amount"]), (0...maxAmount).contains(amount) else {
            throw WorkerFailure("invalid_request", "hades2.error.amountRange",
                                diagnostic: "Quantity must be an integer from 0 to \(maxAmount).", arguments: [String(maxAmount)])
        }
        guard let resource = params["resource"] as? String, !resource.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectResource", diagnostic: "Select a resource.")
        }
        return params
    }

    static func validateLockResource(_ params: Object) throws -> Object {
        guard let resource = params["resource"] as? String, !resource.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectResource", diagnostic: "Select a resource.")
        }
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "Lock state must be a Boolean.")
        }
        return params
    }

    static func validateSetRerolls(_ params: Object) throws -> Object {
        guard let amount = intValue(params["amount"]), (0...maxAmount).contains(amount) else {
            throw WorkerFailure("invalid_request", "hades2.error.amountRange",
                                diagnostic: "Quantity must be an integer from 0 to \(maxAmount).", arguments: [String(maxAmount)])
        }
        return params
    }

    static func validateLockRerolls(_ params: Object) throws -> Object {
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "Lock state must be a Boolean.")
        }
        return params
    }

    // MARK: - #1504 Rewards, traits, and special choices

    private static func validateAcquisition(_ params: Object) throws -> Object {
        if let rarity = params["rarity"] {
            guard let text = rarity as? String, !text.isEmpty else {
                throw WorkerFailure("invalid_request", "hades2.error.exactRarityUnsupported", diagnostic: "Invalid requested rarity.")
            }
        }
        if let levelRaw = params["level"] {
            guard let level = intValue(levelRaw), (1...maxTraitLevel).contains(level) else {
                throw WorkerFailure("invalid_request", "hades2.error.exactLevelUnsupported", diagnostic: "Invalid requested level.")
            }
        }
        return params
    }

    static func validateSpawnReward(_ params: Object) throws -> Object {
        guard let reward = params["reward"] as? String, !reward.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectReward", diagnostic: "Select a drop or boon.")
        }
        if params["force"] != nil && boolValue(params["force"]) == nil {
            throw WorkerFailure("invalid_request", "hades2.error.forceEquipmentUnavailable",
                                diagnostic: "Invalid force equipment option.")
        }
        return try validateAcquisition(params)
    }

    static func validateChaosPair(_ params: Object) throws -> Object {
        guard let blessing = params["blessing"] as? String, !blessing.isEmpty,
              let curse = params["curse"] as? String, !curse.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectReward", diagnostic: "Select a drop or boon.")
        }
        if let encountersRaw = params["encounters"] {
            guard let encounters = intValue(encountersRaw), (1...100).contains(encounters) else {
                throw WorkerFailure("invalid_request", "hades2.error.chaosEncountersRange",
                                    diagnostic: "Encounter count must be an integer from 1 to 100.")
            }
        }
        return try validateAcquisition(params)
    }

    static func validateSpecialChoice(_ params: Object) throws -> Object {
        guard let source = params["source"] as? String, !source.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectChoiceSource",
                                diagnostic: "Select a character that supports a reward choice.")
        }
        return params
    }

    static func validateTraitMutation(command: String, _ params: Object) throws -> Object {
        let requiredStrings = ["generationId", "runId", "instanceId", "trait", "family"]
        for key in requiredStrings {
            guard let text = params[key] as? String, !text.isEmpty else {
                throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "Select a boon from the current run.")
            }
        }
        guard let expectedLevel = intValue(params["expectedLevel"]), expectedLevel >= 1 else {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "Select a boon from the current run.")
        }
        guard let sameCount = intValue(params["expectedSameNameCount"]), sameCount >= 1 else {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "Select a boon from the current run.")
        }
        guard params["expectedRarity"] is String else {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "Select a boon from the current run.")
        }
        let remainingRaw = params["expectedRemainingUses"]
        let hasRemaining = remainingRaw != nil && !(remainingRaw is NSNull)
        if hasRemaining {
            guard let remaining = finiteNumber(remainingRaw), remaining >= 0 else {
                throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "Select an effect from the current run.")
            }
        } else if command == "set_trait_remaining_uses" || command == "expire_trait" {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "Select an effect from the current run.")
        }
        if command == "set_trait_level" {
            guard let targetLevel = intValue(params["targetLevel"]),
                  targetLevel > expectedLevel, targetLevel <= maxTraitLevel else {
                throw WorkerFailure("invalid_request", "hades2.error.traitLevelTargetInvalid",
                                    diagnostic: "The target level must exceed the current level.")
            }
        }
        if command == "set_trait_rarity" {
            // The resident offers Legendary only for Hammers with that native level.
            // Its live instance check still decides the exact allowed transitions.
            guard let rarity = params["rarity"] as? String, traitRarityTargets.contains(rarity),
                  rarity != "Legendary" || params["family"] as? String == "hammer" else {
                throw WorkerFailure("invalid_request", "hades2.error.invalidRarityTarget", diagnostic: "Invalid trait rarity.")
            }
        }
        if command == "set_trait_remaining_uses" {
            guard let targetUses = intValue(params["targetRemainingUses"]), (1...maxAmount).contains(targetUses) else {
                throw WorkerFailure("invalid_request", "hades2.error.remainingUsesRange",
                                    diagnostic: "Remaining count must be an integer from 1 to 999999.")
            }
        }
        return params
    }

    // MARK: - #1505 Room activities, garden, and world choices

    private static func isASCIIIdentifier(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard let first = scalars.first else { return false }
        let isStart = (first >= "A" && first <= "Z") || (first >= "a" && first <= "z") || first == "_"
        guard isStart else { return false }
        return scalars.dropFirst().allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9") || scalar == "_"
        }
    }

    static func validateGenerateGathering(_ params: Object) throws -> Object {
        guard let family = params["family"] as? String, gatheringFamilies.contains(family) else {
            throw WorkerFailure("invalid_request", "hades2.error.selectGatheringFamily", diagnostic: "Select a gathering type.")
        }
        guard let token = params["scopeToken"] as? String, (1...128).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.gathering.unavailable.stale",
                                diagnostic: "Refresh the current room before requesting a gathering point.")
        }
        return ["family": family, "scopeToken": token]
    }

    static func validateGenerateChaosGate(_ params: Object) throws -> Object {
        guard let token = params["scopeToken"] as? String, (1...128).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.chaosGate.unavailable.stale",
                                diagnostic: "Refresh the current room before requesting a Chaos Gate.")
        }
        return ["scopeToken": token]
    }

    static func validateGenerateChamberFacility(_ params: Object) throws -> Object {
        guard let facility = params["facility"] as? String,
              (1...48).contains(facility.unicodeScalars.count),
              isASCIIIdentifier(facility),
              let token = params["scopeToken"] as? String,
              (1...128).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.facility.unavailable.stale",
                                diagnostic: "Refresh the current room before requesting a room feature.")
        }
        return ["facility": facility, "scopeToken": token]
    }

    static func validateMatureGarden(_ params: Object) throws -> Object {
        guard let token = params["scopeToken"] as? String, (1...128).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.garden.unavailable", diagnostic: "hades2.garden.unavailable")
        }
        return ["scopeToken": token]
    }

    static func validateWorldOccurrenceApply(_ params: Object) throws -> Object {
        guard let target = params["target"] as? String, (1...128).contains(target.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.invalidNextOccurrence", diagnostic: "Invalid next encounter target.")
        }
        return ["target": target]
    }

    static func validateWorldOccurrenceCancel(_ params: Object) throws -> Object {
        guard let token = params["leaseToken"] as? String, (1...768).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.invalidNextOccurrence",
                                diagnostic: "World occurrence lease is invalid or stale.")
        }
        return ["leaseToken": token]
    }

    static func validateWorldExitApply(_ params: Object) throws -> Object {
        guard let doorToken = params["doorToken"] as? String, (1...512).contains(doorToken.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.worldExitChanged",
                                diagnostic: "World exit token is invalid or stale.")
        }
        guard let room = params["room"] as? String, (1...256).contains(room.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.worldExitRoomUnavailable",
                                diagnostic: "World exit room is invalid.")
        }
        let rewardRaw = params["reward"]
        if rewardRaw == nil || rewardRaw is NSNull {
            return ["doorToken": doorToken, "room": room]
        }
        guard let reward = rewardRaw as? String, (1...256).contains(reward.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.worldExitRewardUnavailable",
                                diagnostic: "World exit reward is invalid.")
        }
        return ["doorToken": doorToken, "room": room, "reward": reward]
    }

    static func validateWorldExitCancel(_ params: Object) throws -> Object {
        guard let doorToken = params["doorToken"] as? String, (1...512).contains(doorToken.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.worldExitChanged",
                                diagnostic: "World exit token is invalid or stale.")
        }
        guard let leaseToken = params["leaseToken"] as? String, (1...768).contains(leaseToken.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.error.worldExitChanged",
                                diagnostic: "World exit lease is invalid or stale.")
        }
        return ["doorToken": doorToken, "leaseToken": leaseToken]
    }

    struct ValueMutation {
        let params: Object
        let requestID: String?

        init(_ params: Object, _ requestID: String?) {
            self.params = params
            self.requestID = requestID
        }

        // Keep the one-shot receipt ID out of preference capture.
        var wireParams: Object {
            var wire = params
            if let requestID { wire["requestId"] = requestID }
            return wire
        }
    }

    static func valueMutation(_ action: SelectedWorkerCommand, params: Object, requestID: String) throws -> ValueMutation {
        switch action {
        case .setResource:
            return ValueMutation(try validateSetResource(params), requestID)
        case .lockResource:
            return ValueMutation(try validateLockResource(params), requestID)
        case .setRerolls:
            return ValueMutation(try validateSetRerolls(params), requestID)
        case .lockRerolls:
            return ValueMutation(try validateLockRerolls(params), requestID)
        case .setVital:
            return ValueMutation(try validateSetVital(params), nil)
        case .lockVital:
            return ValueMutation(try validateLockVital(params), nil)
        case .setCounter:
            return ValueMutation(try validateSetCounter(params), nil)
        case .lockBiomeTime:
            return ValueMutation(try validateLockBiomeTime(params), nil)
        case .setStat:
            return ValueMutation(try validateSetStat(params), nil)
        case .setElement:
            return ValueMutation(try validateSetElement(params), nil)
        case .lockElement:
            return ValueMutation(try validateLockElement(params), nil)
        case .spawnReward:
            return ValueMutation(try validateSpawnReward(params), requestID)
        case .acquireChaosPair:
            return ValueMutation(try validateChaosPair(params), requestID)
        case .openSellTraits:
            return ValueMutation(params, requestID)
        case .setTraitLevel, .setTraitRarity, .setTraitRemainingUses,
             .expireTrait, .removeTrait, .advanceTraitLifecycle:
            return ValueMutation(try validateTraitMutation(command: action.rawValue, params), requestID)
        case .openSpecialChoice:
            return ValueMutation(try validateSpecialChoice(params), requestID)
        case .generateGathering:
            return ValueMutation(try validateGenerateGathering(params), requestID)
        case .generateChaosGate:
            return ValueMutation(try validateGenerateChaosGate(params), requestID)
        case .generateChamberFacility:
            return ValueMutation(try validateGenerateChamberFacility(params), requestID)
        case .matureGarden:
            return ValueMutation(try validateMatureGarden(params), requestID)
        case .applyWorldOccurrence:
            return ValueMutation(try validateWorldOccurrenceApply(params), requestID)
        case .cancelWorldOccurrence:
            return ValueMutation(try validateWorldOccurrenceCancel(params), requestID)
        case .applyWorldExit:
            return ValueMutation(try validateWorldExitApply(params), requestID)
        case .cancelWorldExit:
            return ValueMutation(try validateWorldExitCancel(params), requestID)
        default:
            preconditionFailure("Unexpected value command: \(action.rawValue)")
        }
    }
}
