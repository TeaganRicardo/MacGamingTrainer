import Foundation

/// Exact decimal arithmetic for declaration validation and stable source output.
/// Digits retain the declaration's display scale after the Python-compatible
/// number spelling. Foundation Decimal is only the type consumed by the Host.
struct ExactNumericDecimal: Comparable {
    private let sign: Int
    private let digits: [UInt8] // coefficient in base 10, most significant first; no leading zeroes
    private let exponent: Int

    private init(sign: Int, digits: [UInt8], exponent: Int) {
        let digits = Self.trim(digits)
        self.sign = digits.isEmpty ? 0 : sign
        self.digits = digits
        self.exponent = exponent
    }

    init(_ text: String) throws {
        var spelling = text.lowercased()[...]
        let sign = spelling.first == "-" ? -1 : 1
        if spelling.first == "-" || spelling.first == "+" { spelling = spelling.dropFirst() }
        let parts = spelling.split(separator: "e", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else {
            throw GenerationError("Invalid decimal: \(text)")
        }
        let e = parts.count == 2 ? Int(parts[1]) : 0
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard let e, (1...2).contains(mantissa.count) else {
            throw GenerationError("Invalid decimal: \(text)")
        }
        let coefficient = mantissa.joined().utf8
        guard !coefficient.isEmpty, coefficient.allSatisfy({ (48...57).contains($0) }) else {
            throw GenerationError("Invalid decimal: \(text)")
        }
        self.init(sign: sign, digits: coefficient.map { $0 - 48 }, exponent: e - (mantissa.count == 2 ? mantissa[1].count : 0))
    }

    static let zero = Self(sign: 0, digits: [], exponent: 0)
    static let hundred = Self(sign: 1, digits: [1, 0, 0], exponent: 0)

    /// Multiplication by 100 keeps the original exponent, matching Decimal
    /// projection: 0.0125 becomes 1.2500, not 1.25.
    var scaledFactor: Self {
        Self(sign: sign, digits: digits + [0, 0], exponent: exponent)
    }

    var hasHostPrecision: Bool {
        if sign == 0 { return true }
        let trailing = digits.reversed().prefix(while: { $0 == 0 }).count
        let normalizedLength = digits.count - trailing
        let normalizedExponent = exponent + trailing
        return normalizedLength <= 38 && normalizedExponent >= -128 && normalizedExponent <= 165 - normalizedLength
    }

    var swiftLiteral: String {
        if sign == 0 { return "0" }
        let decimal = String(decoding: digits.map { $0 + 48 }, as: UTF8.self)
        let intPart: String
        let fraction: String
        if exponent >= 0 {
            intPart = decimal + String(repeating: "0", count: exponent)
            fraction = ""
        } else if -exponent >= decimal.count {
            intPart = "0"
            fraction = String(repeating: "0", count: -exponent - decimal.count) + decimal
        } else {
            intPart = String(decimal.prefix(decimal.count + exponent))
            fraction = String(decimal.suffix(-exponent))
        }
        let signed = (sign < 0 ? "-" : "") + intPart
        if fraction.allSatisfy({ $0 == "0" }), let integer = Int64(signed) { return String(integer) }
        let fixed = signed + (fraction.isEmpty ? "" : "." + fraction)
        return "Decimal(string: \(quote(fixed)), locale: Locale(identifier: \"en_US_POSIX\"))!"
    }

    func isOnGrid(start: Self, step: Self) -> Bool {
        guard self >= start, step > .zero else { return false }
        let common = min(exponent, start.exponent, step.exponent)
        let left = magnitude(at: common), right = start.magnitude(at: common)
        let distance: [UInt8]
        if sign < 0 { distance = Self.subtract(right, left) }
        else if start.sign < 0 { distance = Self.add(left, right) }
        else { distance = Self.subtract(left, right) }
        let divisor = step.magnitude(at: common)
        var remainder: [UInt8] = []
        for digit in distance {
            if !remainder.isEmpty || digit != 0 { remainder.append(digit) }
            while Self.compare(remainder, divisor) >= 0 {
                remainder = Self.subtract(remainder, divisor)
            }
        }
        return remainder.isEmpty
    }

    static func == (lhs: Self, rhs: Self) -> Bool { relation(lhs, rhs) == 0 }
    static func < (lhs: Self, rhs: Self) -> Bool { relation(lhs, rhs) < 0 }

    private static func relation(_ lhs: Self, _ rhs: Self) -> Int {
        if lhs.sign != rhs.sign { return lhs.sign < rhs.sign ? -1 : 1 }
        if lhs.sign == 0 { return 0 }
        let e = min(lhs.exponent, rhs.exponent)
        return lhs.sign * compare(lhs.magnitude(at: e), rhs.magnitude(at: e))
    }

    private func magnitude(at common: Int) -> [UInt8] {
        digits.isEmpty ? [] : digits + Array(repeating: 0, count: exponent - common)
    }

    private static func trim(_ digits: [UInt8]) -> [UInt8] { Array(digits.drop(while: { $0 == 0 })) }

    private static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        for (x, y) in zip(a, b) where x != y { return x < y ? -1 : 1 }
        return 0
    }

    private static func add(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], carry = 0
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? Int(a[a.count - i - 1]) : 0
            let y = i < b.count ? Int(b[b.count - i - 1]) : 0
            let total = x + y + carry
            out.append(UInt8(total % 10))
            carry = total / 10
        }
        if carry > 0 { out.append(UInt8(carry)) }
        return Array(out.reversed())
    }

    private static func subtract(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], borrow = 0
        for i in 0..<a.count {
            let x = Int(a[a.count - i - 1])
            let y = i < b.count ? Int(b[b.count - i - 1]) : 0
            let diff = x - y - borrow
            borrow = diff < 0 ? 1 : 0
            out.append(UInt8(diff + borrow * 10))
        }
        return trim(Array(out.reversed()))
    }
}
