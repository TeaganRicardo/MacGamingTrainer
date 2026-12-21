import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2Values {
    var numericControlsExpanded = false
    var health: Double?
    var maxHealth: Double?
    var healthLocked = false
    var mana: Double?
    var maxMana: Double?
    var manaLocked = false
    var armor: Double?
    var armorLocked = false
    var spellCharge: Double?
    var biomeTime: Double?
    var biomeTimeLocked = false
    var spellChargeCost: Double?
    var money: Double?
    @ObservationIgnored var runCount: Int?
    var moneyLocked = false
    var rerolls: Double?
    var rerollsLocked = false
    var statSupport: [String: Bool] = [:]
    var statAvailable: [String: Bool] = [:]
    private(set) var desiredLocks = Hades2DesiredLocksSnapshot()
    private(set) var observedStatTargets: [String: Double] = [:]
    private(set) var observedStatPercents: [String: Double] = [:]
    var graspValue: Double?
    var dodgeValue: Double?
    var critValue: Double?
    var chargeSpeedValue: Double?
    var moveSpeedValue: Double?
    var sprintSpeedValue: Double?
    var dashSpeedValue: Double?
    var attackSpeedValue: Double?
    private(set) var boonStats: [Hades2BoonStat: Hades2StatSnapshot] = [:]
    var manaRegenValue: Double?
    var enemyDamageValue: Double?
    var enemyHealthValue: Double?
    var graspLocked = false
    var dodgeLocked = false
    var critLocked = false
    var chargeSpeedLocked = false
    var moveSpeedLocked = false
    var sprintSpeedLocked = false
    var dashSpeedLocked = false
    var attackSpeedLocked = false
    var manaRegenLocked = false
    var enemyDamageLocked = false
    var enemyHealthLocked = false
    private(set) var elements = ElementCount.inDisplayOrder([])

    func applyDesired(_ patch: Hades2StatePatch) {
        if let locks = patch.desiredLocks { desiredLocks = locks }
    }

    func retireSupport() {
        statSupport = [:]
        statAvailable = [:]
    }

    func retireObservation() {
        health = nil
        maxHealth = nil
        mana = nil
        maxMana = nil
        armor = nil
        money = nil
        rerolls = nil
        healthLocked = false
        manaLocked = false
        armorLocked = false
        moneyLocked = false
        rerollsLocked = false
        biomeTimeLocked = false
        observedStatTargets = [:]
        observedStatPercents = [:]
        biomeTime = nil
        graspValue = nil
        graspLocked = false
        dodgeValue = nil
        dodgeLocked = false
        critValue = nil
        critLocked = false
        chargeSpeedValue = nil
        chargeSpeedLocked = false
        moveSpeedValue = nil
        moveSpeedLocked = false
        sprintSpeedValue = nil
        sprintSpeedLocked = false
        dashSpeedValue = nil
        dashSpeedLocked = false
        attackSpeedValue = nil
        attackSpeedLocked = false
        boonStats = [:]
        manaRegenValue = nil
        manaRegenLocked = false
        enemyDamageValue = nil
        enemyDamageLocked = false
        enemyHealthValue = nil
        enemyHealthLocked = false
        spellCharge = nil
        spellChargeCost = nil
        runCount = nil
        elements = ElementCount.inDisplayOrder([])
    }

    func applyObservation(_ patch: Hades2StatePatch) {
        if patch.health.isPresent { health = patch.health.value }
        if patch.maxHealth.isPresent { maxHealth = patch.maxHealth.value }
        if patch.mana.isPresent { mana = patch.mana.value }
        if patch.maxMana.isPresent { maxMana = patch.maxMana.value }
        if patch.armor.isPresent { armor = patch.armor.value }
        if patch.money.isPresent { money = patch.money.value }
        if patch.rerolls.isPresent { rerolls = patch.rerolls.value }
        if let value = patch.healthLocked { healthLocked = value }
        if let value = patch.manaLocked { manaLocked = value }
        if let value = patch.armorLocked { armorLocked = value }
        if let value = patch.moneyLocked { moneyLocked = value }
        if let value = patch.rerollsLocked { rerollsLocked = value }
        if let value = patch.biomeTimeLocked { biomeTimeLocked = value }

        if let stats = patch.stats {
            observedStatTargets = stats.compactMapValues(\.target)
            observedStatPercents = stats.compactMapValues(\.observedPercent)
            applyStat(stats["grasp"], value: \.graspValue, locked: \.graspLocked)
            applyStat(stats["dodge"], value: \.dodgeValue, locked: \.dodgeLocked)
            applyStat(stats["crit"], value: \.critValue, locked: \.critLocked)
            applyStat(stats["chargeSpeed"], value: \.chargeSpeedValue, locked: \.chargeSpeedLocked)
            applyStat(stats["moveSpeed"], value: \.moveSpeedValue, locked: \.moveSpeedLocked)
            applyStat(stats["sprintSpeed"], value: \.sprintSpeedValue, locked: \.sprintSpeedLocked)
            applyStat(stats["dashSpeed"], value: \.dashSpeedValue, locked: \.dashSpeedLocked)
            applyStat(stats["attackSpeed"], value: \.attackSpeedValue, locked: \.attackSpeedLocked)
            boonStats = Dictionary(uniqueKeysWithValues: Hades2BoonStat.allCases.compactMap { stat in
                stats[stat.rawValue].map { (stat, $0) }
            })
            applyStat(stats["manaRegen"], value: \.manaRegenValue, locked: \.manaRegenLocked)
            applyStat(stats["enemyDamage"], value: \.enemyDamageValue, locked: \.enemyDamageLocked)
            applyStat(stats["enemyHealth"], value: \.enemyHealthValue, locked: \.enemyHealthLocked)
        }
        if let observed = patch.elements { elements = ElementCount.inDisplayOrder(observed) }
        if patch.biomeTime.isPresent { biomeTime = patch.biomeTime.value }
        if patch.spellCharge.isPresent { spellCharge = patch.spellCharge.value }
        if patch.spellChargeCost.isPresent { spellChargeCost = patch.spellChargeCost.value }
        if patch.runCount.isPresent { runCount = patch.runCount.value }
    }

    private func applyStat(
        _ snapshot: Hades2StatSnapshot?,
        value: ReferenceWritableKeyPath<Hades2Values, Double?>,
        locked: ReferenceWritableKeyPath<Hades2Values, Bool>
    ) {
        self[keyPath: value] = snapshot?.value
        self[keyPath: locked] = snapshot?.locked ?? false
    }
}

