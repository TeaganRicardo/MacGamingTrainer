import Foundation
import CoreFoundation
import Combine
import TrainerCore

enum Hades2SaveEditorDomain: String, CaseIterable, Identifiable {
    case entities
    case overview
    case discover
    case resources
    case playerStats
    case progression
    case quests
    case arcana
    case investigate
    case dialogue
    case flags
    case relationships
    case weapons
    case advanced

    var id: String { rawValue }
}

enum Hades2SaveEditorPathComponent: Hashable {
    case string(String)
    case integer(Int)
    case number(Double)
    case boolean(Bool)
    case typed(Hades2SaveTypedValue)
    case saveContainer(String)

    init?(_ value: Any) {
        if let text = value as? String {
            self = .string(text)
            return
        }
        if let object = value as? [String: Any], object["saveContainer"] != nil {
            guard object.count == 1, let name = object["saveContainer"] as? String,
                  ["header", "payload", "main"].contains(name) else { return nil }
            self = .saveContainer(name)
            return
        }
        if let object = value as? [String: Any],
           let typed = Hades2SaveTypedValue(object),
           typed.kind == "string" || (typed.kind == "number" && object["encoding"] as? String == "nonfinite"
               && ["inf", "-inf"].contains(object["value"] as? String ?? "")) {
            self = .typed(typed)
            return
        }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            self = .boolean(number.boolValue)
        } else if let integer = value as? Int {
            self = .integer(integer)
        } else {
            let scalar = number.doubleValue
            guard scalar.isFinite else { return nil }
            if scalar.rounded() == scalar, scalar >= Double(Int.min),
               scalar < Double(Int.max) {
                self = .integer(Int(scalar))
            } else {
                self = .number(scalar)
            }
        }
    }

    var jsonValue: Any {
        switch self {
        case .string(let value): return value
        case .integer(let value): return value
        case .number(let value): return value
        case .boolean(let value): return value
        case .typed(let value): return value.object
        case .saveContainer(let name): return ["saveContainer": name]
        }
    }
}

struct Hades2SaveEditorConstraints: Equatable {
    let minimum: Double?
    let maximum: Double?
    let integer: Bool
}

struct Hades2SaveEditorCoverage: Identifiable, Equatable {
    let id: String
    let discoverability: String
    let understanding: String
    let write: String
    let reasonCode: String
}

struct Hades2SaveEditorChange: Identifiable, Equatable {
    let entryID: String
    let domain: String
    let rawID: String
    let operation: String
    let name: String?
    let before: AnyHashable?
    let after: AnyHashable?
    let beforeDisplay: String?
    let afterDisplay: String?

    var id: String { entryID }
}

struct Hades2SaveEditorAction: Identifiable, Equatable {
    let entryID: String
    let entityID: String
    let entityName: String
    let domain: String
    let rawID: String
    let name: String
    let englishName: String
    let operation: String
    let before: AnyHashable?
    let after: AnyHashable?
    let valueType: String
    let mutationKinds: [String]
    let constraints: Hades2SaveEditorConstraints?
    let choices: [String]
    let choiceNames: [String: String]
    let effects: [Hades2SaveEditorChange]
    var choiceDescriptions: [String: [String: Hades2OfficialDescription]] = [:]
    var baselineGeneration = ""
    var typedBefore: Hades2SaveTypedValue? = nil
    var typedAfter: Hades2SaveTypedValue? = nil
    var beforePresent = true
    var afterPresent = true
    var hostName: String? = nil
    var content: [String] = []

    var id: String { entryID }

    var editorEntry: Hades2SaveEditorEntry {
        Hades2SaveEditorEntry(
            id: entryID,
            domain: domain,
            rawID: rawID,
            path: [],
            displayName: name,
            englishName: englishName,
            value: before,
            valueType: valueType,
            editable: true,
            mutationKinds: mutationKinds,
            group: nil,
            entityID: entityID,
            entityName: entityName,
            choices: choices,
            choiceNames: choiceNames,
            constraints: constraints,
            childCount: nil,
            pathAmbiguous: false,
            investigationStatus: nil,
            investigationSnippet: nil,
            investigationSourceStatus: nil,
            investigationReason: nil,
            discoveryState: nil,
            discoveryReasonCode: nil,
            discoveryReason: nil,
            typedValue: typedAfter ?? typedBefore,
            baselineGeneration: baselineGeneration,
            choiceDescriptions: choiceDescriptions
        )
    }
}

