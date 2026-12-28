import Foundation

/// A little-endian UE4 SaveGame archive. Property tags describe the bounds of
/// opaque values. Only explicitly requested struct types are opened as records.
/// Every range belongs to the same immutable document, including array headers.
struct UnrealTaggedSave {
    enum Failure: Error { case malformed, unsupported }

    struct Field {
        let archiveID: UUID
        let name, type: String
        let detail: String?
        let payload: Range<Int>
        let boolOffset: Int?
        let lengthOffsets: [Int]
    }

    struct Record {
        let archiveID: UUID
        let fields: [String: Field]
        let terminator: Int
        let lengthOffsets: [Int]

        subscript(_ key: String) -> Field? { fields[key] }

        func require(_ key: String) throws -> Field {
            guard let field = fields[key] else { throw Failure.malformed }
            return field
        }
    }

    let bytes: Data
    let archiveID: UUID
    let packageVersion, engineMinor, enginePatch: Int
    let classPath: String
    let root: Record

    init(_ data: Data) throws {
        guard data.count <= 64 * 1024 * 1024 else { throw Failure.unsupported }
        let bytes = data.startIndex == 0 ? data : Data(data)
        archiveID = UUID()
        var reader = Reader(bytes, in: bytes.indices, archiveID: archiveID)
        guard try reader.int32() == 0x53415647 else { throw Failure.malformed } // GVAS
        guard try reader.int32() == 2 else { throw Failure.unsupported }
        packageVersion = try reader.int32()
        guard try reader.number(UInt16.self) == 4 else { throw Failure.unsupported }
        engineMinor = Int(try reader.number(UInt16.self))
        enginePatch = Int(try reader.number(UInt16.self))
        try reader.skip(4) // Changelist
        _ = try reader.string()
        guard try reader.int32() == 3 else { throw Failure.unsupported } // GUID + version
        let count = try reader.int32()
        guard count >= 0 else { throw Failure.malformed }
        try reader.skip(count * 20)
        classPath = try reader.string()
        root = try reader.record(enclosing: [])
        if reader.remaining != 0 {
            guard reader.remaining == 4, try reader.int32() == 0 else { throw Failure.malformed }
        }
        self.bytes = bytes
    }

    func record(_ field: Field, named type: String) throws -> Record {
        guard field.archiveID == archiveID, field.type == "StructProperty", field.detail == type else { throw Failure.malformed }
        var reader = Reader(bytes, in: field.payload, archiveID: archiveID)
        let record = try reader.record(enclosing: field.lengthOffsets)
        guard reader.remaining == 0 else { throw Failure.malformed }
        return record
    }

    /// The inner StructProperty tag counts the whole element stream. Each
    /// element has a separate None marker, including a record with no values.
    func records(_ field: Field, named type: String, visit: (Int, Record) throws -> Void) throws {
        guard field.archiveID == archiveID, field.type == "ArrayProperty", field.detail == "StructProperty" else { throw Failure.malformed }
        var reader = Reader(bytes, in: field.payload, archiveID: archiveID)
        let count = try reader.int32()
        guard count >= 0, count <= 100_000,
              let inner = try reader.field(enclosing: field.lengthOffsets),
              inner.name == field.name, inner.type == "StructProperty", inner.detail == type,
              inner.payload.upperBound == field.payload.upperBound,
              count <= reader.remaining / 9 else { throw Failure.malformed }
        for index in 0..<count {
            try visit(index, reader.record(enclosing: inner.lengthOffsets))
        }
        guard reader.remaining == 0 else { throw Failure.malformed }
    }

    func number<T: FixedWidthInteger>(_ field: Field, type: String, as: T.Type) throws -> T {
        guard field.archiveID == archiveID, field.type == type, field.payload.count == MemoryLayout<T>.size else { throw Failure.malformed }
        var reader = Reader(bytes, in: field.payload, archiveID: archiveID)
        return try reader.number(T.self)
    }

    func integer(_ field: Field) throws -> Int {
        try Int(number(field, type: "IntProperty", as: Int32.self))
    }

