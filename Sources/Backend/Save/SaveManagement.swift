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
    let leftovers: [SaveObject]
    let namingWarning: String

    /// Legacy in-process entry points; not used to encode a worker receipt.
    var legacyObject: SaveObject {
        ["snapshots": snapshots, "retention": retention, "storageUsage": storageUsage,
         "pendingRestore": pendingRestore as Any? ?? NSNull(),
         "pendingRestoreSnapshotIds": pendingRestoreSnapshotIds, "recoveryPaths": recoveryPaths,
         "leftovers": leftovers, "namingWarning": namingWarning]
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
    var staged: URL { BackendDataLayout.stagedRestore(in: dataDirectory) }

    // The displayed snapshot and second-resolution time cannot distinguish a
    // re-stage of that snapshot, or identify every interrupted claim. Record
    // the files actually read, including a damaged but readable claim, without
    // keeping a descriptor or the full contents for every claim in the Worker.
    final class StagedReview {
        fileprivate var id: String?
        fileprivate var markers = [Data: String]()

        fileprivate func record(_ url: URL, _ file: FileHandle, _ bytes: Data) throws {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0 else { throw savePOSIXError() }
            #if os(Linux)
            let change = info.st_ctim
            #else
            let change = info.st_ctimespec
            #endif
            markers[Data(url.lastPathComponent.utf8)] =
                "\(info.st_dev):\(info.st_ino):\(change.tv_sec):\(change.tv_nsec):\(saveHash(bytes))"
        }
    }

    private func requireCurrentQueue(_ id: String?, _ current: StagedReview) throws {
        // Legacy bare calls have no prior observation on a new Worker.
        if id == nil && observedQueue == nil { return }
        guard let observedQueue, let observedID = observedQueue.id, id == nil || id == observedID,
              observedQueue.markers == current.markers else {
            throw SaveFailure("staged_changed", "host.save.error.stagedChanged", "Restore queue changed since review.")
        }
    }

    // Stage and claim share one short critical section. Snapshot verification
    // and live-file I/O never run while holding this lock.
    private func withStagedLock<T>(_ body: (SaveDirectory) throws -> T) throws -> T {
        let directory = try SaveDirectory(root: saveRoot)
        guard flock(directory.fd, LOCK_EX) == 0 else { throw savePOSIXError() }
        defer { _ = flock(directory.fd, LOCK_UN) }
        return try body(directory)
    }

    // A claim prevents replay of the queue it supersedes. Keep it until
    // removal of that queue is durable, including a retry after fsync failed.
    private func clearMarkers(in directory: SaveDirectory, removeStaged: Bool, applying: [URL]) throws {
        func remove(_ url: URL) throws {
            guard unlinkat(directory.fd, url.lastPathComponent, 0) == 0 else { throw savePOSIXError() }
        }
        if removeStaged { try remove(staged) }
        guard fsync(directory.fd) == 0 else { throw savePOSIXError() }
        guard !applying.isEmpty else { return }
        try applying.forEach(remove)
        guard fsync(directory.fd) == 0 else { throw savePOSIXError() }
    }

    // The module directory is distinct from the queue's short-lived lock on
    // saves/. Restore, queue changes, snapshot metadata edits and removal
    // share ownership of the backup and queue they just checked.
    func ownRestore() throws -> SaveDirectory {
        guard try saveDirectory(dataDirectory) else { throw SaveFailure.missing("Snapshot does not exist.") }
        let owner = try SaveDirectory(root: dataDirectory)
        guard flock(owner.fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK || errno == EAGAIN { throw SaveFailure.busy("Another backup or restore operation is active.") }
            throw savePOSIXError()
        }
        return owner
    }

    private func claims() throws -> [URL] {
        guard try ensureStorage() else { return [] }
        return try FileManager.default.contentsOfDirectory(at: saveRoot, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".staged-restore-applying-") && $0.pathExtension == "json" }
            .sorted { $0.path < $1.path }
    }

    private func readMarker(_ url: URL, recording review: StagedReview? = nil) throws
        -> (payload: SaveObject, file: FileHandle, newer: String?) {
        do {
            guard try saveStat(url)?.saveKind ?? S_IFREG == S_IFREG else { throw BackendStorageError.malformed }
            let directory = try SaveDirectory(root: saveRoot)
            let file = try directory.openFile(url.lastPathComponent)
            let bytes = try file.readToEnd() ?? Data()
            try directory.verify()
            try review?.record(url, file, bytes)
            let payload = try BackendFiles.json(bytes)
            // Markers from before the field existed are version 1.
            return (payload, file, try BackendFiles.newerVersion(of: payload, than: 1, missing: 1))
        } catch let error as BackendStorageError {
            throw error
        } catch {
            // The contents are unknown, which does not make them wrong.
            throw SaveFailure("staged_unreadable", "host.save.error.stagedUnreadable", SaveFailure.diagnostic(for: error))
        }
    }

    private func writeMarker(_ intent: SaveObject, at url: URL) throws {
        var document = intent
        document["schemaVersion"] = 1
        try writeSaveJSON(document, at: url)
    }

    // An explicit request may replace a damaged marker, but never one that a
    // later release wrote or that could not be read.
    private func refuseNewerMarker(_ url: URL, recording review: StagedReview? = nil) throws {
        guard try saveStat(url) != nil else { return }
        do {
            if let version = try readMarker(url, recording: review).newer {
                throw SaveFailure.newer("host.save.error.stagedNewer", version)
            }
        } catch is BackendStorageError {}
    }

    // Check before touching the queued marker, even if no rollback folder was
    // published. An interrupted v1 claim still needs explicit acknowledgement.
    private func requireReplaceableQueue() throws {
        let applying = try claims()
        try applying.forEach { try refuseNewerMarker($0) }
        guard applying.isEmpty else {
            throw SaveFailure("staged_indeterminate", "host.save.error.stagedIndeterminate", "Previous restore interrupted.")
        }
        try refuseNewerMarker(staged)
    }

    func stagedState(recording review: StagedReview? = nil) throws
        -> (pending: SaveObject?, ids: Set<String>, marker: FileHandle?) {
        let applying = try claims()
        var ids = Set<String>(), pending: SaveObject?, marker: FileHandle?, newer: String?
        var markers = applying
        if try saveStat(staged) != nil { markers.append(staged) }
        for (index, url) in markers.enumerated() {
            let seen = try saveStat(url)
            do {
                let (payload, file, version) = try readMarker(url, recording: review)
                for key in ["snapshotId", "previousSnapshotId"] {
                    if let value = payload[key] as? String, !value.isEmpty { ids.insert(value) }
                }
                if let version {
                    newer = version
                    continue
                }
                if index != 0 { continue }
                guard try BackendFiles.schemaVersion(payload, missing: 1) == 1,
                      let id = payload["snapshotId"] as? String, saveBool(payload["preserveCurrent"]) != nil,
                      let time = payload["stagedAt"] as? String, (1...128).contains(time.count) else {
                    throw BackendStorageError.malformed
                }
                // Older markers can carry an unchecked choice; a queued restore ignores it.
                var intent: SaveObject = ["snapshotId": id, "preserveCurrent": true, "stagedAt": time]
                do { _ = try snapshot(id) }
                catch let failure as SaveFailure where ["invalid_request", "save_not_found"].contains(failure.code) {
                    throw BackendStorageError.malformed
                } catch { intent["unavailable"] = true }
                pending = intent
                marker = file
            } catch where !applying.isEmpty {
                // A lost acknowledgement leaves the claim indeterminate even
                // if the manifest or the claimed snapshot can no longer be read.
            } catch is BackendStorageError {
                // Nothing can use this marker: it is damaged or its backup is gone.
                // Another worker may have queued a usable one since it was read.
                let current = try withStagedLock { _ in
                    guard seen?.matches(try saveStat(url)) == true else { return false }
                    try BackendFiles.quarantine(url)
                    return true
                }
                guard current else {
                    review?.markers.removeAll()
                    return try stagedState(recording: review)
                }
                ids.removeAll()
            }
        }
        if let newer {
            pending = ["newerSchemaVersion": newer]
            marker = nil
        }
        if !applying.isEmpty {
            var state = pending ?? [:]
            state["indeterminate"] = true
            state["indeterminateCount"] = applying.count
            if let review, review.markers.count != markers.count { state["unreadable"] = true }
            return (state, ids, nil)
        }
        pending?["indeterminate"] = false
        pending?["canRetryWhileRunning"] = newer == nil && spec.restorePolicy == "hotPreferred"
        return (pending, ids, marker)
    }

    func listState() throws -> SaveObject { try observeManagement().legacyObject }

    private func observeManagement() throws -> SaveManagementObservation {
        let rows = try snapshotRows(), recovery = try recoveryFolders()
        let review = StagedReview()
        var markers: (pending: SaveObject?, ids: Set<String>, marker: FileHandle?)
        do { markers = try stagedState(recording: review) }
        catch let failure as SaveFailure where failure.code == "staged_unreadable" {
            // Keep the backups usable while the queue itself cannot be read.
            markers = (["unreadable": true], [], nil)
        }
        // A marker that was just set aside belongs in the same reply.
        let leftoverRows = try leftovers().map(\.row)
        let interrupted = leftoverRows.filter { $0["kind"] as? String == SaveLeftover.Kind.interruptedCapture.rawValue }
        let retention = retentionState(rows: rows, recovery: recovery, interrupted: interrupted)
        if let pending = markers.pending, pending["unreadable"] == nil && pending["newerSchemaVersion"] == nil {
            // A background observation of an unchanged queue must not revoke
            // the Manager's review. An incomplete observation always does.
            let id = observedQueue.flatMap { $0.markers == review.markers ? $0.id : nil } ?? saveNonce()
            review.id = id
            markers.pending?["observationId"] = id
        }
        // An empty list is an observation, too. A duplicate bare Cancel
        // must not consume a new request after the first Cancel succeeded.
        observedQueue = review
        return SaveManagementObservation(snapshots: rows, retention: retention.policy, storageUsage: retention.usage,
            pendingRestore: markers.pending, pendingRestoreSnapshotIds: markers.ids.sorted(),
            recoveryPaths: recovery.map(\.savePhysicalPath), leftovers: leftoverRows,
            namingWarning: rows.contains { $0["namingWarning"] as? String == "provider_invalid" } ? "provider_invalid" : "")
    }

    // The game can save again before a queued restore runs, and nobody is
    // asked then, so it always keeps a copy of the current save first.
    private func stage(_ id: String) throws -> SaveObject {
        guard spec.stagedRestore else {
            throw SaveFailure("staged_unavailable", "host.save.error.stagedUnavailable", "Staging is unavailable.")
        }
        _ = try snapshot(id)
        var intent: SaveObject = ["snapshotId": id, "preserveCurrent": true, "stagedAt": saveTime()]
        try withStagedLock { _ in
            try requireReplaceableQueue()
            try writeMarker(intent, at: staged)
        }
        intent["staged"] = true
        return intent
    }

    func restore(_ id: String, preserve: Bool) throws -> SaveObject {
        let owner = try ownRestore()
        defer { _ = flock(owner.fd, LOCK_UN) }
        let source = try snapshot(id)
        let hot = try running()
        if hot && spec.restorePolicy == "stoppedOnly" { return try stage(id) }
        // Keep any prior choice durable, but fence its automatic application
        // if the replacing restore dies or cannot roll back. An interrupted
        // claim must describe the write attempted, not the one it supersedes.
        let claim = saveRoot.appendingPathComponent(".staged-restore-applying-" + saveNonce() + ".json")
        var intent: SaveObject = ["snapshotId": id, "preserveCurrent": preserve, "stagedAt": saveTime()]
        let replaced: FileHandle? = try withStagedLock { _ in
            try requireReplaceableQueue()
            guard try saveStat(staged) != nil else { return nil }
            let prior = try SaveDirectory(root: saveRoot).openFile(staged.lastPathComponent)
            try writeMarker(intent, at: claim)
            return prior
        }
        func settle(committed: Bool) throws {
            guard let replaced else { return }
            try withStagedLock { directory in
                let removeStaged = try committed && stagedMarkerIsCurrent(replaced)
                try clearMarkers(in: directory, removeStaged: removeStaged, applying: [claim])
            }
        }
        let result: SaveObject
        do {
            result = try transact(snapshot: source, preserve: preserve, record: { previous in
                guard replaced != nil else { return }
                intent["previousSnapshotId"] = previous
                try writeMarker(intent, at: claim)
            }, hot: hot)
        } catch let failure as SaveFailure where failure.code == "rollback_failed" {
            throw failure
        } catch {
            try settle(committed: false)
            if let failure = error as? SaveFailure, failure.code == "save_busy", spec.stagedRestore,
               try hot || running() {
                return try stage(id)
            }
            throw error
        }
        do { try settle(committed: true) }
        catch { NSLog("Committed restore claim remains: %@", claim.path) }
        return result
    }

    func stagedMarkerIsCurrent(_ marker: FileHandle) throws -> Bool {
        // Every stage atomically replaces the file. Holding the observed inode
        // distinguishes a new operation even when the marker data are identical.
        defer { withExtendedLifetime(marker) {} }
        var original = stat()
        guard fstat(marker.fileDescriptor, &original) == 0 else { throw savePOSIXError() }
        return original.matches(try saveStat(staged))
    }

    func applyStaged(expected: String?, observationID: String? = nil) throws -> SaveObject {
        let observed = try stagedState()
        guard let pending = observed.pending else { return ["applied": false] }
        if let version = pending["newerSchemaVersion"] { return ["applied": false, "newerSchemaVersion": version] }
        guard let marker = observed.marker else { return ["applied": false, "indeterminate": true] }
        let id = pending["snapshotId"] as! String
        var intent = pending.filter { ["snapshotId", "preserveCurrent", "stagedAt"].contains($0.key) }
        if let expected, !expected.utf8.elementsEqual(id.utf8) { return ["applied": false] }
        let hot = try running()
        if hot, expected == nil || spec.restorePolicy != "hotPreferred" {
            throw SaveFailure.busy("Game is still running.")
        }
        let source = try snapshot(id)
        let owner = try ownRestore()
        defer { _ = flock(owner.fd, LOCK_UN) }
        let claim = saveRoot.appendingPathComponent(".staged-restore-applying-" + saveNonce() + ".json")
        let refusal: SaveObject? = try withStagedLock { _ in
            guard try claims().isEmpty else { return ["applied": false, "indeterminate": true] }
            guard try stagedMarkerIsCurrent(marker) else { return ["applied": false] }
            let review = expected == nil ? nil : StagedReview()
            let (current, _, newer) = try readMarker(staged, recording: review)
            if let review { try requireCurrentQueue(observationID, review) }
            guard newer == nil, (current["snapshotId"] as? String)?.utf8.elementsEqual(id.utf8) == true,
                  current["stagedAt"] as? String == intent["stagedAt"] as? String else { return ["applied": false] }
            try FileManager.default.moveItem(at: staged, to: claim)
            BackendFiles.syncDirectory(saveRoot)
            return nil
        }
        if let refusal { return refusal }
        let result: SaveObject
        do {
            result = try transact(snapshot: source, preserve: true, record: { previous in
                intent["previousSnapshotId"] = previous
                try writeMarker(intent, at: claim)
            }, hot: hot)
        } catch let failure as SaveFailure where failure.code == "rollback_failed" {
            throw failure
        } catch {
            try withStagedLock { _ in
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
            let owner = try ownRestore()
            defer { _ = flock(owner.fd, LOCK_UN) }
            let queue = try stagedState()
            if let version = queue.pending?["newerSchemaVersion"] as? String {
                throw SaveFailure.newer("host.save.error.stagedNewer", version)
            }
            // Any unreadable marker can hide both the queued backup and its
            // rollback. The visible IDs are only a lower bound until resolved.
            guard queue.pending?["indeterminate"] as? Bool != true else {
                throw SaveFailure("staged_indeterminate", "host.save.error.stagedIndeterminate", "Previous restore interrupted.")
            }
            guard !queue.ids.contains(item) else { throw SaveFailure.request("Pending restore.") }
            answer.operation = try deleteSnapshot(item)
        case let .deleteLeftover(name):
            answer.operation = try deleteLeftover(name)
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
        case let .cancelStaged(observationID):
            let cancelled = try ensureStorage() && withStagedLock { directory in
                let owner = try ownRestore()
                defer { _ = flock(owner.fd, LOCK_UN) }
                let applying = try claims()
                let queued = try saveStat(staged) != nil
                guard queued || !applying.isEmpty else { return false }
                let review = StagedReview()
                try applying.forEach { try refuseNewerMarker($0, recording: review) }
                if queued { try refuseNewerMarker(staged, recording: review) }
                guard review.markers.count == applying.count + (queued ? 1 : 0) else {
                    throw SaveFailure("staged_unreadable", "host.save.error.stagedUnreadable", "Incomplete restore queue.")
                }
                try requireCurrentQueue(observationID, review)
                try clearMarkers(in: directory, removeStaged: queued, applying: applying)
                return true
            }
            answer.operation = ["cancelled": cancelled]
            if let observationID { answer.operation?["observationId"] = observationID }
        case let .applyStaged(id, observationID):
            answer.operation = try applyStaged(expected: id, observationID: observationID)
            if let observationID { answer.operation?["observationId"] = observationID }
        }
        // A successful command remains committed even if its subsequent
        // inventory refresh fails; absence here differs from an empty list.
        answer.observation = try? observeManagement()
        return answer
    }
}
