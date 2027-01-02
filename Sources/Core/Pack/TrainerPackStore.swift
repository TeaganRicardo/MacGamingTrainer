import Dispatch
import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The Modules folder on disk.
///
/// What the player puts there is what is installed. Core never runs a pack
/// from there: it runs its own verified copy under `.active`, so replacing or
/// deleting a folder item cannot change a version that is in use.
package struct TrainerPackStore: Sendable {
    /// Why a folder item cannot be used, in the player's terms and for the log.
    package struct Problem: Error, Equatable, Sendable, CustomStringConvertible {
        package enum Kind: Sendable { case needsNewerApp, outdated, damaged, archive, notSaved, unreadableRecord }
        package let kind: Kind
        package let description: String

        init(_ error: Error) {
            description = String(describing: error)
            switch error {
            case GamePackValidationError.incompatibleHostProtocol(let pack, let core) where pack.maximum < core.minimum:
                kind = .outdated
            case GamePackValidationError.unsupportedSchemaVersion, GamePackValidationError.unsupportedWorkbenchVersion,
                 GamePackValidationError.incompatibleHostProtocol, GamePackValidationError.missingCoreCapability, RecordError.newer:
                kind = .needsNewerApp
            case RecordError.unreadable: kind = .unreadableRecord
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
        let manifestDigest: String
        let source: URL

        func isSameContent(as other: Candidate) -> Bool {
            fingerprint == other.fingerprint && manifest == other.manifest
        }

        /// Install into the same item that the Host would open. For equal
        /// versions keep the active folder, even across a same-version
        /// update. If it was renamed, follow the content already in use.
        func ranksBelow(_ other: Candidate, current: Version?) -> Bool {
            let order = manifest.packVersion.compare(other.manifest.packVersion, options: .numeric)
            if order != .orderedSame { return order == .orderedAscending }
            guard let current else { return false }
            func rank(_ offer: Candidate) -> Int {
                if offer.item.utf8.elementsEqual(current.item.utf8) { return 2 }
                return offer.fingerprint == current.fingerprint ? 1 : 0
            }
            return rank(self) < rank(other)
        }
    }

    /// Core's own verified copy of one version.
    package struct Version: Equatable, Sendable {
        let manifest: GamePackManifest
        let fingerprint: String
        /// The folder item it was copied from.
        let item: String
        let directory: URL
        let lease: VersionLease
        // A genuine repair of this recorded copy can claim that exact prior
        // record at initial mount, even when the content name did not change.
        var repairedRecord: Record? = nil
        var name: String { manifest.packVersion + "-" + fingerprint }
        var holdsGameCode: Bool { !manifest.capabilities.residentResources.isEmpty }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.manifest == rhs.manifest && lhs.fingerprint == rhs.fingerprint
                && lhs.item.utf8.elementsEqual(rhs.item.utf8) && lhs.directory == rhs.directory
        }
    }

    /// Stable kernel lease for one immutable active copy. Copies of Version
    /// and its open context keep the same descriptor, including rollback trials.
    final class VersionLease: @unchecked Sendable {
        private let descriptor: Int32

        init(_ url: URL, exclusive: Bool, blocking: Bool = false) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | (blocking ? 0 : LOCK_NB)) == 0 else {
                let error = errno
                close(fd)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
            }
            descriptor = fd
        }

        deinit { close(descriptor) }

        fileprivate func lock(exclusive: Bool) throws {
            guard flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    package struct Item: Sendable {
        let name: String
        let trace: Trace
        let result: Result<Candidate, Problem>

        /// A new directory can have the same contents. An in-place update
        /// can have the same directory and a different verified manifest.
        struct RemovalTarget: Hashable {
            let name: Data
            let trace: Trace
            let manifestDigest: String?
        }

        var removalTarget: RemovalTarget {
            RemovalTarget(name: Data(name.utf8), trace: trace, manifestDigest: (try? result.get())?.manifestDigest)
        }
    }

    /// Tells an unusable item from another one that took its place.
    struct Trace: Hashable, Sendable {
        let kind: String?
        let device: UInt64?
        let file: UInt64?
        let changed: Date?
    }

    /// The version that is open. It is written before that version opens, so a
    /// restarted App opens the code that a running game may already hold.
    struct Record: Codable, Equatable {
        var schemaVersion = 1
        let version: String
        let item: String
        /// Its Worker has not been seen to start.
        let onTrial: Bool
        /// The version to return to if it does not.
        let previous: String?
        // Legacy v1 records omit it. Each actual transition gets a fresh
        // identity even if a later trial repeats the same structural fields.
        var generation: UUID? = nil

        func sameState(as other: Record) -> Bool {
            schemaVersion == other.schemaVersion && version == other.version && item.utf8.elementsEqual(other.item.utf8)
                && onTrial == other.onTrial && previous == other.previous
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.generation == rhs.generation && lhs.sameState(as: rhs)
        }
    }

    struct Active {
        let record: Record
        let version: Version
        let onTrial: Bool
        let previous: Version?
    }

    private enum RecordError: Error {
        case newer
        case unreadable(Error)
    }

    /// Released modules come as ZIPs. Finder unpacks them, so macOS still treats
    /// their files as downloaded.
    private struct Archive: Error {}
    /// What the player wants to remove is no longer in its place.
    private struct Replaced: Error {}

    /// A Host can finish staging one drop after a later drop or removal.
    /// Only requests from that same Host have a comparable order.
    struct Request: Sendable {
        final class History: Sendable {
            fileprivate let committed = Mutex([String: Int]())
        }
        let number: Int
        let history: History
    }

    static let itemExtension = "mgtpack"
    private static let fingerprintLength = 16
    let directory: URL
    private var active: URL { directory.appendingPathComponent(".active", isDirectory: true) }
    private var files: FileManager { .default }
    private let readManifest: @Sendable (URL) throws -> Data

    package init(directory: URL? = nil, readManifest: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }) {
        self.directory = directory ?? BackendDataLayout.root().appendingPathComponent("Modules", isDirectory: true)
        self.readManifest = readManifest
    }

    // MARK: Folder items

    /// Read every item. An item can be incomplete while Finder still copies it.
    /// A folder that does not exist has no items. One that cannot be listed may have some.
    func items(atLaunch: Bool = false) throws -> [Item] {
        let names: [String]
        do { names = try files.contentsOfDirectory(atPath: directory.path) }
        catch CocoaError.fileReadNoSuchFile { names = [] }
        let sorted = names.filter { !$0.hasPrefix(".") }.sorted()
        guard atLaunch, sorted.count > 1 else { return try sorted.compactMap { try item($0) } }

        // Only startup holds up the first window. Share that verification across
        // at most three workers, keeping folder refreshes and mutations serial.
        let remaining = Mutex(sorted.indices)
        let entries = Mutex([Int: Result<Item?, Error>]())
        DispatchQueue.concurrentPerform(iterations: min(3, sorted.count)) { _ in
            while let index = remaining.withLock({ $0.popFirst() }) {
                let entry = Result { try item(sorted[index]) }
                if case .success(nil) = entry { continue }
                entries.withLock { $0[index] = entry }
            }
        }
        // Publish items and throw the first listing error in the same name
        // order as a serial read, regardless of which verification finished first.
        return try entries.withLock { results in
            try sorted.indices.compactMap { try results[$0]?.get() }
        }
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
        return Candidate(item: item, manifest: manifest, fingerprint: String(digest.prefix(Self.fingerprintLength)),
                         manifestDigest: digest, source: source)
    }

    /// Put a pack from anywhere into the folder, replacing the same game's item.
    /// The previous item stays until the new one is complete and verified.
    func install(from source: URL, request: Request? = nil) throws {
        let source = source.standardizedFileURL
        guard !isArchive(source) else { throw Archive() }
        let offered = try candidate(at: source, item: source.lastPathComponent)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // A drop from the installed list must never overwrite a neighbour.
        // Compare parent directories so an alias or a simultaneous change
        // to the dropped item cannot turn it into an external update.
        if !source.lastPathComponent.hasPrefix("."),
           let parent = try look(at: source.deletingLastPathComponent().resolvingSymlinksInPath()),
           let device = parent.device, let file = parent.file,
           let root = try look(at: directory.resolvingSymlinksInPath()),
           root.device == device, root.file == file { return }
        let incoming = directory.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: incoming) }
        try copyVerified(offered, to: incoming)
        let id = offered.manifest.id
        try withItemMutation(for: id, request: request) {
            // The player may have renamed items, so a name does not say which game it holds.
            let listed = try items()
            let matches = listed.compactMap { try? $0.result.get() }.filter { $0.manifest.id == id }
            let current = matches.count == 1 ? nil : lastActive(id: id)?.version
            let ownerMatch = matches.max { $0.ranksBelow($1, current: current) }?.item
            var damagedOwner: String?
            if ownerMatch == nil, let recorded = current?.item,
               let item = listed.first(where: { $0.name.utf8.elementsEqual(recorded.utf8) }),
               case .failure = item.result {
                let path = directory.appendingPathComponent(recorded).path
                if GamePackValidator.nodeKind(atPath: path) == .directory { damagedOwner = recorded }
            }
            let name: String
            if let existing = ownerMatch ?? damagedOwner {
                name = existing
            } else {
                // An ordinary file, link or different/unknown Pack owns its filename.
                var index = 1
                while true {
                    let item = (index == 1 ? id : "\(id)-\(index)") + "." + Self.itemExtension
                    if GamePackValidator.nodeKind(atPath: directory.appendingPathComponent(item).path) == nil {
                        name = item
                        break
                    }
                    index += 1
                }
            }
            let destination = directory.appendingPathComponent(name, isDirectory: true)
            // The player dropped the installed item onto its own App.
            guard destination.resolvingSymlinksInPath() != source.resolvingSymlinksInPath() else { return }
            if let expected = listed.first(where: { $0.name.utf8.elementsEqual(name.utf8) }) {
                guard try verifiedURL(expected) != nil else { throw Replaced() }
                _ = try files.replaceItemAt(destination, withItemAt: incoming)
            } else {
                // For a previously free name never replace a node that
                // appeared after discovery.
                try files.moveItem(at: incoming, to: destination)
            }
        }
    }

    func remove(_ listed: Item) throws {
        try remove([listed])
    }

    /// Check the entire reviewed set before deleting its first copy. The
    /// lease serializes Core writers. Finder can still change a later target,
    /// so repeat its identity check immediately before each removal.
    func remove(_ listed: [Item], for gameID: String? = nil, request: Request? = nil) throws {
        guard !listed.isEmpty else { return }
        try withItemMutation(for: gameID, request: request) {
            let present = listed.count == 1 ? listed : try listed.filter { try verifiedURL($0) != nil }
            for target in present {
                if let url = try verifiedURL(target) { try files.removeItem(at: url) }
            }
        }
    }

    private func verifiedURL(_ listed: Item) throws -> URL? {
        let url = directory.appendingPathComponent(listed.name, isDirectory: true)
        guard let current = try item(listed.name) else {
            // A missing copy can only satisfy removal. A file or link at its old
            // path is a replacement even if it is no longer a listed Pack.
            guard try look(at: url) == nil else { throw Replaced() }
            return nil
        }
        guard listed.removalTarget == current.removalTarget, sameItem(listed, current), try hasName(listed.name, at: url),
              try look(at: url) == listed.trace else { throw Replaced() }
        return url
    }

    /// A path lookup can resolve a renamed file with different UTF-8 bytes.
    /// Read the directory entry's spelling before replacing or removing it.
    private func hasName(_ name: String, at url: URL) throws -> Bool {
        try url.resourceValues(forKeys: [.nameKey]).name?.utf8.elementsEqual(name.utf8) == true
    }

    private func sameItem(_ listed: Item, _ current: Item) -> Bool {
        switch (listed.result, current.result) {
        case (.success(let old), .success(let new)): return old.isSameContent(as: new)
        case (.failure, .failure): return listed.trace == current.trace
        default: return false
        }
    }

    /// One transaction for App-originated folder item changes across processes.
    private func withItemMutation(for id: String?, request: Request?, _ body: () throws -> Void) throws {
        let lock = active.appendingPathComponent(".leases/items.lock")
        let lease = try VersionLease(lock, exclusive: true, blocking: true)
        try withExtendedLifetime(lease) {
            guard let id, let request else { return try body() }
            try request.history.committed.withLock { latest in
                // Sources in a single drop share a number and run in order.
                guard latest[id, default: 0] <= request.number else { return }
                try body()
                latest[id] = request.number
            }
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
        let id = candidate.manifest.id
        _ = try readRecord(id)
        let name = candidate.manifest.packVersion + "-" + candidate.fingerprint
        let lease = try versionLease(id, name)
        var version = Version(manifest: candidate.manifest, fingerprint: candidate.fingerprint, item: candidate.item,
                              directory: copy(id, name), lease: lease)
        func intact() -> Bool {
            (try? self.candidate(at: version.directory, item: version.item))?.isSameContent(as: candidate) == true
        }
        if intact() { return version }
        // Do not repair a copy that any open context or trial still owns.
        try lease.lock(exclusive: true)
        // Upgrading a flock is not atomic. Recheck under the exclusive lock.
        if !intact() {
            if let recorded = try readRecord(id), recorded.version == name { version.repairedRecord = recorded }
            let parent = version.directory.deletingLastPathComponent()
            try files.createDirectory(at: parent, withIntermediateDirectories: true)
            let staging = parent.appendingPathComponent(".staging-" + name, isDirectory: true)
            if GamePackValidator.nodeKind(atPath: staging.path) != nil { try files.removeItem(at: staging) }
            defer { try? files.removeItem(at: staging) }
            try copyVerified(candidate, to: staging)
            if GamePackValidator.nodeKind(atPath: version.directory.path) != nil { try files.removeItem(at: version.directory) }
            try files.moveItem(at: staging, to: version.directory)
        }
        try lease.lock(exclusive: false)
        // A competing cleanup can acquire the lock during a downgrade;
        // never return an unverified or deleted copy.
        guard intact() else { throw GamePackValidationError.unreadableManifest("The active pack copy changed while acquiring its lease.") }
        return version
    }

    /// Only an absent record leaves the copies unowned. If we cannot read the
    /// owner's exact version and names, neither publication nor collection is safe.
    private func readRecord(_ id: String) throws -> Record? {
        let url = record(id)
        do {
            guard let node = try look(at: url) else { return nil }
            guard node.kind == FileAttributeType.typeRegular.rawValue else { throw CocoaError(.fileReadCorruptFile) }
            return try decodeRecord(Data(contentsOf: url))
        } catch RecordError.newer { throw RecordError.newer }
        catch { throw RecordError.unreadable(error) }
    }

    private func decodeRecord(_ data: Data) throws -> Record {
        // JSONDecoder accepts 1.0 and 1e0 as Int. Inspect the original token,
        // including versions too large for Int, before decoding the v1 fields.
        let (index, ranges) = try TrainerJSON.indexEncodedNumbers(data, uniqueKeys: true)
        guard case .object(let fields) = index.nodes[0], let version = fields["schemaVersion"],
              case .number(let ordinal) = index.nodes[version] else { throw CocoaError(.fileReadCorruptFile) }
        let token = String(decoding: data[ranges[ordinal]], as: UTF8.self)
        guard MGTModuleManifestContract.matches(token, "[1-9][0-9]*") else { throw CocoaError(.fileReadCorruptFile) }
        guard token == "1" else { throw RecordError.newer }
        let saved = try JSONDecoder().decode(Record.self, from: data)
        let pattern = MGTModuleManifestContract.packVersionPattern + "-[0-9a-f]{\(Self.fingerprintLength)}"
        guard MGTModuleManifestContract.matches(saved.version, pattern),
              saved.previous.map({ saved.onTrial && MGTModuleManifestContract.matches($0, pattern) }) ?? true,
              !saved.item.isEmpty, !saved.item.hasPrefix("."), !saved.item.contains("/"), !saved.item.contains("\0")
        else { throw CocoaError(.fileReadCorruptFile) }
        return saved
    }

    /// The version that was open last, if its copy is still intact.
    func lastActive(id: String) -> Active? {
        // Pin the names before releasing the record transaction; verification
        // can run outside it, without making another App wait on filesystem I/O.
        guard let pinned = try? withRecordLock(id, exclusive: false, {
            () -> (Record, VersionLease, VersionLease?)? in
            guard let saved = try readRecord(id),
                  let lease = try? versionLease(id, saved.version, blocking: true) else { return nil }
            let previous = saved.previous.flatMap { try? versionLease(id, $0, blocking: true) }
            return (saved, lease, previous)
        }) else { return nil }
        let (saved, lease, previousLease) = pinned
        func intact(_ name: String, _ lease: VersionLease) -> Version? {
            let directory = copy(id, name)
            guard let current = try? candidate(at: directory, item: saved.item), current.manifest.id == id else { return nil }
            let version = Version(manifest: current.manifest, fingerprint: current.fingerprint, item: saved.item,
                                  directory: directory, lease: lease)
            return version.name == name ? version : nil
        }
        let previous = saved.previous.flatMap { name in previousLease.flatMap { intact(name, $0) } }
        return intact(saved.version, lease).map { Active(record: saved, version: $0, onTrial: saved.onTrial, previous: previous) }
    }

    /// A trial can lose its active copy during a previous App run. Recover its
    /// already recorded rollback instead of sacrificing a verified predecessor
    /// or leaving the otherwise usable pack unmountable.
    func recoverLastActive(id: String) -> Active? {
        if let current = lastActive(id: id) { return current }
        return try? withRecordLock(id, exclusive: true) { () -> Active? in
            guard let saved = try readRecord(id), saved.onTrial, let name = saved.previous,
                  let broken = try? versionLease(id, saved.version, exclusive: true),
                  try withExtendedLifetime(broken, { try copyIsInvalid(id, saved.version, item: saved.item) }),
                  let lease = try? versionLease(id, name),
                  let candidate = try? candidate(at: copy(id, name), item: saved.item), candidate.manifest.id == id else {
                return nil
            }
            let previous = Version(manifest: candidate.manifest, fingerprint: candidate.fingerprint, item: saved.item,
                                   directory: copy(id, name), lease: lease)
            guard previous.name == name else { return nil }
            let restored = Record(version: name, item: saved.item, onTrial: false, previous: nil, generation: UUID())
            try publish(restored, id: id)
            return Active(record: restored, version: previous, onTrial: false, previous: nil)
        }
    }

    func lastActiveIDs() -> [String] {
        ((try? files.contentsOfDirectory(atPath: active.path)) ?? []).filter {
            MGTModuleManifestContract.matches($0, MGTModuleManifestContract.idPattern)
        }.sorted()
    }

    @discardableResult
    func recordActive(_ version: Version, replacing expected: Record? = nil) throws -> Record {
        try write(version, onTrial: false, replacing: expected)
    }

    @discardableResult
    func recordTrial(_ version: Version, previous: Version?, replacing expected: Record? = nil) throws -> Record {
        try write(version, onTrial: true, previous: previous, replacing: expected)
    }

    private func publish(_ next: Record, id: String) throws {
        try JSONEncoder().encode(next).write(to: record(id), options: .atomic)
    }

    private func write(_ version: Version, onTrial: Bool, previous: Version? = nil, replacing expected: Record?) throws -> Record {
        let id = version.manifest.id
        let next = Record(version: version.name, item: version.item, onTrial: onTrial, previous: previous?.name, generation: UUID())
        return try withRecordLock(id, exclusive: true) {
            let saved = try readRecord(id)
            if let saved, saved.sameState(as: next) { return saved } // another App already recorded this outcome
            if let expected {
                guard saved == expected else { throw Replaced() }
            } else if let saved, saved != version.repairedRecord {
                // A cold-start repair may replace a genuinely broken,
                // unleased record, not a valid or merely inaccessible one.
                guard let old = try? versionLease(id, saved.version, exclusive: true),
                      try withExtendedLifetime(old, { try copyIsInvalid(id, saved.version, item: saved.item) }) else {
                    throw Replaced()
                }
                if let previous = saved.previous, previous != version.name {
                    guard let rollback = try? versionLease(id, previous, exclusive: true),
                          try withExtendedLifetime(rollback, { try copyIsInvalid(id, previous, item: saved.item) }) else {
                        throw Replaced()
                    }
                }
            }
            try publish(next, id: id)
            return next
        }
    }

    /// Called only under the record lock and an exclusive copy lease.
    private func copyIsInvalid(_ id: String, _ name: String, item: String) throws -> Bool {
        let source = copy(id, name)
        guard let directory = try look(at: source), directory.kind == FileAttributeType.typeDirectory.rawValue,
              let manifest = try look(at: source.appendingPathComponent(GamePackManifest.fileName)),
              manifest.kind == FileAttributeType.typeRegular.rawValue else { return true }
        do {
            let current = try candidate(at: source, item: item)
            return current.manifest.id != id || current.manifest.packVersion + "-" + current.fingerprint != name
        } catch let failure as GamePackValidationError {
            switch failure {
            case .invalidField, .malformedJSON, .invalidCommands, .symlinkRejected,
                 .missingFile, .unexpectedFile, .fileSizeMismatch, .fileHashMismatch:
                return true
            default: throw failure
            }
        }
    }

    /// Remove only copies no open context, rollback or current disk record needs.
    /// An explicit removal names the record the caller actually removed.
    func discardCopies(id: String, keeping kept: Version? = nil, removing expected: Record? = nil) {
        _ = try? withRecordLock(id, exclusive: true) {
            let saved = try readRecord(id)
            let parent = active.appendingPathComponent(id, isDirectory: true)
            guard let names = try? files.contentsOfDirectory(atPath: parent.path) else { return }
            var protected = Set([saved?.version, saved?.previous].compactMap { $0 })
            var removalLeases: [String: VersionLease] = [:]
            if kept == nil, let saved, saved == expected {
                // Do not delete the only durable record for a version another
                // App (or its rollback trial) still owns.
                for name in protected {
                    removalLeases[name] = try? versionLease(id, name, exclusive: true)
                }
                if removalLeases.count == protected.count {
                    try files.removeItem(at: record(id))
                    protected.removeAll()
                }
            }
            for name in names where name != record(id).lastPathComponent {
                let version = name.hasPrefix(".staging-") ? String(name.dropFirst(".staging-".count)) : name
                guard version != kept?.name, !protected.contains(version),
                      let lease = removalLeases[version] ?? (try? versionLease(id, version, exclusive: true)) else { continue }
                _ = withExtendedLifetime(lease) { try? files.removeItem(at: parent.appendingPathComponent(name)) }
            }
            // Never recursively remove a game directory: another App may
            // already be staging a new version.
            if kept == nil { _ = rmdir(parent.path) }
        }
    }

    private func withRecordLock<T>(_ id: String, exclusive: Bool, _ body: () throws -> T) throws -> T {
        let lease = try versionLease(id, "record", exclusive: exclusive, blocking: true)
        return try withExtendedLifetime(lease, body)
    }

    private func versionLease(_ id: String, _ version: String, exclusive: Bool = false, blocking: Bool = false) throws -> VersionLease {
        // GC never removes the lockfile or its parent. Recreating its inode
        // would let a new App bypass a still-held shared lease.
        let url = active.appendingPathComponent(".leases", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true).appendingPathComponent(version + ".lock")
        return try VersionLease(url, exclusive: exclusive, blocking: blocking)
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
