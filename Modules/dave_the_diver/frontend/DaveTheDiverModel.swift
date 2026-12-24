import Foundation
import Observation
import TrainerCore

@Observable
final class DaveTheDiverModel: TrainerHostModel {
    private(set) var connected = false
    private(set) var liveAvailable = false
    private(set) var active: Set<String> = []
    private(set) var available: Set<String> = []
    let switches = Dictionary(uniqueKeysWithValues: DaveTheDiverCheats.toggles.map { ($0.id, DaveSwitch()) })
    private(set) var locked: Set<DaveValue> = []
    private(set) var readOnly: Set<DaveValue> = []
    private var acknowledgedSpeed: Double = 1
    private var pendingSpeed: TrainerDesiredIntents<Double>?
    var desiredSpeed: Double { pendingSpeed?.visible ?? acknowledgedSpeed }
    private(set) var acknowledgedRates: [DaveGain: Double] = [:]
    private var pendingRates: [DaveGain: TrainerDesiredIntents<Double>] = [:]
    private(set) var settingsAvailable = true
    @ObservationIgnored private var runtimeLog = DaveRuntimeLog()
    var numericControlsExpanded = false
    private(set) var values: [DaveValue: Double] = [:]
    private(set) var maxWasabi = 0.0
    private(set) var baseRounds: Double = 0
    private(set) var editGeneration: UInt64 = 0
    @ObservationIgnored private var scene: DaveScene?
    @ObservationIgnored private var sceneProbe: Task<Void, Never>?
    /// What the loaded save accepts now, and the owned items of each store. A
    /// store that the game has not loaded is absent, which differs from empty.
    private(set) var actions: Set<String> = []
    private(set) var itemCounts: [String: [String: Int]] = [:]
    /// The scene the counts were read in. An edit names it, so the worker can
    /// refuse a count that belongs to an earlier save.
    @ObservationIgnored private var itemScene: UInt32?
    @ObservationIgnored private var itemsStale = true
    @ObservationIgnored private var readingItems = false
    var itemSearch = ""
    var showShortcuts = false
    var showDiagnostics = false
    private(set) var diagnosticsBusy = false
    private(set) var diagnosticsError: TrainerTextToken?
    var shortcuts = DaveTheDiverShortcutStore.make()
    var registrationFailure: TrainerHotkeyRegistrationFailure?
    @ObservationIgnored lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.registrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }
    private var restartRequired = false
    private var directState = "absent"
    @ObservationIgnored private var terminationTarget: TrainerTargetObservation?

    var confirmSetup: DaveTheDiverCommand?
    private var preparation = "missing"
    private var canLaunch = false
    private var launching = false
    @ObservationIgnored private var launchTimeout: Task<Void, Never>?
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
        if launching { return .action(title: .init(key: "daveTheDiver.status.launching"), enabled: false) }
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
    private(set) var sources: [TrainerDiagnosticCheck] = []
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
        launchTimeout?.cancel()
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    private func clearLive() {
        stopSceneProbe()
        connected = false
        liveAvailable = false
        directState = "absent"
        available = []
        active = []
        values.removeAll()
        locked = []
        readOnly = []
        for control in switches.values { control.observe(desired: nil, available: false, active: false) }
        runtimeLog = DaveRuntimeLog()
        maxWasabi = 0
        baseRounds = 0
        scene = nil
        actions = []
        itemCounts = [:]
        itemScene = nil
        itemsStale = true
        editGeneration &+= 1
    }

    func setupReason(_ command: DaveTheDiverCommand) -> TrainerTextToken? {
        if let issue = unavailableReason(command) { return issue }
        if gameRunning || launching { return .init(key: "daveTheDiver.status.quitFirst") }
        if preparation == "newer" { return .init(key: "daveTheDiver.error.newerBackupRecord") }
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
        guard !gameRunning, !launching, canLaunch, unavailableReason(.launch) == nil else { return }
        launching = true
        services.session.send(DaveTheDiverCommand.launch, connected: false, operation: "host.launchGame",
                              announceSuccess: false, completion: { [weak self] success in
            guard let self, launching else { return }
            guard success && !gameRunning else { launching = false; return }
            launchTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.launching = false
                self?.services.refreshTargetPresence()
            }
        })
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
        launchTimeout?.cancel()
        launchTimeout = nil
        launching = false
    }

    func backendDidStop() {
        stopWaiting()
        refreshing = nil
        sources = []
        canLaunch = false
        pendingSpeed = nil
        pendingRates = [:]
        for control in switches.values { control.discardPending() }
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

    var disableAllReason: TrainerTextToken? { unavailableReason(.disableAll) }

    func toggleLock(_ key: DaveValue) {
        guard connected, let scene, scene.ready, valueReason(key) == nil, unavailableReason(.setLock) == nil else { return }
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
        let id = TrainerDesiredIntents.enqueue(value, in: &pendingSpeed, acknowledged: acknowledgedSpeed)
        let generation = editGeneration
        var confirmed: Double?
        send(.setGameSpeed, operation: DaveValue.gameSpeed.definition.label.rawKey, params: ["value": value],
             reply: { [weak self] reply in
                 guard let self, reply.success, services.session.acceptsCurrentReply(reply),
                       let target = DaveWorkbenchPercent.gameSpeed.receiptFactor(reply.result?["desiredSpeed"]),
                       Float(target) == Float(value) else { return }
                 confirmed = target
             }, completion: { [weak self] success in
                 if let self { TrainerDesiredIntents.settle(id, in: &pendingSpeed) }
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
        pendingRates[gain]?.visible ?? acknowledgedRates[gain] ?? 2
    }

    func setRate(_ gain: DaveGain, _ value: Double) {
        guard featureReason(gain.rawValue) == nil, Float(rate(gain)) != Float(value) else { return }
        let id = TrainerDesiredIntents.enqueue(value, in: &pendingRates[gain], acknowledged: rate(gain))
        send(.setMultiplier, operation: gain.rate.label.rawKey,
             params: ["feature": gain.rawValue, "value": value], completion: { [weak self] _ in
            guard let self else { return }
            TrainerDesiredIntents.settle(id, in: &pendingRates[gain])
        })
    }

    func setItem(_ item: DaveItem, count: Int) {
        guard itemReason(item) == nil, let itemScene, DaveItem.counts.contains(count),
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
        guard connected, itemsStale, !readingItems, terminationTarget == nil,
              unavailableReason(.observeItems) == nil else { return }
        itemsStale = false
        readingItems = true
        let generation = scene?.generation
        services.session.send(
            DaveTheDiverCommand.observeItems, connected: true, operation: "host.refreshStatus", interaction: .observation,
            coalesceKey: DaveTheDiverCommand.observeItems.rawValue, announceSuccess: false,
            reply: { [weak self] reply in
                guard let self, reply.success else { return }
                // A loading game may not start the read. Ask again after the
                // next scene read, whether or not the game answers that one.
                if reply.result?["items"] != nil { itemScene = generation } else { itemsStale = true }
            }, completion: { [weak self] success in
                guard let self else { return }
                readingItems = false
                if success { return }
                // Read the status once. Only a new connection, a new scene or
                // the player may ask for the items again.
                refreshFromHost()
                itemsStale = false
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

    var hostCurrentIssues: [TrainerCurrentIssue] {
        // A Worker can require restart for a known receipt or incompatible
        // session too. Only the Core fence asserts an earlier unknown result.
        guard restartRequired, !admission.requiresTargetRestart else { return [] }
        return [.init(id: "worker-restart", text: .init(key: "host.status.restartRequired"))]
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
        itemsStale = true
        services.session.send(
            DaveTheDiverCommand.status, connected: connected, operation: "host.refreshStatus", interaction: .observation,
            coalesceKey: DaveTheDiverCommand.status.rawValue, announceSuccess: false,
            completion: { [weak self] success in
                guard let self, refreshing?.id == id else { return }
                refreshing = nil
                guard services.targetObservation == target else { return }
                if !success { sources = [] }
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
        diagnosticsBusy = true
        diagnosticsError = nil
        let target = services.targetObservation
        services.session.send(
            DaveTheDiverCommand.diagnostics, connected: connected,
            operation: export ? "host.diagnostics.export" : "host.diagnostics.title",
            announceSuccess: false, reply: { [weak self] reply in
                guard export, let self else { return }
                services.exportDiagnosticReply(reply, report: { payload in
                    guard var report = payload["diagnostics"] as? [String: Any] else { return nil }
                    report["gameRunning"] = self.gameRunning
                    report["connected"] = self.connected
                    report["liveControlsAvailable"] = self.connected && self.connectionMode != .offlineOnly
                    return report
                }, saveHandler: saveHandler)
            }, completion: { [weak self] success in
                guard let self else { return }
                diagnosticsBusy = false
                if target != services.targetObservation {
                    diagnosticsError = .init(key: "host.diagnostics.targetChanged")
                } else if !success, !backendStatus.error.isEmpty {
                    diagnosticsError = backendStatus.errorText
                }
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
        let desired = (payload["desired"] as? [String]).map(Set.init)
        if let enabled = payload["settingsAvailable"] as? Bool, settingsAvailable != enabled { settingsAvailable = enabled }
        if let raw = payload["desiredSpeed"] as? NSNumber, let rate = DaveWorkbenchPercent.reading(raw),
           bounds(.gameSpeed).contains(rate), rate != acknowledgedSpeed {
            acknowledgedSpeed = rate
            pendingSpeed?.acknowledged = rate
        }
        for (name, raw) in payload["desiredRates"] as? [String: NSNumber] ?? [:] {
            guard let gain = DaveGain(rawValue: name), let rate = DaveWorkbenchPercent.reading(raw),
                  rate != acknowledgedRates[gain] else { continue }
            acknowledgedRates[gain] = rate
            pendingRates[gain]?.acknowledged = rate
        }
        if let items = payload["items"] as? [String: [String: Int]], itemCounts != items { itemCounts = items }
        if let update = payload["itemUpdate"] as? [String: Any], let store = update["store"] as? String,
           let item = update["item"] as? Int, let count = update["count"] as? Int {
            itemCounts[store]?[String(item)] = count
        }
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
            if let setup = payload["preparation"] as? String, preparation != setup { preparation = setup }
            if canLaunch != launchable { canLaunch = launchable }
            if liveAvailable != present { liveAvailable = present }
            if !present && gameRunning && directState == "verified" && preparation == "prepared" { observeStartup() }
            if present && (launching || startupProbe != nil || launchTimeout != nil) { stopWaiting() }
            if connected != (present && attached) { connected = present && attached }
            let nextScene = connected ? DaveScene(payload) : nil
            let changed = scene != nextScene
            if changed {
                scene = nextScene
                editGeneration &+= 1
            }
            let ready = nextScene?.ready == true
            let reported = connected ? Set(payload["available"] as? [String] ?? []) : []
            let capabilities = ready ? reported : reported.intersection(DaveTheDiverCheats.everywhere)
            let running = Set(payload["active"] as? [String] ?? []).intersection(capabilities)
            let controlsChanged = capabilities != available || running != active
            if capabilities != available { available = capabilities }
            if running != active { active = running }
            let work = connected ? Set(payload["actions"] as? [String] ?? []) : []
            if actions != work { actions = work }
            if changed || !work.contains("storage") { itemsStale = true }
            if !work.contains("storage") {
                if !itemCounts.isEmpty { itemCounts = [:] }
            } else if itemsStale {
                Task { @MainActor [weak self] in self?.readItems() }
            }
            if let line = runtimeLog.observation(payload) {
                services.logSink.updateCurrentSessionRuntimeIdentity(
                    gameVersion: nil, runtimeRevision: (payload["runtimeRevision"] as? Int).map(String.init))
                services.logSink.append(line, source: "RUNTIME")
            }
            let wasabi = ready ? (payload["maxWasabi"] as? NSNumber)?.doubleValue ?? 0 : 0
            let rounds = ready ? (payload["baseRounds"] as? NSNumber)?.doubleValue ?? 0 : 0
            if maxWasabi != wasabi { maxWasabi = wasabi }
            if baseRounds != rounds { baseRounds = rounds }
            var next = [DaveValue: Double]()
            if ready, let readings = payload["values"] as? [String: NSNumber] {
                for (name, raw) in readings {
                    guard let key = DaveValue(rawValue: name), raw.doubleValue.isFinite else { continue }
                    next[key] = key.usesIntegers ? raw.doubleValue : DaveWorkbenchPercent.reading(raw)
                }
            }
            if values != next { values = next }
            func fields(_ key: String) -> Set<DaveValue> {
                Set((payload[key] as? [String] ?? []).compactMap(DaveValue.init(rawValue:))).intersection(next.keys)
            }
            let protected = fields("readOnly")
            let locks = fields("locks").subtracting(protected)
            if locked != locks { locked = locks }
            if readOnly != protected { readOnly = protected }
            observeScenes(changed: changed || controlsChanged)
        }
        if desired != nil || payload["connected"] != nil {
            for (id, control) in switches {
                control.observe(desired: desired?.contains(id), available: available.contains(id), active: active.contains(id))
            }
        }
        let diagnostics = payload["diagnostics"] as? [String: Any]
        if let diagnosticSummary, payload["saveSources"] == nil {
            sources = diagnosticSummary.checks.compactMap(TrainerDiagnosticCheck.init(wire:))
        } else if let rows = (payload["saveSources"] ?? diagnostics?["checks"]) as? [[String: Any]] {
            sources = rows.compactMap(TrainerDiagnosticCheck.decode)
        }
    }
}
