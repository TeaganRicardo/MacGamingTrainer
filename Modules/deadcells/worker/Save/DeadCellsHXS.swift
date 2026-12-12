import Foundation

/// HXS v1 reader. Instance references are IDs rather than owning links: saved
/// graphs may be cyclic. Only editable leaves and their source spans are kept.
final class DeadCellsHXS {
    struct Node {
        enum Value {
            case integer(Int), long(Int), boolean(Bool), string(String), reference(Int)
            case array([Node]), map([(Node, Node)]), opaque
        }
        let range: Range<Int>
        let value: Value
    }

    struct Instance {
        let type: String
        let fields: [String: Node]
    }

    fileprivate indirect enum Property: Decodable {
        case int, float, bool, string, bytes, long, flags, interface, noSave(Property)
        case reference(String), enumeration(String), map(Property, Property), array(Property)
        case inline([(String, Property)]), alias(Property), vector(Property), nullable(Property), unsupported(UInt8)

        var nullable: Bool {
            switch self {
            case .int, .float, .bool, .long, .flags: return false
            case .alias(let child), .noSave(let child): return child.nullable
            default: return true
            }
        }

        private enum Key: CodingKey { case type, name, payload }
        init(from decoder: Decoder) throws {
            let item = try decoder.container(keyedBy: Key.self)
            let name = try item.decode(String.self, forKey: .type)
            switch name {
            case "Int": self = .int
            case "Int64": self = .long
            case "Bool": self = .bool
            case "Float": self = .float
            case "String": self = .string
            case "Serializable": self = .reference(try item.decode(String.self, forKey: .name))
            case "Enum": self = .enumeration(try item.decode(String.self, forKey: .name))
            case "Array": self = .array(try item.decode(Property.self, forKey: .payload))
            case "Null": self = .nullable(try item.decode(Property.self, forKey: .payload))
            case "Vector": self = .vector(try item.decode(Property.self, forKey: .payload))
            default: throw DeadCellsSaveError("Unsupported HXS enum argument type \(name).")
            }
        }
    }

    struct EnumLayouts {
        private let types: [String: [[Property]]]
        init(data: Data) throws { types = try JSONDecoder().decode([String: [[Property]]].self, from: data) }
        fileprivate func arguments(_ name: String, _ constructor: Int) throws -> [Property] {
            guard let layouts = types[name], layouts.indices.contains(constructor) else {
                throw DeadCellsSaveError("Unknown HXS enum constructor \(name)[\(constructor)].")
            }
            return layouts[constructor]
        }
    }

    private struct Reader {
        let data: Data
        var position = 0

        mutating func take(_ size: Int) throws -> Data {
            guard size >= 0, position + size <= data.count else { throw DeadCellsSaveError("Truncated HXS field.") }
            defer { position += size }
            return data[position..<(position + size)]
        }

        mutating func byte() throws -> UInt8 {
            guard position < data.count else { throw DeadCellsSaveError("Truncated HXS field.") }
            defer { position += 1 }
            return data[position]
        }

        mutating func integer() throws -> Int {
            let lead = try byte()
            if lead != 128 { return Int(lead) }
            return try take(4).withUnsafeBytes { Int(Int32(littleEndian: $0.loadUnaligned(as: Int32.self))) }
        }

        mutating func count() throws -> Int {
            let count = try integer()
            guard (0...200_000).contains(count) else { throw DeadCellsSaveError("Invalid HXS collection length.") }
            return max(0, count - 1) // wire zero means nil; other lengths are biased by one
        }

        mutating func string() throws -> String? {
            let size = try integer()
            if size == 0 { return nil }
            guard let value = try String(data: take(size - 1), encoding: .utf8) else {
                throw DeadCellsSaveError("Invalid HXS text.")
            }
            return value
        }

        mutating func name() throws -> String {
            guard let name = try string(), !name.isEmpty else { throw DeadCellsSaveError("Missing HXS identifier.") }
            return name
        }

