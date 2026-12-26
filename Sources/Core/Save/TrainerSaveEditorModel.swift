import Combine
import CoreFoundation
import Foundation
import SwiftUI

package enum TrainerSaveEditorJSONValue: Equatable, Decodable {
    case null
    case bool(Bool)
    case int(Int)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case array([TrainerSaveEditorJSONValue])
    case object([String: TrainerSaveEditorJSONValue])

    package static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let l), .bool(let r)): return l == r
        case (.int(let l), .int(let r)): return l == r
        case (.uint(let l), .uint(let r)): return l == r
        case (.double(let l), .double(let r)): return l.bitPattern == r.bitPattern
        case (.string(let l), .string(let r)): return l.utf8.elementsEqual(r.utf8)
        case (.array(let l), .array(let r)): return l == r
        case (.object(let l), .object(let r)):
            let right = Dictionary(uniqueKeysWithValues: r.map { (Data($0.key.utf8), $0.value) })
            return l.count == r.count && l.allSatisfy { key, value in right[Data(key.utf8)] == value }
        default: return false
        }
    }

    package init?(any raw: Any?) {
        guard let raw else {
            self = .null
            return
        }
        if raw is NSNull {
            self = .null
            return
        }
        if let text = raw as? String {
            self = .string(text)
            return
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
                return
            }
            let type = String(cString: number.objCType)
            if type != "f", type != "d", let integer = Int(exactly: number) {
                self = .int(integer)
                return
            }
            if type != "f", type != "d", let integer = UInt64(exactly: number) {
                self = .uint(integer)
                return
            }
            let scalar = number.doubleValue
            guard scalar.isFinite else { return nil }
            self = .double(scalar)
            return
        }
        if let items = raw as? [Any] {
            var decoded: [TrainerSaveEditorJSONValue] = []
            decoded.reserveCapacity(items.count)
            for item in items {
                guard let value = TrainerSaveEditorJSONValue(any: item) else { return nil }
                decoded.append(value)
            }
            self = .array(decoded)
            return
        }
        if let fields = raw as? [String: Any] {
            var decoded: [String: TrainerSaveEditorJSONValue] = [:]
            decoded.reserveCapacity(fields.count)
            for (key, item) in fields {
                guard let value = TrainerSaveEditorJSONValue(any: item) else { return nil }
                decoded[key] = value
            }
            self = .object(decoded)
            return
        }
        return nil
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
            return
        }
        if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
            return
        }
        if let unsigned = try? container.decode(UInt64.self) {
            self = .uint(unsigned)
            return
        }
        if let doubleValue = try? container.decode(Double.self) {
            guard doubleValue.isFinite else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Non-finite number")
            }
            self = .double(doubleValue)
            return
        }
        if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
            return
        }
        if let arrayValue = try? container.decode([TrainerSaveEditorJSONValue].self) {
            self = .array(arrayValue)
            return
        }
        if let objectValue = try? container.decode([String: TrainerSaveEditorJSONValue].self) {
            self = .object(objectValue)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }

    package var anyObject: Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .uint(let value):
            return value
        case .double(let value):
            return value
        case .string(let value):
            return value
        case .array(let items):
            return items.map(\.anyObject)
        case .object(let fields):
            return fields.mapValues(\.anyObject)
        }
    }

    package var scalarText: String? {
        switch self {
        case .int(let value):
            return String(value)
        case .uint(let value):
            return String(value)
        case .double(let value):
            return TrainerJSONNumericInput.numberText(value)
        case .string(let value):
            return value
        default:
            return nil
        }
    }

    package var jsonText: String {
        TrainerJSONNumericInput.jsonText(from: anyObject, preserveRealKind: true)
    }

    package static func parseJSON(_ text: String) -> TrainerSaveEditorJSONValue? {
        guard TrainerJSONNumericInput.jsonObject(from: text) != nil,
              let raw = try? TrainerJSON.object(with: Data(text.utf8)) else { return nil }
        return TrainerSaveEditorJSONValue(any: raw)
    }
}

package struct TrainerSaveEditorFileIdentity: Decodable, Equatable {
    package let rootId: String
    package let relativePath: String
    package var id: String { rootId + "/" + relativePath }
    package var dictionary: [String: String] { ["rootId": rootId, "relativePath": relativePath] }
}

