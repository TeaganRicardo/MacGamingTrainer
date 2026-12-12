import Foundation

struct DeadCellsWorkshopCatalog: Decodable, Equatable {
    let sourcePath: String
    let rules: [DeadCellsWorkshopRule]
}

enum DeadCellsWorkshopValue: Equatable {
    case boolean(Bool)
    case integer(Int)
    case number(Double)

    var payload: Any {
        switch self {
        case .boolean(let value): value
        case .integer(let value): value
        case .number(let value): value
        }
    }
}

struct DeadCellsWorkshopRule: Decodable, Equatable, Identifiable {
    enum Control: Equatable {
        case toggle(Bool)
        case integer(defaultValue: Int, minimum: Int, maximum: Int)
        case number(defaultValue: Double, minimum: Double, maximum: Double)
    }

    let id: String
    let category: String
    let titleKey: String
    let control: Control

    private enum CodingKeys: String, CodingKey { case id, category, titleKey, kind, minimum, maximum, value }
    private enum Kind: String, Decodable { case boolean, integer, number }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        category = try values.decode(String.self, forKey: .category)
        titleKey = try values.decode(String.self, forKey: .titleKey)
        switch try values.decode(Kind.self, forKey: .kind) {
        case .boolean:
            control = .toggle(try values.decode(Bool.self, forKey: .value))
        case .integer:
            control = .integer(defaultValue: try values.decode(Int.self, forKey: .value),
                               minimum: try values.decode(Int.self, forKey: .minimum),
                               maximum: try values.decode(Int.self, forKey: .maximum))
        case .number:
            control = .number(defaultValue: try values.decode(Double.self, forKey: .value),
                              minimum: try values.decode(Double.self, forKey: .minimum),
                              maximum: try values.decode(Double.self, forKey: .maximum))
        }
    }

    var defaultValue: DeadCellsWorkshopValue {
        switch control {
        case .toggle(let value): .boolean(value)
        case .integer(let value, _, _): .integer(value)
        case .number(let value, _, _): .number(value)
        }
    }

    func parseNumber(_ text: String) -> DeadCellsWorkshopValue? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch control {
        case .toggle:
            return nil
        case .integer(_, let minimum, let maximum):
            guard let integer = Int(value), integer >= minimum, integer <= maximum else { return nil }
            return .integer(integer)
        case .number(_, let minimum, let maximum):
            guard let number = Double(value), number >= minimum, number <= maximum else { return nil }
            return .number(number)
        }
    }

    static func display(_ number: Double) -> String {
        let text = String(number)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}

struct DeadCellsWorkshopDraft {
    var toggles: [String: Bool] = [:]
    var numbers: [String: String] = [:]

    var isEmpty: Bool { toggles.isEmpty && numbers.isEmpty }

    func changes(for catalog: DeadCellsWorkshopCatalog) -> [String: DeadCellsWorkshopValue]? {
        var changes: [String: DeadCellsWorkshopValue] = [:]
        for rule in catalog.rules {
            let value: DeadCellsWorkshopValue
            switch rule.control {
            case .toggle:
                guard let enabled = toggles[rule.id] else { continue }
                value = .boolean(enabled)
            case .integer, .number:
                guard let text = numbers[rule.id] else { continue }
                guard let parsed = rule.parseNumber(text) else { return nil }
                value = parsed
            }
            if value != rule.defaultValue { changes[rule.id] = value }
        }
        return changes
    }
}
