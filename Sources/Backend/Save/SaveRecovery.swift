import Foundation

extension CoreSaveService {
    var transactions: URL { saveRoot.appendingPathComponent("transactions", isDirectory: true) }

    func recoveryFolders() throws -> [URL] {
        guard try ensureStorage(), try saveDirectory(transactions) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: transactions, includingPropertiesForKeys: nil)
            .filter { try $0.lastPathComponent.hasPrefix(".rollback-") && saveStat($0)?.saveKind == S_IFDIR }
            .sorted { $0.path < $1.path }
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

    // Python and Swift use the same marker. Resolving an entry is monotonic;
    // never infer that a later legitimate edit reopened a verified rollback.
    func unresolved(for selection: Set<SaveKey>? = nil) throws -> [URL] {
        var result = [URL]()
        for folder in try recoveryFolders() {
            let marker = folder.appendingPathComponent("unresolved-targets.json")
            do {
                let directory = try SaveDirectory(root: folder)
                let idle = flock(directory.fd, LOCK_EX | LOCK_NB) == 0
                guard idle || errno == EWOULDBLOCK else { throw savePOSIXError() }
                defer { withExtendedLifetime(directory) {} }
                var metadata: SaveObject
                var changed = false
                if try saveStat(marker) != nil {
                    metadata = try BackendFiles.json(SaveDirectory(root: folder).read(marker.lastPathComponent))
                } else {
                    guard idle else { result.append(folder); continue }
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
                    // A writer can still install new bytes after an observer
                    // sees the baseline. Its live marker must not be resolved.
                    if !idle {
                        if selection?.contains(key) ?? true { pending = true }
                        continue
                    }
                    let expected = item["sha256"] as? String
                    let current = try saveStat(file.url) == nil ? nil : try file.digest()
                    if current == expected {
                        entries[index]["resolved"] = true
                        changed = true
                    } else if selection?.contains(key) ?? true { pending = true }
                }
                if changed {
                    metadata["targets"] = entries
                    try writeSaveJSON(metadata, at: marker)
                }
                if pending { result.append(folder) }
            } catch {
                // An unreadable or unscoped marker protects all targets.
                if try saveStat(folder) != nil { result.append(folder) }
            }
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
