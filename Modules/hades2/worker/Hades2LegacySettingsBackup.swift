import CryptoKit
import Darwin
import Foundation

/// Preserve the last published format while the legacy root still owns it.
enum Hades2LegacySettingsBackup {
    struct Failure: Error { let cause: Error }

    private static let release = "v0.5.1"
    private static let preference = "desired-state.json"
    private static let profiles = "profiles"
    private static let manifestName = "manifest.json"

    private struct Entry: Codable, Equatable {
        let path: String
        let sha256: String?
    }

    private struct Manifest: Codable, Equatable {
        let release: String
        let preferencesSHA256: String?
        let profileEntries: [Entry]?

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(release, forKey: .release)
            try fields.encode(preferencesSHA256, forKey: .preferencesSHA256)
            try fields.encode(profileEntries, forKey: .profileEntries)
        }
    }

    /// Called under the migration's old preference lock before publishing a
    /// marker or moving a profile. The previous app must be closed.
    static func preserve(in root: URL, original: Data?) throws {
        do { try publish(in: root, original: original) }
        catch { throw Failure(cause: error) }
    }

    private static func publish(in root: URL, original: Data?) throws {
        guard try isLegacy(root, original: original) else { return }
        let directory = root.appendingPathComponent("legacy-hades2-settings", isDirectory: true)
        if let existing = try kind(directory), existing != .typeDirectory {
            throw BackendStorageError.malformed
        }
        let backup = directory.appendingPathComponent(release, isDirectory: true)
        if let existing = try kind(backup) {
            guard existing == .typeDirectory else { throw BackendStorageError.malformed }
            let record = try JSONDecoder().decode(Manifest.self, from: bytes(backup.appendingPathComponent(manifestName)))
            guard try record == inspect(backup),
                  try isLegacy(backup, original: record.preferencesSHA256 == nil
                    ? nil : bytes(backup.appendingPathComponent(preference)))
            else { throw BackendStorageError.malformed }
            return
        }

        let originalHash = original.map(digest)
        let expected = try Manifest(release: release, preferencesSHA256: originalHash,
                                    profileEntries: entries(in: root))
        let staging = directory.appendingPathComponent(".\(release)-\(UUID().uuidString)", isDirectory: true)
        let fs = FileManager.default
        try fs.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { _ = try? fs.removeItem(at: staging) }
        if let original {
            try BackendFiles.write(original, to: staging.appendingPathComponent(preference), exclusive: true)
        }
        if let entries = expected.profileEntries {
            try fs.createDirectory(at: staging.appendingPathComponent(profiles), withIntermediateDirectories: false)
            for entry in entries {
                let relative = "\(profiles)/\(entry.path)"
                let target = staging.appendingPathComponent(relative)
                if entry.sha256 == nil {
                    try fs.createDirectory(at: target, withIntermediateDirectories: false)
                } else {
                    try BackendFiles.write(bytes(root.appendingPathComponent(relative)), to: target, exclusive: true)
                }
            }
            // Empty directories have no file write to synchronize their parents.
            for entry in entries.reversed() where entry.sha256 == nil {
                BackendFiles.syncDirectory(staging.appendingPathComponent("\(profiles)/\(entry.path)"))
            }
            BackendFiles.syncDirectory(staging.appendingPathComponent(profiles))
        }
        guard try inspect(staging) == expected, try entries(in: root) == expected.profileEntries else {
            throw BackendStorageError.fileChanged
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try BackendFiles.write(encoder.encode(expected), to: staging.appendingPathComponent(manifestName), exclusive: true)
        guard renamex_np(staging.path, backup.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        BackendFiles.syncDirectory(directory)
        BackendFiles.syncDirectory(root)
    }

    private static func isLegacy(_ root: URL, original: Data?) throws -> Bool {
        // These are the ranges actually read by the published v0.5.1 worker.
        if let original, let version = try? BackendFiles.schemaVersion(BackendFiles.json(original)),
           (0...11).contains(version) { return true }
        let directory = root.appendingPathComponent(profiles, isDirectory: true)
        guard let folder = try kind(directory) else { return false }
        guard folder == .typeDirectory else { throw BackendStorageError.malformed }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where url.pathExtension == "json" {
            let data = try bytes(url)
            guard let record = try? BackendFiles.json(data), let version = try? BackendFiles.schemaVersion(record),
                  (3...6).contains(version), record["desired"] is [String: Any] else { continue }
            if version <= 4 || ((0...11).contains(BackendFiles.integer(record["desiredSchemaVersion"]) ?? -1)) {
                return true
            }
        }
        return false
    }

    private static func kind(_ url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private static func bytes(_ url: URL) throws -> Data {
        guard try kind(url) == .typeRegular, let data = try BackendFiles.read(url) else {
            throw BackendStorageError.malformed
        }
        return data
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func inspect(_ root: URL) throws -> Manifest {
        let pref = root.appendingPathComponent(preference)
        let hash = try kind(pref) == nil ? nil : digest(bytes(pref))
        return try Manifest(release: release, preferencesSHA256: hash, profileEntries: entries(in: root))
    }

    private static func entries(in root: URL) throws -> [Entry]? {
        let directory = root.appendingPathComponent(profiles, isDirectory: true)
        guard let folder = try kind(directory) else { return nil }
        guard folder == .typeDirectory else { throw BackendStorageError.malformed }
        var tree = [Entry]()
        func collect(_ parent: URL, prefix: String) throws {
            for url in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                let path = prefix + url.lastPathComponent
                if try kind(url) == .typeDirectory {
                    tree.append(Entry(path: path, sha256: nil))
                    try collect(url, prefix: path + "/")
                } else {
                    try tree.append(Entry(path: path, sha256: digest(bytes(url))))
                }
            }
        }
        try collect(directory, prefix: "")
        return tree.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }
}
