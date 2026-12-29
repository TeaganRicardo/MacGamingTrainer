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
    private var acknowledgementCallbacks: [UUID: () -> Void] = [:]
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

    /// Whether a restore staged in an earlier session waits on disk.
    static func restoreIsStaged(gameID: String) -> Bool {
        let data = BackendDataLayout.directory(gameID: gameID)
        return FileManager.default.fileExists(atPath: BackendDataLayout.stagedRestore(in: data).path)
    }

    func refresh(preservingFeedback: Bool = false) {
        request(.list, operation: "host.save.operation.refresh", successNotice: nil,
                writesToDisk: false, preservingFeedback: preservingFeedback)
    }

    func recordUnconfirmedWrite(id: UUID, operation: String, acknowledged: (() -> Void)? = nil) {
        guard !unconfirmedWrites.contains(where: { $0.id == id }) else { return }
        acknowledgementCallbacks[id] = acknowledged
        unconfirmedWrites.append(.init(id: id, operation: operation))
    }

    func acknowledgeUnconfirmedWrite(id: UUID) {
        guard unconfirmedWrites.contains(where: { $0.id == id }) else { return }
        unconfirmedWrites.removeAll { $0.id == id }
        acknowledgementCallbacks.removeValue(forKey: id)?()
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

    func canDelete(_ id: String) -> Bool {
        !id.isEmpty && pendingRestore?.unreadable != true && pendingRestore?.newerSchemaVersion == nil
            && pendingRestore?.indeterminate != true && !pendingRestoreSnapshotIDs.contains(id)
    }

    func delete(ids: Set<String>) {
        let ordered = ids.filter(canDelete).sorted()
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
                // Each receipt can report a newly interrupted restore.
                self.deleteNext(ids.dropFirst().filter(self.canDelete), deleted: deleted + 1)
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
        var confirmed = false
        let wire = request.wire
        session.send(
            wire.command.rawValue,
            typedParameters: BackendTypedParameters(wire.params),
            operation: operation,
            announceSuccess: false,
            timeout: 15,
            pureObservation: !writesToDisk,
            requiresTrustedTarget: false,
            reply: { [weak self] reply in
                guard let self, self.activeRequestTokens.contains(token) else { return }
                receivedOutcome = true
                // A valid transport receipt is not enough: every successful
                // disk command returns its operation, even when inventory
                // refresh fails. Keep the original uncertainty across a Worker
                // replacement, independently of current observation ownership.
                if writesToDisk, reply.failure?.outcomeUnknown == true
                    || (reply.success && !Self.confirmsWrite(request, operation: reply.save?.operation)) {
                    self.recordUnconfirmedWrite(id: token, operation: operation)
                    if !reply.success, self.requests.accepts(ticket) { onReply?(reply) }
                    return
                }
                guard self.requests.accepts(ticket) else { return }
                if reply.success {
                    let readable: Bool
                    switch wire.command {
                    case .list: readable = reply.save?.snapshots != nil
                    case .openFolder: readable = reply.save?.folder != nil
                    default: readable = Self.confirmsWrite(request, operation: reply.save?.operation)
                    }
                    guard readable else {
                        if !preservingFeedback { self.setError("host.save.error.incomplete") }
                        return
                    }
                    confirmed = true
                    self.consume(reply)
                } else if !preservingFeedback {
                    self.consume(reply)
                }
                onReply?(reply)
                if confirmed, let successNotice {
                    self.setNotice(successNotice)
                }
            },
            failed: { [weak self] failure in
                guard let self, self.activeRequestTokens.contains(token) else { return }
                receivedOutcome = true
                if writesToDisk, failure.outcomeUnknown {
                    self.recordUnconfirmedWrite(id: token, operation: operation)
                } else if self.requests.accepts(ticket), !preservingFeedback && (failure.outcomeUnknown || self.error.isEmpty) {
                    self.setError(failure.outcomeUnknown ? "host.save.error.incomplete" : "host.backend.error.notSent")
                }
            },
            completion: { [weak self] success in
                guard let self,
                      self.activeRequestTokens.remove(token) != nil else { return }
                if !preservingFeedback, !success, !receivedOutcome, self.error.isEmpty {
                    self.setError("host.save.error.incomplete")
                }
                onComplete?(success && confirmed && self.requests.accepts(ticket))
                self.busy = !self.activeRequestTokens.isEmpty
            }
        )
    }

    /// Core Save returns a command-specific operation even if its subsequent
    /// inventory observation fails. A different subject or operation cannot
    /// confirm this write; a documented no-op is still a definite receipt.
    private static func confirmsWrite(_ request: TrainerSaveRequest, operation: BackendFields?) -> Bool {
        guard let operation else { return false }
        func matches(_ field: String, _ expected: String, in fields: BackendFields) -> Bool {
            guard case .string(let actual) = fields[field] else { return false }
            return actual.utf8.elementsEqual(expected.utf8)
        }
        func hasID(_ field: String, in fields: BackendFields) -> Bool {
            guard case .string(let value) = fields[field] else { return false }
            return !value.isEmpty
        }
        switch request {
        case let .backup(name):
            return hasID("id", in: operation) && operation["valid"] == .bool(true)
                && (name.map { matches("name", $0.trimmingCharacters(in: .whitespacesAndNewlines), in: operation) } ?? true)
        case let .rename(id, name):
            return matches("id", id, in: operation) && matches("name", name, in: operation)
        case let .retention(maxCount, maxBytes):
            return operation["maxCount"] == .integer(Int64(maxCount))
                && operation["maxBytes"] == .integer(Int64(maxBytes))
        case let .protect(id, protected):
            return matches("id", id, in: operation) && operation["protected"] == .bool(protected)
        case let .delete(id):
            return matches("id", id, in: operation) && operation["deleted"] == .bool(true)
        case let .deleteLeftover(name):
            return matches("name", name, in: operation) && operation["deleted"] == .bool(true)
        case let .restore(id, _):
            return matches("snapshotId", id, in: operation)
                && ((operation["restored"] == .bool(true)) != (operation["staged"] == .bool(true)))
        case .cancelStaged:
            guard case .bool = operation["cancelled"] else { return false }
            return true
        case let .applyStaged(expected):
            if operation["applied"] == .bool(false) { return true }
            guard operation["applied"] == .bool(true),
                  case .string(let actual) = operation["snapshotId"], !actual.isEmpty,
                  case .object(let restore) = operation["restore"] else { return false }
            return (expected.map { actual.utf8.elementsEqual($0.utf8) } ?? true)
                && restore["restored"] == .bool(true) && matches("snapshotId", actual, in: restore)
        case .list, .openFolder:
            return false
        }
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
