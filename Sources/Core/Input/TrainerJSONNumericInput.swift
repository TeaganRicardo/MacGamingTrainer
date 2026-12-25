import Foundation
import CoreFoundation

/// Parses user-authored JSON numbers before Foundation can round integer input.
package enum TrainerJSONNumericInput {
    /// User-editable numbers must satisfy the same integer precision policy
    /// when submitted again, including integers beyond decimal formatter limits.
    package static func numberText(_ value: Double) -> String {
        if value == 0, value.sign == .minus { return "-0" }
        if let integer = TrainerJSON.exactIntegerDecimal(value) { return integer }
        return String(value)
    }

    /// Count fields deliberately accept plain decimals, not exponent input.
    /// Expand the canonical round-trip spelling without changing any digits.
    package static func plainNumberText(_ value: Double) -> String {
        let text = numberText(value)
        let parts = text.split(separator: "e")
        guard parts.count == 2, let exponent = Int(parts[1]) else { return text }
        let sign = parts[0].hasPrefix("-") ? "-" : ""
        let mantissa = parts[0].dropFirst(sign.count)
        let wholeDigits = mantissa.prefix { $0 != "." }.count
        let digits = mantissa.filter { $0 != "." }
        let point = wholeDigits + exponent
        if point <= 0 {
            return sign + "0." + String(repeating: "0", count: -point) + digits
        }
        if point >= digits.count {
            return sign + digits + String(repeating: "0", count: point - digits.count)
        }
        return sign + String(digits.prefix(point)) + "." + String(digits.dropFirst(point))
    }

    /// Writes the finite JSON values produced by typed Save owners without
    /// decimal reparsing or rounding the numbers in editable prefills.
    package static func jsonText(from object: Any) -> String {
        func string(_ value: String) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), encoding: .utf8)!
        }
        func write(_ value: Any, depth: Int) -> String {
            if let text = value as? String { return string(text) }
            if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
                let type = String(cString: number.objCType)
                return type == "f" || type == "d" ? numberText(number.doubleValue) : number.stringValue
            }
            if value is NSNull { return "null" }
            let indent = String(repeating: "  ", count: depth)
            let childIndent = indent + "  "
            if let items = value as? [Any] {
                if items.isEmpty { return "[]" }
                return "[\n" + items.map { childIndent + write($0, depth: depth + 1) }.joined(separator: ",\n") + "\n" + indent + "]"
            }
            if let fields = value as? [String: Any] {
                if fields.isEmpty { return "{}" }
                return "{\n" + fields.keys.sorted().map {
                    childIndent + string($0) + " : " + write(fields[$0]!, depth: depth + 1)
                }.joined(separator: ",\n") + "\n" + indent + "}"
            }
            preconditionFailure("Unsupported typed JSON value")
        }
        return write(object, depth: 0)
    }

    package static func number(_ text: String, allowsInfinity: Bool = false) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowsInfinity {
            if ["inf", "+inf"].contains(text.lowercased()) { return .infinity }
            if text.lowercased() == "-inf" { return -.infinity }
        }
        guard text.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"#,
                         options: .regularExpression) != nil,
              let value = Double(text), value.isFinite else { return nil }
        let mantissa = text.lowercased().split(separator: "e")[0]
        if value == 0, mantissa.utf8.contains(where: { (49...57).contains($0) }) { return nil }
        if let integer = integralDecimal(text) {
            guard integer == TrainerJSON.exactIntegerDecimal(value) else { return nil }
        }
        return value
    }

    /// Validates every numeric token, including nested typed table keys/values.
    package static func jsonObject(from text: String) -> Any? {
        try? TrainerJSON.object(with: Data(text.utf8)) { token in
            guard let value = number(token) else { return nil }
            // Preserve structural integers such as table sizes, while
            // leaving explicit floats and the signed zero token as IEEE values.
            if token != "-0" {
                if let integer = Int64(token) { return NSNumber(value: integer) }
                if let integer = UInt64(token) { return NSNumber(value: integer) }
            }
            return NSNumber(value: value)
        }
    }

    /// Nil denotes a mathematically fractional decimal, which may use IEEE rounding.
    private static func integralDecimal(_ text: String) -> String? {
        var body = text.lowercased()
        let negative = body.first == "-"
        if body.first == "-" || body.first == "+" { body.removeFirst() }
        let parts = body.split(separator: "e", omittingEmptySubsequences: false)
        let mantissa = String(parts[0])
        let limit = text.utf8.count + 1024
        var exponent = 0
        if parts.count == 2 {
            var exponentText = parts[1]
            let minus = exponentText.first == "-"
            if exponentText.first == "-" || exponentText.first == "+" { exponentText = exponentText.dropFirst() }
            for digit in exponentText.utf8 {
                exponent = min(limit, exponent * 10 + Int(digit - 48))
            }
            if minus { exponent = -exponent }
        }
        let fractionCount = mantissa.firstIndex(of: ".").map { mantissa.distance(from: mantissa.index(after: $0), to: mantissa.endIndex) } ?? 0
        var digits = mantissa.filter { $0 != "." }
        while digits.first == "0" { digits.removeFirst() }
        if digits.isEmpty { return "0" }
        let scale = exponent - fractionCount
        if scale < 0 {
            let count = -scale
            guard count <= digits.count, digits.suffix(count).allSatisfy({ $0 == "0" }) else { return nil }
            digits.removeLast(count)
        } else {
            digits += String(repeating: "0", count: scale)
        }
        return negative ? "-" + digits : digits
    }
}