struct Hades2SaveEditorApplyReceipt: Equatable {
    let source: String
    let target: String
    let hot: Bool
    let runtimeReloaded: Bool
    let previousSnapshotID: String
    let installedSHA256: String
    let fileCount: Int
    var maintenanceWarning: String? = nil
    var namingWarning: String? = nil
}

struct Hades2SaveEditorEntry: Identifiable, Equatable {
    let id: String
    let domain: String
    let rawID: String
    let path: [Hades2SaveEditorPathComponent]
    let displayName: String
    let englishName: String
    let value: AnyHashable?
    let valueType: String
    let editable: Bool
    let mutationKinds: [String]
    let group: String?
    let entityID: String?
    let entityName: String?
    let choices: [String]
    let choiceNames: [String: String]
    let constraints: Hades2SaveEditorConstraints?
    let childCount: Int?
    let pathAmbiguous: Bool
    let investigationStatus: String?
    let investigationSnippet: String?
    let investigationSourceStatus: String?
    let investigationReason: String?
    let discoveryState: String?
    let discoveryReasonCode: String?
    let discoveryReason: String?
    var typedValue: Hades2SaveTypedValue? = nil
    var warning: String? = nil
    var content: [String] = []
    var hostID: String? = nil
    var hostName: String? = nil
    var baselineGeneration = ""
    var choiceDescriptions: [String: [String: Hades2OfficialDescription]] = [:]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.baselineGeneration == rhs.baselineGeneration
            && lhs.domain == rhs.domain
            && lhs.rawID == rhs.rawID
            && lhs.path == rhs.path
            && lhs.displayName == rhs.displayName
            && lhs.englishName == rhs.englishName
            && lhs.content == rhs.content
            && lhs.hostID == rhs.hostID
            && lhs.hostName == rhs.hostName
            && lhs.value == rhs.value
            && lhs.valueType == rhs.valueType
            && lhs.editable == rhs.editable
            && lhs.mutationKinds == rhs.mutationKinds
            && lhs.group == rhs.group
            && lhs.entityID == rhs.entityID
            && lhs.entityName == rhs.entityName
            && lhs.choices == rhs.choices
            && lhs.choiceNames == rhs.choiceNames
            && lhs.choiceDescriptions == rhs.choiceDescriptions
            && lhs.constraints == rhs.constraints
            && lhs.childCount == rhs.childCount
            && lhs.pathAmbiguous == rhs.pathAmbiguous
            && lhs.investigationStatus == rhs.investigationStatus
            && lhs.investigationSnippet == rhs.investigationSnippet
            && lhs.investigationSourceStatus == rhs.investigationSourceStatus
            && lhs.investigationReason == rhs.investigationReason
            && lhs.discoveryState == rhs.discoveryState
            && lhs.discoveryReasonCode == rhs.discoveryReasonCode
            && lhs.discoveryReason == rhs.discoveryReason
            && lhs.typedValue == rhs.typedValue
            && lhs.warning == rhs.warning
    }
}

struct Hades2NarrativeCondition: Identifiable {
    let id = UUID()
    let kind: String
    let label: String
    let evidence: String
    let observation: String?
    let children: [Hades2NarrativeCondition]

    init?(_ raw: [String: Any]) {
        guard let kind = raw["kind"] as? String,
              let label = raw["text"] as? String,
              let evidence = raw["evidence"] as? String,
              let nested = raw["children"] as? [[String: Any]] else { return nil }
        var parsed: [Hades2NarrativeCondition] = []
        for child in nested {
            guard let item = Hades2NarrativeCondition(child) else { return nil }
            parsed.append(item)
        }
        self.kind = kind
        self.label = label
        self.evidence = evidence
        observation = raw["observation"] as? String
        children = parsed
    }
}

struct Hades2NarrativeRequirements: Identifiable {
    let id = UUID()
    let line: Int
    let tree: Hades2NarrativeCondition

