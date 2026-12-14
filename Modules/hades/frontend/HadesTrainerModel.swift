import Combine
import Foundation
import Observation
import AppKit
import TrainerCore

@Observable
final class HadesTrainerModel: TrainerHostModel {
    private(set) var connected = false { didSet { projectRequests() } }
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
    private(set) var profileDraftGeneration: UInt64 = 0
    private var speedTargetDraftGeneration: UInt64 = 0
    private var showsLastRuntimeObservation = false
    private(set) var resourcesReady = false
    private(set) var invincible = false
    /// Last observed Hero values; live readiness is tracked separately. Nil means no observation.
    private(set) var health: Double?
    private(set) var maxHealth: Double?
    private(set) var money: Double?
    private(set) var rerolls: Double?
    private(set) var healthLocked = false
    private(set) var moneyLocked = false
    private(set) var rerollsLocked = false
    private(set) var godGauge: Double?
    private(set) var maxGodGauge: Double?
    // The stable index is not observed. Each feature supplies its own observation boundary.
    private let featureStates = Dictionary(uniqueKeysWithValues: HadesFeature.allCases.map { ($0, HadesFeatureState()) })
    /// Outstanding speed requests in submission order. Keep earlier requests
    /// until they settle in case the backend refuses a later submission.
    private var pendingGameSpeedIntents: [PendingGameSpeed] = []
    private var pendingBoonRarityIntents: TrainerDesiredIntents<BoonRarityIntent>?
    struct OccurrenceActionOwner: Equatable {
        let launch: TrainerTargetObservation
        let hero: HadesHeroTarget
        let roomID: String
        let observationGeneration: UInt64
        let profileGeneration: UInt64
    }
    private struct PendingOccurrenceEdit {
        let id: UUID
        let action: HadesShortcutAction
        let owner: OccurrenceActionOwner
        var followup: ((Bool) -> Void)?
    }
    private var pendingOccurrenceEdit: PendingOccurrenceEdit?
    var pairedOccurrence: HadesShortcutAction? { pendingOccurrenceEdit?.action }
    @ObservationIgnored private var pendingSettings = 0
    let settingPause = TrainerActionPause()
    private var visibleBusy = false
    private var pendingBlockingRequests = 0
    @ObservationIgnored private var activeResourceStatusRequestID: UUID?
    private var resourceBalanceRevisions: [String: UInt64] = [:]
    private var pendingRepeatableSpawns = 0
    private(set) var boonRarityTarget = "Heroic"
    private(set) var boonForceLegendary = false
    private(set) var boonForceDuo = false
    private(set) var fishingChance: Double?
    private(set) var chaosGateChance: Double?
    // A refused edit may leave the chance itself unchanged. Only the row
    // that sent the request needs to reconcile its completed draft.
    private(set) var fishingChanceRevision: UInt64 = 0
    private(set) var chaosGateChanceRevision: UInt64 = 0
    /// Last observed resource balances, independently of live save readiness.
    private(set) var resources: [String: Double] = [:]
    private(set) var resourceLocks: [String: Int] = [:]
    private(set) var traits: [HadesCurrentTrait] = []
    private(set) var canOpenSellTraits = false
    private(set) var world: HadesWorldObservation?
    var selectedWorldExitToken = ""
    var selectedWorldExitTarget = ""
    var selectedWorldOccurrenceTarget = ""
    var selectedChamberObject = "trove"
    private(set) var worldRewards: [HadesWorldReward] = []
    /// The shown selection of each Generate row; its shortcut generates it.
    var selectedRewards: [HadesRewardGroup: String] = [:]
    private(set) var worldTerms: [String: [String: String]] = [:]
    private(set) var worldDescriptions: [String: [String: String]] = [:]
    private(set) var traitDescriptions: [String: [String: String]] = [:]
    private(set) var catalog: [HadesCatalogEntry] = []
    private(set) var resourceCatalog: [HadesResourceDefinition] = []
    /// Exactly one session-scoped row controls acquisition rarity/level.
    var exactAcquisitionQuery = ""
    var selectedExactTrait = ""
    var selectedChaosBlessing = ""
    var selectedChaosCurse = ""
    var acquisitionRarity = "Heroic"
    var acquisitionLevel = "1"
    var acquisitionEncounters = "3"
    private(set) var acquisitionTarget: HadesAcquisitionTarget = .exact
    private(set) var acquisitionRarityAdjustment: TrainerOrderedOptionResolution.Adjustment = .none
    @ObservationIgnored private var resolvedAcquisitionSignature: String?
    @ObservationIgnored private var acquisitionLevelIdentity: String?
    private(set) var traitNames: [String: [String: String]] = [:]
    private(set) var target: HadesHeroTarget?
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    private(set) var shortcutRevision = 0
    /// Host-owned feedback and diagnostics state forwarded from `TrainerModuleServices`.
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var feedback: TrainerFeedbackNotice? { services.feedback.notice }
    var feedbackDetailsPresented: Bool { services.feedback.detailsPresented }
    var feedbackDetailsNoticeID: UUID? { services.feedback.detailsNoticeID }
    var currentIssues: [TrainerCurrentIssue] { services.feedback.currentIssues }
    /// Owner-state failures. Each one remains current until the same kind of
    /// payload decodes again; a one-shot rejection is only feedback.
    private(set) var catalogIssue: TrainerTextToken?
    private(set) var observationIssue: TrainerTextToken?
    private(set) var releaseMetadataAdvisory: TrainerTextToken?
    var shortcutSettingsPresented = false
    var workbenchSearch = ""
    var numericControlsExpanded = false
    var profilesPresented = false
    var diagnosticsPresented = false
    private(set) var profiles: [TrainerProfileEntry] = []
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    private(set) var profileShortcutWarning: TrainerTextToken?