package struct TrainerSaveEditorFile: Decodable, Identifiable, Equatable {
    package let rootId: String
    package let relativePath: String
    package let label: String?
    package let profile: String?
    package let variant: String?

    package var id: String { rootId + "/" + relativePath }
    package var identity: [String: String] { ["rootId": rootId, "relativePath": relativePath] }
    package var displayLabel: String {
        if let label, !label.isEmpty { return label }
        if let profile, !profile.isEmpty { return profile + " · " + id }
        return id
    }
}

package struct TrainerSaveEditorSource: Decodable, Equatable {
    package let kind: String
    package let snapshotId: String?
    package let rootId: String
    package let relativePath: String
    package var id: String { rootId + "/" + relativePath }
}

package struct TrainerSaveEditorDomain: Decodable, Identifiable, Equatable, Hashable {
    package let id: String
    package let title: String
}

/// Navigation is an opaque Worker-defined JSON value. Keep its exact wire
/// kinds and UTF-8 identity rather than re-encoding it through Codable/Double.
package struct TrainerSaveEditorNavigation: Equatable {
    let value: BackendValue

    package init?(raw: Any) {
        guard !(raw is NSNull), let value = try? BackendValue(raw) else { return nil }
        self.value = value
    }

    package var parameter: Any { value.foundation(exactIntegers: true) }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        equal(lhs.value, rhs.value)
    }

    private static func equal(_ lhs: BackendValue, _ rhs: BackendValue) -> Bool {
        switch (lhs, rhs) {
        case (.string(let l), .string(let r)): return l.utf8.elementsEqual(r.utf8)
        case (.real(let l), .real(let r)): return l.bitPattern == r.bitPattern
        case (.array(let l), .array(let r)): return l.count == r.count && zip(l, r).allSatisfy { equal($0.0, $0.1) }
        case (.object(let l), .object(let r)):
            let right = Dictionary(uniqueKeysWithValues: r.map { (Data($0.key.utf8), $0.value) })
            return l.count == r.count && l.allSatisfy { key, value in
                right[Data(key.utf8)].map { equal(value, $0) } == true
            }
        default: return lhs == rhs
        }
    }
}

package struct TrainerSaveEditorBreadcrumb: Equatable {
    package let title: String
    package let navigation: TrainerSaveEditorNavigation?
}

package struct TrainerSaveEditorChoice: Decodable, Equatable {
    package var value: TrainerSaveEditorJSONValue
    package let name: String
    package let descriptions: [String: String]?
}

package struct TrainerSaveEditorConstraints: Decodable, Equatable {
    package let min: Double?
    package let max: Double?
}

