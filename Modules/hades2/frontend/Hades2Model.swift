import Combine
import Foundation
import Observation
import AppKit
import TrainerCore

struct Hades2RuntimeIssuePresentation: Hashable {
    let featureID: String
    let token: TrainerTextToken
}

enum Hades2RuntimeTextEdit {
    case vital(String, field: String), resource(String), rerolls, element(String)
    case stat(String), counter(String), biomeTime, multiplier(String), gameSpeed
    case gathering(Hades2GatheringFamily), chaosGate
}

@Observable
final class Hades2TrainerModel: TrainerHostModel {
    private static let expectedHostProtocolVersion = Hades2GameModule.descriptor.expectedHostProtocolVersion
    private static let expectedModuleProtocolVersion = Hades2GameModule.descriptor.expectedModuleProtocolVersion

    let rooms = Hades2RoomSelection()
    let boonCatalog = Hades2BoonCatalog()
    let values = Hades2Values()
    let settings = Hades2FeatureSettings()
    let traits = Hades2Traits()
    let materials = Hades2Materials()
    let management: Hades2Management
    let notices: Hades2Feedback

    static let gameSpeedInputRange = Hades2MultiplierKey.gameSpeed.range
    var connected = false { didSet { projectRequests() } }
    private(set) var editGeneration: UInt64 = 0
    var activeRequestInteraction: (id: UUID, kind: TrainerRequestInteraction)?
    var foregroundObservationPending = false
    enum SceneObservation: Hashable { case world, garden, facility, gathering, chaosGate, traits }
    var sceneObservationsNeedingRefresh: Set<SceneObservation> = []
    // Only a dispatched live status collects proof that scene fields were applied.
    @ObservationIgnored var projectedStatusSceneEvidence: Set<SceneObservation>?

    func waitingForForegroundScene(_ observation: SceneObservation) -> Bool {
        foregroundObservationPending || sceneObservationsNeedingRefresh.contains(observation)
    }

    func beginForegroundSceneObservation() {
        foregroundObservationPending = true
        if rooms.worldOccurrence != nil || !rooms.worldActionExits.isEmpty || !rooms.occurrenceTargets.isEmpty {
            sceneObservationsNeedingRefresh.insert(.world)
        }
        if rooms.gardenScopeToken != nil { sceneObservationsNeedingRefresh.insert(.garden) }
        if !rooms.facilityOptions.isEmpty { sceneObservationsNeedingRefresh.insert(.facility) }
        if !rooms.gatheringTargets.isEmpty { sceneObservationsNeedingRefresh.insert(.gathering) }
        if rooms.chaosGateTarget != nil { sceneObservationsNeedingRefresh.insert(.chaosGate) }
        if !traits.currentRunTraits.isEmpty || capabilities["sellTraits"] == true {
            sceneObservationsNeedingRefresh.insert(.traits)
        }
    }
    var pendingBlockingRequests = 0
    @ObservationIgnored var pendingSettings = 0
    @ObservationIgnored var pendingOtherRequests = 0
    let settingPause = TrainerActionPause()
    let idlePause = TrainerActionPause()
    var pendingRepeatableSpawns = 0
    let services: TrainerModuleServices
    private let saveRecovery = TrainerSaveRecoveryState()
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    @ObservationIgnored private let runLogWatcher: any TrainerLifecycleSource
    var backendSession: TrainerBackendSession { services.session }
    private var logSink: TrainerLogSink { services.logSink }
    @ObservationIgnored lazy var api = Hades2API(session: backendSession)
    // Offline controls need Core's command admission, while the Host shows
    // transport activity. A request changing busy, operation or feedback must
    // leave offline controls alone.
    private struct BackendAccess: Equatable {
        let admission: TrainerBackendAdmission
        let isStartFailure: Bool

        init(_ status: TrainerBackendStatus) {
            admission = status.admission
            isStartFailure = status.isStartFailure
        }
    }