    private let services: TrainerModuleServices
    private let runLogDirectoryURL: URL?
    private let runLogSettleInterval: TimeInterval
    private let playHotkeyFeedback: (TrainerHotkeyFeedback) -> Void
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    private var session: TrainerBackendSession { services.session }
    private var logSink: TrainerLogSink { services.logSink }
    @ObservationIgnored private var launchAttachGate = HadesLaunchAttachGate()
    @ObservationIgnored private var runLogTargetPID: pid_t?
    @ObservationIgnored private var retiredScene: RetiredScene?
    @ObservationIgnored private var activeOwnerRead: (id: UUID, connecting: Bool, current: Bool)?
    @ObservationIgnored private var pendingRunReadySignal = false
    @ObservationIgnored private var runLogSettleWorkItem: DispatchWorkItem?
    private var terminationRequestedFromHost = false { didSet { projectRequests() } }
    @ObservationIgnored private var terminationTargetObservation: TrainerTargetObservation?
    @ObservationIgnored private var backendRestartGeneration: UInt64 = 0
    @ObservationIgnored private lazy var runLogWatcher = HadesRunLogWatcher(directoryURL: runLogDirectoryURL) { [weak self] event in
        self?.handleRunLogEvent(event)
    }
    @ObservationIgnored private var shortcuts: HadesShortcutStore
    @ObservationIgnored private lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        if self?.shortcutRegistrationFailure != failure { self?.shortcutRegistrationFailure = failure }
    }) { [weak self] action in self?.performShortcut(action) }

    // Busy describes a request; backend access describes which controls the
    // user may actually use. Offline controls observe only the latter.
    private struct BackendAccess: Equatable {
        let admission: TrainerBackendAdmission
        let requiresExplicitReconnect: Bool
        let isStartFailure: Bool

        var available: Bool { admission.backendAvailable }
        var protocolCompatible: Bool { admission.protocolCompatible }
        var requiresTargetRestart: Bool { admission.requiresTargetRestart }

        init(_ status: TrainerBackendStatus) {
            admission = status.admission
            requiresExplicitReconnect = ["outcome_unknown", "restart_required", "debugger_protocol", "debugger_lost"]
                .contains(status.errorCode)
            isStartFailure = status.isStartFailure
        }
    }

    private var backendAccess: BackendAccess
    private(set) var backendStatus: TrainerBackendStatus
    private(set) var busy: Bool
    var backendAvailable: Bool { backendAccess.available }
    var operation: TrainerTextToken { backendStatus.operation }
    /// Backend-owned tools, such as Save documents, stay usable while a request runs.
    var canUseBackend: Bool { backendAvailable && backendAccess.protocolCompatible }
    var hostActionsEnabled: Bool { canUseBackend && !busy && pendingBlockingRequests == 0 }
    /// A new request for the current target lifetime: none is in flight and
    /// the session still trusts that target.
    var canAcceptRuntimeAction: Bool {
        !busy && pendingBlockingRequests == 0 && !backendAccess.requiresTargetRestart
    }
    // Sections observe only changes in durable eligibility. The native
    // controls which compete for the worker also observe the temporary
    // input barrier. This is deliberately not a computed "busy && ..." in
    // every row: that would still subscribe every section to every edit.
    var hostActionPause: TrainerActionPause? { settingPause }

    private func projectRequests() {
        let settingsOnly = pendingSettings > 0 && pendingSettings == pendingBlockingRequests
            && connected && canEditIntent && !backendAccess.requiresTargetRestart && !exiting && !terminationRequestedFromHost
        let blocksPresentation = !settingsOnly && (busy || pendingBlockingRequests > 0)
        if visibleBusy != blocksPresentation { visibleBusy = blocksPresentation }
        if settingPause.active != settingsOnly { settingPause.active = settingsOnly }
    }

    enum Availability { case admission, presentation }
    private func permitsAction(_ use: Availability, repeatable: Bool = false) -> Bool {
        guard use == .presentation else { return repeatable ? canQueueAnotherSpawn : canAcceptRuntimeAction }
        guard !backendAccess.requiresTargetRestart else { return false }
        return !visibleBusy || (repeatable && canQueueAnotherSpawn)
    }

    private var canQueueAnotherSpawn: Bool {
        !backendAccess.requiresTargetRestart && (
            canAcceptRuntimeAction || (
                pendingRepeatableSpawns > 0 && pendingRepeatableSpawns == pendingBlockingRequests
            )
        )
    }
    static let workbenchUnavailable = TrainerTextToken(key: "hades.workbench.unavailable")

    /// Durable edits are allowed without a running game, but not from a
    /// second Host instance. Core still enforces that lease on transport.
    var intentUnavailableReason: TrainerTextToken? {
        if let issue = backendAccess.admission.issue(for: HadesCommand.setFeature, connected: connected) {
            return issue
        }
        if backendAccess.requiresExplicitReconnect && (connected || !backendAccess.requiresTargetRestart) {
            return Self.workbenchUnavailable
        }
        return nil
    }
    var canEditIntent: Bool { intentUnavailableReason == nil }
    var liveEditUnavailableReason: TrainerTextToken? {
        if let reason = intentUnavailableReason { return reason }
        if !connected { return TrainerTextToken(key: "hades.error.notConnected") }
        return heroReady ? nil : TrainerTextToken(key: "hades.error.heroNotReady")
    }
    var canMutate: Bool { liveEditUnavailableReason == nil }
    var traitActionUnavailableReason: TrainerTextToken? {
        liveEditUnavailableReason ?? (traits.isEmpty ? TrainerTextToken(key: "hades.emptyTraits") : nil)
    }
    /// Speed belongs to the attached process, independently of the Hero and room.
    var gameSpeedDraftGeneration: UInt64 { profileDraftGeneration &+ speedTargetDraftGeneration }
    /// Permanent resources follow the loaded save, not the Hero.
    private var resourceMutationUnavailableReason: TrainerTextToken? {
        if let reason = intentUnavailableReason { return reason }
        if !connected { return TrainerTextToken(key: "hades.error.notConnected") }
        return resourcesReady ? nil : TrainerTextToken(key: "hades.error.resourcesNotReady")
    }
    var canMutateResources: Bool { resourceMutationUnavailableReason == nil }
    var resourceEditorPresentationReason: TrainerTextToken? {
        resourceMutationUnavailableReason ?? (visibleBusy || resources.isEmpty ? Self.workbenchUnavailable : nil)
    }
    var resourceEditorUnavailableReason: TrainerTextToken? {
        resourceMutationUnavailableReason ?? (busy || pendingBlockingRequests != 0 || resources.isEmpty
            ? Self.workbenchUnavailable : nil)
    }
    // A busy field cannot submit, but the loaded save still owns its draft.
    var preservesResourceDraft: Bool { canMutateResources && !resources.isEmpty }

    func resourceDraftGeneration(for id: String) -> UInt64 {
        runtimeOwnerGeneration &+ (resourceBalanceRevisions[id] ?? 0)
    }
    var forcedRarityUnavailableReason: TrainerTextToken? {
        intentUnavailableReason ?? (isEnabled(.boonRarityEnabled) ? nil : Self.workbenchUnavailable)
    }
    var selectedWorldExit: HadesWorldDoor? {
        world?.doors.first { $0.effectiveDoorToken == selectedWorldExitToken }
    }
    var selectedWorldExitLease: HadesWorldActionLease? { selectedWorldExit?.activeLease }
    var selectedWorldExitTargetLocked: Bool { selectedWorldExitLease != nil }
    var selectedWorldExitChoice: HadesWorldExitChoice? { HadesWorldExitChoice(id: selectedWorldExitTarget) }
    var canSelectWorldExit: Bool {
        canMutate && world?.doors.isEmpty == false
    }
    var canSelectWorldExitTarget: Bool {
        guard canSelectWorldExit, !selectedWorldExitTargetLocked,
              let exit = selectedWorldExit else { return false }
        return exit.defaultChoice != nil
    }
    var selectedWorldExitActionAvailable: Bool {
        canMutate && canAcceptRuntimeAction && hasApplicableExit
    }
    private var hasApplicableExit: Bool {
        guard let exit = selectedWorldExit else { return false }
        if exit.activeLease != nil { return true }
        return selectedWorldExitChoice.map(exit.isEnabled) ?? false
    }
    var worldOccurrenceTargets: [HadesWorldOccurrenceTarget] {
        world?.worldOccurrenceTargets ?? []
    }
    var worldOccurrenceLease: HadesWorldOccurrenceLease? { world?.occurrence }
    var canSelectWorldOccurrence: Bool {
        canMutate && (!worldOccurrenceTargets.isEmpty || worldOccurrenceLease != nil)
    }
    var worldOccurrenceActionAvailable: Bool {
        canMutate && canAcceptRuntimeAction && hasApplicableOccurrence
    }
    private var hasApplicableOccurrence: Bool {
        if worldOccurrenceLease != nil { return true }
        return worldOccurrenceTargets.contains { $0.id == selectedWorldOccurrenceTarget }
    }
    var canSelectChamberObject: Bool {
        canMutate && world?.chamberObjectChoices.isEmpty == false
    }
    var chamberObjectActionAvailable: Bool {
        guard canMutate && canAcceptRuntimeAction else { return false }
        return world?.objects.contains(selectedChamberObject) == true
    }
    var canOpenSellTraitsAction: Bool { shortcutUnavailableReason(.openSellTraits) == nil }
    func showWorkbenchSection(_ section: HadesWorkbenchSection) {
        if section == .values { numericControlsExpanded = true }
        workbenchSearch = ""
    }

    private var needsGameRestart: Bool {
        backendAccess.requiresTargetRestart || recoveryText != nil || status == "restart_required"
    }

    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        guard !connected, !exiting, backendAvailable, needsGameRestart, services.targetObservation.isRunning else { return nil }
        return .action(title: .init(key: "hades.action.retryAfterRestart"), enabled: true,
                       help: .init(key: "hades.error.restartRequired"))
    }

    var statusTitle: TrainerTextToken {
        if exiting { return TrainerTextToken(key: "hades.manage.exiting") }
        if backendAccess.isStartFailure || !backendAvailable {
            return TrainerTextToken(key: "hades.status.backendStopped")
        }
        if needsGameRestart {
            return TrainerTextToken(key: showsLastRuntimeObservation
                ? "hades.status.restartRequiredLastObserved" : "hades.status.restartRequired")
        }
        switch status {
        case "ready":
            switch scene {
            case "house": return TrainerTextToken(key: "hades.status.house")
            case "courtyard": return TrainerTextToken(key: "hades.status.courtyard")
            case "run": return TrainerTextToken(key: "hades.status.run")
            default: return TrainerTextToken(key: "hades.status.operable")
            }
        case "waiting":
            switch scene {
            case "loading": return TrainerTextToken(key: "hades.status.loading")
            case "main_menu": return TrainerTextToken(key: "hades.status.mainMenu")
            default: return TrainerTextToken(key: "hades.status.awaitingScene")
            }
        case "not_running": return TrainerTextToken(key: "hades.status.notRunning")
        case "not_installed": return TrainerTextToken(key: "hades.status.notInstalled")
        case "incompatible": return TrainerTextToken(key: "hades.status.incompatible")
        case "backend_stopped": return TrainerTextToken(key: "hades.status.backendStopped")
        case "disconnected": return TrainerTextToken(key: "hades.status.disconnected")
        default: return TrainerTextToken(key: status)
        }
    }
    var connectionDetailText: TrainerTextToken {
        guard !version.isEmpty else {
            return TrainerTextToken(key: "hades.status.awaitingDetect")
        }
        guard let pid else {
            return TrainerTextToken(key: "hades.status.versionDetail", arguments: [version])
        }
        return TrainerTextToken(key: "hades.status.detailWithPID", arguments: [version, String(pid)])
    }
    var launchActionFromHost: (@MainActor () -> Void)? { { [weak self] in self?.send(.launch, operation: "host.launchGame") } }

    init(
        services: TrainerModuleServices,
        defaults: UserDefaults = .standard,
        runLogDirectoryURL: URL? = nil,
        runLogSettleInterval: TimeInterval = 0.2,
        hotkeyFeedback: @escaping (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play
    ) {
        self.services = services
        let status = services.backendStatus
        self.backendStatus = status
        self.busy = status.busy
        self.backendAccess = BackendAccess(status)
        self.visibleBusy = status.busy
        self.runLogDirectoryURL = runLogDirectoryURL
        self.runLogSettleInterval = runLogSettleInterval
        self.playHotkeyFeedback = hotkeyFeedback
        self.shortcuts = HadesShortcutStore(defaults: defaults)
        switch HadesResourceDefinition.shipped {
        case .success(let definitions):
            resourceCatalog = definitions
        case .failure(let error):
            services.logSink.append("HadesResourceCatalog load_failed file=resource_catalog.json detail=\(error)")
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
        for state in featureStates.values { state.pending = nil }
        pendingGameSpeedIntents.removeAll()
        pendingBoonRarityIntents = nil
        pendingBlockingRequests = 0
        pendingRepeatableSpawns = 0
        pendingSettings = 0
        pendingOccurrenceEdit = nil
        projectRequests()
        activeResourceStatusRequestID = nil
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
        diagnostics = []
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
                canObserveLifecycle: runLogWatcher.canObserveLifecycle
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
    func refreshFromHost() {
        send(readsWithoutRuntime ? .observeStatus() : .status, operation: "host.refreshStatus", announceSuccess: false)
    }
    /// Without ownership, or after an unknown outcome on this game process,
    /// the Host trusts no live request. Status and diagnostics then take the
    /// read-only route, which never calls the runtime.
    private var readsWithoutRuntime: Bool {
        backendAccess.admission.targetOwnershipIssue != nil || backendAccess.requiresTargetRestart
    }
    private var diagnosticsRequest: HadesRequest {
        readsWithoutRuntime ? .observeStatus(diagnostics: true) : .diagnostics
    }
    func targetOwnershipAcquiredFromHost() { send(.reloadPreferences, operation: "host.refreshStatus", announceSuccess: false) }
    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        diagnostics = []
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
        if let initial = runLogWatcher.targetLifetimeChanged(running: observation.isRunning) {
            retiredScene = RetiredScene(scene: initial == .mainMenu ? "main_menu" : "loading")
        }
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
    func hostDidBecomeActive() { if connected && !busy { refreshFromHost() } }

    private func cancelPendingRunLogSettle() {
        runLogSettleWorkItem?.cancel()
        runLogSettleWorkItem = nil
    }

    private func handleRunLogEvent(_ event: HadesRunLogEvent) {
        guard !exiting, !terminationRequestedFromHost else { return }
        switch event {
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
                                        room: retiredScene?.room ?? world?.roomId)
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

    /// A new request is not by itself a new observation. If the completion
    /// marker was missed, a different owner on a playable read also suffices.
    private struct RetiredScene {
        var scene: String
        var hero: String?
        var room: String?
        var loaded = false

        mutating func admits(_ state: HadesObservation) -> Bool {
            guard state.connected, let scene = state.scene else { return false }
            if scene == "main_menu" {
                self.scene = scene
                loaded = false
                return false
            }
            // Missing log markers: a live read that explicitly dropped the
            // old owners during loading also permits reuse on a *later* read.
            if scene == "loading", !state.heroReady, state.target == nil, state.world == nil {
                self.scene = scene
                loaded = true
                return false
            }
            guard state.status == nil || state.status == "ready",
                  scene == "run" || HadesScenePolicy(scene: scene).isHub,
                  state.heroReady, let newHero = state.target?.heroId, !newHero.isEmpty else { return false }
            let newRoom = state.world?.roomId
            if loaded { return true }
            // On Trainer startup the first stale snapshot is our baseline,
            // not proof that the player has left the menu.
            if let hero, !hero.isEmpty, hero != newHero { return true }
            if let room, !room.isEmpty, let newRoom, !newRoom.isEmpty, room != newRoom { return true }
            hero = newHero
            room = newRoom ?? room
            return false
        }
    }

    private func withdrawRuntimeOwners() {
        diagnostics = []
        session.invalidateTargetObservation()
        retireTargetBoundSpeedIntents()
        runtimeOwnerGeneration &+= 1
        heroReady = false
        resourcesReady = false
        invincible = false
        target = nil
        world = nil
        traits = []
        health = nil; maxHealth = nil; money = nil; rerolls = nil
        godGauge = nil; maxGodGauge = nil
        resources = [:]
        // Verified process Time Warp reports separately through the gameSpeed value.
        for state in featureStates.values {
            state.active = false
            state.dormant = false
        }
        canOpenSellTraits = false
    }

    private func retireTargetBoundSpeedIntents() {
        pendingGameSpeedIntents.removeAll(where: \.requiresTrustedTarget)
    }

    private func recordLaunchReadiness() {
        launchAttachGate.observeRuntimeReady()
        guard launchAttachGate.isPending else { return }
        // Let all events in this log batch settle before crossing into LLDB.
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
        guard HadesRunLogRefreshGate.shouldConsume(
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

    private func featureState(_ feature: HadesFeature) -> HadesFeatureState { featureStates[feature]! }
    func observedFeature(_ feature: HadesFeature) -> HadesFeatureValue? { featureState(feature).value }
    func isEnabled(_ feature: HadesFeature) -> Bool {
        let state = featureState(feature)
        return state.pending?.visible ?? state.value?.bool ?? false
    }
    func isActive(_ feature: HadesFeature) -> Bool { featureState(feature).active }
    func isDormant(_ feature: HadesFeature) -> Bool { featureState(feature).dormant }
    func number(_ feature: HadesFeature) -> Double {
        if feature == .gameSpeed, let pending = pendingGameSpeedIntents.last { return pending.value }
        return observedFeature(feature)?.number ?? feature.neutralValue
    }
    func observed(_ value: HadesHeroValue) -> Double? {
        switch value {
        case .health: health
        case .maxHealth: maxHealth
        case .money: money
        case .rerolls: rerolls
        case .godGauge: godGauge
        }
    }
    private func isFeatureOwnerReady(_ feature: HadesFeature) -> Bool {
        switch feature {
        case .resourceMultiplierEnabled, .resourceMultiplier: resourcesReady
        default: heroReady
        }
    }

    /// Hades I observations of one feature intent in the shared Core phase model.
    /// The verified game image supports every feature. Readiness follows the feature's runtime owner.
    func featurePresentation(_ feature: HadesFeature) -> TrainerFeaturePresentation {
        TrainerFeaturePresentation(
            enabled: isEnabled(feature),
            supported: true,
            connected: connected,
            active: isActive(feature),
            dormant: isDormant(feature),
            activationPending: isFeatureOwnerReady(feature) && featureState(feature).pending != nil,
            canActivate: isFeatureOwnerReady(feature),
            canEditDesired: canEditIntent,
            unavailableReason: intentUnavailableReason
        )
    }
    var effectiveBoonRarityTarget: String { pendingBoonRarityIntents?.visible.target ?? boonRarityTarget }
    var effectiveBoonForceLegendary: Bool { pendingBoonRarityIntents?.visible.forceLegendary ?? boonForceLegendary }
    var effectiveBoonForceDuo: Bool { pendingBoonRarityIntents?.visible.forceDuo ?? boonForceDuo }
    func setBoonRarityTarget(_ target: String) {
        setBoonRarity(
            target: target,
            forceLegendary: effectiveBoonForceLegendary,
            forceDuo: effectiveBoonForceDuo
        )
    }
    func setBoonForceLegendary(_ enabled: Bool) {
        setBoonRarity(
            target: effectiveBoonRarityTarget,
            forceLegendary: enabled,
            forceDuo: effectiveBoonForceDuo
        )
    }
    func setBoonForceDuo(_ enabled: Bool) {
        setBoonRarity(
            target: effectiveBoonRarityTarget,
            forceLegendary: effectiveBoonForceLegendary,
            forceDuo: enabled
        )
    }
    func setBoonRarity(target: String, forceLegendary: Bool, forceDuo: Bool, completion: ((Bool) -> Void)? = nil) {
        guard canEditIntent, ["Common", "Rare", "Epic", "Heroic"].contains(target) else {
            completion?(false)
            return
        }
        let requestID = TrainerDesiredIntents.enqueue(
            .init(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo),
            in: &pendingBoonRarityIntents,
            acknowledged: .init(target: boonRarityTarget, forceLegendary: boonForceLegendary, forceDuo: boonForceDuo)
        )
        send(
            .setBoonRarity(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo),
            operation: "hades.boonRarityEnabled"
        ) { [weak self] ok in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.pendingBoonRarityIntents) }
            completion?(ok)
        }
    }
    func setFishingChance(_ chance: Double?, completion: ((Bool) -> Void)? = nil) {
        setOccurrenceChance(chance, for: .generateFishing, completion: completion)
    }

    func setChaosGateChance(_ chance: Double?, completion: ((Bool) -> Void)? = nil) {
        setOccurrenceChance(chance, for: .generateChaosGate, completion: completion)
    }

    var occurrenceActionOwner: OccurrenceActionOwner? {
        guard canMutate, let target, let roomID = world?.roomId else { return nil }
        return OccurrenceActionOwner(launch: services.targetObservation, hero: target, roomID: roomID,
                                     observationGeneration: runtimeOwnerGeneration, profileGeneration: profileDraftGeneration)
    }

    private func canFollowOccurrenceEdit(_ action: HadesShortcutAction) -> Bool {
        guard !backendAccess.requiresTargetRestart, pendingBlockingRequests == 1,
              let edit = pendingOccurrenceEdit, edit.action == action, edit.followup == nil else { return false }
        return edit.owner == occurrenceActionOwner
    }

    private func setOccurrenceChance(_ chance: Double?, for action: HadesShortcutAction,
                                     fromPairedAction: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard canEditIntent, chance.map({ $0.isFinite && (0...100).contains($0) }) ?? true else {
            completion?(false)
            return
        }
        let fishing = action == .generateFishing
        let current = fishing ? fishingChance : chaosGateChance
        guard pendingBlockingRequests > 0 || chance != current else {
            completion?(true)
            return
        }
        let id = UUID()
        // An explicit Generate may finish the field in its own button
        // action. Only that row may follow the acknowledged edit.
        if fromPairedAction, shortcutUnavailableReason(action) == nil, let owner = occurrenceActionOwner {
            pendingOccurrenceEdit = PendingOccurrenceEdit(id: id, action: action, owner: owner)
        }
        send(fishing ? .setFishingChance(chance) : .setChaosGateChance(chance),
             operation: fishing ? "hades.fishing.probability" : "hades.chaosGate.probability") { [weak self] ok in
            if let self {
                if fishing { self.fishingChanceRevision &+= 1 }
                else { self.chaosGateChanceRevision &+= 1 }
                if let edit = self.pendingOccurrenceEdit, edit.id == id {
                    self.pendingOccurrenceEdit = nil
                    edit.followup?(ok && edit.owner == self.occurrenceActionOwner)
                }
            }
            completion?(ok)
        }
    }
    func setFeature(_ feature: HadesFeature, value: Any, completion: ((Bool) -> Void)? = nil) {
        guard canEditIntent else {
            completion?(false)
            return
        }
        let requestID = UUID()
        // The observed value stays in the feature state; a queued toggle only
        // decides what the control shows until its own request settles.
        if feature.isToggle, let enabled = value as? Bool {
            let state = featureState(feature)
            let accepted = state.value?.bool ?? false
            TrainerDesiredIntents.enqueue(enabled, in: &state.pending, acknowledged: accepted, id: requestID)
        }
        let speedIntent = feature == .gameSpeed ? (value as? Double).map { (requestID, $0) } : nil
        send(.setFeature(feature: feature.rawValue, value: value), operation: feature.key,
             speedIntent: speedIntent) { [weak self] ok in
            // The reply has been projected; only this request's intent retires.
            if let self {
                if feature.isToggle {
                    TrainerDesiredIntents.settle(requestID, in: &self.featureState(feature).pending)
                }
                if feature == .gameSpeed,
                   let index = self.pendingGameSpeedIntents.firstIndex(where: { $0.requestID == requestID }) {
                    self.pendingGameSpeedIntents.remove(at: index)
                }
            }
            completion?(ok)
        }
    }
    static func displayText(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(value)
    }
    /// Validation and game meaning stay with Hades; Core only owns completion.
    /// Hero-owned value edits apply to the Hero captured when editing began;
    /// permanent resource edits apply to the loaded save. Invalid or unavailable
    /// edits emit one notice. A profile transition discards an earlier draft silently.
    func completeTextEdit(_ edit: HadesTextEdit, text: String, changed: Bool, target captured: HadesHeroTarget?,
                          runtimeOwnerGeneration capturedGeneration: UInt64? = nil,
                          profileDraftGeneration capturedProfileGeneration: UInt64? = nil,
                          followsPairedAction: Bool = false,
                          onRejection: (String) -> Void) -> String {
        let current: Double?
        var range = 0.0...1_000_000_000.0
        var integer = true
        var optionalCurrent = false
        let available: Bool
        var heroOwned = true
        let apply: (Double) -> Void
        switch edit {
        case let .value(value):
            current = observed(value)
            if value == .health || value == .maxHealth { range = 1...1_000_000_000 }
            available = canMutate && capturedGeneration == runtimeOwnerGeneration
            apply = { self.setValue(value.rawValue, value: $0, target: captured) }
        case let .resource(id):
            current = resources[id]
            available = resourceEditorUnavailableReason == nil && capturedGeneration == runtimeOwnerGeneration
            heroOwned = false
            apply = { self.setResource(id, value: $0) }
        case let .feature(feature):
            current = number(feature)
            if feature == .dashBonus {
                range = 0...20
            } else if feature == .moneyMultiplier || feature == .resourceMultiplier {
                range = 1...100
            } else {
                range = 0.1...100
            }
            integer = feature == .dashBonus
            available = canEditIntent
            heroOwned = false
            apply = { self.setFeature(feature, value: $0) }
        case .fishingChance:
            current = fishingChance
            range = 0...100
            integer = false
            optionalCurrent = true
            available = canEditIntent
            heroOwned = false
            apply = { self.setOccurrenceChance($0, for: .generateFishing, fromPairedAction: followsPairedAction) }
        case .chaosGateChance:
            current = chaosGateChance
            range = 0...100
            integer = false
            optionalCurrent = true
            available = canEditIntent
            heroOwned = false
            apply = { self.setOccurrenceChance($0, for: .generateChaosGate, fromPairedAction: followsPairedAction) }
        }
        let restored = current.map(Self.displayText) ?? ""
        guard changed else { return restored }
        if let capturedProfileGeneration, capturedProfileGeneration != profileDraftGeneration { return restored }
        if heroOwned && captured != target {
            onRejection("hades.error.staleHero")
            presentFeedback(TrainerTextToken(key: "hades.error.staleHero"), tone: .warning)
            return restored
        }
        guard available && (optionalCurrent || current != nil) && !busy else {
            onRejection("hades.input.unavailable")
            presentFeedback(TrainerTextToken(key: "hades.input.unavailable"), tone: .warning)
            return restored
        }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, range.contains(value),
              !integer || (Int(raw) != nil && value.rounded() == value) else {
            onRejection("hades.input.invalid")
            presentFeedback(TrainerTextToken(key: "hades.input.invalid"), tone: .warning)
            return restored
        }
        if current != value { apply(value) }
        return Self.displayText(value)
    }
    func setValue(_ field: String, value: Double, target: HadesHeroTarget?) {
        let persistsThroughLock =
            ((field == "health" || field == "maxHealth") && healthLocked)
            || (field == "money" && moneyLocked)
            || (field == "rerolls" && rerollsLocked)
        let runOwned = ["health", "maxHealth", "godGauge", "money", "rerolls"].contains(field)
        sendToHero(
            .setValue(field: field, value: value),
            target: target,
            operation: "hades.values",
            warnIfRunOwned: runOwned && !persistsThroughLock
        )
    }
    func setResource(_ resource: String, value: Double) {
        guard resourceEditorUnavailableReason == nil, resources[resource] != nil else { return }
        send(.setResource(resource: resource, value: value), operation: "hades.resources")
    }
    func lockResource(_ resource: String, locked: Bool) {
        guard resourceEditorUnavailableReason == nil, resources[resource] != nil else { return }
        send(.lockResource(resource: resource, locked: locked), operation: "hades.resources")
    }
    func lockHealth(_ locked: Bool) {
        sendToHero(
            .lockVital(vital: "health", locked: locked),
            target: target,
            operation: "hades.values"
        )
    }
    func lockMoney(_ locked: Bool) {
        guard !(locked && isEnabled(.infiniteMoney)) else { return }
        sendToHero(
            .lockResource(resource: "Money", locked: locked),
            target: target,
            operation: "hades.values"
        )
    }
    func lockRerolls(_ locked: Bool) {
        guard !(locked && isEnabled(.infiniteRerolls)) else { return }
        sendToHero(
            .lockRerolls(locked: locked),
            target: target,
            operation: "hades.values"
        )
    }
    func gainResource(_ resource: String, amount: Double, target: HadesHeroTarget?) {
        sendToHero(
            .gainResource(resource: resource, amount: amount),
            target: target,
            operation: "hades.gainResource",
            warnIfRunOwned: resource == "Money" && !moneyLocked
        )
    }
    @discardableResult
    func worldAction(_ request: HadesRequest, roomID: String?, operation: String,
                     repeatableSpawn: Bool = false, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard let roomID, roomID == world?.roomId else {
            presentFeedback(TrainerTextToken(key: "hades.error.staleRoom"), tone: .warning)
            return false
        }
        return sendToHero(request, extraParams: ["roomId": roomID], target: target,
                          operation: operation, repeatableSpawn: repeatableSpawn, completion: completion)
    }

    func repairWorldActionSelection() {
        let doors = world?.doors ?? []
        if !doors.contains(where: { $0.effectiveDoorToken == selectedWorldExitToken }) {
            selectedWorldExitToken = doors.first?.effectiveDoorToken ?? ""
        }
        if let exit = selectedWorldExit {
            if let lease = exit.activeLease {
                selectedWorldExitTarget = lease.choice.id
            } else if !(selectedWorldExitChoice.map(exit.isEnabled) ?? false) {
                selectedWorldExitTarget = exit.defaultChoice?.id ?? ""
            }
        } else {
            selectedWorldExitTarget = ""
        }

        if let occurrence = worldOccurrenceLease {
            selectedWorldOccurrenceTarget = occurrence.target
        } else if !worldOccurrenceTargets.contains(where: { $0.id == selectedWorldOccurrenceTarget }) {
            selectedWorldOccurrenceTarget = worldOccurrenceTargets.first?.id ?? ""
        }

        if world?.chamberObjectChoices.contains(selectedChamberObject) != true {
            selectedChamberObject = world?.objects.first ?? world?.chamberObjectChoices.first ?? "trove"
        }
    }

    @discardableResult
    func toggleSelectedWorldExit(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate && canAcceptRuntimeAction, let exit = selectedWorldExit else { return false }
        if let lease = exit.activeLease {
            return worldAction(
                .cancelWorldExit(doorToken: exit.effectiveDoorToken, leaseToken: lease.leaseToken),
                roomID: world?.roomId,
                operation: "hades.worldActions.modifyExit", completion: completion
            )
        }
        guard let choice = selectedWorldExitChoice, exit.isEnabled(choice) else {
            return false
        }
        return worldAction(
            .applyWorldExit(doorToken: exit.effectiveDoorToken, room: choice.room, reward: choice.reward),
            roomID: world?.roomId,
            operation: "hades.worldActions.modifyExit", completion: completion
        )
    }

    @discardableResult
    func toggleWorldOccurrence(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate && canAcceptRuntimeAction else { return false }
        if let lease = worldOccurrenceLease {
            return worldAction(
                .cancelWorldOccurrence(leaseToken: lease.leaseToken),
                roomID: world?.roomId,
                operation: "hades.occurrence.title", completion: completion
            )
        }
        guard worldOccurrenceTargets.contains(where: { $0.id == selectedWorldOccurrenceTarget }) else {
            return false
        }
        return worldAction(
            .applyWorldOccurrence(targetID: selectedWorldOccurrenceTarget),
            roomID: world?.roomId,
            operation: "hades.occurrence.title", completion: completion
        )
    }

    @discardableResult
    func generateSelectedChamberObject(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard chamberObjectActionAvailable else { return false }
        return worldAction(
            .generateChamberObject(object: selectedChamberObject),
            roomID: world?.roomId,
            operation: "hades.chamberObject", completion: completion
        )
    }

    @discardableResult
    func generateFishing(completion: ((Bool) -> Void)? = nil) -> Bool {
        generateOccurrence(.generateFishing, completion: completion)
    }

    @discardableResult
    func generateChaosGate(completion: ((Bool) -> Void)? = nil) -> Bool {
        generateOccurrence(.generateChaosGate, completion: completion)
    }

    private func generateOccurrence(_ action: HadesShortcutAction, completion: ((Bool) -> Void)?) -> Bool {
        if canFollowOccurrenceEdit(action) {
            pendingOccurrenceEdit?.followup = { [weak self] success in
                guard success, self?.generateOccurrence(action, completion: completion) == true
                else { completion?(false); return }
            }
            return true
        }
        guard shortcutUnavailableReason(action) == nil else { return false }
        let fishing = action == .generateFishing
        return worldAction(fishing ? .generateFishing : .generateChaosGate, roomID: world?.roomId,
                           operation: fishing ? "hades.generateFishing" : "hades.generateChaosGate", completion: completion)
    }
    /// A Generate row acts for a ready Hero in an observed run room, the House or the Courtyard.
    var canSpawnReward: Bool {
        canMutate && canQueueAnotherSpawn && scenePolicy.allowsReward(hasWorld: world != nil)
    }
    /// The House and the Courtyard keep the ended run's CurrentRun until the next run starts.
    private var scenePolicy: HadesScenePolicy { HadesScenePolicy(scene: scene) }
    private var isHubScene: Bool { scenePolicy.isHub }
    var canAcquireExactTrait: Bool { canMutate && canQueueAnotherSpawn }
    /// One Generate row's rewards, in world-catalog order.
    func rewards(in group: HadesRewardGroup) -> [HadesWorldReward] { worldRewards.filter { $0.group == group } }
    /// Generates one reward of a row in the current room; false when the row cannot act on it.
    @discardableResult
    func spawnReward(_ reward: String, in group: HadesRewardGroup, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canSpawnReward, rewards(in: group).contains(where: { $0.id == reward }) else { return false }
        if world == nil {
            return sendToHero(
                .spawnReward(reward),
                target: target,
                operation: "hades.spawnReward",
                repeatableSpawn: true,
                warnIfRunOwned: true,
                warningKey: HadesScenePolicy.rewardReset,
                completion: completion
            )
        }
        return worldAction(.spawnReward(reward), roomID: world?.roomId,
                           operation: "hades.spawnReward", repeatableSpawn: true, completion: completion)
    }
    private func matchesExactAcquisitionQuery(_ entry: HadesCatalogEntry) -> Bool {
        entry.kind != "curse" && entry.kind != "chaos" && entry.matches(exactAcquisitionQuery)
    }

    var filteredExactAcquisitionTraits: [HadesCatalogEntry] {
        catalog.filter(matchesExactAcquisitionQuery)
    }

    private func acquisitionOption(_ target: HadesAcquisitionTarget) -> HadesCatalogEntry? {
        switch target {
        case .exact:
            return catalog.first { $0.id == selectedExactTrait && matchesExactAcquisitionQuery($0) }
        case .chaos:
            return catalog.first { $0.id == selectedChaosBlessing && $0.kind == "chaos" }
        }
    }

    var acquisitionRarityOptions: [String] { acquisitionOption(acquisitionTarget)?.rarities ?? [] }
    var acquisitionSupportsLevel: Bool {
        acquisitionTarget == .exact && acquisitionOption(.exact)?.supportsLevel == true
    }
    var acquisitionAllowsCallerRarity: Bool { !acquisitionRarityOptions.isEmpty }

    func selectAcquisitionRarity(_ rarity: String) {
        guard acquisitionRarityOptions.contains(rarity) else { return }
        acquisitionRarity = rarity
        acquisitionRarityAdjustment = .none
    }

    /// Revalidate before applying, including a hotkey invoked from the other
    /// action. An adjusted value must be visible before the next one-shot.
    @discardableResult
    func activateAcquisition(_ target: HadesAcquisitionTarget, confirmationRequired: Bool = false) -> Bool {
        let previousTarget = acquisitionTarget
        acquisitionTarget = target
        guard let option = acquisitionOption(target) else {
            acquisitionRarityAdjustment = .none
            resolvedAcquisitionSignature = nil
            return false
        }
        let signature = [
            target.rawValue, option.id, option.rarities.joined(separator: ","),
            target == .chaos ? selectedChaosCurse : ""
        ].joined(separator: "|")
        // A number draft belongs to a particular acquisition target. A new
        // catalog observation for the same target must not clear a focused
        // edit; switching target identity must reset its level before Apply.
        let levelIdentity = target.rawValue + "|" + option.id
        if acquisitionLevelIdentity != levelIdentity {
            if acquisitionLevelIdentity != nil { acquisitionLevel = "1" }
            acquisitionLevelIdentity = levelIdentity
        }
        let changed = previousTarget != target || resolvedAcquisitionSignature != signature
        let resolved = TrainerOrderedOptionReconciler.resolve(
            previous: acquisitionRarity.isEmpty ? nil : acquisitionRarity,
            supported: option.rarities,
            preferredOrder: ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary"]
        )
        if let rarity = resolved.option { acquisitionRarity = rarity }
        if changed { acquisitionRarityAdjustment = resolved.adjustment }
        resolvedAcquisitionSignature = signature
        return !(confirmationRequired && changed && resolved.requiresVisibleConfirmation)
    }

    private var selectedAcquisitionRarity: String? {
        let options = acquisitionRarityOptions
        return options.contains(acquisitionRarity) ? acquisitionRarity : nil
    }

    private func isPersistentEquipmentTrait(_ traitID: String) -> Bool {
        guard let kind = catalog.first(where: { $0.id == traitID })?.kind else { return false }
        return HadesScenePolicy.isEquipment(kind)
    }

    @discardableResult
    func acquireSelectedTrait(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canAcquireExactTrait,
              let trait = acquisitionOption(.exact), trait.acquirable != false,
              activateAcquisition(.exact, confirmationRequired: true),
              let rarity = selectedAcquisitionRarity else { return false }
        let level: Int
        if trait.supportsLevel {
            guard let amount = Int(acquisitionLevel), (1...100).contains(amount) else { return false }
            level = amount
        } else {
            level = 1
        }
        return sendToHero(
            .addTrait(trait: trait.id, rarity: rarity, level: level),
            target: target, operation: "hades.acquire", repeatableSpawn: true,
            warnIfRunOwned: !isPersistentEquipmentTrait(trait.id), completion: completion
        )
    }

    @discardableResult
    func acquireSelectedChaosPair(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate && canAcceptRuntimeAction,
              let blessing = acquisitionOption(.chaos), blessing.acquirable != false,
              catalog.contains(where: { $0.id == selectedChaosCurse && $0.kind == "curse" }),
              activateAcquisition(.chaos, confirmationRequired: true),
              let rarity = selectedAcquisitionRarity,
              let encounters = Int(acquisitionEncounters), (1...100).contains(encounters) else { return false }
        return sendToHero(
            .addChaosPair(blessing: blessing.id, curse: selectedChaosCurse, rarity: rarity, encounters: encounters),
            target: target, operation: "hades.chaosPair", warnIfRunOwned: true, completion: completion
        )
    }

    @discardableResult
    func openSellTraits(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canOpenSellTraitsAction else { return false }
        return sendToHero(.openSellTraits, target: target, operation: "hades.purgingPool", completion: completion)
    }

    func updateTrait(_ trait: HadesCurrentTrait, rarity: String, level: Int, target: HadesHeroTarget?) {
        sendToHero(
            .updateTrait(instanceID: trait.instanceId, rarity: rarity, level: level),
            target: target, operation: "hades.apply",
            warnIfRunOwned: !isPersistentEquipmentTrait(trait.name)
        )
    }
    func removeTrait(_ trait: HadesCurrentTrait) {
        sendToHero(
            .removeTrait(instanceID: trait.instanceId),
            target: target, operation: "hades.remove",
            warnIfRunOwned: !isPersistentEquipmentTrait(trait.name)
        )
    }

    func setTraitUses(_ trait: HadesCurrentTrait, uses: Int, target: HadesHeroTarget?) {
        let removesPersistentEquipment = uses == 0 && trait.canExpire == true
            && isPersistentEquipmentTrait(trait.name)
        sendToHero(
            .setTraitUses(instanceID: trait.instanceId, uses: uses),
            target: target, operation: "hades.remainingUses",
            warnIfRunOwned: !removesPersistentEquipment
        )
    }
    func expireTrait(_ trait: HadesCurrentTrait) {
        sendToHero(
            .expireTrait(instanceID: trait.instanceId),
            target: target,
            operation: trait.blessing == nil ? "hades.expireEffect" : "hades.activateBlessing",
            warnIfRunOwned: !isPersistentEquipmentTrait(trait.name)
        )
    }
    func refreshTrait(_ trait: HadesCurrentTrait) {
        sendToHero(
            .refreshTrait(instanceID: trait.instanceId),
            target: target, operation: "hades.refreshEffect",
            warnIfRunOwned: true
        )
    }
    /// Use Core's live-session reason even while detached: only the owner
    /// can reset durable settings for this target.
    var disableAllUnavailableReason: TrainerTextToken? {
        backendAccess.admission.issue(for: HadesCommand.disableAll, connected: connected)
            ?? (hostActionsEnabled ? nil : Self.workbenchUnavailable)
    }
    var canDisableAll: Bool { disableAllUnavailableReason == nil }
    func disableAll(completion: ((Bool) -> Void)? = nil) {
        guard canDisableAll else {
            completion?(false)
            return
        }
        profileDraftGeneration &+= 1
        send(.disableAll, operation: "host.disableAll", completion: completion)
    }
    func makeSaveEditorModel(snapshotID: String? = nil) -> HadesSaveEditorModel {
        HadesSaveEditorModel(session: session, snapshotID: snapshotID)
    }
    func listProfiles() { send(.listProfiles, operation: "hades.manage.profiles", announceSuccess: false) }
    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        send(.saveProfile(name: name, shortcuts: shortcuts.payload()), operation: "hades.profile.save", completion: completion)
    }
    func clearProfileShortcutWarning() { profileShortcutWarning = nil }
    func loadProfile(_ name: String) {
        profileShortcutWarning = nil
        profileDraftGeneration &+= 1
        send(.loadProfile(name: name), operation: "hades.profile.load")
    }
    func deleteProfile(_ name: String) { send(.deleteProfile(name: name), operation: "host.delete") }
    func manageNewerProfile(_ action: TrainerNewerProfileAction, _ id: String, _ name: String?,
                            _ completion: @escaping (String?, Bool) -> Void) {
        let command = HadesCommand.manageNewerProfile
        session.manageNewerProfile(action, id: id, name: name, command: command.rawValue,
                                   timeout: command.timeout, completion: completion)
    }
    func runDiagnostics() { send(diagnosticsRequest, operation: "hades.manage.diagnostics", announceSuccess: false) }
    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(diagnosticsRequest, reply: { [weak self] reply in
            self?.services.exportDiagnosticReply(reply, report: { $0["diagnostics"] as? [String: Any] },
                                                  saveHandler: saveHandler)
        }, operation: "hades.diagnostics.export", announceSuccess: false)
    }

    /// The originating field shows the same rejection inline; this is only the
    /// transient page notice, never retained as a current issue.
    func rejectInvalidValue() { presentFeedback(TrainerTextToken(key: "hades.error.invalidValue"), tone: .warning) }

    private func presentFeedback(_ text: TrainerTextToken, tone: TrainerFeedbackTone) {
        services.feedback.present(text, tone: tone)
    }

    /// Consume only the transient presentation event; current issues keep
    /// their owner state.
    func dismissFeedback(_ id: UUID) { services.feedback.dismiss(id) }

    func showFeedbackDetails(for noticeID: UUID? = nil) {
        services.feedback.showDetails(for: noticeID)
    }

    func closeFeedbackDetails() {
        services.feedback.closeDetails()
    }
    func traitName(_ trait: HadesCurrentTrait, language: TrainerPresentationLanguage) -> String {
        catalog.first { $0.id == trait.name }?.name(language: language.rawValue)
            ?? traitNames[trait.name]?[language.rawValue]
            ?? traitNames[trait.name]?["en"]
            ?? HadesPresentation.text("hades.unknownTrait", language: language)
    }

    @discardableResult
    private func sendToHero(_ request: HadesRequest, extraParams: [String: Any] = [:], target captured: HadesHeroTarget?,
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

    func shortcutText(_ action: HadesShortcutAction) -> String {
        _ = shortcutRevision
        return shortcuts.chord(action).displayText
    }
    @discardableResult
    func setShortcut(_ action: HadesShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch shortcuts.set(action, chord: chord) {
        case .applied:
            shortcutRevision += 1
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
        shortcutRevision += 1
        installShortcuts()
    }
    var shortcutEditingUnavailableKey: String? {
        _ = shortcutRevision
        return shortcuts.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }
    private func installShortcuts() {
        hotkeys.register(HadesWorkbenchCatalog.orderedShortcutActions.map { HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0)) })
    }
    private static let fishingUnavailableCodes: Set<String> = [
        "scene", "native", "existing", "placement", "rod", "spacing", "progression",
    ]
    private static let chaosUnavailableCodes: Set<String> = [
        "scene", "native", "existing", "route", "placement", "occupied", "room", "spacing", "progression",
    ]

    private func runtimeActionUnavailableReason(_ use: Availability) -> TrainerTextToken? {
        liveEditUnavailableReason ?? (permitsAction(use) ? nil : Self.workbenchUnavailable)
    }

    func chamberObjectUnavailableReason(_ object: String, for use: Availability = .admission) -> TrainerTextToken? {
        if let reason = runtimeActionUnavailableReason(use) { return reason }
        return world?.objects.contains(object) == true ? nil
            : TrainerTextToken(key: world?.objectReasons?[object] ?? "hades.chamberObject.empty")
    }

    func rewardActionUnavailableReason(_ group: HadesRewardGroup, for use: Availability = .admission) -> TrainerTextToken? {
        if let reason = liveEditUnavailableReason { return reason }
        guard permitsAction(use, repeatable: true), scenePolicy.allowsReward(hasWorld: world != nil) else { return Self.workbenchUnavailable }
        let options = rewards(in: group)
        if options.isEmpty { return TrainerTextToken(key: "hades.spawn.noItems") }
        return options.contains { $0.id == selectedRewards[group] }
            ? nil : TrainerTextToken(key: "hades.selectTraitPlaceholder")
    }

    /// Project each destination's admission, including context the generic
    /// runtime cannot explain (selected exit, room, pool, or reward).
    func shortcutUnavailableReason(_ action: HadesShortcutAction, for use: Availability = .admission) -> TrainerTextToken? {
        if let group = action.rewardGroup { return rewardActionUnavailableReason(group, for: use) }
        switch action {
        case .disableAll:
            return disableAllUnavailableReason
        case .generateFishing:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard let world else { return TrainerTextToken(key: "hades.fishing.unavailable.scene") }
            if world.canFish { return nil }
            let code = world.fishingReason.flatMap { Self.fishingUnavailableCodes.contains($0) ? $0 : nil } ?? "room"
            return TrainerTextToken(key: "hades.fishing.unavailable.\(code)")
        case .generateChaosGate:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard let world else { return TrainerTextToken(key: "hades.chaosGate.unavailable.scene") }
            if world.canChaos { return nil }
            let code = world.chaosReason.flatMap { Self.chaosUnavailableCodes.contains($0) ? $0 : nil } ?? "progression"
            return TrainerTextToken(key: "hades.chaosGate.unavailable.\(code)")
        case .applyWorldExit:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            if hasApplicableExit { return nil }
            return TrainerTextToken(key: selectedWorldExit == nil ? "hades.worldActions.noExit" : "hades.worldActions.noTarget")
        case .applyWorldOccurrence:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            return hasApplicableOccurrence ? nil : TrainerTextToken(key: "hades.occurrence.noTarget")
        case .generateChamberObject:
            return chamberObjectUnavailableReason(selectedChamberObject, for: use)
        case .openSellTraits:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard !canOpenSellTraits else { return nil }
            // A false availability flag does not identify a missing menu,
            // an already-open screen, or any other native refusal.
            return TrainerTextToken(key: isHubScene ? "hades.purgingPool.requiresChamber" : "hades.purgingPool.unavailable")
        default:
            return intentUnavailableReason
        }
    }

    func acquisitionUnavailableReason(_ target: HadesAcquisitionTarget, for use: Availability = .admission) -> TrainerTextToken? {
        switch target {
        case .chaos:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard let blessing = acquisitionOption(.chaos), blessing.acquirable != false,
                  catalog.contains(where: { $0.id == selectedChaosCurse && $0.kind == "curse" })
            else { return TrainerTextToken(key: "hades.selectTraitPlaceholder") }
            return nil
        case .exact:
            if let reason = liveEditUnavailableReason { return reason }
            guard permitsAction(use, repeatable: true) else { return Self.workbenchUnavailable }
            guard let trait = acquisitionOption(.exact), trait.acquirable != false
            else { return TrainerTextToken(key: "hades.selectTraitPlaceholder") }
            return nil
        }
    }

    /// Hades II's refusal feedback: a log line, a warning notice and the rejected sound.
    private func rejectShortcut(_ actionID: String, reason: TrainerTextToken? = nil) {
        logSink.append("shortcut.rejected action=\(actionID) reason=\(reason?.key ?? "unavailable")")
        presentFeedback(reason ?? TrainerTextToken(key: "hades.shortcut.unavailable"), tone: .warning)
        playHotkeyFeedback(.rejected)
    }

    private func makeOneShotShortcutResult() -> (Bool) -> Void {
        { [weak self] success in
            self?.playHotkeyFeedback(success ? .completed : .rejected)
        }
    }

    private func makeDeferredShortcutResult() -> (Bool) -> Void {
        { [weak self] success in
            self?.playHotkeyFeedback(success ? .deferred : .rejected)
        }
    }

    func featureHotkeyFeedback(_ feature: HadesFeature, targetEnabled: Bool) -> TrainerHotkeyFeedback {
        guard targetEnabled else { return .disabled }
        if isActive(feature) { return .enabled }
        if isDormant(feature) || !connected || !isFeatureOwnerReady(feature) { return .deferred }
        return .unconfirmed
    }

    private func performFeatureShortcut(_ feature: HadesFeature) {
        let targetEnabled = !isEnabled(feature)
        setFeature(feature, value: targetEnabled) { [weak self] success in
            guard let self else { return }
            guard success else {
                self.playHotkeyFeedback(.rejected)
                return
            }
            let feedback = self.featureHotkeyFeedback(feature, targetEnabled: targetEnabled)
            if case .unconfirmed = feedback {
                self.presentFeedback(TrainerTextToken(key: "hades.shortcut.unconfirmed"), tone: .information)
            }
            self.playHotkeyFeedback(feedback)
        }
    }

    func performShortcut(_ rawValue: String) {
        guard !shortcutSettingsPresented, let action = HadesShortcutAction(rawValue: rawValue) else {
            rejectShortcut(rawValue); return
        }
        if let reason = shortcutUnavailableReason(action) {
            rejectShortcut(rawValue, reason: reason)
            return
        }
        // A Generate row's shortcut acts on the selection the row shows, under
        // the same gate as its button.
        if let group = action.rewardGroup {
            if !spawnReward(selectedRewards[group] ?? "", in: group, completion: makeOneShotShortcutResult()) {
                rejectShortcut(rawValue)
            }
            return
        }
        if action == .applyWorldExit {
            if !toggleSelectedWorldExit(completion: makeDeferredShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .applyWorldOccurrence {
            if !toggleWorldOccurrence(completion: makeDeferredShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .generateChamberObject {
            if !generateSelectedChamberObject(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .openSellTraits {
            if !openSellTraits(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .generateFishing {
            if !generateFishing(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
        } else if action == .generateChaosGate {
            if !generateChaosGate(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
        } else if action == .decreaseGameSpeed || action == .increaseGameSpeed {
            let delta = action == .decreaseGameSpeed ? -0.1 : 0.1
            let current = number(.gameSpeed)
            let next = min(10.0, max(0.0, (current + delta) * 10.0).rounded() / 10.0)
            guard abs(next - current) >= 0.0001 else {
                rejectShortcut(rawValue)
                return
            }
            setFeature(.gameSpeed, value: next, completion: makeOneShotShortcutResult())
        } else if action == .disableAll {
            let wasConnected = connected
            disableAll { [weak self] success in
                guard let self else { return }
                let confirmed = wasConnected && self.connected
                self.playHotkeyFeedback(success ? (confirmed ? .disabled : .deferred) : .rejected)
            }
        } else if let feature = HadesFeature(rawValue: rawValue) {
            performFeatureShortcut(feature)
        }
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

    private func send(_ request: HadesRequest, extraParams: [String: Any] = [:],
                      reply: ((BackendReply) -> Void)? = nil, operation: String,
                      announceSuccess: Bool = true, repeatableSpawn: Bool = false,
                      speedIntent: (requestID: UUID, value: Double)? = nil,
                      completion: ((Bool) -> Void)? = nil) {
        let needsTrustedTarget = request.command.requiresTrustedTarget(connected: connected)
        if let speedIntent {
            pendingGameSpeedIntents.append(PendingGameSpeed(requestID: speedIntent.requestID, value: speedIntent.value,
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
        let setting = connected && (request.command == .setFeature || request.command == .setBoonRarity
            || request.command == .setFishingChance || request.command == .setChaosGateChance)
        pendingBlockingRequests += 1
        if setting { pendingSettings += 1 }
        if repeatableSpawn { pendingRepeatableSpawns += 1 }
        projectRequests()
        session.send(request.command, connected: connected, params: payload, operation: operation,
                     announceSuccess: announceSuccess && !expectedPending,
                     started: { [weak self] in
                         if let observationID { self?.activeResourceStatusRequestID = observationID }
                         if let ownerReadID { self?.activeOwnerRead = (ownerReadID, connecting, true) }
                     },
                     reply: reply,
                     completion: { [weak self] ok in
            if let self, self.backendRestartGeneration == restartGeneration {
                self.pendingBlockingRequests = max(0, self.pendingBlockingRequests - 1)
                if let ownerReadID, self.activeOwnerRead?.id == ownerReadID {
                    self.activeOwnerRead = nil
                    if connecting && (!ok || !self.connected) { self.pendingRunReadySignal = false }
                }
                if let observationID, self.activeResourceStatusRequestID == observationID {
                    self.activeResourceStatusRequestID = nil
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

    private func receiveStatus(_ status: TrainerBackendStatus, previous: TrainerBackendStatus) {
        backendStatus = status
        backendAccess = BackendAccess(status)
        busy = status.busy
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

    func applyStaleBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, acceptsTargetObservation: false)
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, acceptsTargetObservation: true)
    }

    private func applyBackendPayload(_ payload: [String: Any], acceptsTargetObservation: Bool) {
        let catalogPayload = payload["catalog"] != nil
        do {
            try decode(payload, acceptsTargetObservation: acceptsTargetObservation)
            // Only the same kind of payload proves its failure resolved.
            if catalogPayload { catalogIssue = nil }
            else if acceptsTargetObservation && payload["connected"] != nil { observationIssue = nil }
        } catch {
            guard acceptsTargetObservation else { return }
            let issue = TrainerTextToken(key: catalogPayload ? "hades.error.catalog" : "hades.error.protocol")
            let previous = catalogPayload ? catalogIssue : observationIssue
            if catalogPayload { catalogIssue = issue } else {
                resetObservation()
                observationIssue = issue
            }
            if previous != issue { presentFeedback(issue, tone: .warning) }
        }
    }

    private func decode(_ payload: [String: Any], acceptsTargetObservation: Bool) throws {
        let data = try JSONSerialization.data(withJSONObject: payload)
        if let rows = payload["profiles"] {
            profiles = try JSONDecoder().decode([TrainerProfileEntry].self,
                from: JSONSerialization.data(withJSONObject: rows))
        }
        if let profileShortcuts = payload["shortcuts"] as? [String: Any] {
            switch shortcuts.applyProfile(profileShortcuts) {
            case .applied:
                profileShortcutWarning = nil
                shortcutRevision += 1
                installShortcuts()
            case .unsupportedLayoutVersion(let version):
                profileShortcutWarning = TrainerTextToken(
                    key: "hades.error.profileShortcutLayoutUnsupported",
                    arguments: [String(version)]
                )
            case .invalidLayoutVersion:
                profileShortcutWarning = TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
            case .storageUnavailable:
                profileShortcutWarning = TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
            }
        }
        if acceptsTargetObservation,
           let report = payload["diagnostics"] as? [String: Any],
           let checks = report["checks"] as? [[String: Any]] {
            diagnostics = checks.compactMap(TrainerDiagnosticCheck.decode)
        }
        if payload["catalog"] != nil {
            let decoded = try JSONDecoder().decode(HadesCatalogPayload.self, from: data)
            catalog = decoded.catalog
            let received = decoded.resourceCatalog.reduce(into: [String: HadesResourceDefinition]()) {
                $0[$1.id] = $1
            }
            if case .success(let shipped) = HadesResourceDefinition.shipped {
                resourceCatalog = shipped.map { received[$0.id] ?? $0 }
            } else {
                resourceCatalog = decoded.resourceCatalog
            }
            resolvedAcquisitionSignature = nil
            if !catalog.contains(where: { $0.id == selectedChaosBlessing && $0.kind == "chaos" }) {
                selectedChaosBlessing = catalog.first { $0.kind == "chaos" }?.id ?? ""
            }
            if !catalog.contains(where: { $0.id == selectedChaosCurse && $0.kind == "curse" }) {
                selectedChaosCurse = catalog.first { $0.kind == "curse" }?.id ?? ""
            }
            traitNames = decoded.traitNames ?? [:]
            worldRewards = decoded.worldRewards ?? []
            worldTerms = decoded.worldTerms ?? [:]
            worldDescriptions = decoded.worldDescriptions ?? [:]
            traitDescriptions = decoded.traitDescriptions ?? [:]
            // Each Generate row shows a reward the catalog still offers it.
            for group in HadesRewardGroup.allCases {
                let offered = rewards(in: group)
                if !offered.contains(where: { $0.id == selectedRewards[group] }) {
                    selectedRewards[group] = offered.first?.id
                }
            }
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
            retiredScene = RetiredScene(scene: "main_menu", hero: target?.heroId, room: world?.roomId)
            withdrawRuntimeOwners()
        }
        if ownerRead, retiredScene?.admits(state) == true { retiredScene = nil }
        let waitingScene = state.connected ? retiredScene?.scene : nil
        let acceptsHero = state.connected && waitingScene == nil
            && state.scene != "main_menu" && state.scene != "loading"
        heroReady = acceptsHero && state.heroReady
        // A loaded save can be observed before the Hero. A retired room's
        // resourcesReady bit is not proof: wait for a separate post-load read.
        let hadReadyResources = resourcesReady
        let freshSave = retiredScene?.loaded == true && !state.heroReady && (ownerRead || hadReadyResources)
        resourcesReady = state.connected && state.scene != "main_menu" && state.resourcesReady == true
            && (waitingScene == nil || freshSave)
        if waitingScene != nil {
            status = "waiting"
        } else if recoveryText != nil && !state.connected {
            status = "restart_required"
        } else if let decodedStatus = state.status, !decodedStatus.isEmpty {
            status = decodedStatus
        } else {
            status = state.connected
                ? (state.heroReady ? "ready" : "waiting")
                : (backendAccess.requiresTargetRestart ? "restart_required" : "disconnected")
        }
        scene = waitingScene ?? (state.scene?.isEmpty == false ? state.scene : nil) ?? "unknown"
        roomName = acceptsHero ? state.roomName : nil
        invincible = heroReady && state.invincible == true
        // Without a ready Hero, Hero-owned runtime fields report placeholder
        // zeros; they are not observations.
        let heroObserved = heroReady
        let last = waitingScene == nil ? state.lastRuntimeObservation : nil
        let lastHero = last?.heroReady == true ? last : nil
        let lastResources = last?.resourcesReady == true ? last?.resources : nil
        showsLastRuntimeObservation = lastHero != nil || lastResources?.isEmpty == false
        health = heroObserved ? state.health : lastHero?.health
        maxHealth = heroObserved ? state.maxHealth : lastHero?.maxHealth
        money = heroObserved ? state.money : lastHero?.money
        rerolls = heroObserved ? state.rerolls : lastHero?.rerolls
        healthLocked = state.healthLocked ?? false
        moneyLocked = state.moneyLocked ?? false
        rerollsLocked = state.rerollsLocked ?? false
        godGauge = heroObserved ? state.godGauge : lastHero?.godGauge
        maxGodGauge = heroObserved ? state.maxGodGauge : lastHero?.maxGodGauge
        target = heroObserved ? state.target : nil
        for (feature, projection) in featureStates {
            let value = state.features?[feature.rawValue]
            if waitingScene == nil || value != nil { projection.value = value }
            let ready = isFeatureOwnerReady(feature)
            projection.active = ready && state.activeFeatures?[feature.rawValue] == true
            projection.dormant = ready && state.dormantFeatures?[feature.rawValue] == true
        }
        boonRarityTarget = state.boonRarityTarget ?? boonRarityTarget
        boonForceLegendary = state.boonForceLegendary ?? boonForceLegendary
        boonForceDuo = state.boonForceDuo ?? boonForceDuo
        if payload.keys.contains("fishingChance") { fishingChance = state.fishingChance }
        if payload.keys.contains("chaosGateChance") { chaosGateChance = state.chaosGateChance }
        let balances = (resourcesReady ? state.resources : lastResources) ?? [:]
        // Refresh may update a suspended draft's comparison value. A mutation
        // invalidates only the amount whose observed balance actually changed.
        let retiredSave = changedProcess || !resourcesReady
        if hadReadyResources && (retiredSave || balances != resources) {
            for (id, previous) in resources {
                if retiredSave || balances[id] == nil
                    || (activeResourceStatusRequestID == nil && balances[id] != previous) {
                    resourceBalanceRevisions[id, default: 0] &+= 1
                }
            }
        }
        resources = balances
        resourceLocks = state.resourceLocks ?? [:]
        traits = heroObserved ? state.traits ?? [] : []
        canOpenSellTraits = heroObserved && (state.canOpenSellTraits ?? false)
        world = heroObserved ? state.world : nil
        repairWorldActionSelection()
    }

    private func applyDurableIntent(_ state: HadesObservation, payload: [String: Any]) {
        let speedState = featureState(.gameSpeed)
        // The adapter always reports desired speed from preferences, even in a live snapshot.
        let speed = state.features?[HadesFeature.gameSpeed.rawValue]?.gameSpeedIntent(preservingRuntimeFrom: speedState.value)
        if !connected && !state.connected {
            // A detached reply can omit preferences. Retain existing values for those fields.
            for (feature, projection) in featureStates {
                if let value = feature == .gameSpeed ? speed : state.features?[feature.rawValue] {
                    projection.value = value
                }
            }
            healthLocked = state.healthLocked ?? healthLocked
            moneyLocked = state.moneyLocked ?? moneyLocked
            rerollsLocked = state.rerollsLocked ?? rerollsLocked
            resourceLocks = state.resourceLocks ?? resourceLocks
            boonRarityTarget = state.boonRarityTarget ?? boonRarityTarget
            boonForceLegendary = state.boonForceLegendary ?? boonForceLegendary
            boonForceDuo = state.boonForceDuo ?? boonForceDuo
            if payload.keys.contains("fishingChance") { fishingChance = state.fishingChance }
            if payload.keys.contains("chaosGateChance") { chaosGateChance = state.chaosGateChance }
        } else if let speed {
            speedState.value = speed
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
        case "unknown": key = "hades.error.restartRequired"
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
        connected = false; heroReady = false; resourcesReady = false; invincible = false
        showsLastRuntimeObservation = false
        status = recoveryText != nil || backendAccess.requiresTargetRestart ? "restart_required" : "disconnected"
        scene = "unknown"; roomName = nil
        health = nil; maxHealth = nil; money = nil; rerolls = nil
        // Fixed locks are durable desired state. A target/process observation
        // reset clears live values but keeps their desired lock indicators until
        // the backend reprojects the preference document.
        godGauge = nil; maxGodGauge = nil
        target = nil
        let speedState = featureState(.gameSpeed)
        if let speed = speedState.value?.gameSpeedIntent() { speedState.value = speed }
        for state in featureStates.values {
            state.active = false
            state.dormant = false
        }
        resources = [:]; traits = []; canOpenSellTraits = false; world = nil
        selectedWorldExitToken = ""
        selectedWorldExitTarget = ""
        selectedWorldOccurrenceTarget = ""
        selectedChamberObject = "trove"
    }
}

@Observable
private final class HadesFeatureState {
    var value: HadesFeatureValue?
    var active = false
    var dormant = false
    /// Queued toggles; each request settles only its own entry.
    var pending: TrainerDesiredIntents<Bool>?
}

private struct PendingGameSpeed: Equatable {
    let requestID: UUID
    let value: Double
    let requiresTrustedTarget: Bool
}

private struct BoonRarityIntent: Equatable {
    let target: String
    let forceLegendary: Bool
    let forceDuo: Bool
}
