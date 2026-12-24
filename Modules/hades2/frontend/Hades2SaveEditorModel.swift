import Foundation
import CoreFoundation
import Combine
import TrainerCore

@MainActor
final class Hades2SaveEditorModel: ObservableObject {
    static let pageSize = 100

    enum DocumentExit: Equatable {
        case close
        case read(String)
    }

    private(set) var closeRevision: UInt64 = 0
    @Published private(set) var pendingExit: DocumentExit? {
        didSet { if oldValue != pendingExit { closeRevision &+= 1 } }
    }
    private var closeDecision: ((Bool) -> Void)?
    private var quitAfterSave: AnyCancellable?

    private var hasUnsavedChanges: Bool {
        !pendingActions.isEmpty || !textDrafts.isEmpty || !typedDrafts.isEmpty
            || !membershipDrafts.isEmpty || !retiredDrafts.isEmpty
    }

    func requestClose(_ reason: TrainerToolCloseReason, decide: @escaping (Bool) -> Void) -> Bool {
        if reason == .application, pendingExit == .close {
            // Adopt an already visible independent prompt without closing
            // this document before the other tools have voted.
            closeDecision = decide
            return false
        }
        guard pendingExit == nil else {
            if reason == .application { decide(false) }
            return false
        }
        if busy {
            if reason == .application {
                // A stage in flight may add the first unsaved operation.
                // Decide after its reply, without freezing edits or the backend.
                quitAfterSave = client.$activeLocks.filter(\.isEmpty).first()
                    .receive(on: DispatchQueue.main).sink { [weak self] _ in
                        guard let self else { decide(true); return }
                        self.quitAfterSave = nil
                        if self.requestClose(.application, decide: decide) { decide(true) }
                    }
            }
            return false
        }
        if !hasUnsavedChanges { return true }
        closeDecision = decide
        pendingExit = .close
        return false
    }

    func requestReadCurrentSource() {
        requestRead(loadedSourceID)
    }

    func requestSourceChange(_ id: String) {
        guard id != loadedSourceID else { return }
        requestRead(id)
    }

    private func requestRead(_ id: String) {
        guard !busy, pendingExit == nil, sourceFiles.contains(where: { $0.id == id }) else { return }
        if hasUnsavedChanges { pendingExit = .read(id) }
        else { readSource(id) }
    }

    func keepEditing() {
        let decide = clearExitRequest()
        decide?(false)
    }

    @discardableResult
    private func clearExitRequest() -> ((Bool) -> Void)? {
        let decide = closeDecision
        pendingExit = nil
        closeDecision = nil
        return decide
    }

    /// Failed reads leave the old document and all edits intact until a
    /// replacement is actually decoded.
    func discardAndContinue() {
        guard let action = pendingExit, !busy else { return }
        let decide = clearExitRequest()
        switch action {
        case .close: decide?(true)
        case .read(let id): readSource(id)
        }
    }

    private func readSource(_ id: String) {
        guard let source = sourceFiles.first(where: { $0.id == id }) else { return }
        selectedSourceID = id
        openSelection(source)
    }

    var loadedSourceID: String {
        sourceRelativePath.isEmpty ? "" : sourceRootID + "/" + sourceRelativePath
    }

    @Published private(set) var profile = ""
    @Published private(set) var relativePath = ""
    @Published private(set) var sourceFiles: [Hades2SaveEditorFile] = []
    @Published private(set) var writeTargets: [Hades2SaveEditorFile] = []
    @Published private(set) var sourceIssues: [TrainerSaveSourceIssue] = []
    @Published private(set) var repairTargets: [Hades2SaveEditorFile] = []
    @Published private(set) var repairSourceID = ""
    @Published private(set) var repairTargetID = ""
    @Published private var preparedRepair: (plan: TrainerSaveRecoveryPlan, lifecycle: UUID, revision: UUID)?
    @Published private(set) var repairReceipt: TrainerSaveRecoveryReceipt?
    @Published private(set) var repairFailure: TrainerTextToken?
    private let repairState: TrainerSaveRecoveryState
    private var repairObserver: AnyCancellable?
    var repairPlan: TrainerSaveRecoveryPlan? {
        guard let preparedRepair, preparedRepair.revision == repairState.revision else { return nil }
        return preparedRepair.plan
    }
    var unconfirmedRepair: TrainerSaveRecoveryPlan? { repairState.unconfirmed }
    var repairUnconfirmed: Bool { unconfirmedRepair != nil }
    var canChooseRepair: Bool { !busy && repairState.available }
    @Published private(set) var selectedSourceID = ""
    @Published private(set) var selectedTargetID = "" {
        didSet { if oldValue != selectedTargetID { closeRevision &+= 1 } }
    }
    @Published private(set) var sourceRelativePath = ""
    @Published private(set) var sourceRootID = ""
    @Published private(set) var sourceSHA256 = ""
    @Published private(set) var hasWriteTarget = false
    let snapshotID: String?
    var workspaceID: String? { client.workspaceID }
    var baselineGeneration: String? { client.baselineGeneration }
    private var selectedTargetIdentity: [String: String]?
    @Published private(set) var availableDomains: [Hades2SaveEditorDomain] = []
    @Published private(set) var coverage: [Hades2SaveEditorCoverage] = []
    @Published var selectedDomain: Hades2SaveEditorDomain = .entities
    @Published private(set) var selectedScope = "all"
    @Published private(set) var entityResults: [Hades2SaveEditorEntity] = []
    @Published private var pendingQueryOffset: Int?
    var querying: Bool { pendingQueryOffset != nil }
    @Published private(set) var queryFailure: TrainerTextToken?
    @Published private(set) var detailFailure: TrainerTextToken?
    @Published var search = ""
    @Published private(set) var offset = 0
    @Published private(set) var total = 0
    @Published private(set) var items: [Hades2SaveEditorEntry] = []
    @Published private(set) var advancedPath: [Hades2SaveEditorPathComponent] = []
    @Published private(set) var discoveryFilter = "all"
    @Published private(set) var investigationFilter = "all"
    @Published private(set) var selectedInvestigationID: String?
    @Published private(set) var investigationDetail: Hades2SaveInvestigationDetail?
    @Published private(set) var investigationSourceStatus = "missing"
    @Published private(set) var pendingActions: [Hades2SaveEditorAction] = [] {
        didSet { if oldValue != pendingActions { closeRevision &+= 1 } }
    }
    @Published private(set) var pendingEffectCount = 0
    @Published private(set) var pendingPhysicalChangeCount = 0
    @Published private(set) var editRevision = 0
    private(set) var reconciledEntryIDs: Set<String>?
    @Published private(set) var operationFailures: [Hades2Command: TrainerTextToken] = [:]
    @Published private(set) var editFailures: [String: TrainerTextToken] = [:]
    @Published private(set) var textDrafts: [String: String] = [:] {
        didSet { if oldValue != textDrafts { closeRevision &+= 1 } }
    }
    private(set) var continuousDraftEntryIDs: Set<String> = []
    @Published private(set) var typedDrafts: [String: String] = [:] {
        didSet { if oldValue != typedDrafts { closeRevision &+= 1 } }
    }
    @Published private(set) var membershipDrafts: [String: Hades2SaveAdvancedMembershipDraft] = [:] {
        didSet { if oldValue != membershipDrafts { closeRevision &+= 1 } }
    }
    @Published private(set) var retiredDrafts: [Hades2SaveRetiredDraft] = [] {
        didSet { if oldValue != retiredDrafts { closeRevision &+= 1 } }
    }
    @Published private(set) var lastApplyReceipt: Hades2SaveEditorApplyReceipt?

