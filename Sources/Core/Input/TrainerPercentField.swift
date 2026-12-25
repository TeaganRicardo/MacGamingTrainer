import CoreFoundation
import Foundation

/// A structured percent editor declares its storage unit; it never guesses from magnitude.
/// Bounds and steps are expressed in displayed percentage points, not legacy factors.
package struct TrainerPercentField: Sendable {
    package enum Meaning: Sendable { case relativeScale, cappedScale, coefficientOverride, absoluteProbability, addedPoints }
    package enum Unit: Sendable { case factor, percentage }
    package enum InputError: Error, Equatable {
        case invalid, outsideRange, invalidStep, legacyFactor(percent: String)
    }

    /// Generated fields carry their own identity through to the rendering site.
    package struct Binding: Sendable {
        package let valueID: String
        package let toggleID: String?

        package init(valueID: String, toggleID: String? = nil) {
            self.valueID = valueID
            self.toggleID = toggleID
        }
    }

    package let binding: Binding?
    package let meaning: Meaning
    package let unit: Unit
    package let bounds: ClosedRange<Decimal>
    package let step: Decimal?
    package let basis: String
    package let reset: Decimal?

    package init(_ meaning: Meaning, encodedAs unit: Unit, basis: String,
                 percent bounds: ClosedRange<Decimal>, step: Decimal? = nil, reset: Decimal? = nil,
                 binding: Binding? = nil) {
        self.binding = binding
        self.meaning = meaning
        self.unit = unit
        self.basis = basis
        self.bounds = bounds
        self.step = step
        self.reset = reset
    }

    package func speedShortcutTarget(_ value: Double, decreasing: Bool) -> Double {
        offset(value, by: decreasing ? -10 : 10)
    }

    package static let gameSpeed = Self(.relativeScale, encodedAs: .factor, basis: "normal game time",
                                        percent: 0...1000, reset: 100)
    package static let wholeGameSpeed = Self(.relativeScale, encodedAs: .factor, basis: "normal game time",
                                              percent: 25...300, step: 1, reset: 100)

    private static let posix = Locale(identifier: "en_US_POSIX")
    private static func decimalText(_ value: Decimal) -> String {
        var number = value
        return NSDecimalString(&number, posix)
    }

    /// Format from the shortest round-trippable storage value; never feed compact display text back into a write.
    package func editable(_ encoded: Double) -> String {
        guard encoded.isFinite, let decimal = Decimal(string: String(encoded), locale: Self.posix) else { return "" }
        return Self.decimalText(unit == .factor ? decimal * 100 : decimal)
    }

    package func display(_ encoded: Double) -> String {
        let raw = editable(encoded)
        return raw.isEmpty ? "—" : raw + (meaning == .addedPoints ? " pp" : "%")
    }

    package var encodedBounds: ClosedRange<Double> {
        let lower = Double(Self.decimalText(unit == .factor ? bounds.lowerBound / 100 : bounds.lowerBound))!
        let upper = Double(Self.decimalText(unit == .factor ? bounds.upperBound / 100 : bounds.upperBound))!
        return lower...upper
    }

    /// An explicit numeric factor from a backend receipt. A missing value
    /// never becomes neutral, and Foundation's Boolean bridge is not numeric.
    package func receiptFactor(_ raw: Any?) -> Double? {
        guard unit == .factor, let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let factor = number.doubleValue
        guard factor.isFinite, encodedBounds.contains(factor) else { return nil }
        return factor
    }

    /// Shortcut offsets are percentage points, not a snap to the nearest slider detent.
    package func offset(_ encoded: Double, by points: Int) -> Double {
        guard let current = Decimal(string: editable(encoded), locale: Self.posix) else { return encoded }
        let next = min(bounds.upperBound, max(bounds.lowerBound, current + Decimal(points)))
        return Double(Self.decimalText(unit == .factor ? next / 100 : next)) ?? encoded
    }

    private func decimal(_ input: String, locale: Locale) -> Decimal? {
        var raw = input
        if raw.contains(",") {
            guard locale.decimalSeparator == ",", !raw.contains("."),
                  !raw.contains(where: { $0.isWhitespace }),
                  raw.split(separator: ",", omittingEmptySubsequences: false).count == 2 else { return nil }
            raw = raw.replacingOccurrences(of: ",", with: ".")
        }
        guard raw.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#,
                        options: .regularExpression) != nil else { return nil }
        // Foundation Decimal may silently truncate beyond its precision.
        let digits = raw.filter(\.isNumber).drop(while: { $0 == "0" })
        guard digits.dropLast(digits.reversed().prefix(while: { $0 == "0" }).count).count <= 38,
              let value = Decimal(string: raw, locale: Self.posix), !value.isNaN,
              value != 0 || digits.isEmpty else { return nil }
        return value
    }

    package func parse(_ input: String, locale: Locale = .current) throws -> Double {
        var raw = input.folding(options: .widthInsensitive, locale: Self.posix)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = raw.last, "×xX".contains(last) {
            raw.removeLast()
            guard let factor = decimal(raw.trimmingCharacters(in: .whitespaces), locale: locale) else {
                throw InputError.invalid
            }
            throw InputError.legacyFactor(percent: Self.decimalText(factor * 100))
        }
        if raw.last == "%" { raw.removeLast(); raw = raw.trimmingCharacters(in: .whitespaces) }
        let value: Decimal
        if raw.isEmpty, input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let reset {
            value = reset
        } else {
            guard let parsed = decimal(raw, locale: locale) else { throw InputError.invalid }
            value = parsed
        }
        guard meaning != .absoluteProbability || (0...100).contains(value) else { throw InputError.outsideRange }
        guard bounds.contains(value) else { throw InputError.outsideRange }
        if let step {
            guard step > 0 else { throw InputError.invalidStep }
            var ticks = (value - bounds.lowerBound) / step
            var integral = Decimal()
            NSDecimalRound(&integral, &ticks, 0, .plain)
            guard ticks == integral else { throw InputError.invalidStep }
        }
        let encoded = unit == .factor ? value / 100 : value
        guard let result = Double(Self.decimalText(encoded)), result.isFinite else { throw InputError.invalid }
        guard Decimal(string: editable(result), locale: Self.posix) == value else { throw InputError.invalid }
        return result
    }
}
