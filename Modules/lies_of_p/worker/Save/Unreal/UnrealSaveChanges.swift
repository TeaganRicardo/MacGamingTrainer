import Foundation

extension UnrealTaggedSave {
    /// Queue every patch against the immutable baseline. A variable-size edit
    /// adjusts each containing size once, even when siblings change together.
    struct Changes {
        private let archive: UnrealTaggedSave
        init(_ archive: UnrealTaggedSave) { self.archive = archive }

        private var patches = [(range: Range<Int>, data: Data)]()
        private var lengths = [Int: Int]()

        private static func little<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }

        private static func ascii(_ value: String) throws -> Data {
            guard !value.isEmpty, value.utf8.count <= 1024,
                  value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw Failure.malformed }
            return little(Int32(value.utf8.count + 1)) + Data(value.utf8) + Data([0])
        }

        private mutating func replace(_ range: Range<Int>, with data: Data, lengths offsets: [Int]) {
            patches.append((range, data))
            let difference = data.count - range.count
            if difference != 0 {
                for offset in offsets { lengths[offset, default: 0] += difference }
            }
        }

        mutating func integer(_ field: Field, _ value: Int32) throws {
            guard field.archiveID == archive.archiveID, field.type == "IntProperty", field.payload.count == 4 else { throw Failure.malformed }
            replace(field.payload, with: Self.little(value), lengths: [])
        }

        mutating func flag(_ field: Field, _ value: Bool) throws {
            guard field.archiveID == archive.archiveID, field.type == "BoolProperty", let offset = field.boolOffset else { throw Failure.malformed }
            replace(offset..<(offset + 1), with: Data([value ? 1 : 0]), lengths: [])
        }

        mutating func enumeration(_ field: Field, _ value: String) throws {
            guard field.archiveID == archive.archiveID, field.type == "EnumProperty", let type = field.detail,
                  value.hasPrefix(type + "::") else { throw Failure.malformed }
            replace(field.payload, with: try Self.ascii(value), lengths: field.lengthOffsets)
        }

        /// UE omits properties equal to their class defaults. The caller owns
        /// the property's schema, type and the meaning of an absent tag.
        mutating func insertInteger(in record: Record, named name: String, value: Int32) throws {
            guard record.archiveID == archive.archiveID, record[name] == nil, name != "None" else { throw Failure.malformed }
            var tag = try Self.ascii(name) + Self.ascii("IntProperty")
            tag.append(Self.little(Int32(4)))
            tag.append(Self.little(Int32(0))) // Array index
            tag.append(0) // No property GUID
            tag.append(Self.little(value))
            replace(record.terminator..<record.terminator, with: tag, lengths: record.lengthOffsets)
        }

        func applying() throws -> Data {
            let source = archive.bytes
            guard !patches.isEmpty else { return source }
            var edits = patches
            for (offset, delta) in lengths {
                guard offset >= 0, offset <= source.count - 4 else { throw Failure.malformed }
                let size = source.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)) }
                guard let newSize = Int32(exactly: Int(size) + delta), newSize >= 0 else { throw Failure.malformed }
                edits.append((offset..<(offset + 4), Self.little(newSize)))
            }
            var output = Data()
            output.reserveCapacity(source.count)
            var cursor = 0
            // The stable sort keeps inserts at the same terminator in schema order.
            for (range, data) in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                guard range.lowerBound >= cursor, range.upperBound <= source.count else { throw Failure.malformed }
                output.append(source[cursor..<range.lowerBound])
                output.append(data)
                cursor = range.upperBound
            }
            output.append(source[cursor...])
            return output
        }
    }
}
