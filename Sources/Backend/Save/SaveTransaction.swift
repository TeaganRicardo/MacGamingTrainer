import Darwin
import Foundation

// RENAME_SWAP retains the precise inode the game had published at install.
// A plain rename followed by copying our backup over the file on failure
// could silently discard a concurrent save.
private final class SaveChange {
    let file: SaveFile
    let directory: SaveDirectory
    let holding = ".trainer-hot-save-" + saveNonce()
    let baseline: String?
    let desired: String?
    private var stagedInode: ino_t?
    private(set) var installed = false
    var name: String { file.url.lastPathComponent }

    init(file: SaveFile, baseline: String?, desired: String?) throws {
        self.file = file
        directory = try file.directory(create: true)
        self.baseline = baseline
        self.desired = desired
    }

    func stage(_ source: SaveFile, data: Data?) throws {
        try directory.stage(holding, metadataFrom: source, bytes: data)
        let staged = try directory.digest(holding)
        guard staged.hash == desired else { throw SaveFailure.restore("Staged file failed verification.") }
        stagedInode = staged.inode
    }

    private func move(_ from: String, _ to: String, exchange: Bool = false) throws {
        let flags = UInt32(exchange ? RENAME_SWAP : RENAME_EXCL)
        guard renameatx_np(directory.fd, from, directory.fd, to, flags) == 0 else { throw savePOSIXError() }
    }

    func install() throws {
        try directory.verify()
        if desired == nil { try move(name, holding) }
        else { try move(holding, name, exchange: baseline != nil) }
        installed = true
        guard fsync(directory.fd) == 0 else { throw savePOSIXError() }
        try verifyDisplaced()
    }

    func verifyDisplaced() throws {
        if let baseline, try directory.digest(holding).hash != baseline {
            throw SaveFailure.restore("Concurrent save at install.")
        }
        try directory.verify()
    }

    private func identity(_ name: String) throws -> (ino_t?, String?) {
        do {
            let value = try directory.digest(name)
            return (value.inode, value.hash)
        } catch POSIXError.ENOENT { return (nil, nil) }
    }

    // Return false when a later independent publication had to be retained.
    func undo(checkpoint: Bool) throws -> Bool {
        let displaced = try identity(holding).1
        guard try identity(name) == (stagedInode, desired) else {
            if baseline != nil, displaced != baseline || !checkpoint {
                throw SaveFailure.restore("A second save must be preserved.")
            }
            try directory.verify()
            return false
        }
        if baseline == nil { try move(name, holding) }
        else { try move(holding, name, exchange: desired != nil) }
        guard fsync(directory.fd) == 0 else { throw savePOSIXError() }
        if stagedInode != nil, try identity(holding) != (stagedInode, desired) {
            if baseline == nil {
                try directory.verify()
                try move(holding, name)
                return false
            }
            throw SaveFailure.restore("Concurrent save during rollback.")
        }
        try directory.verify()
        guard try identity(name).1 == displaced else { throw SaveFailure.restore("Rollback verification failed.") }
        return baseline == displaced
    }

    func cleanup() throws {
        if unlinkat(directory.fd, holding, 0) != 0, errno != ENOENT { throw savePOSIXError() }
        guard fsync(directory.fd) == 0 else { throw savePOSIXError() }
    }

    var note: SaveObject {
        ["target": file.url.path, "holdingPath": directory.url.appendingPathComponent(holding).path]
    }
}

extension CoreSaveService {
    func replace(_ edits: [SaveKey: Data], expectedPaths: [SaveKey: String], allowRunning: Bool = true,
                 verify: () throws -> Void) throws -> SaveObject {
        guard !edits.isEmpty, Set(edits.keys) == Set(expectedPaths.keys) else {
            throw SaveFailure.request("Every replacement needs a selected destination.")
        }
        let hot = try running()
        if hot && !allowRunning { throw SaveFailure.targetRunning }
        var result = try transact(edits: edits, expectedPaths: expectedPaths, hot: hot, verify: verify)
        if let id = result["previousSnapshotId"] as? String { result["retention"] = afterSuccessfulEdit(id) }
        return result
    }