    init?(_ raw: [String: Any]) {
        guard let line = Hades2SaveInvestigationDetail.number(raw["line"]),
              let source = raw["tree"] as? [String: Any],
              let tree = Hades2NarrativeCondition(source) else { return nil }
        self.line = line
        self.tree = tree
    }
}

struct Hades2NarrativeSource: Identifiable {
    let id: String
    let file: String
    let line: Int
    let partner: Bool
    let requirements: [Hades2NarrativeRequirements]

    init?(_ raw: [String: Any]) {
        guard let file = raw["file"] as? String,
              let line = Hades2SaveInvestigationDetail.number(raw["line"]),
              let partner = raw["partner"] as? Bool,
              let requirements = raw["requirements"] as? [[String: Any]] else { return nil }
        var parsed: [Hades2NarrativeRequirements] = []
        for req in requirements {
            guard let item = Hades2NarrativeRequirements(req) else { return nil }
            parsed.append(item)
        }
        self.file = file
        self.line = line
        self.partner = partner
        self.requirements = parsed
        id = "\(file):\(line)"
    }
}

struct Hades2NarrativeLine: Identifiable {
    let id = UUID()
    let cueID: String
    let english: [String]
    let chinese: [String]
    let speaker: String
    let events: [String]

    init?(_ raw: [String: Any]) {
        guard let cueID = raw["cueId"] as? String,
              let english = raw["en"] as? [String],
              let chinese = raw["zhCN"] as? [String],
              let speaker = raw["speaker"] as? String,
              let events = raw["events"] as? [String] else { return nil }
        self.cueID = cueID
        self.english = english
        self.chinese = chinese
        self.speaker = speaker
        self.events = events
    }
}

struct Hades2SaveInvestigationDetail {
    let scene: String
    let status: String
    let sourceStatus: String
    let reason: String
    let blockReasonCode: String?
    let canStage: Bool
    let stageID: String
    let definitions: [Hades2NarrativeSource]
    let lines: [Hades2NarrativeLine]
    let sourceResolution: String
    let futureEligibility: String

    static func number(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value.intValue
    }

    init?(_ raw: [String: Any]) {
        guard let scene = raw["scene"] as? String,
              let status = raw["status"] as? String,
              let sourceStatus = raw["sourceStatus"] as? String,
              let reason = raw["reason"] as? String,
              let canStage = raw["canStage"] as? Bool,
              let stageID = raw["stageID"] as? String,
              let sourceResolution = raw["sourceResolution"] as? String,
              let futureEligibility = raw["futureEligibility"] as? String,
              let sources = raw["definitions"] as? [[String: Any]],
              let cueLines = raw["lines"] as? [[String: Any]] else { return nil }
        var parsedSources: [Hades2NarrativeSource] = []
        var parsedLines: [Hades2NarrativeLine] = []
        for source in sources {
            guard let item = Hades2NarrativeSource(source) else { return nil }
            parsedSources.append(item)
        }
        for line in cueLines {
            guard let item = Hades2NarrativeLine(line) else { return nil }
            parsedLines.append(item)
        }
        self.scene = scene
        self.status = status
        self.sourceStatus = sourceStatus
        self.reason = reason
        blockReasonCode = raw["blockReasonCode"] as? String
        self.canStage = canStage
        self.stageID = stageID
        self.sourceResolution = sourceResolution
        self.futureEligibility = futureEligibility
        definitions = parsedSources
        lines = parsedLines
    }
}

struct Hades2SaveEditorFile: Identifiable, Equatable {
    let rootID: String
    let relativePath: String
    let profile: String
    let variant: String
    var id: String { rootID + "/" + relativePath }
    var identity: [String: String] { ["rootId": rootID, "relativePath": relativePath] }

    init?(_ row: [String: Any]) {
        guard let rootID = row["rootId"] as? String, !rootID.isEmpty,
              let relativePath = row["relativePath"] as? String, !relativePath.isEmpty,
              let profile = row["profile"] as? String,
              let variant = row["variant"] as? String else { return nil }
        self.rootID = rootID
        self.relativePath = relativePath
        self.profile = profile
        self.variant = variant
    }
}