    var pendingCount: Int { pendingActions.count }
    var busy: Bool { client.busy }
    var documentCurrent: Bool { client.documentCurrent }
    var canBrowse: Bool { documentCurrent && !client.hasWorkspaceLock }
    var canApply: Bool {
        documentCurrent && hasWriteTarget && !busy && !pendingActions.isEmpty && !recoveryUnresolved
    }
    var recoveryUnresolved: Bool { client.recoveryUnresolved }
    var recoveryPath: String? { client.recoveryPath }

    func ownsEntry(_ entry: Hades2SaveEditorEntry) -> Bool {
        owns(entry.baselineGeneration)
    }

    func canUseEntry(_ entry: Hades2SaveEditorEntry) -> Bool {
        !busy && ownsEntry(entry)
    }

    /// A pending stage/unstage owns one entry, not another field's native draft.
    /// Command admission and window closure still use the full busy lifetime.
    func canEditText(_ entry: Hades2SaveEditorEntry) -> Bool {
        client.canEditEntry(entry.id, baseline: entry.baselineGeneration)
    }

    private let client: TrainerStructuredSaveEditorClient
    private var clientObserver: AnyCancellable?
    private var language: TrainerPresentationLanguage = .zhCN
    private var knownDisplayNames: [String: String] = [:]
    private var lastRequestedSearch: String?
    private var scheduledSearch: DispatchWorkItem?
    private struct PageScope: Equatable {
        let workspaceID: String?
        let domain: Hades2SaveEditorDomain
        let scope: String
        let search: String
        let language: TrainerPresentationLanguage
        let path: [Hades2SaveEditorPathComponent]
        let stateFilter: String
    }
    private var acceptedPageScope: PageScope?
    private var currentPageScope: PageScope {
        let stateFilter: String
        switch selectedDomain {
        case .discover: stateFilter = discoveryFilter
        case .investigate: stateFilter = investigationFilter
        default: stateFilter = "all"
        }
        return PageScope(
            workspaceID: workspaceID,
            domain: selectedDomain, scope: selectedScope, search: search, language: language,
            path: selectedDomain == .advanced ? advancedPath : [], stateFilter: stateFilter
        )
    }
    private var canPage: Bool {
        canBrowse && !querying && acceptedPageScope == currentPageScope
    }
    var canPreviousPage: Bool { canPage && offset > 0 }
    var canNextPage: Bool { canPage && offset + Self.pageSize < total }

    convenience init(session: TrainerBackendSession, snapshotID: String? = nil) {
        self.init(session: session, snapshotID: snapshotID, repairState: TrainerSaveRecoveryState())
    }

    init(session: TrainerBackendSession, snapshotID: String?, repairState: TrainerSaveRecoveryState) {
        self.repairState = repairState
        client = TrainerStructuredSaveEditorClient(
            session: session,
            closeCommand: Hades2Command.saveEditorClose.rawValue,
            closeTimeout: Hades2Command.saveEditorClose.timeout
        )
        self.snapshotID = snapshotID
        clientObserver = client.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        repairObserver = repairState.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        client.onLifecycleExpired = { [weak self] in
            guard let self else { return }
            self.scheduledSearch?.cancel()
            self.scheduledSearch = nil
            self.pendingQueryOffset = nil
            self.operationFailures[.saveEditorOpen] = TrainerTextToken(key: "host.save.error.workspaceExpired")
            if self.preparedRepair != nil {
                self.preparedRepair = nil
                self.repairFailure = TrainerTextToken(key: "host.save.error.recoveryConfirmationRequired")
            }
        }
    }

    func open(language: TrainerPresentationLanguage) {
        self.language = language
        invalidateDetail()
        refreshFiles(openDefault: true)
    }

