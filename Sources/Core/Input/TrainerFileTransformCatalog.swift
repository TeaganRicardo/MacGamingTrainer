import Foundation

package struct TrainerFileTransformCatalog: Decodable, Equatable {
    package let sourcePath: String
    package let rules: [TrainerFileTransformRule]
}

package enum TrainerFileTransformValue: Equatable {
    case boolean(Bool)
    case integer(Int)
    case number(Double)

    package var payload: Any {
        switch self {
        case .boolean(let value): value
        case .integer(let value): value
        // Whole factors representable as Int use the Worker's exact integer path.
        case .number(let value): Int(exactly: value).map { $0 as Any } ?? value
        }
    }
}

package struct TrainerFileTransformRule: Decodable, Equatable, Identifiable {
    enum Control: Equatable {
        case toggle(Bool)
        case integer(defaultValue: Int, minimum: Int, maximum: Int)
        case percent(Percent)
    }

    struct Percent: Equatable {
        enum Meaning: String, Decodable { case scale, chance, discount }

        let meaning: Meaning
        let basis: String
        let value: Double
        let reset: Decimal
        let bounds: ClosedRange<Decimal>

        var input: TrainerPercentField {
            TrainerPercentField(meaning == .chance ? .cappedScale : .relativeScale,
                                encodedAs: .factor, basis: basis, percent: bounds,
                                reset: reset)
        }

        var rangeLabels: [String] { ["\(bounds.lowerBound)%", "\(bounds.upperBound)%"] }
    }

    package let id: String
    let category: String
    let titleKey: String
    let control: Control

    private enum CodingKeys: String, CodingKey {
        case id, category, titleKey, kind, minimum, maximum, value, percentPresentation
    }
    private enum Kind: String, Decodable { case boolean, integer, number }

    private static let posix = Locale(identifier: "en_US_POSIX")
    private static func percentDecimal(_ raw: Double) throws -> Decimal {
        guard raw.isFinite, let decimal = Decimal(string: String(raw), locale: posix) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid numeric percent value"))
        }
        return decimal * 100
    }

    package init(from decoder: Decoder) throws {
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
            let minimum = try Self.percentDecimal(values.decode(Double.self, forKey: .minimum))
            let maximum = try Self.percentDecimal(values.decode(Double.self, forKey: .maximum))
            let value = try values.decode(Double.self, forKey: .value)
            guard minimum <= maximum else { throw DecodingError.dataCorruptedError(forKey: .maximum, in: values,
                debugDescription: "The rule maximum is below its minimum") }
            control = .percent(Percent(meaning: try values.decode(Percent.Meaning.self, forKey: .percentPresentation),
                                       basis: id,
                                       value: value,
                                       reset: try Self.percentDecimal(value),
                                       bounds: minimum...maximum))
        }
    }

    var defaultValue: TrainerFileTransformValue {
        switch control {
        case .toggle(let value): .boolean(value)
        case .integer(let value, _, _): .integer(value)
        case .percent(let percent): .number(percent.value)
        }
    }

    func parseNumber(_ text: String) -> TrainerFileTransformValue? {
        switch control {
        case .toggle:
            return nil
        case .integer(_, let minimum, let maximum):
            guard minimum <= maximum, let integer = TrainerCountField.integer(text, bounds: minimum...maximum) else { return nil }
            return .integer(integer)
        case .percent(let percent):
            return (try? percent.input.parse(text)).map(TrainerFileTransformValue.number)
        }
    }
}

package struct TrainerFileTransformDraft {
    package init(toggles: [String: Bool] = [:], numbers: [String: String] = [:]) { self.toggles = toggles; self.numbers = numbers }
    var toggles: [String: Bool] = [:]
    var numbers: [String: String] = [:]

    var isEmpty: Bool { toggles.isEmpty && numbers.isEmpty }

    package func changes(for catalog: TrainerFileTransformCatalog) -> [String: TrainerFileTransformValue]? {
        var changes: [String: TrainerFileTransformValue] = [:]
        for rule in catalog.rules {
            let value: TrainerFileTransformValue
            switch rule.control {
            case .toggle:
                guard let enabled = toggles[rule.id] else { continue }
                value = .boolean(enabled)
            case .integer, .percent:
                guard let text = numbers[rule.id] else { continue }
                guard let parsed = rule.parseNumber(text) else { return nil }
                value = parsed
            }
            if value != rule.defaultValue { changes[rule.id] = value }
        }
        return changes
    }
}
