#if canImport(Darwin)
import Darwin
#else
import Glibc
import MGTLinuxWorker
#endif
import Foundation

func saveNonce() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

func saveTime(_ date: Date = Date(), format: String = "yyyy-MM-dd'T'HH:mm:ss") -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    return formatter.string(from: date)
}

func writeSaveJSON(_ object: SaveObject, at url: URL, beforeReplace: () throws -> Void = {}) throws {
    var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    data.append(10)
    try BackendFiles.write(data, to: url, beforeReplace: beforeReplace)
}

// A failed atomic operation must not degrade to check-then-rename.
func saveMove(_ fd: Int32, _ from: String, _ to: String, exchange: Bool = false) throws {
    try AtomicFilePublication.move(fd, from, to, exchange: exchange)
}

extension SaveDirectory {
    // A case-insensitive volume may open a different spelling. Ask about
    // the open directory itself, and fall back to enumeration if unavailable.
    fileprivate func hasExactName(_ name: String) -> Bool? {
        #if canImport(Darwin)
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0 else { return nil }
        #else
        var path = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = readlink("/proc/self/fd/\(fd)", &path, path.count)
        guard length > 0, length < path.count else { return nil }
        #endif
        return path.prefix(while: { $0 != 0 }).split(separator: UInt8(ascii: "/")).last?.elementsEqual(name.utf8)
    }

    #if canImport(Darwin)
    // A new inode may inherit ordinary user flags, but never a lock, an
    // entitlement requirement, or the source filesystem's storage state.
    static func stagedFlags(_ flags: UInt32) -> UInt32 {
        flags & UInt32(UF_NODUMP | UF_OPAQUE | UF_TRACKED | UF_HIDDEN)
    }
    #endif

    // For an edit the bytes are new, but Finder tags, permissions and ordinary
    // flags belong to the displaced file. Restore also preserves timestamps.
    @discardableResult
    func stage(_ name: String, metadataFrom source: SaveFile, bytes: Data? = nil,
               captureDigest: Bool = false) throws -> String? {
        let parent = try source.directory()
        let input = try parent.openFile(source.url.lastPathComponent)
        let digest = try stage(name, from: input, bytes: bytes, captureDigest: captureDigest)
        try parent.verify()
        return digest
    }

    func stage(_ name: String, from input: FileHandle, bytes: Data? = nil,
               captureDigest: Bool) throws -> String? {
        let inputFD = input.fileDescriptor
        var meta = stat()
        guard fstat(inputFD, &meta) == 0 else { throw savePOSIXError() }
        // A rotating sibling can disappear from the directory between the
        // digest and copy. Both operations must refer to one open version.
        let digest = captureDigest ? try saveDigest(input) : nil
        if captureDigest { try input.seek(toOffset: 0) }
        let dest = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard dest >= 0 else { throw savePOSIXError() }
        let output = FileHandle(fileDescriptor: dest, closeOnDealloc: true)
        if let bytes { try output.write(contentsOf: bytes) }
        #if canImport(Darwin)
        let flags = copyfile_flags_t(COPYFILE_XATTR | (bytes == nil ? COPYFILE_DATA : 0))
        guard fcopyfile(inputFD, dest, nil, flags) == 0,
              fchmod(dest, meta.st_mode & 0o7777) == 0 else { throw savePOSIXError() }
        let ordinary = Self.stagedFlags(meta.st_flags)
        if ordinary != 0, fchflags(dest, ordinary) != 0 {
            throw savePOSIXError()
        }
        if bytes == nil, futimens(dest, [meta.st_atimespec, meta.st_mtimespec]) != 0 { throw savePOSIXError() }
        #else
        if bytes == nil {
            while let chunk = try input.read(upToCount: 128 * 1024), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            guard futimens(dest, [meta.st_atim, meta.st_mtim]) == 0 else { throw savePOSIXError() }
        }
        guard fchmod(dest, meta.st_mode & 0o7777) == 0 else { throw savePOSIXError() }
        #endif
        try output.synchronize()
        try output.close()
        try input.close()
        try verify()
        return digest
    }
}

struct SaveCapture {
    let files: [SaveFile]
    let hashes: [SaveKey: String]

