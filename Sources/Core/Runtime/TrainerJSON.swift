import Foundation

/// The operator output boundary never asks Foundation to localize a system error.
package enum BackendDiagnostic {
    private static let fixedMessageKey = "MacGamingTrainer.FixedDiagnostic"

    package static func fixedError(_ message: String, domain: String, code: Int) -> NSError {
        NSError(domain: domain, code: code, userInfo: [
            NSLocalizedDescriptionKey: message,
            fixedMessageKey: message,
        ])
    }

    package static func detail(for error: Error) -> String {
        let error = error as NSError
        return error.userInfo[fixedMessageKey] as? String ?? "\(error.domain) (code \(error.code))"
    }
}

/// Foundation validates JSON structure and strings while numeric tokens retain
/// their integer identity or directly decoded IEEE value.
package enum TrainerJSON {
    package static func object(with data: Data) throws -> Any {
        try object(with: data, number: wireNumber)
    }

    // Foundation's object parser and JSONDecoder can choose different
    // members when a key occurs twice. Replies are interpreted by both.
    package static func receipt(with data: Data) throws -> Any {
        try object(with: data, uniqueKeys: true, number: wireNumber)
    }

    /// Request parity with Python: an integer -0 is 0, whereas floating
    /// signed zero in Host observations must retain its sign.
    package static func request(with data: Data) throws -> Any {
        try object(with: data, rejectTrailingCommas: true) { token in
            token == "-0" ? NSNumber(value: 0) : wireNumber(token)
        }
    }

    /// Request-only witness for integer spellings that cannot use Int64 or
    /// UInt64. The save codec still owns whether its Lua Double may represent
    /// that integer; unrelated commands see the original finite Double.
    package struct WideIntegerLiteral {
        package let text: String
        package let rounded: Double
    }

    package static func requestPreservingWideNumbers(with data: Data) throws -> Any {
        try materialize(data, rejectTrailingCommas: true, uniqueKeys: false, numberRange: nil) { token in
            if token == "-0" { return NSNumber(value: 0) }
            if let value = Int64(token) { return NSNumber(value: value) }
            if let value = UInt64(token) { return NSNumber(value: value) }
            guard let rounded = Double(token), rounded.isFinite else { return nil }
            if token.contains(where: { ".eE".contains($0) }) { return NSNumber(value: rounded) }
            return WideIntegerLiteral(text: token, rounded: rounded)
        }
    }

    package static func object(with data: Data, rejectTrailingCommas: Bool = false,
                       numberRange: ((Range<Int>) -> Void)? = nil, uniqueKeys: Bool = false,
                       number: (String) -> NSNumber?) throws -> Any {
        try materialize(data, rejectTrailingCommas: rejectTrailingCommas, uniqueKeys: uniqueKeys,
                        numberRange: numberRange) { number($0) }
    }

    private static func materialize(_ data: Data, rejectTrailingCommas: Bool, uniqueKeys: Bool,
                                    numberRange: ((Range<Int>) -> Void)?,
                                    number: (String) -> Any?) throws -> Any {
        var numbers = [Any]()
        let rewritten = try rewriteNumbers(data, rejectTrailingCommas: rejectTrailingCommas, uniqueKeys: uniqueKeys) { token, range in
            guard let value = number(token) else {
                throw BackendDiagnostic.fixedError("Invalid JSON number.", domain: NSCocoaErrorDomain, code: 3840)
            }
            let slot = numbers.count
            numberRange?(range)
            numbers.append(value)
            return slot
        }
        let object = try JSONSerialization.jsonObject(with: rewritten, options: [.fragmentsAllowed])
        // A legal save can nest 250 tables (about 500 JSON containers).
        // Keep one frame per open container off the Host read queue's stack.
        struct Frame {
            let keys: [String]?
            var values: [Any]
            var index = 0
        }
        var parents = [Frame]()
        var value = object
        while true {
            if let text = value as? String {
                value = String(decoding: text.utf8.dropFirst(2), as: UTF8.self)
            } else if let items = value as? [Any], !items.isEmpty {
                parents.append(Frame(keys: nil, values: items))
                value = items[0]
                continue
            } else if let fields = value as? [String: Any], !fields.isEmpty {
                if let index = fields["n"] as? String {
                    value = numbers[Int(index)!]
                } else {
                    let keys = fields.keys.map { String(decoding: $0.utf8.dropFirst(2), as: UTF8.self) }
                    let items = Array(fields.values)
                    parents.append(Frame(keys: keys, values: items))
                    value = items[0]
                    continue
                }
            }
            while true {
                guard let last = parents.indices.last else { return value }
                let i = parents[last].index
                parents[last].values[i] = value
                if i + 1 < parents[last].values.count {
                    parents[last].index += 1
                    value = parents[last].values[i + 1]
                    break
                }
                let frame = parents.removeLast()
                if let keys = frame.keys { value = Dictionary(uniqueKeysWithValues: zip(keys, frame.values)) }
                else { value = frame.values }
            }
        }
    }

    /// Expose exact token spelling to a typed decoder without constructing a
    /// Foundation JSON object. The decoder independently checks the structure.
    package static func numberTokens(with data: Data, rejectTrailingCommas: Bool) throws -> [String] {
        var tokens = [String]()
        _ = try rewriteNumbers(data, rejectTrailingCommas: rejectTrailingCommas, uniqueKeys: true) { token, _ in
            let slot = tokens.count
            tokens.append(token)
            return slot
        }
        return tokens
    }

    private static func rewriteNumbers(_ data: Data, rejectTrailingCommas: Bool, uniqueKeys: Bool,
                                       indexNumber: (String, Range<Int>) throws -> Int) throws -> Data {
        let bytes = Array(data)
        var result: [UInt8] = []
        var index = 0
        var inString = false
        var stringStart = 0
        var keyHasEscape = false
        var scopes = [Set<String>?]()
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                result.append(byte)
                index += 1
                if byte == 92, index < bytes.count {
                    result.append(bytes[index]); index += 1
                    keyHasEscape = true
                } else if byte == 34 {
                    inString = false
                    if uniqueKeys, let scope = scopes.indices.last, scopes[scope] != nil {
                        var next = index
                        while next < bytes.count && [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                        if next < bytes.count, bytes[next] == 58 {
                            let key = keyHasEscape
                                ? try JSONDecoder().decode(String.self, from: Data(bytes[stringStart..<index]))
                                : String(decoding: bytes[(stringStart + 1)..<(index - 1)], as: UTF8.self)
                            guard scopes[scope]?.insert(key).inserted == true else {
                                throw BackendDiagnostic.fixedError("Duplicate key in backend receipt.",
                                                                   domain: NSCocoaErrorDomain, code: 3840)
                            }
                        }
                    }
                }
            } else if byte == 34 {
                // Every original string/key gets a prefix, so the unprefixed
                // numeric witness key cannot collide with user content.
                stringStart = index; keyHasEscape = false
                inString = true; result.append(contentsOf: [34, 115, 58]); index += 1
            } else if byte == 45 || (48...57).contains(byte) {
                let start = index
                while index < bytes.count {
                    let byte = bytes[index]
                    guard [UInt8(45), 43, 46, 69, 101].contains(byte) || (48...57).contains(byte) else { break }
                    index += 1
                }
                let token = String(decoding: bytes[start..<index], as: UTF8.self)
                guard token.range(of: #"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#,
                                  options: .regularExpression) != nil else {
                    throw BackendDiagnostic.fixedError("Invalid JSON number.", domain: NSCocoaErrorDomain, code: 3840)
                }
                let slot = try indexNumber(token, start..<index)
                result.append(contentsOf: "{\"n\":\"\(slot)\"}".utf8)
            } else {
                if uniqueKeys {
                    switch byte {
                    case 123: scopes.append([])  // object
                    case 91: scopes.append(nil)  // array
                    case 125, 93: _ = scopes.popLast()
                    default: break
                    }
                }
                // Foundation accepts trailing commas. Reject them before a
                // malformed mutation reaches dispatch, never inside a string.
                if rejectTrailingCommas && byte == 44 {
                    var next = index + 1
                    while next < bytes.count && [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                    if next < bytes.count && (bytes[next] == 93 || bytes[next] == 125) {
                        throw BackendDiagnostic.fixedError("Trailing comma in JSON request.", domain: NSCocoaErrorDomain, code: 3840)
                    }
                }
                result.append(byte); index += 1
            }
        }
        return Data(result)
    }

    /// Builds the integer from IEEE bits; decimal formatters can round large
    /// integers even when asked for zero fractional digits.
    package static func exactIntegerDecimal(_ value: Double) -> String? {
        if value == 0 { return "0" }
        let bits = value.bitPattern
        let exponentBits = Int((bits >> 52) & 0x7ff)
        guard exponentBits != 0 else { return nil }
        var significand = (bits & 0x000f_ffff_ffff_ffff) | (UInt64(1) << 52)
        let exponent = exponentBits - 1023 - 52
        if exponent < 0 {
            let shift = -exponent
            guard shift <= 52 else { return nil }
            let divisor = UInt64(1) << shift
            guard significand % divisor == 0 else { return nil }
            significand /= divisor
        }
        // At most 971 doublings and 309 decimal digits for a finite Double.
        var digits = String(significand).utf8.reversed().map { $0 - 48 }
        for _ in 0..<max(0, exponent) {
            var carry: UInt8 = 0
            for index in digits.indices {
                let next = digits[index] * 2 + carry
                digits[index] = next % 10
                carry = next / 10
            }
            if carry != 0 { digits.append(carry) }
        }
        let decimal = String(bytes: digits.reversed().map { $0 + 48 }, encoding: .utf8)!
        return value.sign == .minus ? "-" + decimal : decimal
    }

    private static func wireNumber(_ token: String) -> NSNumber? {
        if token == "-0" { return NSNumber(value: -0.0) }
        if let value = Int64(token) { return NSNumber(value: value) }
        if let value = UInt64(token) { return NSNumber(value: value) }
        guard let value = Double(token), value.isFinite else { return nil }
        return NSNumber(value: value)
    }
}
