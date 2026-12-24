import Foundation
import Observation
import TrainerCore

@Observable
final class DaveTheDiverModel: TrainerHostModel {
    private(set) var connected = false
    private(set) var liveAvailable = false
    let metrics = DaveTheDiverNumericState()
    let features = DaveTheDiverFeatureState()
    let inventory = DaveTheDiverInventoryState()
    let management = DaveTheDiverManagementState()

    // Read-only projections used by command admission and existing model
    // consumers. All mutation of the corresponding state stays in its owner.
    var active: Set<String> { features.active }
    var available: Set<String> { features.available }
    var switches: [String: DaveSwitch] { features.switches }
    var locked: Set<DaveValue> { metrics.locked }
    var readOnly: Set<DaveValue> { metrics.readOnly }
    var desiredSpeed: Double { features.desiredSpeed }
    var acknowledgedRates: [DaveGain: Double] { features.acknowledgedRates }
    var settingsAvailable: Bool { features.settingsAvailable }
    var values: [DaveValue: Double] { metrics.readings }
    var maxWasabi: Double { metrics.maxWasabi }
    var baseRounds: Double { metrics.baseRounds }
    var numericControlsExpanded: Bool {
        get { metrics.expanded }
        set { metrics.expanded = newValue }
    }
    var actions: Set<String> { inventory.actions }
    var itemCounts: [String: [String: Int]] { inventory.counts }
    var itemSearch: String {
        get { inventory.search }
        set { inventory.search = newValue }
    }
    var showShortcuts: Bool {
        get { management.showShortcuts }
        set { management.showShortcuts = newValue }
    }
    var showDiagnostics: Bool {
        get { management.showDiagnostics }
        set { management.showDiagnostics = newValue }
    }
    var diagnosticsBusy: Bool { management.diagnosticsBusy }
    var diagnosticsError: TrainerTextToken? { management.diagnosticsError }
    var sources: [TrainerDiagnosticCheck] { management.sources }

