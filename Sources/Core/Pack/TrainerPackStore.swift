import Foundation

/// The Modules folder on disk.
///
/// What the player puts there is what is installed. Core never runs a pack
/// from there: it runs its own verified copy under `.active`, so replacing or
/// deleting a folder item cannot change a version that is in use.
package struct TrainerPackStore: Sendable {
    /// Why a folder item cannot be used, in the player's terms and for the log.
    package struct Problem: Error, Equatable, Sendable, CustomStringConvertible {
        package enum Kind: Sendable { case incompatible, damaged, archive, notSaved }
        package let kind: Kind
        package let description: String

        init(_ error: Error) {
            description = String(describing: error)
            switch error {
            case GamePackValidationError.unsupportedSchemaVersion, GamePackValidationError.unsupportedWorkbenchVersion,
                 GamePackValidationError.incompatibleHostProtocol, GamePackValidationError.missingCoreCapability, is NewerRecord:
                kind = .incompatible
            case is Archive: kind = .archive
            case is GamePackValidationError, is DecodingError: kind = .damaged
            default: kind = error is CocoaError || error is POSIXError ? .notSaved : .damaged
            }
        }
    }

    /// A usable pack in some folder that Core does not control.
    package struct Candidate: Sendable {
        let item: String
        let manifest: GamePackManifest
        /// Names the exact content: two builds may carry the same `packVersion`.
        let fingerprint: String
        let source: URL

        func isSameContent(as other: Candidate) -> Bool {
            fingerprint == other.fingerprint && manifest == other.manifest
        }
    }

    /// Core's own verified copy of one version.
    package struct Version: Equatable, Sendable {
        let manifest: GamePackManifest
        let fingerprint: String
        /// The folder item it was copied from.
        let item: String
        let directory: URL
        var name: String { manifest.packVersion + "-" + fingerprint }
        var holdsGameCode: Bool { !manifest.capabilities.residentResources.isEmpty }
    }

    package struct Item: Sendable {
        let name: String
        let trace: Trace
        let result: Result<Candidate, Problem>
    }

    /// Tells an unusable item from another one that took its place.
    struct Trace: Equatable, Sendable {
        let kind: String?
        let device: UInt64?
        let file: UInt64?
        let changed: Date?
    }

    /// The version that is open. It is written before that version opens, so a
    /// restarted App opens the code that a running game may already hold.
    private struct Record: Codable {
        var schemaVersion = 1
        let version: String
        let item: String
        /// Its Worker has not been seen to start.
        let onTrial: Bool
        /// The version to return to if it does not.
        let previous: String?
    }

    struct Active {
        let version: Version
        let onTrial: Bool
        let previous: Version?
    }

    private struct RecordFormat: Decodable { let schemaVersion: Int }

    /// A newer App wrote this game's record, so this one leaves it as it is.
    struct NewerRecord: Error {}

    /// Released modules come as ZIPs. Finder unpacks them, so macOS still treats
    /// their files as downloaded.
    private struct Archive: Error {}
    /// What the player wants to remove is no longer in its place.
    private struct Replaced: Error {}

    static let itemExtension = "mgtpack"
    let directory: URL
    private var active: URL { directory.appendingPathComponent(".active", isDirectory: true) }
    private var files: FileManager { .default }
    private let readManifest: @Sendable (URL) throws -> Data
    // Copies of this store share the same transaction boundary for player items.
    private let itemMutation = NSLock()

    package init(directory: URL? = nil, readManifest: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }) {
        self.directory = directory ?? BackendDataLayout.root().appendingPathComponent("Modules", isDirectory: true)
        self.readManifest = readManifest
    }

    // MARK: Folder items

    /// Read every item. An item can be incomplete while Finder still copies it.
    /// A folder that does not exist has no items. One that cannot be listed may have some.
    func items() throws -> [Item] {
        let names: [String]
        do { names = try files.contentsOfDirectory(atPath: directory.path) }
        catch CocoaError.fileReadNoSuchFile { names = [] }
        return try names.sorted().compactMap { try item($0) }
    }

    private func item(_ name: String) throws -> Item? {
        guard !name.hasPrefix(".") else { return nil }
        let source = directory.appendingPathComponent(name, isDirectory: true)
        guard let trace = try look(at: source) else { return nil }
        guard trace.kind == FileAttributeType.typeDirectory.rawValue else {
            return isArchive(source) ? Item(name: name, trace: trace, result: .failure(Problem(Archive()))) : nil
        }
        return Item(name: name, trace: trace, result: Result { try candidate(at: source, item: name) }.mapError(Problem.init))
    }

    private func isArchive(_ source: URL) -> Bool {
        source.pathExtension.lowercased() == "zip" && GamePackValidator.nodeKind(atPath: source.path) == .regular
    }

    /// An item that cannot be looked at may still be a pack, so that is an error. A link is not followed.
    private func look(at item: URL) throws -> Trace? {
        let found: [FileAttributeKey: Any]
        do { found = try files.attributesOfItem(atPath: item.path) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        return Trace(kind: (found[.type] as? FileAttributeType)?.rawValue,
                     device: (found[.systemNumber] as? NSNumber)?.uint64Value,
                     file: (found[.systemFileNumber] as? NSNumber)?.uint64Value,
                     changed: found[.modificationDate] as? Date)
    }

    private func candidate(at source: URL, item: String) throws -> Candidate {
        let (manifest, digest, _) = try GamePackValidator.identifyPack(at: source, readManifest: readManifest)
        guard manifest.capabilities.workbench != nil else {
            throw GamePackValidationError.invalidField("Pack does not declare a workbench.")
        }
        return Candidate(item: item, manifest: manifest, fingerprint: String(digest.prefix(16)), source: source)
    }

    /// Put a pack from anywhere into the folder, replacing the same game's item.
    /// The previous item stays until the new one is complete and verified.
    func install(from source: URL) throws {
        let source = source.standardizedFileURL
        guard !isArchive(source) else { throw Archive() }
        let offered = try candidate(at: source, item: source.lastPathComponent)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let incoming = directory.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: incoming) }
        try copyVerified(offered, to: incoming)
        try itemMutation.withLock {
            // The player may have renamed items, so a name does not say which game it holds.
            let owners = try Dictionary(uniqueKeysWithValues: items().map { ($0.name, (try? $0.result.get())?.manifest.id) })
            let id = offered.manifest.id
            let name = owners.filter { $0.value == id }.keys.min() ?? (1...).lazy
                .map { ($0 == 1 ? id : "\(id)-\($0)") + "." + Self.itemExtension }
                .first { owners[$0].flatMap { $0 } == nil }!
            let destination = directory.appendingPathComponent(name, isDirectory: true)
            // The player dropped the installed item onto its own App.
            guard destination.resolvingSymlinksInPath() != source.resolvingSymlinksInPath() else { return }
            if GamePackValidator.nodeKind(atPath: destination.path) == nil {
                try files.moveItem(at: incoming, to: destination)
            } else {
                _ = try files.replaceItemAt(destination, withItemAt: incoming)
            }
        }
    }

    /// Remove an item unless another one has taken its place since it was listed.
    func remove(_ listed: Item) throws {
        try itemMutation.withLock {
            guard let current = try item(listed.name) else { return }
            switch (listed.result, current.result) {
            case (.success(let old), .success(let new)):
                guard old.isSameContent(as: new) else { throw Replaced() }
            case (.failure, .failure):
                guard listed.trace == current.trace else { throw Replaced() }
            default: throw Replaced()
            }
            try files.removeItem(at: directory.appendingPathComponent(listed.name, isDirectory: true))
        }
    }

    private func copyVerified(_ candidate: Candidate, to destination: URL) throws {
        try files.copyItem(at: candidate.source, to: destination)
        guard try self.candidate(at: destination, item: candidate.item).isSameContent(as: candidate) else {
            throw GamePackValidationError.unreadableManifest("The pack changed while it was copied.")
        }
    }

    // MARK: Core's own copies

    /// Copy a candidate and verify the copy. The folder item is not read again.
    func prepare(_ candidate: Candidate) throws -> Version {
        guard !hasNewerRecord(candidate.manifest.id) else { throw NewerRecord() }
        let version = Version(manifest: candidate.manifest, fingerprint: candidate.fingerprint, item: candidate.item,
                              directory: copy(candidate.manifest.id, candidate.manifest.packVersion + "-" + candidate.fingerprint))
        if (try? self.candidate(at: version.directory, item: version.item))?.isSameContent(as: candidate) == true { return version }
        let parent = version.directory.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        try copyVerified(candidate, to: staging)
        // Reached only when Core's own earlier copy no longer verifies.
        if GamePackValidator.nodeKind(atPath: version.directory.path) != nil { try files.removeItem(at: version.directory) }
        try files.moveItem(at: staging, to: version.directory)
        return version
    }

    /// The version that was open last, if its copy is still intact.
    func lastActive(id: String) -> Active? {
        guard let data = try? Data(contentsOf: record(id)),
              let saved = try? JSONDecoder().decode(Record.self, from: data), saved.schemaVersion == 1 else { return nil }
        func intact(_ name: String) -> Version? {
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return nil }
            let directory = copy(id, name)
            guard let current = try? candidate(at: directory, item: saved.item), current.manifest.id == id else { return nil }
            let version = Version(manifest: current.manifest, fingerprint: current.fingerprint, item: saved.item, directory: directory)
            return version.name == name ? version : nil
        }
        return intact(saved.version).map { Active(version: $0, onTrial: saved.onTrial, previous: saved.previous.flatMap(intact)) }
    }

    func lastActiveIDs() -> [String] {
        ((try? files.contentsOfDirectory(atPath: active.path)) ?? []).filter {
            MGTModuleManifestContract.matches($0, MGTModuleManifestContract.idPattern)
        }.sorted()
    }

    func recordActive(_ version: Version) throws { try write(version, onTrial: false) }

    func recordTrial(_ version: Version, previous: Version?) throws { try write(version, onTrial: true, previous: previous) }

    private func write(_ version: Version, onTrial: Bool, previous: Version? = nil) throws {
        guard !hasNewerRecord(version.manifest.id) else { throw NewerRecord() }
        try JSONEncoder().encode(Record(version: version.name, item: version.item, onTrial: onTrial, previous: previous?.name))
            .write(to: record(version.manifest.id), options: .atomic)
    }

    private func hasNewerRecord(_ id: String) -> Bool {
        guard let data = try? Data(contentsOf: record(id)),
              let format = try? JSONDecoder().decode(RecordFormat.self, from: data) else { return false }
        return format.schemaVersion > 1
    }

    /// Remove Core's copies of a game, except the one that is still needed. A
    /// newer App's record and every copy it may name stay in any case.
    func discardCopies(id: String, keeping kept: Version? = nil) {
        guard !hasNewerRecord(id) else { return }
        let parent = active.appendingPathComponent(id, isDirectory: true)
        guard let kept else { try? files.removeItem(at: parent); return }
        for name in (try? files.contentsOfDirectory(atPath: parent.path)) ?? []
        where name != kept.name && name != record(id).lastPathComponent {
            try? files.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    private func copy(_ id: String, _ name: String) -> URL {
        active.appendingPathComponent(id, isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    private func record(_ id: String) -> URL {
        active.appendingPathComponent(id, isDirectory: true).appendingPathComponent("active.json")
    }
}

extension GamePackManifest {
    /// Whether going from this version to `next` changes code that a running
    /// game may already have loaded and that cannot be replaced in place.
    func changesResidentCode(to next: GamePackManifest) -> Bool {
        func resident(_ manifest: GamePackManifest) -> [String: String] {
            let paths = Set(manifest.capabilities.residentResources)
            return Dictionary(uniqueKeysWithValues: manifest.files.filter { paths.contains($0.path) }.map { ($0.path, $0.sha256) })
        }
        return resident(self) != resident(next)
    }
}
