import AppKit
import Foundation
import Observation

/// Each part of the Manager window follows its own property here, and a backup's
/// row only its own backup.
@MainActor @Observable
final class TrainerSaveManagerModel {
    struct UnconfirmedWrite: Identifiable {
        let id: UUID
        let operation: String
    }

    struct RevealRequest: Equatable {
        let id = UUID()
        let snapshotID: String
        var byteID: Data { Data(snapshotID.utf8) }
    }

    /// Navigation only: it does not select a backup or authorize a write.
    private(set) var revealRequest: RevealRequest?

    func requestReveal(snapshotID: String?) {
        revealRequest = snapshotID.map { RevealRequest(snapshotID: $0) }
    }

    private(set) var snapshots: [TrainerSaveSnapshot] = []
    private(set) var pendingRestore: TrainerPendingRestore?
    private(set) var pendingReviewID: UUID?
    private(set) var pendingRestoreSnapshotIDs: Set<String> = []
    private(set) var recoveryPaths: [String] = []
    private(set) var leftovers: [TrainerSaveLeftover] = []
    private(set) var retention: TrainerSaveRetention?
    private(set) var storageUsage: TrainerSaveStorageUsage?
    private(set) var busy = false
    private(set) var error = ""
    private(set) var errorArguments: [String] = []
    private(set) var notice = ""
    private(set) var noticeArguments: [String] = []
    private(set) var observationWarning = ""
    private(set) var unconfirmedWrites: [UnconfirmedWrite] = [] {
        didSet {
            let pending = !unconfirmedWrites.isEmpty
            if hasUnconfirmedWrites != pending { hasUnconfirmedWrites = pending }
        }
    }
    /// Host changes are blocked by the existence of a receipt, not its count.
    private(set) var hasUnconfirmedWrites = false

    // A stale observation may remain visible while a listing fails. Only
    // unique, supported rows from a current listing can authorize backup changes.
    private let reviewableSnapshots = TrainerKeyedFields<String, TrainerSaveSnapshot>()
    private let reviewableLeftovers = TrainerKeyedFields<String, UUID>()
    private enum QueueReview: Equatable {
        case observed(String)
        case legacy(Data)
    }
    @ObservationIgnored private var queueReview: QueueReview?
    @ObservationIgnored private var requiresQueueObservation = false
    private let session: TrainerBackendSession
    @ObservationIgnored private var activeRequestTokens: Set<UUID> = []
    @ObservationIgnored private var acknowledgementCallbacks: [UUID: () -> Void] = [:]
    private let requests = TrainerSaveEditorReplyCoordinator()
    @ObservationIgnored private var lifecycleObserver: UUID?
    @ObservationIgnored private var inventoryWindow: UUID?

    private let backupNeedsClosedGame: Bool
    /// Why a backup cannot be created now.
    private(set) var backupIssue: String?

    init(session: TrainerBackendSession, backupNeedsClosedGame: Bool = false) {
        self.session = session
        self.backupNeedsClosedGame = backupNeedsClosedGame
        requests.observeBackendGeneration(session.lifecycleID)
        lifecycleObserver = session.observeLifecycle { [weak self] generation in
            guard let self else { return }
            self.requests.observeBackendGeneration(generation)
            self.requiresQueueObservation = false
            self.invalidateInventory()
            self.observationWarning = "host.save.warning.workerChanged"
        }
    }
    isolated deinit { if let lifecycleObserver { session.removeLifecycleObserver(lifecycleObserver) } }

    /// Whether a restore staged in an earlier session waits on disk.
    static func restoreIsStaged(gameID: String) -> Bool {
        let data = BackendDataLayout.directory(gameID: gameID)
        return FileManager.default.fileExists(atPath: BackendDataLayout.stagedRestore(in: data).path)
    }

    func windowContent(
        managedBackupEditor: (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)? = nil,
        currentEditor: TrainerManagementAction? = nil
    ) -> TrainerToolWindowContent {
        let window = UUID()
        inventoryWindow = window
        refresh()
        return TrainerToolWindowContent(canClose: { !self.busy }, onClose: {
            guard self.inventoryWindow == window else { return }
            self.inventoryWindow = nil
            self.revealRequest = nil
            self.requests.invalidate(.inventory)
            self.invalidateInventory()
        }) {
            TrainerSaveManagerView(model: self, managedBackupEditor: managedBackupEditor, currentEditor: currentEditor)
        }
    }

