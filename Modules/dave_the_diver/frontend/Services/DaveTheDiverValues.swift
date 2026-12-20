import Foundation
import TrainerCore

extension DaveTheDiverModel {
    func observedText(_ key: DaveValue) -> String {
        if key == .gameSpeed { return Self.numberText(desiredSpeed) }
        guard let value = values[key] else { return "" }
        return Self.numberText(value)
    }

    static func numberText(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)
            .precision(.fractionLength(0 ... 3)))
    }

    func bounds(_ key: DaveValue) -> ClosedRange<Double> {
        switch key {
        case .oxygenLevel: 1...max(1, values[.oxygenCapacity] ?? 1)
        case .oxygenCapacity: min(9999, max(1, values[.oxygenLevel] ?? 1))...9999
        case .rounds: (active.contains("ammo") ? 1 : 0)...max(1, values[.magazine] ?? 1)
        case .magazine: min(999, max(baseRounds, values[.rounds] ?? 0))...999
        case .traps: (active.contains("infiniteTraps") ? 1 : 0)...99
        case .drones: (active.contains("infiniteDrones") ? 1 : 0)...99
        case .swimSpeed, .gameSpeed: 0.1...5
        case .damageMultiplier: 0.1...100
        case .itemCount: (active.contains("infiniteItems") ? 2 : 1)...99
        case .depthBonus: 0...1000
        case .hitGrace: 0...60
        case .breathTime, .lootPrice, .cargoPrice: 0.1...10
        case .carryCapacity: 1...9999
        case .gold, .bei, .followers, .tips, .otherSales: 0...9_999_999
        case .chefFlame, .research, .trust, .likes: 0...999_999
        case .serving: 1...9999
        case .charm: 0...9999
        case .wasabi: (active.contains("infiniteWasabi") ? 1 : 0)...max(1, maxWasabi)
        case .battery: (active.contains("infiniteBattery") ? 0.01 : 0)...100
        case .stamina: (active.contains("infiniteStamina") ? 0.01 : 0)...1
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
        let current = observedText(key)
        guard generation == editGeneration, input.changed else { return current }
        if let reason = valueReason(key) {
            return input.rejected(message: localization.string(reason), restoring: current)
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