extension Hades2TrainerModel {
    private struct StatRule {
        let min: Double
        let max: Double
        let integer: Bool
    }
    /// A field with no current value has no usable report, whatever its source.
    /// A relative stat keeps its target label while either half is reported.
    static func readback(_ stat: String, measurement: String?, locked: Bool = false,
                         observed: Bool = true) -> TrainerValueReadback {
        if Hades2TrainerModel.relativeStats.contains(stat) {
            return observed || measurement != nil ? .target(measured: measurement) : .unavailable
        }
        guard observed else { return .unavailable }
        switch stat {
        case "chargeSpeed", "enemyHealth", "enemyDamage", "manaCost", "crit", "manaRegen", "attackRange", "specialRange":
            return .setting
        case "dodge":
            return locked ? .setting : .sample
        case "enemyProjectileSpeed":
            return locked ? .setting : .coefficient
        default: return .sample
        }
    }

    /// The independent game percentage of a measured stat, as the card reads it.
    func statMeasurement(_ stat: String) -> String? {
        guard connected, Self.relativeStats.contains(stat) else { return nil }
        return values.observedStatPercents[stat].map { Hades2DraftText.compactNumber($0) + "%" }
    }

    func statReadback(_ stat: String) -> TrainerValueReadback {
        Self.readback(stat, measurement: statMeasurement(stat), locked: isStatLocked(stat),
                      observed: connected && statValue(stat) != nil)
    }

    /// A game sample needs a current value; a missing or withdrawn one is not a sample.
    func sampleReadback(observed: Bool) -> TrainerValueReadback {
        connected && observed ? .sample : .unavailable
    }