package struct TrainerSaveEditorRow: Decodable, Identifiable, Equatable {
    package let id: String
    package let baselineGeneration: String
    package let domain: String
    package let name: String
    package let englishName: String
    package let group: String
    package let groupId: String
    package let owner: String
    package let ownerId: String
    package let valueType: String
    package private(set) var value: TrainerSaveEditorJSONValue?
    package let displayValue: String
    package let editable: Bool
    package let operations: [String]
    package let relativePercentBasis: String?
    package var percentField: TrainerPercentField? {
        guard let basis = relativePercentBasis, valueType == "number",
              let min = constraints?.min, let max = constraints?.max,
              let low = Decimal(string: String(min), locale: Locale(identifier: "en_US_POSIX")),
              let high = Decimal(string: String(max), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return .init(.relativeScale, encodedAs: .factor, basis: basis, percent: (low * 100)...(high * 100))
    }
    package func editorText(_ value: TrainerSaveEditorJSONValue?) -> String? {
        if let percentField {
            switch value {
            case let .int(number): return percentField.display(Double(number))
            case let .uint(number): return percentField.display(Double(number))
            case let .double(number): return percentField.display(number)
            default: break
            }
        }
        return value?.scalarText
    }
    /// Text that belongs to the Worker: Core edits it and returns it unread.
    package var typedText: Bool { valueType == TrainerSaveEditorContract.typedText }
    /// What the text sheet opens with, from the staged value if there is one.
    package func sheetText(_ staged: TrainerSaveEditorJSONValue?) -> String {
        guard typedText else { return (staged ?? value ?? .null).jsonText }
        for case .string(let text)? in [staged, value] { return text }
        return ""
    }
    package private(set) var choices: [TrainerSaveEditorChoice]
    package let constraints: TrainerSaveEditorConstraints?
    package let warning: String?
    package struct Content: Decodable, Equatable {
        package let speaker: String
        package let text: String
    }
    package let content: [Content]?
    package struct AppendDefaults: Decodable, Equatable {
        package var key: TrainerSaveEditorJSONValue
        package var value: TrainerSaveEditorJSONValue
    }
    package private(set) var appendDefaults: AppendDefaults?
    package struct RowAction: Decodable, Equatable {
        package let title: String
        package let operation: String
        package var value: TrainerSaveEditorJSONValue?
    }
    package private(set) var rowAction: RowAction?
    package let hasDetail: Bool?
    package private(set) var navigation: TrainerSaveEditorNavigation? = nil
    package var byteID: Data { Data(id.utf8) }

    private enum CodingKeys: String, CodingKey {
        case id, baselineGeneration, domain, name, englishName, group, groupId, owner, ownerId
        case valueType, value, displayValue, editable, operations, relativePercentBasis, choices, constraints, warning, content, appendDefaults, rowAction, hasDetail
    }

    mutating func attachWireFields(_ raw: [String: Any]) {
        navigation = raw["navigation"].flatMap(TrainerSaveEditorNavigation.init(raw:))
        // The existing optional row contract uses a null value as absence
        // (typed text is withheld from queries and supplied only by Detail).
        // Restore wire precision without turning that absence into a value.
        if let rawValue = raw["value"] {
            if rawValue is NSNull { value = nil }
            else if let exact = TrainerSaveEditorJSONValue(any: rawValue) { value = exact }
        }
        if let defaults = raw["appendDefaults"] as? [String: Any],
           let key = defaults["key"].flatMap(TrainerSaveEditorJSONValue.init(any:)),
           let value = defaults["value"].flatMap(TrainerSaveEditorJSONValue.init(any:)) {
            appendDefaults = .init(key: key, value: value)
        }
        if let action = raw["rowAction"] as? [String: Any], let exact = action["value"].flatMap(TrainerSaveEditorJSONValue.init(any:)) {
            rowAction?.value = exact
        }
        if let rawChoices = raw["choices"] as? [[String: Any]], rawChoices.count == choices.count {
            for i in choices.indices {
                if let exact = rawChoices[i]["value"].flatMap(TrainerSaveEditorJSONValue.init(any:)) { choices[i].value = exact }
            }
        }
    }
}

package struct TrainerSaveEditorReview: Decodable, Equatable {
    package struct ValidationError: Decodable, Equatable {
        package let presentation: String
        package let arguments: [String]
    }

    package struct Effect: Decodable, Identifiable, Equatable {
        package let id: String
        package let name: String
        package let before: String
        package let after: String
        package var byteID: Data { Data(id.utf8) }
    }

    package struct Action: Decodable, Identifiable, Equatable {
        package let id: String
        package let name: String
        package let before: String
        package let after: String
        package let operation: String
        package let valueType: String
        package var value: TrainerSaveEditorJSONValue?
        package let effects: [Effect]
        package var byteID: Data { Data(id.utf8) }
    }

    package let baselineGeneration: String
    package private(set) var actions: [Action]
    package let count: Int
    package let effectCount: Int
    package let validationError: ValidationError?

    package static let empty = Self(baselineGeneration: "", actions: [], count: 0, effectCount: 0, validationError: nil)

    mutating func attachWireFields(_ raw: [String: Any]) {
        guard let rows = raw["actions"] as? [[String: Any]], rows.count == actions.count else { return }
        for i in actions.indices {
            // A removed/unset action has no optional after-value.
            if let rawValue = rows[i]["value"] {
                if rawValue is NSNull { actions[i].value = nil }
                else if let exact = TrainerSaveEditorJSONValue(any: rawValue) { actions[i].value = exact }
            }
        }
    }
}

package struct TrainerSaveEditorReceipt: Decodable, Equatable {
    package struct DisplayChange: Decodable, Identifiable, Equatable {
        package let id, name, displayValue: String
    }

    package let baselineGeneration: String
    package let applied: Bool
    package let verified: Bool
    package let displayChanges: [DisplayChange]?
    package let installedSHA256: String
    package let hot: Bool?
    package let runtimeReloaded: Bool?
    package let previousSnapshotId: String?
    package let target: TrainerSaveEditorFileIdentity
    package let maintenanceWarning: String?
    package let namingWarning: String?
    package let continuousDraftEntryIds: [String]?
}

package struct TrainerSaveEditorRetiredDraft: Identifiable, Equatable {
    package let entryID: String
    package let name: String
    package let text: String
    package var id: Data { Data(entryID.utf8) }
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

/// Shared Core Save Editor model backed by `CoreSaveEditor` in the selected Swift Worker
/// and `TrainerStructuredSaveEditorClient` for workspace, baseline, and recovery safety.
@MainActor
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
    }

    private struct QueryPayload: Decodable {
        let baselineGeneration: String
        let domain: String?
        let domains: [TrainerSaveEditorDomain]?
        let rows: [TrainerSaveEditorRow]
        let total: Int
        let offset: Int
        let limit: Int
        let nextOffset: Int?
    }

    private struct DetailPayload: Decodable {
        let row: TrainerSaveEditorRow
    }

    private struct PageScope: Equatable {
        let domainID: String?
        let language: String
        let search: String
        let navigation: TrainerSaveEditorNavigation?
    }

    @Published package private(set) var sources: [TrainerSaveEditorFile] = []
    @Published package private(set) var targets: [TrainerSaveEditorFile] = []
    @Published package var selectedSourceID = ""
    @Published package private(set) var selectedTargetID = ""
    @Published package private(set) var source: TrainerSaveEditorSource?
    @Published package private(set) var sourceSHA256 = ""
    @Published package private(set) var domains: [TrainerSaveEditorDomain] = []
    @Published package private(set) var selectedDomainID: String?
    @Published package var search = ""
    @Published package private(set) var rows: [TrainerSaveEditorRow] = []
    @Published package private(set) var breadcrumbs: [TrainerSaveEditorBreadcrumb] = []
    @Published private var navigation: TrainerSaveEditorNavigation?
    @Published package private(set) var retiredDrafts: [TrainerSaveEditorRetiredDraft] = [] {
        didSet { if oldValue != retiredDrafts { closeRevision &+= 1 } }
    }
    @Published private var textDrafts: [Data: TrainerSaveEditorRetiredDraft] = [:] {
        didSet { if oldValue != textDrafts { closeRevision &+= 1 } }
    }
    private var retainsDrafts = false
    private var draftOwners: [Data: UUID] = [:]
    package var hasUnsavedDrafts: Bool { review.count > 0 || !textDrafts.isEmpty || !retiredDrafts.isEmpty || sheetDraftDirty }
    @Published package private(set) var total = 0
    @Published package private(set) var offset = 0
    @Published package private(set) var pageLimit = TrainerSaveEditorModel.pageSize
    @Published package private(set) var nextOffset = 0
    @Published package private(set) var review = TrainerSaveEditorReview.empty {
        didSet { if oldValue != review { closeRevision &+= 1 } }
    }
    @Published private var pendingPage: (offset: Int, history: [Int]?)?
    package var queryLoading: Bool { pendingPage != nil }
    @Published package private(set) var applying = false
    package var recoveryUnresolved: Bool { client.recoveryUnresolved }
    @Published private var readyGeneration: String?
    @Published private var activeEdits: Set<Data> = []
    @Published private var failedDrafts: Set<Data> = []
    @Published package private(set) var failures: [String: TrainerTextToken] = [:]
    @Published package private(set) var receipt: TrainerSaveEditorReceipt?
    @Published package private(set) var editingRow: TrainerSaveEditorRow?
    @Published package private(set) var detailID = UUID()
    @Published private var sheetDraftDirty = false {
        didSet { if oldValue != sheetDraftDirty { closeRevision &+= 1 } }
    }
    @Published package private(set) var editRevision = 0

    package var recoverySources: [TrainerSaveRecoveryFile] {
        sources.map { .init(rootID: $0.rootId, relativePath: $0.relativePath) }
    }
    package var recoveryTargets: [TrainerSaveRecoveryFile] {
        guard offersRecovery else { return [] }
        return repairTargets.map { .init(rootID: $0.rootId, relativePath: $0.relativePath) }
    }
    package func refreshRecoveryInventory() { refreshInventory() }
    package let client: TrainerStructuredSaveEditorClient
    @Published package var recovery = TrainerSaveRecoveryDraft()
    @Published package private(set) var sourceIssues: [TrainerSaveSourceIssue] = []
    @Published private var repairTargets: [TrainerSaveEditorFile] = []
    package let repairState: TrainerSaveRecoveryState
    /// A Worker without the recovery commands can still name damaged saves.
    private let offersRecovery: Bool
    private var repairObserver: AnyCancellable?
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

    package private(set) var language: TrainerPresentationLanguage = .en
    private var acceptedPageScope: PageScope?
    private var currentPageScope: PageScope {
        PageScope(domainID: selectedDomainID, language: language.rawValue, search: search, navigation: navigation)
    }
    private var pageHistory: [Int] = []
    private var searchTask: DispatchWorkItem?
    private var started = false
    private var clientObserver: AnyCancellable?
    private var quitAfterRequest: AnyCancellable?
    private var closeDecision: ((Bool) -> Void)?
    private(set) var closeRevision: UInt64 = 0
    @Published private(set) var confirmingClose = false
    @Published var confirmingRead = false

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
        repairObserver = self.repairState.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        clientObserver = client.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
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

    package static func makeWindow(
        session: TrainerBackendSession,
        snapshotID: String? = nil,
        repairState: TrainerSaveRecoveryState? = nil,
        offersRecovery: Bool = true,
        titleKey: String = "host.saveEditor.title",
        domainIcons: [String: TrainerSemanticIcon] = [:]
    ) -> TrainerToolWindowContent {
        TrainerSaveEditorModel(session: session, snapshotID: snapshotID, repairState: repairState, offersRecovery: offersRecovery)
            .windowContent(titleKey: titleKey, domainIcons: domainIcons)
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
                quitAfterRequest = client.$activeLocks.filter(\.isEmpty).first()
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

    package var canApply: Bool {
        canEditRows
            && repairState.available
            && !recoveryUnresolved
            && !hasWorkspaceLock
            && !busy
            && activeEdits.isEmpty
            && editingRow == nil
            && failedDrafts.isEmpty
            && (retainsDrafts || textDrafts.isEmpty)
            && !selectedTargetID.isEmpty
            && review.count > 0
            && review.baselineGeneration == baselineGeneration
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
        textDrafts[row.byteID]?.text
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

    private func stale(_ scope: String) {
        failures[scope] = TrainerTextToken(key: "host.saveEditor.staleBaseline")
    }

    package func open(language: TrainerPresentationLanguage) {
        self.language = language
        guard !started else { return }
        started = true
        refreshInventory(openDefault: true)
    }

    package func refreshInventory(openDefault: Bool = false) {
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
            self.sourceIssues = inventory.sourceIssues ?? []
            self.repairTargets = inventory.recoveryTargets ?? []
            self.sources = inventory.sources
            self.targets = inventory.targets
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

    package func openSelection() {
        guard !busy, !applying,
              let file = sources.first(where: { $0.id == selectedSourceID }) else { return }
        var params: [String: Any] = [
            "contract": TrainerSaveEditorContract.version,
            "source": file.identity,
            "language": language.rawValue,
        ]
        if let snapshotID { params["snapshotId"] = snapshotID }
        if snapshotID == nil,
           let target = targets.first(where: { $0.id == (selectedTargetID.isEmpty ? file.id : selectedTargetID) }) {
            params["target"] = target.identity
        } else if snapshotID != nil,
                  let target = targets.first(where: { $0.id == selectedTargetID }) {
            params["target"] = target.identity
        }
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
                  summary.review.baselineGeneration == summary.baselineGeneration else {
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
            self.review = summary.review
            if let rawReview = result["review"] as? [String: Any] { self.review.attachWireFields(rawReview) }
            self.retainsDrafts = summary.retainsDrafts == true
            self.navigation = nil
            self.breadcrumbs = []
            self.textDrafts = [:]
            self.retiredDrafts = []
            self.draftOwners = [:]
            self.rows = []
            self.total = 0
            self.offset = 0
            self.nextOffset = 0
            self.pageHistory = []
            self.acceptedPageScope = nil
            self.search = ""
            self.dismissDetail()
            self.client.updateRecovery(
                unresolved: summary.recoveryUnresolved ?? false,
                path: summary.recoveryPath ?? summary.recoveryPaths?.first
            )
            self.failures = [:]
            self.editRevision += 1
            self.activeEdits = []
            self.failedDrafts = []
            self.receipt = nil
            self.client.releasePreviousWorkspace(previousWorkspace, capturedGeneration: previousGeneration)
            self.query()
        }
    }

    package func selectTarget(_ id: String, baseline: String?) {
        guard canSelectTarget, client.owns(baseline: baseline),
              let target = targets.first(where: { $0.id == id }) else {
            return
        }
        perform(
            "target",
            params: ["target": target.identity, "language": language.rawValue],
            scope: "target",
            sendBaseline: true,
            explicitBaseline: baseline
        ) { [weak self] result in
            guard let self else { return }
            guard let summary: SummaryPayload = TrainerStructuredSaveEditorClient.decode(SummaryPayload.self, from: result),
                  summary.baselineGeneration == baseline else {
                self.failures["target"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                return
            }
            let retiredQuery = self.client.bind(workspaceID: summary.workspaceId, baselineGeneration: summary.baselineGeneration)
            self.failures.removeValue(forKey: "apply")
            self.selectedTargetID = summary.target?.id ?? ""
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
        }
    }

    package func selectDomain(_ domainID: String) {
        guard selectedDomainID != domainID else { return }
        selectedDomainID = domainID
        navigation = nil
        breadcrumbs = []
        query()
    }

    package var canBrowse: Bool {
        canEditRows && !hasWorkspaceLock && !queryLoading && acceptedPageScope == currentPageScope
    }

    package func performRowAction(_ row: TrainerSaveEditorRow, workspace captured: String?) {
        guard canEdit(row), ownsMutation(captured, row.baselineGeneration), let action = row.rowAction,
              row.operations.contains(action.operation) else { return }
        stage(row.id, operation: action.operation, value: action.value?.anyObject,
              workspace: captured, baseline: row.baselineGeneration)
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
        guard workspaceID != nil, !applying else { return }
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
            && acceptedPageScope == currentPageScope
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

    private func restoreAcceptedNavigation(_ scope: PageScope) {
        guard currentPageScope == scope, let accepted = acceptedPageScope, accepted.domainID == scope.domainID else { return }
        navigation = accepted.navigation
    }

    package func query(offset requestedOffset: Int = 0, historyOnSuccess: [Int]? = nil) {
        guard !applying, workspaceID != nil, let baseline = baselineGeneration else { return }
        let scope = currentPageScope
        let sameScope = acceptedPageScope == scope
        let pageOffset = sameScope ? requestedOffset : 0
        let acceptedHistory = sameScope ? (historyOnSuccess ?? (pageOffset == 0 ? [] : pageHistory)) : []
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
                self?.restoreAcceptedNavigation(scope)
            },
            onFinished: { [weak self] in self?.pendingPage = nil }
        ) { [weak self] result in
            guard let self else { return }
            guard let payload: QueryPayload = TrainerStructuredSaveEditorClient.decode(QueryPayload.self, from: result) else {
                self.failures["query"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                self.restoreAcceptedNavigation(scope)
                return
            }
            guard self.currentPageScope == scope,
                  payload.baselineGeneration == baseline,
                  payload.rows.allSatisfy({ $0.baselineGeneration == baseline }) else {
                self.failures["query"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                self.restoreAcceptedNavigation(scope)
                return
            }
            guard let rawRows = result["rows"] as? [[String: Any]], rawRows.count == payload.rows.count else {
                self.failures["query"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                self.restoreAcceptedNavigation(scope)
                return
            }
            let rawBreadcrumbs = result["breadcrumbs"] as? [[String: Any]] ?? []
            let crumbs = rawBreadcrumbs.compactMap { row -> TrainerSaveEditorBreadcrumb? in
                guard let title = row["title"] as? String else { return nil }
                return .init(title: title, navigation: row["navigation"].flatMap(TrainerSaveEditorNavigation.init(raw:)))
            }
            guard crumbs.count == rawBreadcrumbs.count,
                  result["breadcrumbs"] == nil || result["breadcrumbs"] is [[String: Any]],
                  scope.navigation == nil || crumbs.last?.navigation != nil else {
                self.failures["query"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                self.restoreAcceptedNavigation(scope)
                return
            }
            if let updatedDomains = payload.domains, !updatedDomains.isEmpty { self.domains = updatedDomains }
            let observedNavigation = crumbs.last?.navigation
            self.navigation = observedNavigation
            self.breadcrumbs = crumbs
            self.rows = zip(payload.rows, rawRows).map { row, raw in
                var row = row
                row.attachWireFields(raw)
                return row
            }
            self.total = payload.total
            self.offset = payload.offset
            self.pageLimit = payload.limit
            self.nextOffset = payload.nextOffset ?? (payload.offset + payload.rows.count)
            self.pageHistory = payload.offset == pageOffset && observedNavigation == scope.navigation ? acceptedHistory : []
            self.readyGeneration = baseline
            self.acceptedPageScope = self.currentPageScope
        }
    }

    package func detail(_ id: String, baseline: String? = nil) {
        let capturedBaseline = baseline ?? baselineGeneration
        guard canEditRows, capturedBaseline == baselineGeneration, workspaceID != nil else { return }
        perform(
            "detail",
            params: ["entryId": id, "language": language.rawValue],
            scope: "detail",
            lane: .detail
        ) { [weak self] result in
            guard let self,
                  let detail: DetailPayload = TrainerStructuredSaveEditorClient.decode(DetailPayload.self, from: result),
                  detail.row.baselineGeneration == capturedBaseline,
                  detail.row.id.utf8.elementsEqual(id.utf8) else {
                self?.failures["detail"] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                return
            }
            var row = detail.row
            if let raw = result["row"] as? [String: Any] { row.attachWireFields(raw) }
            if let previous = self.editingRow { self.activeEdits.remove(self.draftKey(previous.id, previous.baselineGeneration)) }
            self.detailID = UUID()
            self.sheetDraftDirty = false
            self.editingRow = row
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
            failures.removeValue(forKey: row.id)
            editRevision += 1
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
        switch row.valueType {
        case "integer":
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let integer = Int(trimmed) else {
                invalid(row)
                return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
            }
            if let min = row.constraints?.min, Double(integer) < min {
                invalid(row)
                return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
            }
            if let max = row.constraints?.max, Double(integer) > max {
                invalid(row)
                return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
            }
            return .valid(value: integer, canonicalText: String(integer))
        case "number":
            if let field = row.percentField {
                do {
                    let number = try field.parse(text)
                    return .valid(value: number, canonicalText: field.display(number))
                } catch let error as TrainerPercentField.InputError {
                    let token = field.rejection(error)
                    invalid(row, token: token)
                    return .rejected(token)
                } catch {
                    invalid(row)
                    return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
                }
            }
            guard let number = TrainerJSONNumericInput.number(text), number.isFinite else {
                invalid(row)
                return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
            }
            if let min = row.constraints?.min, number < min {
                invalid(row)
                return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
            }
            if let max = row.constraints?.max, number > max {
                invalid(row)
                return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
            }
            return .valid(value: number, canonicalText: TrainerJSONNumericInput.numberText(number))
        case "string":
            return .valid(value: text, canonicalText: text)
        default:
            invalid(row)
            return .rejected(TrainerTextToken(key: "host.saveEditor.invalidValue"))
        }
    }

    package func commitText(_ row: TrainerSaveEditorRow, text: String, workspace captured: String?) -> String {
        switch parseScalarInput(row, text: text, workspace: captured) {
        case .valid(let value, let canonicalText):
            updateTextDraft(canonicalText, row: row, workspace: captured)
            stage(row.id, operation: "set", value: value, workspace: captured, baseline: row.baselineGeneration)
            return canonicalText
        case .rejected:
            return text
        }
    }

    package func commitText(
        _ row: TrainerSaveEditorRow,
        completion: TrainerTextField.Completion,
        workspace captured: String?,
        localize: (TrainerTextToken) -> String
    ) -> String {
        switch parseScalarInput(row, text: completion.text, workspace: captured) {
        case .valid(let value, let canonicalText):
            updateTextDraft(canonicalText, row: row, workspace: captured)
            stage(row.id, operation: "set", value: value, workspace: captured, baseline: row.baselineGeneration)
            return canonicalText
        case .rejected(let token):
            return completion.rejected(message: localize(token), restoring: completion.text)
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
        draftOwners[entry] = owner
        perform(
            "stage",
            params: params,
            scope: id,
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
            let acceptedReview = self.applyReview(result, scope: id)
            if self.draftOwners[entry] == owner {
                self.draftOwners.removeValue(forKey: entry)
                if acceptedReview {
                    self.failedDrafts.remove(self.draftKey(id, baseline))
                    self.textDrafts.removeValue(forKey: entry)
                } else { self.failedDrafts.insert(self.draftKey(id, baseline)) }
            }
            guard acceptedReview else { accepted(false); return }
            self.editRevision += 1
            self.query(offset: self.offset)
            accepted(true)
        }
    }

    package func unstage(
        _ id: String,
        baseline: String,
        accepted: @escaping (Bool) -> Void = { _ in }
    ) {
        guard ownsMutation(workspaceID, baseline) else { return }
        perform(
            "unstage",
            params: ["entryId": id, "language": language.rawValue],
            scope: id,
            sendBaseline: true,
            explicitBaseline: baseline,
            lock: .entry(id),
            invalidatesReview: true,
            onFailed: { accepted(false) }
        ) { [weak self] result in
            guard let self else { return }
            guard self.applyReview(result, scope: id) else {
                accepted(false)
                return
            }
            self.failedDrafts.remove(self.draftKey(id, baseline))
            self.textDrafts.removeValue(forKey: Data(id.utf8))
            self.draftOwners.removeValue(forKey: Data(id.utf8))
            self.editRevision += 1
            self.query(offset: self.offset)
            accepted(true)
        }
    }

    package func cancel(baseline: String?) {
        guard !busy, ownsMutation(workspaceID, baseline) else { return }
        perform(
            "cancel",
            params: ["language": language.rawValue],
            scope: "cancel",
            sendBaseline: true,
            explicitBaseline: baseline,
            invalidatesReview: true
        ) { [weak self] result in
            guard let self, self.applyReview(result, scope: "cancel") else { return }
            self.failedDrafts = []
            self.textDrafts = [:]
            self.draftOwners = [:]
            self.editRevision += 1
            self.query(offset: self.offset)
        }
    }

    package func refreshReview() {
        guard !applying, workspaceID != nil, baselineGeneration != nil else { return }
        perform(
            "review",
            params: ["language": language.rawValue],
            scope: "review",
            lock: .none,
            lane: .review
        ) { [weak self] result in
            _ = self?.applyReview(result, scope: "review")
        }
    }

    package func apply(baseline: String?) {
        guard canApply, baseline == baselineGeneration, let workspaceID else { return }
        let drafts = textDrafts
        applying = true
        readyGeneration = nil
        receipt = nil
        searchTask?.cancel()
        client.invalidate(.query)
        client.invalidate(.detail)
        pendingPage = nil
        perform(
            "apply",
            params: retainsDrafts ? ["language": language.rawValue, "draftEntryIds": drafts.values.map(\.entryID).sorted()] : ["language": language.rawValue],
            scope: "apply",
            sendBaseline: true,
            explicitBaseline: baseline,
            isApplyCommand: true,
            invalidatesReview: true,
            onFailureReply: { [weak self] failure in
                guard let self else { return false }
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
            guard let receipt: TrainerSaveEditorReceipt = TrainerStructuredSaveEditorClient.decode(TrainerSaveEditorReceipt.self, from: result),
                  receipt.applied,
                  receipt.verified,
                  TrainerSaveRecoveryPlan.isDigest(receipt.installedSHA256),
                  receipt.baselineGeneration != baseline else {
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
            self.acceptedPageScope = nil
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
            self.editRevision += 1
            self.dismissDetail()
            self.pageHistory = []
            self.query()
        }
    }

    package func close() {
        quitAfterRequest = nil
        confirmingRead = false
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
        rows = []
        navigation = nil
        breadcrumbs = []
        textDrafts = [:]
        retiredDrafts = []
        draftOwners = [:]
        retainsDrafts = false
        total = 0
        offset = 0
        nextOffset = 0
        pageHistory = []
        acceptedPageScope = nil
        review = .empty
        failures = [:]
        activeEdits = []
        failedDrafts = []
        receipt = nil
        dismissDetail()
        recovery = TrainerSaveRecoveryDraft()
        client.retireAndClose()
    }

    private func applyUnconfirmed() {
        client.invalidateDocument()
        readyGeneration = nil
        applying = false
        failures["apply"] = TrainerTextToken(key: "host.save.error.applyUnconfirmed")
    }

    private func invalid(_ row: TrainerSaveEditorRow, token: TrainerTextToken = .init(key: "host.saveEditor.invalidValue")) {
        failedDrafts.insert(draftKey(row.id, row.baselineGeneration))
        failures[row.id] = token
    }

    private func applyReview(_ result: [String: Any], scope: String) -> Bool {
        guard var decoded: TrainerSaveEditorReview = TrainerStructuredSaveEditorClient.decode(TrainerSaveEditorReview.self, from: result),
              decoded.baselineGeneration == baselineGeneration else {
            failures[scope] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
            return false
        }
        decoded.attachWireFields(result)
        review = decoded
        return true
    }

    private func perform(
        _ suffix: String,
        params: [String: Any] = [:],
        scope: String,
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
        onFailureReply: ((BackendFailure) -> Bool)? = nil,
        onFailed: @escaping () -> Void = {},
        onFinished: @escaping () -> Void = {},
        receive: @escaping ([String: Any]) -> Void
    ) {
        failures.removeValue(forKey: scope)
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
            onReply: { [weak self] reply in
                guard let self else { return }
                if reply.success, let result = reply.result {
                    receive(result)
                } else if let failure = reply.failure {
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
                } else {
                    self.failures[scope] = TrainerTextToken(key: "host.saveEditor.invalidResponse")
                    onFailed()
                }
            },
            onTransportFailure: { [weak self] transport in
                guard let self else { return }
                self.failures[scope] = transport.token
                if isApplyCommand, transport.outcomeUnknown {
                    self.readyGeneration = nil
                    self.applying = false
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
