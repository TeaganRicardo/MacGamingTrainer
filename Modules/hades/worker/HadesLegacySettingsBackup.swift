#if canImport(Darwin)
import CryptoKit
#endif
import Foundation

/// Preserve the last published Hades I format before a newer writer makes it
/// unreadable. Only preferences and profiles participate; this never restores.
enum HadesLegacySettingsBackup {
    private static let release = "v0.5.1"
    private static let preference = "preferences.json"
    private static let profiles = "profiles"
    private static let manifestName = "manifest.json"

    private struct Entry: Codable, Equatable {
        let path: String
        let sha256: String? // absent for directories, including empty ones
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

    static func preserve(in home: URL) throws {
        // Both current writers check this before publishing an incompatible
        // document. The old release must be closed during a version switch.
        try BackendFiles.withLock(at: home.appendingPathComponent(".legacy-settings.lock")) {
            guard try legacyData(in: home) else { return }
            let directory = home.appendingPathComponent("legacy-settings", isDirectory: true)
            if let existing = try kind(directory), existing != .typeDirectory {
                throw BackendStorageError.malformed
            }
            let backup = directory.appendingPathComponent(release, isDirectory: true)
            if let existing = try kind(backup) {
                guard existing == .typeDirectory,
                      let bytes = try BackendFiles.read(backup.appendingPathComponent(manifestName)),
                      try JSONDecoder().decode(Manifest.self, from: bytes) == inspect(backup)
                else { throw BackendStorageError.malformed }
                return
            }

            let expected = try inspect(home)
            let staging = directory.appendingPathComponent(".\(release)-\(UUID().uuidString)", isDirectory: true)
            let fs = FileManager.default
            try fs.createDirectory(at: staging, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            defer { _ = try? fs.removeItem(at: staging) }
            if expected.preferencesSHA256 != nil {
                try copy(preference, from: home, to: staging)
            }
            if let entries = expected.profileEntries {
                try fs.createDirectory(at: staging.appendingPathComponent(profiles), withIntermediateDirectories: false)
                for entry in entries {
                    let relative = "\(profiles)/\(entry.path)"
                    if entry.sha256 == nil {
                        try fs.createDirectory(at: staging.appendingPathComponent(relative), withIntermediateDirectories: false)
                    } else {
                        try copy(relative, from: home, to: staging)
                    }
                }
            }
            guard try inspect(staging) == expected, try inspect(home) == expected else {
                throw BackendStorageError.fileChanged
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try BackendFiles.write(encoder.encode(expected), to: staging.appendingPathComponent(manifestName))
            try fs.moveItem(at: staging, to: backup)
            BackendFiles.syncDirectory(directory)
            BackendFiles.syncDirectory(home)
        }
    }

    private static func kind(_ url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private static func bytes(_ url: URL) throws -> Data {
        // Do not follow profiles that point outside the owned directory.
        guard try kind(url) == .typeRegular, let data = try BackendFiles.read(url) else {
            throw BackendStorageError.malformed
        }
        return data
    }

    private static func isLegacy(_ data: Data) -> Bool {
        do { return try BackendFiles.schemaVersion(BackendFiles.json(data)) == 1 }
        catch { return false } // An unreadable envelope isn't a v0.5.1 rollback candidate.
    }

    private static func legacyData(in home: URL) throws -> Bool {
        let prefs = home.appendingPathComponent(preference)
        let directory = home.appendingPathComponent(profiles, isDirectory: true)
        var found = false
        if try kind(prefs) != nil {
            guard try isLegacy(bytes(prefs)) else { return false }
            found = true
        }
        guard let profileKind = try kind(directory) else { return found }
        guard profileKind == .typeDirectory else { throw BackendStorageError.malformed }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where url.pathExtension == "json" {
            guard try isLegacy(bytes(url)) else { return false }
            found = true
        }
        return found
    }

    private static func copy(_ relative: String, from source: URL, to target: URL) throws {
        try BackendFiles.write(bytes(source.appendingPathComponent(relative)),
                               to: target.appendingPathComponent(relative), exclusive: true)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func inspect(_ home: URL) throws -> Manifest {
        let prefs = home.appendingPathComponent(preference)
        let directory = home.appendingPathComponent(profiles, isDirectory: true)
        let prefDigest = try kind(prefs) == nil ? nil : digest(bytes(prefs))
        var entries: [Entry]?
        if let profileKind = try kind(directory) {
            guard profileKind == .typeDirectory else { throw BackendStorageError.malformed }
            var tree: [Entry] = []
            func collect(_ parent: URL, prefix: String) throws {
                for url in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                    let path = prefix + url.lastPathComponent
                    if try kind(url) == .typeDirectory {
                        tree.append(Entry(path: path, sha256: nil))
                        try collect(url, prefix: path + "/")
                    } else {
                        tree.append(Entry(path: path, sha256: try digest(bytes(url))))
                    }
                }
            }
            try collect(directory, prefix: "")
            entries = tree.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        }
        return Manifest(release: release, preferencesSHA256: prefDigest, profileEntries: entries)
    }
}
