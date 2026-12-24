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
    let settings = DeadCellsDesiredSettings()
    let management = DeadCellsManagement()
    let equipment = DeadCellsEquipment()
    let runSelection = DeadCellsRunSelection()

    private var launchRequest = DeadCellsLaunchRequest.idle
    @ObservationIgnored private var launchRetry: Task<Void, Never>?
    private var launching: Bool { launchRequest.isSending }
    private var launchAwaitingApplication: Bool { launchRequest.isAwaitingApplication && !gameRunning }
    private var detached = false
    private var recheckingPID: Int32?
    private var rejectedOwnerRecheck: TrainerTargetObservation?
    private var sessionPID: Int32? { live?.pid ?? recheckingPID }
    private enum DisconnectCheck: Equatable { case pending, unknown, refused(TrainerTextToken) }
    private var disconnectCheck: DisconnectCheck?
    private enum ConnectionChange { case detach(pid: Int32), reconnect(pid: Int32) }
    @ObservationIgnored private var connectionChange: ConnectionChange?
    private var terminationTarget: TrainerTargetObservation?
    private var runtimeIssue: TrainerTextToken?
    @ObservationIgnored private var runProbe: Task<Void, Never>?
    /// How long a wait for a run is polled quickly, for a game that is just starting.
    @ObservationIgnored var quickRunProbe: Duration = .seconds(20)

    private(set) var runGeneration: UInt64 = 0 {
        didSet { settings.retireRun() }
    }
    var profileGeneration: UInt64 = 0
    var editGeneration: UInt64 { runGeneration &+ profileGeneration }
    var liveReady: Bool { !detached && hasReadyOwnedRun }

    private var hasReadyOwnedRun: Bool {
        guard let live, live.phase == .ready, let pid = live.pid, live.runId != nil,
              target.isRunning else { return false }
        return target.processIdentifier.map { $0 == pid } ?? true
    }
    var numericObservationDelayed: Bool { liveReady && runtimeIssue?.key == "deadcells.live.observationDelayed" }
    var connected: Bool { liveReady }
    private var gameRunning: Bool { target.isRunning || live?.pid != nil }
    let profileSection: DeadCellsProfileSection
    /// The session's status for views that show busy state or errors.
    private(set) var backendStatus: TrainerBackendStatus
    /// The admission part of the status, which controls read so that request
    /// churn does not redraw them.
    private(set) var admission: TrainerBackendAdmission
    var searchQuery = ""

    let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    var shortcuts: DeadCellsShortcutStore
    @ObservationIgnored lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.management.shortcutRegistrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }

    var backendSession: TrainerBackendSession { services.session }
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var busy: Bool { backendStatus.busy }

    private typealias LiveRefresh = TrainerRefreshEdit<ValueEdit>

    var connectionStatus: TrainerConnectionStatus {
        if liveReady {
            return admission.requiresTargetRestart ? .module(.init(key: "deadcells.status.readOnly")) : .connected
        }
        switch disconnectCheck {
        case .pending: return .module(.init(key: "deadcells.status.disconnectPending"))
        case .unknown: return .module(.init(key: "host.diagnostics.unknown"))
        case .refused: return .module(.init(key: "host.diagnostics.failed"))
        case nil: break
        }
        if launching || launchAwaitingApplication { return .module(.init(key: "deadcells.status.launching")) }
        if live?.phase == .waiting { return .module(.init(key: "deadcells.status.waiting")) }
        return .disconnected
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
    var canAcceptRuntimeAction: Bool { !backendStatus.blocksFollowingAction && !backendStatus.requiresTargetRestart }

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
            ?? (backendStatus.blocksFollowingAction ? TrainerTextToken(key: "deadcells.status.backendBusy") : nil)
    }

    init(services: TrainerModuleServices, defaults: UserDefaults = .standard) {
        self.services = services
        self.shortcuts = DeadCellsShortcutStore(defaults: defaults)
        target = services.targetObservation
        let status = services.backendStatus
        backendStatus = status
        admission = status.admission
        profileSection = DeadCellsProfileSection(status: status)
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            let speedWasAdmitted = self.admitsHeldSpeedShortcut
            self.backendStatus = current
            if self.admission != current.admission { self.admission = current.admission }
            if speedWasAdmitted, !self.admitsHeldSpeedShortcut { self.hotkeys.invalidateHeldPresses() }
            self.profileSection.observeStatus(current)
            if !self.wardrobeOwnershipConfirmed { self.clearWardrobeChoices() }
            // Automatic replacement starts a client without calling backendDidStart.
            // Seed its offline settings before any refresh can return fresh defaults.
            if !previous.backendAvailable, current.backendAvailable, self.terminationTarget == nil,
               let settings = self.settings.acknowledgedSettings,
               self.admission.issue(for: DeadCellsCommand.restoreDesired, connected: false) == nil {
                self.send(.restoreDesired(settings), operation: "host.refreshStatus", announceSuccess: false)
            }
        }
        installShortcuts()
    }

    isolated deinit {
        runProbe?.cancel()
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
        // A delayed launch callback must not undo a read-only refusal for
        // the same observation. Keep an explicit Connect attempt available.
        if rejectedOwnerRecheck == target, reason != .manual { return }
        rejectedOwnerRecheck = nil
        runtimeIssue = nil
        send(.liveState, operation: "host.connectGame", announceSuccess: false, completion: { [weak self] success in
            guard let self, success else { return }
            self.equipment.loadOfficialItemDescriptionsIfMissing(using: self.backendSession)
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

    func beginTerminationFromHost() {
        terminationTarget = services.targetObservation
        stopRunProbe()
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

    func refreshFromHost() { refreshStatus(interaction: .barrier) }

    private func refreshStatus(interaction: TrainerRequestInteraction) {
        guard hostActionsEnabled else { return }
        let request: DeadCellsRequest = if detached || sessionPID == nil {
            .status
        } else if admission.requiresTargetRestart {
            .liveObserve
        } else {
            recheckingPID != nil ? .liveReadOnlyState : .liveState
        }
        guard unavailableReason(request.command) == nil else { return }
        let refresh = request.command == .liveState ? LiveRefresh() : nil
        let profile = live?.permanentRunes?.profileGeneration
        send(request, operation: "host.refreshStatus", interaction: interaction, announceSuccess: false, started: { [weak self] in
            self?.settings.liveRefresh = refresh
        }, reply: { [weak self] reply in
            guard let self, let refresh, self.settings.liveRefresh === refresh else { return }
            // Retire the hold before committing: the multiplier must compare
            // against the observation, not against its own pending display.
            self.settings.liveRefresh = nil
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
            if self?.settings.liveRefresh === refresh { self?.settings.liveRefresh = nil }
            if success, let self { self.equipment.loadOfficialItemDescriptionsIfMissing(using: self.backendSession) }
        })
    }

    private func launchGame() {
        // An owned launch starts a process; it never writes to the old one.
        // Recheck a missing observation before asking the worker, which neither
        // launches nor connects to a game that already runs. Neither clears trust.
        guard hostActionsEnabled, !gameRunning, !launchRequest.isAwaitingApplication,
              unavailableReason(.liveLaunch) == nil else { return }
        services.refreshTargetPresence()
        guard !gameRunning, launchRequest.begin() else { return }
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
            if success { self.equipment.loadOfficialItemDescriptionsIfMissing(using: self.backendSession) }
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
        if !detached, sessionPID != nil { refreshStatus(interaction: .observation) }
    }

    /// Keep reading a game that is outside a run until a run starts. Settings
    /// chosen beforehand are applied then, and the player is in the game, not
    /// in this window, so nothing else would notice the run.
    private func startRunProbe() {
        guard runProbe == nil, terminationTarget == nil, !detached else { return }
        let quickUntil = ContinuousClock.now.advanced(by: quickRunProbe)
        runProbe = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval: Duration = ContinuousClock.now < quickUntil ? .milliseconds(400) : .seconds(2)
                do { try await Task.sleep(for: interval) } catch { break }
                guard let self, self.live?.phase == .waiting, let pid = self.live?.pid else { break }
                // A launch-owned executable need not have an NSWorkspace
                // application record. Let Core's existing PID/path probe admit it.
                if self.target.processIdentifier != pid { self.services.refreshTargetPresence() }
                guard self.live?.pid == pid else { break }
                // Only Core's fresh lifetime evidence, not the waiting receipt
                // or a worker restart, can release the old process's lock.
                guard self.target.processIdentifier == pid, !self.admission.requiresTargetRestart else { continue }
                if self.unavailableReason(.liveState) == nil {
                    self.send(.liveState, operation: "host.refreshStatus", announceSuccess: false, reply: { [weak self] in
                        // The worker refuses this process until the game restarts.
                        guard let self, let failure = $0.failure, self.live?.phase == .waiting,
                              failure.outcomeUnknown || failure.code == "restart_required" else { return }
                        self.clearLiveObservation()
                        // An unknown outcome raised Core's restart lock, which has its own issue.
                        guard !failure.outcomeUnknown else { return }
                        self.runtimeIssue = .init(key: failure.presentation, arguments: failure.presentationArguments)
                    })
                }
            }
        }
    }

    private func stopRunProbe() {
        runProbe?.cancel()
        runProbe = nil
    }

    // MARK: Observed gameplay

    // MARK: Backend replies

    func send(
        _ request: DeadCellsRequest,
        operation: String,
        interaction: TrainerRequestInteraction = .barrier,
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
            interaction: interaction,
            announceSuccess: announceSuccess,
            started: started,
            reply: reply,
            failed: failed,
            completion: completion
        )
    }

    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        if reply.command == BackendManagementCommand.diagnostics.rawValue,
           let payload = reply.result, payload["connected"] as? Bool == false,
           let decoded = reply.decodeManagementResult(BackendDiagnosticSummary.Nested.self) {
            if reply.isForCurrentTarget { applyBackendPayload(payload, diagnosticSummary: decoded.diagnostics) }
            else { applyStaleBackendPayload(payload) }
            return true
        }
        guard let command = BackendManagementCommand(rawValue: reply.command),
              [.listProfiles, .saveProfile, .loadProfile, .deleteProfile].contains(command),
              let inventory = reply.decodeManagementResult(DeadCellsProfileSection.OfflineInventory.self),
              let payload = reply.result else { return false }
        applyProfileMetadata(payload, inventory: inventory)
        if reply.isForCurrentTarget {
            if let desired = payload["desired"] as? [String: Any] { settings.apply(desired) }
        } else {
            settings.liveRefresh = nil
        }
        return true
    }

    /// A retired target's reply only contributes process-independent metadata.
    func applyStaleBackendPayload(_ payload: [String: Any]) {
        settings.liveRefresh = nil
        applyProfileMetadata(payload)
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, diagnosticSummary: nil)
    }

    private func applyBackendPayload(_ payload: [String: Any], diagnosticSummary: BackendDiagnosticSummary?) {
        applyProfileMetadata(payload)
        if let observation = payload["live"] {
            installLiveObservation(observation)
        }
        let desired = payload["desired"] as? [String: Any]
        let report = payload["diagnostics"] as? [String: Any]
        let reportState = report?["state"] as? [String: Any]
        let diagnosticDesired = reportState?["desired"] as? [String: Any] ?? desired
        if let diagnosticSummary { management.apply(diagnosticSummary, report: report, desired: diagnosticDesired) }
        else { management.apply(report, desired: diagnosticDesired) }
        if let desired { settings.apply(desired) }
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
                if recheckingPID != nil, disconnectCheck == nil { rejectedOwnerRecheck = target }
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
                        runSelection.selectedLiveExitID = nil
                    } else {
                        runtimeIssue = .init(key: "deadcells.live.actionUnavailable")
                    }
                case .reconnect(let pid) where pid == observation.pid:
                    if detached { runGeneration &+= 1 }
                    detached = false
                default: break
                }
            }
            if observation.phase != .waiting { stopRunProbe() }
            let runChanged = live?.pid != observation.pid || live?.runId != observation.runId
                || (live?.phase == .ready) != (observation.phase == .ready)
            if runChanged {
                runGeneration &+= 1
            }
            runSelection.reconcile(observation, changedRun: runChanged,
                                   changedScene: live?.encounter?.sceneId != observation.encounter?.sceneId,
                                   detached: detached)
            if detached || !wardrobeOwnershipConfirmed {
                observation.clearWardrobeChoices()
            } else if let live {
                observation.retainWardrobeChoices(from: live)
            }
            if live != observation { live = observation }
            if observation.phase == .waiting { startRunProbe() }
            if !detached, observation.phase == .ready, runChanged || selectedLiveEquipment == nil {
                equipment.selectedEquipmentSlot = observation.equipment?.first.flatMap { DeadCellsEquipmentSlot(rawValue: $0.slot) }
            }
            // Only a current, accepted ready observation can start restoration.
            // A separate typed write keeps unknown outcomes tied to this process.
            if observation.preferencesPending == true, liveReady, terminationTarget == nil,
               let pid = observation.pid, target.processIdentifier == pid, let runID = observation.runId,
               unavailableReason(.liveApplyPreferences) == nil {
                send(.liveApplyPreferences(pid: pid, runID: runID), operation: "deadcells.operation.applyPreferences",
                     announceSuccess: false)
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
        stopRunProbe()
        if live != nil { runGeneration &+= 1 }
        live = nil
        equipment.selectedEquipmentSlot = nil
        runSelection.clear()
        recheckingPID = pid
        if pid == nil { detached = false }
        // A replacement worker inherits the warning, never the old owner.
        if !retiringWorker || disconnectCheck != .unknown {
            disconnectCheck = nil
            if pid != nil, case .detach = connectionChange { disconnectCheck = .pending }
            runtimeIssue = nil
        }
        connectionChange = nil
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        let previous = target
        target = observation
        if observation.isRunning { stopWaitingForLaunch(applicationObserved: true) }
        management.clearDiagnostics()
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
        management.clearDiagnostics()
        settings.retireWorker()
    }
}