    func flag(_ field: Field) throws -> Bool {
        guard field.archiveID == archiveID, field.type == "BoolProperty", let offset = field.boolOffset else { throw Failure.malformed }
        return bytes[offset] == 1
    }

    func text(_ field: Field, type: String) throws -> String {
        guard field.archiveID == archiveID, field.type == type else { throw Failure.malformed }
        var reader = Reader(bytes, in: field.payload, archiveID: archiveID)
        let value = try reader.string()
        guard reader.remaining == 0 else { throw Failure.malformed }
        return value
    }

    private struct Reader {
        let bytes: Data
        let archiveID: UUID
        var cursor: Int
        let end: Int
        var remaining: Int { end - cursor }

        init(_ bytes: Data, in range: Range<Int>, archiveID: UUID) {
            self.bytes = bytes
            self.archiveID = archiveID
            cursor = range.lowerBound
            end = range.upperBound
        }

        mutating func skip(_ count: Int) throws {
            guard count >= 0, count <= remaining else { throw Failure.malformed }
            cursor += count
        }

        mutating func number<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let offset = cursor
            try skip(MemoryLayout<T>.size)
            return bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
        }

        mutating func int32() throws -> Int { try Int(number(Int32.self)) }

        mutating func string() throws -> String {
            let count = try int32()
            if count == 0 { return "" }
            let start = cursor
            let stride = count < 0 ? 2 : 1
            let length = abs(count) * stride
            guard length <= 1_048_576 else { throw Failure.unsupported }
            try skip(length)
            let terminator = cursor - stride
            guard bytes[terminator..<cursor].allSatisfy({ $0 == 0 }),
                  let text = String(data: bytes[start..<terminator], encoding: count < 0 ? .utf16LittleEndian : .utf8),
                  !text.utf8.contains(0) else { throw Failure.malformed }
            return text
        }

        mutating func field(enclosing: [Int]) throws -> Field? {
            let name = try string()
            if name == "None" { return nil }
            let type = try string()
            let lengthOffset = cursor
            let length = try int32()
            guard !name.isEmpty, type.hasSuffix("Property"), length >= 0,
                  try int32() == 0 else { throw Failure.malformed }
            var detail: String?
            var boolOffset: Int?
            switch type {
            case "StructProperty":
                detail = try string()
                try skip(16)
            case "BoolProperty":
                boolOffset = cursor
                guard length == 0, try number(UInt8.self) <= 1 else { throw Failure.malformed }
            case "ArrayProperty", "SetProperty", "ByteProperty", "EnumProperty":
                detail = try string()
            case "MapProperty":
                _ = try string()
                _ = try string()
            case "Int8Property", "Int16Property", "IntProperty", "Int64Property",
                 "UInt16Property", "UInt32Property", "UInt64Property", "FloatProperty", "DoubleProperty",
                 "StrProperty", "NameProperty", "TextProperty", "ObjectProperty", "ClassProperty",
                 "SoftObjectProperty", "SoftClassProperty", "WeakObjectProperty", "LazyObjectProperty",
                 "InterfaceProperty": break
            default: throw Failure.unsupported
            }
            switch try number(UInt8.self) {
            case 0: break
            case 1: try skip(16)
            default: throw Failure.malformed
            }
            guard length <= remaining else { throw Failure.malformed }
            return Field(archiveID: archiveID, name: name, type: type, detail: detail, payload: cursor..<(cursor + length),
                         boolOffset: boolOffset, lengthOffsets: enclosing + [lengthOffset])
        }

        mutating func record(enclosing: [Int]) throws -> Record {
            var fields: [String: Field] = [:]
            while true {
                let start = cursor
                guard let tag = try field(enclosing: enclosing) else {
                    return Record(archiveID: archiveID, fields: fields, terminator: start, lengthOffsets: enclosing)
                }
                guard fields.count < 65_536, fields.updateValue(tag, forKey: tag.name) == nil else {
                    throw Failure.malformed
                }
                cursor = tag.payload.upperBound
            }
        }
    }
}
