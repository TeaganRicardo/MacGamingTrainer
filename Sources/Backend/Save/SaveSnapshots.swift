import Foundation

typealias SaveObject = [String: Any]

struct SaveSnapshot {
    let directory: URL
    var manifest: SaveObject
    let files: [SaveFile]
    let hashes: [SaveKey: String]

    var id: String { directory.lastPathComponent }
    var row: SaveObject { Self.summary(directory, metadata: manifest, error: nil) }

    static func isGeneratedID(_ id: String) -> Bool {
        id.wholeMatch(of: #/snap-[0-9]{8}-[0-9]{6}-[0-9a-f]{8}/#) != nil
    }

    static func summary(_ root: URL, metadata: SaveObject, error: Error?) -> SaveObject {
        let verified = error == nil ? metadata : [:]
        let name = try? displayName(metadata["displayName"])
        var row: SaveObject = [
            "id": root.lastPathComponent, "name": name ?? root.lastPathComponent,
            "createdAt": metadata["createdAt"] as? String ?? "",
            "fileCount": (metadata["files"] as? [Any])?.count ?? 0,
            "origin": verified["origin"] ?? "unclassified",
            "protected": verified["protected"] ?? true, "retentionEligible": verified["retentionEligible"] ?? false,
            "createdAtNs": verified["createdAtNs"] ?? "0", "storageBytes": storageBytes(root) as Any? ?? NSNull(),
            "nameDetails": verified["nameDetails"] ?? [], "automaticName": verified["automaticName"] ?? false,
            "localizedPresentation": verified["localizedPresentation"] ?? SaveObject(),
            "namingWarning": verified["namingWarning"] ?? "", "hot": saveBool(metadata["hot"]) ?? false,
            "path": root.savePhysicalPath, "valid": error == nil,
            "error": error.map(SaveFailure.diagnostic(for:)) ?? ""
        ]
        row["newerSchemaVersion"] = newerVersion(metadata)
        return row
    }

    static func newerVersion(_ metadata: SaveObject) -> String? {
        try? BackendFiles.newerVersion(of: metadata, than: 1)
    }

    static func storageBytes(_ root: URL) -> Int? {
        func count(_ url: URL) throws -> Int {
            guard let info = try saveStat(url) else { throw SaveFailure.invalid("Missing storage entry.") }
            if info.saveKind != S_IFDIR { return Int(info.st_size) }
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .reduce(0) { try $0 + count($1) }
        }
        // Null means unknown usage; retention must not estimate it as zero.
        return try? count(root)
    }

    static func displayTimestamp(for createdAt: String) -> String {
        saveDisplayTimestamp(createdAt)
    }

    static func displayName(_ value: Any?) throws -> String {
        guard let clean = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...96).contains(clean.unicodeScalars.count), !clean.contains("/"), !clean.contains("\\"),
              !clean.unicodeScalars.contains(where: { $0.value < 32 }) else {
            throw SaveFailure.request("Invalid snapshot display name.")
        }
        return clean
    }

