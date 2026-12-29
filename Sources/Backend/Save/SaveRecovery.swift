#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

struct SaveLeftover {
    enum Kind: String { case interruptedCapture, setAsideRestore }

    let kind: Kind
    let url: URL

    var row: SaveObject {
        ["name": url.lastPathComponent, "kind": kind.rawValue, "path": url.savePhysicalPath,
         "storageBytes": SaveSnapshot.storageBytes(url) as Any? ?? NSNull()]
    }
}

extension CoreSaveService {
    var transactions: URL { saveRoot.appendingPathComponent("transactions", isDirectory: true) }

    func recoveryFolders() throws -> [URL] {
        guard try ensureStorage(), try saveDirectory(transactions) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: transactions, includingPropertiesForKeys: nil)
            .filter { try $0.lastPathComponent.hasPrefix(".rollback-") && saveStat($0)?.saveKind == S_IFDIR }
            .sorted { $0.path < $1.path }
    }

    /// Create a capture directory and hold its lock until the capture ends.
    /// The parent lock keeps `leftovers` from finding it before it is owned.
    func openCapture(_ root: URL) throws -> SaveDirectory {
        let parent = try SaveDirectory(root: root.deletingLastPathComponent())
        guard flock(parent.fd, LOCK_EX) == 0 else { throw savePOSIXError() }
        defer { _ = flock(parent.fd, LOCK_UN) }
        guard mkdir(root.path, 0o700) == 0 else { throw savePOSIXError() }
        let owner = try SaveDirectory(root: root)
        guard flock(owner.fd, LOCK_EX) == 0 else { throw savePOSIXError() }
        return owner
    }

    /// The locked directory of an interrupted capture, or nil while a transaction still owns it.
    private func interruptedCapture(_ url: URL) throws -> SaveDirectory? {
        let parent = try SaveDirectory(root: url.deletingLastPathComponent())
        guard flock(parent.fd, LOCK_EX) == 0 else { throw savePOSIXError() }
        defer { _ = flock(parent.fd, LOCK_UN) }
        let directory = try SaveDirectory(root: url)
        if flock(directory.fd, LOCK_EX | LOCK_NB) == 0 { return directory }
        guard errno == EWOULDBLOCK || errno == EAGAIN else { throw savePOSIXError() }
        return nil
    }

    /// Files that an interrupted capture or an unusable queued restore left
    /// behind. The player removes them; nothing here is cleaned up automatically.
    func leftovers() throws -> [SaveLeftover] {
        guard try ensureStorage() else { return [] }
        var found = [SaveLeftover]()
        for (parent, prefix) in [(transactions, ".preparing-"), (snapshots, ".snapshot-")] where try saveDirectory(parent) {
            for url in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            where try url.lastPathComponent.hasPrefix(prefix) && saveStat(url)?.saveKind == S_IFDIR {
                // A capture that ends meanwhile, or whose owner is unknown, is not a leftover.
                if (try? interruptedCapture(url)) != nil { found.append(SaveLeftover(kind: .interruptedCapture, url: url)) }
            }
        }
        for url in try FileManager.default.contentsOfDirectory(at: saveRoot, includingPropertiesForKeys: nil)
        where url.lastPathComponent.hasPrefix(staged.lastPathComponent + ".corrupt-") {
            found.append(SaveLeftover(kind: .setAsideRestore, url: url))
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    func deleteLeftover(_ name: String) throws -> SaveObject {
        // Canonically equivalent spellings can name different directory
        // entries. Require one unambiguous match with the exact listed bytes.
        let matches = try leftovers().filter { $0.url.lastPathComponent == name }
        guard matches.count == 1, let item = matches.first,
              item.url.lastPathComponent.utf8.elementsEqual(name.utf8) else {
            throw SaveFailure.missing("Leftover does not exist.")
        }
        let path = item.url.savePhysicalPath
        if item.kind == .interruptedCapture {
            guard let owner = try interruptedCapture(item.url) else { throw SaveFailure.busy("Capture is still running.") }
            defer { _ = flock(owner.fd, LOCK_UN) }
            try FileManager.default.removeItem(at: item.url)
        } else {
            try FileManager.default.removeItem(at: item.url)
        }
        return ["deleted": true, "name": name, "path": path]
    }

    func recoveryMarker(paths: [SaveKey: String], baseline: [SaveKey: String], resolved: Bool = false) -> SaveObject {
        let targets = paths.keys.sorted().map { key -> SaveObject in
            var entry: SaveObject = key.identity
            entry["path"] = paths[key]
            entry["sha256"] = baseline[key] as Any? ?? NSNull()
            entry["resolved"] = resolved
            return entry
        }
        return ["schemaVersion": 1, "targets": targets]
    }

    // Resolving a recovery marker entry is monotonic;
    // never infer that a later legitimate edit reopened a verified rollback.
    func unresolved(for selection: Set<SaveKey>? = nil, admittingWrite: Bool = false) throws -> [URL] {
        var result = [URL]()
        for folder in try recoveryFolders() {
            let marker = folder.appendingPathComponent("unresolved-targets.json")
            var activeWrite = false
            do {
                let directory = try SaveDirectory(root: folder)
                let canResolve = flock(directory.fd, LOCK_EX | LOCK_NB) == 0
                if !canResolve, errno != EWOULDBLOCK && errno != EAGAIN { throw savePOSIXError() }
                defer { if canResolve { _ = flock(directory.fd, LOCK_UN) } }
                var metadata: SaveObject
                var changed = false
                if try saveStat(marker) != nil {
                    metadata = try BackendFiles.json(directory.read(marker.lastPathComponent))
                } else {
                    let files = try SaveSnapshot.members(in: folder.appendingPathComponent("files"))
                    let baseline = try files.mapValues { try $0.digest() }
                    let keys = try Set(resolve().map(\.key)).union(baseline.keys)
                    let paths = Dictionary(uniqueKeysWithValues: try keys.map { ($0, try live($0).physicalPath) })
                    metadata = recoveryMarker(paths: paths, baseline: baseline)
                    changed = true
                }
                guard try BackendFiles.schemaVersion(metadata) == 1,
                      var entries = metadata["targets"] as? [SaveObject] else {
                    throw SaveFailure.invalid("Unknown recovery metadata.")
                }
                var pending = false
                for index in entries.indices {
                    let item = entries[index]
                    guard let resolved = saveBool(item["resolved"] ?? false) else {
                        throw SaveFailure.invalid("Invalid recovery state.")
                    }
                    if resolved { continue }
                    guard let id = item["rootId"] as? String, let path = item["relativePath"] as? String,
                          let original = item["path"] as? String, original.hasPrefix("/"),
                          item["sha256"] is NSNull || (item["sha256"] as? String)?.wholeMatch(of: #/[0-9a-f]{64}/#) != nil
                    else { throw SaveFailure.invalid("Invalid recovery target.") }
                    let key = SaveKey(rootID: id, relativePath: path)
                    let file = try live(key)
                    // Never open arbitrary absolute paths supplied by a marker.
                    guard file.physicalPath == original else {
                        if selection == nil { pending = true }
                        continue
                    }
                    let selected = selection?.contains(key) ?? true
                    if !canResolve && admittingWrite && selected {
                        activeWrite = true
                        continue
                    }
                    let expected = item["sha256"] as? String
                    let current = try saveStat(file.url) == nil ? nil : try file.digest()
                    if current == expected {
                        // A live writer still owns both sides of the exchange.
                        if canResolve {
                            entries[index]["resolved"] = true
                            changed = true
                        }
                    } else if selected { pending = true }
                }
                if canResolve && changed {
                    metadata["targets"] = entries
                    try writeSaveJSON(metadata, at: marker)
                }
                if pending { result.append(folder) }
            } catch {
                // An unreadable or unscoped marker protects all targets.
                if try saveStat(folder) != nil { result.append(folder) }
            }
            if activeWrite { throw SaveFailure.busy("Another save transaction is active.") }
        }
        return result
    }
}

extension SaveFile {
    var physicalPath: String {
        var url = url, suffix = [String]()
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            suffix.append(url.lastPathComponent)
            url.deleteLastPathComponent()
        }
        return ([url.savePhysicalPath] + suffix.reversed()).joined(separator: "/")
    }
}
