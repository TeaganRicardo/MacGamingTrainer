import Combine
import Foundation
import Observation
import AppKit
import TrainerCore

@Observable
final class HadesModel: TrainerHostModel {
    private(set) var connected = false {
        didSet {
            if connected != oldValue, !canEditIntent { hotkeys.invalidateHeldPresses() }
            projectRequests()
        }
    }
    private(set) var pid: Int32?
    private(set) var version = ""
    private(set) var status = "disconnected"
    private(set) var scene = "unknown"
    private(set) var roomName: String?
    private(set) var exiting = false { didSet { projectRequests() } }
    private(set) var recoveryText: TrainerTextToken?
    @ObservationIgnored private var recoveryTargetPID: Int?
    private(set) var heroReady = false
    private(set) var runtimeOwnerGeneration: UInt64 = 0
    var profileDraftGeneration: UInt64 { management.profileDraftGeneration }
    private(set) var speedTargetDraftGeneration: UInt64 = 0
    private(set) var showsLastRuntimeObservation = false
    private(set) var resourcesReady = false

    let values = HadesHeroValues()
    let balances = HadesResourceBalances()
    let boons = HadesBoonSelection()
    let rooms = HadesRoomActions()
    let settings = HadesFeatureSettings()

    @ObservationIgnored private var pendingSettings = 0
    let settingPause = TrainerActionPause()
    private(set) var pendingBlockingRequests = 0
    private(set) var pendingRepeatableSpawns = 0
    let workbenchDisplay = HadesWorkbenchDisplayCatalog()
    private(set) var target: HadesHeroTarget?
    let management: HadesManagementState
    /// Host-owned feedback and diagnostics state forwarded from `TrainerModuleServices`.
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var feedback: TrainerFeedbackNotice? { services.feedback.notice }
    var feedbackDetailsPresented: Bool { services.feedback.detailsPresented }
    var feedbackDetailsNoticeID: UUID? { services.feedback.detailsNoticeID }
    var currentIssues: [TrainerCurrentIssue] { services.feedback.currentIssues }
    /// Owner-state failures. Each one remains current until the same kind of
    /// payload decodes again; a one-shot rejection is only feedback.
    private(set) var observationIssue: TrainerTextToken?
    private(set) var releaseMetadataAdvisory: TrainerTextToken?
    var workbenchSearch = ""
    let profileSection = HadesProfileSection()