    func refreshFiles(openDefault: Bool = false) {
        perform(.saveEditorInventory(snapshotID: snapshotID), operation: "hades2.saveEditor.operation.open",
                announceSuccess: false, lane: .inventory) { [weak self] reply in
            guard let self, reply.success, let result = reply.result else { return }
            guard let sources = result["sources"] as? [[String: Any]],
                  let targets = result["targets"] as? [[String: Any]] else {
                self.operationFailures[.saveEditorInventory] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            let decodedSources = sources.compactMap(Hades2SaveEditorFile.init)
            let decodedTargets = targets.compactMap(Hades2SaveEditorFile.init)
            guard decodedSources.count == sources.count, decodedTargets.count == targets.count else {
                self.operationFailures[.saveEditorInventory] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            let issues = result["sourceIssues"] as? [[String: Any]] ?? []
            let damaged = result["recoveryTargets"] as? [[String: Any]] ?? []
            self.sourceFiles = decodedSources
            self.writeTargets = decodedTargets
            self.sourceIssues = issues.compactMap(TrainerSaveSourceIssue.init)
            self.repairTargets = damaged.compactMap(Hades2SaveEditorFile.init)
            self.operationFailures.removeValue(forKey: .saveEditorInventory)
            if openDefault, self.workspaceID == nil,
               let source = result["defaultSource"] as? [String: String],
               let selected = decodedSources.first(where: { $0.identity == source }) {
                self.selectedSourceID = selected.id
                let target = decodedTargets.first(where: { $0.identity == source })
                self.selectedTargetID = target?.id ?? ""
                self.selectedTargetIdentity = target?.identity
                self.openSelection(selected)
            }
        }
    }

    private var repairSelection: (Hades2SaveEditorFile, Hades2SaveEditorFile)? {
        guard let source = sourceFiles.first(where: { $0.id == repairSourceID }),
              let target = repairTargets.first(where: { $0.id == repairTargetID }),
              snapshotID != nil || source.id != target.id else { return nil }
        return (source, target)
    }

    var canPreviewRepair: Bool {
        canChooseRepair && repairSelection != nil && repairPlan == nil && !recoveryUnresolved
    }

    func beginRepair() {
        repairSourceID = ""
        repairTargetID = ""
        repairReceipt = nil
        resetRepairPlan()
    }

    func selectRepairSource(_ id: String) {
        guard canChooseRepair, repairSourceID != id else { return }
        repairSourceID = id
        resetRepairPlan()
    }

    func selectRepairTarget(_ id: String) {
        guard canChooseRepair, repairTargetID != id else { return }
        repairTargetID = id
        resetRepairPlan()
    }

    func resetRepairPlan() {
        guard !busy else { return }
        preparedRepair = nil
        repairFailure = nil
    }

    func acknowledgeRepairReview() {
        guard !busy, !recoveryUnresolved, repairUnconfirmed else { return }
        beginRepair()
        repairState.acknowledgeReview()
        refreshFiles()
    }

    func previewRepair() {
        guard canPreviewRepair, let (source, target) = repairSelection else { return }
        repairFailure = nil
        let lifecycle = client.backendLifecycleID
        let revision = repairState.revision
        sendRepair(
            .saveEditorPreviewRecovery(snapshotID: snapshotID, source: source.identity,
                                       target: target.identity, language: language.rawValue),
            onReply: { [weak self] reply in
                guard let self, self.repairState.revision == revision else { return }
                guard reply.success, let result = reply.result,
                      let plan = TrainerSaveRecoveryPlan(result, source: .init(rootID: source.rootID, relativePath: source.relativePath),
                                                         target: .init(rootID: target.rootID, relativePath: target.relativePath),
                                                         snapshotID: self.snapshotID) else {
                    self.showRepairFailure(reply.failure)
                    return
                }
                self.preparedRepair = (plan, lifecycle, revision)
            },
            onTransportFailure: { [weak self] failure in self?.repairFailure = failure.token }
        )
    }

    func confirmRepair() {
        guard canChooseRepair, !recoveryUnresolved, let plan = repairPlan, let preparedRepair else { return }
        // Forget the one-use confirmation before sending it, even on loss.
        resetRepairPlan()
        guard preparedRepair.lifecycle == client.backendLifecycleID,
              let confirmation = repairState.begin(plan, from: preparedRepair.revision) else {
            repairFailure = TrainerTextToken(key: "host.save.error.recoveryConfirmationRequired")
            return
        }
        sendRepair(
            .saveEditorConfirmRecovery(confirmationID: plan.confirmationID, language: language.rawValue),
            onReply: { [weak self, repairState] reply in
                if reply.success {
                    let receipt = reply.result.flatMap { TrainerSaveRecoveryReceipt($0, plan: plan) }
                    repairState.settle(confirmation, outcomeUnknown: receipt == nil)
                    self?.repairReceipt = receipt
                } else if let failure = reply.failure {
                    repairState.settle(confirmation, outcomeUnknown: failure.outcomeUnknown)
                    if !failure.outcomeUnknown { self?.showRepairFailure(failure) }
                }
            },
            onTransportFailure: { [weak self, repairState] failure in
                repairState.settle(confirmation, outcomeUnknown: failure.outcomeUnknown)
                if !failure.outcomeUnknown { self?.repairFailure = failure.token }
            },
            onCompletion: { [repairState] _ in
                // If the workspace stopped accepting callbacks before a reply
                // settled, the admitted write is not known to have failed.
                repairState.settle(confirmation, outcomeUnknown: true)
            }
        )
    }

    private func showRepairFailure(_ failure: BackendFailure?) {
        repairFailure = failure.map { TrainerTextToken(key: $0.presentation, arguments: $0.presentationArguments) }
            ?? TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
    }

    private func sendRepair(
        _ request: Hades2Request,
        onReply: @escaping (BackendReply) -> Void,
        onTransportFailure: @escaping (TrainerStructuredSaveEditorClient.TransportFailure) -> Void,
        onCompletion: ((Bool) -> Void)? = nil
    ) {
        client.send(
            request.command.rawValue, params: request.params, operation: "hades2.saveEditor.recovery.title",
            announceSuccess: false, timeout: request.command.timeout, bindsWorkspace: false, lock: .workspace,
            onReply: onReply, onTransportFailure: onTransportFailure, onCompletion: onCompletion
        )
    }

    private func openSelection(_ source: Hades2SaveEditorFile) {
        invalidateQuery()
        invalidateDetail()
        let previousWorkspace = client.workspaceID
        let previousGeneration = client.documentBackendGeneration
        perform(.saveEditorOpenSelection(snapshotID: snapshotID, source: source.identity, target: selectedTargetIdentity),
                operation: "hades2.saveEditor.operation.open") { [weak self] reply in
            guard let self else { return }
            guard reply.success, let result = reply.result else {
                self.restoreLoadedSourceSelection()
                return
            }
            guard self.applySummary(result) != nil else {
                if let abandoned = result["workspaceId"] as? String,
                   abandoned != previousWorkspace { self.client.releaseWorkspace(abandoned) }
                self.operationFailures[.saveEditorOpen] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                self.restoreLoadedSourceSelection()
                return
            }
            self.continuousDraftEntryIDs = []
            self.lastApplyReceipt = nil
            self.client.releasePreviousWorkspace(previousWorkspace, capturedGeneration: previousGeneration)
            self.pendingActions = []
            self.retiredDrafts = []
            self.operationFailures = [:]
            self.editFailures = [:]
            self.textDrafts = [:]
            self.typedDrafts = [:]
            self.membershipDrafts = [:]
            self.pendingEffectCount = 0
            self.pendingPhysicalChangeCount = 0
            self.items = []
            self.entityResults = []
            self.knownDisplayNames = [:]
            self.selectedDomain = .entities
            self.selectedScope = "all"
            self.query(offset: 0)
        }
    }

    /// Native tool windows close only when blocking document requests finish.
    /// Queries may still be in flight; invalidate their captured ownership and
    /// release this workspace without affecting any other editor.
    func close() {
        scheduledSearch?.cancel()
        scheduledSearch = nil
        invalidateQuery()
        invalidateDetail()
        client.retireAndClose()
        beginRepair()
        lastRequestedSearch = nil
        clearExitRequest()
        pendingActions = []
        pendingEffectCount = 0
        pendingPhysicalChangeCount = 0
        continuousDraftEntryIDs = []
        retiredDrafts = []
        operationFailures = [:]
        editFailures = [:]
        textDrafts = [:]
        typedDrafts = [:]
        membershipDrafts = [:]
    }

    private func restoreLoadedSourceSelection() {
        selectedSourceID = loadedSourceID
    }

    func selectTarget(_ identifier: String) {
        guard let file = writeTargets.first(where: { $0.id == identifier }), !busy else { return }
        if workspaceID == nil {
            selectedTargetID = identifier
            selectedTargetIdentity = file.identity
            return
        }
        invalidateDetail()
        perform(.saveEditorTarget(file.identity), operation: "hades2.saveEditor.operation.target",
                announceSuccess: false) { [weak self] reply in
            guard let self, reply.success, let result = reply.result else { return }
            let reselectingAfterConflict = self.selectedTargetID.isEmpty
            guard let retiredQuery = self.applySummary(result) else {
                self.operationFailures[.saveEditorTarget] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            self.lastApplyReceipt = nil
            self.operationFailures.removeValue(forKey: .saveEditorTarget)
            if reselectingAfterConflict {
                self.operationFailures.removeValue(forKey: .saveEditorApply)
            }
            if retiredQuery, let offset = self.pendingQueryOffset {
                self.query(offset: offset)
            }
        }
    }

    func setLanguage(_ language: TrainerPresentationLanguage) {
        guard self.language != language else { return }
        invalidateDetail()
        self.language = language
        guard !profile.isEmpty else { return }
        query(offset: offset)
        if !pendingActions.isEmpty { review() }
    }

    private func invalidateDetail() {
        client.invalidate(.detail)
        client.invalidate(.advancedDetail)
        selectedInvestigationID = nil
        investigationDetail = nil
        detailFailure = nil
    }

    private func invalidateQuery() {
        scheduledSearch?.cancel()
        scheduledSearch = nil
        client.invalidate(.query)
        pendingQueryOffset = nil
        queryFailure = nil
    }

    /// Text changes cancel superseded lookups immediately, then coalesce work.
    /// No source reload, draft replacement or Save authority transition occurs.
    func searchChanged() {
        // Return has already submitted this term. A later SwiftUI onChange
        // must not cancel its immediate query and re-delay the lookup.
        guard lastRequestedSearch != search else { return }
        guard !profile.isEmpty, workspaceID != nil else { return }
        invalidateQuery()
        pendingQueryOffset = 0
        let work = DispatchWorkItem { [weak self] in self?.query(offset: 0) }
        scheduledSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(280), execute: work)
    }

    func selectScope(_ scope: String) {
        guard ["all", "story", "growth", "resources", "records"].contains(scope),
              availableDomains.contains(.entities) else { return }
        selectedScope = scope
        selectedDomain = .entities
        invalidateDetail()
        advancedPath = []
        query(offset: 0)
    }

    func query(offset requestedOffset: Int = 0) {
        guard !profile.isEmpty, workspaceID != nil, let requestedBaseline = baselineGeneration else { return }
        scheduledSearch?.cancel()
        scheduledSearch = nil
        let scope = currentPageScope
        lastRequestedSearch = scope.search
        // Refresh may race the search debounce. Only the accepted query scope
        // can supply its old page offset; every changed scope starts at zero.
        let boundedOffset = acceptedPageScope == scope ? max(0, requestedOffset) : 0
        pendingQueryOffset = boundedOffset
        queryFailure = nil
        perform(
            .saveEditorQuery(
                domain: scope.domain.rawValue,
                scope: scope.scope,
                search: scope.search,
                offset: boundedOffset,
                limit: Self.pageSize,
                path: scope.path.map(\.jsonValue),
                language: scope.language.rawValue,
                stateFilter: scope.stateFilter
            ),
            operation: "hades2.saveEditor.operation.query",
            announceSuccess: false,
            occupy: false,
            presentFailure: false,
            lane: .query
        ) { [weak self] reply in
            guard let self, self.currentPageScope == scope,
                  self.baselineGeneration == requestedBaseline else { return }
            self.pendingQueryOffset = nil
            guard reply.success, let result = reply.result else {
                if let error = reply.failure {
                    self.queryFailure = TrainerTextToken(
                        key: error.presentation,
                        arguments: error.presentationArguments
                    )
                } else {
                    self.queryFailure = TrainerTextToken(
                        key: "hades2.saveEditor.error.invalidResponse"
                    )
                }
                return
            }
            guard let domain = result["domain"] as? String,
                  domain == scope.domain.rawValue,
                  result["baselineGeneration"] as? String == requestedBaseline,
                  let total = Hades2SaveEditorWire.intValue(result["total"]), total >= 0,
                  let offset = Hades2SaveEditorWire.intValue(result["offset"]), offset == boundedOffset
            else {
                self.queryFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            var decoded: [Hades2SaveEditorEntry] = []
            var entities: [Hades2SaveEditorEntity] = []
            if scope.domain == .entities {
                guard result["scope"] as? String == scope.scope,
                      let groups = result["entities"] as? [[String: Any]],
                      groups.count <= Self.pageSize else {
                    self.queryFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                    return
                }
                var identities = Set<String>()
                for group in groups {
                    guard let id = group["id"] as? String, !id.isEmpty,
                          let title = group["name"] as? String, !title.isEmpty,
                          let fields = group["items"] as? [[String: Any]],
                          !fields.isEmpty, identities.insert(id).inserted else {
                        self.queryFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                        return
                    }
                    let entries = fields.compactMap { Hades2SaveEditorWire.decodeEntry($0, baseline: requestedBaseline) }
                    guard entries.count == fields.count, entries.allSatisfy({
                        ($0.entityID ?? "entry:" + $0.id) == id
                    }) else {
                        self.queryFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                        return
                    }
                    decoded.append(contentsOf: entries)
                    entities.append(Hades2SaveEditorEntity(id: id, title: title, entries: entries))
                }
            } else {
                guard let rows = result["items"] as? [[String: Any]] else {
                    self.queryFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                    return
                }
                decoded = rows.compactMap { Hades2SaveEditorWire.decodeEntry($0, baseline: requestedBaseline) }
                guard decoded.count == rows.count else {
                    self.queryFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                    return
                }
                entities = Hades2SaveEditorEntityGrouping.entities(from: decoded)
            }
            if offset > 0, offset >= total {
                // A refresh can shorten the accepted result set. Re-read its
                // first page once instead of publishing an unreachable page.
                self.query(offset: 0)
                return
            }
            self.total = total
            self.offset = offset
            self.items = decoded
            self.entityResults = entities
            self.acceptedPageScope = scope
            self.investigationSourceStatus = result["sourceStatus"] as? String ?? "missing"
            if scope.domain == .investigate,
               let selected = decoded.first(where: { $0.rawID == self.selectedInvestigationID }) {
                self.inspect(selected)
            } else {
                self.invalidateDetail()
            }
            for entry in decoded {
                self.knownDisplayNames[entry.id] = entry.displayName
            }
            self.queryFailure = result["nativeEvidenceUnavailable"] as? Bool == true
                ? TrainerTextToken(key: "hades2.saveEditor.error.evidenceUnavailable")
                : nil
        }
    }

    func displayName(for change: Hades2SaveEditorChange) -> String {
        change.name ?? knownDisplayNames[change.entryID] ?? change.rawID
    }

    func submitSearch() {
        invalidateQuery()
        invalidateDetail()
        query(offset: 0)
    }

    func setDiscoveryFilter(_ value: String) {
        guard ["all", "observed", "absent", "editable", "readOnly", "ambiguous", "unsupported", "unknown"].contains(value) else { return }
        discoveryFilter = value
        query(offset: 0)
    }

    func setInvestigationFilter(_ value: String) {
        guard ["all", "recorded", "notRecorded", "ambiguous", "unknown"].contains(value) else { return }
        investigationFilter = value
        invalidateDetail()
        query(offset: 0)
    }

    func inspect(_ entry: Hades2SaveEditorEntry) {
        guard (selectedDomain == .entities || selectedDomain == .investigate
               || selectedDomain == .discover),
              entry.domain == "investigate", entry.baselineGeneration == baselineGeneration,
              let workspace = workspaceID else { return }
        let requestedLanguage = language
        let scene = entry.rawID
        selectedInvestigationID = scene
        investigationDetail = nil
        detailFailure = nil
        perform(
            .saveEditorDetail(entryID: entry.id, language: requestedLanguage.rawValue),
            operation: "hades2.saveEditor.operation.detail", announceSuccess: false,
            occupy: false, presentFailure: false, lane: .detail
        ) { [weak self] reply in
            guard let self,
                  self.workspaceID == workspace,
                  self.language == requestedLanguage,
                  self.selectedInvestigationID == scene else { return }
            guard reply.success, let result = reply.result else {
                self.detailFailure = reply.failure.map {
                    TrainerTextToken(key: $0.presentation, arguments: $0.presentationArguments)
                } ?? TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            guard result["baselineGeneration"] as? String == entry.baselineGeneration,
                  let detail = Hades2SaveInvestigationDetail(result),
                  detail.scene == scene else {
                self.detailFailure = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            self.investigationDetail = detail
            self.detailFailure = nil
        }
    }

    func selectDomain(_ domain: Hades2SaveEditorDomain) {
        guard availableDomains.contains(domain) else { return }
        if domain == .entities { selectScope("all"); return }
        selectedDomain = domain
        invalidateDetail()
        discoveryFilter = "all"
        investigationFilter = "all"
        search = ""
        advancedPath = []
        query(offset: 0)
    }

    func openDiscoveryEntry(_ entry: Hades2SaveEditorEntry) {
        guard selectedDomain == .discover else { return }
        invalidateDetail()
        discoveryFilter = "all"

        if entry.domain == Hades2SaveEditorDomain.advanced.rawValue {
            selectedDomain = .advanced
            advancedPath = Array(entry.path.dropLast())
            search = entry.rawID
            query(offset: 0)
            return
        }

        guard let domain = Hades2SaveEditorDomain(rawValue: entry.domain),
              domain != .discover else { return }
        selectedDomain = domain
        advancedPath = []
        search = entry.rawID
        if domain == .investigate {
            investigationFilter = "all"
        }
        query(offset: 0)
    }

    func enterAdvanced(_ entry: Hades2SaveEditorEntry) {
        guard selectedDomain == .advanced,
              entry.domain == Hades2SaveEditorDomain.advanced.rawValue,
              entry.childCount != nil,
              !entry.pathAmbiguous
        else { return }
        advancedPath = entry.path
        search = ""
        query(offset: 0)
    }

    func leaveAdvanced() {
        guard selectedDomain == .advanced, !advancedPath.isEmpty else { return }
        advancedPath.removeLast()
        search = ""
        query(offset: 0)
    }

    func nextPage() {
        guard canNextPage else { return }
        query(offset: offset + Self.pageSize)
    }

    func previousPage() {
        guard canPreviousPage else { return }
        query(offset: max(0, offset - Self.pageSize))
    }

    func parsedTextDraft(for entry: Hades2SaveEditorEntry, text: String) -> Any? {
        if entry.valueType == "string" { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if entry.valueType == "enum" { return entry.choices.contains(trimmed) ? trimmed : nil }
        guard !trimmed.isEmpty else { return nil }
        if entry.constraints?.integer == true || entry.valueType == "integer" {
            guard let value = Int(trimmed) else { return nil }
            if let minimum = entry.constraints?.minimum, Double(value) < minimum { return nil }
            if let maximum = entry.constraints?.maximum, Double(value) > maximum { return nil }
            return value
        }
        if entry.valueType == "number" {
            guard let value = TrainerJSONNumericInput.number(trimmed) else { return nil }
            if let minimum = entry.constraints?.minimum, value < minimum { return nil }
            if let maximum = entry.constraints?.maximum, value > maximum { return nil }
            return value
        }
        if entry.valueType == "boolean" {
            if trimmed == "true" { return true }
            if trimmed == "false" { return false }
            return nil
        }
        return entry.valueType == "string" ? trimmed : nil
    }

    /// Completing a Save field only stages a valid value in the open document.
    /// Invalid/busy drafts remain visible for correction; Apply stays explicit.
    func completeTextEdit(
        _ entry: Hades2SaveEditorEntry,
        text: String,
        changed: Bool = true,
        onRejected: ((TrainerTextToken) -> Void)? = nil
    ) -> String {
        guard changed, pendingExit == nil else { return text }
        guard owns(entry.baselineGeneration) else { return text }
        guard !busy else {
            let token = TrainerTextToken(key: "hades2.saveEditor.unavailableDraft")
            editFailures[entry.id] = token
            onRejected?(token)
            return text
        }
        guard entry.editable, !entry.mutationKinds.isEmpty,
              let value = parsedTextDraft(for: entry, text: text) else {
            let token = TrainerTextToken(key: "hades2.saveEditor.invalidDraft")
            editFailures[entry.id] = token
            onRejected?(token)
            return text
        }
        stage(entryID: entry.id, operation: entry.mutationKinds.contains("setEnum") ? "setEnum" : "set", value: value, baseline: entry.baselineGeneration)
        return text
    }

    func loadAdvancedValue(
        _ entry: Hades2SaveEditorEntry,
        language requestedLanguage: TrainerPresentationLanguage,
        completion: @escaping (Hades2SaveAdvancedDetail?, TrainerTextToken?) -> Void
    ) {
        guard entry.domain == "advanced", owns(entry.baselineGeneration), let workspace = workspaceID else { return }
        perform(.saveEditorDetail(entryID: entry.id, language: requestedLanguage.rawValue),
                operation: "hades2.saveEditor.operation.detail", announceSuccess: false,
                occupy: false, presentFailure: false, lane: .advancedDetail) { [weak self] reply in
            guard let self, self.workspaceID == workspace else { return }
            guard reply.success, let result = reply.result,
                  result["baselineGeneration"] as? String == entry.baselineGeneration,
                  let detail = Hades2SaveAdvancedDetail(result), detail.entryID == entry.id else {
                completion(nil, reply.failure.map {
                    TrainerTextToken(key: $0.presentation, arguments: $0.presentationArguments)
                } ?? TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse"))
                return
            }
            completion(detail, nil)
        }
    }

    func completeTypedEdit(
        _ entry: Hades2SaveEditorEntry,
        text: String,
        changed: Bool = true,
        onRejected: ((TrainerTextToken) -> Void)? = nil
    ) -> String {
        guard changed, pendingExit == nil else { return text }
        guard owns(entry.baselineGeneration) else { return text }
        typedDrafts[entry.id] = text
        guard !busy else {
            let token = TrainerTextToken(key: "hades2.saveEditor.unavailableDraft")
            editFailures[entry.id] = token
            onRejected?(token)
            return text
        }
        guard entry.editable, entry.mutationKinds.contains("set"),
              let value = Hades2SaveTypedValue(text: text) else {
            let token = TrainerTextToken(key: "hades2.saveEditor.invalidDraft")
            editFailures[entry.id] = token
            onRejected?(token)
            return text
        }
        stage(entryID: entry.id, operation: "set", value: value.object, baseline: entry.baselineGeneration)
        return value.json
    }

    func discardTypedDraft(_ entry: Hades2SaveEditorEntry) {
        guard owns(entry.baselineGeneration), typedDrafts.removeValue(forKey: entry.id) != nil else { return }
        editFailures.removeValue(forKey: entry.id)
    }

    func retainMembershipDraft(_ draft: Hades2SaveAdvancedMembershipDraft, for entryID: String, baseline: String) {
        guard owns(baseline) else { return }
        membershipDrafts[entryID] = draft == Hades2SaveAdvancedMembershipDraft() ? nil : draft
    }

    static func displayText(_ value: AnyHashable?) -> String {
        guard let value else { return "—" }
        if let number = value.base as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            let type = String(cString: number.objCType)
            return type == "f" || type == "d" ? TrainerJSONNumericInput.numberText(number.doubleValue) : number.stringValue
        }
        return String(describing: value.base)
    }

    func retainTextDraft(_ text: String, for entry: Hades2SaveEditorEntry) {
        guard owns(entry.baselineGeneration) else { return }
        let current = pendingActions.first(where: { $0.entryID == entry.id })?.after ?? entry.value
        textDrafts[entry.id] = text == Self.displayText(current) ? nil : text
    }

    func retainTypedDraft(_ text: String, for entry: Hades2SaveEditorEntry, observed: String?) {
        guard owns(entry.baselineGeneration) else { return }
        typedDrafts[entry.id] = text == observed ? nil : text
    }

    func retireDrafts(_ drafts: [String: String], baseline: String?) {
        guard let baseline else { return }
        for (entryID, text) in drafts.sorted(by: { $0.key < $1.key }) {
            let id = baseline + ":" + entryID
            guard !retiredDrafts.contains(where: { $0.id.hasPrefix(id + ":") && $0.text == text }) else { continue }
            retiredDrafts.append(Hades2SaveRetiredDraft(id: id + ":" + String(retiredDrafts.count),
                name: knownDisplayNames[entryID] ?? entryID, text: text))
        }
    }

    private func reconcileEdits(_ entryIDs: Set<String>?, preservingTypedDrafts: Bool = false) {
        if let entryIDs {
            for entryID in entryIDs {
                textDrafts.removeValue(forKey: entryID)
                if !preservingTypedDrafts {
                    typedDrafts.removeValue(forKey: entryID)
                }
            }
        } else {
            textDrafts = [:]
            typedDrafts = [:]
            membershipDrafts = [:]
        }
        reconciledEntryIDs = entryIDs
        editRevision += 1
    }

    private func owns(_ baseline: String?) -> Bool {
        client.owns(baseline: baseline)
    }

    func stage(entryID: String, operation: String, value: Any?, baseline: String) {
        guard owns(baseline), !busy else { return }
        lastApplyReceipt = nil
        let requestedLanguage = language
        let workspace = workspaceID
        let stagedValue: Any?
        if entryID.hasPrefix("advanced:") || entryID.hasPrefix("save-container:"),
           let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           number.doubleValue == 0, number.doubleValue.sign == .minus {
            stagedValue = Hades2SaveTypedValue(["luaType": "number", "value": number])!.object
        } else { stagedValue = value }
        perform(
            .saveEditorStage(
                entryID: entryID,
                operation: operation,
                value: stagedValue,
                language: requestedLanguage.rawValue
            ),
            operation: "hades2.saveEditor.operation.stage",
            announceSuccess: false,
            presentFailure: false
        ) { [weak self] reply in
            guard let self, self.workspaceID == workspace else { return }
            var acknowledged = false
            // Inline controls still restore their acknowledged projection on
            // refusal; the structure editor retains its explicit typed input
            // so reopening can correct a backend-only codec/conflict error.
            defer { self.reconcileEdits([entryID], preservingTypedDrafts: !acknowledged) }
            guard reply.success, let result = reply.result else {
                self.editFailures[entryID] = reply.failure.map {
                    TrainerTextToken(key: $0.presentation, arguments: $0.presentationArguments)
                } ?? TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            guard self.applyReview(result) else {
                self.editFailures[entryID] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            self.editFailures.removeValue(forKey: entryID)
            acknowledged = true
            if self.language != requestedLanguage { self.review() }
        }
    }

    func unstage(entryID: String, baseline: String) {
        guard owns(baseline), !busy else { return }
        let requestedLanguage = language
        let workspace = workspaceID
        perform(
            .saveEditorUnstage(entryID: entryID, language: requestedLanguage.rawValue),
            operation: "hades2.saveEditor.operation.unstage",
            announceSuccess: false,
            presentFailure: false
        ) { [weak self] reply in
            guard let self, self.workspaceID == workspace else { return }
            guard reply.success, let result = reply.result else {
                self.editFailures[entryID] = reply.failure.map {
                    TrainerTextToken(key: $0.presentation, arguments: $0.presentationArguments)
                } ?? TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            guard self.applyReview(result) else {
                self.editFailures[entryID] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            self.editFailures.removeValue(forKey: entryID)
            self.reconcileEdits([entryID])
            if self.language != requestedLanguage { self.review() }
        }
    }

    func review() {
        let requestedLanguage = language
        let workspace = workspaceID
        perform(
            .saveEditorReview(language: requestedLanguage.rawValue),
            operation: "hades2.saveEditor.operation.review",
            announceSuccess: false,
            occupy: false, lane: .review
        ) { [weak self] reply in
            guard let self,
                  self.workspaceID == workspace,
                  self.language == requestedLanguage,
                  reply.success, let result = reply.result else { return }
            guard self.applyReview(result) else {
                self.operationFailures[.saveEditorReview] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            self.operationFailures.removeValue(forKey: .saveEditorReview)
        }
    }

    func cancel(baseline: String?) {
        guard owns(baseline), !busy else { return }
        let requestedLanguage = language
        let workspace = workspaceID
        perform(
            .saveEditorCancel(language: requestedLanguage.rawValue),
            operation: "hades2.saveEditor.operation.cancel",
            announceSuccess: false
        ) { [weak self] reply in
            guard let self, self.workspaceID == workspace,
                  reply.success, let result = reply.result else { return }
            guard self.applyReview(result) else {
                self.operationFailures[.saveEditorCancel] = TrainerTextToken(key: "hades2.saveEditor.error.invalidResponse")
                return
            }
            self.editFailures = [:]
            self.reconcileEdits(nil)
            self.operationFailures.removeValue(forKey: .saveEditorCancel)
        }
    }

    func apply(baseline: String?) {
        guard owns(baseline), canApply else { return }
        let appliedOffset = offset
        let source = sourceRootID + "/" + sourceRelativePath
        let target = selectedTargetID
        let workspace = workspaceID
        lastApplyReceipt = nil
        perform(
            .saveEditorApply,
            operation: "hades2.saveEditor.operation.apply",
            draftEntryIDs: Array(Set(textDrafts.keys).union(typedDrafts.keys).union(membershipDrafts.keys))
        ) { [weak self] reply in
            guard let self, self.workspaceID == workspace else { return }
            if reply.failure?.code == "save_target_changed", self.selectedTargetID == target {
                // Keep the fixed source and staged edits, but require the user
                // to reselect a verified write target before retrying.
                self.selectedTargetID = ""
                self.selectedTargetIdentity = nil
                self.hasWriteTarget = false
            }
            guard reply.success, let result = reply.result else { return }
            guard let receipt = Hades2SaveEditorWire.decodeApplyReceipt(
                result,
                source: source,
                target: target
            ) else {
                self.applyUnconfirmed()
                return
            }
            guard let nextBaseline = result["baselineGeneration"] as? String,
                  !nextBaseline.isEmpty, nextBaseline != baseline,
                  let continuousIDs = result["continuousDraftEntryIds"] as? [String] else {
                self.applyUnconfirmed()
                return
            }
            self.invalidateQuery()
            self.invalidateDetail()
            let continuous = Set(continuousIDs)
            self.continuousDraftEntryIDs = continuous
            self.retireDrafts(self.textDrafts.filter { !continuous.contains($0.key) }, baseline: baseline)
            self.retireDrafts(self.typedDrafts.filter { !continuous.contains($0.key) }, baseline: baseline)
            self.retireDrafts(self.membershipDrafts.filter { !continuous.contains($0.key) }
                .mapValues { $0.keyType + ": " + $0.key + "\n" + $0.value }, baseline: baseline)
            self.textDrafts = self.textDrafts.filter { continuous.contains($0.key) }
            self.typedDrafts = self.typedDrafts.filter { continuous.contains($0.key) }
            self.membershipDrafts = self.membershipDrafts.filter { continuous.contains($0.key) }
            self.client.bind(workspaceID: workspace!, baselineGeneration: nextBaseline)
            self.items = []
            self.entityResults = []
            self.pendingActions = []
            self.pendingEffectCount = 0
            self.pendingPhysicalChangeCount = 0
            self.editFailures = self.editFailures.filter { continuous.contains($0.key) }
            self.lastApplyReceipt = receipt
            if self.snapshotID == nil, source == target { self.sourceSHA256 = receipt.installedSHA256 }
            self.operationFailures.removeValue(forKey: .saveEditorApply)
            self.query(offset: appliedOffset)
        }
    }

    private func applyUnconfirmed() {
        client.invalidateDocument()
        operationFailures[.saveEditorApply] = TrainerTextToken(key: "host.save.error.applyUnconfirmed")
    }

    /// Nil means invalid; an accepted summary reports whether it retired an issued query.
    private func applySummary(_ result: [String: Any]) -> Bool? {
        guard let summary = Hades2SaveEditorWire.decodeSummary(result, snapshotID: snapshotID) else { return nil }
        let retiredQuery = client.bind(workspaceID: summary.workspaceID, baselineGeneration: summary.baselineGeneration)
        selectedTargetID = summary.targetID
        selectedTargetIdentity = summary.targetIdentity
        hasWriteTarget = summary.hasWriteTarget
        client.updateRecovery(unresolved: summary.recoveryUnresolved, path: summary.recoveryPath)
        sourceRootID = summary.sourceRootID
        sourceRelativePath = summary.sourceRelativePath
        sourceSHA256 = summary.sourceSHA256
        profile = summary.profile
        relativePath = summary.relativePath
        availableDomains = summary.availableDomains
        coverage = summary.coverage
        return retiredQuery
    }

    private func applyReview(_ result: [String: Any]) -> Bool {
        guard let review = Hades2SaveEditorWire.decodeReview(result, baselineGeneration: baselineGeneration) else { return false }
        pendingActions = review.actions
        pendingEffectCount = review.effectCount
        pendingPhysicalChangeCount = review.physicalChangeCount
        return true
    }

    private func perform(
        _ request: Hades2Request,
        operation: String,
        announceSuccess: Bool = true,
        occupy: Bool = true,
        presentFailure: Bool = true,
        draftEntryIDs: [String]? = nil,
        lane: TrainerSaveEditorReplyCoordinator.Lane? = nil,
        reply: @escaping (BackendReply) -> Void
    ) {
        let ownsWorkspace = request.command != .saveEditorOpen && request.command != .saveEditorInventory
        let requestWorkspaceID = ownsWorkspace ? workspaceID : nil
        let lock: TrainerStructuredSaveEditorClient.LockKind
        if !occupy {
            lock = .none
        } else {
            switch request {
            case .saveEditorStage(let entryID, _, _, _), .saveEditorUnstage(let entryID, _):
                lock = .entry(entryID)
            default:
                // Reads, target changes, Apply and whole-batch cancellation can
                // replace a draft's authority. They keep every input disabled.
                lock = .workspace
            }
        }
        client.send(
            request.command.rawValue,
            params: request.params,
            operation: operation,
            announceSuccess: announceSuccess,
            timeout: request.command.timeout,
            requiresTrustedTarget: request.command.requiresTrustedTarget(connected: true),
            bindsWorkspace: ownsWorkspace,
            explicitWorkspaceID: requestWorkspaceID,
            sendBaseline: ownsWorkspace,
            draftEntryIDs: draftEntryIDs,
            lock: lock,
            lane: request.command == .saveEditorInventory ? .inventory : lane,
            isOpenCommand: request.command == .saveEditorOpen,
            isApplyCommand: request.command == .saveEditorApply,
            invalidatesReview: [.saveEditorTarget, .saveEditorStage, .saveEditorUnstage, .saveEditorCancel, .saveEditorApply].contains(request.command),
            onExpired: { [weak self] in
                self?.operationFailures[.saveEditorOpen] = TrainerTextToken(key: "host.save.error.workspaceExpired")
                self?.pendingQueryOffset = nil
            },
            onReply: { [weak self] backendReply in
                guard let self else { return }
                if presentFailure, (!ownsWorkspace || self.workspaceID == requestWorkspaceID),
                   !backendReply.success,
                   let backendFailure = backendReply.failure {
                    self.operationFailures[request.command] = TrainerTextToken(
                        key: backendFailure.presentation,
                        arguments: backendFailure.presentationArguments
                    )
                }
                reply(backendReply)
            },
            onTransportFailure: { [weak self] transport in
                guard let self else { return }
                if request.command == .saveEditorQuery {
                    self.queryFailure = transport.token
                    self.pendingQueryOffset = nil
                } else {
                    self.operationFailures[request.command] = transport.token
                    if request.command == .saveEditorOpen { self.restoreLoadedSourceSelection() }
                }
            }
        )
    }
}
