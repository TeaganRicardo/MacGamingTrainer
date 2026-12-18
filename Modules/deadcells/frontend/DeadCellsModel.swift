import Foundation
import Observation
import TrainerCore

/// Observation tracks each stored property a view reads, so a change redraws
/// only the views that read it. The Host tracks only the `TrainerHostModel`
/// requirements. Mark bookkeeping that no view shows `@ObservationIgnored`.
///
/// Desired flags drive prelaunch controls. Native receipts alone drive live state.
@Observable
final class DeadCellsModel: TrainerHostModel {
    private var target: TrainerTargetObservation
    private(set) var live: DeadCellsLiveObservation?
    private var officialItemDescriptions: [String: [String: String]]?
    @ObservationIgnored private var descriptionReadLifecycle: UUID?
    private var launchRequest = DeadCellsLaunchRequest.idle
    @ObservationIgnored private var launchRetry: Task<Void, Never>?
    private var launching: Bool { launchRequest.isSending }
    private var launchAwaitingApplication: Bool { launchRequest.isAwaitingApplication && !gameRunning }
    private var detached = false
    private var recheckingPID: Int32?
    private var sessionPID: Int32? { live?.pid ?? recheckingPID }
    private enum DisconnectCheck: Equatable { case pending, unknown, refused(TrainerTextToken) }
    private var disconnectCheck: DisconnectCheck?
    private enum ConnectionChange { case detach(pid: Int32), reconnect(pid: Int32) }
    @ObservationIgnored private var connectionChange: ConnectionChange?
    private var terminationTarget: TrainerTargetObservation?
    private var runtimeIssue: TrainerTextToken?
    @ObservationIgnored private var startupProbe: Task<Void, Never>?
    var selectedLiveExitID: String?
    var selectedMutationToAdd: String?
    var selectedMutationToRemove: String?

    private(set) var runGeneration: UInt64 = 0 {
        didSet { pendingMultipliers.removeAll() }
    }
    private var profileGeneration: UInt64 = 0
    var editGeneration: UInt64 { runGeneration &+ profileGeneration }
    var liveReady: Bool { !detached && hasReadyOwnedRun }

    private var hasReadyOwnedRun: Bool {
        guard let live, live.phase == .ready, let pid = live.pid, live.runId != nil,
              target.isRunning else { return false }
        return target.processIdentifier.map { $0 == pid } ?? true
    }
    var connected: Bool { liveReady }
    var liveExits: [DeadCellsLiveExit] { liveReady ? live?.exits ?? [] : [] }
    var effectiveLiveExit: DeadCellsLiveExit? {
        let exits = liveExits
        return exits.first { $0.id == selectedLiveExitID } ?? exits.first
    }
    private var gameRunning: Bool { target.isRunning || live?.pid != nil }
    /// The worker reports a complete durable snapshot. Never rebuild it from
    /// visible controls: they may contain queued edits or one-shot values.
    @ObservationIgnored private var acknowledgedSettings: [String: Any]?
    /// What the backend last reported.
    private(set) var infiniteHealth = false
    private(set) var acknowledgedGameSpeed = DeadCellsGameSpeed.defaultValue
    private var desiredDropChances: [String: Int] = [:]
    private var desiredMultipliers: [DeadCellsLocalMultiplier: Double] = [:]
    private var desiredCellsMultiplier = 1
    /// Queued desired edits; each request settles only its own entry.
    private var pendingInfiniteHealth: TrainerDesiredIntents<Bool>?
    private var desiredToggles: [String: Bool] = [:]
    private var pendingToggles: [String: TrainerDesiredIntents<Bool>] = [:]
    private var pendingGameSpeed: TrainerDesiredIntents<Double>?
    private var pendingMultipliers: [DeadCellsLocalMultiplier: TrainerDesiredIntents<Double>] = [:]
    private var pendingCellsMultiplier: TrainerDesiredIntents<Int>?
    private var pendingDropChances: [String: TrainerDesiredIntents<Int>] = [:]
    private(set) var profiles: [TrainerProfileEntry] = []
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    private(set) var profileWarning: TrainerTextToken?
    /// The session's status for views that show busy state or errors.
    private(set) var backendStatus: TrainerBackendStatus
    /// The admission part of the status, which controls read so that request
    /// churn does not redraw them.
    private(set) var admission: TrainerBackendAdmission
    var searchQuery = ""
    var numericControlsExpanded = false
    var equipmentSearch = ""
    var selectedEquipmentSlot: DeadCellsEquipmentSlot?
    var shortcutSettingsPresented = false
    var profilesPresented = false
    var diagnosticsPresented = false