        mutating func property(_ depth: Int = 0) throws -> Property {
            guard depth < 96 else { throw DeadCellsSaveError("HXS property nesting is too deep.") }
            let kind = try byte()
            switch kind {
            case 1: return .int
            case 2: return .float
            case 3: return .bool
            case 4: return .string
            case 5: return .bytes
            case 6: return .reference(try name())
            case 7: return .enumeration(try name())
            case 8: return try .map(property(depth + 1), property(depth + 1))
            case 9: return .array(try property(depth + 1))
            case 10:
                var fields = [(String, Property)]()
                for index in 0..<(try count()) {
                    let descriptor = try integer() - 1
                    guard (-1..<200_000).contains(descriptor) else { throw DeadCellsSaveError("Invalid HXS collection length.") }
                    if descriptor < 0 { fields.append((String(index), .string)); continue }
                    let label = try descriptor & 1 == 0 ? String(index) : name()
                    _ = try byte()
                    fields.append((label, try descriptor & 2 == 0 ? .string : property(depth + 1)))
                }
                return .inline(fields)
            case 11, 21: return .alias(try property(depth + 1))
            case 12: return .vector(try property(depth + 1))
            case 13: return .nullable(try property(depth + 1))
            case 16: return .long
            case 17: _ = try property(depth + 1); return .flags
            case 19: _ = try name(); return .interface
            case 20:
                _ = try name()
                for _ in 0..<(try count()) { _ = try name(); _ = try property(depth + 1) }
                return .unsupported(kind)
            case 22: return .noSave(try property(depth + 1))
            case 23: _ = try name(); return .unsupported(kind)
            case 0, 14, 15, 18: return .unsupported(kind)
            default: throw DeadCellsSaveError("Unsupported HXS property tag \(kind).")
            }
        }
    }

    private var reader: Reader
    private let layouts: EnumLayouts
    private var schemas = [String: [(String, Property)]]()
    private var runtimeClasses = [Int: String]()
    private var instances = [Int: Instance]()
    private var valueCount = 0
    private(set) var roots = [Instance]()

    init(_ data: Data, classes: [String], layouts: EnumLayouts, scenePrefix: Bool = false) throws {
        reader = Reader(data: Data(data))
        self.layouts = layouts
        guard try reader.string() == "HXS", try reader.byte() == 1 else { throw DeadCellsSaveError("Unsupported HXS format.") }
        var names = [String]()
        while let name = try reader.string() {
            guard !name.isEmpty, schemas[name] == nil else { throw DeadCellsSaveError("Duplicate or empty HXS class name.") }
            _ = try reader.take(6)
            names.append(name)
            schemas[name] = []
            let hash = name.unicodeScalars.reduce(1) { ($0 * 223 + Int($1.value)) & 0x3fffffff }
            runtimeClasses[1 + hash % 65423] = name
        }
        let length = try reader.integer()
        var schema = try Reader(data: Data(reader.take(length)))
        for name in names {
            _ = try schema.integer()
            _ = try schema.integer()
            let labels = try (0..<schema.count()).map { _ in try schema.name() }
            let types = try (0..<schema.count()).map { _ in try schema.property() }
            guard labels.count == types.count, Set(labels).count == labels.count else {
                throw DeadCellsSaveError("Invalid HXS class field table.")
            }
            schemas[name] = Array(zip(labels, types))
        }
        guard schema.position == schema.data.count else { throw DeadCellsSaveError("Incomplete HXS schema.") }
        var prefix: [(String, Property)]?
        if scenePrefix {
            guard let first = schemas["pr.Game"]?.first, first.0 == "data", case .reference("tool.GameData") = first.1 else {
                throw DeadCellsSaveError("Unrecognized HXS root prefix for pr.Game.")
            }
            // No scene object needs to be interpreted or reserialized.
            prefix = [first]
        }
        for type in classes {
            let uid = try reader.integer()
            guard case .reference(let id) = try instance(uid, type, depth: 0, prefix: prefix), let root = instances[id] else {
                throw DeadCellsSaveError("Missing HXS root object for \(type).")
            }
            roots.append(root)
        }
        if !scenePrefix, data.dropFirst(reader.position).contains(where: { $0 != 0 }) {
            throw DeadCellsSaveError("Unrecognized bytes follow the HXS root.")
        }
    }