    func transact(snapshot: SaveSnapshot? = nil, preserve: Bool = true, record: (String) throws -> Void = { _ in },
                  edits: [SaveKey: Data] = [:], expectedPaths: [SaveKey: String] = [:],
                  hot: Bool, verify: () throws -> Void = {}) throws -> SaveObject {
        let owned: Set<SaveKey>? = snapshot == nil ? Set(edits.keys) : nil
        let desired = snapshot?.hashes ?? edits.mapValues(saveHash)
        let files = try resolve(owned: owned)
        let keys = owned ?? Set(files.map(\.key)).union(desired.keys)
        if let previous = try unresolved(for: keys).first {
            throw SaveFailure.rollback(previous, "A previous transaction needs recovery.")
        }
        if (hot || owned != nil), try provider.restoreBusy(files: files) {
            throw SaveFailure.busy("Save files are busy.")
        }
        func verifyRunning() throws {
            if !hot, try running() { throw SaveFailure.targetRunning }
        }
        func verifyTargets() throws {
            for (key, path) in expectedPaths where try live(key).physicalPath != path {
                throw SaveFailure.changed("The selected destination changed.")
            }
        }
        try verifyRunning()
        try verifyTargets()
        _ = try ensureStorage(create: true)
        _ = try saveDirectory(transactions, create: true)
        let root = URL(fileURLWithPath: transactions.savePhysicalPath)
            .appendingPathComponent(".rollback-" + saveNonce(), isDirectory: true)
        guard mkdir(root.path, 0o700) == 0 else { throw savePOSIXError() }
        let marker = root.appendingPathComponent("unresolved-targets.json")
        var changes = [SaveChange]()
        var checkpoint: SaveSnapshot?
        var baseline = [SaveKey: String]()
        var result: SaveObject
        func cleanup() throws {
            for change in changes { try change.cleanup() }
            try FileManager.default.removeItem(at: root)
        }
        do {
            let capture = try SaveCapture(at: root, files: files, owned: owned) { try self.resolve(owned: owned) }
            baseline = capture.hashes
            if let owned, !owned.isSubset(of: baseline.keys) {
                throw SaveFailure.changed("The selected save is no longer present.")
            }
            let sources = Dictionary(uniqueKeysWithValues: (snapshot?.files ?? capture.files).map { ($0.key, $0) })
            for key in desired.keys.sorted() + keys.subtracting(desired.keys).sorted() {
                changes.append(try SaveChange(file: live(key), baseline: baseline[key], desired: desired[key]))
            }
            if preserve, !capture.files.isEmpty {
                let origin = owned == nil ? "preRestore" : "automaticPreEdit"
                let backup = try createSnapshot(hot: hot, origin: origin) { capture.files }
                guard backup.hashes == baseline else { throw SaveFailure.restore("Checkpoint differs from captured data.") }
                checkpoint = backup
                try record(backup.id)
            }
            if owned != nil, try provider.restoreBusy(files: resolve(owned: owned)) {
                throw SaveFailure.busy("Save files are busy.")
            }
            try SaveCapture.verify(hashes: baseline, files: resolve(owned: owned), owned: owned)
            try verifyTargets()
            try writeSaveJSON(recoveryMarker(keys: keys, baseline: baseline), at: marker)
            try writeSaveJSON(["reason": "Interrupted save transaction.", "files": changes.map(\.note)],
                              at: root.appendingPathComponent("hot-files.json"))
            BackendFiles.syncDirectory(transactions)
            for change in changes {
                let key = change.file.key
                if let source = sources[key] { try change.stage(source, data: edits[key]) }
                try verifyRunning()
                try change.install()
            }
            func verifySet() throws {
                try SaveCapture.verify(hashes: desired, files: resolve(owned: owned), owned: owned)
            }
            try verifySet()
            try verify()
            if owned != nil { try verifySet() }
            if hot {
                Thread.sleep(forTimeInterval: 0.05)
                try verifySet()
            }
            for change in changes { try change.verifyDisplaced() }
            try verifyRunning()
            result = ["hot": hot, "fileCount": desired.count,
                      "previousSnapshotId": checkpoint?.id as Any? ?? NSNull()]
            if let snapshot {
                result["restored"] = true
                result["snapshotId"] = snapshot.id
            } else { result["replaced"] = true }
            if let warning = checkpoint?.manifest["namingWarning"] as? String, !warning.isEmpty {
                result["namingWarning"] = warning
            }
        } catch {
            let installed = changes.filter(\.installed)
            var failures = [String]()
            var concurrent = false
            for change in installed.reversed() {
                do {
                    if try !change.undo(checkpoint: checkpoint != nil) { concurrent = true }
                } catch { failures.append(String(describing: error)) }
            }
            if !failures.isEmpty {
                // Leave the verified baseline, holding files, and the claim intact.
                do {
                    let mutated = Set(installed.map(\.file.key))
                    try writeSaveJSON(recoveryMarker(keys: mutated, baseline: baseline), at: marker)
                } catch { failures.append(String(describing: error)) }
                throw SaveFailure.rollback(root, failures.joined(separator: "; "))
            }
            do { try cleanup() }
            catch { NSLog("Save rollback cleanup failed: %@", String(describing: error)) }
            if installed.isEmpty, let failure = error as? SaveFailure { throw failure }
            if concurrent && owned != nil { throw SaveFailure.changed("A newer live save was preserved.") }
            throw SaveFailure.restore(String(describing: error))
        }
        do { try cleanup() }
        catch {
            result["maintenanceWarning"] = "rollback_cleanup_failed"
            do {
                try writeSaveJSON(recoveryMarker(keys: keys, baseline: baseline, resolved: true), at: marker)
            } catch { NSLog("Save cleanup marker failed: %@", String(describing: error)) }
        }
        return result
    }
}

extension SaveFailure {
    static var targetRunning: Self {
        Self("save_target_running", "host.save.error.targetRunning", "Game started during a stopped-only operation.")
    }
}
