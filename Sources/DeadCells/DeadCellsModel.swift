import Combine
import Foundation
import TrainerCore

@MainActor
final class DeadCellsTrainerModel: ObservableObject, TrainerHostModel {
    @Published private(set) var live: DeadCellsLiveState?
    @Published private(set) var catalog: DeadCellsWorkshopCatalog?
    @Published private(set) var liveIssue: TrainerTextToken?
    @Published private(set) var catalogIssue: TrainerTextToken?
    @Published private(set) var lastEquipmentDrop: (id: String, level: Int)?
    @Published private(set) var lastSpawnedEnemy: DeadCellsSpawnedEnemy?
    @Published private(set) var lastClearedEnemies: Int?
    @Published private(set) var travelDestination: String?
    @Published private var affixChoices: [DeadCellsEquipmentSlot: [String]] = [:]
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
    private var runtimeProbe: Task<Void, Never>?
    private var terminating = false
    private var ownedPID: Int32?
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
    var canEditEncounter: Bool { canMutate && travelDestination == nil && live?.encounter != nil }

    var blockedConnectionActionTitleKey: String? {
        if backendStatus.requiresTargetRestart { return "deadcells.status.restartRequired" }
        if gameRunning && !connected && ownedPID == nil { return "deadcells.status.exitBeforeLaunch" }
        return nil
    }

    var spawnableEquipment: [String] {
        guard let catalog else { return [] }
        let owned = live?.ownedDlc ?? []
        return catalog.equipment.filter { id in
            guard let dlc = catalog.equipmentDlc?[id] else { return true }
            return owned.contains(dlc)
        }
    }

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
        if gameRunning && ownedPID == nil { return TrainerTextToken(key: "deadcells.status.externalGame") }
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
    func backendWillRestart() { releaseOwnedRuntime() }
    func backendDidStop() { releaseOwnedRuntime() }

    private func releaseOwnedRuntime() {
        ownedPID = nil
        detachedByUser = false
        clearRuntime()
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard hostActionsEnabled, !connected, ownedPID != nil,
              blockedConnectionActionTitleKey == nil else { return }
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
        if ownedPID != nil && gameRunning && !detachedByUser && !backendStatus.requiresTargetRestart {
            readRuntime()
        } else {
            loadCatalog()
        }
    }

