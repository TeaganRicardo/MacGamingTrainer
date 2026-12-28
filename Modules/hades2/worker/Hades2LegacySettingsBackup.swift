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
    /// Called under the migration's old preference lock before publishing a
    /// marker or moving a profile. The previous app must be closed.
    static func preserve(in root: URL, original: Data?) throws {
        do { try publish(in: root, original: original) }
        catch { throw Failure(cause: error) }
    }

    private static func publish(in root: URL, original: Data?) throws {
        guard let format = try sourceFormat(root, original: original) else { return }
        let directory = root.appendingPathComponent("legacy-hades2-settings", isDirectory: true)
        let backup = directory.appendingPathComponent(format.rawValue, isDirectory: true)
        let snapshot = PrivateSettingsSnapshot(root: root, backup: backup, preference: preference, release: format.release)
        func compatible(_ folder: URL, _ saved: Data?) throws -> Bool {
            try sourceFormat(folder, original: saved) == format
        }
        if try snapshot.validateExisting(compatible) { return }
        try snapshot.publish(original: original, compatible: compatible)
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
        if let folder = try PrivateSettingsSnapshot.kind(directory) {
            guard folder == .typeDirectory else { throw BackendStorageError.malformed }
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where url.pathExtension == "json" {
                if publishedProfile(try PrivateSettingsSnapshot.bytes(url), file: url.lastPathComponent) {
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
              clean.utf8.elementsEqual(name.utf8), String(PrivateSettingsSnapshot.digest(Data(name.utf8)).prefix(24)) + ".json" == file,
              let updated = record["updatedAt"] as? String, (1...128).contains(updated.unicodeScalars.count),
              updated.unicodeScalars.allSatisfy({ $0.value >= 32 })
        else { return false }
        // Profiles 3 and 4 infer the nested version; version 3 also migrates
        // integer shortcut bindings. Later documents carry their own version.
        if version != 3, let shortcuts = record["shortcuts"], !(shortcuts is [String: Any]) { return false }
        return version <= 4 || (0...11).contains(BackendFiles.integer(record["desiredSchemaVersion"]) ?? -1)
    }

}
