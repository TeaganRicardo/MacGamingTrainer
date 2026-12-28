#if canImport(Darwin)
import CryptoKit
import Darwin
#else
import Glibc
import MGTLinuxWorker
#endif
import Foundation

/// Immutable private settings backup. The caller supplies its eligibility,
/// release label, preference filename and migration lock; this never restores,
/// interprets a profile or changes the live settings.
struct PrivateSettingsSnapshot {
    let root: URL
    let backup: URL
    let preference: String
    let release: String?
    private static let profiles = "profiles"
    private static let manifestName = "manifest.json"

    private struct Entry: Codable, Equatable {
        let path: String
        let sha256: String? // omit for directories, including empty ones
    }

    private struct Manifest: Codable, Equatable {
        let release: String?
        let preferencesSHA256: String?
        let profileEntries: [Entry]?

        // Preserve the legacy envelope's explicit nulls, not omitted members.
        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(release, forKey: .release)
            try fields.encode(preferencesSHA256, forKey: .preferencesSHA256)
            try fields.encode(profileEntries, forKey: .profileEntries)
        }
    }

    static func kind(_ url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func bytes(_ url: URL) throws -> Data {
        // Do not read a symbolic link, special file or directory as a profile.
        guard try kind(url) == .typeRegular else { throw BackendStorageError.malformed }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw BackendStorageError.malformed
        }
        return try file.readToEnd() ?? Data()
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var directory: URL { backup.deletingLastPathComponent() }

    func preferenceBytes(in folder: URL) throws -> Data? {
        let url = folder.appendingPathComponent(preference)
        return try Self.kind(url) == nil ? nil : Self.bytes(url)
    }

    /// An already committed archive wins. Inspect its own contents rather
    /// than comparing them to today's (possibly already migrated) settings.
    func validateExisting(_ compatible: (URL, Data?) throws -> Bool = { _, _ in true }) throws -> Bool {
        if let existing = try Self.kind(directory), existing != .typeDirectory {
            throw BackendStorageError.malformed
        }
        guard let existing = try Self.kind(backup) else { return false }
        guard existing == .typeDirectory else { throw BackendStorageError.malformed }
        let saved = try preferenceBytes(in: backup)
        let record = try JSONDecoder().decode(Manifest.self,
            from: Self.bytes(backup.appendingPathComponent(Self.manifestName)))
        guard record == (try inspect(backup, original: saved)), try compatible(backup, saved) else {
            throw BackendStorageError.malformed
        }
        return true
    }

    /// A backup may deliberately capture an absent preference (e.g. when
    /// the live path contains a relocation marker). The caller chooses this
    /// policy and, if necessary, verifies its current original bytes.
    func publish(original: Data?, sourceStillCurrent: () throws -> Bool = { true },
                 compatible: (URL, Data?) throws -> Bool) throws {
        let expected = try inspect(root, original: original)
        let fs = FileManager.default
        try fs.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try Self.kind(directory) == .typeDirectory else { throw BackendStorageError.malformed }
        let staging = directory.appendingPathComponent(".\(backup.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
        // Only clean up the private directory actually created by this call.
        guard mkdir(staging.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = try? fs.removeItem(at: staging) }
        if let original {
            try BackendFiles.write(original, to: staging.appendingPathComponent(preference), exclusive: true)
        }
        let profiles = Self.profiles
        if let entries = expected.profileEntries {
            try fs.createDirectory(at: staging.appendingPathComponent(profiles), withIntermediateDirectories: false)
            for entry in entries {
                let relative = "\(profiles)/\(entry.path)"
                let target = staging.appendingPathComponent(relative)
                if entry.sha256 == nil {
                    try fs.createDirectory(at: target, withIntermediateDirectories: false)
                } else {
                    try BackendFiles.write(Self.bytes(root.appendingPathComponent(relative)), to: target, exclusive: true)
                }
            }
            // Empty directories have no file synchronization of their own.
            for entry in entries.reversed() where entry.sha256 == nil {
                BackendFiles.syncDirectory(staging.appendingPathComponent("\(profiles)/\(entry.path)"))
            }
            BackendFiles.syncDirectory(staging.appendingPathComponent(profiles))
        }
        let saved = try preferenceBytes(in: staging)
        guard try inspect(staging, original: saved) == expected,
              try compatible(staging, saved),
              try entries(in: root) == expected.profileEntries,
              try sourceStillCurrent() else { throw BackendStorageError.fileChanged }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try BackendFiles.write(encoder.encode(expected), to: staging.appendingPathComponent(Self.manifestName), exclusive: true)
        // No check-then-replace fallback: preserve any pre-existing archive.
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        #if canImport(Darwin)
        let result = renameatx_np(fd, staging.lastPathComponent, fd, backup.lastPathComponent, UInt32(RENAME_EXCL))
        #else
        let result = mgt_renameat(fd, staging.lastPathComponent, backup.lastPathComponent, 0)
        #endif
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        BackendFiles.syncDirectory(directory)
        BackendFiles.syncDirectory(root)
    }

    private func inspect(_ folder: URL, original: Data?) throws -> Manifest {
        try Manifest(release: release, preferencesSHA256: original.map(Self.digest), profileEntries: entries(in: folder))
    }

    private func entries(in folder: URL) throws -> [Entry]? {
        let profiles = folder.appendingPathComponent(Self.profiles, isDirectory: true)
        guard let existing = try Self.kind(profiles) else { return nil }
        guard existing == .typeDirectory else { throw BackendStorageError.malformed }
        var tree: [Entry] = []
        func collect(_ parent: URL, prefix: String) throws {
            for url in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                let path = prefix + url.lastPathComponent
                if try Self.kind(url) == .typeDirectory {
                    tree.append(Entry(path: path, sha256: nil))
                    try collect(url, prefix: path + "/")
                } else {
                    tree.append(Entry(path: path, sha256: Self.digest(try Self.bytes(url))))
                }
            }
        }
        try collect(profiles, prefix: "")
        return tree.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }
}
