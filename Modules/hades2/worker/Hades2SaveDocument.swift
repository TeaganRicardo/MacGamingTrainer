import Compression
import Foundation
import zlib

// SGB1 / raw LZ4 / luabins format credit: see backend/SAVE_FORMAT_NOTICE.md.
private func invalidDocument(_ reason: String) -> SaveFailure {
    SaveFailure("invalid_request", "hades2.saveEditor.error.operationFailed", reason)
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

private struct LuaReader {
    let data: Data
    var position = 0
    var remaining: Int { data.count - position }

    mutating func read<T: FixedWidthInteger>() throws -> T {
        let width = MemoryLayout<T>.size
        guard width <= remaining else { throw invalidDocument("Truncated luabins value.") }
        defer { position += width }
        return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: position, as: T.self)) }
    }

    mutating func value(depth: Int) throws -> LuaValue {
        guard depth <= 128 else { throw invalidDocument("Luabins nesting exceeds 128.") }
        switch try read() as UInt8 {
        case UInt8(ascii: "-"): return .null
        case UInt8(ascii: "0"): return .boolean(false)
        case UInt8(ascii: "1"): return .boolean(true)
        case UInt8(ascii: "N"): return .number(bits: try read())
        case UInt8(ascii: "S"):
            let length = Int(try read() as Int32)
            guard (0...remaining).contains(length) else { throw invalidDocument("Invalid luabins string length.") }
            defer { position += length }
            return .string(data[position..<(position + length)])
        case UInt8(ascii: "T"):
            let array = Int(try read() as Int32), hash = Int(try read() as Int32)
            guard array >= 0, hash >= 0, array + hash <= remaining / 2 else {
                throw invalidDocument("Invalid luabins table count.")
            }
            var entries = [LuaValue.Entry]()
            for _ in 0..<(array + hash) {
                let key = try value(depth: depth + 1)
                switch key {
                case .null, .table: throw invalidDocument("Invalid luabins key.")
                case .number(let bits) where Double(bitPattern: bits).isNaN: throw invalidDocument("NaN key.")
                default: break
                }
                entries.append((key, try value(depth: depth + 1)))
            }
            return .table(array: array, entries: entries)
        default: throw invalidDocument("Unknown luabins type.")
        }
    }
}

/// These are ordered physical entries, not a Swift dictionary. Neither Lua strings
/// nor number payloads are normalized; duplicates remain distinct on disk.
enum LuaValue {
    typealias Entry = (key: LuaValue, value: LuaValue)
    case null, boolean(Bool), number(bits: UInt64), string(Data)
    case table(array: Int, entries: [Entry])

