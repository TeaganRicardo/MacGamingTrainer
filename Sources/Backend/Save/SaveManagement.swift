import Foundation

/// Core owns the reply shape, but snapshot rows and operation details keep the
/// storage/provider schema. Convert them only once, after command execution.
struct SaveManagementObservation {
    let snapshots: [SaveObject]
    let retention: SaveObject
    let storageUsage: [String: Int]
    let pendingRestore: SaveObject?
    let pendingRestoreSnapshotIds: [String]
    let recoveryPaths: [String]
    let namingWarning: String

    /// Legacy in-process entry points; not used to encode a worker receipt.
    var legacyObject: SaveObject {
        ["snapshots": snapshots, "retention": retention, "storageUsage": storageUsage,
         "pendingRestore": pendingRestore as Any? ?? NSNull(),
         "pendingRestoreSnapshotIds": pendingRestoreSnapshotIds, "recoveryPaths": recoveryPaths,
         "namingWarning": namingWarning]
    }
}

struct SaveManagementResult {
    var observation: SaveManagementObservation?
    var operation: SaveObject?
    var folder: String?

    var legacyObject: SaveObject {
        var fields: SaveObject = observation?.legacyObject ?? ["stateRefreshFailed": true]
        if let operation { fields["operation"] = operation }
        if let folder { fields["folder"] = folder }
        return fields
    }
}

extension CoreSaveService {
    private var staged: URL { saveRoot.appendingPathComponent("staged-restore.json") }

    // Stage and claim share one short critical section. Snapshot verification
    // and live-file I/O never run while holding this lock.
    private func withStagedLock<T>(_ body: () throws -> T) throws -> T {
        let directory = try SaveDirectory(root: saveRoot)
        guard flock(directory.fd, LOCK_EX) == 0 else { throw savePOSIXError() }
        defer { _ = flock(directory.fd, LOCK_UN) }
        return try body()
    }

