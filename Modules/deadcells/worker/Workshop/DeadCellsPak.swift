import Foundation
import zlib

struct WorkshopError: Error, CustomStringConvertible {
    let description: String
    init(_ detail: String) { description = detail }
}

/// Read only the directory and requested asset, never the entire installed res.pak.
struct DeadCellsPak {
    private let file: FileHandle
    private let start: UInt64
    private let entries: [String: Entry]

    private struct Entry {
        let offset: UInt64
        let length: Int
        let checksum: UInt32
    }

    private struct Directory {
        let bytes: Data
        var index = 0
        var entries = [String: Entry]()

        mutating func take(_ count: Int) throws -> Data {
            guard index + count <= bytes.count else { throw WorkshopError("Truncated PAK header.") }
            defer { index += count }
            return bytes[index..<(index + count)]
        }

        mutating func read<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            try take(MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
        }

        mutating func entry(parent: String, size: UInt64, depth: Int) throws {
            let count = try read(UInt8.self)
            let rawName = try take(Int(count))
            let flags = try read(UInt8.self)
            guard depth <= 32, flags <= 3, let name = String(data: rawName, encoding: .utf8),
                  !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else {
                throw WorkshopError("Invalid entry in Dead Cells archive.")
            }
            guard depth == 0 ? name.isEmpty && flags == 1 : !name.isEmpty else {
                throw WorkshopError("Invalid PAK root or entry name.")
            }
            let path = parent.isEmpty ? name : "\(parent)/\(name)"
            if flags & 1 != 0 {
                let children = try read(UInt32.self)
                guard children <= 200_000 else { throw WorkshopError("Invalid PAK directory size.") }
                for _ in 0..<children { try entry(parent: path, size: size, depth: depth + 1) }
            } else {
                let offset = try flags & 2 != 0 ? read(UInt64.self) : UInt64(read(UInt32.self))
                let length = try read(UInt32.self)
                let checksum = try read(UInt32.self)
                guard offset <= size, UInt64(length) <= size - offset, entries[path] == nil else {
                    throw WorkshopError("Invalid PAK file offset or duplicate entry.")
                }
                entries[path] = Entry(offset: offset, length: Int(length), checksum: checksum)
            }
        }
    }

    init(_ url: URL) throws {
        let source = try FileHandle(forReadingFrom: url)
        var prefix = Directory(bytes: try source.read(upToCount: 12) ?? Data())
        let tag = try prefix.take(3)
        let version = try prefix.read(UInt8.self)
        let start = try UInt64(prefix.read(UInt32.self))
        let size = try UInt64(prefix.read(UInt32.self))
        let length = try source.seekToEnd()
        guard tag == Data("PAK".utf8), version <= 1, (16...16 * 1024 * 1024).contains(start),
              start + size == length else {
            throw WorkshopError("Unsupported Dead Cells asset archive.")
        }
        try source.seek(toOffset: 12)
        var directory = Directory(bytes: try source.read(upToCount: Int(start) - 12) ?? Data())
        if version == 1 { _ = try directory.take(64) }
        try directory.entry(parent: "", size: size, depth: 0)
        guard directory.bytes.dropFirst(directory.index) == Data("DATA".utf8) else {
            throw WorkshopError("Invalid PAK directory length.")
        }
        self.file = source
        self.start = start
        entries = directory.entries
    }

    private static func checksum(_ bytes: Data) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(adler32(1, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count))) }
    }

    func contains(_ name: String) -> Bool { entries[name] != nil }

    func read(_ name: String) throws -> Data {
        guard let entry = entries[name] else { throw WorkshopError("Missing game asset \(name).") }
        guard entry.length <= 64 * 1024 * 1024 else { throw WorkshopError("Game asset is too large.") }
        try file.seek(toOffset: start + entry.offset)
        let data = try file.read(upToCount: entry.length) ?? Data()
        guard data.count == entry.length, Self.checksum(data) == entry.checksum else {
            throw WorkshopError("Game asset \(name) failed its checksum.")
        }
        return data
    }

    /// Workshop exports always have a single, unstamped root file.
    static func workshop(database: Data) -> Data {
        var result = Data("PAK\0".utf8)
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { result.append(contentsOf: $0) }
        }
        let name = "data.cdb"
        append(UInt32(12 + 6 + 1 + name.utf8.count + 1 + 12 + 4))
        append(UInt32(database.count))
        result.append(contentsOf: [0, 1])
        append(1)
        result.append(UInt8(name.utf8.count))
        result.append(contentsOf: name.utf8)
        result.append(0)
        append(0)
        append(UInt32(database.count))
        append(checksum(database))
        result.append(contentsOf: "DATA".utf8)
        result.append(database)
        return result
    }
}