    private var backendAccess: BackendAccess
    private(set) var backendStatus: TrainerBackendStatus
    private(set) var busy: Bool
    var requiresTargetRestart: Bool { backendAccess.admission.requiresTargetRestart }
    var backendAvailable: Bool { backendAccess.admission.backendAvailable }
    var backendProtocolVersion: Int? { backendStatus.backendProtocolVersion }
    var backendModuleProtocolVersion: Int? { backendStatus.backendModuleProtocolVersion }
    var protocolCompatible: Bool { backendAccess.admission.protocolCompatible }
    // Busy still describes the transport; a safe follower reserves a place
    // in the same FIFO, not a second request in flight.
    private func canAcceptActionRequest(waitingForObservation: Bool = false) -> Bool {
        !terminationRequestedFromHost && TrainerRequestInteraction.permitsFollowingAction(
            busy: busy, blockingRequests: pendingBlockingRequests,
            active: activeRequestInteraction?.kind, waitingForObservation: waitingForObservation
        )
    }
    var canAcceptRuntimeAction: Bool {
        !backendAccess.admission.requiresTargetRestart && canAcceptActionRequest()
    }
    var hostActionPause: TrainerActionPause? { settingPause }

    // Edits that permit a following FIFO action still reserve idle-only
    // controls (e.g. the material editor). A mixed queue is real busy work.
    func projectRequests() {
        let settingsOnly = pendingSettings > 0 && pendingOtherRequests == 0 && canEditDesired
            && !backendAccess.admission.requiresTargetRestart && !terminationRequestedFromHost
        settingPause.update(settingsOnly: settingsOnly, blocked: !canAcceptRuntimeAction)
        idlePause.update(settingsOnly: settingsOnly, blocked: busy || pendingBlockingRequests > 0)
    }

    enum Availability { case admission, presentation }

    func permitsAction(_ use: Availability, repeatable: Bool = false) -> Bool {
        guard use == .presentation else { return repeatable ? canQueueAnotherSpawn : canAcceptRuntimeAction }
        return !settingPause.visiblyBlocked || (repeatable && canQueueAnotherSpawn)
    }

    func permitsSceneAction(_ use: Availability, observing observation: SceneObservation) -> Bool {
        let waiting = waitingForForegroundScene(observation)
        switch use {
        case .admission:
            return !requiresTargetRestart && canAcceptActionRequest(waitingForObservation: waiting)
        case .presentation:
            return !waiting && permitsAction(use)
        }
    }

