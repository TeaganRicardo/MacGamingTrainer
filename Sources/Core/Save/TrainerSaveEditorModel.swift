import Combine
import CoreFoundation
import Foundation
import SwiftUI

private extension TrainerSaveEditorReview {
    func isComplete(for baseline: String) -> Bool {
        baselineGeneration.utf8.elementsEqual(baseline.utf8)
            && count == actions.count
            && Set(actions.map(\.byteID)).count == count
            && effectCount == actions.reduce(0) { $0 + $1.effects.count }
    }
}

/// Shared Core Save Editor model backed by `CoreSaveEditor` in the selected Swift Worker
/// and `TrainerStructuredSaveEditorClient` for workspace, baseline, and recovery safety.
@MainActor @Observable
package final class TrainerSaveEditorModel: TrainerRecoverableSaveDocument {
    private struct InventoryPayload: Decodable {
        let sourceIssues: [TrainerSaveSourceIssue]?
        let recoveryTargets: [TrainerSaveEditorFile]?
        let sources: [TrainerSaveEditorFile]
        let targets: [TrainerSaveEditorFile]
        let defaultSource: TrainerSaveEditorFileIdentity?
    }

    private struct SummaryPayload: Decodable {
        let workspaceId: String
        let baselineGeneration: String
        let source: TrainerSaveEditorSource
        let sourceSHA256: String
        let target: TrainerSaveEditorFileIdentity?
        let domains: [TrainerSaveEditorDomain]
        let recoveryPath: String?
        let recoveryPaths: [String]?
        let recoveryUnresolved: Bool?
        let retainsDrafts: Bool?
        let review: TrainerSaveEditorReview

        func confirmsOpen(_ requested: TrainerSaveEditorFile, snapshot: String?, carriedTarget: TrainerSaveEditorFile?) -> Bool {
            guard !workspaceId.isEmpty, !baselineGeneration.isEmpty,
                  review.isComplete(for: baselineGeneration),
                  source.rootId.utf8.elementsEqual(requested.rootId.utf8),
                  source.relativePath.utf8.elementsEqual(requested.relativePath.utf8),
                  source.kind == (snapshot == nil ? "currentFile" : "managedBackup"),
                  source.snapshotId.map({ Data($0.utf8) }) == snapshot.map({ Data($0.utf8) }),
                  TrainerSaveRecoveryPlan.isDigest(sourceSHA256) else { return false }
            // A codec can drop an incompatible carried target or choose the
            // same source by default. It must never bind an unrelated slot.
            guard let target else { return true }
            return [carriedTarget, requested].compactMap { $0 }.contains {
                target.rootId.utf8.elementsEqual($0.rootId.utf8)
                    && target.relativePath.utf8.elementsEqual($0.relativePath.utf8)
            }
        }

        func confirmsTarget(_ requested: TrainerSaveEditorFile, workspace: String, baseline: String,
                            original: TrainerSaveEditorSource, digest: String) -> Bool {
            guard let target else { return false }
            return workspaceId.utf8.elementsEqual(workspace.utf8)
                && baselineGeneration.utf8.elementsEqual(baseline.utf8)
                && review.isComplete(for: baseline)
                && target.rootId.utf8.elementsEqual(requested.rootId.utf8)
                && target.relativePath.utf8.elementsEqual(requested.relativePath.utf8)
                && source.rootId.utf8.elementsEqual(original.rootId.utf8)
                && source.relativePath.utf8.elementsEqual(original.relativePath.utf8)
                && source.kind.utf8.elementsEqual(original.kind.utf8)
                && source.snapshotId.map { Data($0.utf8) } == original.snapshotId.map { Data($0.utf8) }
                && sourceSHA256.utf8.elementsEqual(digest.utf8)
        }
    }

    private struct QueryPayload: Decodable {
        let workspaceId: String?
        let baselineGeneration: String
        let domain: String?
        let domains: [TrainerSaveEditorDomain]?
        let rows: [TrainerSaveEditorRow]
        let breadcrumbs: [TrainerSaveEditorBreadcrumb]?
        let total: Int
        let offset: Int
        let limit: Int
        let nextOffset: Int?

        func matches(workspace: String, baseline: String, requestedDomain: String?, requestedOffset: Int) -> Bool {
            // A Pack may keep a whole group together. Its page can begin
            // earlier or be longer, but must contain the requested row and
            // advance exactly past its last row. An empty tail can follow a
            // refresh that reduced the number of results.
            guard total >= 0, offset >= 0, offset <= requestedOffset, limit >= 0 else { return false }
            if rows.isEmpty {
                guard offset >= total else { return false }
            } else {
                guard limit > 0, rows.count <= total - offset, requestedOffset - offset < rows.count else { return false }
            }
            if let nextOffset, nextOffset != offset + rows.count { return false }
            // Older Packs omit the page's workspace or domain echo. When
            // present, it must identify the same document and selection.
            guard workspaceId?.utf8.elementsEqual(workspace.utf8) != false,
                  baselineGeneration.utf8.elementsEqual(baseline.utf8) else { return false }
            if let requestedDomain {
                if let domain, !domain.utf8.elementsEqual(requestedDomain.utf8) { return false }
                if let domains, !domains.isEmpty,
                   !domains.contains(where: { $0.id.utf8.elementsEqual(requestedDomain.utf8) }) { return false }
            }
            return rows.allSatisfy { row in
                row.baselineGeneration.utf8.elementsEqual(baseline.utf8)
                    && requestedDomain?.utf8.elementsEqual(row.domain.utf8) != false
            }
        }
    }

    private struct DetailPayload: Decodable {
        let row: TrainerSaveEditorRow
    }

    private struct PageScope: Equatable {
        let domainID: String?
        let language: String
        let search: String
        let navigation: TrainerSaveEditorNavigation?

        // A translation needs a fresh reply but can keep the reader's
        // position. Opening a different document clears the accepted scope.
        func sharesPaging(with other: Self) -> Bool {
            domainID == other.domainID && search == other.search && navigation == other.navigation
        }
    }

    /// Literal keys name editor operations. Worker entry IDs are opaque bytes,
    /// even when they spell an operation name or normalize to another entry.
    package enum FailureScope: Hashable, Comparable, ExpressibleByStringLiteral {
        case operation(String)
        case entry(Data)

        package init(stringLiteral value: String) { self = .operation(value) }

        package static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.operation(a), .operation(b)): a < b
            case let (.entry(a), .entry(b)): a.lexicographicallyPrecedes(b)
            case (.operation, .entry): true
            case (.entry, .operation): false
            }
        }
    }

    package private(set) var sources: [TrainerSaveEditorFile] = []
    package private(set) var targets: [TrainerSaveEditorFile] = []
    private(set) var fileListingID = UUID()
    struct FileMenuIdentity: Hashable {
        let listing: UUID
        let document: UUID
    }

    // A query, a keystroke or a staged edit must keep the native popups mounted. A
    // new binding, even to the same file and baseline, retires their action targets.
    var fileMenuIdentity: FileMenuIdentity {
        .init(listing: fileListingID, document: documentID)
    }
    /// One binding of a document. A Worker can use the same workspace and baseline IDs again.
    var documentID: UUID { client.requests.epoch }

    // IDs are opaque bytes. Observation compares text, so it would keep quiet
    // about another spelling of the same name. These are published by their bytes.
    package var selectedSourceID: String {
        get { access(keyPath: \.selectedSourceID); return chosenSource }
        set {
            guard !newValue.utf8.elementsEqual(chosenSource.utf8) else { return }
            withMutation(keyPath: \.selectedSourceID) { chosenSource = newValue }
        }
    }
    package private(set) var selectedTargetID: String {
        get { access(keyPath: \.selectedTargetID); return chosenTarget }
        set {
            guard !newValue.utf8.elementsEqual(chosenTarget.utf8) else { return }
            withMutation(keyPath: \.selectedTargetID) { chosenTarget = newValue }
        }
    }
    @ObservationIgnored private var chosenSource = ""
    @ObservationIgnored private var chosenTarget = ""
    package private(set) var source: TrainerSaveEditorSource?
    package private(set) var sourceSHA256 = ""
    package private(set) var domains: [TrainerSaveEditorDomain] = []
    package private(set) var selectedDomainID: String? { didSet { pageScopeChanged() } }
    package var search = "" { didSet { pageScopeChanged() } }
    package private(set) var rows: [TrainerSaveEditorRow] {
        get { access(keyPath: \.rows); return page }
        set {
            guard !newValue.elementsEqual(page, by: { $0.samePageRow(as: $1) }) else { return }
            withMutation(keyPath: \.rows) { page = newValue }
        }
    }
    @ObservationIgnored private var page: [TrainerSaveEditorRow] = []
    package private(set) var breadcrumbs: [TrainerSaveEditorBreadcrumb] = []
    private var navigation: TrainerSaveEditorNavigation? { didSet { pageScopeChanged() } }
    package private(set) var retiredDrafts: [TrainerSaveEditorRetiredDraft] = [] {
        didSet { if oldValue != retiredDrafts { draftsChanged() } }
    }
    /// What each field holds that is not staged. A row reads only its own text.
    @ObservationIgnored private var textDrafts: [Data: TrainerSaveEditorRetiredDraft] = [:] {
        didSet {
            guard oldValue != textDrafts else { return }
            shownDrafts.replace(with: textDrafts)
            hasTextDrafts = !textDrafts.isEmpty
            draftsChanged()
        }
    }
    private let shownDrafts = TrainerKeyedFields<Data, TrainerSaveEditorRetiredDraft>()
    private var hasTextDrafts = false
    private var retainsDrafts = false
    @ObservationIgnored private var draftOwners: [Data: UUID] = [:]
    package private(set) var hasUnsavedDrafts = false
    /// Counts every change that a close, read or review disposal could lose.
    /// Local-draft authority is independent of the visible review identity.
    private func draftsChanged() {
        closeRevision &+= 1
        hasUnsavedDrafts = review.count > 0 || hasTextDrafts || !retiredDrafts.isEmpty || sheetDraftDirty
    }
    package private(set) var total = 0
    package private(set) var offset = 0
    package private(set) var pageLimit = TrainerSaveEditorModel.pageSize
    package private(set) var nextOffset = 0
    package private(set) var review: TrainerSaveEditorReview {
        get { access(keyPath: \.review); return staged }
        set {
            guard newValue != staged || newValue.actions.map(\.byteID) != staged.actions.map(\.byteID) else { return }
            withMutation(keyPath: \.review) { staged = newValue }
            stagedEdits.replace(with: Dictionary(newValue.actions.map { ($0.byteID, $0) }, uniquingKeysWith: { first, _ in first }))
            draftsChanged()
        }
    }
    @ObservationIgnored private var staged = TrainerSaveEditorReview.empty
    private let stagedEdits = TrainerKeyedFields<Data, TrainerSaveEditorReview.Action>()
    func stagedEdit(_ row: TrainerSaveEditorRow) -> TrainerSaveEditorReview.Action? { stagedEdits[row.byteID] }
    // Staging edits and changing language both keep the document baseline.
    // A retained native button belongs to one rendered review and destination.
    struct ReviewIdentity: Hashable {
        fileprivate let revision: UUID?
        fileprivate let target: Data
    }

    private var currentReviewID: UUID?
    var hasCurrentReview: Bool { currentReviewID != nil }
    var reviewIdentity: ReviewIdentity {
        ReviewIdentity(revision: currentReviewID, target: Data(selectedTargetID.utf8))
    }
    @ObservationIgnored private var pendingPage: (offset: Int, history: [Int]?)? {
        didSet { queryLoading = pendingPage != nil }
    }
    package private(set) var queryLoading = false
    package private(set) var applying = false
    package var recoveryUnresolved: Bool { client.recoveryUnresolved }
    private var readyGeneration: String?
    private var activeEdits: Set<Data> = []
    private var failedDrafts: Set<Data> = []
    package private(set) var failures: [FailureScope: TrainerTextToken] = [:]
    package private(set) var receipt: TrainerSaveEditorReceipt?
    package private(set) var editingRow: TrainerSaveEditorRow?
    package private(set) var detailID = UUID()
    private var sheetDraftDirty = false {
        didSet { if oldValue != sheetDraftDirty { draftsChanged() } }
    }

    package var recoverySources: [TrainerSaveRecoveryFile] {
        guard recoveryInventoryLifecycle == client.backendLifecycleID else { return [] }
        return sources.map { .init(rootID: $0.rootId, relativePath: $0.relativePath) }
    }
    package var recoveryTargets: [TrainerSaveRecoveryFile] {
        guard offersRecovery, recoveryInventoryLifecycle == client.backendLifecycleID else { return [] }
        return repairTargets.map { .init(rootID: $0.rootId, relativePath: $0.relativePath) }
    }
    package var recoveryInventoryFailure: TrainerTextToken? {
        guard !busy, recoveryInventoryLifecycle != client.backendLifecycleID else { return nil }
        if let failure = failures["inventory"] ?? failures["workspace"] { return failure }
        guard recoveryInventoryLifecycle != nil else { return TrainerTextToken(key: "host.save.error.incomplete") }
        return TrainerTextToken(key: client.session.isRunning ? "host.save.warning.workerChanged" : "host.save.error.backendUnavailable")
    }
    private var recoveryInventoryLifecycle: UUID?
    package func refreshRecoveryInventory() { refreshInventory() }
    package let client: TrainerStructuredSaveEditorClient
    @ObservationIgnored weak var saveManager: TrainerSaveManagerModel?
    package var recovery = TrainerSaveRecoveryDraft()
    package private(set) var sourceIssues: [TrainerSaveSourceIssue] = []
    private var repairTargets: [TrainerSaveEditorFile] = []
    package let repairState: TrainerSaveRecoveryState
    /// A Worker without the recovery commands can still name damaged saves.
    private let offersRecovery: Bool
    @ObservationIgnored private var recoveryInventoryObserver: AnyCancellable?
    package var hasPendingRecoveryEdits: Bool {
        confirmingRead || confirmingClose || hasUnsavedDrafts || applying || editingRow != nil
            || !activeEdits.isEmpty || !failedDrafts.isEmpty
    }
    package let snapshotID: String?
    package var pageSize: Int = TrainerSaveEditorModel.pageSize
    package static let searchDelay: DispatchTimeInterval = .milliseconds(200)
    package static let pageSize = 40

    package var workspaceID: String? { client.workspaceID }
    package var baselineGeneration: String? { client.baselineGeneration }
    package var busy: Bool { client.busy }
    package var recoveryPath: String? { client.recoveryPath }
    package var hasWorkspaceLock: Bool { client.hasWorkspaceLock }
    package var selectedDomain: TrainerSaveEditorDomain? {
        guard let selectedDomainID else { return domains.first }
        return domains.first(where: { $0.id == selectedDomainID }) ?? domains.first
    }

    package private(set) var language: TrainerPresentationLanguage = .en { didSet { pageScopeChanged() } }
    private var acceptedPageScope: PageScope? { didSet { pageScopeChanged() } }
    private var currentPageScope: PageScope {
        PageScope(domainID: selectedDomainID, language: language.rawValue, search: search, navigation: navigation)
    }
    /// Whether the rows are the page that is asked for.
    private var showsRequestedPage = false
    private func pageScopeChanged() { showsRequestedPage = acceptedPageScope == currentPageScope }
    struct ResultLocation: Equatable {
        let domainID: String?
        let search: String
        let navigation: TrainerSaveEditorNavigation?
        let offset: Int
    }

    /// Only an accepted page can move the reader. A same-page refresh or
    /// translation keeps the current position even when row labels change.
    var resultLocation: ResultLocation? {
        acceptedPageScope.map {
            ResultLocation(domainID: $0.domainID, search: $0.search, navigation: $0.navigation, offset: offset)
        }
    }

    @ObservationIgnored private var pageHistory: [Int] = []
    @ObservationIgnored private var searchTask: DispatchWorkItem?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var quitAfterRequest: AnyCancellable?
    @ObservationIgnored private var closeDecision: ((Bool) -> Void)?
    @ObservationIgnored private(set) var closeRevision: UInt64 = 0
    private(set) var confirmingClose = false

    struct ReadQuestion {
        let id = UUID()
        fileprivate let context: ReadContext
    }

    fileprivate struct ReadContext: Equatable {
        // File and workspace IDs are opaque, including Unicode spelling.
        let sourceID, targetID: Data
        let workspace, baseline: Data?
        let lifecycle: UUID
        let draftRevision: UInt64
    }

    private(set) var readQuestion: ReadQuestion?
    var confirmingRead: Bool { readQuestion != nil }

    package init(
        session: TrainerBackendSession,
        snapshotID: String? = nil,
        repairState: TrainerSaveRecoveryState? = nil,
        offersRecovery: Bool = true,
        connected: @escaping () -> Bool = { true }
    ) {
        self.repairState = repairState ?? TrainerSaveRecoveryState()
        self.offersRecovery = offersRecovery
        client = TrainerStructuredSaveEditorClient(session: session, connected: connected)
        self.snapshotID = snapshotID
        client.onLifecycleExpired = { [weak self] in
            guard let self else { return }
            if self.recovery.prepared != nil {
                self.recovery.prepared = nil
                self.recovery.failure = TrainerTextToken(key: "host.save.error.recoveryConfirmationRequired")
            }
            self.searchTask?.cancel()
            self.pendingPage = nil
            self.applying = false
            self.readyGeneration = nil
            self.failures["workspace"] = TrainerTextToken(key: "host.save.error.workspaceExpired")
        }
    }

    func windowContent(
        titleKey: String = "host.saveEditor.title",
        domainIcons: [String: TrainerSemanticIcon] = [:]
    ) -> TrainerToolWindowContent {
        TrainerToolWindowContent(
            canClose: { !self.busy }, approveClose: requestClose,
            closeRevision: { self.closeRevision }, onClose: close
        ) {
            TrainerSaveEditorView(model: self, titleKey: titleKey, domainIcons: domainIcons)
        }
    }

    private func requestClose(_ reason: TrainerToolCloseReason, decide: @escaping (Bool) -> Void) -> Bool {
        if confirmingRead {
            if reason == .application { decide(false) }
            return false
        }
        if confirmingClose {
            // Quit adopts the existing window prompt; do not close this editor
            // until the other windows have also voted.
            if reason == .application { closeDecision = decide }
            return false
        }
        if busy {
            if reason == .application {
                // An outstanding stage may be the first edit in this document.
                quitAfterRequest = client.settled.first()
                    .receive(on: DispatchQueue.main).sink { [weak self] _ in
                        guard let self else { decide(true); return }
                        self.quitAfterRequest = nil
                        if self.requestClose(.application, decide: decide) { decide(true) }
                    }
            }
            return false
        }
        guard hasUnsavedDrafts else { return true }
        closeDecision = decide
        confirmingClose = true
        return false
    }

    func resolveClose(discard: Bool) {
        let decide = closeDecision
        closeDecision = nil
        confirmingClose = false
        decide?(discard)
    }

    private var canMutateDocument: Bool {
        client.documentCurrent && readyGeneration == baselineGeneration && !applying
    }

    package var canSelectTarget: Bool {
        canMutateDocument && !busy && source != nil
    }

    package var canEditRows: Bool {
        canMutateDocument
    }

    private var confirmedTarget: TrainerSaveEditorFile? {
        targets.first { $0.id.utf8.elementsEqual(selectedTargetID.utf8) }
    }

    var loadedSourceListed: Bool {
        guard let id = source?.id else { return false }
        return sources.contains { $0.id.utf8.elementsEqual(id.utf8) }
    }

    // The picker changes before the user decides whether to replace the
    // loaded document. Neither document is approved for action in between.
    var reviewMatchesSelection: Bool {
        !confirmingRead && !confirmingClose && source?.id.utf8.elementsEqual(selectedSourceID.utf8) == true
    }

    package var canApply: Bool {
        guard let baselineGeneration else { return false }
        return canEditRows
            && repairState.available
            && !recoveryUnresolved
            && !hasWorkspaceLock
            && !busy
            && activeEdits.isEmpty
            && editingRow == nil
            && failedDrafts.isEmpty
            && (retainsDrafts || !hasTextDrafts)
            && confirmedTarget != nil
            && reviewMatchesSelection
            && hasCurrentReview
            && review.count > 0
            && review.baselineGeneration.utf8.elementsEqual(baselineGeneration.utf8)
            && review.validationError == nil
    }

    package func canEdit(_ row: TrainerSaveEditorRow) -> Bool {
        row.editable && canEditEntry(row.id, baseline: row.baselineGeneration)
    }

    package func canEditEntry(_ id: String, baseline: String) -> Bool {
        canEditRows && baseline == baselineGeneration && client.canEditEntry(id, baseline: baseline)
    }

    package func hasFailedDraft(_ row: TrainerSaveEditorRow) -> Bool {
        failedDrafts.contains(draftKey(row.id, row.baselineGeneration))
    }

    private func draftKey(_ id: String, _ baseline: String) -> Data {
        Data((baseline + ":" + id).utf8)
    }

    package func textDraft(_ row: TrainerSaveEditorRow) -> String? {
        shownDrafts[row.byteID]?.text
    }

    package func updateTextDraft(_ text: String?, row: TrainerSaveEditorRow, workspace: String?) {
        guard ownsMutation(workspace, row.baselineGeneration) else { return }
        let draft = text.map { TrainerSaveEditorRetiredDraft(entryID: row.id, name: row.name, text: $0) }
        guard textDrafts[row.byteID] != draft else { return }
        draftOwners.removeValue(forKey: row.byteID)
        textDrafts[row.byteID] = draft
    }

    package func editingChanged(_ id: String, baseline: String, active: Bool) {
        let key = draftKey(id, baseline)
        if active {
            guard baseline == baselineGeneration, canEditRows else { return }
            activeEdits.insert(key)
        } else {
            activeEdits.remove(key)
        }
    }

    private func ownsMutation(_ workspace: String?, _ baseline: String?) -> Bool {
        client.owns(workspaceID: workspace, baseline: baseline) && canEditRows
    }

    private func clearFailure(_ scope: FailureScope) {
        if failures[scope] != nil { failures.removeValue(forKey: scope) }
    }

    private func stale(_ id: String) {
        failures[.entry(Data(id.utf8))] = TrainerTextToken(key: "host.saveEditor.staleBaseline")
    }

    package func open(language: TrainerPresentationLanguage) {
        guard !started else { setLanguage(language); return }
        self.language = language
        started = true
        refreshInventory(openDefault: true)
    }

    package func refreshInventory(openDefault: Bool = false) {
        // Every open inventory follows a shared acknowledgment or repair.
        // The writer refreshes separately when its receipt is dismissed.
        if recoveryInventoryObserver == nil {
            recoveryInventoryObserver = repairState.inventoryChanges.sink { [weak self] change in
                guard let self else { return }
                if case let .verified(editor, lifecycle) = change {
                    guard editor != ObjectIdentifier(self), lifecycle == self.client.backendLifecycleID else { return }
                }
                self.refreshInventory()
            }
        }
        // A new listing retires the old recovery choices and one-use preview,
        // including when it fails or returns the same paths. Keep the open
        // document, its edits and any verified receipt.
        fileListingID = UUID()
        recoveryInventoryLifecycle = nil
        var next = TrainerSaveRecoveryDraft()
        next.receipt = recovery.receipt
        recovery = next
        let params: [String: Any] = snapshotID.map { ["snapshotId": $0] } ?? [:]
        perform(
            "inventory",
            params: params,
            scope: "inventory",
            bindsWorkspace: false,
            lane: .inventory
        ) { [weak self] result in
            guard let self,
                  let inventory: InventoryPayload = TrainerStructuredSaveEditorClient.decode(InventoryPayload.self, from: result)
            else {
                self?.failures["inventory"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                return
            }
            self.recoveryInventoryLifecycle = self.client.backendLifecycleID
            self.sourceIssues = inventory.sourceIssues ?? []
            self.repairTargets = inventory.recoveryTargets ?? []
            let sourceWasListed = self.loadedSourceListed
            self.sources = inventory.sources
            self.targets = inventory.targets
            // Keep the document and edits, but require an explicit destination
            // after either file disappears, even if its name comes back.
            if !self.selectedTargetID.isEmpty,
               self.confirmedTarget == nil || (sourceWasListed && !self.loadedSourceListed) {
                self.selectedTargetID = ""
                if self.hasUnsavedDrafts { self.failures["target"] = TrainerTextToken(key: "host.saveEditor.targetChanged") }
            }
            // Explicit null means the provider has no authoritative default.
            // Only older inventories that omit the field retain first-file fallback.
            let fallback = result.keys.contains("defaultSource") ? nil : inventory.sources.first.map {
                TrainerSaveEditorFileIdentity(rootId: $0.rootId, relativePath: $0.relativePath)
            }
            if openDefault, self.workspaceID == nil,
               let selected = inventory.defaultSource ?? fallback {
                self.selectedSourceID = selected.id
                DispatchQueue.main.async { [weak self] in self?.openSelection() }
            }
        }
    }

    private var readContext: ReadContext {
        ReadContext(
            sourceID: Data(selectedSourceID.utf8), targetID: Data(selectedTargetID.utf8),
            workspace: workspaceID.map { Data($0.utf8) }, baseline: baselineGeneration.map { Data($0.utf8) },
            lifecycle: client.backendLifecycleID, draftRevision: closeRevision
        )
    }

    func requestRead() {
        guard !confirmingRead, !confirmingClose, !busy, !applying else { return }
        guard hasUnsavedDrafts else { openSelection(); return }
        readQuestion = ReadQuestion(context: readContext)
    }

    func resolveRead(_ id: UUID, discard: Bool) {
        // AppKit can retain the first dialog while the selection or draft
        // changes behind it. Its approval covers only the original document.
        guard let question = readQuestion, question.id == id else { return }
        readQuestion = nil
        guard discard, !busy, !applying, question.context == readContext,
              sources.contains(where: { question.context.sourceID.elementsEqual($0.id.utf8) }) else {
            selectedSourceID = source?.id ?? ""
            return
        }
        openSelection()
    }

    package func openSelection() {
        guard !confirmingRead, !busy, !applying,
              let file = sources.first(where: { $0.id.utf8.elementsEqual(selectedSourceID.utf8) }) else { return }
        var params: [String: Any] = [
            "contract": TrainerSaveEditorContract.version,
            "source": file.identity,
            "language": language.rawValue,
        ]
        let snapshot = snapshotID
        let requestedLanguage = language
        if let snapshot { params["snapshotId"] = snapshot }
        let targetID = snapshot == nil && selectedTargetID.isEmpty ? file.id : selectedTargetID
        let carriedTarget = targets.first { $0.id.utf8.elementsEqual(targetID.utf8) }
        if let carriedTarget { params["target"] = carriedTarget.identity }
        let previousWorkspace = client.workspaceID
        let previousGeneration = client.documentBackendGeneration
        searchTask?.cancel()
        pendingPage = nil
        perform(
            "open",
            params: params,
            scope: "open",
            bindsWorkspace: false,
            timeout: 35.0,
            isOpenCommand: true,
            onFailed: { [weak self] in
                guard let self, let loaded = self.source else { return }
                self.selectedSourceID = loaded.id
            }
        ) { [weak self] result in
            guard let self else { return }
            guard let summary: SummaryPayload = TrainerStructuredSaveEditorClient.decode(SummaryPayload.self, from: result),
                  summary.confirmsOpen(file, snapshot: snapshot, carriedTarget: carriedTarget) else {
                if let abandoned = result["workspaceId"] as? String, abandoned != self.workspaceID {
                    self.client.releaseWorkspace(abandoned)
                }
                if let loaded = self.source {
                    self.selectedSourceID = loaded.id
                }
                self.failures["open"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                return
            }
            let preferredDomainID = self.selectedDomainID
            self.client.bind(workspaceID: summary.workspaceId, baselineGeneration: summary.baselineGeneration)
            self.readyGeneration = nil
            self.source = summary.source
            self.sourceSHA256 = summary.sourceSHA256
            self.selectedSourceID = summary.source.id
            self.selectedTargetID = summary.target?.id ?? ""
            self.domains = summary.domains
            if let preferredDomainID, summary.domains.contains(where: { $0.id == preferredDomainID }) {
                self.selectedDomainID = preferredDomainID
            } else {
                self.selectedDomainID = summary.domains.first?.id
            }
            self.acceptReview(summary.review, language: requestedLanguage)
            self.retainsDrafts = summary.retainsDrafts == true
            self.navigation = nil
            self.breadcrumbs = []
            self.textDrafts = [:]
            self.retiredDrafts = []
            self.draftOwners = [:]
            self.clearPage()
            self.search = ""
            self.dismissDetail()
            self.client.updateRecovery(
                unresolved: summary.recoveryUnresolved ?? false,
                path: summary.recoveryPath ?? summary.recoveryPaths?.first
            )
            self.failures = [:]
            self.activeEdits = []
            self.failedDrafts = []
            self.receipt = nil
            self.client.releasePreviousWorkspace(previousWorkspace, capturedGeneration: previousGeneration)
            self.query()
            if !self.hasCurrentReview && self.review.count > 0 { self.refreshReview() }
        }
    }

    package func selectTarget(_ id: String, baseline: String?) {
        guard let baseline, let workspaceID, let source, canSelectTarget, client.owns(baseline: baseline),
              let target = targets.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else {
            return
        }
        let digest = sourceSHA256
        perform(
            "target",
            params: ["target": target.identity, "language": language.rawValue],
            scope: "target",
            sendBaseline: true,
            explicitBaseline: baseline,
            onUnconfirmed: { [weak self] in self?.selectedTargetID = "" }
        ) { [weak self] result in
            guard let self else { return }
            guard let summary: SummaryPayload = TrainerStructuredSaveEditorClient.decode(SummaryPayload.self, from: result),
                  summary.confirmsTarget(target, workspace: workspaceID, baseline: baseline,
                                         original: source, digest: digest) else {
                // The Worker may already have retargeted. Neither file is writable until explicitly confirmed.
                self.selectedTargetID = ""
                self.failures["target"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                return
            }
            let retiredQuery = self.client.bind(workspaceID: summary.workspaceId, baselineGeneration: summary.baselineGeneration)
            self.clearFailure("apply")
            self.selectedTargetID = target.id
            self.domains = summary.domains
            self.client.updateRecovery(
                unresolved: summary.recoveryUnresolved ?? false,
                path: summary.recoveryPath ?? summary.recoveryPaths?.first
            )
            self.receipt = nil
            if retiredQuery, let request = self.pendingPage {
                self.query(offset: request.offset, historyOnSuccess: request.history)
            } else {
                self.pendingPage = nil
            }
            // Retargeting keeps the draft but retires in-flight observations.
            if self.hasCurrentReview { self.currentReviewID = UUID() }
            else { self.refreshReview() }
        }
    }

    /// Retire results and their paging controls together. The document and
    /// its drafts are independent of the page the reader is browsing.
    private func clearPage() {
        rows = []
        total = 0
        offset = 0
        pageLimit = pageSize
        nextOffset = 0
        pageHistory = []
        acceptedPageScope = nil
    }

    package func selectDomain(_ domainID: String) {
        guard selectedDomainID != domainID else { return }
        selectedDomainID = domainID
        navigation = nil
        breadcrumbs = []
        clearPage()
        query()
    }

    package var canBrowse: Bool {
        canEditRows && !hasWorkspaceLock && !queryLoading && showsRequestedPage
    }

    // AppKit can retain a button, menu or editor after the page changes.
    // Even the same entry ID may now offer a different action or value.
    private func displayedRow(_ row: TrainerSaveEditorRow, workspace captured: String?) -> TrainerSaveEditorRow? {
        guard let captured, workspaceID?.utf8.elementsEqual(captured.utf8) == true,
              baselineGeneration?.utf8.elementsEqual(row.baselineGeneration.utf8) == true else { return nil }
        return rows.first { $0.id.utf8.elementsEqual(row.id.utf8) && $0.domain.utf8.elementsEqual(row.domain.utf8) }
    }

    /// What a row's choices are for.
    struct ChoiceOwner: Hashable {
        let document: UUID
        let domain: Data
        let entry: Data
        let owner: Data
    }

    func choiceOwner(_ row: TrainerSaveEditorRow) -> ChoiceOwner {
        .init(document: documentID, domain: Data(row.domain.utf8), entry: row.byteID, owner: Data(row.ownerId.utf8))
    }

    func isCurrentRow(_ row: TrainerSaveEditorRow, workspace: String?) -> Bool {
        displayedRow(row, workspace: workspace)?.samePageRow(as: row) == true
    }

    // A text field keeps its original binding and completion while focused.
    // Resolve a translated label against the current row, but never reinterpret
    // a draft as an edit of a different value, type, range or percent basis.
    func currentScalarRow(_ row: TrainerSaveEditorRow, workspace: String?) -> TrainerSaveEditorRow? {
        guard let current = displayedRow(row, workspace: workspace),
              current.editable, current.operations.contains("set"), current.rowAction == nil, current.choices.isEmpty,
              current.valueType == row.valueType, current.value == row.value,
              current.constraints == row.constraints, current.relativePercentBasis == row.relativePercentBasis else { return nil }
        return current
    }

    func stage(_ row: TrainerSaveEditorRow, operation: String, value: Any? = nil, workspace captured: String?) {
        guard isCurrentRow(row, workspace: captured), canEdit(row), row.operations.contains(operation) else { return }
        stage(row.id, operation: operation, value: value, workspace: captured, baseline: row.baselineGeneration)
    }

    package func performRowAction(_ row: TrainerSaveEditorRow, workspace captured: String?) {
        guard let action = row.rowAction else { return }
        stage(row, operation: action.operation, value: action.value?.anyObject, workspace: captured)
    }

    package func browse(_ row: TrainerSaveEditorRow, workspace captured: String?) {
        guard canBrowse, ownsMutation(captured, row.baselineGeneration),
              rows.contains(where: { $0.byteID == row.byteID && $0.navigation == row.navigation }),
              let target = row.navigation else { return }
        navigation = target
        query()
    }

    package func browse(_ crumb: TrainerSaveEditorBreadcrumb, workspace captured: String?, baseline: String?) {
        guard let captured, let baseline, canBrowse, ownsMutation(captured, baseline),
              breadcrumbs.contains(crumb), navigation != crumb.navigation else { return }
        navigation = crumb.navigation
        query()
    }

    package func setLanguage(_ value: TrainerPresentationLanguage) {
        guard language != value else { return }
        language = value
        guard workspaceID != nil, !applying else { currentReviewID = nil; return }
        client.invalidate(.detail)
        query(offset: offset)
        refreshReview()
    }

    package func searchChanged() {
        searchTask?.cancel()
        client.invalidate(.query)
        let task = DispatchWorkItem { [weak self] in self?.query() }
        searchTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + TrainerSaveEditorModel.searchDelay, execute: task)
    }

    private var canPage: Bool {
        !busy && !applying && !queryLoading
            && workspaceID != nil && baselineGeneration != nil && readyGeneration == baselineGeneration
            && showsRequestedPage
    }

    package var canPreviousPage: Bool { canPage && offset > 0 }
    package var canNextPage: Bool { canPage && !rows.isEmpty && nextOffset < total }

    package func nextPage() {
        guard canNextPage else { return }
        query(offset: nextOffset, historyOnSuccess: pageHistory + [offset])
    }

    package func previousPage() {
        guard canPreviousPage else { return }
        query(
            offset: pageHistory.last ?? max(0, offset - pageSize),
            historyOnSuccess: Array(pageHistory.dropLast())
        )
    }

    private func rejectQuery(_ scope: PageScope) {
        guard currentPageScope == scope, let accepted = acceptedPageScope, accepted.domainID == scope.domainID else { return }
        navigation = accepted.navigation
        // A failed page turn or refresh can keep showing the accepted page.
        // A failed search cannot present it as matching the new text.
        if accepted.search != scope.search { clearPage() }
    }

    package func query(offset requestedOffset: Int = 0, historyOnSuccess: [Int]? = nil) {
        guard !applying, let workspaceID, let baseline = baselineGeneration else { return }
        let scope = currentPageScope
        let sameResults = acceptedPageScope?.sharesPaging(with: scope) == true
        let pageOffset = sameResults ? requestedOffset : 0
        let acceptedHistory = sameResults ? (historyOnSuccess ?? (pageOffset == 0 ? [] : pageHistory)) : []
        searchTask?.cancel()
        var params: [String: Any] = [
            "language": language.rawValue,
            "query": search,
            "offset": pageOffset,
            "limit": pageSize,
        ]
        if let domainID = scope.domainID { params["domain"] = domainID }
        if let navigation = scope.navigation { params["navigation"] = navigation.parameter }
        pendingPage = (requestedOffset, historyOnSuccess)
        perform(
            "query",
            params: params,
            scope: "query",
            lock: .none,
            lane: .query,
            onFailed: { [weak self] in
                self?.rejectQuery(scope)
            },
            onFinished: { [weak self] in self?.pendingPage = nil }
        ) { [weak self] result in
            guard let self else { return }
            guard let payload = TrainerStructuredSaveEditorClient.decode(QueryPayload.self, from: result),
                  self.currentPageScope == scope,
                  payload.matches(workspace: workspaceID, baseline: baseline, requestedDomain: scope.domainID,
                                  requestedOffset: pageOffset) else {
                self.failures["query"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                self.rejectQuery(scope)
                return
            }
            let crumbs = payload.breadcrumbs ?? []
            guard result["breadcrumbs"] == nil || result["breadcrumbs"] is [[String: Any]],
                  scope.navigation == nil || crumbs.last?.navigation != nil else {
                self.failures["query"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                self.rejectQuery(scope)
                return
            }
            if let updatedDomains = payload.domains, !updatedDomains.isEmpty { self.domains = updatedDomains }
            let observedNavigation = crumbs.last?.navigation
            self.navigation = observedNavigation
            self.breadcrumbs = crumbs
            self.rows = payload.rows
            self.total = payload.total
            self.offset = min(payload.offset, payload.total)
            self.pageLimit = payload.limit
            self.nextOffset = self.offset + payload.rows.count
            self.pageHistory = self.offset == pageOffset && observedNavigation == scope.navigation ? acceptedHistory : []
            self.readyGeneration = baseline
            self.acceptedPageScope = self.currentPageScope
        }
    }

    package func detail(_ id: String, baseline: String? = nil) {
        let capturedBaseline = baseline ?? baselineGeneration
        // A retained row behind the sheet must not replace an active
        // editor and silently discard its in-progress text.
        guard editingRow == nil, canEditRows, capturedBaseline == baselineGeneration, let workspaceID,
              let source = rows.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return }
        perform(
            "detail",
            params: ["entryId": id, "language": language.rawValue],
            scope: "detail",
            lane: .detail
        ) { [weak self] result in
            guard let self, self.isCurrentRow(source, workspace: workspaceID) else { return }
            guard let detail = TrainerStructuredSaveEditorClient.decode(DetailPayload.self, from: result),
                  detail.row.baselineGeneration.utf8.elementsEqual(source.baselineGeneration.utf8),
                  detail.row.id.utf8.elementsEqual(id.utf8) else {
                self.failures["detail"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                return
            }
            guard self.editingRow == nil else { return }
            self.detailID = UUID()
            self.sheetDraftDirty = false
            self.editingRow = detail.row
        }
    }

    package func updateSheetDraft(_ dirty: Bool, detailID captured: UUID) {
        guard detailID == captured, editingRow?.editable == true else { return }
        sheetDraftDirty = dirty
    }

    package func dismissDetail() {
        client.invalidate(.detail)
        if let row = editingRow { activeEdits.remove(draftKey(row.id, row.baselineGeneration)) }
        detailID = UUID()
        sheetDraftDirty = false
        editingRow = nil
    }

    package func discardDraft(_ row: TrainerSaveEditorRow, workspace captured: String?) {
        if captured == workspaceID, row.baselineGeneration == baselineGeneration {
            failedDrafts.remove(draftKey(row.id, row.baselineGeneration))
            activeEdits.remove(draftKey(row.id, row.baselineGeneration))
            textDrafts.removeValue(forKey: row.byteID)
            draftOwners.removeValue(forKey: row.byteID)
            clearFailure(.entry(row.byteID))
        }
        if editingRow?.byteID == row.byteID && editingRow?.baselineGeneration == row.baselineGeneration {
            dismissDetail()
        }
    }

    private enum ScalarParseOutcome {
        case valid(value: Any, canonicalText: String)
        case rejected(TrainerTextToken)
    }

    private func parseScalarInput(
        _ row: TrainerSaveEditorRow,
        text: String,
        workspace captured: String?
    ) -> ScalarParseOutcome {
        guard ownsMutation(captured, row.baselineGeneration) else {
            stale(row.id)
            return .rejected(TrainerTextToken(key: "host.saveEditor.staleBaseline"))
        }
        func rejected(_ token: TrainerTextToken = .init(key: "host.saveEditor.invalidValue")) -> ScalarParseOutcome {
            invalid(row, token: token)
            return .rejected(token)
        }
        func exceedsBounds(_ number: Double) -> Bool {
            row.constraints?.min.map { number < $0 } == true || row.constraints?.max.map { number > $0 } == true
        }
        switch row.valueType {
        case "integer":
            guard let integer = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  !exceedsBounds(Double(integer)) else { return rejected() }
            return .valid(value: integer, canonicalText: String(integer))
        case "number":
            if let field = row.percentField {
                do {
                    let number = try field.parse(text)
                    return .valid(value: number, canonicalText: field.display(number))
                } catch let error as TrainerPercentField.InputError {
                    return rejected(field.rejection(error))
                } catch {
                    return rejected()
                }
            }
            guard let number = TrainerJSONNumericInput.number(text), number.isFinite,
                  !exceedsBounds(number) else { return rejected() }
            return .valid(value: number, canonicalText: TrainerJSONNumericInput.numberText(number))
        case "string":
            return .valid(value: text, canonicalText: text)
        default:
            return rejected()
        }
    }

    package func commitText(_ row: TrainerSaveEditorRow, text: String, workspace captured: String?,
                            onRejection: ((TrainerTextToken) -> String)? = nil) -> String {
        switch parseScalarInput(row, text: text, workspace: captured) {
        case .valid(let value, let canonicalText):
            updateTextDraft(canonicalText, row: row, workspace: captured)
            stage(row.id, operation: "set", value: value, workspace: captured, baseline: row.baselineGeneration)
            return canonicalText
        case .rejected(let token):
            return onRejection?(token) ?? text
        }
    }

    @discardableResult
    package func commitSheet(
        _ row: TrainerSaveEditorRow,
        text: String,
        appendKey: String? = nil,
        workspace captured: String?,
        accepted: @escaping (Bool) -> Void = { _ in }
    ) -> Bool {
        guard ownsMutation(captured, row.baselineGeneration) else {
            stale(row.id)
            return false
        }
        let value: Any
        if let appendKey {
            func appendedValue(_ input: String, declared: TrainerSaveEditorJSONValue?) -> Any? {
                // An unchanged Worker-declared default is already a typed value.
                // Do not reparse/round a wide integer merely because it appeared
                // in an editable prefill. Other text uses the normal authored parser.
                if let declared, input.utf8.elementsEqual(declared.jsonText.utf8) { return declared.anyObject }
                return TrainerJSONNumericInput.jsonObject(from: input)
            }
            guard row.operations.contains("append"), let key = appendedValue(appendKey, declared: row.appendDefaults?.key),
                  let item = appendedValue(text, declared: row.appendDefaults?.value) else { invalid(row); return false }
            value = ["key": key, "value": item]
        } else if row.typedText { value = text }
        else if let parsed = TrainerJSONNumericInput.jsonObject(from: text) { value = parsed }
        else {
            invalid(row)
            return false
        }
        stage(
            row.id,
            operation: appendKey == nil ? "set" : "append",
            value: value,
            workspace: captured,
            baseline: row.baselineGeneration,
            accepted: accepted
        )
        return true
    }

    package func stage(
        _ id: String,
        operation: String,
        value: Any? = nil,
        workspace captured: String?,
        baseline: String,
        accepted: @escaping (Bool) -> Void = { _ in }
    ) {
        guard ownsMutation(captured, baseline) else {
            stale(id)
            accepted(false)
            return
        }
        var params: [String: Any] = [
            "entryId": id,
            "operation": operation,
            "language": language.rawValue,
        ]
        if let value { params["value"] = value }
        let entry = Data(id.utf8), owner = UUID()
        let requestedLanguage = language
        draftOwners[entry] = owner
        perform(
            "stage",
            params: params,
            scope: .entry(entry),
            explicitWorkspaceID: captured,
            sendBaseline: true,
            explicitBaseline: baseline,
            lock: .entry(id),
            invalidatesReview: true,
            onFailed: { [weak self] in
                guard let self else { return }
                if self.draftOwners[entry] == owner {
                    self.draftOwners.removeValue(forKey: entry)
                    self.failedDrafts.insert(self.draftKey(id, baseline))
                }
                accepted(false)
            }
        ) { [weak self] result in
            guard let self else { return }
            let acceptedReview = self.applyReview(result, scope: .entry(entry), language: requestedLanguage)
            if self.draftOwners[entry] == owner {
                self.draftOwners.removeValue(forKey: entry)
                if acceptedReview {
                    self.failedDrafts.remove(self.draftKey(id, baseline))
                    self.textDrafts.removeValue(forKey: entry)
                } else { self.failedDrafts.insert(self.draftKey(id, baseline)) }
            }
            guard acceptedReview else { accepted(false); return }
            self.query(offset: self.offset)
            accepted(true)
        }
    }

    package func unstage(
        _ id: String,
        baseline: String,
        discardingDraftsAt revision: UInt64? = nil,
        accepted: @escaping (Bool) -> Void = { _ in }
    ) {
        guard reviewMatchesSelection, ownsMutation(workspaceID, baseline) else {
            accepted(false)
            return
        }
        let entry = Data(id.utf8)
        let requestedLanguage = language
        let discardRevision = revision ?? closeRevision
        perform(
            "unstage",
            params: ["entryId": id, "language": language.rawValue],
            scope: .entry(entry),
            sendBaseline: true,
            explicitBaseline: baseline,
            lock: .entry(id),
            invalidatesReview: true,
            onFailed: { accepted(false) }
        ) { [weak self] result in
            guard let self else { return }
            let mayDiscardDrafts = self.closeRevision == discardRevision
            guard self.applyReview(result, scope: .entry(entry), language: requestedLanguage) else {
                accepted(false)
                return
            }
            // A review removes a staged edit; it does not own newer local text.
            if mayDiscardDrafts {
                self.failedDrafts.remove(self.draftKey(id, baseline))
                self.textDrafts.removeValue(forKey: entry)
                self.draftOwners.removeValue(forKey: entry)
            }
            self.query(offset: self.offset)
            accepted(true)
        }
    }

    package func cancel(baseline: String?, discardingDraftsAt revision: UInt64? = nil) {
        guard !busy, reviewMatchesSelection, ownsMutation(workspaceID, baseline) else { return }
        let requestedLanguage = language
        let discardRevision = revision ?? closeRevision
        perform(
            "cancel",
            params: ["language": language.rawValue],
            scope: "cancel",
            sendBaseline: true,
            explicitBaseline: baseline,
            invalidatesReview: true
        ) { [weak self] result in
            guard let self else { return }
            let mayDiscardDrafts = self.closeRevision == discardRevision
            guard self.applyReview(result, scope: "cancel", language: requestedLanguage) else { return }
            if mayDiscardDrafts {
                self.failedDrafts = []
                self.textDrafts = [:]
                self.draftOwners = [:]
            }
            self.query(offset: self.offset)
        }
    }

    func refreshRows() {
        query(offset: offset)
        if !hasCurrentReview { refreshReview() }
    }

    package func refreshReview() {
        guard !applying, workspaceID != nil, baselineGeneration != nil else { return }
        // Keep the staged values visible through a failed refresh, but do
        // not let the previous language's review authorize a write.
        currentReviewID = nil
        let requestedLanguage = language
        perform(
            "review",
            params: ["language": language.rawValue],
            scope: "review",
            lock: .none,
            lane: .review
        ) { [weak self] result in
            _ = self?.applyReview(result, scope: "review", language: requestedLanguage)
        }
    }

    package func apply(baseline: String?) {
        guard canApply, let baseline, baseline.utf8.elementsEqual(review.baselineGeneration.utf8),
              let workspaceID, let target = confirmedTarget else { return }
        let drafts = textDrafts
        let manager = saveManager
        let lifecycle = client.backendLifecycleID
        let writeID = UUID()
        let targetID = target.id
        var params: [String: Any] = ["language": language.rawValue, "expectedTarget": target.identity]
        if retainsDrafts { params["draftEntryIds"] = drafts.values.map(\.entryID).sorted() }
        applying = true
        readyGeneration = nil
        receipt = nil
        searchTask?.cancel()
        client.invalidate(.query)
        client.invalidate(.detail)
        pendingPage = nil
        perform(
            "apply",
            params: params,
            scope: "apply",
            sendBaseline: true,
            explicitBaseline: baseline,
            isApplyCommand: true,
            invalidatesReview: true,
            onWriteOutcome: { outcome in
                let unknown: Bool
                switch outcome {
                case .reply(let reply):
                    unknown = reply.success ? Self.verifiedApplyReceipt(reply.result, workspace: workspaceID, targetID: targetID, baseline: baseline) == nil
                        : reply.failure?.outcomeUnknown == true
                    if reply.success && !unknown { manager?.refreshAfterEditorWrite(lifecycle: lifecycle) }
                case .failure(let failure): unknown = failure.outcomeUnknown
                }
                if unknown { manager?.recordUnconfirmedWrite(id: writeID, operation: "host.saveEditor.applyChanges") }
            },
            onFailureReply: { [weak self] failure in
                guard let self else { return false }
                if failure.outcomeUnknown {
                    self.applyUnconfirmed()
                    return true
                }
                if failure.code == "save_target_changed" {
                    // Preserve the source and draft, but require a fresh target choice.
                    self.selectedTargetID = ""
                }
                return false
            },
            onFailed: { [weak self] in self?.readyGeneration = baseline },
            onFinished: { [weak self] in self?.applying = false }
        ) { [weak self] result in
            guard let self else { return }
            guard let receipt = Self.verifiedApplyReceipt(result, workspace: workspaceID, targetID: targetID, baseline: baseline) else {
                self.applyUnconfirmed()
                return
            }
            let continuous = Set((receipt.continuousDraftEntryIds ?? []).map { Data($0.utf8) })
            let retired = drafts.filter { !continuous.contains($0.key) }
            self.retiredDrafts.removeAll { retired[$0.id] != nil }
            self.retiredDrafts.append(contentsOf: retired.values.sorted { $0.id.lexicographicallyPrecedes($1.id) })
            self.textDrafts = drafts.filter { continuous.contains($0.key) }
            self.draftOwners = [:]
            self.failedDrafts = []
            self.activeEdits = []
            self.navigation = nil
            self.breadcrumbs = []
            self.clearPage()
            self.client.bind(workspaceID: workspaceID, baselineGeneration: receipt.baselineGeneration)
            self.receipt = receipt
            if let source = self.source, source.snapshotId == nil, source.id == receipt.target.id {
                self.sourceSHA256 = receipt.installedSHA256
            }
            self.applying = false
            self.review = TrainerSaveEditorReview(
                baselineGeneration: receipt.baselineGeneration,
                actions: [],
                count: 0,
                effectCount: 0,
                validationError: nil
            )
            self.dismissDetail()
            self.query()
        }
    }

    package func close() {
        quitAfterRequest = nil
        readQuestion = nil
        if confirmingClose { resolveClose(discard: false) }
        searchTask?.cancel()
        started = false
        pendingPage = nil
        applying = false
        readyGeneration = nil
        source = nil
        sourceSHA256 = ""
        selectedSourceID = ""
        selectedTargetID = ""
        domains = []
        selectedDomainID = nil
        search = ""
        clearPage()
        navigation = nil
        breadcrumbs = []
        textDrafts = [:]
        retiredDrafts = []
        draftOwners = [:]
        retainsDrafts = false
        review = .empty
        currentReviewID = nil
        failures = [:]
        activeEdits = []
        failedDrafts = []
        receipt = nil
        dismissDetail()
        recoveryInventoryObserver = nil
        recoveryInventoryLifecycle = nil
        recovery = TrainerSaveRecoveryDraft()
        client.retireAndClose()
    }

    private static func verifiedApplyReceipt(_ result: [String: Any]?, workspace: String,
                                            targetID: String, baseline: String?) -> TrainerSaveEditorReceipt? {
        guard let result,
              let receipt = TrainerStructuredSaveEditorClient.decode(TrainerSaveEditorReceipt.self, from: result),
              receipt.applied, receipt.verified, TrainerSaveRecoveryPlan.isDigest(receipt.installedSHA256),
              receipt.workspaceId.utf8.elementsEqual(workspace.utf8),
              receipt.target.id.utf8.elementsEqual(targetID.utf8),
              !receipt.baselineGeneration.isEmpty,
              baseline.map({ !receipt.baselineGeneration.utf8.elementsEqual($0.utf8) }) == true else { return nil }
        return receipt
    }

    private func applyUnconfirmed() {
        client.invalidateDocument()
        readyGeneration = nil
        applying = false
        failures["apply"] = TrainerTextToken(key: "host.save.error.applyUnconfirmed")
    }

    private func invalid(_ row: TrainerSaveEditorRow, token: TrainerTextToken = .init(key: "host.saveEditor.invalidValue")) {
        failedDrafts.insert(draftKey(row.id, row.baselineGeneration))
        failures[.entry(row.byteID)] = token
    }

    private func applyReview(_ result: [String: Any], scope: FailureScope, language: TrainerPresentationLanguage) -> Bool {
        guard let decoded = TrainerStructuredSaveEditorClient.decode(TrainerSaveEditorReview.self, from: result),
              let baselineGeneration, decoded.isComplete(for: baselineGeneration) else {
            currentReviewID = nil
            failures[scope] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
            return false
        }
        acceptReview(decoded, language: language)
        return true
    }

    private func acceptReview(_ decoded: TrainerSaveEditorReview, language: TrainerPresentationLanguage) {
        review = decoded
        currentReviewID = language == self.language ? UUID() : nil
        if hasCurrentReview { clearFailure("review") }
    }

    private func perform(
        _ suffix: String,
        params: [String: Any] = [:],
        scope: FailureScope,
        bindsWorkspace: Bool = true,
        explicitWorkspaceID: String? = nil,
        sendBaseline: Bool = false,
        explicitBaseline: String? = nil,
        timeout: TimeInterval = 30.0,
        lock: TrainerStructuredSaveEditorClient.LockKind = .workspace,
        lane: TrainerSaveEditorReplyCoordinator.Lane? = nil,
        isOpenCommand: Bool = false,
        isApplyCommand: Bool = false,
        invalidatesReview: Bool = false,
        onWriteOutcome: ((TrainerStructuredSaveEditorClient.WriteOutcome) -> Void)? = nil,
        onFailureReply: ((BackendFailure) -> Bool)? = nil,
        onUnconfirmed: @escaping () -> Void = {},
        onFailed: @escaping () -> Void = {},
        onFinished: @escaping () -> Void = {},
        receive: @escaping ([String: Any]) -> Void
    ) {
        clearFailure(scope)
        client.send(
            "save_editor_" + suffix,
            params: params,
            operation: "host.saveEditor.title",
            announceSuccess: false,
            timeout: timeout,
            requiresTrustedTarget: false,
            bindsWorkspace: bindsWorkspace,
            explicitWorkspaceID: explicitWorkspaceID,
            sendBaseline: sendBaseline,
            explicitBaseline: explicitBaseline,
            lock: lock,
            lane: lane,
            isOpenCommand: isOpenCommand,
            isApplyCommand: isApplyCommand,
            invalidatesReview: invalidatesReview,
            onExpired: { [weak self] in
                self?.failures["workspace"] = TrainerTextToken(key: "host.save.error.workspaceExpired")
                onFinished()
            },
            onWriteOutcome: onWriteOutcome,
            onReply: { [weak self] reply in
                guard let self else { return }
                if reply.success, let result = reply.result {
                    receive(result)
                } else if let failure = reply.failure {
                    if failure.outcomeUnknown && !failure.earlierAction { onUnconfirmed() }
                    if onFailureReply?(failure) == true {
                        return
                    }
                    if !failure.presentation.isEmpty {
                        self.failures[scope] = TrainerTextToken(
                            key: failure.presentation,
                            arguments: failure.presentationArguments
                        )
                    } else {
                        self.failures[scope] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                    }
                    onFailed()
                } else if isApplyCommand, reply.success {
                    self.applyUnconfirmed()
                } else {
                    onUnconfirmed()
                    self.failures[scope] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                    onFailed()
                }
            },
            onTransportFailure: { [weak self] transport in
                guard let self else { return }
                self.failures[scope] = transport.token
                if transport.outcomeUnknown { onUnconfirmed() }
                if isApplyCommand, transport.outcomeUnknown {
                    self.applyUnconfirmed()
                } else {
                    onFailed()
                }
            },
            onCompletion: { accepted in
                if accepted {
                    onFinished()
                }
            }
        )
    }
}