    var text: String? {
        guard case .string(let data) = self else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var entries: [Entry] {
        guard case .table(_, let entries) = self else { return [] }
        return entries
    }

    fileprivate func append(to data: inout Data) {
        switch self {
        case .null: data.append(UInt8(ascii: "-"))
        case .boolean(let value): data.append(value ? UInt8(ascii: "1") : UInt8(ascii: "0"))
        case .number(let bits):
            data.append(UInt8(ascii: "N"))
            data.appendLE(bits)
        case .string(let bytes):
            data.append(UInt8(ascii: "S"))
            data.appendLE(Int32(bytes.count))
            data.append(bytes)
        case .table(let array, let entries):
            data.append(UInt8(ascii: "T"))
            data.appendLE(Int32(array))
            data.appendLE(Int32(entries.count - array))
            for (key, value) in entries {
                key.append(to: &data)
                value.append(to: &data)
            }
        }
    }

    // Lua equality is not wire equality for NaN, -0, binary strings or
    // tables whose ordered entries use a different array/hash partition.
    func sameEncoding(as other: LuaValue) -> Bool {
        var left = Data(), right = Data()
        append(to: &left)
        other.append(to: &right)
        return left == right
    }

    typealias Lookup = Hades2SaveDocument.Lookup

    private func index(_ key: Any, in entries: [Entry]) throws -> Int? {
        var found: Int?
        for (i, entry) in entries.enumerated() {
            switch (key, entry.key) {
            case (let name as String, .string(let bytes)) where bytes.elementsEqual(name.utf8): break
            case (let run as Int, .number(let bits)) where Double(bitPattern: bits) == Double(run): break
            default: continue
            }
            guard found == nil else { throw Lookup.ambiguous }
            found = i
        }
        return found
    }

    func child(_ key: Any) throws -> LuaValue? {
        guard case .table(_, let entries) = self else { throw Lookup.unsupported }
        return try index(key, in: entries).map { entries[$0].value }
    }

    // An owner may replace a whole derived field (including a table), unlike
    // setScalar, which only edits a matching scalar type on its physical path.
    mutating func assign(_ key: String, _ value: LuaValue?) throws {
        guard case .table(var array, var entries) = self else { throw Lookup.unsupported }
        if let i = try index(key, in: entries) {
            if let value { entries[i].value = value }
            else {
                entries.remove(at: i)
                if i < array { array -= 1 }
            }
        } else if let value {
            entries.append((.string(Data(key.utf8)), value))
        }
        self = .table(array: array, entries: entries)
    }

    fileprivate func number(_ path: ArraySlice<String>) throws -> Double? {
        guard let key = path.first else {
            guard case .number(let bits) = self else { throw Lookup.unsupported }
            return Double(bitPattern: bits)
        }
        guard let value = try child(key) else {
            guard path.count == 1 else { throw Lookup.unsupported }
            return nil
        }
        return try value.number(path.dropFirst())
    }

    /// Only the codec supplies paths. Run ordinals are numeric Lua keys, not positions
    /// or strings. Preserve the serialized key and array/hash split on replacement.
    fileprivate mutating func setScalar(_ scalar: LuaValue?, path: ArraySlice<Any>, createParent: Bool) throws {
        guard let key = path.first, case .table(var array, var entries) = self else { throw Lookup.unsupported }
        let i = try index(key, in: entries)
        if path.count == 1 {
            if let i {
                if let scalar {
                    switch (entries[i].value, scalar) {
                    case (.number, .number), (.boolean, .boolean), (.string, .string): break
                    case (.null, _) where createParent: break
                    default: throw Lookup.unsupported
                    }
                    entries[i].value = scalar
                } else {
                    entries.remove(at: i)
                    if i < array { array -= 1 }
                }
            } else if let scalar, let name = key as? String {
                entries.append((.string(Data(name.utf8)), scalar))
            }
        } else {
            var child = i.map { entries[$0].value } ?? .null
            if case .null = child, createParent, path.count == 2 || key as? String == "CurrentRun" {
                child = .table(array: 0, entries: [])
            }
            try child.setScalar(scalar, path: path.dropFirst(), createParent: createParent)
            if let i { entries[i].value = child }
            else { entries.append((.string(Data((key as! String).utf8)), child)) }
        }
        self = .table(array: array, entries: entries)
    }
}

struct Hades2SaveDocument {
    enum Lookup: Error { case ambiguous, unsupported }

    private static let luaLimit = 3_129_344 * 2
    private let original: Data
    let header: Hades2SaveHeader
    private let originalLua: Data
    private(set) var values: [LuaValue]

    init(_ bytes: Data) throws {
        do { header = try Hades2SaveHeader(bytes) }
        catch { throw invalidDocument("Invalid Hades II header: \(error).") }
        let offset = header.payloadOffset
        guard bytes.count - offset > 4 else { throw invalidDocument("Missing compressed luabins.") }
        let length = bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        guard length == bytes.count - offset - 4 else { throw invalidDocument("Incorrect compressed length.") }
        original = bytes
        originalLua = try Self.transform(bytes.dropFirst(offset + 4), encode: false)
        var reader = LuaReader(data: originalLua)
        let count = Int(try reader.read() as UInt8)
        values = try (0..<count).map { _ in try reader.value(depth: 0) }
        guard case .table? = values.first, reader.remaining == 0 else {
            throw invalidDocument("Expected a Hades II root and no trailing bytes.")
        }
    }

    func sameSource(as other: Self) -> Bool { original == other.original }

    func gameState() throws -> LuaValue {
        guard let state = try values[0].child("GameState"), case .table = state else { throw Lookup.unsupported }
        return state
    }

    mutating func replaceGameState(_ state: LuaValue) throws { try values[0].assign("GameState", state) }

    func number(path: [String]) throws -> Double? { try values[0].number(path[...]) }