    init(at root: URL, files: [SaveFile], owned: Set<SaveKey>? = nil, refresh: () throws -> [SaveFile]) throws {
        let copies = root.appendingPathComponent("files", isDirectory: true)
        var hashes = [SaveKey: String]()
        var rows = [SaveFile]()
        for file in files {
            let key = file.key
            let mustMatch = owned?.contains(key) ?? true
            let target = SaveFile(key: key, url: copies.appendingPathComponent(key.rootID + "/" + key.relativePath))
            let parent = try target.directory(create: true)
            let name = target.url.lastPathComponent
            do {
                for attempt in 1...3 {
                    let expected = try parent.stage(name, metadataFrom: file, captureDigest: true)
                    let copied = try parent.digest(name).hash
                    if copied == expected {
                        hashes[key] = copied
                        rows.append(target)
                        break
                    }
                    guard !mustMatch, attempt < 3 else { throw SaveFailure.busy("Save changed while copying.") }
                    guard unlinkat(parent.fd, name, 0) == 0 else { throw savePOSIXError() }
                }
            } catch POSIXError.ENOENT where !mustMatch {
                // An unowned rotating file may vanish between discovery and open.
                if unlinkat(parent.fd, name, 0) != 0, errno != ENOENT { throw savePOSIXError() }
            }
        }
        try Self.verify(hashes: hashes, files: refresh(), owned: owned)
        self.files = rows
        self.hashes = hashes
    }

    static func verify(hashes: [SaveKey: String], files: [SaveFile], owned: Set<SaveKey>?) throws {
        let relevant = files.filter { owned?.contains($0.key) ?? true }
        let keys = Set(hashes.keys.filter { owned?.contains($0) ?? true })
        guard Set(relevant.map(\.key)) == keys else { throw SaveFailure.busy("Save membership changed.") }
        for file in relevant where try file.digest() != hashes[file.key] {
            throw SaveFailure.busy("Save data changed.")
        }
    }
}

extension CoreSaveService {
    func backup(name: String? = nil) throws -> SaveSnapshot {
        let hot = try running()
        if hot && !spec.hotBackup { throw SaveFailure.busy("Live backup is disabled.") }
        for attempt in 0...3 {
            do {
                return try createSnapshot(hot: hot, origin: "manual", name: name) { try self.resolve() }
            } catch let error as SaveFailure where hot && error.code == "save_busy" && attempt < 3 {
                Thread.sleep(forTimeInterval: 0.08 * Double(attempt + 1))
            }
        }
        throw SaveFailure.busy("Save did not become stable.")
    }

    func createSnapshot(hot: Bool, origin: String, name: String? = nil,
                        resolve: () throws -> [SaveFile]) throws -> SaveSnapshot {
        let current = try resolve()
        guard !current.isEmpty else { throw SaveFailure.missing("No saves were found.") }
        let explicit = try name.map { try SaveSnapshot.displayName($0) }
        let now = Date()
        let created = saveTime(now)
        let id = "snap-" + saveTime(now, format: "yyyyMMdd-HHmmss") + "-" + String(saveNonce().prefix(8))
        _ = try ensureStorage(create: true)
        _ = try saveDirectory(snapshots, create: true)
        let stage = snapshots.appendingPathComponent(".snapshot-" + saveNonce(), isDirectory: true)
        let owner = try openCapture(stage)
        defer { _ = flock(owner.fd, LOCK_UN) }
        var published = false
        defer {
            if !published {
                do { try FileManager.default.removeItem(at: stage) }
                catch { NSLog("Save snapshot staging cleanup failed: %@", SaveFailure.diagnostic(for: error)) }
            }
        }
        let capture = try SaveCapture(at: stage, files: current, refresh: resolve)
        // Name the copies being published: the game may already have replaced the live files.
        let stamp = SaveSnapshot.displayTimestamp(for: created)
        var label = stamp, warning = "", details = [String](), localized = SaveObject()
        do {
            if let names = try provider.describeSnapshot(files: capture.files, createdAt: created) {
                if let value = names["defaultName"], !(value is NSNull) { label = try SaveSnapshot.displayName(value) }
                details = try SaveSnapshot.details(names["nameDetails"])
                localized = try SaveSnapshot.localized(names["localizedPresentation"])
            }
        } catch {
            label = stamp
            details = []
            localized = [:]
            warning = "provider_invalid"
        }
        let entries = try capture.files.map { file -> SaveObject in
            guard let info = try saveStat(file.url) else { throw SaveFailure.invalid("Snapshot member disappeared.") }
            var row: SaveObject = file.key.identity
            row["sha256"] = capture.hashes[file.key]
            row["size"] = info.st_size
            return row
        }
        var timestamp = timespec()
        guard clock_gettime(CLOCK_REALTIME, &timestamp) == 0 else { throw savePOSIXError() }
        let ts = UInt64(timestamp.tv_sec) * 1_000_000_000 + UInt64(timestamp.tv_nsec)
        let manifest: SaveObject = [
            "schemaVersion": 1, "snapshotId": id, "gameId": gameID, "origin": origin,
            "createdAt": created, "createdAtNs": String(ts), "hot": hot,
            "protected": origin != "automaticPreEdit" || explicit != nil, "retentionEligible": false,
            "displayName": explicit ?? label, "automaticName": explicit == nil && !localized.isEmpty,
            "nameDetails": details, "localizedPresentation": localized, "namingWarning": warning,
            "files": entries
        ]
        try writeSaveJSON(manifest, at: stage.appendingPathComponent("manifest.json"))
        let destination = snapshots.appendingPathComponent(id)
        try saveMove(AT_FDCWD, stage.path, destination.path)
        published = true
        BackendFiles.syncDirectory(snapshots)
        return try snapshot(id)
    }