    static func details(_ value: Any?) throws -> [String] {
        if value == nil || value is NSNull { return [] }
        guard let items = value as? [String], items.count <= 4 else {
            throw SaveFailure.invalid("Invalid snapshot name details.")
        }
        return try items.map {
            let clean = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...64).contains(clean.unicodeScalars.count),
                  !clean.unicodeScalars.contains(where: { $0.value < 32 }) else {
                throw SaveFailure.invalid("Invalid snapshot detail.")
            }
            return clean
        }
    }

    static func localized(_ value: Any?) throws -> SaveObject {
        if value == nil || value is NSNull { return [:] }
        guard let entries = value as? [String: SaveObject], entries.count <= 8 else {
            throw SaveFailure.invalid("Invalid localized snapshot names.")
        }
        var result = SaveObject()
        for (key, row) in entries {
            guard key.wholeMatch(of: #/[A-Za-z0-9-]{1,16}/#) != nil else {
                throw SaveFailure.invalid("Invalid snapshot language.")
            }
            result[key] = try ["name": displayName(row["name"]), "details": details(row["details"])]
        }
        return result
    }

    static func members(in root: URL) throws -> [SaveKey: SaveFile] {
        guard try saveDirectory(root) else { throw SaveFailure.invalid("Missing snapshot files.") }
        var result = [SaveKey: SaveFile]()
        func visit(_ directory: URL, _ parts: [String]) throws {
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let name = url.lastPathComponent
                switch try saveStat(url)?.saveKind {
                case S_IFDIR: try visit(url, parts + [name])
                case S_IFREG:
                    if name == ".DS_Store" { continue }
                    guard let id = parts.first else { throw SaveFailure.invalid("Missing root ID.") }
                    let key = SaveKey(rootID: id, relativePath: (parts.dropFirst() + [name]).joined(separator: "/"))
                    guard key.isValid, result[key] == nil else { throw SaveFailure.invalid("Invalid snapshot path.") }
                    result[key] = SaveFile(key: key, url: url)
                default: throw SaveFailure.invalid("Snapshot contains a symbolic link or invalid member.")
                }
            }
        }
        try visit(root, [])
        return result
    }

    init(directory: URL, gameID: String, metadata: SaveObject) throws {
        var m = metadata
        if let version = Self.newerVersion(m) { throw SaveFailure.newer("host.save.error.newerSnapshot", version) }
        guard try BackendFiles.schemaVersion(m) == 1, m["gameId"] as? String == gameID,
              m["snapshotId"] as? String == directory.lastPathComponent,
              let date = m["createdAt"] as? String, !date.isEmpty, saveBool(m["hot"]) != nil else {
            throw SaveFailure.invalid("Snapshot metadata does not match its location or schema.")
        }
        _ = try Self.displayName(m["displayName"])
        m["nameDetails"] = try Self.details(m["nameDetails"])
        let localized = try Self.localized(m["localizedPresentation"])
        m["localizedPresentation"] = localized
        guard let automatic = saveBool(m["automaticName"] ?? false), !automatic || !localized.isEmpty,
              let warning = (m["namingWarning"] ?? "") as? String, ["", "provider_invalid"].contains(warning),
              let origin = (m["origin"] ?? "unclassified") as? String,
              ["manual", "preRestore", "automaticPreEdit", "unclassified"].contains(origin),
              let protected = saveBool(m["protected"] ?? true),
              let eligible = saveBool(m["retentionEligible"] ?? false), !eligible || origin == "automaticPreEdit",
              let created = (m["createdAtNs"] ?? "0") as? String, created.wholeMatch(of: #/[0-9]+/#) != nil,
              let entries = m["files"] as? [SaveObject], !entries.isEmpty else {
            throw SaveFailure.invalid("Invalid snapshot protection or naming metadata.")
        }
        m["automaticName"] = automatic
        m["origin"] = origin
        m["protected"] = protected
        m["retentionEligible"] = eligible
        var actual = try Self.members(in: directory.appendingPathComponent("files"))
        var hashes = [SaveKey: String]()
        var files = [SaveFile]()
        for entry in entries {
            guard let rootID = entry["rootId"] as? String, let relative = entry["relativePath"] as? String,
                  let expected = entry["sha256"] as? String, let size = BackendFiles.integer(entry["size"]) else {
                throw SaveFailure.invalid("Snapshot file manifest is invalid.")
            }
            let key = SaveKey(rootID: rootID, relativePath: relative)
            guard let file = actual.removeValue(forKey: key) else {
                throw SaveFailure.invalid("Snapshot file set does not match its manifest.")
            }
            let parent = try file.directory()
            let value = try parent.digest(file.url.lastPathComponent)
            try parent.verify()
            guard size == value.size, expected == value.hash else {
                throw SaveFailure.invalid("Snapshot file failed integrity verification.")
            }
            hashes[key] = expected
            files.append(file)
        }
        guard actual.isEmpty else { throw SaveFailure.invalid("Snapshot file set does not match its manifest.") }
        self.directory = directory
        self.manifest = m
        self.files = files
        self.hashes = hashes
    }
}