    /// Resolve each physical owner once for the entire catalog. Absence, a
    /// typed value and duplicate occurrences have different edit semantics.
    func resourceBalances() throws -> [String: Result<Double, Lookup>] {
        let state = try gameState()
        guard let owner = try state.child("Resources") else { return [:] }
        if case .null = owner { return [:] }
        guard case .table(_, let entries) = owner else { throw Lookup.unsupported }
        var balances = [String: Result<Double, Lookup>]()
        for (key, value) in entries {
            guard case .string(let bytes) = key, let id = String(data: bytes, encoding: .ascii) else { continue }
            if balances[id] != nil { balances[id] = .failure(.ambiguous) }
            else if case .number(let bits) = value { balances[id] = .success(Double(bitPattern: bits)) }
            else { balances[id] = .failure(.unsupported) }
        }
        return balances
    }

    func claimField(_ path: [String]) throws -> LuaValue? {
        var current: LuaValue? = values[0]
        for step in path {
            do { current = try current?.child(step) }
            catch Lookup.ambiguous {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation",
                                  "Save Editor ambiguous Lua table key: '\(step)'")
            } catch Lookup.unsupported {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation",
                                  "Save Editor Lua path crosses a non-table value.")
            }
        }
        return current
    }

    mutating func writeClaim(_ path: [String], _ value: LuaValue) throws {
        try setScalar(value, path: path, createParent: true)
    }

    mutating func setNumber(_ number: Double, path: [String], createParent: Bool = false) throws {
        try setScalar(.number(bits: number.bitPattern), path: path, createParent: createParent)
    }

    mutating func setScalar(_ value: LuaValue?, path: [Any], createParent: Bool) throws {
        try values[0].setScalar(value, path: path[...], createParent: createParent)
    }

    mutating func replaceExtras(_ extras: [LuaValue]) {
        values.replaceSubrange(1..., with: extras)
    }

    mutating func replacePayload(_ index: Int, with value: LuaValue?) {
        if let value { values[index] = value }
        else { values.remove(at: index) }
    }

    func encoded(headerEdits: [Range<Int>: Data] = [:]) throws -> Data {
        var lua = Data([UInt8(values.count)])
        for value in values { value.append(to: &lua) }
        // A header edit alone must not recompress the original Lua block.
        var result: Data
        if lua == originalLua {
            guard !headerEdits.isEmpty else { return original }
            result = original
        } else {
            guard lua.count <= Self.luaLimit else { throw invalidDocument("Luabins size exceeded.") }
            let block = try Self.transform(lua, encode: true)
            result = Data(original.prefix(header.payloadOffset))
            result.appendLE(UInt32(block.count))
            result.append(block)
        }
        // Ranges are from the pinned input. Apply later fields first so a
        // resized UTF-8 string cannot shift the destination of another edit.
        // A 0x11 → 0x12 insertion shares the start of the easy-mode byte.
        // Replace the existing byte before inserting the new field there.
        for (range, bytes) in headerEdits.sorted(by: {
            ($0.key.lowerBound, $0.key.upperBound) > ($1.key.lowerBound, $1.key.upperBound)
        }) {
            result.replaceSubrange(range, with: bytes)
        }
        guard result.count <= 64 * 1024 * 1024 else { throw invalidDocument("Save size exceeded.") }
        let sum = result.dropFirst(8).withUnsafeBytes {
            UInt32(adler32(1, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)))
        }
        withUnsafeBytes(of: sum.littleEndian) { result.replaceSubrange(4..<8, with: $0) }
        return result
    }

    private static func transform(_ source: Data, encode: Bool) throws -> Data {
        // A full decode buffer can mean truncation. Allow exactly the Python codec's
        // limit and reserve one more byte to distinguish an oversized save.
        let capacity = encode ? source.count + source.count / 255 + 16 : luaLimit + 1
        var output = Data(count: capacity)
        let operation = encode ? compression_encode_buffer : compression_decode_buffer
        let length = output.withUnsafeMutableBytes { destination in
            source.withUnsafeBytes { input in
                operation(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                          input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_LZ4_RAW)
            }
        }
        guard length > 0, encode || length < capacity else { throw invalidDocument("Invalid or oversized LZ4.") }
        output.count = length
        return output
    }
}
