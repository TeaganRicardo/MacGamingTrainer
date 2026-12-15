import CryptoKit
import Darwin
import Foundation

/// Preserve the legacy root before relocation, without labelling a mixed
/// input set as restorable by the published release.
enum Hades2LegacySettingsBackup {
    struct Failure: Error { let cause: Error }

    private enum Format: String {
        case published = "v0.5.1"
        case mixed = "unverified-mixed-source"
        var release: String? { self == .published ? rawValue : nil }
    }
    private static let preference = "desired-state.json"
    private static let profiles = "profiles"
    private static let manifestName = "manifest.json"

    private struct Entry: Codable, Equatable {
        let path: String
        let sha256: String?
    }

    private struct Manifest: Codable, Equatable {
        let release: String?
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
        guard let format = try sourceFormat(root, original: original) else { return }
        let directory = root.appendingPathComponent("legacy-hades2-settings", isDirectory: true)
        if let existing = try kind(directory), existing != .typeDirectory {
            throw BackendStorageError.malformed
        }
        let backup = directory.appendingPathComponent(format.rawValue, isDirectory: true)
        if let existing = try kind(backup) {
            guard existing == .typeDirectory else { throw BackendStorageError.malformed }
            let record = try JSONDecoder().decode(Manifest.self, from: bytes(backup.appendingPathComponent(manifestName)))
            let current = try inspect(backup, format: format)
            let saved = try current.preferencesSHA256 == nil ? nil : bytes(backup.appendingPathComponent(preference))
            guard record == current, try sourceFormat(backup, original: saved) == format else {
                throw BackendStorageError.malformed
            }
            return
        }

        let expected = try Manifest(release: format.release, preferencesSHA256: original.map(digest),
                                    profileEntries: entries(in: root))
        let staging = directory.appendingPathComponent(".\(format.rawValue)-\(UUID().uuidString)", isDirectory: true)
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
        guard try inspect(staging, format: format) == expected,
              try sourceFormat(staging, original: original) == format,
              try entries(in: root) == expected.profileEntries else {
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

    private static func sourceFormat(_ root: URL, original: Data?) throws -> Format? {
        // The published worker can upgrade older schemas in memory, but cannot
        // edit a newer desired document or load a newer profile.
        var compatible = false
        var incompatible = false
        if let original {
            if let version = try? BackendFiles.schemaVersion(BackendFiles.json(original)), (0...11).contains(version) {
                compatible = true
            } else {
                incompatible = true
            }
        }
        let directory = root.appendingPathComponent(profiles, isDirectory: true)
        if let folder = try kind(directory) {
            guard folder == .typeDirectory else { throw BackendStorageError.malformed }
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where url.pathExtension == "json" {
                if publishedProfile(try bytes(url), file: url.lastPathComponent) {
                    compatible = true
                } else {
                    incompatible = true
                }
            }
        }
        return compatible ? (incompatible ? .mixed : .published) : nil
    }

    private static func publishedProfile(_ data: Data, file: String) -> Bool {
        guard let record = try? BackendFiles.json(data), let version = try? BackendFiles.schemaVersion(record),
              (3...6).contains(version), record["desired"] is [String: Any],
              Set(record.keys).isSubset(of: ["schemaVersion", "desiredSchemaVersion", "name", "updatedAt", "desired", "shortcuts"]),
              let name = record["name"] as? String, let clean = try? ProfileStore.name(name),
              clean.utf8.elementsEqual(name.utf8), String(digest(Data(name.utf8)).prefix(24)) + ".json" == file,
              let updated = record["updatedAt"] as? String, (1...128).contains(updated.unicodeScalars.count),
              updated.unicodeScalars.allSatisfy({ $0.value >= 32 })
        else { return false }
        // Profiles 3 and 4 infer the nested version; version 3 also migrates
        // integer shortcut bindings. Later documents carry their own version.
        if version != 3, let shortcuts = record["shortcuts"], !(shortcuts is [String: Any]) { return false }
        return version <= 4 || (0...11).contains(BackendFiles.integer(record["desiredSchemaVersion"]) ?? -1)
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

    private static func inspect(_ root: URL, format: Format) throws -> Manifest {
        let pref = root.appendingPathComponent(preference)
        let hash = try kind(pref) == nil ? nil : digest(bytes(pref))
        return try Manifest(release: format.release, preferencesSHA256: hash, profileEntries: entries(in: root))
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