    static let relativeStats = Hades2WorkbenchPercent.measuredStats
    private static let statRules: [String: StatRule] = [
        "grasp": StatRule(min: 0, max: 999, integer: true),
        "castDuration": StatRule(min: 0.3, max: 30, integer: false),
        "dashInterval": StatRule(min: 0.05, max: 5, integer: false),
        "manaRegen": StatRule(min: 0, max: 1000, integer: false),
    ].merging(Hades2WorkbenchPercent.stats.mapValues { field in
        StatRule(min: NSDecimalNumber(decimal: field.bounds.lowerBound).doubleValue,
                 max: NSDecimalNumber(decimal: field.bounds.upperBound).doubleValue, integer: false)
    }) { _, percent in percent }
    func canSetVital(_ vital: String) -> Bool {
        let key: String
        switch vital {
        case "health": key = "setHealth"
        case "mana": key = "setMana"
        case "armor": key = "setArmor"
        default: return false
        }
        return connected && capabilities[key] == true && !exiting
    }
    var canSetRerolls: Bool { connected && capabilities["setRerolls"] == true && !exiting }
    var canSetSpellCharge: Bool { connected && capabilities["setSpellCharge"] == true && !exiting }
    var canSetBiomeTime: Bool { connected && capabilities["setBiomeTime"] == true && !exiting }
    func canEditVital(_ vital: String, field: String) -> Bool {
        canSetVital(vital) && vitalValue(vital, field: field) != nil
    }
    var canEditRunGold: Bool { canSetResource && values.money != nil }
    var canEditRerolls: Bool { canSetRerolls && values.rerolls != nil }
    var canEditSpellCharge: Bool { canSetSpellCharge && values.spellCharge != nil }
    var canEditBiomeTime: Bool { canSetBiomeTime && values.biomeTime != nil }
    func canChangeBiomeTimeLock(_ locked: Bool) -> Bool {
        connected && !exiting && (!locked || (canEditBiomeTime && (values.biomeTime ?? 0) > 0))
    }
    var canSetStats: Bool { connected && capabilities["setStats"] == true && !exiting }
    func isStatLocked(_ stat: String) -> Bool {
        switch stat {
        case "grasp": values.graspLocked
        case "dodge": values.dodgeLocked
        case "crit": values.critLocked
        case "chargeSpeed": values.chargeSpeedLocked
        case "moveSpeed": values.moveSpeedLocked
        case "sprintSpeed": values.sprintSpeedLocked
        case "dashSpeed": values.dashSpeedLocked
        case "attackSpeed": values.attackSpeedLocked
        case "manaRegen": values.manaRegenLocked
        case "enemyDamage": values.enemyDamageLocked
        case "enemyHealth": values.enemyHealthLocked
        default: Hades2BoonStat(rawValue: stat).flatMap { values.boonStats[$0]?.locked } ?? false
        }
    }
    func statValue(_ stat: String) -> Double? {
        switch stat {
        case "grasp": values.graspValue
        case "dodge": values.dodgeValue
        case "crit": values.critValue
        case "chargeSpeed": values.chargeSpeedValue
        case "moveSpeed": values.moveSpeedValue
        case "sprintSpeed": values.sprintSpeedValue
        case "dashSpeed": values.dashSpeedValue
        case "attackSpeed": values.attackSpeedValue
        case "manaRegen": values.manaRegenValue
        case "enemyDamage": values.enemyDamageValue
        case "enemyHealth": values.enemyHealthValue
        default: Hades2BoonStat(rawValue: stat).flatMap { values.boonStats[$0]?.value }
        }
    }
    func canEditStat(_ stat: String) -> Bool {
        guard canSetStats else { return false }
        if Self.relativeStats.contains(stat) {
            return canClearRelativeStat(stat) && values.observedStatPercents[stat] != nil
        }
        if Hades2BoonStat(rawValue: stat) != nil {
            return values.statSupport[stat] == true && values.statAvailable[stat] == true
        }
        return values.statSupport[stat] != false && values.statAvailable[stat] != false
    }
    func canClearRelativeStat(_ stat: String) -> Bool {
        canSetStats && Self.relativeStats.contains(stat)
            && values.statSupport[stat] == true && values.statAvailable[stat] == true
    }

