import AppKit
import Combine
import Foundation

@MainActor
final class TrainerSaveManagerModel: ObservableObject {
    struct UnconfirmedWrite: Identifiable {
        let id: UUID
        let operation: String
    }

    @Published private(set) var snapshots: [TrainerSaveSnapshot] = []
    @Published private(set) var pendingRestore: TrainerPendingRestore?
    @Published private(set) var pendingRestoreSnapshotIDs: Set<String> = []
    @Published private(set) var recoveryPaths: [String] = []
    @Published private(set) var retention: TrainerSaveRetention?
    @Published private(set) var storageUsage: TrainerSaveStorageUsage?
    @Published private(set) var busy = false
    @Published private(set) var error = ""
    @Published private(set) var errorArguments: [String] = []
    @Published private(set) var notice = ""
    @Published private(set) var noticeArguments: [String] = []
    @Published private(set) var observationWarning = ""
    @Published private(set) var unconfirmedWrites: [UnconfirmedWrite] = []

    private let session: TrainerBackendSession
    private var activeRequestTokens: Set<UUID> = []
    private let requests = TrainerSaveEditorReplyCoordinator()
    private var lifecycleObserver: UUID?

    init(session: TrainerBackendSession) {
        self.session = session
        requests.observeBackendGeneration(session.lifecycleID)
        lifecycleObserver = session.observeLifecycle { [weak self] generation in
            guard let self else { return }
            self.requests.observeBackendGeneration(generation)
            self.observationWarning = "host.save.warning.workerChanged"
        }
    }
    isolated deinit { if let lifecycleObserver { session.removeLifecycleObserver(lifecycleObserver) } }

    /// Whether a restore staged in an earlier session waits on disk. Core Save
    /// (`Backend/core/save_service.py`) keeps it in the game's data folder.
    static func restoreIsStaged(gameID: String) -> Bool {
        let marker = TrainerLogSink.moduleLogDirectory(gameID: gameID)
            .appendingPathComponent("saves/staged-restore.json")
        return FileManager.default.fileExists(atPath: marker.path)
    }

    func refresh(preservingFeedback: Bool = false) {
        request("core.save.list", operation: "host.save.operation.refresh", successNotice: nil,
                writesToDisk: false, preservingFeedback: preservingFeedback)
    }

    func acknowledgeUnconfirmedWrite(id: UUID) {
        unconfirmedWrites.removeAll { $0.id == id }
    }