    @ObservationIgnored private var runtimeLog = DaveRuntimeLog()
    private(set) var editGeneration: UInt64 = 0
    @ObservationIgnored private var scene: DaveScene?
    @ObservationIgnored private var sceneProbe: Task<Void, Never>?
    var shortcuts = DaveTheDiverShortcutStore.make()
    var registrationFailure: TrainerHotkeyRegistrationFailure?
    @ObservationIgnored lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.registrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }
    private(set) var restartRequired = false
    private var directState = "absent"
    private var targetIssue: TrainerTextToken?
    @ObservationIgnored private var terminationTarget: TrainerTargetObservation?

    var confirmSetup: DaveTheDiverCommand? {
        get { management.confirmSetup }
        set { management.confirmSetup = newValue }
    }
    private(set) var preparation = "missing"
    private var canLaunch = false
    private var launching: Bool { services.launch.isPending }
    @ObservationIgnored private var startupProbe: Task<Void, Never>?

    var connectionMode: TrainerHostConnectionMode {
        if liveAvailable { return .attachable }
        return !gameRunning && canLaunch ? .launchOwned : .offlineOnly
    }

    var launchActionFromHost: (@MainActor () -> Void)? {
        guard !gameRunning, canLaunch else { return nil }
        return launchGame
    }

    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        guard gameRunning, !liveAvailable else { return nil }
        return .unavailable(title: .init(key: "host.connectGame"), reason: connectionDetailText)
    }
    private(set) var gameRunning: Bool
    var connectionStatus: TrainerConnectionStatus { gameRunning ? .running : .notRunning }
    var connectionDetailText: TrainerTextToken {
        if admission.requiresTargetRestart { return .init(key: "host.backend.admission.targetRestartRequired") }
        if restartRequired { return .init(key: "host.status.restartRequired") }
        if connected { return .init(key: "host.connected") }
        if liveAvailable { return .init(key: "daveTheDiver.status.ready") }
        if let targetIssue { return targetIssue }
        if !gameRunning {
            switch preparation {
            case "stock", "prepared": return .init(key: "daveTheDiver.status.launchable")
            case "conflict", "repair": return .init(key: "daveTheDiver.status.conflict")
            case "newer": return .init(key: "daveTheDiver.status.newerBackupRecord")
            default: break
            }
        }
        if gameRunning {
            switch directState {
            case "unsupported": return .init(key: "daveTheDiver.status.unsupported")
            case "incompatible": return .init(key: "daveTheDiver.status.incompatible")
            case "verified":
                return .init(key: preparation == "prepared" ? "daveTheDiver.status.verified" : "daveTheDiver.status.noSession")
            default: break
            }
        }
        return .init(key: gameRunning ? "daveTheDiver.status.missing" : "daveTheDiver.status.offline")
    }
    var searchQuery = ""
    @ObservationIgnored private(set) var backendStatus: TrainerBackendStatus
    private(set) var admission: TrainerBackendAdmission
    private var barrier = false
    private let actionPause = TrainerActionPause()
    var hostActionPause: TrainerActionPause? { actionPause }

    let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    @ObservationIgnored private var refreshing: (id: UUID, target: TrainerTargetObservation)?

    init(services: TrainerModuleServices) {
        self.services = services
        gameRunning = services.targetObservation.isRunning
        backendStatus = services.backendStatus
        admission = services.backendStatus.admission
        installShortcuts()
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            let speedWasAvailable = valueReason(.gameSpeed) == nil
            backendStatus = current
            if admission != current.admission { admission = current.admission }
            let blocked = current.blocksFollowingAction
            actionPause.update(settingsOnly: current.busy && !blocked, blocked: blocked)
            if barrier != blocked { barrier = blocked }
            if speedWasAvailable && valueReason(.gameSpeed) != nil { hotkeys.invalidateHeldPresses() }
            // Core owns restore replies. Refresh only after the receipt has settled,
            // without sending from inside the session's status notification.
            let restored = previous.busy && !current.busy && previous.operation.key == "host.save.operation.restore"
            if current.backendAvailable && (!previous.backendAvailable || restored) {
                Task { @MainActor [weak self] in
                    guard let self, backendStatus.backendAvailable, backendStatus.protocolCompatible,
                          !restored || backendStatus.error.isEmpty else { return }
                    refreshFromHost()
                }
            }
        }
    }

    isolated deinit {
        sceneProbe?.cancel()
        startupProbe?.cancel()
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    private func clearLive() {
        stopSceneProbe()
        connected = false
        liveAvailable = false
        directState = "absent"
        targetIssue = nil
        features.retireObservation()
        metrics.retireObservation()
        inventory.retireObservation()
        runtimeLog = DaveRuntimeLog()
        scene = nil
        editGeneration &+= 1
    }

    func setupReason(_ command: DaveTheDiverCommand) -> TrainerTextToken? {
        if let issue = unavailableReason(command) { return issue }
        if gameRunning || launching { return .init(key: "daveTheDiver.status.quitFirst") }
        if preparation == "newer" { return .init(key: "host.preparation.error.newerRecord") }
        if preparation == "repair" || preparation == (command == .prepare ? "stock" : "prepared") { return nil }
        return connectionDetailText
    }

    func changeSetup(_ command: DaveTheDiverCommand) {
        guard command == .prepare || command == .restore, setupReason(command) == nil else { return }
        let key = command == .prepare ? "daveTheDiver.manage.prepare" : "daveTheDiver.manage.restore"
        services.refreshTargetPresence()
        guard setupReason(command) == nil else { return }
        services.session.send(command, connected: false, operation: key, announceSuccess: true)
    }

    private func launchGame() {
        guard !gameRunning, canLaunch, unavailableReason(.launch) == nil else { return }
        services.launchGame { completion in
            services.session.send(DaveTheDiverCommand.launch, connected: false, operation: "host.launchGame",
                                  announceSuccess: false, completion: completion)
        }
    }

    // Steam can announce the process before Unity loads its plug-ins.
    // This initial discovery window is separate from connected scene reads.
    private func observeStartup() {
        guard startupProbe == nil else { return }
        let target = services.targetObservation
        startupProbe = Task { @MainActor [weak self] in
            for _ in 0..<65 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, services.targetObservation == target, directState == "verified",
                      terminationTarget == nil, !liveAvailable else { return }
                if canRefreshFromHost { refreshFromHost() }
            }
        }
    }

    // The game stays foreground during travel. Use the existing request
    // queue for read-only snapshots, briefly speeding up after a transition.
    // A slow response or a user action never builds up a backlog of polls.
    private func observeScenes(changed: Bool) {
        guard connected, !restartRequired, !admission.requiresTargetRestart, terminationTarget == nil else {
            stopSceneProbe()
            return
        }
        guard changed || sceneProbe == nil else { return }
        stopSceneProbe()
        let target = services.targetObservation
        let quickUntil = ContinuousClock.now.advanced(by: .seconds(5))
        sceneProbe = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval: Duration = ContinuousClock.now < quickUntil ? .milliseconds(400) : .milliseconds(1500)
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self, target == services.targetObservation,
                      connected, gameRunning, terminationTarget == nil else { return }
                guard !backendStatus.busy, backendStatus.error.isEmpty, refreshing == nil,
                      !restartRequired, !admission.requiresTargetRestart, admission.targetOwnershipIssue == nil,
                      unavailableReason(.observeScene) == nil else { continue }
                services.session.send(
                    DaveTheDiverCommand.observeScene, connected: true, operation: "host.refreshStatus", interaction: .observation,
                    coalesceKey: DaveTheDiverCommand.observeScene.rawValue, announceSuccess: false)
            }
        }
    }

    private func stopSceneProbe() {
        sceneProbe?.cancel()
        sceneProbe = nil
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard gameRunning, liveAvailable, !connected, unavailableReason(.connect) == nil else { return }
        send(.connect, operation: "host.connectGame")
    }

    func disconnectFromHost() {
        guard connected, unavailableReason(.disconnect) == nil else { return }
        stopSceneProbe()
        send(.disconnect, operation: "host.disconnectGame")
    }

    func beginTerminationFromHost() {
        terminationTarget = services.targetObservation
        stopSceneProbe()
        stopWaiting()
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard services.session.isRunning else { completion(); return }
        // Clear the trainer's preferences even when there is no game or the
        // old session can no longer accept writes. Never touch a new target.
        let target = terminationTarget ?? services.targetObservation
        services.session.send(
            DaveTheDiverCommand.resetDesired, connected: false, operation: "host.disableAll",
            announceSuccess: false, requiresCurrentTargetObservationForDispatch: false,
            completion: { [weak self] _ in
                guard let self, connected, target == services.targetObservation,
                      unavailableReason(.disconnect) == nil else { completion(); return }
                send(.disconnect, operation: "host.disconnectGame", completion: { _ in completion() })
            })
    }

    private func stopWaiting() {
        startupProbe?.cancel()
        startupProbe = nil
    }

    func backendDidStop() {
        stopWaiting()
        refreshing = nil
        management.setChecks([])
        canLaunch = false
        features.discardPending()
        clearLive()
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        stopWaiting()
        confirmSetup = nil
        preparation = "missing"
        canLaunch = false
        clearLive()
        restartRequired = false
        gameRunning = observation.isRunning
        // The Host rotates the request observation after this callback.
        Task { @MainActor [weak self] in
            guard let self, observation == services.targetObservation,
                  backendStatus.backendAvailable, terminationTarget == nil else { return }
            refreshFromHost()
        }
    }

    func hostDidBecomeActive() {
        guard gameRunning, hostActionsEnabled, terminationTarget == nil else { return }
        refreshFromHost()
    }

    var hostActionsEnabled: Bool {
        if launching { return false }
        if connectionMode == .launchOwned {
            return unavailableReason(.launch) == nil
        }
        return unavailableReason(liveAvailable ? (connected ? .disconnect : .connect) : .status) == nil
    }

    var canRefreshFromHost: Bool { unavailableReason(.status) == nil }

    func featureReason(_ id: String) -> TrainerTextToken? {
        if !settingsAvailable { return .init(key: "daveTheDiver.status.settings") }
        return unavailableReason(.setFeature)
    }

    var lockReason: TrainerTextToken? {
        settingsAvailable ? unavailableReason(.setLock) : .init(key: "daveTheDiver.status.settings")
    }

    var disableAllReason: TrainerTextToken? { unavailableReason(.disableAll) }

    func toggleLock(_ key: DaveValue) {
        guard connected, let scene, scene.ready, valueReason(key) == nil, lockReason == nil else { return }
        send(.setLock, operation: key.definition.label.rawKey,
             params: ["field": key.rawValue, "locked": !locked.contains(key), "generation": scene.generation])
    }

    func disableAll() { disableAll(completion: nil) }

    func disableAll(completion: ((Bool) -> Void)?) {
        guard disableAllReason == nil else { completion?(false); return }
        send(.disableAll, operation: "host.disableAll", completion: completion)
    }

    /// Repeat only after the Worker confirms this exact target. A local
    /// pending value can include later taps, so it cannot serve as a receipt.
    func setSpeed(_ value: Double, receipt: ((Double?) -> Void)? = nil) {
        guard valueReason(.gameSpeed) == nil, bounds(.gameSpeed).contains(value),
              Float(desiredSpeed) != Float(value) else {
            receipt?(nil)
            return
        }
        let id = features.enqueueSpeed(value)
        let generation = editGeneration
        var confirmed: Double?
        send(.setGameSpeed, operation: DaveValue.gameSpeed.definition.label.rawKey, params: ["value": value],
             reply: { [weak self] reply in
                 guard let self, reply.success, services.session.acceptsCurrentReply(reply),
                       let target = DaveWorkbenchPercent.gameSpeed.receiptFactor(reply.result?["desiredSpeed"]),
                       Float(target) == Float(value) else { return }
                 confirmed = target
             }, completion: { [weak self] success in
                 if let self { features.settleSpeed(id) }
                 receipt?(success && self?.editGeneration == generation ? confirmed : nil)
             })
    }

    func setValue(_ key: DaveValue, _ value: Double) {
        guard valueReason(key) == nil, bounds(key).contains(value),
              !key.usesIntegers || Int(exactly: value) != nil else { return }
        if key == .gameSpeed {
            setSpeed(value)
        } else if let scene, scene.ready, let observed = values[key], Float(observed) != Float(value) {
            send(.setValue, operation: key.definition.label.rawKey,
                 params: ["field": key.rawValue, "value": value, "generation": scene.generation])
        }
    }

    func toggle(_ feature: TrainerCheatDefinition, completion: ((Bool) -> Void)? = nil) {
        guard feature.kind == .toggle, let control = switches[feature.id], featureReason(feature.id) == nil else { return }
        let next = !control.enabled
        let id = control.enqueue(next)
        send(.setFeature, operation: feature.label.rawKey, params: ["feature": feature.id, "enabled": next], completion: { success in
            control.settle(id)
            completion?(success)
        })
    }

    func rate(_ gain: DaveGain) -> Double {
        features.rate(gain)
    }

    func setRate(_ gain: DaveGain, _ value: Double) {
        guard featureReason(gain.rawValue) == nil, Float(rate(gain)) != Float(value) else { return }
        let id = features.enqueueRate(gain, value)
        send(.setMultiplier, operation: gain.rate.label.rawKey,
             params: ["feature": gain.rawValue, "value": value], completion: { [weak self] _ in
            guard let self else { return }
            features.settleRate(gain, id: id)
        })
    }

    func setItem(_ item: DaveItem, count: Int) {
        guard itemReason(item) == nil, let itemScene = inventory.itemScene, DaveItem.counts.contains(count),
              count != itemCount(item) else { return }
        send(.setItemCount, operation: "daveTheDiver.metric.ownedItems",
             params: ["store": item.store, "item": item.itemID, "count": count, "generation": itemScene])
    }

    func run(_ action: TrainerCheatDefinition) {
        guard let command = DaveTheDiverCommand(rawValue: action.action.command), actionReason(action) == nil else { return }
        send(command, operation: action.label.rawKey, reply: { [weak self] reply in
            guard let changed = reply.result?["changed"] as? Int else { return }
            self?.services.feedback.present(action.label.rawKey + ".result", arguments: [String(changed)],
                                            tone: changed > 0 ? .success : .information)
        })
    }

    // Read after a connection, a scene change, a return to the trainer or a
    // manual refresh. Item counts are never polled.
    private func readItems() {
        guard connected, inventory.stale, !inventory.reading, terminationTarget == nil,
              unavailableReason(.observeItems) == nil else { return }
        inventory.beginRead()
        let generation = scene?.generation
        services.session.send(
            DaveTheDiverCommand.observeItems, connected: true, operation: "host.refreshStatus", interaction: .observation,
            coalesceKey: DaveTheDiverCommand.observeItems.rawValue, announceSuccess: false,
            reply: { [weak self] reply in
                guard let self, reply.success else { return }
                // A loading game may not start the read. Ask again after the
                // next scene read, whether or not the game answers that one.
                inventory.acknowledgeRead(hasItems: reply.result?["items"] != nil, generation: generation)
            }, completion: { [weak self] success in
                guard let self else { return }
                inventory.finishRead()
                if success { return }
                // Read the status once. Only a new connection, a new scene or
                // the player may ask for the items again.
                refreshFromHost()
                inventory.suppressRetry()
            })
    }

    private func send(_ command: DaveTheDiverCommand, operation: String, params: [String: Any] = [:],
                      reply: ((BackendReply) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        let observation = services.targetObservation
        let interaction: TrainerRequestInteraction = switch command {
        case .setFeature, .setMultiplier, .setGameSpeed, .setValue, .setLock, .setItemCount: .queuedEdit
        default: .barrier
        }
        services.session.send(command, connected: connected, params: params, operation: operation, interaction: interaction,
                              announceSuccess: false, reply: reply, completion: { [weak self] success in
            defer { completion?(success) }
            guard let self, observation == services.targetObservation else { return }
            if ![.connect, .disconnect].contains(command) {
                let field = (params["field"] as? String).flatMap(DaveValue.init(rawValue:))?.rawValue
                let feature = (params["feature"] as? String).flatMap(DaveShortcut.init(rawValue:))?.rawValue
                let id = field ?? feature ?? command.rawValue
                let outcome = success ? "acknowledged" : "failed"
                let flag = (params["enabled"] ?? params["locked"]) as? Bool
                let mode = flag.map { " enabled=\($0)" } ?? ""
                services.logSink.append("DaveControl action=\(command.rawValue) id=\(id)\(mode) result=\(outcome)")
            }
            guard !success else { return }
            if backendStatus.errorCode == "not_ready" || backendStatus.errorCode == "settings_unavailable" {
                refreshFromHost()
            } else if command == .connect || command == .disconnect || backendStatus.requiresTargetRestart ||
                      backendStatus.errorCode == "outcome_unknown" {
                clearLive()
            }
        })
    }

    func unavailableReason(_ command: DaveTheDiverCommand) -> TrainerTextToken? {
        if let issue = admission.issue(for: command, connected: connected) { return issue }
        if restartRequired && command.requiresTrustedTarget(connected: connected) {
            return TrainerTextToken(key: "host.status.restartRequired")
        }
        return barrier ? TrainerTextToken(key: "daveTheDiver.action.busy") : nil
    }

    func refreshFromHost() {
        // Startup, activation and process discovery may arrive in one turn.
        // A replacement launch still needs its own observation.
        let target = services.targetObservation
        guard refreshing?.target != target else { return }
        let id = UUID()
        refreshing = (id, target)
        inventory.markStale()
        services.session.send(
            DaveTheDiverCommand.status, connected: connected, operation: "host.refreshStatus", interaction: .observation,
            coalesceKey: DaveTheDiverCommand.status.rawValue, announceSuccess: false,
            completion: { [weak self] success in
                guard let self, refreshing?.id == id else { return }
                refreshing = nil
                guard services.targetObservation == target else { return }
                if !success { management.setChecks([]) }
            }
        )
    }

    func openDiagnostics() {
        guard unavailableReason(.diagnostics) == nil else { return }
        showDiagnostics = true
        runDiagnostics()
    }

    func runDiagnostics() { requestDiagnostics(export: false, saveHandler: nil) }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        requestDiagnostics(export: true, saveHandler: saveHandler)
    }

    private func requestDiagnostics(export: Bool, saveHandler: TrainerDiagnosticsService.ExportSaveHandler?) {
        guard !diagnosticsBusy, unavailableReason(.diagnostics) == nil else { return }
        management.beginDiagnostics()
        let target = services.targetObservation
        services.session.send(
            DaveTheDiverCommand.diagnostics, connected: connected,
            operation: export ? "host.diagnostics.export" : "host.diagnostics.title",
            announceSuccess: false, reply: { [weak self] reply in
                guard export, let self else { return }
                self.services.exportDiagnosticReply(reply, saveHandler: saveHandler)
            }, completion: { [weak self] success in
                guard let self else { return }
                let error: TrainerTextToken? = if target != services.targetObservation {
                    .init(key: "host.diagnostics.targetChanged")
                } else if !success, !backendStatus.error.isEmpty {
                    backendStatus.errorText
                } else { nil }
                management.finishDiagnostics(error: error)
            }
        )
    }

    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        guard reply.command == BackendManagementCommand.diagnostics.rawValue, reply.isForCurrentTarget,
              let payload = reply.result,
              let decoded = reply.decodeManagementResult(BackendDiagnosticSummary.Nested.self) else { return false }
        applyBackendPayload(payload, diagnosticSummary: decoded.diagnostics)
        return true
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyBackendPayload(payload, diagnosticSummary: nil)
    }

    private func applyBackendPayload(_ payload: [String: Any], diagnosticSummary: BackendDiagnosticSummary?) {
        if let pid = payload["pid"] as? Int, pid != services.targetObservation.processIdentifier.map(Int.init) { return }
        features.applyDesired(payload)
        inventory.applyCounts(payload)
        if let present = payload["liveAvailable"] as? Bool,
           let attached = payload["connected"] as? Bool {
            if present || payload["pid"] != nil {
                guard gameRunning, let pid = payload["pid"] as? Int,
                      let observed = services.targetObservation.processIdentifier,
                      pid == Int(observed) else { return }
            }
            let restart = payload["liveRestartRequired"] as? Bool == true
            let state = payload["directState"] as? String ?? "absent"
            let launchable = !gameRunning && payload["canLaunch"] as? Bool == true
            if restartRequired != restart { restartRequired = restart }
            if directState != state { directState = state }
            let target = (payload["targetIssue"] as? [String: Any]).flatMap { issue in
                (issue["key"] as? String).map { TrainerTextToken(key: $0, arguments: issue["arguments"] as? [String] ?? []) }
            }
            if targetIssue != target { targetIssue = target }
            if let setup = payload["preparation"] as? String, preparation != setup { preparation = setup }
            if canLaunch != launchable { canLaunch = launchable }
            if liveAvailable != present { liveAvailable = present }
            if !present && gameRunning && directState == "verified" && preparation == "prepared" { observeStartup() }
            if present && startupProbe != nil { stopWaiting() }
            if connected != (present && attached) { connected = present && attached }
            let nextScene = connected ? DaveScene(payload) : nil
            let changed = scene != nextScene
            if changed {
                scene = nextScene
                editGeneration &+= 1
            }
            let ready = nextScene?.ready == true
            let controlsChanged = features.applyObservation(payload, connected: connected, ready: ready)
            if inventory.applyObservation(payload, connected: connected, sceneChanged: changed) {
                Task { @MainActor [weak self] in self?.readItems() }
            }
            if let line = runtimeLog.observation(payload) {
                services.logSink.updateCurrentSessionRuntimeIdentity(
                    gameVersion: nil, runtimeRevision: (payload["runtimeRevision"] as? Int).map(String.init))
                services.logSink.append(line, source: "RUNTIME")
            }
            metrics.applyObservation(payload, ready: ready)
            observeScenes(changed: changed || controlsChanged)
        }
        features.observeSwitches(payload)
        let diagnostics = payload["diagnostics"] as? [String: Any]
        if let diagnosticSummary, payload["saveSources"] == nil {
            management.setChecks(diagnosticSummary.checks.compactMap(TrainerDiagnosticCheck.init(wire:)))
        } else if let rows = (payload["saveSources"] ?? diagnostics?["checks"]) as? [[String: Any]] {
            management.setChecks(rows.compactMap(TrainerDiagnosticCheck.decode))
        }
    }
}
