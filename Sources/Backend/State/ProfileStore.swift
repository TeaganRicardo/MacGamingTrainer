#if canImport(Darwin)
import CryptoKit
#endif
import Foundation

enum ProfileFailure: Error {
    case invalidName, invalidShortcuts, notFound
}

enum ProfileShortcuts {
    static let marker = BackendProfileShortcutLayout.marker

    static func version(_ fields: [String: Any]) -> Int? {
        guard let value = BackendFiles.integer(fields[marker]), value > 0 else { return nil }
        return value
    }

    static func normalize(_ value: Any?, retired: Set<String> = []) -> [String: Any] {
        guard let raw = value as? [String: Any] else { return [:] }
        var result: [String: Any] = [:]
        if raw[marker] != nil {
            guard let layout = version(raw) else { return [marker: NSNull()] }
            result[marker] = layout
        }
        let modifierMask = (1 << 8) | (1 << 9) | (1 << 11) | (1 << 12)
        for (action, field) in raw where !retired.contains(action) {
            guard action.range(of: #"\A[A-Za-z][A-Za-z0-9_]{0,63}\z"#, options: .regularExpression) != nil,
                  var chord = field as? [String: Any], chord.count == 3,
                  let key = BackendFiles.integer(chord["keyCode"]), (0...65535).contains(key),
                  let modifiers = BackendFiles.integer(chord["modifiers"]), modifiers & ~modifierMask == 0,
                  let label = chord["keyLabel"] as? String, (1...16).contains(label.unicodeScalars.count) else { continue }
            // Match the Host's legacy keypad Enter migration before filtering
            // control characters. Dropping it would reset the binding on load.
            if key == 76 && label == "\u{3}" {
                chord["keyLabel"] = "⌤"
            } else if !label.unicodeScalars.allSatisfy({ $0.value >= 32 }) {
                continue
            }
            result[action] = chord
        }
        return result
    }
}

/// Only the persisted envelope is shared. Game adapters supply the version
/// range, path layout, migrations and normalization of the actual settings.
struct ProfileStore {
    typealias Fields = [String: Any]
    typealias Migration = (Fields, Int) throws -> Fields

    let root: URL
    let versions: ClosedRange<Int>
    let payloadKey: String
    let gameID: String?
    let slugLength: Int
    let payloadVersion: (key: String, current: Int)?
    let retiredActions: Set<String>
    let includeShortcuts: Bool
    let quarantineCorrupt: Bool
    let requireSupportedVersionForEdit: Bool
    let futureError: ((String, String) -> Error)?
    let migrate: Migration?
    let normalize: Migration

    init(
        root: URL, versions: ClosedRange<Int>, payloadKey: String, gameID: String? = nil,
        slugLength: Int = 64, payloadVersion: (key: String, current: Int)? = nil,
        retiredActions: Set<String> = [], includeShortcuts: Bool = true,
        quarantineCorrupt: Bool = false, requireSupportedVersionForEdit: Bool = false,
        futureError: ((String, String) -> Error)? = nil,
        migrate: Migration? = nil, normalize: @escaping Migration
    ) {
        self.root = root
        self.versions = versions
        self.payloadKey = payloadKey
        self.gameID = gameID
        self.slugLength = slugLength
        self.payloadVersion = payloadVersion
        self.retiredActions = retiredActions
        self.includeShortcuts = includeShortcuts
        self.quarantineCorrupt = quarantineCorrupt
        self.requireSupportedVersionForEdit = requireSupportedVersionForEdit
        self.futureError = futureError
        self.migrate = migrate
        self.normalize = normalize
    }

    static func name(_ raw: Any?) throws -> String {
        guard let raw = raw as? String else { throw ProfileFailure.invalidName }
        let name = BackendProfileName.trimmed(raw)
        guard !name.contains("/"), !name.contains("\\"), (1...64).contains(name.unicodeScalars.count),
              name.unicodeScalars.allSatisfy({ $0.value >= 32 }) else { throw ProfileFailure.invalidName }
        return name
    }

    func path(_ name: String) -> URL {
        // Hash the original UTF-8 bytes; canonical equivalents are distinct profiles.
        let hex = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(String(hex.prefix(slugLength)) + ".json")
    }

    var writerLock: URL { root.appendingPathComponent(".profiles.lock") }