    func backup(name: String? = nil) {
        var params: [String: Any] = [:]
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            params["name"] = name
        }
        request("core.save.backup", params: params, operation: "host.save.operation.create", successNotice: "host.save.notice.created")
    }

    func rename(id: String, name: String, completion: ((Bool) -> Void)? = nil) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !clean.isEmpty else {
            completion?(false)
            return
        }
        request(
            "core.save.rename",
            params: ["snapshotId": id, "name": clean],
            operation: "host.save.operation.rename",
            successNotice: "host.save.notice.renamed",
            onComplete: completion
        )
    }

    func configureRetention(maxCount: Int, maxBytes: Int, completion: ((Bool) -> Void)? = nil) {
        guard (1...10000).contains(maxCount), (1...9_007_199_254_740_991).contains(maxBytes) else {
            completion?(false)
            return
        }
        request("core.save.set_retention", params: ["maxCount": maxCount, "maxBytes": maxBytes],
                operation: "host.save.operation.retention", successNotice: "host.save.notice.retentionSaved",
                onComplete: completion)
    }

    func protect(id: String, protected: Bool) {
        guard !id.isEmpty else { return }
        request("core.save.protect", params: ["snapshotId": id, "protected": protected],
                operation: "host.save.operation.protection", successNotice: "host.save.notice.protectionSaved")
    }

    func delete(ids: Set<String>) {
        let ordered = ids.subtracting(pendingRestoreSnapshotIDs).filter { !$0.isEmpty }.sorted()
        guard !ordered.isEmpty else { return }
        deleteNext(ordered, deleted: 0)
    }

    func revealRecoveryCopies() {
        let urls = recoveryPaths.compactMap {
            TrainerSavePathValidator.validatedLocalURL(for: $0)
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func reveal(id: String? = nil) {
        var params: [String: Any] = [:]
        if let id { params["snapshotId"] = id }
        request(
            "core.save.open_folder",
            params: params,
            operation: id == nil ? "host.save.operation.openFolder" : "host.save.operation.show",
            successNotice: nil,
            writesToDisk: false
        ) { [weak self] reply in
            guard let self else { return }
            guard reply.success else { return }
            guard let path = reply.result?["folder"] as? String,
                  let url = TrainerSavePathValidator.validatedDirectoryURL(for: path) else {
                self.setError("host.save.error.invalidFolder")
                return
            }
            if id == nil {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    func restore(id: String, preserveCurrent: Bool) {
        guard !id.isEmpty else { return }
        request(
            "core.save.restore",
            params: ["snapshotId": id, "preserveCurrent": preserveCurrent],
            operation: "host.save.operation.restore",
            successNotice: nil
        ) { [weak self] reply in
            guard let self else { return }
            guard reply.success else {
                if self.pendingRestore?.indeterminate == false {
                    self.refresh(preservingFeedback: true)
                }
                return
            }
            guard let operation = reply.result?["operation"] as? [String: Any] else { return }
            if operation["restored"] as? Bool == true {
                self.setNotice("host.save.notice.restored")
            } else if operation["staged"] as? Bool == true {
                self.setNotice("host.save.notice.restoreStaged")
            }
        }
    }

    func cancelStaged() {
        request(
            "core.save.cancel_staged",
            operation: "host.save.operation.cancelPending",
            successNotice: "host.save.notice.pendingCancelled"
        )
    }

    func applyStagedIfPossible(snapshotID: String? = nil) {
        request(
            "core.save.apply_staged",
            params: snapshotID.map { ["snapshotId": $0] } ?? [:],
            operation: "host.save.operation.applyPending",
            successNotice: nil
        ) { [weak self] reply in
            guard let self else { return }
            if reply.failure?.code == "rollback_failed", let pending = self.pendingRestore, let id = pending.snapshotID {
                self.pendingRestore = TrainerPendingRestore(row: [
                    "snapshotId": id, "stagedAt": pending.stagedAt, "indeterminate": true,
                ])
                return
            }
            guard let operation = reply.result?["operation"] as? [String: Any],
                  operation["applied"] as? Bool == true else { return }
            self.setNotice("host.save.notice.pendingApplied")
        }
    }

    private func deleteNext(_ ids: [String], deleted: Int) {
        guard let first = ids.first else {
            if deleted == 1 {
                setNotice("host.save.notice.deletedOne")
            } else {
                setNotice("host.save.notice.deletedMany", arguments: [String(deleted)])
            }
            return
        }
        request(
            "core.save.delete",
            params: ["snapshotId": first],
            operation: "host.save.operation.delete",
            successNotice: nil,
            onComplete: { [weak self] success in
                guard let self, success else { return }
                self.deleteNext(Array(ids.dropFirst()), deleted: deleted + 1)
            }
        )
    }

    private func request(
        _ command: String,
        params: [String: Any] = [:],
        operation: String,
        successNotice: String?,
        writesToDisk: Bool = true,
        preservingFeedback: Bool = false,
        onReply: ((BackendReply) -> Void)? = nil,
        onComplete: ((Bool) -> Void)? = nil
    ) {
        guard session.isRunning else {
            if !preservingFeedback { setError("host.save.error.backendUnavailable") }
            onComplete?(false)
            return
        }
        let ticket = requests.capture(bindsDocument: false)
        let token = UUID()
        activeRequestTokens.insert(token)
        busy = true
        if !preservingFeedback {
            error = ""
            errorArguments = []
            notice = ""
            noticeArguments = []
        }
        var receivedOutcome = false
        session.send(
            command,
            params: params,
            operation: operation,
            announceSuccess: false,
            timeout: 15,
            requiresTrustedTarget: false,
            reply: { [weak self] reply in
                guard let self,
                      self.requests.accepts(ticket),
                      self.activeRequestTokens.contains(token) else { return }
                receivedOutcome = true
                if writesToDisk, reply.failure?.outcomeUnknown == true {
                    self.unconfirmedWrites.append(UnconfirmedWrite(id: token, operation: operation))
                } else if reply.success || !preservingFeedback {
                    self.consume(reply)
                }
                onReply?(reply)
                if reply.success, let successNotice {
                    self.setNotice(successNotice)
                }
            },
            failed: { [weak self] failure in
                guard let self, self.requests.accepts(ticket), self.activeRequestTokens.contains(token) else { return }
                receivedOutcome = true
                if writesToDisk, failure.outcomeUnknown {
                    self.unconfirmedWrites.append(UnconfirmedWrite(id: token, operation: operation))
                } else if !preservingFeedback && (failure.outcomeUnknown || self.error.isEmpty) {
                    self.setError(failure.outcomeUnknown ? "host.save.error.incomplete" : "host.backend.error.notSent")
                }
            },
            completion: { [weak self] success in
                guard let self,
                      self.activeRequestTokens.remove(token) != nil else { return }
                if !preservingFeedback, !success, !receivedOutcome, self.error.isEmpty {
                    self.setError("host.save.error.incomplete")
                }
                onComplete?(success && self.requests.accepts(ticket))
                self.busy = !self.activeRequestTokens.isEmpty
            }
        )
    }

    private func setError(_ key: String, arguments: [String] = []) {
        error = key
        errorArguments = arguments
    }

    private func setNotice(_ key: String, arguments: [String] = []) {
        notice = key
        noticeArguments = arguments
    }

    private func consume(_ reply: BackendReply) {
        guard reply.success else {
            guard let failure = reply.failure else {
                setError("host.save.error.failed")
                return
            }
            let key = failure.presentation.trimmingCharacters(in: .whitespacesAndNewlines)
            setError(
                key.isEmpty ? "host.save.error.failed" : key,
                arguments: key.isEmpty ? [] : failure.presentationArguments
            )
            return
        }
        guard let result = reply.result else { return }
        if result["stateRefreshFailed"] as? Bool == true {
            observationWarning = "host.save.warning.refreshFailed"
        }
        if let rows = result["snapshots"] as? [[String: Any]] {
            snapshots = rows.compactMap(TrainerSaveSnapshot.init(row:))
            if result["stateRefreshFailed"] as? Bool != true {
                observationWarning = result["namingWarning"] as? String == "provider_invalid"
                    ? "host.save.warning.providerName" : ""
            }
        }
        if let row = result["retention"] as? [String: Any] {
            retention = TrainerSaveRetention(row: row)
        }
        if let row = result["storageUsage"] as? [String: Any] {
            storageUsage = TrainerSaveStorageUsage(row: row)
        }
        if let paths = result["recoveryPaths"] as? [String] {
            recoveryPaths = paths.compactMap { TrainerSavePathValidator.validatedLocalURL(for: $0)?.path }
        }
        if let pending = result["pendingRestore"] {
            pendingRestore = (pending as? [String: Any]).flatMap(TrainerPendingRestore.init(row:))
        }
        if let ids = result["pendingRestoreSnapshotIds"] as? [String] {
            pendingRestoreSnapshotIDs = Set(ids)
        }
    }
}