    private let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    private var shortcuts: DeadCellsShortcutStore
    @ObservationIgnored private lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.shortcutRegistrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }

    private var backendSession: TrainerBackendSession { services.session }
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var busy: Bool { backendStatus.busy }

    // Only the focused editor remains interactive during Refresh. Keep its
    // commit local until the reply confirms which run still owns it.
    enum ValueEdit {
        case value(String, Double)
        case ammo(Int, slot: String, token: Int)
        case multiplier(DeadCellsLocalMultiplier, Double)
        case cellsMultiplier(Int)
    }
    private typealias LiveRefresh = TrainerRefreshEdit<ValueEdit>
    private var liveRefresh: LiveRefresh?

    func commitValueEdit(_ edit: ValueEdit) {
        if let liveRefresh, canKeepLiveDraft {
            if case let .value(field, value) = edit, value == liveValue(field) { return }
            liveRefresh.hold(edit, generation: editGeneration)
            return
        }
        switch edit {
        case let .value(field, value): setLiveValue(field, value: value)
        case let .ammo(value, slot, token): setLiveAmmo(value, slot: slot, token: token)
        case let .multiplier(field, value): setLocalMultiplier(field, value)
        case let .cellsMultiplier(value): setCellsMultiplier(value)
        }
    }

    var canKeepLiveDraft: Bool {
        liveRefresh != nil && liveReady && admission.issue(for: DeadCellsCommand.liveSet, connected: true) == nil
    }

    var statusTitle: TrainerTextToken {
        if liveReady {
            return .init(key: admission.requiresTargetRestart ? "deadcells.status.readOnly" : "host.connected")
        }
        switch disconnectCheck {
        case .pending: return .init(key: "deadcells.status.disconnectPending")
        case .unknown: return .init(key: "host.diagnostics.unknown")
        case .refused: return .init(key: "host.diagnostics.failed")
        case nil: break
        }
        if launching || launchAwaitingApplication { return .init(key: "deadcells.status.launching") }
        if live?.phase == .waiting { return .init(key: "deadcells.status.waiting") }
        return .init(key: "host.disconnected")
    }

    var connectionDetailText: TrainerTextToken {
        if admission.requiresTargetRestart { return .init(key: "host.backend.admission.targetRestartRequired") }
        if launching || launchAwaitingApplication || live?.phase == .waiting { return .init(key: "deadcells.status.waiting") }
        if liveReady { return .init(key: "host.connected") }
        if disconnectCheck == .unknown { return .init(key: "deadcells.live.unknownOutcome") }
        if case .refused(let reason) = disconnectCheck { return reason }
        if detached || recheckingPID != nil { return statusTitle }
        return .init(key: "deadcells.status.connectionUnavailable")
    }

    var hostCurrentIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        if admission.requiresTargetRestart {
            issues.append(.init(id: "deadcells.restartRequired", text: connectionDetailText,
                                title: .init(key: "deadcells.status.readOnly")))
        }
        if let runtimeIssue {
            issues.append(.init(id: "deadcells.runtime", text: runtimeIssue, title: .init(key: "host.refreshStatus")))
        }
        return issues
    }

    var connectionMode: TrainerHostConnectionMode { .attachable }
    var launchActionFromHost: (@MainActor () -> Void)? { launchGame }
    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        if admission.requiresTargetRestart && gameRunning {
            return .unavailable(title: .init(key: "host.connectGame"), reason: connectionDetailText)
        }
        if liveReady {
            return .action(title: .init(key: "host.disconnectGame"), enabled: unavailableReason(.liveDisable) == nil,
                           perform: disconnectFromHost)
        }
        if recheckingPID != nil {
            return .action(title: .init(key: "host.refreshStatus"), enabled: unavailableReason(.liveState) == nil,
                           perform: refreshFromHost)
        }
        if launching || launchAwaitingApplication || live?.phase == .waiting {
            return .action(title: statusTitle, enabled: false)
        }
        if gameRunning {
            return .action(title: .init(key: "host.connectGame"), enabled: unavailableReason(.liveState) == nil,
                           perform: { self.connectFromHost(reason: .manual) })
        }
        return .action(title: .init(key: "host.launchGame"), enabled: unavailableReason(.liveLaunch) == nil,
                       perform: launchGame)
    }
    var hostActionsEnabled: Bool { backendActionUnavailableKey == nil }
    var canAcceptRuntimeAction: Bool { !busy && !backendStatus.requiresTargetRestart }

    var backendActionUnavailableKey: String? {
        if !backendStatus.backendAvailable { return "host.backend.error.unavailable" }
        if !backendStatus.protocolCompatible { return "host.backend.error.protocolMismatch" }
        if busy || launching || terminationTarget != nil { return "deadcells.status.backendBusy" }
        return nil
    }

    /// Core answers from the command contract for the backend, target
    /// ownership and an unknown outcome. The module adds its own request lane.
    /// A control, its shortcut and its search result all read this.
    func unavailableReason(_ command: DeadCellsCommand) -> TrainerTextToken? {
        admission.issue(for: command, connected: connected)
            ?? (busy ? TrainerTextToken(key: "deadcells.status.backendBusy") : nil)
    }

    /// A desired edit queues behind requests in flight, so only Core's answer
    /// holds it back.
    var desiredUnavailableReason: TrainerTextToken? {
        if liveReady { return unavailableReason(.liveSet) }
        return admission.issue(for: DeadCellsCommand.setDesired, connected: false)
    }

    var liveValueUnavailableReason: TrainerTextToken {
        liveReady ? .init(key: "deadcells.status.notAvailableInRun") : connectionDetailText
    }

    /// Live controls reflect native readback. Before a run, the same rows
    /// edit the player's stored desired settings without marking them active.
    var infiniteHealthEnabled: Bool {
        liveReady ? live?.flag("lifeLock") == true : pendingInfiniteHealth?.visible ?? infiniteHealth
    }
    var gameSpeedRange: ClosedRange<Double> { DeadCellsGameSpeed.range }
    var gameSpeed: Double {
        liveReady ? liveValue("gameSpeed") ?? DeadCellsGameSpeed.defaultValue
            : pendingGameSpeed?.visible ?? acknowledgedGameSpeed
    }

    func gameSpeedText(_ value: Double) -> String {
        let tenths = value * 10
        if abs(tenths.rounded() - tenths) > 0.0001 {
            return String(format: "%.2f", value)
        }
        return DeadCellsGameSpeed.text(value)
    }

    private func normalizedMultiplier(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    init(services: TrainerModuleServices, defaults: UserDefaults = .standard) {
        self.services = services
        self.shortcuts = DeadCellsShortcutStore(defaults: defaults)
        target = services.targetObservation
        backendStatus = services.backendStatus
        admission = services.backendStatus.admission
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            self.backendStatus = current
            if self.admission != current.admission { self.admission = current.admission }
            if !self.wardrobeOwnershipConfirmed { self.clearWardrobeChoices() }
            // Automatic replacement starts a client without calling backendDidStart.
            // Seed its offline settings before any refresh can return fresh defaults.
            if !previous.backendAvailable, current.backendAvailable, self.terminationTarget == nil,
               let settings = self.acknowledgedSettings,
               self.admission.issue(for: DeadCellsCommand.restoreDesired, connected: false) == nil {
                self.send(.restoreDesired(settings), operation: "host.refreshStatus", announceSuccess: false)
            }
        }
        installShortcuts()
    }

    isolated deinit {
        startupProbe?.cancel()
        launchRetry?.cancel()
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard hostActionsEnabled, !admission.requiresTargetRestart, !liveReady, !launching,
              unavailableReason(.liveState) == nil else { return }
        if detached {
            guard reason == .manual, let pid = sessionPID else { return }
            connectionChange = .reconnect(pid: pid)
            send(.liveState, operation: "host.connectGame", announceSuccess: false,
                 completion: { [weak self] _ in self?.connectionChange = nil })
            return
        }
        guard gameRunning, recheckingPID == nil, disconnectCheck == nil else { return }
        runtimeIssue = nil
        send(.liveState, operation: "host.connectGame", announceSuccess: false, completion: { [weak self] success in
            guard let self, success else { return }
            self.loadOfficialItemDescriptionsIfMissing()
            if self.live?.phase == .waiting { self.startStartupProbe() }
        })
    }

    func disconnectFromHost() {
        guard liveReady, hostActionsEnabled, let pid = live?.pid, unavailableReason(.liveDisable) == nil else { return }
        connectionChange = .detach(pid: pid)
        clearWardrobeChoices()
        let failed = { [weak self] (failure: BackendFailure) in
            guard let self, self.recheckingPID == pid, self.disconnectCheck == .pending else { return }
            self.disconnectCheck = failure.outcomeUnknown ? .unknown :
                .refused(.init(key: failure.presentation, arguments: failure.presentationArguments))
            self.runtimeIssue = self.connectionDetailText
        }
        send(.liveDisable, operation: "host.disconnectGame", announceSuccess: false,
             reply: { if let failure = $0.failure { failed(failure) } }, failed: failed,
             completion: { [weak self] _ in self?.connectionChange = nil })
    }

    func backendDidStart() { refreshFromHost() }

    private func loadOfficialItemDescriptionsIfMissing() {
        let lifecycle = backendSession.lifecycleID
        guard officialItemDescriptions == nil, descriptionReadLifecycle != lifecycle else { return }
        descriptionReadLifecycle = lifecycle
        backendSession.send(DeadCellsCommand.itemDescriptionCatalog, connected: false,
                            operation: "deadcells.op.itemDescriptions", announceSuccess: false,
                            reply: { [weak self] reply in
            guard let self, self.backendSession.lifecycleID == lifecycle, reply.success,
                  let descriptions = reply.result?["itemDescriptions"] as? [String: [String: String]],
                  !descriptions.isEmpty else { return }
            self.officialItemDescriptions = descriptions
        }, completion: { [weak self] _ in
            if self?.descriptionReadLifecycle == lifecycle { self?.descriptionReadLifecycle = nil }
        })
    }

    func officialItemDescription(_ itemID: String, language: TrainerPresentationLanguage) -> String? {
        officialItemDescriptions?[itemID]?[language.rawValue]
    }

    func beginTerminationFromHost() {
        terminationTarget = services.targetObservation
        stopStartupProbe()
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard hasReadyOwnedRun, live?.hasActiveEffects == true,
              services.targetObservation == (terminationTarget ?? target),
              admission.issue(for: DeadCellsCommand.liveDisable, connected: true) == nil else {
            completion()
            return
        }
        // Core has drained admitted requests; send one reset to the same
        // owned process and wait for its receipt. Never stop the game itself.
        send(.liveDisable, operation: "host.disableAll", announceSuccess: false,
             completion: { _ in completion() })
    }

    func refreshFromHost() {
        guard hostActionsEnabled else { return }
        let request: DeadCellsRequest = if !detached && sessionPID != nil {
            admission.requiresTargetRestart || recheckingPID != nil ? .liveReadOnlyState : .liveState
        } else {
            .status
        }
        guard unavailableReason(request.command) == nil else { return }
        let refresh = request.command == .liveState ? LiveRefresh() : nil
        let profile = live?.permanentRunes?.profileGeneration
        send(request, operation: "host.refreshStatus", announceSuccess: false, started: { [weak self] in
            self?.liveRefresh = refresh
        }, reply: { [weak self] reply in
            guard let self, let refresh, self.liveRefresh === refresh else { return }
            // Retire the hold before committing: the multiplier must compare
            // against the observation, not against its own pending display.
            self.liveRefresh = nil
            refresh.finish(reply, generation: self.editGeneration, services: self.services) { edit, result in
                // A stale response can deliberately leave the previous ready run visible.
                guard let observed = result["live"] as? [String: Any],
                      observed["phase"] as? String == DeadCellsLiveObservation.Phase.ready.rawValue,
                      observed["pid"] as? Int32 == self.live?.pid,
                      profile == self.live?.permanentRunes?.profileGeneration,
                      self.liveReady, self.runtimeIssue == nil, self.hostActionsEnabled,
                      self.unavailableReason(.liveSet) == nil else { return false }
                if case let .value(field, _) = edit, self.liveValue(field) == nil { return false }
                self.commitValueEdit(edit)
                return true
            }
        }, completion: { [weak self] success in
            if self?.liveRefresh === refresh { self?.liveRefresh = nil }
            if success { self?.loadOfficialItemDescriptionsIfMissing() }
        })
    }

    private func launchGame() {
        // An owned launch starts a process; it never writes to the old one.
        // Recheck a missing observation before asking the worker, which also
        // refuses launch if a matching game is running. Neither clears trust.
        guard hostActionsEnabled, !gameRunning, !launchRequest.isAwaitingApplication,
              unavailableReason(.liveLaunch) == nil else { return }
        if admission.requiresTargetRestart {
            services.refreshTargetPresence()
            guard !gameRunning else { return }
        }
        guard launchRequest.begin() else { return }
        runtimeIssue = nil
        send(.liveLaunch, operation: "host.launchGame", announceSuccess: false, completion: { [weak self] success in
            guard let self else { return }
            self.launchRequest.finish(success: success, applicationPresent: self.gameRunning)
            if self.launchRequest.isAwaitingApplication {
                self.launchRetry = Task { @MainActor [weak self] in
                    // Allow a genuine retry if Steam accepted the open but no app appeared.
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    self?.stopWaitingForLaunch()
                }
            }
            if success {
                self.loadOfficialItemDescriptionsIfMissing()
                if self.live?.phase == .waiting { self.startStartupProbe() }
            }
        })
    }

    private func stopWaitingForLaunch(applicationObserved: Bool = false) {
        launchRetry?.cancel()
        launchRetry = nil
        if applicationObserved {
            launchRequest.observeApplication()
        } else {
            launchRequest.stopWaiting()
        }
    }

    func hostDidBecomeActive() {
        if !detached, sessionPID != nil { refreshFromHost() }
    }

    private func startStartupProbe() {
        stopStartupProbe()
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        startupProbe = Task { @MainActor [weak self] in
            while !Task.isCancelled && ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { break }
                guard let self, self.live?.phase == .waiting, let pid = self.live?.pid else { break }
                // A launch-owned executable need not have an NSWorkspace
                // application record. Let Core's existing PID/path probe admit it.
                if self.target.processIdentifier != pid { self.services.refreshTargetPresence() }
                guard self.live?.pid == pid else { break }
                // Only Core's fresh lifetime evidence, not the waiting receipt
                // or a worker restart, can release the old process's lock.
                guard self.target.processIdentifier == pid, !self.admission.requiresTargetRestart else { continue }
                if self.unavailableReason(.liveState) == nil {
                    self.send(.liveState, operation: "host.refreshStatus", announceSuccess: false)
                }
            }
        }
    }

    private func stopStartupProbe() {
        startupProbe?.cancel()
        startupProbe = nil
    }

    // MARK: Observed gameplay

    func liveValue(_ field: String) -> Double? {
        liveReady ? live?.value(field) : nil
    }

    func liveValueUnavailableReason(_ field: String) -> TrainerTextToken? {
        guard liveValue(field) != nil else { return liveValueUnavailableReason }
        return unavailableReason(.liveSet)
    }

    func setLiveValue(_ field: String, value: Double) {
        guard value.isFinite, let current = liveValue(field), current != value else { return }
        if let integer = Int(exactly: value) {
            setLive(field, value: integer, operation: "host.refreshStatus")
        } else {
            setLive(field, value: value, operation: "host.refreshStatus")
        }
    }

    func setLiveAmmo(_ value: Int, slot: String, token: Int) {
        guard liveReady, unavailableReason(.liveSet) == nil, let runID = live?.runId,
              let ammo = live?.ammunition?[slot], ammo.token == token,
              (0...ammo.capacity).contains(value), ammo.current != value else { return }
        send(.liveAmmo(runID: runID, slot: slot, token: token, value: value), operation: DeadCellsWorkbench.ammo.titleKey)
    }

    private func setLive(
        _ field: String, value: Any, operation: String, announceSuccess: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard liveReady, unavailableReason(.liveSet) == nil else { completion?(false); return }
        send(.liveSet(field: field, value: value), operation: operation, announceSuccess: announceSuccess,
             completion: completion)
    }

    func performLiveEncounter(_ action: String, exitID: String? = nil) {
        guard liveReady, unavailableReason(.liveEncounter) == nil,
              let runID = live?.runId, let sceneID = live?.encounter?.sceneId else { return }
        if action == "exit" {
            guard let exitID, liveExits.contains(where: { $0.id == exitID }) else { return }
        }
        let title = switch action {
        case "exit": DeadCellsCheats.teleportToExit.label.rawKey
        case "teleporters": DeadCellsCheats.activateTeleporters.label.rawKey
        default: DeadCellsCheats.revealMap.label.rawKey
        }
        send(.liveEncounter(action: action, runID: runID, sceneID: sceneID, exitID: exitID), operation: title)
    }

    func runActionUnavailableReason(_ id: String) -> TrainerTextToken? {
        switch id {
        case "refillFlasks":
            guard liveValue("healings") != nil else { return liveValueUnavailableReason }
            return unavailableReason(.liveRefillFlasks)
        case "addScroll":
            guard liveReady else { return liveValueUnavailableReason }
            return unavailableReason(.liveAddScroll)
        case "liftCurse": return liveValueUnavailableReason("curseCounter")
        case "clearMalaise": return liveValueUnavailableReason("heroInfection")
        case "freezeTimer": return freezeTimerUnavailableReason
        case "refreshShop", "restockShop":
            guard liveReady, live?.encounter != nil else { return liveValueUnavailableReason }
            return unavailableReason(id == "refreshShop" ? .liveRefreshShop : .liveRestockShop)
        case "revealMap", "activateTeleporters", "teleportToExit":
            guard liveReady, live?.encounter != nil else { return liveValueUnavailableReason }
            if let issue = unavailableReason(.liveEncounter) { return issue }
            if id == "teleportToExit", effectiveLiveExit == nil {
                return .init(key: "deadcells.status.noExitAvailable")
            }
            return nil
        default: return .init(key: "deadcells.live.actionUnavailable")
        }
    }

    func canPerformRunAction(_ id: String) -> Bool { runActionUnavailableReason(id) == nil }

    func performRunShortcut(_ id: String) {
        guard canPerformRunAction(id) else { return }
        switch id {
        case "refillFlasks":
            guard let runID = live?.runId else { return }
            send(.liveRefillFlasks(runID: runID), operation: DeadCellsCheats.refillFlasks.label.rawKey)
        case "addScroll":
            guard let runID = live?.runId else { return }
            send(.liveAddScroll(runID: runID), operation: DeadCellsCheats.addScroll.label.rawKey)
        case "liftCurse": setLive("curseCounter", value: 0, operation: DeadCellsCheats.liftCurse.label.rawKey)
        case "clearMalaise": setLive("heroInfection", value: 0, operation: DeadCellsCheats.clearMalaise.label.rawKey)
        case "freezeTimer": toggleFreezeTimer()
        case "revealMap": performLiveEncounter("reveal")
        case "activateTeleporters": performLiveEncounter("teleporters")
        case "refreshShop":
            guard let runID = live?.runId, let sceneID = live?.encounter?.sceneId else { return }
            send(.liveRefreshShop(runID: runID, sceneID: sceneID), operation: DeadCellsCheats.refreshShop.label.rawKey)
        case "restockShop":
            guard let runID = live?.runId, let sceneID = live?.encounter?.sceneId else { return }
            send(.liveRestockShop(runID: runID, sceneID: sceneID), operation: DeadCellsCheats.restockShop.label.rawKey)
        case "teleportToExit": performLiveEncounter("exit", exitID: effectiveLiveExit?.id)
        default: break
        }
    }

    private func nativeToggleField(_ id: String) -> String {
        switch id {
        case "invincibility": "invincible"
        case "infiniteFlasks": "unlimitedFlasks"
        case "freezeTimer": "stopGameTime"
        default: id
        }
    }

    func liveToggleUnavailableReason(_ id: String) -> TrainerTextToken? {
        if !liveReady { return desiredUnavailableReason }
        return live?.flag(nativeToggleField(id)) != nil ? unavailableReason(.liveSet) : liveValueUnavailableReason
    }

    private func desiredToggle(_ field: String) -> Bool {
        pendingToggles[field]?.visible ?? desiredToggles[field] ?? false
    }

    func liveTogglePresentation(_ id: String) -> TrainerFeaturePresentation {
        let field = nativeToggleField(id)
        let issue = liveToggleUnavailableReason(id)
        let observed = liveReady && live?.flag(field) == true
        let equipped = id != "rapidFire" && id != "infiniteAmmo" || liveEquipment.contains { item in
            guard item.slot == "weapon1" || item.slot == "weapon2" else { return false }
            if id == "rapidFire" { return item.ranged }
            return ["StartBow", "FastBow", "PreciseBow", "LongBow", "CloseCombatBow", "FrostBow", "HeavyBow", "MarkBow", "DualBow", "MagicBow", "Blowgun", "SonicCrossbow", "ThrowingKnife", "BulletBlade", "FrostCrossBow"].contains(item.itemId)
        }
        return .init(
            acknowledged: liveReady ? observed : desiredToggles[field] ?? false,
            pending: liveReady ? nil : pendingToggles[field],
            connected: liveReady,
            observedActive: observed && equipped,
            dormant: observed && !equipped,
            canActivate: liveReady && issue == nil,
            unavailableReason: issue
        )
    }

    func toggleLiveFeature(_ id: String) {
        let field = nativeToggleField(id)
        guard liveToggleUnavailableReason(id) == nil,
              let function = DeadCellsCheats.catalog.definition(id: id), function.kind == .toggle else { return }
        if liveReady, let state = live?.flag(field) {
            setLive(field, value: !state, operation: function.label.rawKey)
            return
        }
        let value = !desiredToggle(field)
        let requestID = TrainerDesiredIntents.enqueue(
            value, in: &pendingToggles[field], acknowledged: desiredToggles[field] ?? false
        )
        send(.setDesiredToggle(field: field, value: value), operation: function.label.rawKey, completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingToggles[field]) }
        })
    }

    private var freezeTimerUnavailableReason: TrainerTextToken? { liveToggleUnavailableReason("freezeTimer") }
    var freezeTimerPresentation: TrainerFeaturePresentation { liveTogglePresentation("freezeTimer") }
    func toggleFreezeTimer() { toggleLiveFeature("freezeTimer") }

    // MARK: Desired settings

    func setInfiniteHealth(_ value: Bool) {
        if liveReady {
            setLive("lifeLock", value: value, operation: value ? "host.feature.enable" : "host.feature.disable")
            return
        }
        // Queue first: a request refused before it is sent settles here too.
        let requestID = TrainerDesiredIntents.enqueue(value, in: &pendingInfiniteHealth, acknowledged: infiniteHealth)
        send(
            .setInfiniteHealth(value),
            operation: value ? "host.feature.enable" : "host.feature.disable",
            completion: { [weak self] _ in
                // The reply has been applied; only this request's entry retires.
                if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingInfiniteHealth) }
            }
        )
    }

    @discardableResult
    func setGameSpeed(_ rawValue: Double, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard desiredUnavailableReason == nil, gameSpeedRange.contains(rawValue) else { return false }
        let value = normalizedMultiplier(rawValue)
        guard abs(gameSpeed - value) >= 0.0001 else { return false }
        if liveReady {
            setLive("gameSpeed", value: value, operation: "deadcells.status.updatingGameSpeed",
                    announceSuccess: false, completion: completion)
            return true
        }
        let requestID = TrainerDesiredIntents.enqueue(value, in: &pendingGameSpeed, acknowledged: acknowledgedGameSpeed)
        send(
            .setGameSpeed(value),
            operation: "deadcells.status.updatingGameSpeed",
            announceSuccess: false,
            completion: { [weak self] success in
                if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingGameSpeed) }
                completion?(success)
            }
        )
        return true
    }

    func localMultiplier(_ field: DeadCellsLocalMultiplier) -> Double {
        // An edit is visible until its receipt; the observed row stays authoritative.
        if case let .multiplier(key, value) = liveRefresh?.heldValue(generation: editGeneration), key == field {
            return normalizedMultiplier(value)
        }
        return pendingMultipliers[field]?.visible ?? (liveReady ? liveValue(field.rawValue) : desiredMultipliers[field]) ?? 1.0
    }

    func localMultiplierUnavailableReason(_ field: DeadCellsLocalMultiplier) -> TrainerTextToken? {
        liveReady ? liveValueUnavailableReason(field.rawValue) : desiredUnavailableReason
    }

    func setLocalMultiplier(_ field: DeadCellsLocalMultiplier, _ rawValue: Double) {
        guard DeadCellsLocalMultiplier.range.contains(rawValue) else { return }
        let value = normalizedMultiplier(rawValue)
        let current = localMultiplier(field)
        guard value != current else { return }
        guard localMultiplierUnavailableReason(field) == nil else { return }
        let request: DeadCellsRequest = liveReady
            ? .liveSet(field: field.rawValue, value: value) : .setLocalMultiplier(field, value)
        let requestID = TrainerDesiredIntents.enqueue(value, in: &pendingMultipliers[field], acknowledged: current)
        send(request, operation: "deadcells.feature.\(field.rawValue)", announceSuccess: false, completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingMultipliers[field]) }
        })
    }

    var cellsMultiplier: Int {
        liveReady ? (liveValue("cellsMultiplier").flatMap(Int.init(exactly:)) ?? 1)
            : pendingCellsMultiplier?.visible ?? desiredCellsMultiplier
    }

    var cellsMultiplierRange: ClosedRange<Int> { 1 ... 20 }

    var cellsMultiplierUnavailableReason: TrainerTextToken? {
        liveReady ? liveValueUnavailableReason("cellsMultiplier") : desiredUnavailableReason
    }

    func setCellsMultiplier(_ value: Int) {
        guard cellsMultiplierRange.contains(value), value != cellsMultiplier, cellsMultiplierUnavailableReason == nil else {
            return
        }
        let operation = "deadcells.field.cellsMultiplier"
        if liveReady {
            setLive("cellsMultiplier", value: value, operation: operation, announceSuccess: false)
            return
        }
        let requestID = TrainerDesiredIntents.enqueue(
            value, in: &pendingCellsMultiplier, acknowledged: desiredCellsMultiplier
        )
        send(.setCellsMultiplier(value), operation: operation, announceSuccess: false, completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingCellsMultiplier) }
        })
    }

    func dropChance(_ field: String) -> Int {
        liveReady ? (liveValue(field).flatMap(Int.init(exactly:)) ?? -1)
            : pendingDropChances[field]?.visible ?? desiredDropChances[field] ?? -1
    }

    func dropChanceUnavailableReason(_ field: String) -> TrainerTextToken? {
        liveReady ? liveValueUnavailableReason(field) : desiredUnavailableReason
    }

    func setDropChance(_ field: String, _ value: Int) {
        guard (-1...100).contains(value), value != dropChance(field), dropChanceUnavailableReason(field) == nil else { return }
        let operation = "deadcells.field.\(field)"
        if liveReady {
            setLive(field, value: value, operation: operation, announceSuccess: false)
            return
        }
        let requestID = TrainerDesiredIntents.enqueue(
            value, in: &pendingDropChances[field], acknowledged: desiredDropChances[field] ?? -1
        )
        send(.setDropChance(field: field, value: value), operation: operation, announceSuccess: false, completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingDropChances[field]) }
        })
    }

    /// Validates a finished Game Speed field edit once; no keystroke commits.
    func gameSpeedCompletion(
        _ completion: TrainerTextField.Completion,
        localization: TrainerLocalizationStore
    ) -> String {
        guard completion.changed else { return completion.text }
        let current = gameSpeedText(gameSpeed)
        if let reason = desiredUnavailableReason {
            return completion.rejected(message: localization.string(reason), restoring: current)
        }
        let raw = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), gameSpeedRange.contains(value) else {
            let message = liveReady ? "deadcells.error.liveGameSpeedRange" : "deadcells.error.gameSpeedRange"
            return completion.rejected(message: localization.string(message), restoring: current)
        }
        setGameSpeed(value)
        return gameSpeedText(gameSpeed)
    }

    func featurePresentation(_ cheat: TrainerCheatDefinition) -> TrainerFeaturePresentation {
        if cheat.kind == .toggle && cheat.id != DeadCellsCheats.infiniteHealth.id {
            return liveTogglePresentation(cheat.id)
        }
        let supported = cheat.id == DeadCellsCheats.infiniteHealth.id
        let observed = liveReady && live?.flag("lifeLock") == true
        return TrainerFeaturePresentation(
            acknowledged: liveReady ? observed : infiniteHealth,
            pending: liveReady ? nil : pendingInfiniteHealth,
            supported: supported,
            connected: connected,
            observedActive: observed,
            canActivate: connected,
            unavailableReason: desiredUnavailableReason
        )
    }

    func toggle(_ cheat: TrainerCheatDefinition) {
        guard cheat.kind == .toggle else { return }
        if cheat.id == DeadCellsCheats.infiniteHealth.id {
            setInfiniteHealth(!infiniteHealthEnabled)
        } else {
            toggleLiveFeature(cheat.id)
        }
    }

    func disableAll() {
        let request: DeadCellsRequest = liveReady ? .liveResetAll : .disableAll
        guard unavailableReason(request.command) == nil else { return }
        send(request, operation: "host.disableAll")
    }

    func makeSettingsEditor(snapshotID: String? = nil) -> TrainerToolWindowContent {
        TrainerSaveEditorModel.makeWindow(
            session: backendSession, snapshotID: snapshotID, titleKey: "deadcells.saveEditor.title",
            domainIcons: [
                "progression": .unlock, "checkpoint": .flag,
                "assist": .medicalShield, "assistCurrent": .heart,
                "options": .settings, "custom": .controls,
            ]
        )
    }

    // MARK: Profiles and diagnostics

    func listProfiles() {
        send(.listProfiles, operation: "deadcells.manage.profiles", announceSuccess: false)
    }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        profileWarning = nil
        send(
            .saveProfile(name: name, shortcuts: shortcuts.payload()),
            operation: "deadcells.profile.saveCurrent",
            completion: completion
        )
    }

    func loadProfile(_ name: String) {
        guard unavailableReason(.loadProfile) == nil else { return }
        profileWarning = nil
        send(.loadProfile(name: name), operation: "deadcells.profile.load", completion: { [weak self] success in
            guard success, let self else { return }
            self.profileGeneration &+= 1
            if self.liveReady { self.refreshFromHost() }
        })
    }

    func deleteProfile(_ name: String) {
        send(.deleteProfile(name: name), operation: "host.delete")
    }

    func clearProfileWarning() {
        profileWarning = nil
    }

    func runDiagnostics() {
        send(.diagnostics, operation: "deadcells.manage.diagnostics", announceSuccess: false)
    }

    func openDiagnostics() {
        guard hostActionsEnabled else { return }
        diagnosticsPresented = true
        runDiagnostics()
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(
            .diagnostics,
            operation: "deadcells.diagnostics.export",
            announceSuccess: false,
            reply: { [weak self] reply in
                self?.services.exportDiagnosticReply(reply, report: { $0["diagnostics"] as? [String: Any] },
                                                     saveHandler: saveHandler)
            }
        )
    }

    // MARK: Shortcuts

    func shortcutText(_ action: DeadCellsShortcutAction) -> String {
        shortcuts.chord(action).displayText
    }

    func runShortcutText(_ id: String) -> String? {
        DeadCellsShortcutAction(rawValue: id).map { shortcutText($0) }
    }

    @discardableResult
    func setShortcut(_ action: DeadCellsShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch shortcuts.set(action, chord: chord) {
        case .applied:
            installShortcuts()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    func resetShortcuts() {
        guard shortcuts.reset() else { return }
        installShortcuts()
    }

    var shortcutEditingUnavailableKey: String? {
        shortcuts.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }

    private func installShortcuts() {
        hotkeys.register(
            DeadCellsShortcutStore.orderedActions.map {
                HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0))
            }
        )
    }

    private func performShortcut(_ rawValue: String) {
        guard !shortcutSettingsPresented, let action = DeadCellsShortcutAction(rawValue: rawValue) else {
            return
        }
        switch action {
        case .infiniteHealth:
            guard desiredUnavailableReason == nil else { return }
            setInfiniteHealth(!infiniteHealthEnabled)
        case .decreaseGameSpeed, .increaseGameSpeed:
            let delta = action == .decreaseGameSpeed ? -DeadCellsGameSpeed.step : DeadCellsGameSpeed.step
            let range = gameSpeedRange
            setGameSpeed(min(range.upperBound, max(range.lowerBound, gameSpeed + delta)))
        case .disableAll:
            disableAll()
        case .invincibility, .infiniteFlasks, .noMalaise, .unlimitedJumps, .revealHidden, .freeMovement, .ignoreDoorConditions, .noSkillCooldowns, .noKnockback,
             .oneHitKills, .invisible, .rapidFire, .infiniteGold, .infiniteCells, .infiniteAmmo:
            toggleLiveFeature(action.rawValue)
        case .freezeTimer, .refillFlasks, .liftCurse, .clearMalaise, .addScroll, .revealMap, .activateTeleporters, .refreshShop,
             .teleportToExit, .restockShop:
            performRunShortcut(action.rawValue)
        }
    }

    // MARK: Backend replies

    func send(
        _ request: DeadCellsRequest,
        operation: String,
        announceSuccess: Bool = true,
        started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        failed: ((BackendFailure) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        switch request {
        case .liveWearOutfit, .liveWearHead: clearWardrobeChoices()
        default: break
        }
        backendSession.send(
            request.command,
            connected: connected,
            params: request.params,
            operation: operation,
            announceSuccess: announceSuccess,
            started: started,
            reply: reply,
            failed: failed,
            completion: completion
        )
    }

    /// A retired target's reply only contributes process-independent metadata.
    func applyStaleBackendPayload(_ payload: [String: Any]) {
        liveRefresh = nil
        applyProfileMetadata(payload)
    }

    private func applyProfileMetadata(_ payload: [String: Any]) {
        if let rows = payload["profiles"],
           let data = try? JSONSerialization.data(withJSONObject: rows),
           let decoded = try? JSONDecoder().decode([TrainerProfileEntry].self, from: data)
        {
            profiles = decoded
        }
        if let profileShortcuts = payload["shortcuts"] as? [String: Any] {
            switch shortcuts.applyProfile(profileShortcuts) {
            case .applied:
                profileWarning = nil
                installShortcuts()
            case .unsupportedLayoutVersion(let version):
                profileWarning = TrainerTextToken(
                    key: "deadcells.error.profileShortcutLayoutUnsupported",
                    arguments: [String(version)]
                )
            case .invalidLayoutVersion:
                profileWarning = TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
            case .storageUnavailable:
                profileWarning = TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
            }
        }
        if let path = payload["profileRecoveryPath"] as? String {
            profileWarning = TrainerTextToken(key: "deadcells.profile.corruptCopySaved", arguments: [path])
        }
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyProfileMetadata(payload)
        if let observation = payload["live"] {
            installLiveObservation(observation)
        }
        if let report = payload["diagnostics"] as? [String: Any],
           let checks = report["checks"] as? [[String: Any]]
        {
            diagnostics = checks.compactMap(TrainerDiagnosticCheck.decode)
        }
        if let desired = payload["desired"] as? [String: Any] {
            acknowledgedSettings = desired
            for field in DeadCellsCheats.runSettings {
                if let chance = desired[field.id] as? Int, chance != desiredDropChances[field.id] {
                    desiredDropChances[field.id] = chance
                }
            }
            for field in DeadCellsLocalMultiplier.allCases {
                if let value = (desired[field.rawValue] as? NSNumber)?.doubleValue, value != desiredMultipliers[field] {
                    desiredMultipliers[field] = value
                }
            }
            if let cells = desired["cellsMultiplier"] as? Int, cells != desiredCellsMultiplier {
                desiredCellsMultiplier = cells
            }
            let toggles = desired.compactMapValues { $0 as? Bool }
            if desiredToggles != toggles { desiredToggles = toggles }
            if let value = desired[DeadCellsCheats.infiniteHealth.id] as? Bool, value != infiniteHealth {
                infiniteHealth = value
            }
            if let value = (desired[DeadCellsCheats.gameSpeed.id] as? NSNumber)?.doubleValue,
               value != acknowledgedGameSpeed
            {
                acknowledgedGameSpeed = value
            }
        }
    }

    private func installLiveObservation(_ raw: Any) {
        do {
            let data = try JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed])
            var observation = try JSONDecoder().decode(DeadCellsLiveObservation.self, from: data)
            if let monitoredPID = target.processIdentifier, let observedPID = observation.pid,
               monitoredPID != observedPID { return }
            if observation.phase == .stale {
                guard let live, live.phase == .ready, observation.pid == live.pid,
                      observation.runId == live.runId else { return }
                clearWardrobeChoices()
                runtimeIssue = .init(key: "deadcells.live.observationDelayed")
                return
            }
            if observation.phase == .stopped {
                clearLiveObservation()
                return
            }
            // The old disable receipt cannot confirm a new observation. Only
            // fresh readback can settle the intent; never resend the reset.
            switch disconnectCheck {
            case .unknown: return
            case .pending:
                guard observation.pid == recheckingPID, observation.phase == .ready,
                      observation.effectsCleared else { return }
                detached = true
                runtimeIssue = nil
            case .refused(let reason):
                runtimeIssue = reason
            case nil:
                runtimeIssue = nil
            }
            disconnectCheck = nil
            recheckingPID = nil
            if observation.phase == .ready, target.isRunning {
                switch connectionChange {
                case .detach(let pid) where pid == observation.pid:
                    if observation.effectsCleared {
                        if !detached { runGeneration &+= 1 }
                        detached = true
                        selectedLiveExitID = nil
                    } else {
                        runtimeIssue = .init(key: "deadcells.live.actionUnavailable")
                    }
                case .reconnect(let pid) where pid == observation.pid:
                    if detached { runGeneration &+= 1 }
                    detached = false
                default: break
                }
            }
            if observation.phase != .waiting { stopStartupProbe() }
            let runChanged = live?.pid != observation.pid || live?.runId != observation.runId
                || (live?.phase == .ready) != (observation.phase == .ready)
            if runChanged {
                runGeneration &+= 1
            }
            if runChanged || live?.encounter?.sceneId != observation.encounter?.sceneId
                || !observation.exits.contains(where: { $0.id == selectedLiveExitID }) {
                selectedLiveExitID = nil
            }
            if detached || !wardrobeOwnershipConfirmed {
                observation.clearWardrobeChoices()
            } else if let live {
                observation.retainWardrobeChoices(from: live)
            }
            if detached || runChanged || observation.phase != .ready {
                selectedMutationToAdd = nil
                selectedMutationToRemove = nil
            } else {
                // The page may be hidden when a choice disappears.
                if let id = selectedMutationToRemove, observation.activeMutations?.contains(where: { $0.id == id }) != true {
                    selectedMutationToRemove = nil
                }
                if let id = selectedMutationToAdd, !observation.availableMutations.contains(where: { $0.id == id }) {
                    selectedMutationToAdd = nil
                }
            }
            if live != observation { live = observation }
            if !detached, observation.phase == .ready, runChanged || selectedLiveEquipment == nil {
                selectedEquipmentSlot = observation.equipment?.first.flatMap { DeadCellsEquipmentSlot(rawValue: $0.slot) }
            }
            // Only a current, accepted ready observation can start restoration.
            // A separate typed write keeps unknown outcomes tied to this process.
            if observation.preferencesPending == true, liveReady, terminationTarget == nil,
               let pid = observation.pid, target.processIdentifier == pid, let runID = observation.runId,
               unavailableReason(.liveApplyPreferences) == nil {
                send(.liveApplyPreferences(pid: pid, runID: runID), operation: "host.refreshStatus", announceSuccess: false)
            }
        } catch {
            clearLiveObservation()
            runtimeIssue = .init(key: "host.backend.error.protocolError")
        }
    }

    private var wardrobeOwnershipConfirmed: Bool {
        admission.backendAvailable && admission.protocolCompatible
            && admission.targetOwnershipIssue == nil && !admission.requiresTargetRestart
    }

    private func clearWardrobeChoices() {
        guard var current = live, current.outfitSelection != nil || current.headSelection != nil else { return }
        current.clearWardrobeChoices()
        live = current
    }

    private func clearLiveObservation(rechecking pid: Int32? = nil, retiringWorker: Bool = false) {
        stopStartupProbe()
        if live != nil { runGeneration &+= 1 }
        live = nil
        selectedEquipmentSlot = nil
        selectedMutationToAdd = nil
        selectedMutationToRemove = nil
        recheckingPID = pid
        if pid == nil { detached = false }
        // A replacement worker inherits the warning, never the old owner.
        if !retiringWorker || disconnectCheck != .unknown {
            disconnectCheck = nil
            if pid != nil, case .detach = connectionChange { disconnectCheck = .pending }
            runtimeIssue = nil
        }
        connectionChange = nil
        selectedLiveExitID = nil
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        let previous = target
        target = observation
        if observation.isRunning { stopWaitingForLaunch(applicationObserved: true) }
        diagnostics = []
        if !observation.isRunning || (observation.processIdentifier != nil && sessionPID != observation.processIdentifier) {
            clearLiveObservation()
        } else if previous.isRunning, previous != observation, live?.phase == .ready {
            // A definitive launch may follow discovery of this PID. Retire the
            // run immediately; Core's refresh can confirm the worker still owns it.
            clearLiveObservation(rechecking: live?.pid)
        }
    }

    func backendWillRestart() { clearLiveObservation(retiringWorker: true) }

    func backendDidStop() {
        launchRequest.requestInterrupted()
        clearLiveObservation(retiringWorker: true)
        diagnostics = []
        // Only accepted settings outlive the worker. Its queue and live
        // observation belong to the retired session.
        pendingInfiniteHealth = nil
        pendingGameSpeed = nil
        pendingMultipliers = [:]
        pendingCellsMultiplier = nil
        pendingDropChances = [:]
        pendingToggles = [:]
    }
}
