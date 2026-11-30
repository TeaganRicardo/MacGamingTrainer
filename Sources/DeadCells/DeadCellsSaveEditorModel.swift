import Combine
import Foundation
import TrainerCore

@MainActor
final class DeadCellsSaveEditorModel: ObservableObject {
    @Published private(set) var sources: [DeadCellsSaveSource] = []
    @Published private(set) var targets: [DeadCellsSaveSource] = []
    @Published private(set) var source: DeadCellsSaveSource?
    @Published private(set) var workspace: DeadCellsSaveWorkspace?
    @Published private(set) var error: TrainerTextToken?
    @Published private(set) var busy = false

    let snapshotID: String?
    let catalog: DeadCellsWorkshopCatalog?
    private let services: TrainerModuleServices
    private let editor: TrainerStructuredSaveEditorClient
    private var subscriptions: Set<AnyCancellable> = []

    init(services: TrainerModuleServices, snapshotID: String?, catalog: DeadCellsWorkshopCatalog?) {
        self.services = services
        self.snapshotID = snapshotID
        self.catalog = catalog
        editor = TrainerStructuredSaveEditorClient(
            session: services.session,
            closeCommand: DeadCellsCommand.saveEditorClose.rawValue,
            closeTimeout: DeadCellsCommand.saveEditorClose.timeout
        )
        editor.$activeLocks.sink { [weak self] locks in
            self?.busy = !locks.isEmpty
        }.store(in: &subscriptions)
        services.$targetObservation.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        services.backendStatusTransitions.sink { [weak self] previous, current in
            if previous.backendAvailable != current.backendAvailable || previous.protocolCompatible != current.protocolCompatible {
                self?.objectWillChange.send()
            }
        }.store(in: &subscriptions)
        editor.onLifecycleExpired = { [weak self] in
            guard let self else { return }
            if self.workspace != nil { self.error = .init(key: "deadcells.error.workspaceClosed") }
            self.workspace = nil
        }
    }

    var recoveryPath: String? { editor.recoveryPath }
    var gameRunning: Bool { services.targetObservation.isRunning }
    var backendReady: Bool { services.backendStatus.backendAvailable && services.backendStatus.protocolCompatible }
    var currentListedSource: DeadCellsSaveSource? {
        guard let source else { return nil }
        return sources.first { $0.id == source.id }
    }
    var canEdit: Bool { backendReady && !busy && workspace != nil && editor.documentCurrent }
    var canApply: Bool {
        canEdit && !gameRunning && workspace?.target != nil && (workspace?.pendingCount ?? 0) > 0
    }
    var matchingTargets: [DeadCellsSaveSource] {
        guard let source else { return [] }
        return targets.filter { $0.kind == source.kind }
    }

    private var snapshotParams: [String: Any] {
        if let snapshotID { return ["snapshotId": snapshotID] }
        return [:]
    }

    func refreshInventory() {
        guard backendReady, !busy else { return }
        let command = DeadCellsCommand.saveEditorInventory
        editor.send(command.rawValue, params: snapshotParams, operation: "deadcells.save.refresh",
                    timeout: command.timeout, bindsWorkspace: false, onReply: { [weak self] reply in
            guard let self else { return }
            if let inventory = DeadCellsReply.decode(DeadCellsInventory.self, from: reply.result) {
                self.sources = inventory.sources
                self.targets = inventory.targets
                self.error = nil
            } else {
                self.error = DeadCellsReply.error(reply.failure)
            }
        }, onTransportFailure: { [weak self] failure in
            self?.error = failure.token
        }, onCompletion: { [weak self] success in
            guard success, let self, self.source == nil, self.sources.count == 1 else { return }
            self.open(self.sources[0])
        })
    }

    func open(_ source: DeadCellsSaveSource) {
        guard backendReady, !busy, sources.contains(source) else { return }
        let command = DeadCellsCommand.saveEditorOpen
        let previous = editor.workspaceID
        let generation = editor.documentBackendGeneration
        let params = snapshotParams.merging(["source": source.identity]) { _, new in new }
        editor.send(command.rawValue, params: params, operation: "deadcells.save.open",
                    timeout: command.timeout, bindsWorkspace: false, isOpenCommand: true, onReply: { [weak self] reply in
            guard let self else { return }
            if let opened = DeadCellsReply.decode(DeadCellsSaveWorkspace.self, from: reply.result) {
                self.source = source
                self.install(opened)
                self.editor.releasePreviousWorkspace(previous, capturedGeneration: generation)
            } else {
                self.error = DeadCellsReply.error(reply.failure)
            }
        }, onTransportFailure: { [weak self] failure in
            self?.error = failure.token
        })
    }

    func reload() {
        if let currentListedSource { open(currentListedSource) }
    }

