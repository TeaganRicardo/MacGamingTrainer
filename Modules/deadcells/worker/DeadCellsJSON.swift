import Foundation

/// Preserve unknown fields, numeric spellings and document order when editing
/// CastleDB or Save settings. Foundation decodes structure; numeric/Boolean/null
/// leaves become offsets into the original byte spans.
struct DeadCellsJSON {
    enum Failure: Error { case invalid, nonFinite, duplicate }
    let root: Any
    private let source: [UInt8]
    private let ranges: [Range<Int>]
    private var values: [NSNumber?]
    private var changed = Set<Int>()

    init(_ data: Data, requireUniqueFields: Bool) throws {
        let bytes = Array(data)
        var fields = 0
        var index = 0
        var start = 0
        var tree = Data()
        var numbers = [NSNumber?]()
        var spans = [Range<Int>]()
        while index < bytes.count {
            switch bytes[index] {
            case 58: // Field separator outside a string.
                fields += 1
                index += 1
            case 44:
                index += 1
                while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
                if index < bytes.count, bytes[index] == 93 || bytes[index] == 125 { throw Failure.invalid }
            case 73, 78: throw Failure.nonFinite
            case 34: // Quoted string, including any escaped quotes.
                index += 1
                while index < bytes.count {
                    let byte = bytes[index]
                    index += 1
                    if byte == 34 { break }
                    if byte == 92 { index += 1 }
                }
            case 45, 48...57, 116, 102, 110:
                tree.append(contentsOf: bytes[start..<index])
                let begin = index
                while index < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
                let token = String(decoding: bytes[begin..<index], as: UTF8.self)
                let number: NSNumber?
                if token == "true" || token == "false" {
                    number = NSNumber(value: token == "true")
                } else if token == "null" {
                    // A clear rule can replace an explicit null without creating an omitted field.
                    number = nil
                } else if let integer = Int(token), token == String(integer) || token == "-0" {
                    number = NSNumber(value: integer)
                } else if token.wholeMatch(of: #/-?[1-9][0-9]{18,}/#) != nil {
                    // An oversized integer remains an opaque span. Never use
                    // a rounded Double as the starting point for arithmetic.
                    number = nil
                } else if let real = Double(token),
                          token.wholeMatch(of: #/-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/#) != nil {
                    guard real.isFinite else { throw Failure.nonFinite }
                    number = NSNumber(value: real)
                } else if token == "-Infinity" { throw Failure.nonFinite }
                else { throw Failure.invalid }
                tree.append(contentsOf: String(numbers.count).utf8)
                spans.append(begin..<index)
                numbers.append(number)
                start = index
            default:
                index += 1
            }
        }
        tree.append(contentsOf: bytes[start...])
        source = bytes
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

    subscript(_ index: Int) -> NSNumber? { values[index] }

    func comparedToZero(_ index: Int) -> ComparisonResult? {
        // Opaque integers are nonzero; their leading sign is still exact.
        if let number = values[index] { return number.compare(0) }
        let first = source[ranges[index].lowerBound]
        if first == 110 { return nil } // null has no numeric value
        return first == 45 ? .orderedAscending : .orderedDescending
    }

    mutating func replace(_ index: Int, with value: NSNumber) {
        changed.insert(index)
        values[index] = value
    }

    func encoded() -> Data {
        var result = Data()
        var start = 0
        for index in changed.sorted() {
            let range = ranges[index]
            result.append(contentsOf: source[start..<range.lowerBound])
            let value = values[index]!
            // NSNumber.stringValue rounds floating-point output and drops integral ".0".
            let token: String
            if CFGetTypeID(value) == CFBooleanGetTypeID() { token = String(value.boolValue) }
            else if CFNumberIsFloatType(value) { token = String(value.doubleValue) }
            else { token = value.stringValue }
            result.append(contentsOf: token.utf8)
            start = range.upperBound
        }
        result.append(contentsOf: source[start...])
        return result
    }
}
