import CoreFoundation
import CryptoKit
import Darwin
import Foundation

/// Pre-module Hades II used the shared data root. Keep the old reader's refusal
/// marker and the interrupted handover readable by either worker.
struct Hades2LegacyData {
    private(set) var warning = false
    private(set) var desiredBlocked = false
    private(set) var backupBlocked = false
    private static let desired = "desired-state.json"
    private static let destination = "hades2/" + desired

    init(directory: URL) {
        let root = directory.deletingLastPathComponent()
        guard directory.lastPathComponent == "hades2" else { return }
        do {
            for path in [root, directory] {
                if let type = try Self.kind(path), type != .typeDirectory { return }
            }
            try Self.migrateDesired(root, directory)
        } catch let failure as Hades2LegacySettingsBackup.Failure {
            backupBlocked = true
            desiredBlocked = true
            report(failure.cause)
            return
        } catch {
            desiredBlocked = true
            report(error)
        }
        if !desiredBlocked {
            do {
                for name in try FileManager.default.contentsOfDirectory(atPath: root.path)
                    where name.hasPrefix(Self.desired + ".corrupt-") {
                    move(root.appendingPathComponent(name), into: directory)
                }
            } catch { report(error) }
        }
        for name in ["profiles", "backups", "diagnostics"] where name != "profiles" || !desiredBlocked {
            let source = root.appendingPathComponent(name), target = directory.appendingPathComponent(name)
            do {
                guard try Self.kind(source) == .typeDirectory else { continue }
                guard let type = try Self.kind(target) else { move(source, into: directory); continue }
                guard type == .typeDirectory else { continue }
                for child in try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() {
                    move(source.appendingPathComponent(child), into: target)
                }
                // Only retire an empty directory; colliding entries stay in place.
                rmdir(source.path)
            } catch { report(error) }
        }
    }

    private mutating func report(_ error: Error) {
        warning = true
        fputs("Hades II legacy data migration: \(BackendDiagnostic.detail(for: error))\n", stderr)
    }

    private static func kind(_ path: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: path.path)[.type] as? FileAttributeType }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private mutating func move(_ source: URL, into directory: URL) {
        do {
            let target = directory.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) != 0 && errno != EEXIST {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch { report(error) }
    }

    private static func marker(_ data: Data) -> Bool? {
        guard let raw = try? BackendFiles.json(data),
              raw.keys.allSatisfy({ ["schemaVersion", "relocatedTo", "sourceWasPresent"].contains($0) }),
              raw["relocatedTo"] as? String == destination,
              BackendFiles.integer(raw["schemaVersion"]) != nil ||
                (try? OpaqueProfile.oversizedSchema("schemaVersion", in: data)) != nil,
              let flag = (raw["sourceWasPresent"] ?? true) as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
        return flag.boolValue
    }

    private static func migrateDesired(_ root: URL, _ directory: URL) throws {
        let old = root.appendingPathComponent(desired), new = directory.appendingPathComponent(desired)
        let pending = directory.appendingPathComponent(".legacy-" + desired)
        // A completed handover needs no new lock files, including in a read-only root.
        if try regular(old), let data = try BackendFiles.read(old), let expected = marker(data) {
            let staged = try regular(pending)
            if try regular(new) || (!expected && !staged) {
                // A previous fresh startup can have marked an absent preference
                // before moving any profiles; those can still be preserved.
                if try expected || kind(root.appendingPathComponent("profiles")) == nil { return }
            }
        }

        // Both stores use stable sibling lock files. Acquire old before new and
        // re-read under both locks; a Python save may have just published.
        let oldLock = old.appendingPathExtension("lock"), newLock = new.appendingPathExtension("lock")
        _ = try regular(oldLock)
        try BackendFiles.withLock(at: oldLock) {
            _ = try regular(newLock)
            try BackendFiles.withLock(at: newLock) {
                try relocate(old: old, new: new, pending: pending)
            }
        }
    }

    private static func regular(_ file: URL) throws -> Bool {
        guard let type = try kind(file) else { return false }
        guard type == .typeRegular else { throw BackendStorageError.malformed }
        return true
    }

    private static func relocate(old: URL, new: URL, pending: URL) throws {
        let root = old.deletingLastPathComponent()
        let directory = new.deletingLastPathComponent()
        let original = try regular(old) ? BackendFiles.read(old) : nil
        let installed = try regular(new)
        let staged = try regular(pending)
        if let original, let expected = marker(original) {
            if !expected { try Hades2LegacySettingsBackup.preserve(in: root, original: nil) }
            if installed { return }
            if !staged {
                if expected { throw BackendStorageError.fileChanged }
                return
            }
        } else {
            try Hades2LegacySettingsBackup.preserve(in: root, original: original)
            if let original {
                guard String(data: original, encoding: .utf8) != nil else { throw BackendStorageError.malformed }
                // Existing namespaced settings win. Retain the other history byte for byte.
                if installed {
                    let folder = directory.appendingPathComponent("legacy-desired-state")
                    if let type = try kind(folder), type != .typeDirectory { throw BackendStorageError.malformed }
                    let digest = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
                    let archive = folder.appendingPathComponent(digest + ".json")
                    if let type = try kind(archive) {
                        guard type == .typeRegular, try BackendFiles.read(archive) == original else {
                            throw BackendStorageError.fileChanged
                        }
                    } else {
                        try BackendFiles.write(original, to: archive, exclusive: true)
                    }
                } else {
                    // Until the marker is published the old file owns the history.
                    // An older worker may have updated it since a failed staging.
                    try BackendFiles.write(original, to: pending) {
                        guard try BackendFiles.read(old) == original else { throw BackendStorageError.fileChanged }
                    }
                }
            }
            let version = Hades2Preferences.versions.upperBound + 1
            let marker = #"{"relocatedTo": "\#(destination)", "schemaVersion": \#(version), "sourceWasPresent": \#(original != nil || installed)}"#
            try BackendFiles.write(Data((marker + "\n").utf8), to: old, exclusive: original == nil) {
                guard try BackendFiles.read(old) == original else { throw BackendStorageError.fileChanged }
            }
        }
        if !installed, try regular(pending) {
            guard renamex_np(pending.path, new.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            BackendFiles.syncDirectory(directory)
        }
    }
}
