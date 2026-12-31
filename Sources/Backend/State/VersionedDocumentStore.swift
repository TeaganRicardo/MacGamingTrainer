import Foundation

/// Settings live at module-supplied paths. Migrations, defaults and payload
/// normalization belong to that module; Core only handles the version envelope.
struct VersionedDocumentStore {
    let path: URL
    let versions: ClosedRange<Int>
    let quarantineCorrupt: Bool

    init(path: URL, versions: ClosedRange<Int>, quarantineCorrupt: Bool = false) {
        self.path = path
        self.versions = versions
        self.quarantineCorrupt = quarantineCorrupt
    }

    func load() throws -> (document: [String: Any], version: Int)? {
        guard let data = try BackendFiles.read(path) else { return nil }
        let document: [String: Any]
        let version: Int
        do {
            document = try BackendFiles.versionedJSON(data, through: versions.upperBound)
            version = try BackendFiles.schemaVersion(document)
        } catch BackendStorageError.malformed {
            guard quarantineCorrupt else { throw BackendStorageError.malformed }
            try BackendFiles.withLock(at: path.appendingPathExtension("lock")) {
                guard try BackendFiles.read(path) == data else { throw BackendStorageError.fileChanged }
                try BackendFiles.quarantine(path)
            }
            return nil
        }
        guard versions.contains(version) else { throw BackendStorageError.unsupportedVersion(version) }
        return (document, version)
    }

    func save(_ document: [String: Any], requireSupportedVersion: Bool = false) throws {
        var versioned = document
        versioned["schemaVersion"] = versions.upperBound
        let bytes = try JSONSerialization.data(withJSONObject: versioned, options: [.sortedKeys])
        try BackendFiles.withLock(at: path.appendingPathExtension("lock")) {
            let previous = try BackendFiles.read(path)
            if let previous {
                let version = try BackendFiles.schemaVersion(BackendFiles.versionedJSON(previous, through: versions.upperBound))
                if version > versions.upperBound || (requireSupportedVersion && version < versions.lowerBound) {
                    throw BackendStorageError.unsupportedVersion(version)
                }
            }
            try BackendFiles.write(bytes, to: path) {
                guard try BackendFiles.read(path) == previous else { throw BackendStorageError.fileChanged }
            }
        }
    }
}
