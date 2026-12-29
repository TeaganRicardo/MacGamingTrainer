import CoreFoundation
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

    /// Decode a worker receipt with Codable. Keep numeric spellings in the
    /// existing tokenizer so 64-bit integers and signed zero reach the same
    /// Foundation values at the module compatibility boundary.
    static func receipt(with data: Data) throws -> Receipt? {
        var numbers: [ReceiptNumber] = []
        let indexed = try rewriteNumbers(data, rejectTrailingCommas: false, uniqueKeys: true,
                                         mode: .bareIndices) { token, _ in
            guard let number = ReceiptNumber(token) else {
                throw BackendDiagnostic.fixedError("Invalid JSON number.", domain: NSCocoaErrorDomain, code: 3840)
            }
            let ordinal = numbers.count
            numbers.append(number)
            return ordinal
        }
        let tree = try JSONDecoder().decode(Receipt.Tree.self, from: indexed)
        guard case .object(let root) = tree.nodes[0] else { return nil }
        return Receipt(root: root, tree: tree, numbers: numbers)
    }

    struct Receipt: Sendable {
        fileprivate let root: [String: Int]
        fileprivate let tree: Tree
        fileprivate let numbers: [ReceiptNumber]

        var id: String? { string("id") }
        var type: String? { string("type") }

        private func string(_ key: String) -> String? {
            guard let slot = root[key], case .string(let value) = tree.nodes[slot] else { return nil }
            return value
        }

        // Existing game models still consume these open data bags. Project
        // only after decoding, without re-parsing or re-encoding their values.
        func object(_ key: String) -> [String: Any]? {
            guard let slot = root[key], case .object(let fields) = tree.nodes[slot] else { return nil }
            return fields.mapValues(materialize)
        }

        /// Inspect a receipt member without materializing its opaque values.
        func hasMember(_ member: String, in object: String) -> Bool {
            guard let slot = root[object], case .object(let fields) = tree.nodes[slot] else { return false }
            return fields[member] != nil
        }

        var legacyObject: [String: Any] { root.mapValues(materialize) }

        fileprivate struct Tree: Decodable, Sendable {
            enum Node: Sendable {
                case null, bool(Bool), string(String), number(Int)
                case object([String: Int]), array([Int])
            }

            private struct Key: CodingKey {
                let stringValue: String
                let intValue: Int? = nil
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { return nil }
            }

            let nodes: [Node]

            init(from decoder: Decoder) throws {
                var nodes: [Node] = [.null]
                var pending = [(decoder, 0)]
                func append(_ child: Decoder) -> Int {
                    let slot = nodes.count
                    nodes.append(.null)
                    pending.append((child, slot))
                    return slot
                }
                // Deep Save Editor payloads already support approximately
                // 500 nested JSON containers. Do not recurse on the read queue.
                while let (child, slot) = pending.popLast() {
                    if let fields = try? child.container(keyedBy: Key.self) {
                        var members: [String: Int] = [:]
                        for key in fields.allKeys {
                            members[key.stringValue] = append(try fields.superDecoder(forKey: key))
                        }
                        nodes[slot] = .object(members)
                    } else if var items = try? child.unkeyedContainer() {
                        var elements: [Int] = []
                        while !items.isAtEnd { elements.append(append(try items.superDecoder())) }
                        nodes[slot] = .array(elements)
                    } else {
                        let scalar = try child.singleValueContainer()
                        if scalar.decodeNil() { nodes[slot] = .null }
                        else if let ordinal = try? scalar.decode(Int.self) { nodes[slot] = .number(ordinal) }
                        else if let flag = try? scalar.decode(Bool.self) { nodes[slot] = .bool(flag) }
                        else { nodes[slot] = .string(try scalar.decode(String.self)) }
                    }
                }
                self.nodes = nodes
            }
        }

        private func materialize(_ first: Int) -> Any {
            struct Frame {
                let keys: [String]?
                let children: [Int]
                var values: [Any] = []
            }

            var frames: [Frame] = []
            var next = first
            while true {
                var value: Any
                switch tree.nodes[next] {
                case .null: value = NSNull()
                case .bool(let flag): value = NSNumber(value: flag)
                case .string(let text): value = text
                case .number(let slot): value = numbers[slot].foundation
                case .array(let children):
                    if let child = children.first {
                        frames.append(Frame(keys: nil, children: children))
                        next = child
                        continue
                    }
                    value = [Any]()
                case .object(let fields):
                    if !fields.isEmpty {
                        let pairs = Array(fields)
                        let children = pairs.map(\.value)
                        frames.append(Frame(keys: pairs.map(\.key), children: children))
                        next = children[0]
                        continue
                    }
                    value = [String: Any]()
                }
                while true {
                    guard let last = frames.indices.last else { return value }
                    frames[last].values.append(value)
                    let count = frames[last].values.count
                    if count < frames[last].children.count {
                        next = frames[last].children[count]
                        break
                    }
                    let frame = frames.removeLast()
                    if let keys = frame.keys {
                        value = Dictionary(uniqueKeysWithValues: zip(keys, frame.values))
                    } else {
                        value = frame.values
                    }
                }
            }
        }
    }

    /// An integer -0 is 0, whereas floating
    /// signed zero in Host observations must retain its sign.
    package static func request(with data: Data) throws -> Any {
        try object(with: data, rejectTrailingCommas: true) { token in
            token == "-0" ? NSNumber(value: 0) : wireNumber(token)
        }
    }

    /// JSON a person typed. A number that would be stored differently from how
    /// it is written is refused, including nested typed table keys and values.
    package static func authored(with data: Data, rejectTrailingCommas: Bool = false,
                                 uniqueKeys: Bool = false) throws -> Any {
        try object(with: data, rejectTrailingCommas: rejectTrailingCommas, uniqueKeys: uniqueKeys) { token in
            guard let value = authoredNumber(token) else { return nil }
            // Preserve structural integers such as table sizes, while
            // leaving explicit floats and the signed zero token as IEEE values.
            if token != "-0" {
                if let integer = Int64(token) { return NSNumber(value: integer) }
                if let integer = UInt64(token) { return NSNumber(value: integer) }
            }
            return NSNumber(value: value)
        }
    }

    /// Fractions use IEEE rounding. An integer must be exact, and a nonzero
    /// number must not become zero or infinity.
    package static func authoredNumber(_ text: String) -> Double? {
        guard let value = Double(text), value.isFinite else { return nil }
        let mantissa = text.lowercased().split(separator: "e")[0]
        if value == 0, mantissa.utf8.contains(where: { (49...57).contains($0) }) { return nil }
        if let integer = integralDecimal(text) {
            guard integer == exactIntegerDecimal(value) else { return nil }
        }
        return value
    }

    package static func object(with data: Data, rejectTrailingCommas: Bool = false,
                       uniqueKeys: Bool = false, number: (String) -> NSNumber?) throws -> Any {
        try materialize(data, rejectTrailingCommas: rejectTrailingCommas, uniqueKeys: uniqueKeys) { number($0) }
    }

    private static func materialize(_ data: Data, rejectTrailingCommas: Bool, uniqueKeys: Bool,
                                    number: (String) -> NSNumber?) throws -> Any {
        var numbers = [NSNumber]()
        let rewritten = try rewriteNumbers(data, rejectTrailingCommas: rejectTrailingCommas, uniqueKeys: uniqueKeys) { token, _ in
            guard let value = number(token) else {
                throw BackendDiagnostic.fixedError("Invalid JSON number.", domain: NSCocoaErrorDomain, code: 3840)
            }
            let slot = numbers.count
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

    /// A structural index of JSON numeric tokens. Numeric values in this
    /// temporary document are token ordinals, not the original numbers.
    package struct NumberIndex: Decodable {
        package enum Node {
            case number(Int), object([String: Int]), array([Int]), scalar, bool(Bool), string(String)
        }

        package let nodes: [Node]

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        package init(from decoder: Decoder) throws { try self.init(decoder, orderedRequest: false) }

        fileprivate init(_ decoder: Decoder, orderedRequest: Bool) throws {
            // Deep save requests must also work on the bounded writer stack.
            // Decode each child through an iterative worklist, not recursively.
            var nodes: [Node] = [.scalar]
            var pending = [(decoder, 0)]
            func addNode(_ child: Decoder) -> Int {
                let slot = nodes.count
                nodes.append(.scalar)
                pending.append((child, slot))
                return slot
            }
            while let (current, slot) = pending.popLast() {
                let scalar = try current.singleValueContainer()
                if let ordinal = try? scalar.decode(Int.self) {
                    nodes[slot] = .number(ordinal)
                } else if let object = try? current.container(keyedBy: Key.self) {
                    let keys = object.allKeys
                    var children = [String: Int](minimumCapacity: keys.count)
                    if orderedRequest {
                        var members: [(order: Int, name: String, child: Int)] = []
                        members.reserveCapacity(keys.count)
                        for key in keys {
                            let spelling = key.stringValue.utf8
                            guard let colon = spelling.firstIndex(of: 58),
                                  let ordinal = Int(String(decoding: spelling[..<colon], as: UTF8.self)) else {
                                throw DecodingError.dataCorruptedError(forKey: key, in: object,
                                                                       debugDescription: "Missing request member ordinal.")
                            }
                            let name = String(decoding: spelling[spelling.index(after: colon)...], as: UTF8.self)
                            let child = addNode(try object.superDecoder(forKey: key))
                            // Decode discarded values too; malformed content is
                            // still invalid even when a later member wins.
                            members.append((ordinal, name, child))
                        }
                        for member in members.sorted(by: { $0.order < $1.order }) {
                            #if canImport(Darwin)
                            // Darwin JSONSerialization kept the first exact
                            // member; Corelibs kept the last. Give UTF-8 aliases
                            // of the same Swift String that same stable policy
                            // instead of Darwin's old dictionary-order tie.
                            if children[member.name] == nil { children[member.name] = member.child }
                            #else
                            children[member.name] = member.child
                            #endif
                        }
                    } else {
                        for key in keys { children[key.stringValue] = addNode(try object.superDecoder(forKey: key)) }
                    }
                    nodes[slot] = .object(children)
                } else if var array = try? current.unkeyedContainer() {
                    var children = [Int]()
                    while !array.isAtEnd { children.append(addNode(try array.superDecoder())) }
                    nodes[slot] = .array(children)
                } else if orderedRequest, !scalar.decodeNil() {
                    if let flag = try? scalar.decode(Bool.self) { nodes[slot] = .bool(flag) }
                    else { nodes[slot] = .string(try scalar.decode(String.self)) }
                }
            }
            self.nodes = nodes
        }
    }

    package static func indexEncodedNumbers(_ data: Data, uniqueKeys: Bool = false) throws -> (root: NumberIndex, ranges: [Range<Int>]) {
        var ranges = [Range<Int>]()
        let indexed = try rewriteNumbers(data, rejectTrailingCommas: true, uniqueKeys: uniqueKeys,
                                         mode: uniqueKeys ? .strictIndex : .bareIndices) { _, range in
            let slot = ranges.count
            ranges.append(range)
            return slot
        }
        return (try JSONDecoder().decode(NumberIndex.self, from: indexed), ranges)
    }

    /// Shared localization document reader for the Host, Worker and pack tools.
    /// A missing header denotes the original v1 table; an explicit header is
    /// exactly the integer token 1. Duplicate members cannot name two labels.
    package static func moduleStringEntries(_ data: Data) throws -> [String: String] {
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Only the literal version 1 is valid. Keep other numbers distinct
        // from strings without building a full number index for a text table.
        let checked = try rewriteNumbers(data, rejectTrailingCommas: true, uniqueKeys: true,
                                         mode: .strictIndex) { token, _ in token == "1" ? 1 : 0 }
        struct Table: Decodable {
            enum Key: String, CodingKey { case schemaVersion, entries }
            let entries: [String: String]

            init(from decoder: Decoder) throws {
                guard let fields = try? decoder.container(keyedBy: Key.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if fields.contains(.schemaVersion), (try? fields.decode(Int.self, forKey: .schemaVersion)) != 1 {
                    throw ModuleStringTableError.unsupportedVersion
                }
                entries = try fields.decode([String: String].self, forKey: .entries)
            }
        }
        return try JSONDecoder().decode(Table.self, from: checked).entries
    }

    package enum ModuleStringTableError: Error {
        case unsupportedVersion
    }

    package enum RequestNumber {
        case integer(Int64), unsigned(UInt64), real(Double)
        /// The digits of an integer beyond 64 bits. They still fit a finite Double.
        case wide(String)

        fileprivate init?(_ token: String) {
            if token == "-0" { self = .integer(0) }
            else if let value = Int64(token) { self = .integer(value) }
            else if let value = UInt64(token) { self = .unsigned(value) }
            else {
                guard let rounded = Double(token), rounded.isFinite else { return nil }
                if token.contains(where: { ".eE".contains($0) }) { self = .real(rounded) }
                else { self = .wide(token) }
            }
        }
    }

    private struct OrderedRequestIndex: Decodable {
        let index: NumberIndex
        init(from decoder: Decoder) throws { index = try NumberIndex(decoder, orderedRequest: true) }
    }

    package static func indexRequest(_ data: Data) throws -> (nodes: [NumberIndex.Node], numbers: [RequestNumber]) {
        var numbers = [RequestNumber]()
        let indexed = try rewriteNumbers(data, rejectTrailingCommas: true, uniqueKeys: false, mode: .request) { token, _ in
            guard let value = RequestNumber(token) else {
                throw BackendDiagnostic.fixedError("Invalid JSON number.", domain: NSCocoaErrorDomain, code: 3840)
            }
            let slot = numbers.count
            numbers.append(value)
            return slot
        }
        do {
            let request = try JSONDecoder().decode(OrderedRequestIndex.self, from: indexed)
            return (request.index.nodes, numbers)
        } catch {
            // Preserve the existing Worker diagnostic domain/code for a
            // malformed body; the decoder's presentation is not on the wire.
            throw NSError(domain: NSCocoaErrorDomain, code: 3840)
        }
    }

    private enum RewriteMode { case witness, bareIndices, strictIndex, request, scalarSpans }

    fileprivate static func scalarIndex(_ data: Data, onField: @escaping () -> Void,
                                        _ index: (String, Range<Int>) throws -> Int) throws -> Data {
        try rewriteNumbers(data, rejectTrailingCommas: true, uniqueKeys: false, mode: .scalarSpans,
                           fieldSeparator: onField, indexNumber: index)
    }

    /// Check JSON's ASCII number grammar without compiling a regex per token.
    /// Leave precision, overflow and the original spelling to the caller.
    fileprivate static func validNumberToken(_ token: String) -> Bool {
        var bytes = token.utf8.makeIterator()
        var current = bytes.next()
        func consume(_ character: Unicode.Scalar) -> Bool {
            guard current == UInt8(ascii: character) else { return false }
            current = bytes.next()
            return true
        }
        func digits() -> Bool {
            var found = false
            while let digit = current, (48...57).contains(digit) {
                found = true
                current = bytes.next()
            }
            return found
        }
        _ = consume("-")
        guard consume("0") || digits() else { return false }
        if consume("."), !digits() { return false }
        if consume("e") || consume("E") {
            _ = consume("+") || consume("-")
            guard digits() else { return false }
        }
        return current == nil
    }

    fileprivate static func wideIntegerToken(_ token: String) -> Bool {
        let digits = token.utf8.dropFirst(token.utf8.first == UInt8(ascii: "-") ? 1 : 0)
        return digits.count >= 19 && digits.first != UInt8(ascii: "0") && digits.allSatisfy { (48...57).contains($0) }
    }

    private static func rewriteNumbers(_ data: Data, rejectTrailingCommas: Bool, uniqueKeys: Bool,
                                       mode: RewriteMode = .witness,
                                       fieldSeparator: (() -> Void)? = nil,
                                       indexNumber: (String, Range<Int>) throws -> Int) throws -> Data {
        let bytes = Array(data)
        var result: [UInt8] = []
        var index = 0
        var inString = false
        var stringStart = 0
        var keyHasEscape = false
        var scopes = [Set<String>?]()
        var keyStates = [Bool?]()
        var keyOrdinal = 0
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
                                let detail = mode == .strictIndex ? "Duplicate JSON key '\(key)'." : "Duplicate key in backend receipt."
                                throw BackendDiagnostic.fixedError(detail, domain: NSCocoaErrorDomain, code: 3840)
                            }
                        }
                    }
                }
            } else if byte == 34 {
                stringStart = index; keyHasEscape = false
                inString = true; result.append(34)
                if mode == .witness {
                    // The unprefixed numeric witness key cannot collide with
                    // an original string/key in the Foundation bridge.
                    result.append(contentsOf: [115, 58])
                } else if mode == .request, let top = keyStates.indices.last, keyStates[top] == true {
                    // Distinguish repeated members before the decoder's
                    // dictionary chooses how to handle duplicate keys.
                    result.append(contentsOf: "\(keyOrdinal):".utf8)
                    keyOrdinal += 1
                    keyStates[top] = false
                }
                index += 1
            } else if mode == .scalarSpans && (byte == 73 || byte == 78) {
                throw LosslessJSONScalars.Failure.nonFinite
            } else if byte == 45 || (48...57).contains(byte) ||
                        (mode == .scalarSpans && [116, 102, 110].contains(byte)) {
                let start = index
                if mode == .scalarSpans {
                    // Index an entire literal; adjacency must stay invalid
                    // even when rewriting two ordinals could form a number.
                    while index < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
                } else {
                    while index < bytes.count {
                        let byte = bytes[index]
                        guard [UInt8(45), 43, 46, 69, 101].contains(byte) || (48...57).contains(byte) else { break }
                        index += 1
                    }
                }
                let token = String(decoding: bytes[start..<index], as: UTF8.self)
                if mode != .scalarSpans, !validNumberToken(token) {
                    throw BackendDiagnostic.fixedError("Invalid JSON number.", domain: NSCocoaErrorDomain, code: 3840)
                }
                let slot = try indexNumber(token, start..<index)
                if mode == .witness { result.append(contentsOf: "{\"n\":\"\(slot)\"}".utf8) }
                else { result.append(contentsOf: String(slot).utf8) }
            } else {
                if byte == 58 { fieldSeparator?() }
                if uniqueKeys {
                    switch byte {
                    case 123: scopes.append([])  // object
                    case 91: scopes.append(nil)  // array
                    case 125, 93: _ = scopes.popLast()
                    default: break
                    }
                }
                if mode == .request {
                    switch byte {
                    case 123: keyStates.append(true)  // object
                    case 91: keyStates.append(nil)    // array
                    case 125, 93: _ = keyStates.popLast()
                    case 44:
                        if let top = keyStates.indices.last, keyStates[top] != nil { keyStates[top] = true }
                    default: break
                    }
                }
                // Foundation accepts trailing commas. Reject them before a
                // malformed mutation reaches dispatch, never inside a string.
                if rejectTrailingCommas && byte == 44 {
                    var next = index + 1
                    while next < bytes.count && [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                    if next < bytes.count && (bytes[next] == 93 || bytes[next] == 125) {
                        let detail = mode == .strictIndex ? "Trailing comma in JSON." : "Trailing comma in JSON request."
                        throw BackendDiagnostic.fixedError(detail, domain: NSCocoaErrorDomain, code: 3840)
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

    fileprivate enum ReceiptNumber: Sendable {
        case integer(Int64), unsigned(UInt64), real(Double)

        init?(_ token: String) {
            if token == "-0" { self = .real(-0.0) }
            else if let value = Int64(token) { self = .integer(value) }
            else if let value = UInt64(token) { self = .unsigned(value) }
            else if let value = Double(token), value.isFinite { self = .real(value) }
            else { return nil }
        }

        var foundation: NSNumber {
            switch self {
            case .integer(let n): return NSNumber(value: n)
            case .unsigned(let n): return NSNumber(value: n)
            case .real(let n): return NSNumber(value: n)
            }
        }
    }

    private static func wireNumber(_ token: String) -> NSNumber? { ReceiptNumber(token)?.foundation }
}

/// Runtime pack JSON has a shared lexical boundary before Host and Worker
/// interpret their respective schema projections. Foundation owns syntax and
/// string decoding; the existing token index preserves exact numeric spelling
/// and detects duplicate members before either decoder can discard them.
package enum RuntimePackJSON {
    package static let currentSchemaVersion = 1

    package enum Refusal: Swift.Error {
        case malformedJSON(String)
        case unsupportedSchemaVersion(Int)
        case invalidField(String)
    }

    // Detect the marker without decoding its value. Legacy declarations still
    // belong to their own consumer's decoder, not to the strict pack grammar.
    private struct SchemaMarker: Decodable {
        private enum CodingKeys: String, CodingKey { case packSchemaVersion }
        let present: Bool
        init(from decoder: Decoder) throws {
            present = try decoder.container(keyedBy: CodingKeys.self).contains(.packSchemaVersion)
        }
    }

    package static func hasSchemaMarker(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(SchemaMarker.self, from: data))?.present == true
    }

    package static func validate(_ data: Data) throws(Refusal) {
        guard !data.starts(with: [0xEF, 0xBB, 0xBF]), !data.contains(0),
              String(data: data, encoding: .utf8) != nil else {
            throw .malformedJSON("Expected UTF-8 JSON without BOM or NUL bytes.")
        }
        let index: TrainerJSON.NumberIndex, ranges: [Range<Int>]
        do {
            _ = try JSONSerialization.jsonObject(with: data)
            (index, ranges) = try TrainerJSON.indexEncodedNumbers(data, uniqueKeys: true)
        } catch {
            throw .malformedJSON(error.localizedDescription)
        }
        guard case .object(let root) = index.nodes[0] else {
            throw .malformedJSON("Pack manifest must be a JSON object.")
        }
        func token(_ slot: Int) -> (text: String, offset: Int)? {
            guard case .number(let ordinal) = index.nodes[slot] else { return nil }
            let range = ranges[ordinal]
            let text = String(decoding: data.dropFirst(range.lowerBound).prefix(range.count), as: UTF8.self)
            return (text, range.lowerBound)
        }
        func exactInteger(_ text: String) -> Bool { !text.contains(where: { ".eE".contains($0) }) }
        // Schema recognition precedes all version-specific field requirements.
        guard let schema = root["packSchemaVersion"] else {
            throw .invalidField("packSchemaVersion is required.")
        }
        guard let text = token(schema)?.text, exactInteger(text) else {
            throw .invalidField("packSchemaVersion must be an integer.")
        }
        if let version = Int(text) {
            guard version == currentSchemaVersion else { throw .unsupportedSchemaVersion(version) }
        } else if !text.hasPrefix("-") {
            throw .unsupportedSchemaVersion(Int.max)
        } else {
            throw .invalidField("packSchemaVersion must be an integer.")
        }

        var slots = [root["moduleProtocolVersion"]].compactMap { $0 }
        if let rangeSlot = root["hostProtocolRange"], case .object(let range) = index.nodes[rangeSlot] {
            slots += [range["minimum"], range["maximum"]].compactMap { $0 }
        }
        if let filesSlot = root["files"], case .array(let files) = index.nodes[filesSlot] {
            for slot in files {
                if case .object(let file) = index.nodes[slot], let size = file["bytes"] { slots.append(size) }
            }
        }
        // Preserve the first offending integer token in document order.
        if let invalid = slots.compactMap(token).filter({ !exactInteger($0.text) }).min(by: { $0.offset < $1.offset }) {
            throw .invalidField("Expected exact integer JSON token, found '\(invalid.text)'.")
        }
    }
}

/// Preserve unknown fields, numeric spellings and document order when editing
/// a JSON document. Foundation decodes structure; numeric/Boolean/null
/// leaves become offsets into the original byte spans.
package struct LosslessJSONScalars {
    package enum Failure: Error { case invalid, nonFinite, duplicate }
    package let root: Any
    private let source: [UInt8]
    private let ranges: [Range<Int>]
    private var values: [NSNumber?]
    private var changed = Set<Int>()
    private var wideEdits = [Int: String]()

    package init(_ data: Data, requireUniqueFields: Bool) throws {
        var fields = 0
        var numbers = [NSNumber?]()
        var spans = [Range<Int>]()
        let tree: Data
        do {
            tree = try TrainerJSON.scalarIndex(data, onField: { fields += 1 }) { token, range in
                let number: NSNumber?
                if token == "true" || token == "false" {
                    number = NSNumber(value: token == "true")
                } else if token == "null" {
                    number = nil
                } else if let integer = Int(token), token == String(integer) || token == "-0" {
                    number = NSNumber(value: integer)
                } else if TrainerJSON.wideIntegerToken(token) {
                    // An oversized integer remains an opaque span, not a rounded Double.
                    number = nil
                } else if let real = Double(token), TrainerJSON.validNumberToken(token) {
                    guard real.isFinite else { throw Failure.nonFinite }
                    number = NSNumber(value: real)
                } else if token == "-Infinity" { throw Failure.nonFinite }
                else { throw Failure.invalid }
                let index = numbers.count
                spans.append(range)
                numbers.append(number)
                return index
            }
        } catch let failure as Failure { throw failure }
        catch { throw Failure.invalid }
        // The tokenizer's scratch copy is already released; do not retain
        // a second full byte array during decoding large source documents.
        source = Array(data)
        ranges = spans
        values = numbers
        do { root = try JSONSerialization.jsonObject(with: tree, options: .fragmentsAllowed) }
        catch { throw Failure.invalid }
        // JSONSerialization collapses duplicate keys. A mismatch catches these
        // even inside unknown records and when a spelling uses an escape.
        if requireUniqueFields, fields != Self.fieldCount(root) { throw Failure.duplicate }
    }

    private static func fieldCount(_ node: Any) -> Int {
        if let object = node as? [String: Any] {
            return object.values.reduce(object.count) { $0 + fieldCount($1) }
        }
        if let array = node as? [Any] { return array.reduce(0) { $0 + fieldCount($1) } }
        return 0
    }

    package subscript(_ index: Int) -> NSNumber? { values[index] }

    /// Exact digits for an oversized integer remain distinct from null.
    package func wideInteger(_ index: Int) -> String? {
        guard values[index] == nil, source[ranges[index].lowerBound] != 110 else { return nil }
        return wideEdits[index] ?? String(decoding: source[ranges[index]], as: UTF8.self)
    }

    package func comparedToZero(_ index: Int) -> ComparisonResult? {
        if let number = values[index] { return number.compare(0) }
        return wideInteger(index).map { $0.hasPrefix("-") ? .orderedAscending : .orderedDescending }
    }

    package mutating func replace(_ index: Int, withInteger token: String) {
        if let n = Int(token) {
            replace(index, with: NSNumber(value: n))
        } else {
            values[index] = nil
            wideEdits[index] = token
            changed.insert(index)
        }
    }

    package mutating func replace(_ index: Int, with value: NSNumber) {
        changed.insert(index)
        values[index] = value
        wideEdits[index] = nil
    }

    package func encoded() -> Data {
        var result = Data()
        var start = 0
        for index in changed.sorted() {
            let range = ranges[index]
            result.append(contentsOf: source[start..<range.lowerBound])
            start = range.upperBound
            if let wide = wideEdits[index] {
                result.append(contentsOf: wide.utf8)
                continue
            }
            let value = values[index]!
            // NSNumber.stringValue rounds floating-point output and drops integral ".0".
            let token: String
            if CFGetTypeID(value) == CFBooleanGetTypeID() { token = String(value.boolValue) }
            else if ["d", "f"].contains(String(cString: value.objCType)) { token = String(value.doubleValue) }
            else { token = value.stringValue }
            result.append(contentsOf: token.utf8)
        }
        result.append(contentsOf: source[start...])
        return result
    }
}