    func clearRelativeStat(_ stat: String) {
        guard canClearRelativeStat(stat) else { return }
        send(.setStat(stat: stat, locked: false, value: nil), title: "hades2.op.updateStat")
    }

    func canLockStat(_ stat: String) -> Bool {
        canEditStat(stat) && (isStatLocked(stat) || statValue(stat) != nil)
    }
    var canSetElements: Bool { connected && capabilities["setElements"] == true && !exiting }
    static func displayBiomeTime(_ time: Double?) -> String {
        guard let time, time.isFinite, abs(time) <= 999_999 else { return "" }
        let whole = Int(time.rounded(.down))
        let magnitude = abs(whole)
        return String(format: "%@%02d:%02d", whole < 0 ? "-" : "", magnitude / 60, magnitude % 60)
    }

    static func parseBiomeTime(_ text: String) -> Int? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.contains(":") {
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let minutes = Int(parts[0]), let seconds = Int(parts[1]),
                  minutes >= 0, (0..<60).contains(seconds), minutes <= 16_666 else { return nil }
            let total = minutes * 60 + seconds
            return total <= 999_999 ? total : nil
        }
        guard let seconds = Int(raw), (0...999_999).contains(seconds) else { return nil }
        return seconds
    }

    func amountValue(_ text: String) -> Int? {
        guard let value = Int(text), (0...999_999).contains(value) else { return nil }
        return value
    }

    /// Validation and runtime meaning stay with Hades; Core only owns completion.
    /// Invalid/unavailable edits restore the observed value and emit one notice.
    func completeTextEdit(_ edit: Hades2RuntimeTextEdit, text: String, changed: Bool = true, generation: UInt64,
                          onRejection: (TrainerTextToken) -> Void = { _ in }) -> String {
        var current: Double?
        var percentField: TrainerPercentField?
        var range = 0.0...999_999.0
        var integer = false
        var available = canSetResource
        var apply: (String) -> Void
        switch edit {
        case let .vital(vital, field):
            if vital == "health" { range = 1...999_999 }
            current = vitalValue(vital, field: field)
            available = canEditVital(vital, field: field)
            apply = { self.setVital(vital, field: field, text: $0) }
        case let .resource(id):
            current = id == "Money" ? values.money : materials.resources.first(where: { $0.id == id })?.count
            integer = true
            available = id == "Money" ? canEditRunGold : canUseMaterialEditor && current != nil
            apply = { self.setResource(id, amount: $0) }
        case .rerolls:
            current = values.rerolls; integer = true; available = canEditRerolls
            apply = { self.setRerolls($0) }
        case let .element(id):
            current = values.elements.first(where: { $0.id == id })?.count
            integer = true; available = canSetElements && current != nil
            apply = { self.setElement(id, text: $0) }
        case let .stat(id):
            let rule = Self.statRules[id]
            range = (rule?.min ?? 0)...(rule?.max ?? 0); integer = rule?.integer ?? false
            available = rule != nil && canEditStat(id)
            percentField = Hades2WorkbenchPercent.stats[id]
            current = Hades2WorkbenchPercent.editorValue(id, current: statValue(id),
                target: values.observedStatTargets[id])
            apply = { self.setStat(id, text: $0) }
        case .biomeTime:
            current = values.biomeTime; available = canEditBiomeTime
            apply = { self.setCounter("biomeTime", text: $0) }
        case let .counter(id):
            current = id == "spellCharge" ? values.spellCharge : nil
            available = id == "spellCharge" && canEditSpellCharge
            apply = { self.setCounter(id, text: $0) }
        case let .multiplier(id):
            let values = ["damageMultiplier": settings.damageMultiplier, "moneyMultiplier": settings.moneyMultiplier,
                "resourceMultiplier": settings.resourceMultiplier]
            let feature = Hades2MultiplierKey(rawValue: id)
            current = values[id]
            percentField = feature.flatMap { Hades2WorkbenchPercent.factors[$0] }
            available = canEditDesired && current != nil && percentField != nil
            apply = { self.setMultiplier(id, text: $0) }
        case .gameSpeed:
            current = settings.gameSpeed; range = Self.gameSpeedInputRange
            available = canEditDesired && settings.featureSupport["gameSpeed"] == true
            apply = { self.setGameSpeed($0) }
        case let .gathering(family):
            current = rooms.gatheringProbabilities[family]; range = 0...100; available = canEditDesired
            apply = { if let probability = Double($0) { self.setGatheringProbability(family, probability: probability) } }
        case .chaosGate:
            current = rooms.chaosGateProbability; range = 0...100; available = canEditDesired
            apply = { if let probability = Double($0) { self.setChaosGateProbability(probability) } }
        }
        if case .biomeTime = edit {
            let restored = Self.displayBiomeTime(values.biomeTime)
            guard generation == editGeneration else { return restored }
            guard changed else { return restored }
            guard available && !busy && pendingBlockingRequests == 0 && protocolCompatible else {
                onRejection(presentation("hades2.input.unavailable"))
                presentFeedback(presentation("hades2.input.unavailable"), tone: .warning)
                return restored
            }
            guard let target = Self.parseBiomeTime(text), !(values.biomeTimeLocked && target == 0) else {
                onRejection(presentation("hades2.input.invalid"))
                presentFeedback(presentation("hades2.input.invalid"), tone: .warning)
                return restored
            }
            if values.biomeTime != Double(target) { apply(String(target)) }
            return Self.displayBiomeTime(Double(target))
        }
        func canonical(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "" }
            return value.rounded() == value ? String(format: "%.0f", value) : String(value)
        }
        let restored: String
        switch edit {
        case .gameSpeed: restored = TrainerPercentField.gameSpeed.editable(settings.gameSpeed)
        default: restored = current.map { percentField?.editable($0) ?? canonical($0) } ?? ""
        }
        guard generation == editGeneration else { return restored }
        guard changed else { return restored }
        guard available && !busy && pendingBlockingRequests == 0 && protocolCompatible else {
            onRejection(presentation("hades2.input.unavailable"))
            presentFeedback(presentation("hades2.input.unavailable"), tone: .warning)
            return restored
        }
        if case .gameSpeed = edit {
            do {
                let factor = try TrainerPercentField.gameSpeed.parse(text)
                if current != factor { setGameSpeedValue(factor) }
                return TrainerPercentField.gameSpeed.editable(factor)
            } catch let error as TrainerPercentField.InputError {
                let token = TrainerPercentField.gameSpeed.rejection(error)
                onRejection(token)
                presentFeedback(token, tone: .warning)
                return restored
            } catch {
                onRejection(presentation("hades2.input.invalid"))
                presentFeedback(presentation("hades2.input.invalid"), tone: .warning)
                return restored
            }
        }
        if let percentField {
            do {
                let value = try percentField.parse(text)
                if current != value { apply(String(value)) }
                // Leave the last acknowledged value in the draft until the
                // owning observation or desired-state reply supplies the edit.
                return restored
            } catch let error as TrainerPercentField.InputError {
                let token = percentField.rejection(error)
                onRejection(token)
                presentFeedback(token, tone: .warning)
                return restored
            } catch {
                onRejection(presentation("hades2.input.invalid"))
                presentFeedback(presentation("hades2.input.invalid"), tone: .warning)
                return restored
            }
        }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, range.contains(value),
              !integer || (Int(raw) != nil && value.rounded() == value) else {
            onRejection(presentation("hades2.input.invalid"))
            presentFeedback(presentation("hades2.input.invalid"), tone: .warning)
            return restored
        }
        let normalized = canonical(value)
        if current != Double(normalized) { apply(normalized) }
        return normalized
    }

    func vitalValue(_ vital: String, field: String) -> Double? {
        switch (vital, field) {
        case ("health", "current"): return values.health
        case ("health", "max"): return values.maxHealth
        case ("mana", "current"): return values.mana
        case ("mana", "max"): return values.maxMana
        case ("armor", "current"): return values.armor
        default: return nil
        }
    }

    func setVital(_ vital: String, field: String, text: String) {
        guard canSetVital(vital), let value = Double(text), value.isFinite, (0...999_999).contains(value) else { return }
        if vital == "health" && value < 1 { return }
        guard let current = vitalValue(vital, field: field) else { return }
        if abs(current - value) < 0.0001 { return }
        let titleKey = vital == "health" ? "hades2.vital.health" : (vital == "mana" ? "hades2.vital.mana" : "hades2.vital.armor")
        sendEdit(
            request: .setVital(vital: vital, field: field, value: value),
            title: "hades2.op.updateVital",
            titleArguments: [titleKey]
        )
    }

    func lockBiomeTime(_ locked: Bool) {
        guard canChangeBiomeTimeLock(locked) else { return }
        send(.lockBiomeTime(locked: locked),
             title: locked ? "hades2.op.lockBiomeTime" : "hades2.op.unlockBiomeTime")
    }

    func lockVital(_ vital: String, locked: Bool) {
        guard canSetVital(vital) else { return }
        send(.lockVital(vital: vital, locked: locked), title: locked ? "hades2.op.lockVital" : "hades2.op.unlockVital")
    }

    func setRerolls(_ amount: String) {
        guard canSetRerolls, let count = amountValue(amount) else { return }
        if let current = values.rerolls, Int(current.rounded()) == count { return }
        sendEdit(request: .setRerolls(amount: count), title: "hades2.op.updateRerolls")
    }

    func lockRerolls(_ locked: Bool) {
        guard canSetRerolls, !(locked && settings.infiniteRerolls) else { return }
        send(.lockRerolls(locked: locked), title: locked ? "hades2.op.lockRerolls" : "hades2.op.unlockRerolls")
    }

    func setStat(_ stat: String, text: String) {
        guard canEditStat(stat), let rule = Self.statRules[stat] else { return }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, (rule.min...rule.max).contains(value) else { return }
        if rule.integer && value.rounded() != value { return }
        let encodedValue: Any = rule.integer ? Int(value) : value
        sendEdit(request: .setStat(stat: stat, locked: nil, value: encodedValue), title: "hades2.op.updateStat")
    }

    func lockStat(_ stat: String, locked: Bool) {
        guard canEditStat(stat), Self.statRules[stat] != nil,
              (!locked || statValue(stat) != nil) else { return }
        send(.setStat(stat: stat, locked: locked, value: nil, preserveValue: !locked),
             title: locked ? "hades2.op.updateStatLock" : "hades2.op.unlockStat")
    }

    func setElement(_ element: String, text: String) {
        guard canSetElements, let amount = amountValue(text),
              let current = values.elements.first(where: { $0.id == element })?.count,
              current.rounded() != Double(amount) else { return }
        sendEdit(request: .setElement(element: element, amount: amount), title: "hades2.op.updateElement")
    }

    func lockElement(_ element: String, locked: Bool) {
        guard canSetElements, values.elements.first(where: { $0.id == element })?.count != nil else { return }
        send(.lockElement(element: element, locked: locked), title: locked ? "hades2.op.lockElement" : "hades2.op.unlockElement")
    }

    func setCounter(_ counter: String, text: String) {
        if counter == "biomeTime" {
            guard canSetBiomeTime, let target = Self.parseBiomeTime(text),
                  !(values.biomeTimeLocked && target == 0) else { return }
            if values.biomeTime == Double(target) { return }
            sendEdit(request: .setCounter(counter: "biomeTime", value: Double(target)),
                     title: "hades2.op.updateBiomeTime")
            return
        }
        guard counter == "spellCharge", canSetSpellCharge, let value = Double(text), value.isFinite, (0...999_999).contains(value) else { return }
        if counter == "spellCharge", let current = values.spellCharge, abs(current - value) < 0.0001 { return }
        sendEdit(request: .setCounter(counter: counter, value: value), title: "hades2.op.updateCounter")
    }
}
