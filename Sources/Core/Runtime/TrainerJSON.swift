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

    /// A structural index for our own JSONEncoder output. Numeric values in
    /// this temporary document are token ordinals, not the original numbers.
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

    package static func indexEncodedNumbers(_ data: Data) throws -> (root: NumberIndex, ranges: [Range<Int>]) {
        var ranges = [Range<Int>]()
        let indexed = try rewriteNumbers(data, rejectTrailingCommas: true, uniqueKeys: false, mode: .bareIndices) { _, range in
            let slot = ranges.count
            ranges.append(range)
            return slot
        }
        return (try JSONDecoder().decode(NumberIndex.self, from: indexed), ranges)
    }

    package enum RequestNumber {
        case integer(Int64), unsigned(UInt64), real(Double), wide(WideIntegerLiteral)

        fileprivate init?(_ token: String) {
            if token == "-0" { self = .integer(0) }
            else if let value = Int64(token) { self = .integer(value) }
            else if let value = UInt64(token) { self = .unsigned(value) }
            else {
                guard let rounded = Double(token), rounded.isFinite else { return nil }
                if token.contains(where: { ".eE".contains($0) }) { self = .real(rounded) }
                else { self = .wide(WideIntegerLiteral(text: token, rounded: rounded)) }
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

    private enum RewriteMode { case witness, bareIndices, request }

    private static func rewriteNumbers(_ data: Data, rejectTrailingCommas: Bool, uniqueKeys: Bool,
                                       mode: RewriteMode = .witness,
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
                                throw BackendDiagnostic.fixedError("Duplicate key in backend receipt.",
                                                                   domain: NSCocoaErrorDomain, code: 3840)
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
                if mode == .witness { result.append(contentsOf: "{\"n\":\"\(slot)\"}".utf8) }
                else { result.append(contentsOf: String(slot).utf8) }
            } else {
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
