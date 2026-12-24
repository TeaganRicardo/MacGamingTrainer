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
    @Published private(set) var leftovers: [TrainerSaveLeftover] = []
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
    /// keeps it in the game's data folder.
    static func restoreIsStaged(gameID: String) -> Bool {
        let marker = TrainerLogSink.moduleLogDirectory(gameID: gameID)
            .appendingPathComponent("saves/staged-restore.json")
        return FileManager.default.fileExists(atPath: marker.path)
    }

    func refresh(preservingFeedback: Bool = false) {
        request(.list, operation: "host.save.operation.refresh", successNotice: nil,
                writesToDisk: false, preservingFeedback: preservingFeedback)
    }

    func acknowledgeUnconfirmedWrite(id: UUID) {
        unconfirmedWrites.removeAll { $0.id == id }
    }

    func backup(name: String? = nil) {
        let suppliedName = name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        request(.backup(name: suppliedName), operation: "host.save.operation.create", successNotice: "host.save.notice.created")
    }

    func rename(id: String, name: String, completion: ((Bool) -> Void)? = nil) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !clean.isEmpty else {
            completion?(false)
            return
        }
        request(
            .rename(id: id, name: clean),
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
        request(.retention(maxCount: maxCount, maxBytes: maxBytes),
                operation: "host.save.operation.retention", successNotice: "host.save.notice.retentionSaved",
                onComplete: completion)
    }

    func protect(id: String, protected: Bool) {
        guard !id.isEmpty else { return }
        request(.protect(id: id, protected: protected),
                operation: "host.save.operation.protection", successNotice: "host.save.notice.protectionSaved")
    }

    func delete(ids: Set<String>) {
        let ordered = ids.subtracting(pendingRestoreSnapshotIDs).filter { !$0.isEmpty }.sorted()
        guard !ordered.isEmpty else { return }
        deleteNext(ordered, deleted: 0)
    }

    func deleteLeftover(name: String) {
        request(.deleteLeftover(name: name), operation: "host.save.operation.deleteLeftover",
                successNotice: "host.save.notice.leftoverDeleted")
    }

    func revealRecoveryCopies() {
        let urls = recoveryPaths.compactMap {
            TrainerSavePathValidator.validatedLocalURL(for: $0)
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func reveal(id: String? = nil) {
        request(
            .openFolder(id: id),
            operation: id == nil ? "host.save.operation.openFolder" : "host.save.operation.show",
            successNotice: nil,
            writesToDisk: false
        ) { [weak self] reply in
            guard let self else { return }
            guard reply.success else { return }
            guard let path = reply.save?.folder,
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
            .restore(id: id, preserveCurrent: preserveCurrent),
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
            guard let operation = reply.save?.operation else { return }
            if operation["restored"] == .bool(true) {
                self.setNotice("host.save.notice.restored")
            } else if operation["staged"] == .bool(true) {
                self.setNotice("host.save.notice.restoreStaged")
            }
        }
    }

    func cancelStaged() {
        request(
            .cancelStaged,
            operation: "host.save.operation.cancelPending",
            successNotice: "host.save.notice.pendingCancelled"
        )
    }

    func applyStagedIfPossible(snapshotID: String? = nil) {
        request(
            .applyStaged(id: snapshotID),
            operation: "host.save.operation.applyPending",
            successNotice: nil
        ) { [weak self] reply in
            guard let self else { return }
            if reply.failure?.code == "rollback_failed", let pending = self.pendingRestore, let id = pending.snapshotID {
                self.pendingRestore = TrainerPendingRestore(wire: [
                    "snapshotId": .string(id), "stagedAt": .string(pending.stagedAt), "indeterminate": .bool(true),
                ])
                return
            }
            guard let operation = reply.save?.operation,
                  operation["applied"] == .bool(true) else { return }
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
            .delete(id: first),
            operation: "host.save.operation.delete",
            successNotice: nil,
            onComplete: { [weak self] success in
                guard let self, success else { return }
                self.deleteNext(Array(ids.dropFirst()), deleted: deleted + 1)
            }
        )
    }

    private func request(
        _ request: TrainerSaveRequest,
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
        let wire = request.wire
        session.send(
            wire.command.rawValue,
            typedParameters: BackendTypedParameters(wire.params),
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
        guard let result = reply.save else { return }
        if result.stateRefreshFailed == true {
            observationWarning = "host.save.warning.refreshFailed"
        }
        if let rows = result.snapshots {
            snapshots = rows.compactMap { TrainerSaveSnapshot(wire: $0) }
            if result.stateRefreshFailed != true {
                observationWarning = result.namingWarning == "provider_invalid"
                    ? "host.save.warning.providerName" : ""
            }
        }
        if let row = result.retention {
            retention = TrainerSaveRetention(wire: row)
        }
        if let row = result.storageUsage {
            storageUsage = TrainerSaveStorageUsage(wire: row)
        }
        if let paths = result.recoveryPaths {
            recoveryPaths = paths.compactMap { TrainerSavePathValidator.validatedLocalURL(for: $0)?.path }
        }
        if let rows = result.leftovers {
            leftovers = rows.compactMap { TrainerSaveLeftover(wire: $0) }
        }
        if let pending = result.pendingRestore {
            if case .object(let fields) = pending { pendingRestore = TrainerPendingRestore(wire: fields) }
            else { pendingRestore = nil }
        }
        if let ids = result.pendingRestoreSnapshotIds {
            pendingRestoreSnapshotIDs = Set(ids)
        }
    }
}
