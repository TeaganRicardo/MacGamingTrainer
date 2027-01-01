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

    /// A reading for people: every whole digit, and at most six significant
    /// digits. Six is what single precision always holds, so what a game's own
    /// arithmetic leaves behind (184.99997 for 185) never shows. Display only:
    /// edits, limits and comparisons use the exact text.
    package static func readingText(_ exact: String) -> String {
        let sign = exact.hasPrefix("-") ? "-" : ""
        let parts = exact.dropFirst(sign.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return exact }
        let whole = parts[0].drop { $0 == "0" }, fraction = parts[1]
        let places = whole.isEmpty ? fraction.prefix { $0 == "0" }.count + 6 : max(0, 6 - whole.count)
        guard fraction.count > places else { return exact }
        var digits = [0] + (whole + fraction.prefix(places)).utf8.map { Int($0) - 48 }
        if fraction.utf8.dropFirst(places).first! >= 53 {
            var index = digits.count - 1
            while digits[index] == 9 { digits[index] = 0; index -= 1 }
            digits[index] += 1
        }
        let text = digits.map(String.init).joined()
        let head = text.dropLast(places).drop { $0 == "0" }, tail = text.suffix(places)
        let kept = tail.dropLast(tail.reversed().prefix { $0 == "0" }.count)
        return sign + (head.isEmpty ? "0" : head) + (kept.isEmpty ? "" : "." + kept)
    }

    /// Writes the finite JSON values produced by typed Save owners without
    /// decimal reparsing or rounding the numbers in editable prefills.
    package static func jsonText(from object: Any, preserveRealKind: Bool = false) -> String {
        func string(_ value: String) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), encoding: .utf8)!
        }
        func write(_ value: Any, depth: Int) -> String {
            if let text = value as? String { return string(text) }
            if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
                let type = String(cString: number.objCType)
                guard type == "f" || type == "d" else { return number.stringValue }
                let text = numberText(number.doubleValue)
                if preserveRealKind && !text.contains(".") && !text.contains("e") && !text.contains("E") { return text + ".0" }
                return text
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
                         options: .regularExpression) != nil else { return nil }
        return TrainerJSON.authoredNumber(text)
    }

    /// Validates every numeric token, including nested typed table keys/values.
    package static func jsonObject(from text: String) -> Any? {
        try? TrainerJSON.authored(with: Data(text.utf8))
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