    // Approval refers to the exact observed file bytes, never the displayed timestamp.
    static func revision(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func checkRevision(_ expected: String?, data: Data?) throws {
        guard let expected else { return } // Legacy command clients omit the condition.
        guard expected == (data.map(Self.revision) ?? BackendProfileRevision.absent) else {
            throw BackendStorageError.fileChanged
        }
    }

    private func unsupported(_ future: (key: String, version: String)) -> Error {
        if let futureError { return futureError(future.key, future.version) }
        guard let value = Int(future.version) else { return BackendStorageError.oversizedVersion }
        return BackendStorageError.unsupportedVersion(value)
    }

    private func decode(_ raw: Fields, at url: URL) throws -> Fields {
        let version = try BackendFiles.schemaVersion(raw)
        guard versions.contains(version) else { throw BackendStorageError.unsupportedVersion(version) }
        let fields = version < versions.upperBound ? try migrate?(raw, version) ?? raw : raw
        var expected: Set<String> = ["schemaVersion", "name", "updatedAt", payloadKey]
        if let gameID {
            expected.insert("gameID")
            guard fields["gameID"] as? String == gameID else { throw BackendStorageError.malformed }
        }
        var payloadSchema = version
        if let payloadVersion {
            expected.insert(payloadVersion.key)
            guard let nested = BackendFiles.integer(fields[payloadVersion.key]), nested >= 0 else {
                throw BackendStorageError.malformed
            }
            guard nested <= payloadVersion.current else { throw BackendStorageError.unsupportedVersion(nested) }
            payloadSchema = nested
        }
        if fields["shortcuts"] != nil {
            expected.insert("shortcuts")
            guard fields["shortcuts"] is Fields else { throw BackendStorageError.malformed }
        }
        guard Set(fields.keys) == expected, let name = fields["name"] as? String,
              let clean = try? Self.name(name), clean.utf8.elementsEqual(name.utf8),
              path(name).lastPathComponent == url.lastPathComponent,
              let updated = fields["updatedAt"] as? String, (1...128).contains(updated.unicodeScalars.count),
              updated.unicodeScalars.allSatisfy({ $0.value >= 32 }),
              let payload = fields[payloadKey] as? Fields else { throw BackendStorageError.malformed }
        var shortcuts = fields["shortcuts"] as? Fields
        if let original = raw["shortcuts"] as? Fields, original[ProfileShortcuts.marker] != nil,
           shortcuts?[ProfileShortcuts.marker] == nil { shortcuts = original }
        return ["name": name, "updatedAt": updated, payloadKey: try normalize(payload, payloadSchema),
                "shortcuts": ProfileShortcuts.normalize(shortcuts, retired: retiredActions)]
    }

    func document(_ data: Data) throws -> Fields {
        try BackendFiles.versionedJSON(data, through: versions.upperBound, payloadVersion: payloadVersion,
                                       recoverSection: OpaqueProfile.withoutFutureShortcutBody)
    }

    private func read(_ url: URL, listing: Bool, includeRevision: Bool = false) throws -> Fields {
        guard let data = try BackendFiles.read(url) else { throw ProfileFailure.notFound }
        do {
            let raw = try document(data)
            let id = url.deletingPathExtension().lastPathComponent
            if let future = try managementVersion(raw, in: data) {
                guard listing, try !OpaqueProfile.isLink(url) else { throw unsupported(future) }
                let updated = raw["updatedAt"] as? String ?? ""
                let display = (try? Self.name(raw["name"])) ?? id
                let valid = updated.unicodeScalars.count <= 128 && !updated.unicodeScalars.contains {
                    CharacterSet.controlCharacters.contains($0)
                }
                var record: Fields = ["id": id, "name": display, "updatedAt": valid ? updated : "", future.key: future.version]
                if includeRevision { record["revision"] = Self.revision(data) }
                return record
            }
            var record = try decode(raw, at: url)
            if listing {
                record.removeValue(forKey: payloadKey)
                record["id"] = id
                if includeRevision { record["revision"] = Self.revision(data) }
                if !includeShortcuts { record.removeValue(forKey: "shortcuts") }
            }
            return record
        } catch BackendStorageError.malformed {
            if quarantineCorrupt {
                try BackendFiles.withLock(at: writerLock) {
                    guard try BackendFiles.read(url) == data else { throw BackendStorageError.fileChanged }
                    try BackendFiles.quarantine(url)
                }
            }
            throw BackendStorageError.malformed
        }
    }

    func load(_ name: Any?) throws -> Fields {
        try read(path(Self.name(name)), listing: false)
    }

    func list(includeRevision: Bool = false) throws -> [Fields] {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        var rows: [Fields] = []
        for url in files.sorted(by: { $0.path < $1.path }) where url.pathExtension == "json" {
            do { rows.append(try read(url, listing: true, includeRevision: includeRevision)) }
            catch {
                // One unavailable profile must not hide the rest of the inventory.
                FileHandle.standardError.write(Data("Skipped profile \(url.lastPathComponent): \(BackendDiagnostic.detail(for: error))\n".utf8))
            }
        }
        return rows.sorted {
            let lhs = ($0["name"] as! String).folding(options: .caseInsensitive, locale: nil)
            let rhs = ($1["name"] as! String).folding(options: .caseInsensitive, locale: nil)
            return lhs.unicodeScalars.lexicographicallyPrecedes(rhs.unicodeScalars)
        }
    }

    private func editable(_ data: Data) throws -> Fields {
        let raw = try document(data)
        if let future = try managementVersion(raw, in: data, editing: true) { throw unsupported(future) }
        if requireSupportedVersionForEdit, try BackendFiles.schemaVersion(raw) < versions.lowerBound {
            throw BackendStorageError.malformed
        }
        return raw
    }

    func save(_ name: Any?, payload: Fields, shortcuts: Any? = nil,
              expectedRevision: String? = nil) throws -> [Fields] {
        try save(name, payload: payload, shortcuts: shortcuts, repairingCorruptJSON: false,
                 expectedRevision: expectedRevision).profiles
    }

    func save(_ name: Any?, payload: Fields, shortcuts: Any?,
              repairingCorruptJSON: Bool, expectedRevision: String? = nil) throws -> (profiles: [Fields], recovery: URL?) {
        let name = try Self.name(name)
        let url = path(name)
        let payloadSchema = payloadVersion?.current ?? versions.upperBound
        var fields: Fields = ["schemaVersion": versions.upperBound, "name": name,
                              "updatedAt": Date().ISO8601Format().replacingOccurrences(of: "Z", with: "+00:00"),
                              payloadKey: try normalize(payload, payloadSchema)]
        fields["gameID"] = gameID
        if let payloadVersion { fields[payloadVersion.key] = payloadVersion.current }
        if let shortcuts, !(shortcuts is NSNull) {
            guard shortcuts is Fields else { throw ProfileFailure.invalidShortcuts }
            fields["shortcuts"] = ProfileShortcuts.normalize(shortcuts, retired: retiredActions)
        }
        let recovery = try BackendFiles.withLock(at: writerLock) { () -> URL? in
            if repairingCorruptJSON {
                do {
                    let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                    guard type == .typeRegular else { throw CocoaError(.fileWriteUnknown) }
                } catch CocoaError.fileReadNoSuchFile {
                    // A new name has no existing file to inspect.
                }
            }
            let previous = try BackendFiles.read(url)
            try Self.checkRevision(expectedRevision, data: previous)
            var backup: URL?
            var keepOpaqueShortcuts = false
            if let previous {
                let existing: Fields
                let envelope: Data
                do {
                    existing = try editable(previous)
                    envelope = previous
                } catch BackendStorageError.malformed where repairingCorruptJSON {
                    // Only a missing final object terminator can be proven here.
                    // Parser limits and arbitrary damaged/future data are not repair candidates.
                    guard previous.count <= 64 * 1024 else { throw BackendStorageError.malformed }
                    envelope = previous + [UInt8(ascii: "}")]
                    existing = try BackendFiles.json(envelope)
                }
                if repairingCorruptJSON {
                    // Reject unknown keys before scanning the source once per envelope field.
                    _ = try decode(existing, at: url)
                    guard try OpaqueProfile.hasUniqueEnvelope(existing, in: envelope) else {
                        throw BackendStorageError.malformed
                    }
                }
                if let existing = existing["shortcuts"] as? Fields, existing[ProfileShortcuts.marker] != nil {
                    let incoming = ProfileShortcuts.version(fields["shortcuts"] as? Fields ?? [:])
                    let canReplace = ProfileShortcuts.version(existing).map { $0 <= (incoming ?? 0) } ?? false
                    if !canReplace {
                        keepOpaqueShortcuts = true
                        fields["shortcuts"] = NSNull()
                    }
                }
                if envelope != previous {
                    guard !keepOpaqueShortcuts else { throw BackendStorageError.malformed }
                    let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                    guard type == .typeRegular else { throw CocoaError(.fileWriteUnknown) }
                    let retained = url.appendingPathExtension("corrupt-" + UUID().uuidString)
                    try BackendFiles.write(previous, to: retained, exclusive: true)
                    guard try BackendFiles.read(retained) == previous else { throw BackendStorageError.fileChanged }
                    backup = retained
                }
            }
            var bytes = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
            if let previous, keepOpaqueShortcuts {
                bytes = try OpaqueProfile.preservingShortcuts(from: previous, in: bytes)
            }
            try BackendFiles.write(bytes, to: url, exclusive: expectedRevision == BackendProfileRevision.absent) {
                guard try BackendFiles.read(url) == previous else { throw BackendStorageError.fileChanged }
            }
            return backup
        }
        return (try list(includeRevision: expectedRevision != nil), recovery)
    }

    func delete(_ name: Any?, expectedRevision: String? = nil) throws -> [Fields] {
        let url = try path(Self.name(name))
        try BackendFiles.withLock(at: writerLock) {
            guard let data = try BackendFiles.read(url) else { throw ProfileFailure.notFound }
            try Self.checkRevision(expectedRevision, data: data)
            _ = try editable(data)
            guard try BackendFiles.read(url) == data else { throw BackendStorageError.fileChanged }
            try FileManager.default.removeItem(at: url)
            BackendFiles.syncDirectory(root)
        }
        return try list(includeRevision: expectedRevision != nil)
    }
}