    func selectTarget(_ id: String) {
        guard snapshotID != nil, canEdit, id != workspace?.target?.id,
              let target = matchingTargets.first(where: { $0.id == id }) else { return }
        send(.saveEditorTarget, params: ["target": target.identity], operation: "deadcells.save.target")
    }

    struct FieldEdit: Identifiable {
        let id = UUID()
        let field: DeadCellsField
        fileprivate let workspaceID: String
        fileprivate let baseline: String
        fileprivate let sourceID: String
        fileprivate let targetID: String?
        fileprivate let ticket: TrainerSaveEditorReplyCoordinator.Ticket
    }

    func editField(_ id: String) -> FieldEdit? {
        guard canEdit, let workspace, let source,
              let field = workspace.rows.first(where: { $0.id == id }), field.editable != false else { return nil }
        return FieldEdit(field: field, workspaceID: workspace.workspaceId, baseline: workspace.baselineGeneration,
                         sourceID: source.id, targetID: workspace.target?.id, ticket: editor.requests.capture())
    }

    func owns(_ edit: FieldEdit) -> Bool {
        editor.requests.accepts(edit.ticket) && source?.id == edit.sourceID && workspace?.target?.id == edit.targetID
    }

    // Convenience for synchronous callers; the sheet always uses the ticket from the moment it opened.
    func stage(_ value: DeadCellsValue, fieldID: String, baseline: String?) {
        guard let edit = editField(fieldID), edit.baseline == baseline else { return }
        stage(value, edit: edit) { _ in }
    }

    func stage(_ value: DeadCellsValue, edit: FieldEdit, completion: @escaping (TrainerTextToken?) -> Void) {
        let stale = TrainerTextToken(key: "deadcells.save.staleDraft")
        guard owns(edit) else { completion(stale); return }
        guard canEdit, !edit.field.value.matches(value) else {
            completion(.init(key: "host.backend.error.notSent")); return
        }
        let command = DeadCellsCommand.saveEditorStage
        var outcome: TrainerTextToken? = stale
        error = nil
        editor.send(command.rawValue,
                    params: ["entryId": edit.field.id, "operation": "set", "value": value.payload],
                    operation: "deadcells.save.stage", timeout: command.timeout,
                    explicitWorkspaceID: edit.workspaceID, sendBaseline: true, explicitBaseline: edit.baseline,
                    onReply: { [weak self] reply in
            guard let self, self.owns(edit) else { return }
            guard reply.success,
                  let result = DeadCellsReply.decode(DeadCellsSaveWorkspace.self, from: reply.result),
                  let source = reply.result?["source"] as? [String: String],
                  source == self.source?.identity,
                  result.workspaceId == edit.workspaceID, result.baselineGeneration == edit.baseline,
                  result.target?.id == edit.targetID,
                  let field = result.rows.first(where: { $0.id == edit.field.id }),
                  let original = edit.field.original, field.original?.matches(original) == true,
                  field.value.matches(value), field.staged == !original.matches(value),
                  result.pendingCount == result.rows.filter({ $0.staged == true }).count else {
                outcome = DeadCellsReply.error(reply.failure)
                self.error = outcome
                return
            }
            self.install(result)
            outcome = nil
        }, onTransportFailure: { [weak self] failure in
            outcome = failure.token
            self?.error = outcome
        }, onCompletion: { _ in
            // Core's completion flag signals *ticket lifetime*, not success (bind retires the ticket).
            // Only the checked reply above can acknowledge this particular draft.
            completion(outcome)
        })
    }

    func discard() {
        guard canEdit, (workspace?.pendingCount ?? 0) > 0 else { return }
        send(.saveEditorCancel, operation: "deadcells.save.discard")
    }

    func apply() {
        guard canApply else { return }
        send(.saveEditorApply, operation: "deadcells.save.apply")
    }

    func close() {
        editor.retireAndClose()
        workspace = nil
    }

    private func install(_ document: DeadCellsSaveWorkspace) {
        editor.bind(workspaceID: document.workspaceId, baselineGeneration: document.baselineGeneration)
        if document.receipt != nil { editor.clearRecoveryPath() }
        workspace = document
        error = nil
    }

    private func send(_ command: DeadCellsCommand, params: [String: Any] = [:], operation: String) {
        let applying = command == .saveEditorApply
        editor.send(command.rawValue, params: params, operation: operation, announceSuccess: applying,
                    timeout: command.timeout, sendBaseline: true, isApplyCommand: applying, onReply: { [weak self] reply in
            guard let self else { return }
            if let updated = DeadCellsReply.decode(DeadCellsSaveWorkspace.self, from: reply.result) {
                self.install(updated)
            } else {
                self.error = DeadCellsReply.error(reply.failure)
            }
        }, onTransportFailure: { [weak self] failure in
            guard let self else { return }
            if applying && failure.outcomeUnknown { self.workspace = nil }
            self.error = failure.token
        })
    }
}
