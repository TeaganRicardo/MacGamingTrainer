import Combine
import Foundation
import TrainerCore

@MainActor
final class DeadCellsTrainerModel: ObservableObject, TrainerHostModel {
    @Published private(set) var live: DeadCellsLiveState?
    @Published private(set) var catalog: DeadCellsWorkshopCatalog?
    @Published private(set) var liveIssue: TrainerTextToken?
    @Published private(set) var catalogIssue: TrainerTextToken?
    @Published private(set) var targetScope = UUID()
    @Published private(set) var launching = false
    @Published private(set) var detachedByUser = false
    @Published private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    @Published private(set) var shortcutRevision = 0
    @Published private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    @Published private(set) var diagnosticIssue: TrainerTextToken?
    @Published var diagnosticsPresented = false
    @Published var shortcutSettingsPresented = false
    @Published var numericControlsExpanded = false
    @Published var workbenchSearch = ""

    private let services: TrainerModuleServices
    private var subscriptions: Set<AnyCancellable> = []
    private var readinessProbe: Task<Void, Never>?
    private var terminating = false
    private var diagnosticsReport: [String: Any]?
    private var workshopModel: DeadCellsWorkshopModel?
    private var shortcuts: TrainerShortcutStore<DeadCellsShortcut>
    private lazy var hotkeys = services.makeHotkeys { [weak self] actionID in
        guard let self, let action = DeadCellsShortcut(rawValue: actionID) else { return }
        self.performShortcut(action)
    }

    init(services: TrainerModuleServices, shortcutDefaults: UserDefaults = .standard) {
        self.services = services
        let locked: [DeadCellsShortcut: HotkeyChord] = [.disableAll: TrainerHotkeyLayout.disableAllChord]
        shortcuts = TrainerShortcutStore(
            orderedActions: DeadCellsShortcut.allCases,
            defaultLayout: TrainerHotkeyLayout.defaultLayout(orderedActions: DeadCellsShortcut.allCases, dedicated: locked),
            lockedActions: locked,
            storage: TrainerShortcutStorage(moduleID: DeadCellsGameModule.descriptor.id, defaults: shortcutDefaults)
        )
        services.backendStatusTransitions.sink { [weak self] _, _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        DispatchQueue.main.async { [weak self] in self?.installShortcuts() }
    }

    private var session: TrainerBackendSession { services.session }
    private var backendStatus: TrainerBackendStatus { services.backendStatus }
    var backendReady: Bool { backendStatus.backendAvailable && backendStatus.protocolCompatible }
    var gameRunning: Bool { services.targetObservation.isRunning || live?.pid != nil }
    var connected: Bool { live?.pid != nil && !backendStatus.requiresTargetRestart }
    var hostActionsEnabled: Bool { backendReady && !backendStatus.busy && !launching && !terminating }
    var canAcceptManagementActionsFromHost: Bool { !terminating }
    var canMutate: Bool { hostActionsEnabled && connected && live?.phase == .ready }

    var statusTitle: TrainerTextToken {
        let key: String
        if backendStatus.requiresTargetRestart { key = "deadcells.status.restartRequired" }
        else if launching { key = "deadcells.status.launching" }
        else if connected { key = live?.phase == .ready ? "deadcells.live.ready" : "deadcells.status.waiting" }
        else if gameRunning { key = "deadcells.status.disconnected" }
        else { key = "deadcells.status.notRunning" }
        return TrainerTextToken(key: key)
    }

    var connectionDetailText: TrainerTextToken {
        if backendStatus.requiresTargetRestart { return TrainerTextToken(key: "deadcells.live.unknownOutcome") }
        if let pid = live?.pid {
            return live?.phase == .ready
                ? TrainerTextToken(key: "deadcells.status.process", arguments: [String(pid)])
                : TrainerTextToken(key: "deadcells.live.waitingForRun")
        }
        if gameRunning && !detachedByUser { return TrainerTextToken(key: "deadcells.status.externalGame") }
        return TrainerTextToken(key: detachedByUser ? "deadcells.status.reconnect" : "deadcells.live.description")
    }

    var hostCurrentIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        if let liveIssue {
            issues.append(.init(id: "deadcells.runtime", text: liveIssue, title: .init(key: "deadcells.live.title")))
        }
        if let catalogIssue {
            issues.append(.init(id: "deadcells.catalog", text: catalogIssue, title: .init(key: "deadcells.live.equipment")))
        }
        return issues
    }

    var launchActionFromHost: (@MainActor () -> Void)? { launchGame }