    func hostDidBecomeActive() {
        guard hostActionsEnabled, ownedPID != nil, gameRunning,
              !detachedByUser, !backendStatus.requiresTargetRestart else { return }
        readRuntime(backgroundObservation: true)
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        if !observation.isRunning {
            if !launching { releaseOwnedRuntime() }
            liveIssue = nil
        } else if let observedPID = observation.processIdentifier, let ownedPID, observedPID != ownedPID {
            releaseOwnedRuntime()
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

    var currentEncounterLevel: DeadCellsLevelOption? {
        guard let levelID = live?.encounter?.levelId else { return nil }
        return catalog?.levels?.first { $0.id == levelID }
    }

    var currentEncounterRoutes: [DeadCellsLevelOption] {
        guard let level = currentEncounterLevel, let levels = catalog?.levels else { return [] }
        return level.exits.compactMap { id in
            levels.first { $0.id == id }
        }.filter { route in
            route.dlc.map { live?.ownedDlc?.contains($0) == true } ?? true
        }
    }

    var encounterOffersCombat: Bool { currentEncounterLevel?.hasCombat == true }

    func searchBlockReason(for key: String) -> String? {
        let needsEncounter = [
            "deadcells.encounter.reveal", "deadcells.encounter.spawn",
            "deadcells.encounter.clear", "deadcells.encounter.travel",
        ].contains(key)
        let field = DeadCellsRunField.allCases.first { $0.titleKey == key }
        if needsEncounter || field == .heroInfection || key == "host.disableAll" {
            guard connected, live?.phase == .ready else { return connectionDetailText.key }
        }
        if let field, connected, live?.phase == .ready, self.field(field) == nil {
            return field == .heroInfection ? "deadcells.live.malaiseUnavailable" : "deadcells.live.valueUnavailable"
        }
        guard needsEncounter else { return nil }
        guard live?.encounter != nil else { return "deadcells.encounter.unavailableHere" }
        if key == "deadcells.encounter.spawn" || key == "deadcells.encounter.clear" {
            return encounterOffersCombat ? nil : "deadcells.encounter.unavailableHere"
        }
        if key == "deadcells.encounter.travel" {
            return !currentEncounterRoutes.isEmpty && travelDestination == nil ? nil : "deadcells.encounter.unavailableHere"
        }
        return nil
    }

    func showWorkbenchSection(_ section: DeadCellsWorkbenchSection) {
        if section == .values { numericControlsExpanded = true }
    }

    func field(_ field: DeadCellsRunField) -> DeadCellsField? {
        guard connected, live?.phase == .ready else { return nil }
        return live?.rows.first { $0.id == field.rawValue }
    }

    func canEdit(_ field: DeadCellsRunField) -> Bool { canMutate && self.field(field)?.editable == true }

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
        guard canMutate, let runId = live?.runId, spawnableEquipment.contains(id), (1...50).contains(level) else { return }
        lastEquipmentDrop = nil
        sendLive(.liveSpawn, params: ["runId": runId, "itemId": id, "level": level],
                 operation: "deadcells.live.spawnEquipment", announceSuccess: false)
    }

    func editMutation(_ action: DeadCellsEditAction, id: String, scope: UUID? = nil) {
        guard canMutate, let runId = live?.runId, scope == nil || scope == targetScope else { return }
        sendLive(.liveMutation, params: ["runId": runId, "action": action.rawValue, "mutationId": id],
                 operation: "deadcells.mutation.\(action.rawValue)")
    }

    func equipment(in slot: DeadCellsEquipmentSlot) -> DeadCellsEquippedItem? {
        live?.loadout?.first { $0.slot == slot }
    }

    func compatibleAffixes(for item: DeadCellsEquippedItem) -> [String]? {
        guard equipment(in: item.slot) == item else { return nil }
        return affixChoices[item.slot]
    }

    @discardableResult
    func requestAffixChoices(for item: DeadCellsEquippedItem) -> Bool {
        guard canMutate, catalog?.affixes != nil, let runId = live?.runId, equipment(in: item.slot) == item else {
            return false
        }
        sendLive(.liveAffix, params: ["runId": runId, "action": "options", "slot": item.slot.rawValue, "token": item.token],
                 operation: "deadcells.affix.compatible", announceSuccess: false)
        return true
    }

    func editAffix(_ action: DeadCellsEditAction, id: String, on item: DeadCellsEquippedItem) {
        guard canMutate, let runId = live?.runId, equipment(in: item.slot) == item else { return }
        sendLive(.liveAffix, params: [
            "runId": runId, "action": action.rawValue, "slot": item.slot.rawValue, "token": item.token, "affixId": id
        ], operation: "deadcells.affix.\(action.rawValue)")
    }

    func revealMap(in encounter: DeadCellsEncounter) {
        editEncounter("reveal", in: encounter, operation: "deadcells.encounter.reveal")
    }

    func spawnEnemy(_ id: String, elite: Bool, in encounter: DeadCellsEncounter) {
        editEncounter("spawn", in: encounter, options: ["id": id, "elite": elite],
                      operation: "deadcells.encounter.spawn", announce: false)
    }

    func clearEncounterRoom(_ encounter: DeadCellsEncounter) {
        editEncounter("clear", in: encounter, operation: "deadcells.encounter.clear", announce: false)
    }

    func takeExit(_ id: String, from encounter: DeadCellsEncounter) {
        editEncounter("exit", in: encounter, options: ["id": id], operation: "deadcells.encounter.travel", announce: false)
    }

    private func editEncounter(_ action: String, in encounter: DeadCellsEncounter, options: [String: Any] = [:],
                               operation: String, announce: Bool = true) {
        guard canEditEncounter, let runId = live?.runId, live?.encounter?.sceneId == encounter.sceneId else { return }
        if action == "spawn" || action == "clear" {
            lastSpawnedEnemy = nil
            lastClearedEnemies = nil
        }
        var params = options
        params["runId"] = runId
        params["sceneId"] = encounter.sceneId
        params["action"] = action
        sendLive(.liveEncounter, params: params, operation: operation, announceSuccess: announce)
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
                self.setLaunchedRuntime(state)
            } else {
                self.liveIssue = DeadCellsReply.error(reply.failure)
            }
        }, failed: { [weak self] failure in
            self?.launching = false
            self?.liveIssue = DeadCellsReply.error(failure)
        })
    }

    private func setLaunchedRuntime(_ observed: DeadCellsLiveState) {
        if let runningPID = services.targetObservation.processIdentifier, observed.pid != runningPID { return }
        ownedPID = observed.pid
        install(observed)
    }

    private func readRuntime(backgroundObservation: Bool = false) {
        guard hostActionsEnabled, ownedPID != nil, !detachedByUser else { return }
        sendLive(.liveState, operation: "host.refreshStatus", announceSuccess: false,
                 backgroundObservation: backgroundObservation) { [weak self] _ in
            self?.scheduleRuntimeProbe()
        }
    }

    private func install(_ observed: DeadCellsLiveState) {
        if let pid = observed.pid, let runningPID = services.targetObservation.processIdentifier, pid != runningPID { return }
        let runChanged = live?.pid != observed.pid || live?.runId != observed.runId || live?.phase != observed.phase
        if runChanged {
            targetScope = UUID()
            affixChoices = [:]
            lastEquipmentDrop = nil
        } else if live?.loadout != observed.loadout {
            let changed = DeadCellsEquipmentSlot.allCases.filter { slot in
                equipment(in: slot) != observed.loadout?.first { $0.slot == slot }
            }
            for slot in changed { affixChoices.removeValue(forKey: slot) }
        }
        if runChanged || live?.encounter?.sceneId != observed.encounter?.sceneId {
            lastSpawnedEnemy = nil
            lastClearedEnemies = nil
            if runChanged || observed.encounter != nil { travelDestination = nil }
        }
        if let choices = observed.affixOptions,
           observed.loadout?.contains(where: { $0.slot == choices.slot && $0.token == choices.token }) == true {
            affixChoices[choices.slot] = choices.ids
        }
        if let id = observed.spawnedItem, let level = observed.spawnedLevel {
            lastEquipmentDrop = (id, level)
        }
        if let enemy = observed.spawnedEnemy {
            lastSpawnedEnemy = enemy
            lastClearedEnemies = nil
        }
        if let count = observed.clearedEnemies {
            lastClearedEnemies = count
            lastSpawnedEnemy = nil
        }
        if let destination = observed.travelTo, observed.encounter?.levelId != destination { travelDestination = destination }
        if observed.pid == nil { travelDestination = nil }
        if observed.pid == nil { ownedPID = nil }
        live = observed.pid == nil ? nil : observed
        liveIssue = nil
        scheduleRuntimeProbe()
    }

    private func scheduleRuntimeProbe() {
        runtimeProbe?.cancel()
        runtimeProbe = nil
        guard let live, !detachedByUser, !terminating, !backendStatus.requiresTargetRestart else { return }
        let delay: Duration = live.phase == .waiting ? .seconds(1) : .milliseconds(1500)
        runtimeProbe = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.runtimeProbe = nil
            if self.hostActionsEnabled { self.readRuntime(backgroundObservation: true) }
            else { self.scheduleRuntimeProbe() }
        }
    }

    private func clearRuntime() {
        runtimeProbe?.cancel()
        runtimeProbe = nil
        if live != nil {
            live = nil
            targetScope = UUID()
        }
        affixChoices = [:]
        lastEquipmentDrop = nil
        lastSpawnedEnemy = nil
        lastClearedEnemies = nil
        travelDestination = nil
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
        announceSuccess: Bool = true, backgroundObservation: Bool = false, completion: ((Bool) -> Void)? = nil
    ) {
        let scope = targetScope
        let requiresTrustedTarget = command.requiresTrustedTarget(connected: connected)
        session.send(command.rawValue, params: params, operation: operation, announceSuccess: announceSuccess,
                     timeout: command.timeout, requiresTrustedTarget: requiresTrustedTarget,
                     backgroundObservation: backgroundObservation,
                     validAtDispatch: { [weak self] in !requiresTrustedTarget || self?.targetScope == scope },
                     reply: { [weak self] reply in
            guard let self, self.targetScope == scope, let failure = reply.failure else { return }
            if failure.outcomeUnknown || command == .liveState {
                self.liveIssue = DeadCellsReply.error(failure)
                self.clearRuntime()
            } else if ["deadcells.live.staleRun", "deadcells.live.staleItem", "deadcells.live.staleScene"]
                .contains(failure.presentation) {
                self.readRuntime(backgroundObservation: true)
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
        let workshop = DeadCellsWorkshopModel(services: services, catalog: catalog)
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
        runtimeProbe?.cancel()
        runtimeProbe = nil
        _ = hotkeys.register([])
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard backendReady, connected, live?.phase == .ready else { completion(); return }
        sendLive(.liveDisableEffects, operation: "host.disableAll", announceSuccess: false) { _ in completion() }
    }
}