    // Apply can retire automatic backups. Recovery adds a protected copy.
    // Neither receipt is a replacement for the Manager's inventory.
    func refreshAfterEditorWrite(lifecycle: UUID) {
        guard inventoryWindow != nil, session.lifecycleID == lifecycle else { return }
        refresh(preservingFeedback: true)
    }

    private func invalidateInventory() {
        reviewableSnapshots.removeAll()
        reviewableLeftovers.removeAll()
        clearQueueReview()
    }

    private func clearQueueReview() {
        pendingReviewID = nil
        queueReview = nil
    }

    func refresh(preservingFeedback: Bool = false) {
        invalidateInventory()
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

    func observeTarget(running: Bool) {
        let issue = backupNeedsClosedGame && running ? "host.save.error.targetRunning" : nil
        if issue != backupIssue { backupIssue = issue }
    }

    func backup(name: String? = nil) {
        let suppliedName = name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        request(.backup(name: suppliedName), operation: "host.save.operation.create", successNotice: "host.save.notice.created")
    }

    func rename(_ snapshot: TrainerSaveSnapshot, name: String, completion: ((Bool) -> Void)? = nil) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, isCurrent(snapshot), !clean.isEmpty else {
            if !session.isRunning { setError("host.save.error.backendUnavailable") }
            completion?(false)
            return
        }
        request(
            .rename(id: snapshot.id, name: clean),
            operation: "host.save.operation.rename",
            successNotice: "host.save.notice.renamed",
            onComplete: completion
        )
    }

    static let retentionByteRange = 1...9_007_199_254_740_991

    func configureRetention(maxCount: Int, maxBytes: Int, completion: ((Bool) -> Void)? = nil) {
        guard (1...10000).contains(maxCount), Self.retentionByteRange.contains(maxBytes) else {
            completion?(false)
            return
        }
        request(.retention(maxCount: maxCount, maxBytes: maxBytes),
                operation: "host.save.operation.retention", successNotice: "host.save.notice.retentionSaved",
                onComplete: completion)
    }

    func protect(_ snapshot: TrainerSaveSnapshot, protected: Bool) {
        guard !busy, isCurrent(snapshot), snapshot.valid, snapshot.origin == "automaticPreEdit",
              snapshot.retentionEligible, snapshot.protected != protected else { return }
        request(.protect(id: snapshot.id, protected: protected),
                operation: "host.save.operation.protection", successNotice: "host.save.notice.protectionSaved")
    }

    private func currentBackup(_ id: String) -> TrainerSaveSnapshot? {
        guard let snapshot = reviewableSnapshots[id], snapshot.id.utf8.elementsEqual(id.utf8) else { return nil }
        return snapshot
    }

    func isCurrent(_ snapshot: TrainerSaveSnapshot) -> Bool {
        currentBackup(snapshot.id) == snapshot
    }

    func canRestore(_ snapshot: TrainerSaveSnapshot) -> Bool {
        !busy && snapshot.valid && isCurrent(snapshot) && pendingRestore?.blocksRestore != true
    }

    func canDelete(_ id: String) -> Bool {
        currentBackup(id) != nil && pendingRestore?.blocksRestore != true
            && pendingRestore?.snapshotID != id && !pendingRestoreSnapshotIDs.contains(id)
    }

    func delete(ids: Set<String>) {
        guard !busy, !ids.isEmpty else { return }
        let reviewed = ids.compactMap(currentBackup)
        guard reviewed.count == ids.count else { return }
        let approved = reviewed.filter { canDelete($0.id) }.sorted { $0.id < $1.id }
        guard !approved.isEmpty else { return }
        deleteNext(approved, deleted: 0)
    }

    func canDeleteLeftover(_ item: TrainerSaveLeftover) -> Bool {
        !busy && reviewableLeftovers[item.name] == item.id
    }

