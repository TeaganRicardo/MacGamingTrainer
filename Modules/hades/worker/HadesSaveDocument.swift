import Compression
import Foundation
import zlib

// SGB1 / raw LZ4 / luabins format credit: see data/SAVE_FORMAT_NOTICE.md.
private func invalidSave(_ reason: String, key: String = "invalidFormat") -> SaveFailure {
    SaveFailure("save_editor_invalid", "hades.saveEditor.error." + key, reason)
}

private struct SaveReader {
    let bytes: Data
    var position = 0
    var remaining: Int { bytes.count - position }

    mutating func number<T: FixedWidthInteger>() throws -> T {
        let length = MemoryLayout<T>.size
        guard length <= remaining else { throw invalidSave("Truncated number") }
        defer { position += length }
        return bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: position, as: T.self)) }
    }

    mutating func sized() throws -> Data {
        let length = Int(try number() as UInt32)
        guard length <= remaining else { throw invalidSave("Truncated string or block") }
        defer { position += length }
        return bytes.subdata(in: position..<(position + length))
    }

    mutating func value(depth: Int) throws -> HadesLuaValue {
        switch try number() as UInt8 {
        case 45: return .none // -
        case 48: return .boolean(false)
        case 49: return .boolean(true)
        case 78: return .number(bits: try number()) // N
        case 83: return .string(try sized()) // S
        case 84: // T
            guard depth < 250 else { throw invalidSave("Too many nested tables") }
            let array = Int(try number() as UInt32)
            let hash = Int(try number() as Int32)
            guard hash >= 0, (array + hash) * 2 <= remaining else { throw invalidSave("Invalid entry count") }
            var entries: [HadesLuaValue.Entry] = []
            for _ in 0..<(array + hash) {
                let key = try value(depth: depth + 1)
                try key.validateKey()
                entries.append((key, try value(depth: depth + 1)))
            }
            return .table(arrayCount: array, entries: entries)
        default: throw invalidSave("Unknown luabins tag")
        }
    }
}

private extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func putSized(_ field: Data) throws {
        guard let length = UInt32(exactly: field.count) else { throw invalidSave("Oversize field") }
        put(length)
        append(field)
    }

    var adler: UInt32 {
        withUnsafeBytes { UInt32(adler32(1, $0.bindMemory(to: Bytef.self).baseAddress, uInt(count))) }
    }
}

/// Keys are physical entries, never dictionary keys. Preserve duplicate keys, non-UTF8
/// text, numeric bit patterns (including NaN payloads), and the array/hash boundary.
enum HadesLuaValue {
    typealias Entry = (key: HadesLuaValue, value: HadesLuaValue)
    case none, boolean(Bool), number(bits: UInt64), string(Data)
    case table(arrayCount: Int, entries: [Entry])

    fileprivate func validateKey() throws {
        switch self {
        case .none: throw invalidSave("nil table key")
        case .number(let bits) where Double(bitPattern: bits).isNaN: throw invalidSave("NaN table key")
        default: return
        }
    }

    fileprivate func write(to data: inout Data, depth: Int) throws {
        switch self {
        case .none: data.append(45)
        case .boolean(let value): data.append(value ? 49 : 48)
        case .number(let bits):
            data.append(78)
            data.put(bits)
        case .string(let bytes):
            data.append(83)
            try data.putSized(bytes)
        case .table(let count, let entries):
            guard depth < 250, (0...entries.count).contains(count),
                  let array = UInt32(exactly: count), let hash = Int32(exactly: entries.count - count)
            else { throw invalidSave("Invalid table shape") }
            data.append(84)
            data.put(array)
            data.put(hash)
            for (key, value) in entries {
                try key.validateKey()
                try key.write(to: &data, depth: depth + 1)
                try value.write(to: &data, depth: depth + 1)
            }
        }
        guard data.count < HadesSaveDocument.luaLimit else { throw invalidSave("Oversize Lua document") }
    }
}

struct HadesSaveDocument {
    static let version: UInt32 = 16
    private static let headerLimit = 0x4000
    private static let blockLimit = 0x2fc000
    fileprivate static let luaLimit = 0x8f4000

    struct Header {
        var timestamp: UInt64
        var location: Data
        var completedRuns, accumulatedMetaPoints, activeShrinePoints: UInt32
        var easyMode, hardMode: UInt8
        var notable: [Data]
        var map, nextMap: Data
    }

