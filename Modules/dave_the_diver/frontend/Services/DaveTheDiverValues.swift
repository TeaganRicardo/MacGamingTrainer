import Foundation
import TrainerCore

extension DaveTheDiverModel {
    func observedText(_ key: DaveValue) -> String {
        guard let value = values[key] else { return "" }
        if let field = DaveWorkbenchPercent.field(key) { return field.editable(value) }
        return Self.numberText(value)
    }

    func editorText(_ key: DaveValue) -> String {
        key == .gameSpeed ? DaveWorkbenchPercent.gameSpeed.editable(desiredSpeed) : observedText(key)
    }

    // A field without a report in the current scene shows a dash, so its
    // readback must not claim a game sample or coefficient. These snapshots
    // report coefficients, not final damage, velocity or prices.
    // damageMultiplier reports the trainer's own recorded damage.rate (or 1),
    // not an in-game attack buff coefficient.
    func readback(_ key: DaveValue) -> TrainerValueReadback {
        guard values[key] != nil else { return .unavailable }
        if key == .damageMultiplier { return .setting }
        return key.isCoefficient ? .coefficient : .sample
    }

    func vitalReadback(_ key: DaveValue, _ maximum: DaveValue) -> TrainerValueReadback {
        values[key] == nil && values[maximum] == nil ? .unavailable : .sample
    }

    // The desired speed is the editable setting. The reported time-controller
    // coefficient stays separate and is a dash when the scene omits it.
    var gameSpeedReadback: TrainerValueReadback {
        .configured(reportedCoefficient: values[.gameSpeed].map(DaveWorkbenchPercent.gameSpeed.display))
    }

    static func numberText(_ value: Double) -> String {
        if let integer = Int(exactly: value) { return String(integer) }
        return String(value)
    }

    func bounds(_ key: DaveValue) -> ClosedRange<Double> {
        switch key {
        case .oxygenLevel: 1...max(1, values[.oxygenCapacity] ?? 1)
        case .oxygenCapacity: min(9999, max(1, values[.oxygenLevel] ?? 1))...9999
        case .rounds: (active.contains("ammo") ? 1 : 0)...max(1, values[.magazine] ?? 1)
        case .magazine: min(999, max(baseRounds, values[.rounds] ?? 0))...999
        case .traps: (active.contains("infiniteTraps") ? 1 : 0)...99
        case .drones: (active.contains("infiniteDrones") ? 1 : 0)...99
        case .swimSpeed, .gameSpeed, .damageMultiplier, .moneyMultiplier, .itemMultiplier, .breathTime, .lootPrice, .cargoPrice, .battery, .stamina:
            DaveWorkbenchPercent.encodedBounds(key, active: active)
        case .itemCount: (active.contains("infiniteItems") ? 2 : 1)...99
        case .depthBonus: 0...1000
        case .hitGrace: 0...60
        case .carryCapacity: 1...9999
        case .gold, .bei, .followers, .tips, .otherSales: 0...9_999_999
        case .chefFlame, .research, .trust, .likes: 0...999_999
        case .serving: 1...9999
        case .charm: 0...9999
        case .wasabi: (active.contains("infiniteWasabi") ? 1 : 0)...max(1, maxWasabi)
        }
    }

    func valueReason(_ key: DaveValue) -> TrainerTextToken? {
        if key == .gameSpeed { return settingsAvailable ? unavailableReason(.setGameSpeed) : .init(key: "daveTheDiver.status.settings") }
        if readOnly.contains(key) { return .init(key: "daveTheDiver.status.currencyReadOnly") }
        if let issue = unavailableReason(.setValue) { return issue }
        guard connected else { return connectionDetailText }
        if key == .carryCapacity && active.contains("weightless") {
            return .init(key: "daveTheDiver.status.capacityLocked")
        }
        if values[key] != nil { return nil }
        switch key {
        case .itemCount: return .init(key: "daveTheDiver.status.items")
        case .battery: return .init(key: "daveTheDiver.status.battery")
        case .gold, .bei, .chefFlame, .followers, .research, .trust: return .init(key: "daveTheDiver.status.profile")
        case .wasabi, .stamina, .serving, .likes, .charm, .tips, .otherSales:
            return .init(key: "daveTheDiver.status.restaurant")
        default: return .init(key: "daveTheDiver.status.waiting")
        }
    }

    func finishEdit(_ key: DaveValue, generation: UInt64, input: TrainerTextField.Completion,
                    localization: TrainerLocalizationStore) -> String {
        let current = editorText(key)
        guard generation == editGeneration, input.changed else { return current }
        if let reason = valueReason(key) {
            return input.rejected(message: localization.string(reason), restoring: current)
        }
        if let field = DaveWorkbenchPercent.field(key, active: active) {
            do {
                let encoded = try field.parse(input.text)
                setValue(key, encoded)
            } catch {
                let issue = field.rejection(error as? TrainerPercentField.InputError ?? .invalid)
                return input.rejected(message: localization.string(issue), restoring: current)
            }
            return key == .gameSpeed ? field.editable(desiredSpeed) : current
        }
        let range = bounds(key)
        let raw = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), range.contains(value), !key.usesIntegers || Int(exactly: value) != nil else {
            let message = TrainerTextToken(
                key: key.usesIntegers ? "daveTheDiver.error.integer" : "daveTheDiver.error.range",
                arguments: [Self.numberText(range.lowerBound), Self.numberText(range.upperBound)])
            return input.rejected(message: localization.string(message), restoring: current)
        }
        setValue(key, value)
        return current
    }
}