    let services: TrainerModuleServices
    @ObservationIgnored private let runLogWatcher: any TrainerLifecycleSource
    private let runLogSettleInterval: TimeInterval
    let playHotkeyFeedback: (TrainerHotkeyFeedback) -> Void
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    var session: TrainerBackendSession { services.session }
    var logSink: TrainerLogSink { services.logSink }
    @ObservationIgnored private var launchAttachGate = TrainerLaunchReadinessGate()
    @ObservationIgnored private var runLogTargetPID: pid_t?
    @ObservationIgnored private var retiredScene: RetiredScene?
    @ObservationIgnored private var activeOwnerRead: (id: UUID, connecting: Bool, current: Bool)?
    @ObservationIgnored private var pendingRunReadySignal = false
    @ObservationIgnored private var runLogSettleWorkItem: DispatchWorkItem?
    private var terminationRequestedFromHost = false { didSet { projectRequests() } }
    @ObservationIgnored private var terminationTargetObservation: TrainerTargetObservation?
    @ObservationIgnored private var backendRestartGeneration: UInt64 = 0
    @ObservationIgnored private lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        if self?.management.shortcutRegistrationFailure != failure { self?.management.shortcutRegistrationFailure = failure }
    }) { [weak self] action in self?.performShortcut(action) }

    private(set) var backendAccess: BackendAccess
    private(set) var backendStatus: TrainerBackendStatus
    private(set) var busy: Bool
    // Keep the workbench projection stable while the transport reads on activation.
    private(set) var blocksFollowingAction: Bool

    private func projectRequests() {
        let settingsOnly = pendingSettings > 0 && pendingSettings == pendingBlockingRequests
            && canEditIntent && !backendAccess.requiresTargetRestart && !exiting && !terminationRequestedFromHost
        settingPause.update(settingsOnly: settingsOnly, blocked: blocksFollowingAction || pendingBlockingRequests > 0)
    }

    var launchActionFromHost: (@MainActor () -> Void)? { { [weak self] in self?.launchGame() } }

    init(
        services: TrainerModuleServices,
        defaults: UserDefaults = .standard,
        lifecycleSource: (any TrainerLifecycleSource)? = nil,
        runLogSettleInterval: TimeInterval = 0.2,
        hotkeyFeedback: @escaping (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play
    ) {
        self.services = services
        let status = services.backendStatus
        self.backendStatus = status
        self.busy = status.busy
        self.blocksFollowingAction = status.blocksFollowingAction
        self.backendAccess = BackendAccess(status)
        self.runLogWatcher = lifecycleSource ?? TrainerWorkerLifecycleSource(session: services.session)
        self.runLogSettleInterval = runLogSettleInterval
        self.playHotkeyFeedback = hotkeyFeedback
        self.management = HadesManagementState(defaults: defaults)
        self.runLogWatcher.onEvent = { [weak self] event in self?.handleRunLogEvent(event) }
        self.runLogWatcher.onAvailability = { [weak self] available in
            // While the Worker negotiates observation, retain the launch
            // intent. If no log can be observed, preserve normal Connect.
            guard let self else { return }
            if available == nil {
                // A Worker/target subscription retired; readiness from the
                // previous channel cannot authorize an attach after recovery.
                // Retain the one-shot launch intent, not its old proof.
                self.launchAttachGate.observeRuntimeReset()
                self.pendingRunReadySignal = false
                self.cancelPendingRunLogSettle()
            } else if available == false, self.launchAttachGate.isPending {
                self.recordLaunchReadiness()
            }
        }
        projectRequests()
        switch HadesResourceDefinition.shipped {
        case .success(let definitions):
            workbenchDisplay.seedResources(definitions)
        case .failure(let error):
            services.logSink.append("HadesResourceCatalog load_failed file=data/resource_catalog.json detail=\(BackendDiagnostic.detail(for: error))")
        }
        services.backendStatusTransitions
            .sink { [weak self] previous, current in
                guard let self else { return }
                self.receiveStatus(current, previous: previous)
                if !current.busy && !self.exiting && !self.terminationRequestedFromHost {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.consumeDeferredLaunchAttachIfPossible()
                        self.consumeRunLogReadySignalIfPossible()
                    }
                }
            }
            .store(in: &subscriptions)
        DispatchQueue.main.async { [weak self] in
            self?.installShortcuts()
        }
    }

    func backendWillRestart() {
        backendRestartGeneration &+= 1
        settings.clearPending()
        pendingBlockingRequests = 0
        pendingRepeatableSpawns = 0
        pendingSettings = 0
        rooms.cancelPendingEdit()
        projectRequests()
        balances.activeResourceStatusRequestID = nil
        activeOwnerRead = nil
        pendingRunReadySignal = false
        cancelPendingRunLogSettle()
        launchAttachGate.cancel()
        services.feedback.clearNotice()
    }

    func backendDidStart() {
        runLogWatcher.start()
        refreshFromHost()
        send(.catalog, operation: "hades.catalog", announceSuccess: false)
    }

    func backendDidStop() {
        management.diagnostics = []
        resetObservation()
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard !connected, hostActionsEnabled else { return }
        switch reason {
        case .manual:
            launchAttachGate.cancel()
            connect()
        case .automatic(let targetJustLaunched):
            if launchAttachGate.deferUntilReady(
                targetJustLaunched: targetJustLaunched,
                canObserveLifecycle: runLogWatcher.canObserveLifecycle != false
            ) {
                runLogWatcher.start()
                status = "waiting"
                scene = "loading"
                consumeDeferredLaunchAttachIfPossible()
                return
            }
            connect()
        }
    }

    private func connect() {
        let started = ProcessInfo.processInfo.systemUptime
        pendingRunReadySignal = false
        cancelPendingRunLogSettle()
        runLogWatcher.start()
        send(.connect, operation: "host.connectGame") { [weak self] ok in
            guard let self else { return }
            self.runLogWatcher.start()
            self.consumeRunLogReadySignalIfPossible()
            let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1_000
            let outcome = ok && self.connected ? "ready" : "failed"
            self.logSink.append("HadesConnectTiming phase=connect_to_ready elapsed_ms=\(String(format: "%.3f", elapsed)) outcome=\(outcome)")
        }
    }

    func disconnectFromHost() {
        guard connected, hostActionsEnabled else { return }
        launchAttachGate.cancel()
        pendingRunReadySignal = false
        cancelPendingRunLogSettle()
        let targetAtRequest = services.targetObservation
        send(.disconnect, reply: { [weak self] reply in
            // A native reset can retire this reply's owner observations,
            // but an explicit verified detach still settles for the same process.
            guard let self, self.connected, self.services.targetObservation == targetAtRequest,
                  reply.success, let result = reply.result, result["connected"] as? Bool == false else { return }
            if let detachedPID = result["pid"] as? Int,
               let expectedPID = targetAtRequest.processIdentifier, detachedPID != Int(expectedPID) { return }
            self.applyBackendPayload(result)
        }, operation: "host.disconnectGame")
    }
    func refreshFromHost() { refreshStatus(interaction: .barrier) }

    private func refreshStatus(interaction: TrainerRequestInteraction) {
        send(readsWithoutRuntime ? .observeStatus() : .status, operation: "host.refreshStatus",
             interaction: interaction, announceSuccess: false)
    }
    /// Without ownership, or after an unknown outcome on this game process,
    /// the Host trusts no live request. Status and diagnostics then take the
    /// read-only route, which never calls the runtime.
    private var readsWithoutRuntime: Bool {
        backendAccess.admission.targetOwnershipIssue != nil || backendAccess.requiresTargetRestart
    }
    var diagnosticsRequest: HadesRequest {
        readsWithoutRuntime ? .observeStatus(diagnostics: true) : .diagnostics
    }
    func targetOwnershipAcquiredFromHost() { send(.reloadPreferences, operation: "host.refreshStatus", announceSuccess: false) }
    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        management.diagnostics = []
        speedTargetDraftGeneration &+= 1
        // Core invalidates the previous observation even when a launch
        // notification follows discovery of the same PID. Only detached
        // intents survive that boundary.
        retireTargetBoundSpeedIntents()
        // The definitive launch notification can follow discovery of this PID.
        if observation.isRunning, let pid = observation.processIdentifier, pid == runLogTargetPID { return }
        runLogTargetPID = observation.processIdentifier
        if connected || pid != nil || recoveryText != nil {
            resetObservation()
            status = observation.isRunning ? "disconnected" : "not_running"
        }
        pid = observation.processIdentifier
        recoveryText = nil
        recoveryTargetPID = nil
        launchAttachGate.targetLifetimeChanged()
        pendingRunReadySignal = false
        cancelPendingRunLogSettle()
        retiredScene = nil
        activeOwnerRead = nil
        runLogWatcher.targetLifetimeChanged(running: observation.isRunning, pid: observation.processIdentifier)
    }
    func beginTerminationFromHost() {
        guard !terminationRequestedFromHost else { return }
        terminationRequestedFromHost = true
        terminationTargetObservation = services.targetObservation
        launchAttachGate.cancel()
        pendingRunReadySignal = false
        cancelPendingRunLogSettle()
        runLogWatcher.stop()
    }
    func hostDidBecomeActive() {
        guard connected, !busy, pendingBlockingRequests == 0, !exiting, !terminationRequestedFromHost else { return }
        refreshStatus(interaction: .observation)
    }

    private func cancelPendingRunLogSettle() {
        runLogSettleWorkItem?.cancel()
        runLogSettleWorkItem = nil
    }

    private func handleRunLogEvent(_ event: BackendLifecycleSignal) {
        guard !exiting, !terminationRequestedFromHost else { return }
        switch event {
        case .initialMenu, .initialLoading:
            // Existing-game startup recovers unfinished scene only. A saved
            // log line never grants a new launch or runtime owner.
            retiredScene = RetiredScene(scene: event == .initialMenu ? "main_menu" : "loading")
        case .runtimeReady, .observationAvailable, .observationUnavailable: return
        case .bootReady:
            recordLaunchReadiness()
        case .mainMenu, .runtimeReset, .roomTransitionStarted:
            cancelPendingRunLogSettle()
            pendingRunReadySignal = false
            if event == .mainMenu { recordLaunchReadiness() }
            else { launchAttachGate.observeRuntimeReset() }
            let waitingScene = event == .mainMenu ? "main_menu" : "loading"
            // This belongs to the game lifetime, not the backend connection.
            retiredScene = RetiredScene(scene: waitingScene, hero: retiredScene?.hero ?? target?.heroId,
                                        room: retiredScene?.room ?? rooms.world?.roomId)
            activeOwnerRead?.current = false
            guard connected || activeOwnerRead?.connecting == true else { return }
            if connected { withdrawRuntimeOwners() }
            status = "waiting"
            scene = waitingScene
            roomName = nil
        case .roomLoaded:
            // World::Begin can be absent from a menu-to-save transition.
            guard retiredScene != nil else { return }
            recordLaunchReadiness()
            // A request already in flight cannot vouch for the completed load.
            activeOwnerRead?.current = false
            retiredScene?.loaded = true
            if connected {
                scheduleRunLogSettleRefresh()
            } else if activeOwnerRead?.connecting == true {
                // Let the same-process Connect settle, but never use its
                // pre-load snapshot. One new read will verify ownership.
                pendingRunReadySignal = true
            }
        }
    }

    private func withdrawRuntimeOwners() {
        management.diagnostics = []
        session.invalidateTargetObservation()
        retireTargetBoundSpeedIntents()
        runtimeOwnerGeneration &+= 1
        heroReady = false
        resourcesReady = false
        values.clearRuntime()
        target = nil
        rooms.withdraw()
        boons.clearRuntime()
        balances.clearRuntime()
        settings.clearRuntime()
    }

    private func retireTargetBoundSpeedIntents() {
        settings.pendingGameSpeedIntents.removeAll(where: \.requiresTrustedTarget)
    }

    private func recordLaunchReadiness() {
        launchAttachGate.observeRuntimeReady()
        guard launchAttachGate.isPending else { return }
        // Let all events in this log batch settle before connecting through the Worker.
        DispatchQueue.main.async { [weak self] in
            self?.consumeDeferredLaunchAttachIfPossible()
        }
    }

    private func scheduleRunLogSettleRefresh() {
        cancelPendingRunLogSettle()
        if runLogSettleInterval <= 0 {
            pendingRunReadySignal = true
            consumeRunLogReadySignalIfPossible()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.runLogSettleWorkItem = nil
            self.pendingRunReadySignal = true
            self.consumeRunLogReadySignalIfPossible()
        }
        runLogSettleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + runLogSettleInterval, execute: work)
    }

    private func consumeDeferredLaunchAttachIfPossible() {
        guard !exiting, !terminationRequestedFromHost, !backendAccess.requiresTargetRestart else { return }
        guard launchAttachGate.consumeIfEligible(
            backendAvailable: backendAvailable,
            busy: busy,
            connected: connected,
            exiting: exiting,
            requiresTargetRestart: backendAccess.requiresTargetRestart
        ) else { return }
        connect()
    }

    private func consumeRunLogReadySignalIfPossible() {
        guard !exiting, !terminationRequestedFromHost else { return }
        guard TrainerDeferredRefreshGate.shouldConsume(
            pending: pendingRunReadySignal,
            connected: connected,
            backendAvailable: backendAvailable,
            busy: busy,
            exiting: exiting,
            requiresTargetRestart: backendAccess.requiresTargetRestart
        ) else { return }
        pendingRunReadySignal = false
        send(.status, operation: "host.refreshStatus", announceSuccess: false) { [weak self] _ in
            self?.consumeRunLogReadySignalIfPossible()
        }
    }

    @discardableResult
    func sendToHero(_ request: HadesRequest, extraParams: [String: Any] = [:], target captured: HadesHeroTarget?,
                            operation: String, repeatableSpawn: Bool = false,
                            warnIfRunOwned: Bool = false,
                            warningKey: String = HadesScenePolicy.temporaryReset,
                            completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate else { return false }
        guard let captured, captured == target else {
            presentFeedback(TrainerTextToken(key: "hades.error.staleHero"), tone: .warning)
            return false
        }
        // In the House and the Courtyard a run-owned change succeeds, but the next
        // run discards it: its success notice is that warning.
        let warning = scenePolicy.warning(runOwned: warnIfRunOwned, key: warningKey)
        var payload = extraParams
        payload["target"] = captured.payload
        send(request, extraParams: payload, operation: operation, announceSuccess: warning == nil,
             repeatableSpawn: repeatableSpawn, completion: { [weak self] success in
                 if success, let warning { self?.presentFeedback(TrainerTextToken(key: warning), tone: .warning) }
                 completion?(success)
             })
        return true
    }

    func installShortcuts() {
        hotkeys.register(HadesWorkbenchCatalog.orderedShortcutActions.map { action in
            HotkeyBinding(actionID: action.rawValue, chord: management.shortcuts.chord(action),
                          hold: heldSpeedShortcut(action))
        })
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard !exiting else { completion(); return }
        exiting = true
        terminationRequestedFromHost = true
        let targetAtQuit = terminationTargetObservation ?? services.targetObservation
        cancelPendingRunLogSettle()
        launchAttachGate.cancel()
        runLogWatcher.stop()
        guard backendAvailable else {
            completion()
            return
        }
        if connected && services.targetObservation != targetAtQuit {
            send(.disconnect, operation: "host.disconnectGame", announceSuccess: false) { _ in
                completion()
            }
            return
        }
        send(.disableAll, operation: "host.disableAll", announceSuccess: false) { [weak self] _ in
            guard let self else { completion(); return }
            self.send(.disconnect, operation: "host.disconnectGame", announceSuccess: false) { _ in
                completion()
            }
        }
    }

    func send(_ request: HadesRequest, extraParams: [String: Any] = [:],
                      reply: ((BackendReply) -> Void)? = nil, operation: String,
                      interaction: TrainerRequestInteraction = .barrier,
                      announceSuccess: Bool = true, repeatableSpawn: Bool = false,
                      speedIntent: (requestID: UUID, value: Double)? = nil,
                      completion: ((Bool) -> Void)? = nil) {
        let needsTrustedTarget = request.command.requiresTrustedTarget(connected: connected)
        if let speedIntent {
            settings.pendingGameSpeedIntents.append(PendingGameSpeed(requestID: speedIntent.requestID, value: speedIntent.value,
                                                           requiresTrustedTarget: needsTrustedTarget))
        }
        var payload = request.params
        for (key, value) in extraParams { payload[key] = value }
        let expectedPending = (request.command == .disableAll || request.command == .loadProfile) && !connected
        let restartGeneration = backendRestartGeneration
        let observesResources = request.command == .status || request.command == .observeStatus
        let observationID = observesResources ? UUID() : nil
        let connecting = request.command == .connect
        let ownerReadID = request.command == .status || connecting ? UUID() : nil
        let setting = request.command == .setFeature || request.command == .setBoonRarity
            || request.command == .setFishingChance || request.command == .setChaosGateChance
        if interaction.blocksFollowingAction { pendingBlockingRequests += 1 }
        if setting { pendingSettings += 1 }
        if repeatableSpawn { pendingRepeatableSpawns += 1 }
        projectRequests()
        session.send(request.command, connected: connected, params: payload, operation: operation,
                     interaction: interaction, announceSuccess: announceSuccess && !expectedPending,
                     started: { [weak self] in
                         if let observationID { self?.balances.activeResourceStatusRequestID = observationID }
                         if let ownerReadID { self?.activeOwnerRead = (ownerReadID, connecting, true) }
                     },
                     reply: reply,
                     completion: { [weak self] ok in
            if let self, self.backendRestartGeneration == restartGeneration {
                if interaction.blocksFollowingAction { self.pendingBlockingRequests = max(0, self.pendingBlockingRequests - 1) }
                if let ownerReadID, self.activeOwnerRead?.id == ownerReadID {
                    self.activeOwnerRead = nil
                    if connecting && (!ok || !self.connected) { self.pendingRunReadySignal = false }
                }
                if let observationID, self.balances.activeResourceStatusRequestID == observationID {
                    self.balances.activeResourceStatusRequestID = nil
                }
                if repeatableSpawn { self.pendingRepeatableSpawns = max(0, self.pendingRepeatableSpawns - 1) }
                if setting { self.pendingSettings -= 1 }
                self.projectRequests()
            }
            if announceSuccess, ok, let self, !self.connected,
               request.command == .disableAll || request.command == .loadProfile {
                let noticeKey = request.command == .disableAll ? "hades.disableAllPending" : "hades.profile.pending"
                self.presentFeedback(TrainerTextToken(key: noticeKey), tone: .warning)
            }
            completion?(ok)
        })
    }

    private func launchGame() {
        services.launchGame { send(.launch, operation: "host.launchGame", completion: $0) }
    }

    private func receiveStatus(_ status: TrainerBackendStatus, previous: TrainerBackendStatus) {
        let speedWasAdmitted = canEditIntent
        backendStatus = status
        backendAccess = BackendAccess(status)
        busy = status.busy
        blocksFollowingAction = status.blocksFollowingAction
        if speedWasAdmitted, !canEditIntent { hotkeys.invalidateHeldPresses() }
        projectRequests()
        // Core preserves the uncertainty error through later independent reads.
        // Only a new failure should clear the observations those reads restore.
        guard status.errorCode != previous.errorCode || status.error != previous.error else { return }
        switch status.errorCode {
        case "outcome_unknown", "restart_required":
            resetObservation()
            self.status = "restart_required"
        case "debugger_protocol", "debugger_lost":
            resetObservation()
        default: break
        }
    }

    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        if reply.command == BackendManagementCommand.diagnostics.rawValue,
           let payload = reply.result,
           let decoded = reply.decodeManagementResult(BackendDiagnosticSummary.Nested.self) {
            applyBackendPayload(payload, acceptsTargetObservation: reply.isForCurrentTarget,
                                diagnosticSummary: decoded.diagnostics)
            return true
        }
        if reply.command == BackendManagementCommand.loadProfile.rawValue,
           let payload = reply.result, let metadata = reply.decodeManagementResult(BackendProfileLoadMetadata.self) {
            applyBackendPayload(payload, acceptsTargetObservation: reply.isForCurrentTarget,
                profileEntries: metadata.profiles?.map(TrainerProfileEntry.init(wire:)),
                profileShortcuts: metadata.shortcutPayload(from: payload))
            return true
        }
        guard let command = BackendManagementCommand(rawValue: reply.command),
              [.listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile].contains(command),
              let inventory = reply.decodeManagementResult(BackendProfileInventory.self),
              let payload = reply.result else { return false }
        applyBackendPayload(payload, acceptsTargetObservation: reply.isForCurrentTarget,
                            profileEntries: inventory.profiles.map(TrainerProfileEntry.init(wire:)))
        return true
    }

    func applyStaleBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, acceptsTargetObservation: false)
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, acceptsTargetObservation: true)
    }

    private func applyBackendPayload(_ payload: [String: Any], acceptsTargetObservation: Bool,
                                     profileEntries: [TrainerProfileEntry]? = nil,
                                     profileShortcuts: [String: Any]? = nil,
                                     diagnosticSummary: BackendDiagnosticSummary? = nil) {
        let catalogPayload = payload["catalog"] != nil
        do {
            try decode(payload, acceptsTargetObservation: acceptsTargetObservation, profileEntries: profileEntries,
                       profileShortcuts: profileShortcuts, diagnosticSummary: diagnosticSummary)
            // Only the same kind of payload proves its failure resolved.
            if catalogPayload { boons.catalogIssue = nil }
            else if acceptsTargetObservation && payload["connected"] != nil { observationIssue = nil }
        } catch {
            guard acceptsTargetObservation else { return }
            let issue = TrainerTextToken(key: catalogPayload ? "hades.error.catalog" : "hades.error.protocol")
            let previous = catalogPayload ? boons.catalogIssue : observationIssue
            if catalogPayload { boons.catalogIssue = issue } else {
                resetObservation()
                observationIssue = issue
            }
            if previous != issue { presentFeedback(issue, tone: .warning) }
        }
    }

    private func decode(_ payload: [String: Any], acceptsTargetObservation: Bool,
                        profileEntries: [TrainerProfileEntry]?, profileShortcuts: [String: Any]?,
                        diagnosticSummary: BackendDiagnosticSummary?) throws {
        let data = try JSONSerialization.data(withJSONObject: payload)
        try profileSection.applyReply(payload, profileEntries: profileEntries, profileShortcuts: profileShortcuts, applyShortcuts: { management.shortcuts.applyProfile($0) }, installShortcuts: {
            management.shortcutRevision += 1
            installShortcuts()
        })
        if acceptsTargetObservation, let diagnosticSummary {
            management.installDiagnostics(diagnosticSummary.checks.compactMap(TrainerDiagnosticCheck.init(wire:)),
                                          report: TrainerDiagnosticReport.extract(from: payload))
        } else if acceptsTargetObservation,
           let report = payload["diagnostics"] as? [String: Any],
           let checks = report["checks"] as? [[String: Any]] {
            management.installDiagnostics(checks.compactMap(TrainerDiagnosticCheck.decode), report: report)
        }
        if payload["catalog"] != nil {
            let decoded = try JSONDecoder().decode(HadesCatalogPayload.self, from: data)
            boons.applyCatalog(decoded)
            workbenchDisplay.apply(decoded, shipped: try? HadesResourceDefinition.shipped.get())
            rooms.applyCatalog(decoded)
        }
        if acceptsTargetObservation && payload.keys.contains("recovery") {
            applyRecoveryPatch(payload["recovery"])
        }
        guard payload["connected"] != nil else { return }
        let state = try JSONDecoder().decode(HadesObservation.self, from: data)
        guard acceptsTargetObservation else {
            applyDurableIntent(state, payload: payload)
            return
        }
        logSink.updateCurrentSessionRuntimeIdentity(
            gameVersion: state.version.flatMap { $0.isEmpty ? nil : $0 },
            runtimeRevision: state.runtimeRevision
        )
        if let observedPID = state.pid, let recPID = recoveryTargetPID, Int(observedPID) != recPID {
            recoveryText = nil
            recoveryTargetPID = nil
        }
        let reportsPID = payload.keys.contains("pid")
        let changedProcess = reportsPID && pid != state.pid
        if connected != state.connected || changedProcess {
            speedTargetDraftGeneration &+= 1
        }
        if reportsPID { pid = state.pid }
        if payload.keys.contains("version") { version = state.version ?? "" }
        let metadata = state.releaseMetadataWarnings ?? []
        releaseMetadataAdvisory = metadata.isEmpty ? nil
            : TrainerTextToken(key: "hades.status.releaseMetadataAdvisory", arguments: [metadata.joined(separator: ", ")])
        if payload.keys.contains("recovery") { applyRecoveryPatch(payload["recovery"]) }
        if connected && !state.connected { runtimeOwnerGeneration &+= 1 }
        connected = state.connected
        let ownerRead = activeOwnerRead?.current == true && !backendAccess.requiresTargetRestart
        if ownerRead, state.connected, state.scene == "main_menu", retiredScene == nil {
            // A direct menu report also retires the room if the log was missed.
            retiredScene = RetiredScene(scene: "main_menu", hero: target?.heroId, room: rooms.world?.roomId)
            withdrawRuntimeOwners()
        }
        if ownerRead, retiredScene?.admits(state) == true { retiredScene = nil }
        let waitingScene = state.connected ? retiredScene?.scene : nil
        let hadReadyResources = resourcesReady
        let sample = HadesSceneProjection(
            state, waitingScene: waitingScene, loaded: retiredScene?.loaded == true, ownerRead: ownerRead,
            hadReadyResources: hadReadyResources, recovering: recoveryText != nil,
            requiresTargetRestart: backendAccess.requiresTargetRestart
        )
        heroReady = sample.heroReady
        resourcesReady = sample.resourcesReady
        status = sample.status
        scene = sample.scene
        roomName = sample.roomName
        showsLastRuntimeObservation = sample.lastHero != nil || sample.lastResources?.isEmpty == false
        values.apply(state, ready: heroReady, lastHero: sample.lastHero)
        target = heroReady ? state.target : nil
        settings.apply(state, waiting: waitingScene != nil, isFeatureOwnerReady: isFeatureOwnerReady)
        rooms.applyChances(state, fields: payload.keys)
        balances.apply(state, resourcesReady: resourcesReady, hadReadyResources: hadReadyResources,
                       changedProcess: changedProcess, lastResources: sample.lastResources)
        boons.apply(state, ready: heroReady)
        rooms.apply(heroReady ? state.world : nil)
    }

    private func applyDurableIntent(_ state: HadesObservation, payload: [String: Any]) {
        let detached = !connected && !state.connected
        settings.applyDurableIntent(state, detached: detached)
        if detached {
            values.applyPreferences(state)
            balances.applyPreferences(state)
            rooms.applyChances(state, fields: payload.keys)
        }
    }

    private func applyRecoveryPatch(_ value: Any?) {
        guard let recovery = value as? [String: Any] else {
            recoveryText = nil
            recoveryTargetPID = nil
            return
        }
        let recoveryPID = recovery["pid"] as? Int
        let observedPID = services.targetObservation.processIdentifier.map(Int.init) ?? pid.map(Int.init)
        if let observedPID, let recoveryPID, observedPID != recoveryPID { return }
        let key: String
        switch recovery["outcome"] as? String {
        case "unknown": key = "host.backend.error.targetOutcomeUnknown"
        case "confirmed": key = "hades.error.commandResultConnectionLost"
        default: key = "hades.error.recoveryFailed"
        }
        recoveryTargetPID = recoveryPID ?? observedPID
        recoveryText = TrainerTextToken(key: key)
    }

    private func resetObservation() {
        runtimeOwnerGeneration &+= 1
        speedTargetDraftGeneration &+= 1
        releaseMetadataAdvisory = nil
        connected = false
        heroReady = false
        resourcesReady = false
        showsLastRuntimeObservation = false
        status = recoveryText != nil || backendAccess.requiresTargetRestart ? "restart_required" : "disconnected"
        scene = "unknown"; roomName = nil
        target = nil
        values.clearRuntime()
        settings.reset()
        balances.clearRuntime()
        boons.clearRuntime()
        rooms.reset()
    }
}