    func deleteLeftover(_ item: TrainerSaveLeftover) {
        guard canDeleteLeftover(item) else { return }
        reviewableLeftovers[item.name] = nil
        request(.deleteLeftover(name: item.name), operation: "host.save.operation.deleteLeftover",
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
        guard let snapshot = currentBackup(id), canRestore(snapshot) else { return }
        request(
            .restore(id: id, preserveCurrent: preserveCurrent),
            operation: "host.save.operation.restore",
            successNotice: nil
        ) { [weak self] reply in
            guard let self else { return }
            guard reply.success else {
                if reply.failure?.code == "save_not_found" || self.pendingRestore?.indeterminate == false {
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

    func cancelStaged(reviewID: UUID?) {
        guard !busy, let reviewID, reviewID == pendingReviewID,
              let pendingRestore, !pendingRestore.unreadable, pendingRestore.newerSchemaVersion == nil else { return }
        withQueueReview { [weak self] observation in
            self?.request(
                .cancelStaged(observationID: observation),
                operation: "host.save.operation.cancelPending",
                successNotice: nil
            ) { [weak self] reply in
                guard reply.success else {
                    if reply.failure?.outcomeUnknown != true { self?.refresh(preservingFeedback: true) }
                    return
                }
                if reply.save?.operation?["cancelled"] == .bool(true) {
                    self?.setNotice("host.save.notice.pendingCancelled")
                }
            }
        }
    }

    func retryStaged(reviewID: UUID?) {
        guard !busy, let reviewID, reviewID == pendingReviewID,
              let pendingRestore, !pendingRestore.blocksRestore, pendingRestore.canRetryWhileRunning,
              let id = pendingRestore.snapshotID else { return }
        withQueueReview { [weak self] observation in
            self?.applyStaged(snapshotID: id, observationID: observation)
        }
    }

    private func withQueueReview(_ perform: @escaping (String?) -> Void) {
        guard let review = queueReview else { return }
        clearQueueReview()
        switch review {
        case let .observed(id):
            perform(id)
        case .legacy:
            // An older Worker rejects a guarded Cancel. Re-list right before
            // the legacy request and refuse any visible change. Only a Worker
            // with observation IDs can close the gap after this second list.
            request(.list, operation: "host.save.operation.refresh", successNotice: nil,
                    writesToDisk: false) { [weak self] reply in
                guard let self, reply.success, self.error.isEmpty else { return }
                guard self.pendingReviewID != nil, self.queueReview == review else {
                    self.setError("host.save.error.stagedChanged")
                    return
                }
                self.clearQueueReview()
                perform(nil)
            }
        }
    }

    // The Host also checks automatically on startup and target exit,
    // before a Manager window has observed any queue.
    func applyStagedIfPossible() { applyStaged(snapshotID: nil) }

    private func applyStaged(snapshotID: String?, observationID: String? = nil) {
        request(
            .applyStaged(id: snapshotID, observationID: observationID),
            operation: "host.save.operation.applyPending",
            successNotice: nil
        ) { [weak self] reply in
            guard let self else { return }
            if reply.failure?.code == "rollback_failed", let pending = self.pendingRestore, let id = pending.snapshotID {
                self.pendingRestore = TrainerPendingRestore(wire: [
                    "snapshotId": .string(id), "stagedAt": .string(pending.stagedAt), "indeterminate": .bool(true),
                ])
                // The failed write may have created a new applying claim.
                // Its Clear Status button needs an actual observation.
                self.refresh(preservingFeedback: true)
                return
            }
            if !reply.success, snapshotID != nil, reply.failure?.outcomeUnknown != true {
                self.refresh(preservingFeedback: true)
                return
            }
            guard let operation = reply.save?.operation,
                  operation["applied"] == .bool(true) else { return }
            self.setNotice("host.save.notice.pendingApplied")
        }
    }

    private func deleteNext(_ reviewed: [TrainerSaveSnapshot], deleted: Int) {
        guard let first = reviewed.first else {
            if deleted == 1 {
                setNotice("host.save.notice.deletedOne")
            } else {
                setNotice("host.save.notice.deletedMany", arguments: [String(deleted)])
            }
            return
        }
        request(
            .delete(id: first.id),
            operation: "host.save.operation.delete",
            successNotice: nil,
            onReply: { [weak self] reply in
                if reply.failure?.code == "save_not_found" { self?.refresh(preservingFeedback: true) }
            },
            onComplete: { [weak self] success in
                guard let self, success else { return }
                // Only an approved batch spans observations. Rebind each
                // remaining row after checking its exact ID and contents.
                let remaining = reviewed.dropFirst().compactMap { prior -> TrainerSaveSnapshot? in
                    guard self.canDelete(prior.id), let current = self.currentBackup(prior.id),
                          current.hasSameContents(as: prior) else { return nil }
                    return current
                }
                self.deleteNext(remaining, deleted: deleted + 1)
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
            else if request == .list { observationWarning = "host.save.warning.refreshFailed" }
            onComplete?(false)
            return
        }
        let ticket = requests.capture(request == .list ? .inventory : nil, bindsDocument: false)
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
                    self.recordUnconfirmed(request, ticket: ticket, id: token, operation: operation)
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
                    self.consume(reply, for: request)
                } else if !preservingFeedback {
                    self.consume(reply, for: request)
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
                    self.recordUnconfirmed(request, ticket: ticket, id: token, operation: operation)
                } else if self.requests.accepts(ticket), !preservingFeedback && (failure.outcomeUnknown || self.error.isEmpty) {
                    self.setError(failure.outcomeUnknown ? "host.save.error.incomplete" : "host.backend.error.notSent")
                }
            },
            completion: { [weak self] success in
                guard let self,
                      self.activeRequestTokens.remove(token) != nil else { return }
                let current = self.requests.accepts(ticket)
                if current, !preservingFeedback, !success, !receivedOutcome, self.error.isEmpty {
                    self.setError("host.save.error.incomplete")
                }
                if current, request == .list, !confirmed {
                    self.invalidateInventory()
                    if preservingFeedback { self.observationWarning = "host.save.warning.refreshFailed" }
                }
                onComplete?(success && confirmed && current)
                self.busy = !self.activeRequestTokens.isEmpty
            }
        )
    }

    private func recordUnconfirmed(
        _ request: TrainerSaveRequest, ticket: TrainerSaveEditorReplyCoordinator.Ticket, id: UUID, operation: String
    ) {
        defer { recordUnconfirmedWrite(id: id, operation: operation) }
        // Acknowledging uncertainty is not a fresh observation of the backup.
        guard requests.accepts(ticket) else { return }
        switch request {
        case .delete(let snapshotID), .protect(let snapshotID, _), .rename(let snapshotID, _):
            reviewableSnapshots[snapshotID] = nil
        case .restore, .applyStaged, .cancelStaged(_):
            invalidateInventory()
        default: break
        }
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
        func confirmsRestore(_ fields: BackendFields, id: String, allowStaging: Bool) -> Bool {
            guard matches("snapshotId", id, in: fields) else { return false }
            switch (fields["restored"], fields["staged"]) {
            case (.bool(true), nil), (.bool(true), .bool(false)): return true
            case (nil, .bool(true)), (.bool(false), .bool(true)):
                // Older Workers omitted the flag. A staged restore always
                // keeps the current save, regardless of the original choice.
                return allowStaging && (fields["preserveCurrent"] == nil || fields["preserveCurrent"] == .bool(true))
            default: return false
            }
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
            return confirmsRestore(operation, id: id, allowStaging: true)
        case let .cancelStaged(observation):
            if let observation, !matches("observationId", observation, in: operation) { return false }
            guard case .bool = operation["cancelled"] else { return false }
            return true
        case let .applyStaged(expected, observation):
            if let observation, !matches("observationId", observation, in: operation) { return false }
            if operation["applied"] == .bool(false) {
                return operation["restore"] == nil || operation["restore"] == .null
            }
            guard operation["applied"] == .bool(true),
                  case .string(let actual) = operation["snapshotId"], !actual.isEmpty,
                  case .object(let restore) = operation["restore"] else { return false }
            return (expected.map { actual.utf8.elementsEqual($0.utf8) } ?? true)
                && confirmsRestore(restore, id: actual, allowStaging: false)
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

    private func installSnapshots(_ rows: [BackendFields], canReview: Bool) -> Bool {
        var reviewable: [String: TrainerSaveSnapshot] = [:]
        defer { reviewableSnapshots.replace(with: reviewable) }
        let observationID = UUID()
        var seen = Set<String>()
        var complete = true
        var visible: [TrainerSaveSnapshot] = []
        for row in rows {
            guard case .string(let id) = row["id"], !id.isEmpty else { complete = false; continue }
            // Detect duplicate identities before projecting optional row
            // details. An invalid twin must not make the other row unique.
            guard seen.insert(id).inserted else {
                reviewable[id] = nil
                complete = false
                continue
            }
            guard let snapshot = TrainerSaveSnapshot(wire: row, observationID: observationID) else { complete = false; continue }
            visible.append(snapshot)
            if let flag = row["valid"], flag != .null {
                guard case .bool = flag else { complete = false; continue }
            }
            if let version = row["newerSchemaVersion"], version != .null {
                guard case .string(let value) = version, !value.isEmpty else { complete = false; continue }
                continue
            }
            if canReview { reviewable[id] = snapshot }
        }
        snapshots = visible
        return complete
    }

    private func installLeftovers(_ rows: [BackendFields]) -> Bool {
        var reviewable: [String: UUID] = [:]
        defer { reviewableLeftovers.replace(with: reviewable) }
        var seen = Set<String>()
        var complete = true
        var visible: [TrainerSaveLeftover] = []
        for row in rows {
            guard case .string(let name) = row["name"], !name.isEmpty else { complete = false; continue }
            // Include malformed and canonically equivalent twins in the
            // uniqueness check before filtering for supported row kinds.
            guard seen.insert(name).inserted else {
                reviewable[name] = nil
                complete = false
                continue
            }
            guard let item = TrainerSaveLeftover(wire: row),
                  item.kind == "interruptedCapture" || item.kind == "setAsideRestore" else {
                complete = false
                continue
            }
            visible.append(item)
            reviewable[name] = item.id
        }
        leftovers = visible
        return complete
    }

    private static func pendingObservation(_ value: BackendValue) -> TrainerPendingRestore? {
        if value == .null { return nil }
        let unreadable = TrainerPendingRestore(wire: ["unreadable": .bool(true)])
        guard case .object(let fields) = value else { return unreadable }
        for key in ["preserveCurrent", "indeterminate", "unreadable", "canRetryWhileRunning", "unavailable"] {
            if let flag = fields[key], flag != .null {
                guard case .bool = flag else { return unreadable }
            }
        }
        for key in ["snapshotId", "newerSchemaVersion"] {
            if let keyValue = fields[key], keyValue != .null {
                guard case .string(let token) = keyValue, !token.isEmpty else { return unreadable }
            }
        }
        return TrainerPendingRestore(wire: fields) ?? unreadable
    }

    private func reviewForQueue(_ pending: BackendValue, ids: [String]?) -> QueueReview? {
        guard case .object(let fields) = pending else { return nil }
        if let token = fields["observationId"] {
            // Never downgrade this Worker after a malformed or missing token.
            requiresQueueObservation = true
            guard case .string(let id) = token, TrainerSaveRequest.validObservationID(id) else { return nil }
            return .observed(id)
        }
        guard !requiresQueueObservation else { return nil }
        // Preserve exact legacy spelling and all claim metadata, including
        // IDs that Swift String equality would consider canonically equivalent.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let pins = ids.map { BackendValue.array($0.map(BackendValue.string)) } ?? .null
        return (try? encoder.encode([pending, pins])).map(QueueReview.legacy)
    }

    private func consume(_ reply: BackendReply, for request: TrainerSaveRequest) {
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
        let current = result.stateRefreshFailed != true && !result.malformedInventoryMetadata
            && result.pendingRestoreSnapshotIds?.contains("") != true
        var complete = result.snapshots.map { installSnapshots($0, canReview: current) } ?? true
        // The operation receipt is authoritative even when the following
        // observation is missing or still contains the just-deleted backup.
        let stale: Bool
        switch request {
        case .openFolder: stale = false
        case .delete(let id): stale = result.snapshots == nil || reviewableSnapshots[id] != nil
        default: stale = result.snapshots == nil
        }
        if let rows = result.leftovers, result.snapshots != nil {
            if !installLeftovers(rows) { complete = false }
            if case .deleteLeftover(let name) = request, reviewableLeftovers.removeValue(forKey: name) != nil {
                complete = false
            }
        } else if result.snapshots != nil {
            // Older Workers can omit this inventory. Keep any previous
            // observations visible but never let them authorize deletion.
            reviewableLeftovers.removeAll()
            if !leftovers.isEmpty { complete = false }
        }
        if stale || !current { invalidateInventory() }
        if stale || !current || !complete {
            if request == .list && error.isEmpty {
                setError("host.save.error.incomplete")
            } else {
                observationWarning = "host.save.warning.refreshFailed"
            }
        } else if result.snapshots != nil {
            observationWarning = result.namingWarning == "provider_invalid"
                ? "host.save.warning.providerName" : ""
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
        if result.snapshots != nil || result.pendingRestore != nil { clearQueueReview() }
        if let pending = result.pendingRestore {
            pendingRestore = Self.pendingObservation(pending)
            let review = reviewForQueue(pending, ids: result.pendingRestoreSnapshotIds)
            if let restore = pendingRestore, !restore.unreadable, restore.newerSchemaVersion == nil {
                if review == nil {
                    pendingRestore = TrainerPendingRestore(wire: ["unreadable": .bool(true)])
                } else if !stale && current && complete && result.snapshots != nil {
                    queueReview = review
                    pendingReviewID = UUID()
                }
            }
            if pending == .null && result.pendingRestoreSnapshotIds == nil {
                pendingRestoreSnapshotIDs.removeAll()
            }
        }
        if let ids = result.pendingRestoreSnapshotIds {
            pendingRestoreSnapshotIDs = Set(ids)
        }
    }
}
