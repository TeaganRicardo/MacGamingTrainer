#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

// An atomic exchange retains the precise inode the game had published at install.
// A plain rename followed by copying our backup over the file on failure
// could silently discard a concurrent save.
private final class SaveChange {
    let file: SaveFile
    let directory: SaveDirectory
    let targetPath: String
    let holding = ".trainer-hot-save-" + saveNonce()
    let baseline: String?
    let desired: String?
    private var stagedInode: ino_t?
    private(set) var installed = false
    var name: String { file.url.lastPathComponent }

    init(file: SaveFile, baseline: String?, desired: String?) throws {
        self.file = file
        directory = try file.directory(create: true)
        targetPath = file.physicalPath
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
        try saveMove(directory.fd, from, to, exchange: exchange)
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
        // Do not move an uncheckpointed writer's inode in a detached tree.
        if displaced != baseline { try directory.verify() }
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
        let parent = URL(fileURLWithPath: targetPath).deletingLastPathComponent()
        return ["target": targetPath, "holdingPath": parent.appendingPathComponent(holding).path]
    }

    func recoveryNote(at root: URL, failures: inout [String]) -> SaveObject {
        var result = note
        guard installed, !directory.isCurrent else { return result }
        // The parent can move before or during the inverse exchange. Only
        // the original directory descriptor still identifies both entries.
        for (entry, folder, field) in [(holding, "hot-displaced", "recoveryCopyPath"),
                                       (name, "hot-relocated-live", "relocatedLiveCopyPath")] {
            do {
                let source: FileHandle
                do { source = try directory.openFile(entry) }
                catch POSIXError.ENOENT { continue }
                let key = file.key
                let path = root.appendingPathComponent(folder + "/" + key.rootID + "/" + key.relativePath)
                let parent = try SaveFile(key: key, url: path).directory(create: true)
                let expected = try parent.stage(name, from: source, captureDigest: true)
                guard try parent.digest(name).hash == expected else {
                    throw SaveFailure.restore("Recovery copy changed during capture.")
                }
                guard fsync(parent.fd) == 0 else { throw savePOSIXError() }
                result[field] = path.path
            } catch {
                // A failed capture on one side must not suppress the other.
                failures.append("\(field): \(SaveFailure.diagnostic(for: error))")
            }
        }
        return result
    }
}

extension CoreSaveService {
    func replace(_ edits: [SaveKey: Data], expectedPaths: [SaveKey: String],
                 expectedHashes: [SaveKey: String] = [:], allowRunning: Bool = true,
                 verify: () throws -> Void) throws -> SaveObject {
        guard !edits.isEmpty, Set(edits.keys) == Set(expectedPaths.keys),
              Set(expectedHashes.keys).isSubset(of: Set(edits.keys)) else {
            throw SaveFailure.request("Every replacement needs a selected destination.")
        }
        let hot = try running()
        if hot && !allowRunning { throw SaveFailure.targetRunning }
        var result = try transact(edits: edits, expectedPaths: expectedPaths,
                                  expectedHashes: expectedHashes, hot: hot, verify: verify)
        if let id = result["previousSnapshotId"] as? String { result["retention"] = afterSuccessfulEdit(id) }
        return result
    }

    func recoverSlot(_ key: SaveKey, bytes: Data, expectedPath: String, expectedSHA256: String,
                     verify: () throws -> Void) throws -> SaveObject {
        try transact(edits: [key: bytes], expectedPaths: [key: expectedPath],
                     confirmedSlot: (key, expectedSHA256), hot: false, verify: verify)
    }