    func updateSnapshot(_ id: String, edit: (inout SaveObject) throws -> Void) throws -> SaveObject {
        let owner = try ownRestore()
        defer { _ = flock(owner.fd, LOCK_UN) }
        return try updateSnapshot(id, ownedBy: owner, edit: edit)
    }

    func updateSnapshot(_ id: String, ownedBy owner: SaveDirectory,
                        edit: (inout SaveObject) throws -> Void) throws -> SaveObject {
        let opened = try openSnapshot(id)
        var item = opened.item
        try edit(&item.manifest)
        func verify() throws {
            try owner.verify()
            try opened.verify()
        }
        // The publisher can create its parent. Refuse a vanished folder
        // before staging as well as immediately before the atomic rename.
        try verify()
        try writeSaveJSON(item.manifest, at: item.directory.appendingPathComponent("manifest.json"), beforeReplace: verify)
        return item.row
    }

    func inventoryFolder(_ id: String) throws -> URL {
        guard SaveKey.component(id), id.hasPrefix("snap-") else { throw SaveFailure.request("Invalid snapshot ID.") }
        // Retention rechecks each candidate before removal. Generated ASCII
        // names have no canonical twins, so avoid rescanning all siblings.
        if SaveSnapshot.isGeneratedID(id) {
            let folder = snapshots.appendingPathComponent(id, isDirectory: true)
            guard try ensureStorage(), try saveDirectory(snapshots), try saveStat(folder)?.saveKind == S_IFDIR else {
                throw SaveFailure.missing("Snapshot does not exist.")
            }
            if let selected = try? SaveDirectory(root: snapshots, subpath: id), let matches = selected.hasExactName(id) {
                guard matches else { throw SaveFailure.missing("Snapshot does not exist.") }
                try selected.verify()
                return folder
            }
        }
        // Damaged folders can have non-ASCII names. A canonically equivalent
        // spelling must never select a different entry for permanent deletion.
        let matches = try inventory().filter { $0.lastPathComponent == id }
        guard matches.count == 1, let folder = matches.first,
              folder.lastPathComponent.utf8.elementsEqual(id.utf8) else {
            throw SaveFailure.missing("Snapshot does not exist.")
        }
        return folder
    }

    func deleteSnapshot(_ id: String, reviewed: OpenSnapshot? = nil) throws -> SaveObject {
        let directory = try inventoryFolder(id)
        let manifest: Data?
        do {
            // A missing or damaged manifest can go; an unreadable one may be a newer version's.
            manifest = try saveStat(directory.appendingPathComponent("manifest.json"))?.saveKind == S_IFREG
                ? SaveDirectory(root: directory).read("manifest.json") : nil
        } catch { throw SaveFailure.unreadable(SaveFailure.diagnostic(for: error)) }
        if let manifest, let metadata = try? BackendFiles.versionedJSON(manifest, through: 1),
           let version = SaveSnapshot.newerVersion(metadata) {
            throw SaveFailure.newer("host.save.error.newerSnapshot", version)
        }
        let path = directory.savePhysicalPath
        if let reviewed {
            guard reviewed.item.id == id else { throw SaveFailure.busy("Backup changed.") }
            try reviewed.verify()
        }
        try FileManager.default.removeItem(at: directory)
        return ["deleted": true, "id": id, "path": path]
    }
}
