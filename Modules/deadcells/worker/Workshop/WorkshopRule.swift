import CoreFoundation
import Foundation

struct WorkshopRule: Decodable {
    enum Operation: String, Decodable { case scale, chance, add, discount, clear, runeGates, bossGates }
    let name: String
    let category: String
    let sheet: String
    let path: [String]
    let operation: Operation
    let minimum: Double
    let maximum: Double
    let additionalPath: [String]?
    let heroSkills: [String]?

    private var toggle: Bool { [.clear, .runeGates, .bossGates].contains(operation) }
    var initial: NSNumber { toggle ? NSNumber(value: false) : NSNumber(value: operation == .add ? 0 : 1) }
    var samples: [NSNumber] {
        if toggle { return [true] }
        let upper = Int(exactly: maximum).map { NSNumber(value: $0) } ?? NSNumber(value: maximum)
        if operation == .add { return [upper] }
        // A large floating-point field may overflow at the maximum only.
        if minimum == 1, maximum > 1 { return [upper, NSNumber(value: 1.0.nextUp)] }
        return [NSNumber(value: minimum), upper]
    }

    struct OutOfRange: Error, CustomStringConvertible {
        let description: String
        init(_ detail: String = "Workshop value out of range.") { description = detail }
    }

    var isPercent: Bool { [.scale, .chance, .discount].contains(operation) }

    var row: [String: Any] {
        var row: [String: Any] = ["id": name, "category": category, "titleKey": "deadcells.mod.\(name)",
                                  "kind": toggle ? "boolean" : operation == .add ? "integer" : "number",
                                  "minimum": toggle ? NSNull() : minimum as Any,
                                  "maximum": toggle ? NSNull() : maximum as Any, "value": initial]
        if isPercent { row["percentPresentation"] = operation.rawValue }
        return row
    }

    func validate(_ input: Any) throws -> NSNumber {
        let invalid = WorkshopError("Invalid value for Workshop rule \(name).")
        guard let number = input as? NSNumber, (CFGetTypeID(number) == CFBooleanGetTypeID()) == toggle else {
            throw invalid
        }
        if operation == .add, BackendFiles.integer(number) == nil { throw invalid }
        guard (minimum...maximum).contains(number.doubleValue) else { throw invalid }
        return number
    }

    enum Edit {
        case number(NSNumber)
        case integer(String)
    }

    func edit(_ values: LosslessJSONScalars, at index: Int, change: NSNumber, scalar: Bool) throws -> Edit? {
        let original = values[index]
        if operation == .clear {
            if let original, CFGetTypeID(original) == CFBooleanGetTypeID() {
                return original.boolValue ? .number(false) : nil
            }
            if original == 0 { return nil }
            if scalar || values.comparedToZero(index) != nil { return .number(0) }
        }
        if let token = BackendFiles.integer(original).map(String.init) ?? values.wideInteger(index) {
            if operation == .chance {
                if token.hasPrefix("-") || token == "0" { return nil }
                if BackendFiles.integer(change) == 0 { return .number(0) }
                let chance = min(1.0, Double(token)! * change.doubleValue)
                return token == "1" && chance == 1 ? nil : .number(NSNumber(value: chance))
            }
            let result = try modifyInteger(token, change)
            return result == token ? nil : .integer(result)
        }
        guard let original, CFGetTypeID(original) != CFBooleanGetTypeID() else {
            throw WorkshopError("Workshop rule expected a numeric CastleDB value.")
        }
        let result: Double
        if operation == .add { result = original.doubleValue + change.doubleValue }
        else if original.doubleValue <= 0 { return nil }
        else {
            let scaled = original.doubleValue * change.doubleValue
            result = operation == .chance ? min(1, scaled) : scaled
        }
        guard result.isFinite else { throw OutOfRange() }
        return result == original.doubleValue ? nil : .number(NSNumber(value: result))
    }

    private func modifyInteger(_ token: String, _ change: NSNumber) throws -> String {
        if operation == .add { return Self.adjust(token, by: change.intValue) }
        if operation == .runeGates || operation == .bossGates {
            // Only the low nine bits matter, and 10^9 is divisible by 512.
            let negative = token.hasPrefix("-")
            let low = Int(token.dropFirst(negative ? 1 : 0).suffix(9))!
            let signed = negative ? -low : low
            let mask = operation == .runeGates ? 0b1111 : 0b111110000
            return Self.adjust(token, by: -(signed & mask))
        }
        if token.hasPrefix("-") || token == "0" { return token }
        if let factor = BackendFiles.integer(change) {
            if factor == 0 { return "0" }
            return Self.adjust(token, times: factor)
        }
        // Python promotes only a floating-point multiplier to binary64.
        let scaled = Double(token)! * change.doubleValue
        guard scaled.isFinite else { throw OutOfRange() }
        let floor = operation == .discount && change == 0 ? 0.0 : 1.0
        return TrainerJSON.exactIntegerDecimal(max(floor, scaled.rounded(.toNearestOrEven)))!
    }

    // The rule catalog supplies small nonnegative multipliers and small
    // offsets. Only the CastleDB operand and result have unbounded width.
    private static func adjust(_ token: String, times factor: Int = 1, by offset: Int = 0) -> String {
        if let n = Int(token) { return String(Int128(n) * Int128(factor) + Int128(offset)) }
        let negative = token.hasPrefix("-")
        var carry = negative ? -offset : offset
        var digits = Array(token.utf8.dropFirst(negative ? 1 : 0))
        for i in digits.indices.reversed() {
            let value = Int(digits[i] - 48) * factor + carry
            let digit = (value % 10 + 10) % 10
            digits[i] = UInt8(digit + 48)
            carry = (value - digit) / 10
        }
        let sign = negative ? "-" : ""
        let magnitude = String(decoding: digits, as: UTF8.self)
        if carry != 0 { return sign + String(carry) + magnitude }
        return sign + String(magnitude.drop(while: { $0 == "0" }))
    }
}