    func transact(snapshot: SaveSnapshot? = nil, preserve: Bool = true, record: (String) throws -> Void = { _ in },
                  edits: [SaveKey: Data] = [:], expectedPaths: [SaveKey: String] = [:],
                  expectedHashes: [SaveKey: String] = [:],
                  confirmedSlot: (key: SaveKey, hash: String)? = nil,
                  hot: Bool, verify: () throws -> Void = {}) throws -> SaveObject {
        let owned: Set<SaveKey>? = snapshot == nil ? Set(edits.keys) : nil
        let desired = snapshot?.hashes ?? edits.mapValues(saveHash)
        let files = try resolve(owned: owned)
        let keys = owned ?? Set(files.map(\.key)).union(desired.keys)
        if let previous = try unresolved(for: keys, admittingWrite: true).first {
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
        // Selected destination digests are independent of recovery's
        // confirmed-slot mode and must not change the pre-edit backup origin.
        for (key, hash) in expectedHashes {
            guard let file = files.first(where: { $0.key == key }) else {
                throw SaveFailure.changed("The selected save is no longer present.")
            }
            do {
                guard try file.digest() == hash else {
                    throw SaveFailure.changed("The selected save changed.")
                }
            } catch POSIXError.ENOENT { throw SaveFailure.changed("The selected save is no longer present.") }
        }
        if let confirmedSlot {
            guard let file = files.first(where: { $0.key == confirmedSlot.key }) else {
                throw SaveFailure.changed("The confirmed save is no longer present.")
            }
            do {
                guard try file.digest() == confirmedSlot.hash else {
                    throw SaveFailure.changed("The confirmed save changed.")
                }
            } catch POSIXError.ENOENT { throw SaveFailure.changed("The confirmed save is no longer present.") }
        }
        try verifyRunning()
        try verifyTargets()
        _ = try ensureStorage(create: true)
        _ = try saveDirectory(transactions, create: true)
        let parent = URL(fileURLWithPath: transactions.savePhysicalPath)
        let nonce = saveNonce()
        // An interrupted capture has not touched live files. Keep it private
        // until the complete baseline and recovery metadata are durable.
        var root = parent.appendingPathComponent(".preparing-" + nonce, isDirectory: true)
        let published = parent.appendingPathComponent(".rollback-" + nonce, isDirectory: true)
        var marker: URL { root.appendingPathComponent("unresolved-targets.json") }
        let owner = try openCapture(root)
        defer { _ = flock(owner.fd, LOCK_UN) }
        var changes = [SaveChange]()
        var checkpoint: SaveSnapshot?
        var paths = [SaveKey: String]()
        var baseline = [SaveKey: String]()
        var result: SaveObject
        func cleanup() throws {
            for change in changes { try change.cleanup() }
            try FileManager.default.removeItem(at: root)
        }
        do {
            let capture = try SaveCapture(at: root, files: files, owned: owned) { try self.resolve(owned: owned) }
            baseline = capture.hashes
            guard expectedHashes.allSatisfy({ baseline[$0.key] == $0.value }) else {
                throw SaveFailure.changed("The selected save changed during capture.")
            }
            if let confirmedSlot, baseline[confirmedSlot.key] != confirmedSlot.hash {
                throw SaveFailure.changed("The confirmed save changed during capture.")
            }
            if let owned, !owned.isSubset(of: baseline.keys) {
                throw SaveFailure.changed("The selected save is no longer present.")
            }
            for key in desired.keys.sorted() + keys.subtracting(desired.keys).sorted() {
                changes.append(try SaveChange(file: live(key), baseline: baseline[key], desired: desired[key]))
            }
            if preserve, !capture.files.isEmpty {
                // A repair may be the only remaining copy of the corrupt bytes.
                let origin = owned == nil || confirmedSlot != nil ? "preRestore" : "automaticPreEdit"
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
            paths = Dictionary(uniqueKeysWithValues: changes.map { ($0.file.key, $0.targetPath) })
            try writeSaveJSON(recoveryMarker(paths: paths, baseline: baseline), at: marker)
            try writeSaveJSON(["reason": "Interrupted save transaction.", "files": changes.map(\.note)],
                              at: root.appendingPathComponent("hot-files.json"))
            try saveMove(AT_FDCWD, root.path, published.path)
            root = published
            BackendFiles.syncDirectory(transactions)
            let sourceFiles = snapshot?.files ?? capture.files.map { copy in
                SaveFile(key: copy.key, url: root.appendingPathComponent("files/" + copy.key.rootID + "/" + copy.key.relativePath))
            }
            let sources = Dictionary(uniqueKeysWithValues: sourceFiles.map { ($0.key, $0) })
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
                } catch { failures.append(SaveFailure.diagnostic(for: error)) }
            }
            if !failures.isEmpty {
                // Leave the verified baseline, holding files, and the claim intact.
                do {
                    let mutated = Set(installed.map(\.file.key))
                    try writeSaveJSON(recoveryMarker(paths: paths.filter { mutated.contains($0.key) },
                                                     baseline: baseline), at: marker)
                } catch { failures.append(SaveFailure.diagnostic(for: error)) }
                let notes = changes.map { $0.recoveryNote(at: root, failures: &failures) }
                do {
                    try writeSaveJSON(["reason": failures.joined(separator: "; "), "files": notes],
                                      at: root.appendingPathComponent("hot-files.json"))
                } catch { failures.append(SaveFailure.diagnostic(for: error)) }
                throw SaveFailure.rollback(root, failures.joined(separator: "; "))
            }
            do { try cleanup() }
            catch { NSLog("Save rollback cleanup failed: %@", SaveFailure.diagnostic(for: error)) }
            if installed.isEmpty, let failure = error as? SaveFailure { throw failure }
            if concurrent && owned != nil { throw SaveFailure.changed("A newer live save was preserved.") }
            throw SaveFailure.restore(SaveFailure.diagnostic(for: error))
        }
        do { try cleanup() }
        catch {
            result["maintenanceWarning"] = "rollback_cleanup_failed"
            do {
                try writeSaveJSON(recoveryMarker(paths: paths, baseline: baseline, resolved: true), at: marker)
            } catch { NSLog("Save cleanup marker failed: %@", SaveFailure.diagnostic(for: error)) }
        }
        return result
    }
}

extension SaveFailure {
    static var targetRunning: Self {
        Self("save_target_running", "host.save.error.targetRunning", "Game started during a stopped-only operation.")
    }
}