    private func claims() throws -> [URL] {
        guard try ensureStorage() else { return [] }
        return try FileManager.default.contentsOfDirectory(at: saveRoot, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".staged-restore-applying-") && $0.pathExtension == "json" }
            .sorted { $0.path < $1.path }
    }

    func stagedState() throws -> (pending: SaveObject?, ids: Set<String>, marker: FileHandle?) {
        let applying = try claims()
        var ids = Set<String>(), pending: SaveObject?, marker: FileHandle?
        var markers = applying
        if try saveStat(staged) != nil { markers.append(staged) }
        for (index, url) in markers.enumerated() {
            do {
                let directory = try SaveDirectory(root: saveRoot)
                let file = try directory.openFile(url.lastPathComponent)
                let bytes = try file.readToEnd() ?? Data()
                try directory.verify()
                let payload = try BackendFiles.json(bytes)
                for key in ["snapshotId", "previousSnapshotId"] {
                    if let value = payload[key] as? String, !value.isEmpty { ids.insert(value) }
                }
                if index != 0 { continue }
                guard let id = payload["snapshotId"] as? String, let preserve = saveBool(payload["preserveCurrent"]),
                      let time = payload["stagedAt"] as? String, (1...128).contains(time.count) else {
                    throw SaveFailure.invalid("Invalid staged restore marker.")
                }
                _ = try snapshot(id)
                pending = ["snapshotId": id, "preserveCurrent": preserve, "stagedAt": time]
                marker = file
            } catch {
                if applying.isEmpty {
                    if error is POSIXError { throw error }
                    try BackendFiles.quarantine(url)
                    ids.removeAll()
                }
                // A lost acknowledgement leaves the claim indeterminate even
                // if the manifest or the claimed snapshot can no longer be read.
            }
        }
        if !applying.isEmpty {
            var state = pending ?? [:]
            state["indeterminate"] = true
            state["indeterminateCount"] = applying.count
            return (state, ids, nil)
        }
        pending?["indeterminate"] = false
        pending?["canRetryWhileRunning"] = spec.restorePolicy == "hotPreferred"
        return (pending, ids, marker)
    }

    func listState() throws -> SaveObject { try observeManagement().legacyObject }

    private func observeManagement() throws -> SaveManagementObservation {
        let rows = try snapshotRows(), recovery = try recoveryFolders()
        let markers = try stagedState()
        let retention = retentionState(rows: rows, recovery: recovery)
        return SaveManagementObservation(snapshots: rows, retention: retention.policy, storageUsage: retention.usage,
            pendingRestore: markers.pending, pendingRestoreSnapshotIds: markers.ids.sorted(),
            recoveryPaths: recovery.map(\.savePhysicalPath),
            namingWarning: rows.contains { $0["namingWarning"] as? String == "provider_invalid" } ? "provider_invalid" : "")
    }

    private func stage(_ id: String, preserve: Bool) throws -> SaveObject {
        guard spec.stagedRestore else {
            throw SaveFailure("staged_unavailable", "host.save.error.stagedUnavailable", "Staging is unavailable.")
        }
        _ = try snapshot(id)
        var intent: SaveObject = ["snapshotId": id, "preserveCurrent": preserve, "stagedAt": saveTime()]
        try withStagedLock {
            guard try claims().isEmpty else {
                throw SaveFailure("staged_indeterminate", "host.save.error.stagedIndeterminate", "Previous restore interrupted.")
            }
            try writeSaveJSON(intent, at: staged)
        }
        intent["staged"] = true
        return intent
    }

    func restore(_ id: String, preserve: Bool) throws -> SaveObject {
        let source = try snapshot(id)
        let hot = try running()
        if hot && spec.restorePolicy == "stoppedOnly" { return try stage(id, preserve: preserve) }
        try withStagedLock {
            if unlink(staged.path) != 0, errno != ENOENT { throw savePOSIXError() }
        }
        do { return try transact(snapshot: source, preserve: preserve, hot: hot) }
        catch let failure as SaveFailure where failure.code == "save_busy" && spec.stagedRestore {
            guard try hot || running() else { throw failure }
            return try stage(id, preserve: preserve)
        }
    }

    func stagedMarkerIsCurrent(_ marker: FileHandle) throws -> Bool {
        // Every stage atomically replaces the file. Holding the observed inode
        // distinguishes a new operation even when the marker data are identical.
        defer { withExtendedLifetime(marker) {} }
        var original = stat()
        guard fstat(marker.fileDescriptor, &original) == 0 else { throw savePOSIXError() }
        return original.matches(try saveStat(staged))
    }

    func applyStaged(expected: String?) throws -> SaveObject {
        let observed = try stagedState()
        guard var intent = observed.pending else { return ["applied": false] }
        guard let marker = observed.marker else { return ["applied": false, "indeterminate": true] }
        let id = intent["snapshotId"] as! String
        if let expected, expected != id { return ["applied": false] }
        let hot = try running()
        if hot, expected == nil || spec.restorePolicy != "hotPreferred" {
            throw SaveFailure.busy("Game is still running.")
        }
        let source = try snapshot(id)
        let claim = saveRoot.appendingPathComponent(".staged-restore-applying-" + saveNonce() + ".json")
        let refusal: SaveObject? = try withStagedLock {
            guard try claims().isEmpty else { return ["applied": false, "indeterminate": true] }
            guard try stagedMarkerIsCurrent(marker) else { return ["applied": false] }
            let current = try BackendFiles.json(SaveDirectory(root: saveRoot).read(staged.lastPathComponent))
            guard current["snapshotId"] as? String == id,
                  saveBool(current["preserveCurrent"]) == saveBool(intent["preserveCurrent"]),
                  current["stagedAt"] as? String == intent["stagedAt"] as? String else { return ["applied": false] }
            try FileManager.default.moveItem(at: staged, to: claim)
            BackendFiles.syncDirectory(saveRoot)
            return nil
        }
        if let refusal { return refusal }
        let result: SaveObject
        do {
            result = try transact(snapshot: source, preserve: intent["preserveCurrent"] as! Bool, record: { previous in
                intent["previousSnapshotId"] = previous
                try writeSaveJSON(intent, at: claim)
            }, hot: hot)
        } catch let failure as SaveFailure where failure.code == "rollback_failed" {
            throw failure
        } catch {
            try withStagedLock {
                try FileManager.default.moveItem(at: claim, to: staged)
                BackendFiles.syncDirectory(saveRoot)
            }
            throw error
        }
        // A committed write is still a success when durable acknowledgement
        // fails. An unremoved claim cannot be replayed on the next worker.
        do { try FileManager.default.removeItem(at: claim); BackendFiles.syncDirectory(saveRoot) }
        catch { NSLog("Committed restore claim remains: %@", claim.path) }
        return ["applied": true, "snapshotId": id, "restore": result]
    }

    func manage(_ request: TrainerSaveRequest) throws -> SaveObject { try manageResult(request).legacyObject }

    func manageResult(_ request: TrainerSaveRequest) throws -> SaveManagementResult {
        var answer = SaveManagementResult()
        switch request {
        case .list:
            return SaveManagementResult(observation: try observeManagement())
        case let .backup(name):
            answer.operation = try backup(name: name).row
        case let .rename(id, name):
            answer.operation = try updateSnapshot(id) {
                $0["displayName"] = name
                $0["automaticName"] = false
                $0["protected"] = true
            }
        case let .retention(count, bytes):
            answer.operation = try configureRetention(maxCount: count, maxBytes: bytes)
        case let .protect(id, value):
            answer.operation = try updateSnapshot(id) {
                guard $0["origin"] as? String == "automaticPreEdit" else {
                    throw SaveFailure.request("Only automatic backups participate in retention.")
                }
                $0["protected"] = value
            }
        case let .delete(item):
            guard try !stagedState().ids.contains(item) else { throw SaveFailure.request("Pending restore.") }
            answer.operation = try deleteSnapshot(item)
        case let .openFolder(id):
            if let id {
                answer.folder = try inventoryFolder(id).savePhysicalPath
            } else {
                _ = try ensureStorage(create: true)
                _ = try saveDirectory(snapshots, create: true)
                answer.folder = snapshots.savePhysicalPath
            }
        case let .restore(id, preserve):
            answer.operation = try restore(id, preserve: preserve)
        case .cancelStaged:
            let cancelled = try ensureStorage() && withStagedLock {
                var markers = try claims()
                if try saveStat(staged) != nil { markers.append(staged) }
                for url in markers {
                    guard unlink(url.path) == 0 else { throw savePOSIXError() }
                }
                return !markers.isEmpty
            }
            answer.operation = ["cancelled": cancelled]
        case let .applyStaged(id):
            answer.operation = try applyStaged(expected: id)
        }
        // A successful command remains committed even if its subsequent
        // inventory refresh fails; absence here differs from an empty list.
        answer.observation = try? observeManagement()
        return answer
    }
}