extension CoreSaveService {
    var saveRoot: URL { BackendDataLayout.saves(in: dataDirectory) }
    var snapshots: URL { saveRoot.appendingPathComponent("snapshots", isDirectory: true) }

    func ensureStorage(create: Bool = false) throws -> Bool {
        try saveDirectory(dataDirectory, create: create) && saveDirectory(saveRoot, create: create)
    }

    func inventory() throws -> [URL] {
        guard try ensureStorage(), try saveDirectory(snapshots) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil)
            .filter { try $0.lastPathComponent.hasPrefix("snap-") && saveStat($0)?.saveKind == S_IFDIR }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func snapshotRows() throws -> [SaveObject] {
        try inventory().map { url in
            var metadata = SaveObject()
            do {
                metadata = try BackendFiles.versionedJSON(SaveDirectory(root: url).read("manifest.json"), through: 1)
                return try SaveSnapshot(directory: url, gameID: gameID, metadata: metadata).row
            } catch {
                return SaveSnapshot.summary(url, metadata: metadata, error: error)
            }
        }
    }

    // Keep both descriptors until a metadata change or automatic removal
    // commits. A replacement can have the same name and identical bytes.
    struct OpenSnapshot {
        let item: SaveSnapshot
        let folder: SaveDirectory
        let manifest: FileHandle
        let original: Data

        func verify() throws {
            defer { withExtendedLifetime(manifest) {} }
            try folder.verify()
            var observed = stat()
            guard fstat(manifest.fileDescriptor, &observed) == 0 else { throw savePOSIXError() }
            guard observed.matches(try saveStat(folder.url.appendingPathComponent("manifest.json"))),
                  try folder.read("manifest.json") == original else {
                throw SaveFailure.busy("Backup metadata changed.")
            }
        }
    }

    func snapshot(_ id: String) throws -> SaveSnapshot { try openSnapshot(id).item }

    func openSnapshot(_ id: String) throws -> OpenSnapshot {
        guard SaveSnapshot.isGeneratedID(id) else {
            throw SaveFailure.request("Invalid snapshot ID.")
        }
        let root = try inventoryFolder(id)
        do {
            let folder = try SaveDirectory(root: root)
            let manifest = try folder.openFile("manifest.json")
            let data = try manifest.readToEnd() ?? Data()
            try folder.verify()
            let item = try SaveSnapshot(directory: root, gameID: gameID, metadata: BackendFiles.versionedJSON(data, through: 1))
            return OpenSnapshot(item: item, folder: folder, manifest: manifest, original: data)
        } catch let failure as SaveFailure where failure.code == "newer_format" {
            throw failure
        } catch where error is SaveFailure || error is BackendStorageError {
            throw SaveFailure.invalid(SaveFailure.diagnostic(for: error))
        } catch POSIXError.ENOENT {
            throw SaveFailure.invalid("Snapshot member is missing.")
        } catch {
            // A failed read says nothing about the backup itself.
            throw SaveFailure.unreadable(SaveFailure.diagnostic(for: error))
        }
    }

    func sourceFiles(snapshotID: String?) throws -> [SaveFile] {
        if let snapshotID { return try snapshot(snapshotID).files }
        return try resolve()
    }

    func read(_ key: SaveKey, snapshotID: String?) throws -> Data {
        if let snapshotID {
            let verified = try snapshot(snapshotID)
            guard let file = verified.files.first(where: { $0.key == key }) else {
                throw SaveFailure.invalid("Snapshot source is missing.")
            }
            let data = try file.data()
            guard saveHash(data) == verified.hashes[key] else {
                throw SaveFailure.invalid("Snapshot source changed after verification.")
            }
            return data
        }
        guard let file = try resolve().first(where: { $0.key == key }) else {
            throw SaveFailure.unsafe("Live source is missing.")
        }
        return try file.data()
    }
}