    func backendDidStart() { loadCatalog() }
    func backendWillRestart() { clearRuntime() }
    func backendDidStop() { clearRuntime() }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard hostActionsEnabled, !connected, !backendStatus.requiresTargetRestart else { return }
        if reason == .manual { detachedByUser = false }
        guard !detachedByUser, gameRunning else { return }
        readRuntime()
    }

    func disconnectFromHost() {
        guard connected, hostActionsEnabled else { return }
        if live?.phase == .ready {
            sendLive(.liveDisableEffects, operation: "host.disconnectGame") { [weak self] success in
                if success { self?.detach() }
            }
        } else {
            detach()
        }
    }

    private func detach() {
        detachedByUser = true
        clearRuntime()
    }

    func refreshFromHost() {
        guard hostActionsEnabled else { return }
        if gameRunning && !detachedByUser && !backendStatus.requiresTargetRestart {
            readRuntime()
        } else {
            loadCatalog()
        }
    }

    func hostDidBecomeActive() {
        guard hostActionsEnabled, gameRunning, !detachedByUser, !backendStatus.requiresTargetRestart else { return }
        readRuntime()
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        if !observation.isRunning {
            if !launching { clearRuntime() }
            if detachedByUser { detachedByUser = false }
            liveIssue = nil
        } else if let observedPID = observation.processIdentifier, let ownedPID = live?.pid, observedPID != ownedPID {
            clearRuntime()
            detachedByUser = false
            liveIssue = nil
        }
        objectWillChange.send()
    }

    func backendPayloadTarget(_ payload: [String: Any]) -> TrainerBackendPayloadTarget {
        payload["phase"] == nil ? .independent : .lifetime
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        guard !launching, !detachedByUser, !backendStatus.requiresTargetRestart, payload["phase"] != nil else { return }
        guard let observed = DeadCellsReply.decode(DeadCellsLiveState.self, from: payload) else {
            liveIssue = .init(key: "host.backend.error.protocolError")
            return
        }
        install(observed)
    }

    func showWorkbenchSection(_ section: DeadCellsWorkbenchSection) {
        if section == .values { numericControlsExpanded = true }
    }

    func field(_ field: DeadCellsRunField) -> DeadCellsField? {
        guard connected, live?.phase == .ready else { return nil }
        return live?.rows.first { $0.id == field.rawValue }
    }

    func enabled(_ field: DeadCellsRunField) -> Bool { self.field(field)?.value == .boolean(true) }

    @discardableResult
    func change(_ field: DeadCellsRunField, value: DeadCellsValue, scope: UUID? = nil) -> Bool {
        guard canMutate, scope == nil || scope == targetScope,
              let observed = self.field(field), observed.editable == true,
              !observed.value.matches(value) else { return false }
        sendLive(.liveSet, params: ["field": field.rawValue, "value": value.payload], operation: field.titleKey)
        return true
    }

    func toggle(_ field: DeadCellsRunField) {
        change(field, value: .boolean(!enabled(field)))
    }

    func spawnEquipment(_ id: String, level: Int) {
        guard canMutate, catalog?.equipment.contains(id) == true, (1...50).contains(level) else { return }
        sendLive(.liveSpawn, params: ["itemId": id, "level": level], operation: "deadcells.live.spawnEquipment")
    }

    func disableAll() {
        guard canMutate else { return }
        sendLive(.liveDisableEffects, operation: "host.disableAll")
    }

    private func launchGame() {
        guard hostActionsEnabled, !gameRunning else { return }
        launching = true
        detachedByUser = false
        liveIssue = nil
        session.send(DeadCellsCommand.liveLaunch.rawValue, operation: "host.launchGame", announceSuccess: false,
                     timeout: DeadCellsCommand.liveLaunch.timeout, requiresTrustedTarget: false,
                     reply: { [weak self] reply in
            guard let self else { return }
            self.launching = false
            if let state = DeadCellsReply.decode(DeadCellsLiveState.self, from: reply.result) {
                self.install(state)
            } else {
                self.liveIssue = DeadCellsReply.error(reply.failure)
            }
        }, failed: { [weak self] failure in
            self?.launching = false
            self?.liveIssue = DeadCellsReply.error(failure)
        })
    }

    private func readRuntime() {
        guard hostActionsEnabled, !detachedByUser else { return }
        sendLive(.liveState, operation: "host.refreshStatus", announceSuccess: false) { [weak self] _ in
            self?.scheduleReadinessProbe()
        }
    }

    private func install(_ observed: DeadCellsLiveState) {
        if let pid = observed.pid, let runningPID = services.targetObservation.processIdentifier, pid != runningPID { return }
        if live?.pid != observed.pid || live?.runId != observed.runId || live?.phase != observed.phase {
            targetScope = UUID()
        }
        live = observed.pid == nil ? nil : observed
        liveIssue = nil
        scheduleReadinessProbe()
    }

    private func scheduleReadinessProbe() {
        readinessProbe?.cancel()
        readinessProbe = nil
        guard live?.phase == .waiting, !detachedByUser, !terminating, !backendStatus.requiresTargetRestart else { return }
        readinessProbe = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.readinessProbe = nil
            if self.hostActionsEnabled { self.readRuntime() }
            else { self.scheduleReadinessProbe() }
        }
    }

    private func clearRuntime() {
        readinessProbe?.cancel()
        readinessProbe = nil
        if live != nil {
            live = nil
            targetScope = UUID()
        }
    }

    private func loadCatalog() {
        guard backendReady, !terminating else { return }
        let command = DeadCellsCommand.workshopCatalog
        session.send(command.rawValue, operation: "deadcells.catalog.load", coalesceKey: "deadcells.equipmentCatalog",
                     announceSuccess: false, timeout: command.timeout, requiresTrustedTarget: false,
                     reply: { [weak self] reply in
            guard let self else { return }
            if let read = DeadCellsReply.decode(DeadCellsWorkshopCatalog.self, from: reply.result) {
                self.catalog = read
                self.catalogIssue = nil
            } else {
                self.catalogIssue = DeadCellsReply.error(reply.failure)
            }
        }, failed: { [weak self] failure in self?.catalogIssue = DeadCellsReply.error(failure) })
    }

    private func sendLive(
        _ command: DeadCellsCommand, params: [String: Any] = [:], operation: String,
        announceSuccess: Bool = true, completion: ((Bool) -> Void)? = nil
    ) {
        let scope = targetScope
        session.send(command.rawValue, params: params, operation: operation, announceSuccess: announceSuccess,
                     timeout: command.timeout, requiresTrustedTarget: command.requiresTrustedTarget(connected: connected),
                     reply: { [weak self] reply in
            guard let self, self.targetScope == scope, let failure = reply.failure else { return }
            if failure.outcomeUnknown || command == .liveState {
                self.liveIssue = DeadCellsReply.error(failure)
                self.clearRuntime()
            } else if failure.presentation == "deadcells.live.staleRun" {
                self.readRuntime()
            }
        }, failed: { [weak self] failure in
            guard let self, self.targetScope == scope, failure.outcomeUnknown else { return }
            self.liveIssue = DeadCellsReply.error(failure)
            self.clearRuntime()
        }, completion: completion)
    }

    func makeSaveEditorModel(snapshotID: String? = nil) -> DeadCellsSaveEditorModel {
        DeadCellsSaveEditorModel(services: services, snapshotID: snapshotID, catalog: catalog)
    }

    func makeWorkshopModel() -> DeadCellsWorkshopModel {
        if let workshopModel { return workshopModel }
        let workshop = DeadCellsWorkshopModel(session: session, catalog: catalog)
        workshopModel = workshop
        return workshop
    }

    var canExportDiagnostics: Bool { diagnosticsReport != nil && hostActionsEnabled }

    func runDiagnostics() {
        guard hostActionsEnabled else { return }
        let command = DeadCellsCommand.status
        session.send(command.rawValue, operation: "deadcells.diagnostics.title", announceSuccess: false,
                     timeout: command.timeout, requiresTrustedTarget: false, reply: { [weak self] reply in
            guard let self else { return }
            guard let report = reply.result, let checks = report["checks"] as? [[String: Any]] else {
                self.diagnosticIssue = DeadCellsReply.error(reply.failure)
                return
            }
            self.diagnostics = checks.compactMap(TrainerDiagnosticCheck.decode)
            self.diagnosticsReport = report
            self.diagnosticIssue = nil
        }, failed: { [weak self] failure in self?.diagnosticIssue = DeadCellsReply.error(failure) })
    }

    func exportDiagnostics() {
        guard canExportDiagnostics, let diagnosticsReport else { return }
        services.diagnostics.exportReport(diagnosticsReport)
    }

    func shortcutText(_ action: DeadCellsShortcut) -> String { shortcuts.chord(action).displayText }

    func setShortcut(_ action: DeadCellsShortcut, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        if let conflict = shortcuts.set(action, chord: chord) { return .conflict(actionID: conflict.rawValue) }
        shortcutRevision += 1
        installShortcuts()
        return .applied
    }

    func resetShortcuts() {
        shortcuts.reset()
        shortcutRevision += 1
        installShortcuts()
    }

    private func installShortcuts() {
        guard !terminating else { return }
        shortcutRegistrationFailure = hotkeys.register(DeadCellsShortcut.allCases.map {
            HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0))
        })
    }

    private func performShortcut(_ action: DeadCellsShortcut) {
        guard canMutate else { TrainerHotkeyFeedbackPlayer.play(.rejected); return }
        switch action {
        case .lifeLock: toggle(.lifeLock)
        case .stopGameTime: toggle(.stopGameTime)
        case .disableAll: disableAll()
        }
    }

    func beginTerminationFromHost() {
        terminating = true
        readinessProbe?.cancel()
        readinessProbe = nil
        _ = hotkeys.register([])
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard backendReady, connected, live?.phase == .ready else { completion(); return }
        sendLive(.liveDisableEffects, operation: "host.disableAll", announceSuccess: false) { _ in completion() }
    }
}