    func object(_ node: Node?) -> Instance? {
        guard let node, case .reference(let id) = node.value else { return nil }
        return instances[id]
    }

    private func instance(_ id: Int, _ type: String, depth: Int,
                          prefix: [(String, Property)]? = nil) throws -> Node.Value {
        guard id != 0 else { return .opaque }
        guard id > 0, let fields = schemas[type] else { throw DeadCellsSaveError("Unknown HXS object class \(type).") }
        if let existing = instances[id] {
            guard existing.type == type else { throw DeadCellsSaveError("An HXS reference has an unexpected class.") }
            return .reference(id)
        }
        instances[id] = Instance(type: type, fields: [:])
        var values = [String: Node]()
        for (name, property) in prefix ?? fields {
            if case .noSave = property { continue }
            values[name] = try value(property, depth: depth + 1)
        }
        instances[id] = Instance(type: type, fields: values)
        return .reference(id)
    }

    private func value(_ prop: Property, depth: Int) throws -> Node {
        valueCount += 1
        guard depth < 96, valueCount <= 200_000 else { throw DeadCellsSaveError("HXS object graph exceeds the supported size.") }
        let start = reader.position
        let payload: Node.Value
        switch prop {
        case .int: payload = .integer(try reader.integer())
        case .long:
            payload = try reader.take(8).withUnsafeBytes { .long(Int(Int64(littleEndian: $0.loadUnaligned(as: Int64.self)))) }
        case .bool: payload = .boolean(try reader.byte() != 0)
        case .string:
            if let text = try reader.string() { payload = .string(text) } else { payload = .opaque }
        case .bytes:
            let length = try reader.integer()
            if length != 0 { _ = try reader.take(length - 1) }
            payload = .opaque
        case .float: _ = try reader.take(4); payload = .opaque
        case .flags: _ = try reader.integer(); payload = .opaque
        case .alias(let inner): return try value(inner, depth: depth + 1)
        case .nullable(let inner):
            if try reader.byte() != 0 { _ = try value(inner, depth: depth + 1) }
            payload = .opaque
        case .array(let inner):
            payload = .array(try (0..<reader.count()).map { _ in try value(inner, depth: depth + 1) })
        case .vector(let inner):
            for _ in 0..<(try reader.count()) { _ = try value(inner, depth: depth + 1) }
            payload = .opaque
        case .map(let key, let item):
            payload = .map(try (0..<reader.count()).map { _ in
                (try value(key, depth: depth + 1), try value(item, depth: depth + 1))
            })
        case .reference(let name): payload = try instance(reader.integer(), name, depth: depth)
        case .interface:
            let uid = try reader.integer()
            if uid == 0 { payload = .opaque }
            else if instances[uid] != nil { payload = .reference(uid) }
            else {
                let hash = try reader.take(2).withUnsafeBytes { Int(UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self))) }
                payload = try instance(uid, runtimeClasses[hash] ?? "", depth: depth)
            }
        case .enumeration(let name):
            let tag = Int(try reader.byte()) - 1
            if tag >= 0 {
                for child in try layouts.arguments(name, tag) { _ = try value(child, depth: depth + 1) }
            }
            payload = .opaque
        case .inline(let fields):
            var mask = try reader.integer() - 1
            guard mask >= -1 else { throw DeadCellsSaveError("Invalid HXS inline object mask.") }
            if mask >= 0 {
                for (_, child) in fields {
                    if child.nullable {
                        let present = mask & 1 != 0
                        mask >>= 1
                        if !present { continue }
                    }
                    _ = try value(child, depth: depth + 1)
                }
            }
            payload = .opaque
        case .unsupported(let tag): throw DeadCellsSaveError("Unsupported value tag \(tag) at HXS offset \(start).")
        case .noSave: throw DeadCellsSaveError("Unsupported value tag 22 at HXS offset \(start).")
        }
        return Node(range: start..<reader.position, value: payload)
    }
}
