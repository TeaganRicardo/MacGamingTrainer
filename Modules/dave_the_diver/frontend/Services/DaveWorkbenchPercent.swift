import Foundation
import TrainerCore

enum DaveValue: String, CaseIterable {
    case oxygenLevel, oxygenCapacity, rounds, magazine, swimSpeed, drones
    case traps, depthBonus, hitGrace, breathTime, gameSpeed
    case carryCapacity, gold, bei, chefFlame, followers, wasabi, stamina, lootPrice, cargoPrice
    case research, trust, serving, likes, charm, tips, otherSales, battery, damageMultiplier, itemCount

    var isCoefficient: Bool {
        switch self {
        case .gameSpeed, .swimSpeed, .breathTime, .lootPrice, .cargoPrice: true
        default: false
        }
    }

    var usesIntegers: Bool {
        switch self {
        case .oxygenLevel, .oxygenCapacity, .rounds, .magazine, .drones, .traps, .itemCount,
             .gold, .bei, .chefFlame, .followers, .wasabi, .research, .trust, .likes,
             .charm, .tips, .otherSales: true
        default: false
        }
    }
}

/// Gains earned in play. Each one is a switch with its own durable rate.
enum DaveGain: String, CaseIterable {
    case moneyMultiplier, itemMultiplier

    var rateID: String { rawValue + "Rate" }
}

// Dave's scene editors share one set_value command. Keep the display basis
// beside each field and pass the existing encoded unit to the worker.
enum DaveWorkbenchPercent {
    static let gameSpeed = TrainerPercentField(.relativeScale, encodedAs: .factor,
        basis: "normalGameTime", percent: 10...500, reset: 100)

    static func field(_ key: DaveValue, active: Set<String> = []) -> TrainerPercentField? {
        switch key {
        case .gameSpeed: gameSpeed
        case .damageMultiplier:
            .init(.relativeScale, encodedAs: .factor, basis: "damageWithBonuses", percent: 10...10000)
        case .swimSpeed:
            .init(.relativeScale, encodedAs: .factor, basis: "swimSpeed", percent: 10...500)
        case .breathTime:
            .init(.relativeScale, encodedAs: .factor, basis: "breathInterval", percent: 10...1000)
        case .lootPrice:
            .init(.coefficientOverride, encodedAs: .factor, basis: "catchPrice", percent: 10...1000)
        case .cargoPrice:
            .init(.coefficientOverride, encodedAs: .factor, basis: "cargoPrice", percent: 10...1000)
        case .stamina:
            .init(.cappedScale, encodedAs: .factor, basis: "maximumStamina",
                  percent: (active.contains("infiniteStamina") ? 1 : 0)...100)
        case .battery:
            .init(.cappedScale, encodedAs: .percentage, basis: "fullToolCharge",
                  percent: (active.contains("infiniteBattery") ? 0.01 : 0)...100)
        default: nil
        }
    }

    static func field(_ gain: DaveGain) -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .factor, basis: gain == .moneyMultiplier ? "moneyGain" : "itemGain",
              percent: 100...10000, binding: .init(valueID: gain.rateID, toggleID: gain.rawValue))
    }

    static func encodedBounds(_ key: DaveValue, active: Set<String>) -> ClosedRange<Double> {
        let field = field(key, active: active)!
        let scale: Double = field.unit == .factor ? 100 : 1
        let lower = NSDecimalNumber(decimal: field.bounds.lowerBound).doubleValue / scale
        let upper = NSDecimalNumber(decimal: field.bounds.upperBound).doubleValue / scale
        return lower...upper
    }

    // Both settings and readings are Float on the wire. Use the shortest
    // decimal that round-trips that Float, including after NSNumber widens it.
    static func reading(_ number: NSNumber) -> Double? {
        let value = number.floatValue
        return value.isFinite ? Double(String(value)) : nil
    }
}
