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
        guard let source else { refreshInventory(); return }
        open(source)
    }

    func selectTarget(_ id: String) {
        guard snapshotID != nil, canEdit, id != workspace?.target?.id,
              let target = matchingTargets.first(where: { $0.id == id }) else { return }
        send(.saveEditorTarget, params: ["target": target.identity], operation: "deadcells.save.target")
    }

    func stage(_ value: DeadCellsValue, fieldID: String, baseline: String?) {
        guard canEdit, let workspace, workspace.baselineGeneration == baseline,
              let field = workspace.rows.first(where: { $0.id == fieldID }),
              !field.value.matches(value) else { return }
        send(.saveEditorStage, params: ["entryId": fieldID, "operation": "set", "value": value.payload],
             operation: "deadcells.save.stage")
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
