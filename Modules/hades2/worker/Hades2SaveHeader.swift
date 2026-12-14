import Foundation
import zlib

/// SGB1 format credit: see backend/SAVE_FORMAT_NOTICE.md. Snapshot names read the
/// checked header only; the editor continues at the compressed payload length.
struct Hades2SaveHeader {
    let version: UInt16
    let flags: UInt16
    let timestampOffset: Int
    let timestamp: UInt64
    let location: String
    let completedRuns: UInt32
    let metaPoints: UInt32
    let shrinePoints: UInt32
    let grasp: UInt32
    let cosmetics: UInt32?
    let easyMode: UInt8
    let hardMode: UInt8
    let notable: [String]
    let mapName: String
    let nextMapName: String
    let payloadOffset: Int

    enum Failure: Error { case format, checksum, unsupportedVersion }

    init(_ bytes: Data) throws {
        guard (12...64 * 1024 * 1024).contains(bytes.count), bytes.starts(with: "SGB1".utf8) else {
            throw Failure.format
        }
        var cursor = 4
        func number<N: FixedWidthInteger>() throws -> N {
            guard bytes.count - cursor >= MemoryLayout<N>.size else { throw Failure.format }
            defer { cursor += MemoryLayout<N>.size }
            return N(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: N.self) })
        }
        func text() throws -> String {
            let size: UInt32 = try number()
            guard size <= 1024 * 1024, Int(size) <= bytes.count - cursor else { throw Failure.format }
            let start = bytes.startIndex + cursor
            cursor += Int(size)
            guard let value = String(data: bytes[start..<(start + Int(size))], encoding: .utf8) else {
                throw Failure.format
            }
            return value
        }

        let checksum: UInt32 = try number()
        let actual = bytes.withUnsafeBytes { raw in
            adler32(1, raw.bindMemory(to: UInt8.self).baseAddress! + 8, UInt32(bytes.count - 8))
        }
        guard actual == checksum else { throw Failure.checksum }
        version = try number()
        guard version == 0x11 || version == 0x12 else { throw Failure.unsupportedVersion }
        flags = try number()
        timestampOffset = cursor
        timestamp = try number()
        location = try text()
        completedRuns = try number()
        metaPoints = try number()
        shrinePoints = try number()
        grasp = try number()
        cosmetics = version == 0x12 ? try number() : nil
        easyMode = try number()
        hardMode = try number()
        let count: UInt32 = try number()
        guard count <= 1_000_000, count <= (bytes.count - cursor) / 4 else { throw Failure.format }
        notable = try (0..<count).map { _ in try text() }
        mapName = try text()
        nextMapName = try text()
        payloadOffset = cursor
    }
}
