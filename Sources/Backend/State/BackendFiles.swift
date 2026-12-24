import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

package enum BackendStorageError: Error, Equatable {
    case malformed
    case unsupportedVersion(Int)
    case oversizedVersion
    case fileChanged
}

/// Same lock inodes and publication protocol as core.persistence and core.runtime_recovery.
package enum BackendFiles {
    private static func failure() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    package static func withLock<T>(at lock: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(lock.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw failure() }
        return try body()
    }

    package static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    package static func syncDirectory(_ directory: URL) {
        // Publication has already succeeded. A filesystem may not support directory sync.
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
        if fd >= 0 {
            fsync(fd)
            close(fd)
        }
    }

    package static func write(
        _ data: Data, to url: URL, exclusive: Bool = false, beforeReplace: () throws -> Void = {}
    ) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var pattern = directory.appendingPathComponent(".\(url.lastPathComponent).XXXXXX").path.utf8CString
        let fd = pattern.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw failure() }
        let temporary = String(decoding: pattern.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
        defer { unlink(temporary) }
        do {
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
        }
        try beforeReplace()
        let result = exclusive ? link(temporary, url.path) : rename(temporary, url.path)
        guard result == 0 else { throw failure() }
        syncDirectory(directory)
    }

    package static func quarantine(_ url: URL) throws {
        let date = Date().ISO8601Format().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
        let destination = url.appendingPathExtension("corrupt-\(date)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.moveItem(at: url, to: destination)
        syncDirectory(url.deletingLastPathComponent())
    }

    package static func json(_ data: Data) throws -> [String: Any] {
        let value: Any
        do { value = try TrainerJSON.request(with: data) }
        catch { throw BackendStorageError.malformed }
        guard let document = value as? [String: Any] else {
            throw BackendStorageError.malformed
        }
        return document
    }

    package static func isFloat(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFNumberIsFloatType(number)
        #else
        return ["f", "d"].contains(String(cString: number.objCType))
        #endif
    }

    // Foundation will otherwise bridge true or 1.0 to an Int.
    package static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        guard !isFloat(number) else { return nil }
        return Int(exactly: number)
    }

    package static func schemaVersion(_ document: [String: Any], missing: Int = 0) throws -> Int {
        guard let raw = document["schemaVersion"] else { return missing }
        return try version(raw)
    }

    /// The version of a document written by a later release, or nil if this release may read it.
    package static func newerVersion(of document: [String: Any], than current: Int, missing: Int = 0) throws -> String? {
        do {
            let version = try schemaVersion(document, missing: missing)
            return version > current ? String(version) : nil
        } catch BackendStorageError.oversizedVersion {
            return document["schemaVersion"].map { "\($0)" }
        }
    }

    package static func version(_ raw: Any) throws -> Int {
        if let value = integer(raw), value >= 0 { return value }
        // Python accepts integers wider than Int and UInt64. Never mistake
        // their floating bridge for a missing key or quarantine future data.
        if let value = raw as? NSNumber, value.doubleValue >= Double(Int.max) {
            throw BackendStorageError.oversizedVersion
        }
        throw BackendStorageError.malformed
    }
}