struct Hades2SaveRetiredDraft: Identifiable, Equatable {
    let id: String
    let name: String
    let text: String
}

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
                  let total = Self.intValue(result["total"]), total >= 0,
                  let offset = Self.intValue(result["offset"]), offset == boundedOffset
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
                    let entries = fields.compactMap { Self.decodeEntry($0, baseline: requestedBaseline) }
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
                decoded = rows.compactMap { Self.decodeEntry($0, baseline: requestedBaseline) }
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
            guard let receipt = self.decodeApplyReceipt(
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

    private func decodeApplyReceipt(
        _ result: [String: Any],
        source: String,
        target: String
    ) -> Hades2SaveEditorApplyReceipt? {
        guard result["applied"] as? Bool == true,
              let verified = result["verified"] as? NSNumber,
              CFGetTypeID(verified) == CFBooleanGetTypeID(), verified.boolValue,
              let hot = result["hot"] as? Bool,
              let runtimeReloaded = result["runtimeReloaded"] as? Bool,
              let previousSnapshotID = result["previousSnapshotId"] as? String,
              !previousSnapshotID.isEmpty,
              let installedSHA256 = result["installedSHA256"] as? String,
              TrainerSaveRecoveryPlan.isDigest(installedSHA256),
              let fileCount = Self.intValue(result["fileCount"]),
              fileCount > 0,
              let relativePath = result["relativePath"] as? String,
              !relativePath.isEmpty,
              relativePath == target.split(separator: "/", maxSplits: 1).last.map(String.init)
        else { return nil }
        return Hades2SaveEditorApplyReceipt(
            source: source,
            target: target,
            hot: hot,
            runtimeReloaded: runtimeReloaded,
            previousSnapshotID: previousSnapshotID,
            installedSHA256: installedSHA256,
            fileCount: fileCount,
            maintenanceWarning: result["maintenanceWarning"] as? String,
            namingWarning: result["namingWarning"] as? String
        )
    }

    /// Nil means invalid; an accepted summary reports whether it retired an issued query.
    private func applySummary(_ result: [String: Any]) -> Bool? {
        guard let profile = result["profile"] as? String,
              let relativePath = result["relativePath"] as? String,
              let rawDomains = result["domains"] as? [String],
              let identifier = result["workspaceId"] as? String, !identifier.isEmpty,
              let baseline = result["baselineGeneration"] as? String, !baseline.isEmpty,
              let source = result["source"] as? [String: String],
              let sourceRoot = source["rootId"], let sourcePath = source["relativePath"],
              source["kind"] == (snapshotID == nil ? "currentFile" : "managedBackup"),
              source["snapshotId"] == snapshotID,
              let sourceSHA256 = result["sourceSHA256"] as? String,
              sourceSHA256.count == 64,
              sourceSHA256.allSatisfy({ "0123456789abcdef".contains($0) })
        else { return nil }
        let targetID: String
        let targetSelected: Bool
        if let target = result["target"] as? [String: String],
           let root = target["rootId"], let path = target["relativePath"] {
            targetID = root + "/" + path
            targetSelected = true
        } else if result["target"] is NSNull {
            targetID = ""
            targetSelected = false
        } else { return nil }

        var decodedCoverage: [Hades2SaveEditorCoverage] = []
        if let rawCoverage = result["coverage"] as? [[String: Any]] {
            for row in rawCoverage {
                guard let id = row["id"] as? String,
                      let discoverability = row["discoverability"] as? String,
                      let understanding = row["understanding"] as? String,
                      let write = row["write"] as? String,
                      let reasonCode = row["reasonCode"] as? String
                else { return nil }
                decodedCoverage.append(
                    Hades2SaveEditorCoverage(
                        id: id,
                        discoverability: discoverability,
                        understanding: understanding,
                        write: write,
                        reasonCode: reasonCode
                    )
                )
            }
        }
        let retiredQuery = client.bind(workspaceID: identifier, baselineGeneration: baseline)
        selectedTargetID = targetID
        selectedTargetIdentity = result["target"] as? [String: String]
        hasWriteTarget = targetSelected
        client.updateRecovery(
            unresolved: result["recoveryUnresolved"] as? Bool ?? false,
            path: result["recoveryPath"] as? String ?? (result["recoveryPaths"] as? [String])?.first
        )
        sourceRootID = sourceRoot
        sourceRelativePath = sourcePath
        self.sourceSHA256 = sourceSHA256
        self.profile = profile
        self.relativePath = relativePath
        availableDomains = rawDomains.compactMap(Hades2SaveEditorDomain.init(rawValue:))
        coverage = decodedCoverage
        return retiredQuery
    }

    private func applyReview(_ result: [String: Any]) -> Bool {
        guard result["baselineGeneration"] as? String == baselineGeneration,
              let count = Self.intValue(result["count"]),
              let rows = result["changes"] as? [[String: Any]],
              let actionCount = Self.intValue(result["actionCount"]),
              let effectCount = Self.intValue(result["effectCount"]),
              let physicalChangeCount = Self.intValue(result["physicalChangeCount"]),
              let rawActions = result["actions"] as? [[String: Any]],
              count == rows.count,
              physicalChangeCount == rows.count,
              physicalChangeCount == actionCount + effectCount,
              actionCount == rawActions.count
        else { return false }

        func decodeChange(_ row: [String: Any]) -> Hades2SaveEditorChange? {
            guard let entryID = row["id"] as? String,
                  let domain = row["domain"] as? String,
                  let rawID = row["rawId"] as? String,
                  let operation = row["operation"] as? String
            else { return nil }
            return Hades2SaveEditorChange(
                entryID: entryID,
                domain: domain,
                rawID: rawID,
                operation: operation,
                name: row["name"] as? String,
                before: Self.hashableScalar(row["before"]),
                after: Self.hashableScalar(row["after"]),
                beforeDisplay: row["beforeDisplay"] as? String,
                afterDisplay: row["afterDisplay"] as? String
            )
        }

        let changes = rows.compactMap(decodeChange)
        guard changes.count == rows.count else { return false }

        var actions: [Hades2SaveEditorAction] = []
        var decodedEffectCount = 0
        for row in rawActions {
            guard let entryID = row["entryId"] as? String,
                  let identity = row["id"] as? String, identity == entryID,
                  let entityID = row["entityId"] as? String, !entityID.isEmpty,
                  let entityName = row["entityName"] as? String, !entityName.isEmpty,
                  let domain = row["domain"] as? String,
                  let rawID = row["rawId"] as? String,
                  let name = row["name"] as? String, !name.isEmpty,
                  let englishName = row["englishName"] as? String, !englishName.isEmpty,
                  let operation = row["operation"] as? String,
                  let valueType = row["valueType"] as? String,
                  let mutationKinds = row["mutationKinds"] as? [String],
                  let rawEffects = row["effects"] as? [[String: Any]]
            else { return false }

            let constraints: Hades2SaveEditorConstraints?
            if let raw = row["constraints"] as? [String: Any], !raw.isEmpty {
                constraints = Hades2SaveEditorConstraints(
                    minimum: Self.doubleValue(raw["min"]),
                    maximum: Self.doubleValue(raw["max"]),
                    integer: raw["integer"] as? Bool ?? false
                )
            } else {
                constraints = nil
            }
            let effects = rawEffects.compactMap(decodeChange)
            guard effects.count == rawEffects.count else { return false }
            decodedEffectCount += effects.count
            actions.append(Hades2SaveEditorAction(
                entryID: entryID,
                entityID: entityID,
                entityName: entityName,
                domain: domain,
                rawID: rawID,
                name: name,
                englishName: englishName,
                operation: operation,
                before: Self.hashableScalar(row["before"]),
                after: Self.hashableScalar(row["after"]),
                valueType: valueType,
                mutationKinds: mutationKinds,
                constraints: constraints,
                choices: row["choices"] as? [String] ?? [],
                choiceNames: row["choiceNames"] as? [String: String] ?? [:],
                effects: effects,
                choiceDescriptions: Self.decodeChoiceDescriptions(row),
                baselineGeneration: baselineGeneration!,
                typedBefore: row["typedBefore"].flatMap(Hades2SaveTypedValue.init),
                typedAfter: row["typedAfter"].flatMap(Hades2SaveTypedValue.init),
                beforePresent: row["beforePresent"] as? Bool ?? true,
                afterPresent: row["afterPresent"] as? Bool ?? true,
                hostName: row["hostName"] as? String,
                content: row["content"] as? [String] ?? []
            ))
        }
        guard decodedEffectCount == effectCount else { return false }

        pendingActions = actions
        pendingEffectCount = effectCount
        pendingPhysicalChangeCount = physicalChangeCount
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

    private static func decodeEntry(_ row: [String: Any], baseline: String) -> Hades2SaveEditorEntry? {
        guard let id = row["id"] as? String,
              let domain = row["domain"] as? String,
              let rawID = row["rawId"] as? String,
              let displayName = row["name"] as? String,
              let englishName = row["englishName"] as? String,
              let valueType = row["valueType"] as? String,
              let editable = row["editable"] as? Bool,
              let mutationKinds = row["mutationKinds"] as? [String],
              let rawPath = row["path"] as? [Any]
        else { return nil }

        let path = rawPath.compactMap(Hades2SaveEditorPathComponent.init(_:))
        guard path.count == rawPath.count else { return nil }

        let constraints: Hades2SaveEditorConstraints?
        if let raw = row["constraints"] as? [String: Any] {
            constraints = Hades2SaveEditorConstraints(
                minimum: doubleValue(raw["min"]),
                maximum: doubleValue(raw["max"]),
                integer: raw["integer"] as? Bool ?? false
            )
        } else {
            constraints = nil
        }

        return Hades2SaveEditorEntry(
            id: id,
            domain: domain,
            rawID: rawID,
            path: path,
            displayName: displayName,
            englishName: englishName,
            value: hashableScalar(row["value"]),
            valueType: valueType,
            editable: editable,
            mutationKinds: mutationKinds,
            group: row["group"] as? String,
            entityID: row["entityId"] as? String,
            entityName: row["entityName"] as? String,
            choices: row["choices"] as? [String] ?? [],
            choiceNames: row["choiceNames"] as? [String: String] ?? [:],
            constraints: constraints,
            childCount: intValue(row["childCount"]),
            pathAmbiguous: row["pathAmbiguous"] as? Bool ?? false,
            investigationStatus: row["status"] as? String,
            investigationSnippet: row["snippet"] as? String,
            investigationSourceStatus: row["sourceStatus"] as? String,
            investigationReason: row["reason"] as? String,
            discoveryState: row["state"] as? String,
            discoveryReasonCode: (row["reasonCode"] as? String) ?? (row["blockReasonCode"] as? String),
            discoveryReason: (row["readOnlyReason"] as? String)
                ?? (row["blockReasonDiagnostic"] as? String)
                ?? (row["reason"] as? String),
            typedValue: row["typedValue"].flatMap(Hades2SaveTypedValue.init),
            warning: row["warning"] as? String,
            content: row["content"] as? [String] ?? [],
            hostID: row["hostId"] as? String,
            hostName: row["hostName"] as? String,
            baselineGeneration: baseline,
            choiceDescriptions: decodeChoiceDescriptions(row)
        )
    }

    private static func decodeChoiceDescriptions(_ row: [String: Any]) -> [String: [String: Hades2OfficialDescription]] {
        (row["choiceDescriptions"] as? [String: Any] ?? [:]).mapValues(Hades2OfficialDescription.decode)
    }

    private static func hashableScalar(_ value: Any?) -> AnyHashable? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String { return AnyHashable(text) }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return AnyHashable(number.boolValue)
        }
        let scalar = number.doubleValue
        if scalar == 0, scalar.sign == .minus { return AnyHashable(scalar) }
        if let integer = value as? Int { return AnyHashable(integer) }
        return scalar.isFinite ? AnyHashable(scalar) : nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        if let integer = value as? Int { return integer }
        let scalar = number.doubleValue
        guard scalar.isFinite, scalar.rounded() == scalar,
              scalar >= Double(Int.min), scalar < Double(Int.max) else { return nil }
        return Int(scalar)
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let scalar = number.doubleValue
        return scalar.isFinite ? scalar : nil
    }
}