    var operation: TrainerTextToken { backendStatus.operation }
    var connectionDetailText: TrainerTextToken { TrainerConnectionStatus.detail(.version, value: version, pid: pid) }
    var connectionStatus: TrainerConnectionStatus {
        Hades2ConnectionPresentation.state(status: status, scene: scene, exiting: exiting, startFailed: backendAccess.isStartFailure)
    }
    var hostActionsEnabled: Bool {
        canAcceptRuntimeAction && !foregroundObservationPending && !exiting && protocolCompatible
    }
    private(set) var runtimeImageRequired = false
    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        guard runtimeImageRequired, !connected, services.targetObservation.isRunning else { return nil }
        return .unavailable(title: TrainerTextToken(key: "host.connectGame"), reason: runtimeImageRequirement)
    }
    var runtimeImageRequirement: TrainerTextToken {
        TrainerTextToken(key: "hades2.status.runtimeImageRequired")
    }
    var canRefreshFromHost: Bool {
        if backendAccess.admission.requiresTargetRestart || status == "restart_required" {
            return !busy && pendingBlockingRequests == 0 && !terminationRequestedFromHost && !exiting && protocolCompatible
        }
        return hostActionsEnabled
    }
    var canAcceptManagementActionsFromHost: Bool { !exiting }
    var canUseLocalManagement: Bool { backendAvailable && protocolCompatible && !exiting }
    var launchActionFromHost: (@MainActor () -> Void)? { { [weak self] in self?.launchGame() } }
    var workbenchSearch = ""

    private enum RecoveryOutcome: String { case unknown, confirmed, unavailable }
    private var recoveryOutcome: RecoveryOutcome?
    var recoveryText: TrainerTextToken? {
        switch recoveryOutcome {
        case .unknown: TrainerTextToken(key: "host.backend.error.targetOutcomeUnknown")
        case .confirmed: TrainerTextToken(key: "hades2.recovery.confirmed")
        case .unavailable: TrainerTextToken(key: "hades2.error.recoveryFailed")
        case nil: nil
        }
    }
    @ObservationIgnored private var recoveryTargetPID: Int?
    var pid: Int?
    var version = ""
    var status = "disconnected"
    var scene = "unknown"
    var capabilities: [String: Bool] = [:]
    var warning = ""
    private(set) var warningArguments: [String: [String]] = [:]
    var runtimeIssue = ""
    let profileSection = Hades2ProfileSection()
    var exiting = false { didSet { projectRequests() } }

    @ObservationIgnored var pendingRunReadySignal = false
    @ObservationIgnored var launchAttachGate = Hades2LaunchAttachGate()
    var canSetFeature: Bool { connected && capabilities["setFeature"] == true && !exiting }
    /// Core admits a desired edit from the command contract: backend,
    /// protocol, target ownership, and target trust only while connected.
    var desiredEditUnavailableReason: TrainerTextToken? {
        backendAccess.admission.issue(for: Hades2Command.setDesired, connected: connected)
    }
    var canEditDesired: Bool { !exiting && desiredEditUnavailableReason == nil }
    var resourceEditUnavailableReason: TrainerTextToken? {
        guard connected else { return nil }
        return backendAccess.admission.issue(for: Hades2Command.setResource, connected: connected)
    }
    var canSetResource: Bool {
        connected && capabilities["setResource"] == true && !exiting && resourceEditUnavailableReason == nil
    }
    // Materials follow the loaded save.
    var canMutateMaterials: Bool { canSetResource && !terminationRequestedFromHost }
    var canUseMaterialEditor: Bool {
        canMutateMaterials && !busy && pendingBlockingRequests == 0
    }
    var presentsMaterialEditor: Bool { canMutateMaterials && !idlePause.visiblyBlocked }
    // Keep a suspended amount draft while ready or during an actual status
    // read, not during a write that can return a new balance.
    var preservesMaterialDraft: Bool {
        canMutateMaterials && (canUseMaterialEditor || materials.activeStatusRequestID != nil)
    }
    // Consecutive drop requests remain individually queued while unrelated
    // modal/lifecycle actions retain the existing single-flight barrier.
    private var canQueueAnotherSpawn: Bool {
        canAcceptRuntimeAction || (
            pendingRepeatableSpawns > 0 && pendingRepeatableSpawns == pendingBlockingRequests
        )
    }
    var ready: Bool { canSetFeature }
    init(services: TrainerModuleServices, lifecycleSource: (any TrainerLifecycleSource)? = nil,
         shortcutDefaults: UserDefaults = .standard) {
        self.services = services
        self.runLogWatcher = lifecycleSource ?? TrainerWorkerLifecycleSource(session: services.session)
        self.notices = Hades2Feedback(center: services.feedback)
        self.management = Hades2Management(defaults: shortcutDefaults)
        self.backendStatus = services.backendStatus
        self.busy = services.backendStatus.busy
        self.backendAccess = BackendAccess(services.backendStatus)
        self.runLogWatcher.onEvent = { [weak self] event in self?.handleRunLogEvent(event) }
        self.runLogWatcher.onAvailability = { [weak self] available in
            guard let self else { return }
            if available == nil {
                self.launchAttachGate.observeRuntimeReset()
                self.pendingRunReadySignal = false
            } else if available == false, self.launchAttachGate.isPending {
                self.launchAttachGate.observeRuntimeReady()
                self.consumeDeferredLaunchAttachIfPossible()
            }
        }
        projectRequests()
        services.backendStatusTransitions
            .sink { [weak self] _, current in
                guard let self else { return }
                self.applyBackendStatus(current)
                if !current.busy {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.consumeDeferredLaunchAttachIfPossible()
                        self.consumeRunLogReadySignalIfPossible()
                    }
                }
            }
            .store(in: &subscriptions)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.installHotkeys()
        }
    }

    func makeSaveEditorModel(snapshotID: String? = nil) -> Hades2SaveEditorModel {
        Hades2SaveEditorModel(session: backendSession, snapshotID: snapshotID, repairState: saveRecovery)
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard !connected, backendAvailable, hostActionsEnabled, !runtimeImageRequired else { return }
        switch reason {
        case .manual:
            launchAttachGate.cancel()
            connect(recoverLostAttach: true)
        case .automatic(let targetJustLaunched):
            connectAutomatically(targetJustLaunched: targetJustLaunched)
        }
    }

    func disconnectFromHost() {
        guard connected, backendAvailable, hostActionsEnabled else { return }
        launchAttachGate.cancel()
        invalidateTextEdits()
        let targetAtRequest = services.targetObservation
        send(.disconnect, title: "host.disconnectGame", onReply: { [weak self] reply in
            // A verified detach still settles for this process after a Lua reset.
            guard let self, self.connected, self.services.targetObservation == targetAtRequest,
                  reply.success, let result = reply.result, result["connected"] as? Bool == false else { return }
            if let detachedPID = result["pid"] as? Int,
               let expectedPID = targetAtRequest.processIdentifier, detachedPID != Int(expectedPID) { return }
            self.applyBackendPayload(result)
        })
    }

    private func connectAutomatically(targetJustLaunched: Bool) {
        if launchAttachGate.deferUntilReady(
            targetJustLaunched: targetJustLaunched,
            canObserveLifecycle: runLogWatcher.canObserveLifecycle != false
        ) {
            runLogWatcher.start()
            status = "waiting"
            scene = "loading"
            // The gate retains native readiness independently of the Backend
            // worker, including events observed before this Host request.
            consumeDeferredLaunchAttachIfPossible()
            return
        }
        connect()
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        management.diagnostics = []
        retireTargetBoundSpeedIntents()
        if connected || pid != nil || recoveryText != nil {
            resetTargetObservation()
            status = observation.isRunning ? "disconnected" : "not_running"
        }
        recoveryOutcome = nil
        recoveryTargetPID = nil
        launchAttachGate.targetLifetimeChanged()
        pendingRunReadySignal = false
        runLogWatcher.targetLifetimeChanged(running: observation.isRunning, pid: observation.processIdentifier)
    }

    func refreshFromHost() {
        if backendAccess.admission.requiresTargetRestart || status == "restart_required" {
            send(.observeStatus, title: "host.refreshStatus", announceSuccess: false)
        } else {
            send(connected ? .status : .scan, title: "host.refreshStatus")
        }
    }

    func targetOwnershipAcquiredFromHost() {
        backendAccess = BackendAccess(services.backendStatus)
        send(.reloadPreferences, title: "host.refreshStatus", announceSuccess: false)
    }

    func hostDidBecomeActive() {
        // The game can consume a one-shot without resetting its Lua runtime.
        guard connected,
              status == "waiting" || rooms.worldOccurrence != nil || !sceneObservationsNeedingRefresh.isEmpty,
              backendAvailable,
              !busy, pendingBlockingRequests == 0, !foregroundObservationPending,
              !exiting, !terminationRequestedFromHost else { return }
        send(.status, title: "hades2.op.probeScene", interaction: .observation, announceSuccess: false)
    }

    private(set) var terminationRequestedFromHost = false { didSet { projectRequests() } }
    @ObservationIgnored private var terminationTargetObservation: TrainerTargetObservation?

    func beginTerminationFromHost() {
        guard !terminationRequestedFromHost else { return }
        terminationRequestedFromHost = true
        terminationTargetObservation = services.targetObservation
        launchAttachGate.cancel()
        runLogWatcher.stop()
    }

    func connect(recoverLostAttach: Bool = false) {
        pendingRunReadySignal = false
        runLogWatcher.start()
        send(.connect(probeRuntime: true, recoverLostAttach: recoverLostAttach),
             title: "host.connectGame",
             completion: { [weak self] _ in
                 guard let self else { return }
                 self.runLogWatcher.start()
                 self.consumeRunLogReadySignalIfPossible()
             })
    }

    func launchGame() {
        services.launchGame { send(.launch, title: "host.launchGame", completion: $0) }
    }
    func prepareDebugging() { send(.prepare, title: "hades2.manage.prepareSigning") }
    func restoreOriginalSignature() { send(.restore, title: "hades2.manage.restoreSigning") }
    var canDisableAll: Bool {
        !exiting && backendAccess.admission.issue(
            for: connected ? Hades2Command.disableAll : .resetDesired, connected: connected
        ) == nil && canAcceptActionRequest()
    }

    func disableAll(completion: ((Bool) -> Void)? = nil) {
        guard canDisableAll else {
            completion?(false)
            return
        }
        if connected {
            sendBarrier(.disableAll, title: "host.disableAll", completion: completion)
        } else {
            sendBarrier(.resetDesired, title: "host.disableAll", announceSuccess: false) { [weak self] success in
                if let self, success {
                    self.notices.noticeToken = self.presentation("hades2.disableAllPending")
                }
                completion?(success)
            }
        }
    }

    func invalidateTextEdits() {
        editGeneration &+= 1
    }

    func backendWillRestart() {
        invalidateTextEdits()
        materials.activeStatusRequestID = nil
        error = ""
        notices.errorToken = nil
        notice = ""
        notices.noticeToken = nil
    }

    func backendDidStart() {
        send(.scan, title: "hades2.op.detectGame")
    }

    func backendDidStop() {
        resetTargetObservation()
        services.feedback.clearNotice()
        settings.retireWorker()
        pendingRunReadySignal = false
        notices.noticeToken = nil
        notices.errorToken = nil
        notices.presentedActionReceipt = nil
        notices.receivedActionResultText = nil
        management.diagnostics = []
        notice = ""
        status = "backend_stopped"
    }

    private func resetTargetObservation() {
        runtimeImageRequired = false
        connected = false
        scene = "unknown"
        capabilities = [:]
        settings.featureSupport = [:]
        values.retireSupport()
        traits.retire()
        rooms.retireTargets()
        sceneObservationsNeedingRefresh.removeAll()
        invalidateTextEdits()
        pid = nil
        // Empty means "not detected yet"; the connection detail resolves that as
        // its own key, so a restart returns to the awaiting-detection state.
        version = ""
        warning = ""
        warningArguments = [:]
        runtimeIssue = ""
        settings.retireIssues()
        materials.display.retireObservation()
        boonCatalog.retireLiveCatalog()
        retireObservedValues()
    }

    // A lost reply invalidates the pre-action values, not the connection
    // or the saved targets. A confirmed result with a lost ACK stays valid.
    private func retireObservedValues() {
        settings.activeFeatures = [:]
        settings.dormantFeatures = [:]
        values.retireObservation()
        materials.resources = []
    }

    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        if reply.command == BackendManagementCommand.diagnostics.rawValue,
           let payload = reply.result,
           let summary = reply.decodeManagementResult(BackendDiagnosticSummary.self) {
            if reply.isForCurrentTarget {
                installDiagnostics(summary.checks.compactMap(TrainerDiagnosticCheck.init(wire:)), report: TrainerDiagnosticReport.extract(from: payload))
            } else { applyStaleBackendPayload(payload) }
            return true
        }
        if reply.command == BackendManagementCommand.loadProfile.rawValue,
           let payload = reply.result, let metadata = reply.decodeManagementResult(BackendProfileLoadMetadata.self) {
            let entries = metadata.profiles?.map {
                TrainerProfileEntry(id: $0.id, name: $0.name, updatedAt: $0.updatedAt,
                    newerSchemaVersion: $0.newerSchemaVersion, newerPayloadVersion: $0.newerPayloadVersion)
            }
            if reply.isForCurrentTarget {
                applyBackendPayload(payload, profileEntries: entries, profileShortcuts: metadata.shortcutPayload(from: payload))
            } else {
                applyStaleBackendPayload(payload, profileEntries: entries, profileShortcuts: metadata.shortcutPayload(from: payload))
            }
            return true
        }
        guard let command = BackendManagementCommand(rawValue: reply.command),
              [.listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile].contains(command),
              let inventory = reply.decodeManagementResult(BackendProfileInventory.self),
              let payload = reply.result else { return false }
        let entries = inventory.profiles.map(TrainerProfileEntry.init(wire:))
        if reply.isForCurrentTarget { applyBackendPayload(payload, profileEntries: entries) }
        else { applyStaleBackendPayload(payload, profileEntries: entries) }
        return true
    }

    func applyStaleBackendPayload(_ payload: [String: Any]) {
        applyStaleBackendPayload(payload, profileEntries: nil)
    }

    private func applyStaleBackendPayload(_ payload: [String: Any], profileEntries: [TrainerProfileEntry]?,
                                          profileShortcuts: [String: Any]? = nil) {
        let patch = Hades2StatePatch(payload, profileEntries: profileEntries, profileShortcuts: profileShortcuts)
        applyDesiredPatch(patch)
        if let receipt = patch.lastAction { presentActionReceipt(receipt) }
        applyManagementPatch(patch)
    }

    private func applyRecoveryPatch(_ value: Any?) {
        guard let recovery = value as? [String: Any] else {
            recoveryOutcome = nil
            recoveryTargetPID = nil
            return
        }
        let recoveryPID = recovery["pid"] as? Int
        let observedPID = services.targetObservation.processIdentifier.map(Int.init) ?? pid
        if let observedPID, let recoveryPID, observedPID != recoveryPID { return }
        recoveryTargetPID = recoveryPID ?? observedPID
        recoveryOutcome = (recovery["outcome"] as? String).flatMap(RecoveryOutcome.init) ?? .unavailable
        if recoveryOutcome == .unknown { retireObservedValues() }
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, profileEntries: nil)
    }

    private func applyBackendPayload(_ payload: [String: Any], profileEntries: [TrainerProfileEntry]?,
                                          profileShortcuts: [String: Any]? = nil) {
        let speedWasAdmitted = admitsHeldSpeedShortcut
        defer { invalidateHeldSpeedShortcuts(ifAdmissionWas: speedWasAdmitted) }
        if let report = TrainerDiagnosticReport.extract(from: payload), let checks = report["checks"] as? [[String: Any]] {
            installDiagnostics(checks.compactMap(TrainerDiagnosticCheck.decode), report: report)
            return
        }
        let generation = (payload["catalogGeneration"] as? String).map(Hades2CatalogGeneration.init)
        let isCatalog = generation != nil && payload["boons"] != nil
        if isCatalog, !boonCatalog.accepts(generation) { return }
        let patch = Hades2StatePatch(payload, profileEntries: profileEntries, profileShortcuts: profileShortcuts)
        // A partial resident update need not repeat connection state. Explicit
        // withdrawal, not the model's previous connection state, rejects echoes.
        let observesRuntime = patch.connected != false && patch.hasCurrentRuntimeObservations != false
        if patch.hasCurrentRuntimeObservations == false { resetTargetObservation() }
        let runtimeDiagnostics = payload["runtimeDiagnostics"] as? [String: Any]
        logSink.updateCurrentSessionRuntimeIdentity(
            gameVersion: patch.version,
            runtimeRevision: runtimeDiagnostics?["revision"] as? String
                ?? (runtimeDiagnostics?["revision"] as? NSNumber)?.stringValue
        )
        let wasConnected = connected
        let oldPID = pid
        let targetChanged = patch.pid.isPresent && oldPID != patch.pid.value

        if patch.connected == false || targetChanged {
            // A sparse report from a replacement process cannot verify an old trait row.
            traits.retire()
        }
        if let value = patch.connected, wasConnected && !value { invalidateTextEdits() }
        if targetChanged { invalidateTextEdits() }
        if let value = patch.connected { connected = value }
        if patch.pid.isPresent { pid = patch.pid.value }
        if patch.connected == false || targetChanged {
            materials.retire()
            rooms.retireTargets()
            sceneObservationsNeedingRefresh.removeAll()
            boonCatalog.retireLiveCatalog()
        } else if !connected {
            boonCatalog.clearGeneration()
        }
        observeCatalogGeneration(generation, isCatalog: isCatalog, reportsGeneration: payload.keys.contains("catalogGeneration"))
        // Recovery belongs to the game lifetime and survives backend stops.
        // Sparse replies preserve it; an explicit null or new PID retires it.
        if let pid, let recoveryTargetPID, pid != recoveryTargetPID {
            recoveryOutcome = nil
            self.recoveryTargetPID = nil
        }
        if payload.keys.contains("recovery") { applyRecoveryPatch(payload["recovery"]) }
        if let value = patch.version {
            if materials.display.observeVersion(value, connected: connected) { materials.resources = [] }
            version = value
        }
        // Disconnect replies may echo decoded rows; those are not current observations.
        if observesRuntime { traits.applyObservation(patch) }
        if let value = patch.status { status = value }
        if let value = patch.runtimeImageRequired { runtimeImageRequired = value }
        if let value = patch.scene { scene = value }
        if let value = patch.capabilities { capabilities = value }
        if let value = patch.featureSupport { settings.featureSupport = value }
        settings.applyIssues(patch)
        applyDesiredPatch(patch)
        if observesRuntime {
            rooms.applyObservation(patch)
            if projectedStatusSceneEvidence != nil, !sceneObservationsNeedingRefresh.isEmpty {
                projectedStatusSceneEvidence = patch.sceneObservationsRefreshed
            }
        }
        if patch.warningArguments.isPresent { warningArguments = patch.warningArguments.value ?? [:] }
        if patch.warningText.isPresent {
            let nextWarning = patch.warningText.value ?? ""
            warning = nextWarning
            notices.presentMigrationWarning(nextWarning)
        }
        if let receipt = patch.lastAction { presentActionReceipt(receipt) }
        boonCatalog.apply(patch, connected: connected)
        if let value = patch.statSupport { values.statSupport = value }
        if let value = patch.statAvailable { values.statAvailable = value }

        applyManagementPatch(patch)

        guard patch.hasCurrentRuntimeObservations != false, recoveryOutcome != .unknown else { return }
        if let value = patch.activeFeatures { settings.activeFeatures = value }
        if let value = patch.dormantFeatures { settings.dormantFeatures = value }
        values.applyObservation(patch)
        materials.apply(patch, connected: connected)
    }

    private func applyDesiredPatch(_ patch: Hades2StatePatch) {
        values.applyDesired(patch)
        settings.applyDesired(patch)
        rooms.applyDesired(patch)
    }

    private func applyBackendStatus(_ status: TrainerBackendStatus) {
        let speedWasAdmitted = admitsHeldSpeedShortcut
        backendStatus = status
        backendAccess = BackendAccess(status)
        busy = status.busy
        invalidateHeldSpeedShortcuts(ifAdmissionWas: speedWasAdmitted)
        projectRequests()
        notices.observe(status)
    }

    func appendLog(_ line: String, source: String = "HOST") {
        logSink.append(line, source: source)
    }

    private func detachForTermination(completion: @escaping () -> Void) {
        guard connected else {
            finishExit(completion: completion)
            return
        }
        sendBarrier(.disconnect, title: "hades2.op.exitDetach", announceSuccess: false) { [weak self] _ in
            guard let self else { completion(); return }
            self.finishExit(completion: completion)
        }
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard !exiting else { completion(); return }
        exiting = true
        runLogWatcher.stop()
        invalidateTextEdits()
        guard backendSession.isRunning else {
            finishExit(completion: completion)
            return
        }

        // Reset durable intent even when the game is disconnected. Native
        // teardown retains the attachment that was observed when quit began.
        let targetAtQuit = terminationTargetObservation ?? services.targetObservation
        let pidAtQuit = pid
        sendBarrier(.resetDesired, title: "hades2.op.exitReset", announceSuccess: false) { [weak self] _ in
            guard let self else { completion(); return }
            guard self.connected, let pidAtQuit, self.pid == pidAtQuit,
                  self.services.targetObservation == targetAtQuit else {
                self.detachForTermination(completion: completion)
                return
            }
            self.sendBarrier(.disableAllOnQuit(attachedPID: pidAtQuit),
                             title: "hades2.op.exitCleanup", announceSuccess: false) { [weak self] _ in
                guard let self else { completion(); return }
                self.detachForTermination(completion: completion)
            }
        }
    }

    private func finishExit(completion: @escaping () -> Void) {
        invalidateTextEdits()
        completion()
    }
}