/// Workbench counts and non-percent scalar fields share the same width
/// folding, whitespace and exact numeric rules before checking caller bounds.
/// Keep JSON/save token parsing unchanged: only this user-input entry point
/// normalizes localized input.
package enum TrainerCountField {
    private static let posix = Locale(identifier: "en_US_POSIX")

    private static func normalized(_ text: String) -> String {
        text.folding(options: .widthInsensitive, locale: posix)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// For count editors whose contract requires an integer literal.
    package static func integer(_ input: String, bounds: ClosedRange<Int>) -> Int? {
        guard let value = Int(normalized(input)), bounds.contains(value) else { return nil }
        return value
    }

    /// Integer fields use the same literal grammar even when their existing
    /// wire contract is a Double. Conversion must preserve the exact count.
    /// Non-integer fields allow a decimal separator, but never grouping,
    /// exponent notation, nonfinite values or silent rounding.
    package static func number(_ input: String, bounds: ClosedRange<Double>, whole: Bool,
                               locale: Locale = .current) -> Double? {
        var raw = normalized(input)
        if whole {
            guard let count = Int(raw), let value = Double(exactly: count),
                  bounds.contains(value) else { return nil }
            return value
        }
        if raw.contains(",") {
            guard locale.decimalSeparator == ",", !raw.contains("."),
                  raw.split(separator: ",", omittingEmptySubsequences: false).count == 2 else { return nil }
            raw = raw.replacingOccurrences(of: ",", with: ".")
        }
        guard !raw.contains("e"), !raw.contains("E"),
              let value = TrainerJSONNumericInput.number(raw), bounds.contains(value) else { return nil }
        // Foundation Decimal may truncate input beyond 38 significant digits.
        let digits = raw.filter(\.isNumber).drop(while: { $0 == "0" })
        guard digits.dropLast(digits.reversed().prefix(while: { $0 == "0" }).count).count <= 38,
              let entered = Decimal(string: raw, locale: posix),
              let encoded = Decimal(string: String(value), locale: posix), entered == encoded else { return nil }
        return value
    }

    /// Portable feedback descriptor. The native presentation layer resolves
    /// it using the shared Host localization table; standalone Save numeric
    /// validation does not depend on Core's RPC/presentation token type.
    package struct RangeFeedback: Equatable {
        package let key: String
        package let arguments: [String]
    }

    package static func rangeFeedback(_ bounds: ClosedRange<Int>) -> RangeFeedback {
        .init(key: "host.count.range", arguments: [String(bounds.lowerBound), String(bounds.upperBound)])
    }

    package static func rangeFeedback(_ bounds: ClosedRange<Double>, whole: Bool) -> RangeFeedback {
        .init(key: whole ? "host.count.range" : "host.number.range", arguments: [
            TrainerJSONNumericInput.numberText(bounds.lowerBound), TrainerJSONNumericInput.numberText(bounds.upperBound),
        ])
    }

    package static func secondsFeedback(maximum: Int) -> RangeFeedback {
        .init(key: "host.clock.range", arguments: [String(maximum)])
    }

    /// The seconds editor also accepts its displayed minutes:seconds form.
    package static func seconds(_ input: String, maximum: Int) -> Int? {
        guard maximum >= 0 else { return nil }
        let raw = normalized(input)
        if !raw.contains(":") { return integer(raw, bounds: 0...maximum) }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = integer(String(parts[0]), bounds: 0...(maximum / 60)),
              let seconds = integer(String(parts[1]), bounds: 0...59),
              seconds <= maximum - minutes * 60 else { return nil }
        return minutes * 60 + seconds
    }
}
