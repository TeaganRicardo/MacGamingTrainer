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
}
