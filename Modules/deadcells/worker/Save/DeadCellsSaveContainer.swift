#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import zlib

struct DeadCellsSaveError: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}

/// Dead Cells PC format 1. The checksum covers the header and compressed data;
/// flags other than these six chunks are metadata, not additional size words.
struct DeadCellsSaveContainer {
    private static let header = 59
    private static let chunkOrder = [1, 2, 4, 8, 128, 256]
    private static let maximum = 64 * 1024 * 1024
    let original: Data
    let chunks: [Int: Data]

    private static func checksum(_ data: Data) -> Data {
        var checksum = Insecure.SHA1()
        checksum.update(data: data.prefix(5))
        checksum.update(data: Data(count: 20))
        checksum.update(data: data.dropFirst(25))
        return Data(checksum.finalize())
    }

    init(_ raw: Data) throws {
        guard raw.count >= Self.header, raw.starts(with: [0xde, 0xad, 0xce, 0x11, 1]) else {
            throw DeadCellsSaveError("Expected a PC Dead Cells save (format 1).")
        }
        guard raw.dropFirst(5).prefix(20) == Self.checksum(raw) else {
            throw DeadCellsSaveError("Dead Cells save checksum does not match.")
        }
        let flags = raw.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 55, as: UInt32.self))) }
        guard flags & ~0x1ff == 0, flags & 1 != 0 else { throw DeadCellsSaveError("Unsupported Dead Cells save flags.") }
        let body = try Self.inflateBody(raw.dropFirst(Self.header))
        var cursor = 0
        var chunks = [Int: Data]()
        for bit in Self.chunkOrder where flags & bit != 0 {
            guard cursor + 4 <= body.count else { throw DeadCellsSaveError("Truncated Dead Cells chunk size.") }
            let size = body.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))) }
            cursor += 4
            guard cursor + size <= body.count else { throw DeadCellsSaveError("Truncated Dead Cells chunk.") }
            chunks[bit] = body.subdata(in: cursor..<(cursor + size))
            cursor += size
        }
        guard cursor == body.count else { throw DeadCellsSaveError("Unrecognized bytes follow the Dead Cells chunks.") }
        self.chunks = chunks
        original = raw
    }

    func encoded(replacing changes: [Int: Data]) throws -> Data {
        guard changes.keys.allSatisfy({ chunks[$0] != nil }) else {
            throw DeadCellsSaveError("Cannot insert an absent save chunk.")
        }
        if changes.allSatisfy({ chunks[$0.key] == $0.value }) { return original }
        var body = Data()
        for bit in Self.chunkOrder {
            guard let data = changes[bit] ?? chunks[bit] else { continue }
            guard body.count + 4 + data.count <= Self.maximum else {
                throw DeadCellsSaveError("Edited save exceeds the maximum payload size.")
            }
            withUnsafeBytes(of: UInt32(data.count).littleEndian) { body.append(contentsOf: $0) }
            body.append(data)
        }
        var count = compressBound(UInt(body.count))
        var compressed = Data(count: Int(count))
        let result = compressed.withUnsafeMutableBytes { target in
            body.withUnsafeBytes { source in
                compress2(target.bindMemory(to: Bytef.self).baseAddress, &count,
                          source.bindMemory(to: Bytef.self).baseAddress, UInt(source.count), Z_BEST_COMPRESSION)
            }
        }
        guard result == Z_OK else { throw DeadCellsSaveError("Failed to compress Dead Cells save.") }
        var raw = Data(original.prefix(Self.header))
        raw.append(compressed.prefix(Int(count)))
        raw.replaceSubrange(5..<25, with: Self.checksum(raw))
        return raw
    }

    private static func inflateBody(_ input: Data) throws -> Data {
        let invalid = DeadCellsSaveError("Invalid Dead Cells save compression.")
        let length = DeadCellsSaveError("Invalid Dead Cells compressed payload length.")
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
        defer { inflateEnd(&stream) }
        return try input.withUnsafeBytes { source in
            guard let size = UInt32(exactly: source.count) else { throw length }
            stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = size
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let status = buffer.withUnsafeMutableBufferPointer { output in
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(output.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = buffer.count - Int(stream.avail_out)
                guard data.count + produced <= maximum else { throw length }
                data.append(contentsOf: buffer.prefix(produced))
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { throw length }
                    return data
                }
                if status == Z_BUF_ERROR { throw length }
                guard status == Z_OK else { throw invalid }
            }
        }
    }
}
