import Foundation
import zlib

/// SGB1 format credit: see backend/SAVE_FORMAT_NOTICE.md. Snapshot names read the
/// checked header only; the editor continues at the compressed payload length.
struct Hades2SaveHeader {
    static let maxTextBytes = 1024 * 1024

    static let versions: ClosedRange<UInt16> = 0x11...0x12
    let version: UInt16
    let flags: UInt16
    let scalarRanges: [String: Range<Int>]
    let timestamp: UInt64
    let location: String
    let completedRuns: UInt32
    let metaPoints: UInt32
    let shrinePoints: UInt32
    let grasp: UInt32
    let cosmeticsSlot: Range<Int>
    let cosmetics: UInt32?
    let easyMode: UInt8
    let hardMode: UInt8
    let notableCountOffset: Int
    let notable: [String]
    let mapName: String
    let nextMapName: String
    let payloadOffset: Int

    // Index by position, not spelling: equal names are separate physical fields.
    func notableRange(_ index: Int) -> Range<Int> {
        let start = notable.prefix(index).reduce(notableCountOffset + 4) { $0 + 4 + $1.utf8.count }
        return start..<(start + 4 + notable[index].utf8.count)
    }

    enum Failure: Error { case format, checksum, unsupportedVersion }

    static func declaredVersion(_ bytes: Data) -> UInt16? {
        guard bytes.count >= 10, bytes.starts(with: "SGB1".utf8) else { return nil }
        return bytes.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt16.self)) }
    }

    init(_ bytes: Data) throws {
        guard (12...64 * 1024 * 1024).contains(bytes.count), bytes.starts(with: "SGB1".utf8) else {
            throw Failure.format
        }
        var cursor = 4
        var ranges = [String: Range<Int>]()
        func number<N: FixedWidthInteger>(_ field: String? = nil) throws -> N {
            if let field { ranges[field] = cursor..<(cursor + MemoryLayout<N>.size) }
            guard bytes.count - cursor >= MemoryLayout<N>.size else { throw Failure.format }
            defer { cursor += MemoryLayout<N>.size }
            return N(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: N.self) })
        }
        func text(_ field: String? = nil) throws -> String {
            let offset = cursor
            let size: UInt32 = try number()
            guard size <= Self.maxTextBytes, Int(size) <= bytes.count - cursor else { throw Failure.format }
            let start = bytes.startIndex + cursor
            cursor += Int(size)
            guard let value = String(data: bytes[start..<(start + Int(size))], encoding: .utf8) else {
                throw Failure.format
            }
            if let field { ranges[field] = offset..<cursor }
            return value
        }

        let checksum: UInt32 = try number()
        let actual = bytes.withUnsafeBytes { raw in
            adler32(1, raw.bindMemory(to: UInt8.self).baseAddress! + 8, UInt32(bytes.count - 8))
        }
        guard actual == checksum else { throw Failure.checksum }
        version = try number("game_version")
        guard Self.versions.contains(version) else { throw Failure.unsupportedVersion }
        flags = try number("save_flags")
        timestamp = try number("timestamp")
        location = try text("location")
        completedRuns = try number("completed_runs")
        metaPoints = try number("accumulated_meta_points")
        shrinePoints = try number("active_shrine_points")
        grasp = try number("meta_upgrade_level")
        let slot = cursor
        cosmetics = version == 0x12 ? try number("cosmetics_points") : nil
        cosmeticsSlot = slot..<cursor
        easyMode = try number("easy_mode")
        hardMode = try number("hard_mode")
        notableCountOffset = cursor
        let count: UInt32 = try number()
        guard count <= 1_000_000, count <= (bytes.count - cursor) / 4 else { throw Failure.format }
        notable = try (0..<count).map { _ in try text() }
        mapName = try text("map_name")
        nextMapName = try text("next_map_name")
        scalarRanges = ranges
        payloadOffset = cursor
    }
}
