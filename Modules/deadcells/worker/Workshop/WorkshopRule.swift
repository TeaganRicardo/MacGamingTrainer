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
        // A large input may overflow at the maximum but still accept the
        // smallest increase. Addition requires integer-typed IPC operands.
        if operation == .add { return [NSNumber(value: Int(minimum)), NSNumber(value: Int(maximum)), 1] }
        if minimum == 1, maximum > 1 { return [NSNumber(value: maximum), NSNumber(value: 1.0.nextUp)] }
        return [NSNumber(value: minimum), NSNumber(value: maximum)]
    }

    struct OutOfRange: Error, CustomStringConvertible {
        let description: String
        init(_ detail: String = "Workshop value out of range.") { description = detail }
    }

    var row: [String: Any] {
        ["id": name, "category": category, "titleKey": "deadcells.mod.\(name)",
         "kind": toggle ? "boolean" : operation == .add ? "integer" : "number",
         "minimum": toggle ? NSNull() : minimum as Any, "maximum": toggle ? NSNull() : maximum as Any,
         "value": initial]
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

    func modify(_ original: NSNumber, _ change: NSNumber) throws -> NSNumber {
        let boolean = CFGetTypeID(original) == CFBooleanGetTypeID()
        if operation == .clear { return boolean ? NSNumber(value: false) : 0 }
        guard !boolean else { throw WorkshopError("Workshop rule expected a numeric CastleDB value.") }
        let integer = BackendFiles.integer(original)
        if let integer {
            switch operation {
            case .runeGates: return NSNumber(value: integer & ~0b1111)
            case .bossGates: return NSNumber(value: integer & ~0b111110000)
            case .add:
                let (sum, overflow) = integer.addingReportingOverflow(change.intValue)
                guard !overflow else { throw OutOfRange() }
                return NSNumber(value: sum)
            default: break
            }
        }
        if operation == .add { return NSNumber(value: original.doubleValue + change.doubleValue) }
        guard original.doubleValue > 0 else { return original }
        if let integer, let factor = BackendFiles.integer(change), operation != .chance {
            let (product, overflow) = integer.multipliedReportingOverflow(by: factor)
            guard !overflow else { throw OutOfRange() }
            return NSNumber(value: product)
        }
        let scaled = original.doubleValue * change.doubleValue
        if operation == .chance { return NSNumber(value: min(1.0, scaled)) }
        guard scaled.isFinite else { throw OutOfRange() }
        if integer != nil {
            guard let result = Int(exactly: scaled.rounded(.toNearestOrEven)) else {
                throw OutOfRange()
            }
            let floor = operation == .discount && change == 0 ? 0 : 1
            return NSNumber(value: max(floor, result))
        }
        return NSNumber(value: scaled)
    }
}