    var header: Header
    var values: [HadesLuaValue]
    private let originalBlock: Data
    private let originalLua: Data

    static func declaredVersion(_ bytes: Data) -> UInt32? {
        guard bytes.count >= 12, bytes.starts(with: "SGB1".utf8) else { return nil }
        return bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) }
    }

    init(decoding bytes: Data) throws {
        guard bytes.count <= Self.headerLimit + Self.blockLimit + 4, bytes.starts(with: "SGB1".utf8)
        else { throw invalidSave("Invalid Hades container") }
        var reader = SaveReader(bytes: bytes, position: 4)
        guard try reader.number() == bytes.dropFirst(8).adler else {
            throw invalidSave("Checksum mismatch", key: "checksumMismatch")
        }
        guard try reader.number() == Self.version else {
            throw invalidSave("Expected Hades v16", key: "unsupportedVersion")
        }
        let timestamp: UInt64 = try reader.number(), location = try reader.sized()
        let runs: UInt32 = try reader.number(), points: UInt32 = try reader.number(), shrine: UInt32 = try reader.number()
        let easy: UInt8 = try reader.number(), hard: UInt8 = try reader.number()
        let count = Int(try reader.number() as UInt32)
        guard count * 4 <= min(Self.headerLimit, reader.remaining) else { throw invalidSave("Invalid notable count") }
        let notable = try (0..<count).map { _ in try reader.sized() }
        header = try Header(timestamp: timestamp, location: location, completedRuns: runs, accumulatedMetaPoints: points,
                            activeShrinePoints: shrine, easyMode: easy, hardMode: hard,
                            notable: notable, map: reader.sized(), nextMap: reader.sized())
        guard reader.position < Self.headerLimit else { throw invalidSave("Oversize header") }
        originalBlock = try reader.sized()
        guard reader.remaining == 0, (1...Self.blockLimit).contains(originalBlock.count)
        else { throw invalidSave("Invalid compressed length") }
        originalLua = try Self.transform(originalBlock, encode: false)
        var lua = SaveReader(bytes: originalLua)
        let roots = Int(try lua.number() as UInt8)
        guard (1...250).contains(roots) else { throw invalidSave("Invalid Lua value count") }
        values = try (0..<roots).map { _ in try lua.value(depth: 0) }
        guard case .table = values[0], lua.remaining == 0 else { throw invalidSave("Invalid Lua root or trailing data") }
    }

    func encoded() throws -> Data {
        guard (1...250).contains(values.count), case .table = values[0] else { throw invalidSave("Invalid Lua roots") }
        var lua = Data([UInt8(values.count)])
        for value in values { try value.write(to: &lua, depth: 0) }
        let block = try lua == originalLua ? originalBlock : Self.transform(lua, encode: true)
        var body = Data()
        body.put(Self.version)
        body.put(header.timestamp)
        try body.putSized(header.location)
        body.put(header.completedRuns)
        body.put(header.accumulatedMetaPoints)
        body.put(header.activeShrinePoints)
        body.put(header.easyMode)
        body.put(header.hardMode)
        guard header.notable.count <= Self.headerLimit / 4 else { throw invalidSave("Invalid notable count") }
        body.put(UInt32(header.notable.count))
        for field in header.notable { try body.putSized(field) }
        try body.putSized(header.map)
        try body.putSized(header.nextMap)
        guard body.count + 8 < Self.headerLimit else { throw invalidSave("Oversize header") }
        try body.putSized(block)
        var result = Data("SGB1".utf8)
        result.put(body.adler)
        result.append(body)
        return result
    }

    private static func transform(_ source: Data, encode: Bool) throws -> Data {
        // decode_buffer returns a full destination for truncation; reserve the first
        // forbidden byte so an oversized document can never parse as a shorter one.
        let capacity = encode ? blockLimit + 1 : luaLimit
        var output = Data(count: capacity)
        let transform = encode ? compression_encode_buffer : compression_decode_buffer
        let length = output.withUnsafeMutableBytes { destination in
            source.withUnsafeBytes { input in
                transform(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                          input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_LZ4_RAW)
            }
        }
        guard length > 0, length < capacity else { throw invalidSave("Invalid or oversized raw LZ4 block") }
        output.count = length
        return output
    }
}
