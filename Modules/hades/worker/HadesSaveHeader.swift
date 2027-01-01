import Foundation
import zlib

// SGB1 format credit: see data/SAVE_FORMAT_NOTICE.md.
func invalidSave(_ reason: String, key: String = "invalidFormat") -> SaveFailure {
    SaveFailure("save_editor_invalid", "hades.saveEditor.error." + key, reason)
}

extension Data {
    var hadesAdler: UInt32 {
        withUnsafeBytes { UInt32(adler32(1, $0.bindMemory(to: Bytef.self).baseAddress, uInt(count))) }
    }
}

struct HadesSaveReader {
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
}

/// The uncompressed start of a save. Backup names read only this; the editor
/// continues with the reader at the compressed block.
struct HadesSaveHeader {
    static let version: UInt32 = 16
    static let limit = 0x4000
    static let blockLimit = 0x2fc000
    static let fileLimit = limit + blockLimit + 4

    var timestamp: UInt64
    var location: Data
    var completedRuns, accumulatedMetaPoints, activeShrinePoints: UInt32
    var easyMode, hardMode: UInt8
    var notable: [Data]
    var map, nextMap: Data

    static func read(_ bytes: Data) throws -> (header: HadesSaveHeader, reader: HadesSaveReader) {
        guard bytes.count <= fileLimit, bytes.starts(with: "SGB1".utf8)
        else { throw invalidSave("Invalid Hades container") }
        var reader = HadesSaveReader(bytes: bytes, position: 4)
        guard try reader.number() == bytes.dropFirst(8).hadesAdler else {
            throw invalidSave("Checksum mismatch", key: "checksumMismatch")
        }
        guard try reader.number() == version else {
            throw invalidSave("Expected Hades v16", key: "unsupportedVersion")
        }
        let timestamp: UInt64 = try reader.number(), location = try reader.sized()
        let runs: UInt32 = try reader.number(), points: UInt32 = try reader.number(), shrine: UInt32 = try reader.number()
        let easy: UInt8 = try reader.number(), hard: UInt8 = try reader.number()
        let count = Int(try reader.number() as UInt32)
        guard count * 4 <= min(limit, reader.remaining) else { throw invalidSave("Invalid notable count") }
        let notable = try (0..<count).map { _ in try reader.sized() }
        let header = try HadesSaveHeader(timestamp: timestamp, location: location, completedRuns: runs,
                                         accumulatedMetaPoints: points, activeShrinePoints: shrine,
                                         easyMode: easy, hardMode: hard, notable: notable,
                                         map: reader.sized(), nextMap: reader.sized())
        guard reader.position < limit else { throw invalidSave("Oversize header") }
        return (header, reader)
    }

    /// The region's id in the game's Codex, or nil when the header does not settle on one.
    /// The location is the text id of the region. Without a known one, both room names must agree.
    var region: String? {
        if let id = Self.locations[String(decoding: location, as: UTF8.self)] { return id }
        let rooms = [map, nextMap].filter { !$0.isEmpty }.map { Self.region(room: String(decoding: $0, as: UTF8.self)) }
        guard let region = rooms.first, rooms.allSatisfy({ $0 == region }) else { return nil }
        return region
    }

    private static let locations = [
        "Location_Home": "DeathArea", "Location_Tartarus": "Tartarus", "Location_Asphodel": "Asphodel",
        "Location_Elysium": "Elysium", "Location_Styx": "Styx", "Location_Surface": "Surface",
        "Location_Secret": "Secrets", "Location_Challenge": "Challenge"
    ]

    private static func region(room: String) -> String? {
        switch room {
        case "DeathArea", "RoomPreRun": return "DeathArea"
        case "RoomOpening": return "Tartarus"
        case "CharonFight01": return "Challenge"
        // The final fight takes place beyond the Temple of Styx.
        case "D_Boss01": return nil
        default:
            let prefixes = [("A_", "Tartarus"), ("B_", "Asphodel"), ("C_", "Elysium"), ("D_", "Styx"), ("E_", "Surface"),
                            ("RoomSecret", "Secrets"), ("RoomChallenge", "Challenge")]
            return prefixes.first { room.hasPrefix($0.0) }?.1
        }
    }
}
