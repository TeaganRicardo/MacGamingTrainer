import Foundation
import TrainerCore

enum DaveNumericFixture {
    static func verify() throws {
        let expected: [DaveValue: ClosedRange<Double>] = [
            .gameSpeed: 0.1...5, .damageMultiplier: 0.1...100, .swimSpeed: 0.1...5,
            .breathTime: 0.1...10, .cargoPrice: 0.1...10, .lootPrice: 0.1...10,
            .battery: 0...100, .stamina: 0...1,
        ]
        precondition(Set(DaveValue.allCases.filter { DaveWorkbenchPercent.field($0) != nil }) == Set(expected.keys))
        // Independently classify every non-percent value; a new enum case cannot
        // silently fall through the percent editor and become a free-form number.
        let integers: Set<DaveValue> = [.oxygenLevel, .oxygenCapacity, .rounds, .magazine,
            .drones, .traps, .itemCount, .gold, .bei, .chefFlame, .followers, .wasabi,
            .research, .trust, .likes, .charm, .tips, .otherSales]
        let amounts: Set<DaveValue> = [.depthBonus, .hitGrace, .carryCapacity, .serving]
        precondition(Set(DaveValue.allCases) == integers.union(amounts).union(expected.keys))
        precondition(Set(DaveValue.allCases.filter(\.usesIntegers)) == integers)
        let semantics: [DaveValue: (TrainerPercentField.Meaning, TrainerPercentField.Unit, String)] = [
            .gameSpeed: (.relativeScale, .factor, "normalGameTime"),
            .damageMultiplier: (.relativeScale, .factor, "damageWithBonuses"),
            .swimSpeed: (.relativeScale, .factor, "swimSpeed"),
            .breathTime: (.relativeScale, .factor, "breathInterval"),
            .lootPrice: (.coefficientOverride, .factor, "catchPrice"),
            .cargoPrice: (.coefficientOverride, .factor, "cargoPrice"),
            .stamina: (.cappedScale, .factor, "maximumStamina"),
            .battery: (.cappedScale, .percentage, "fullToolCharge"),
        ]
        for (key, range) in expected {
            let field = DaveWorkbenchPercent.field(key)!
            let rule = semantics[key]!
            precondition(field.meaning == rule.0 && field.unit == rule.1 && field.basis == rule.2,
                         "dave_the_diver: \(key): expected \(rule), got \(field.meaning) / \(field.unit) / \(field.basis)")
            precondition(DaveWorkbenchPercent.encodedBounds(key, active: []) == range)
            for encoded in [range.lowerBound, range.upperBound, key == .battery ? 61.25 : 0.6125] {
                let roundTrip = try field.parse(field.editable(encoded))
                precondition(roundTrip == encoded)
            }
            if key == .stamina || key == .battery {
                let zero = try field.parse("0%")
                let half = try field.parse("50%")
                precondition(zero == 0 && half == (key == .battery ? 50 : 0.5))
                precondition((try? field.parse("150%")) == nil)
                let armed = DaveWorkbenchPercent.field(key, active: ["infiniteBattery", "infiniteStamina"])!
                precondition((try? armed.parse("0%")) == nil)
                let min = try armed.parse(key == .battery ? "0.01%" : "1%")
                precondition(min == 0.01)
            } else {
                let factor = try field.parse("150%")
                precondition(factor == 1.5 && field.editable(factor) == "150")
                precondition((try? field.parse("0%")) == nil)
            }
            precondition((try? field.parse("1.5×")) == nil)
            precondition((try? field.parse("10001%")) == nil)
            if key != .gameSpeed { precondition((try? field.parse("")) == nil) }
        }
        let speed = DaveWorkbenchPercent.gameSpeed
        let reset = try speed.parse("")
        precondition(reset == 1 && speed.offset(1.125, by: 10) == 1.225)
        precondition(speed.offset(0.11, by: -10) == 0.1 && speed.offset(4.99, by: 10) == 5)
        precondition((try? speed.parse("9.99%")) == nil && (try? speed.parse("500.01%")) == nil)
        for raw: Float in [0.1, 1.1, 1.125, 1.6000001, 0.12345679, 2.675] {
            let reading = DaveWorkbenchPercent.reading(NSNumber(value: Double(raw)))!
            let encoded = try speed.parse(speed.editable(reading))
            precondition(Float(encoded) == raw)
        }
    }
}
