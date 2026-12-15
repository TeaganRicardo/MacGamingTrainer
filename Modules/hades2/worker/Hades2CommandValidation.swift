import CoreFoundation
import Foundation

/// Exact Host -> Hades II backend input validators mirroring `command_contract.py` and `schema.py`.
enum Hades2CommandValidation {
    typealias Object = [String: Any]

    static let maxAmount = 999_999
    static let maxTraitLevel = 999_999
    static let vitals: Set<String> = ["health", "mana", "armor"]
    static let elements: Set<String> = ["Fire", "Water", "Earth", "Air", "Aether"]
    static let boonRarityTargets: Set<String> = ["Common", "Rare", "Epic", "Heroic"]
    static let gatheringFamilies: Set<String> = ["flora", "mining", "digging", "shades", "fishing"]

    struct StatRule {
        let min: Double
        let max: Double
        let integer: Bool
        let errorKey: String
        let diagnostic: String
    }

    static let statRules: [String: StatRule] = [
        "grasp": StatRule(min: 0, max: 999, integer: true, errorKey: "hades2.error.graspRange", diagnostic: "悟性上限必须是 0–999 的整数。"),
        "dodge": StatRule(min: 0, max: 100, integer: false, errorKey: "hades2.error.percentRange", diagnostic: "概率必须为 0–100。"),
        "crit": StatRule(min: 0, max: 100, integer: false, errorKey: "hades2.error.percentRange", diagnostic: "概率必须为 0–100。"),
        "chargeSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "速度倍率必须为 10–1000%。"),
        "moveSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "速度倍率必须为 10–1000%。"),
        "sprintSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "速度倍率必须为 10–1000%。"),
        "dashSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "速度倍率必须为 10–1000%。"),
        "attackSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.speedMultiplierRange", diagnostic: "速度倍率必须为 10–1000%。"),
        "castRadius": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.castRadiusRange", diagnostic: "法阵半径必须为 10–1000%。"),
        "castDuration": StatRule(min: 0.3, max: 30, integer: false, errorKey: "hades2.error.castDurationRange", diagnostic: "法阵持续时间必须为 0.3–30 秒。"),
        "attackRange": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.weaponAreaRange", diagnostic: "武器范围倍率必须为 10–1000%。"),
        "specialRange": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.weaponAreaRange", diagnostic: "武器范围倍率必须为 10–1000%。"),
        "dashInterval": StatRule(min: 0.05, max: 5, integer: false, errorKey: "hades2.error.dashIntervalRange", diagnostic: "冲刺间隔必须为 0.05–5 秒。"),
        "manaCost": StatRule(min: 0, max: 1000, integer: false, errorKey: "hades2.error.manaCostRange", diagnostic: "Ω 魔力消耗倍率必须为 0–1000%。"),
        "enemyProjectileSpeed": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.enemyProjectileSpeedRange", diagnostic: "敌方投射物速度必须为 10–1000%。"),
        "manaRegen": StatRule(min: 0, max: 1000, integer: false, errorKey: "hades2.error.manaRegenRange", diagnostic: "额外魔力恢复必须为 0–1000/秒。"),
        "enemyDamage": StatRule(min: 0, max: 1000, integer: false, errorKey: "hades2.error.enemyDamageRange", diagnostic: "敌人伤害倍率必须为 0–1000%。"),
        "enemyHealth": StatRule(min: 10, max: 1000, integer: false, errorKey: "hades2.error.enemyHealthRange", diagnostic: "敌人生命倍率必须为 10–1000%。"),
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
            throw WorkerFailure("invalid_request", "hades2.error.vitalField", diagnostic: "局内数值字段无效。")
        }
        if vital == "armor" && field != "current" {
            throw WorkerFailure("invalid_request", "hades2.error.armorNoMaximum", diagnostic: "护甲仅提供当前值，不存在可编辑上限。")
        }
        guard let value = finiteNumber(params["value"]), value >= 0, value <= Double(maxAmount) else {
            throw WorkerFailure("invalid_request", "hades2.error.vitalRange",
                                diagnostic: "局内数值必须为 0–\(maxAmount)。", arguments: [String(maxAmount)])
        }
        if vital == "health" && value < 1 {
            throw WorkerFailure("invalid_request", "hades2.error.healthMinimum", diagnostic: "生命值必须至少为 1。")
        }
        return params
    }

    static func validateSetCounter(_ params: Object) throws -> Object {
        guard let counter = params["counter"] as? String, counter == "spellCharge" || counter == "biomeTime" else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownCounter", diagnostic: "未知局内计数器。")
        }
        guard let value = finiteNumber(params["value"]), value >= 0, value <= Double(maxAmount) else {
            if counter == "biomeTime" {
                throw WorkerFailure("invalid_request", "hades2.error.biomeTimeRange", diagnostic: "区域限时必须为 0–999999 秒。")
            }
            throw WorkerFailure("invalid_request", "hades2.error.spellChargeRange",
                                diagnostic: "巫咒充能必须为 0–\(maxAmount)。", arguments: [String(maxAmount)])
        }
        if counter == "biomeTime" && value.truncatingRemainder(dividingBy: 1) != 0 {
            throw WorkerFailure("invalid_request", "hades2.error.biomeTimeWholeSeconds", diagnostic: "区域限时必须使用整数秒。")
        }
        return params
    }

    static func validateLockBiomeTime(_ params: Object) throws -> Object {
        guard let locked = boolValue(params["locked"]) else {
            throw WorkerFailure("invalid_request", "hades2.error.biomeTimeLockedBoolean", diagnostic: "区域限时锁定状态必须为布尔值。")
        }
        return ["locked": locked]
    }

    static func validateLockVital(_ params: Object) throws -> Object {
        guard let vital = params["vital"] as? String, vitals.contains(vital) else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownVital", diagnostic: "未知局内数值。")
        }
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "锁定值必须为布尔值。")
        }
        return params
    }

    static func validateSetStat(_ params: Object) throws -> Object {
        guard let stat = params["stat"] as? String, let rule = statRules[stat] else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownStat", diagnostic: "未知属性。")
        }
        let hasLocked = params["locked"] != nil
        let locked = boolValue(params["locked"])
        if hasLocked && locked == nil {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "锁定值必须为布尔值。")
        }
        let hasPreserve = params["preserveValue"] != nil
        let preserveValue = hasPreserve ? boolValue(params["preserveValue"]) : false
        guard let preserveValue, !preserveValue || locked == false else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "锁定值必须为布尔值。")
        }
        let hasValue = params["value"] != nil
        if locked == false && hasValue {
            throw WorkerFailure("invalid_request", "hades2.error.statUnlockValue", diagnostic: "解锁属性时不应携带属性值。")
        }
        if locked != false && !(locked == true && !hasValue) {
            guard let numeric = finiteNumber(params["value"]) else {
                throw WorkerFailure("invalid_request", "hades2.error.statFinite", diagnostic: "属性值必须为有限数值。")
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
            throw WorkerFailure("invalid_request", "hades2.error.unknownElement", diagnostic: "未知元素。")
        }
        guard let amount = intValue(params["amount"]), (0...maxAmount).contains(amount) else {
            throw WorkerFailure("invalid_request", "hades2.error.elementRange",
                                diagnostic: "元素数量必须为 0–\(maxAmount) 的整数。", arguments: [String(maxAmount)])
        }
        return params
    }

    static func validateLockElement(_ params: Object) throws -> Object {
        guard let element = params["element"] as? String, elements.contains(element) else {
            throw WorkerFailure("invalid_request", "hades2.error.unknownElement", diagnostic: "未知元素。")
        }
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "锁定值必须为布尔值。")
        }
        return params
    }

    static func validateSetResource(_ params: Object) throws -> Object {
        guard let amount = intValue(params["amount"]), (0...maxAmount).contains(amount) else {
            throw WorkerFailure("invalid_request", "hades2.error.amountRange",
                                diagnostic: "数量必须是 0–\(maxAmount) 的整数。", arguments: [String(maxAmount)])
        }
        guard let resource = params["resource"] as? String, !resource.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectResource", diagnostic: "请选择资源。")
        }
        return params
    }

    static func validateLockResource(_ params: Object) throws -> Object {
        guard let resource = params["resource"] as? String, !resource.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectResource", diagnostic: "请选择资源。")
        }
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "锁定值必须为布尔值。")
        }
        return params
    }

    static func validateSetRerolls(_ params: Object) throws -> Object {
        guard let amount = intValue(params["amount"]), (0...maxAmount).contains(amount) else {
            throw WorkerFailure("invalid_request", "hades2.error.amountRange",
                                diagnostic: "数量必须是 0–\(maxAmount) 的整数。", arguments: [String(maxAmount)])
        }
        return params
    }

    static func validateLockRerolls(_ params: Object) throws -> Object {
        guard boolValue(params["locked"]) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.lockedBoolean", diagnostic: "锁定值必须为布尔值。")
        }
        return params
    }

    // MARK: - #1504 Rewards, traits, and special choices

    private static func validateAcquisition(_ params: Object) throws -> Object {
        if let rarity = params["rarity"] {
            guard let text = rarity as? String, !text.isEmpty else {
                throw WorkerFailure("invalid_request", "hades2.error.exactRarityUnsupported", diagnostic: "获取稀有度无效。")
            }
        }
        if let levelRaw = params["level"] {
            guard let level = intValue(levelRaw), (1...maxTraitLevel).contains(level) else {
                throw WorkerFailure("invalid_request", "hades2.error.exactLevelUnsupported", diagnostic: "获取等级无效。")
            }
        }
        return params
    }

    static func validateSpawnReward(_ params: Object) throws -> Object {
        guard let reward = params["reward"] as? String, !reward.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectReward", diagnostic: "请选择掉落物或祝福。")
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
            throw WorkerFailure("invalid_request", "hades2.error.selectReward", diagnostic: "请选择掉落物或祝福。")
        }
        if let encountersRaw = params["encounters"] {
            guard let encounters = intValue(encountersRaw), (1...100).contains(encounters) else {
                throw WorkerFailure("invalid_request", "hades2.error.chaosEncountersRange",
                                    diagnostic: "遭遇战次数必须是 1–100 的整数。")
            }
        }
        return try validateAcquisition(params)
    }

    static func validateSpecialChoice(_ params: Object) throws -> Object {
        guard let source = params["source"] as? String, !source.isEmpty else {
            throw WorkerFailure("invalid_request", "hades2.error.selectChoiceSource",
                                diagnostic: "请选择支持原生奖励选择界面的角色。")
        }
        return params
    }

    static func validateTraitMutation(command: String, _ params: Object) throws -> Object {
        let requiredStrings = ["generationId", "runId", "instanceId", "trait", "family"]
        for key in requiredStrings {
            guard let text = params[key] as? String, !text.isEmpty else {
                throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "请选择当前局祝福。")
            }
        }
        guard let expectedLevel = intValue(params["expectedLevel"]), expectedLevel >= 1 else {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "请选择当前局祝福。")
        }
        guard let sameCount = intValue(params["expectedSameNameCount"]), sameCount >= 1 else {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "请选择当前局祝福。")
        }
        guard params["expectedRarity"] is String else {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "请选择当前局祝福。")
        }
        let remainingRaw = params["expectedRemainingUses"]
        let hasRemaining = remainingRaw != nil && !(remainingRaw is NSNull)
        if hasRemaining {
            guard let remaining = finiteNumber(remainingRaw), remaining >= 0 else {
                throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "请选择当前局效果。")
            }
        } else if command == "set_trait_remaining_uses" || command == "expire_trait" {
            throw WorkerFailure("invalid_request", "hades2.error.selectCurrentTrait", diagnostic: "请选择当前局效果。")
        }
        if command == "set_trait_level" {
            guard let targetLevel = intValue(params["targetLevel"]),
                  targetLevel > expectedLevel, targetLevel <= maxTraitLevel else {
                throw WorkerFailure("invalid_request", "hades2.error.traitLevelTargetInvalid",
                                    diagnostic: "目标等级必须高于当前等级。")
            }
        }
        if command == "set_trait_rarity" {
            guard let rarity = params["rarity"] as? String, boonRarityTargets.contains(rarity) else {
                throw WorkerFailure("invalid_request", "hades2.error.invalidRarityTarget", diagnostic: "最低稀有度无效。")
            }
        }
        if command == "set_trait_remaining_uses" {
            guard let targetUses = intValue(params["targetRemainingUses"]), (1...maxAmount).contains(targetUses) else {
                throw WorkerFailure("invalid_request", "hades2.error.remainingUsesRange",
                                    diagnostic: "剩余次数必须为 1–999999 的整数。")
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
            throw WorkerFailure("invalid_request", "hades2.error.selectGatheringFamily", diagnostic: "请选择采集类型。")
        }
        guard let token = params["scopeToken"] as? String, (1...128).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.gathering.unavailable.stale",
                                diagnostic: "请刷新当前房间后再生成采集点。")
        }
        return ["family": family, "scopeToken": token]
    }

    static func validateGenerateChaosGate(_ params: Object) throws -> Object {
        guard let token = params["scopeToken"] as? String, (1...128).contains(token.unicodeScalars.count) else {
            throw WorkerFailure("invalid_request", "hades2.chaosGate.unavailable.stale",
                                diagnostic: "请刷新当前房间后再生成混沌之门。")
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
                                diagnostic: "请刷新当前房间后再生成房间设施。")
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
            throw WorkerFailure("invalid_request", "hades2.error.invalidNextOccurrence", diagnostic: "下一次遭遇目标无效。")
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
}
