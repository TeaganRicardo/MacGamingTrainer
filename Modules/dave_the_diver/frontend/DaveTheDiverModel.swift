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
    private(set) var settingsAvailable = true
    @ObservationIgnored private var runtimeLog = DaveRuntimeLog()
    var numericControlsExpanded = false
    var selectedItemGroup = ""
    var itemSearchQuery = ""
    private(set) var liveItems: [DaveLiveItem] = []
    private(set) var itemsLoading = false
    @ObservationIgnored private var itemsRequestGeneration: UInt64 = 0
    private(set) var values: [DaveValue: Double] = [:]
    var rememberedMultipliers: [DaveValue: Double] = [.moneyMultiplier: 2.0, .itemMultiplier: 2.0]
    private(set) var armedMultipliers: Set<DaveValue> = []
    private(set) var maxWasabi = 0.0
    private(set) var baseRounds: Double = 0
    private(set) var editGeneration: UInt64 = 0
    @ObservationIgnored private var scene: DaveScene?
    @ObservationIgnored private var sceneProbe: Task<Void, Never>?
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
    var statusTitle: TrainerTextToken {
        TrainerTextToken(key: gameRunning ? "daveTheDiver.status.running" : "daveTheDiver.status.stopped")
    }
    var connectionDetailText: TrainerTextToken {
        if restartRequired || admission.requiresTargetRestart { return .init(key: "daveTheDiver.status.restart") }
        if connected { return .init(key: "daveTheDiver.status.connected") }
        if liveAvailable { return .init(key: "daveTheDiver.status.ready") }
        if !gameRunning {
            switch preparation {
            case "stock", "prepared": return .init(key: "daveTheDiver.status.launchable")
            case "conflict", "repair": return .init(key: "daveTheDiver.status.conflict")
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

    private let services: TrainerModuleServices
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
            backendStatus = current
            if admission != current.admission { admission = current.admission }
            let key = current.operation.key
            let queuedEdit = key.hasPrefix("daveTheDiver.feature.") || key.hasPrefix("daveTheDiver.metric.")
            let interaction: TrainerRequestInteraction = queuedEdit ? .queuedEdit :
                (key == "host.refreshStatus" ? .observation : .barrier)
            let blocked = !TrainerRequestInteraction.permitsFollowingAction(
                busy: current.busy, blockingRequests: 0, active: current.busy ? interaction : nil)
            actionPause.update(settingsOnly: current.busy && !interaction.blocksFollowingAction, blocked: blocked)
            if barrier != blocked { barrier = blocked }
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
        liveItems = []
        armedMultipliers.removeAll()
        fishFarmIgnoreDensityEnabled = false
        lastRipenedCount = nil
        itemsLoading = false
        itemsRequestGeneration &+= 1
        editGeneration &+= 1
    }

    func setupReason(_ command: DaveTheDiverCommand) -> TrainerTextToken? {
        if let issue = unavailableReason(command) { return issue }
        if gameRunning || launching { return .init(key: "daveTheDiver.status.quitFirst") }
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
                    DaveTheDiverCommand.observeScene, connected: true, operation: "host.refreshStatus",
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
                send(.disconnect, operation: "host.disconnectGame", completion: completion)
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

    var itemsUnavailableReason: TrainerTextToken? {
        if !connected { return .init(key: "daveTheDiver.status.unavailable") }
        return unavailableReason(.listItems)
    }

    var filteredLiveItems: [DaveLiveItem] {
        let query = itemSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return liveItems.filter { item in
            if !selectedItemGroup.isEmpty && item.group != selectedItemGroup { return false }
            if query.isEmpty { return true }
            return item.nameEN.lowercased().contains(query)
                || item.nameZH.lowercased().contains(query)
                || item.textID.lowercased().contains(query)
                || String(item.itemID).contains(query)
        }
    }

    func loadItems() {
        guard itemsUnavailableReason == nil, !itemsLoading else { return }
        itemsLoading = true
        itemsRequestGeneration &+= 1
        let requestID = itemsRequestGeneration
        let target = services.targetObservation
        services.session.send(
            DaveTheDiverCommand.listItems, connected: true, params: [:],
            operation: "daveTheDiver.items.refresh", announceSuccess: false,
            reply: { [weak self] reply in
                guard let self, requestID == itemsRequestGeneration,
                      target == services.targetObservation else { return }
                let rows = (reply.result?["items"] as? [[String: Any]]) ?? []
                liveItems = rows.compactMap(DaveLiveItem.init(dictionary:))
            },
            completion: { [weak self] _ in
                guard let self, requestID == itemsRequestGeneration,
                      target == services.targetObservation else { return }
                itemsLoading = false
            }
        )
    }

    func setItemCount(_ item: DaveLiveItem, count: Int) {
        guard itemsUnavailableReason == nil, unavailableReason(.setItemCount) == nil,
              (0...999999).contains(count) else { return }
        let target = services.targetObservation
        services.session.send(
            DaveTheDiverCommand.setItemCount, connected: true,
            params: ["item_id": item.itemID, "kind": item.kind, "count": count],
            operation: "daveTheDiver.items.apply", announceSuccess: false,
            reply: { [weak self] reply in
                guard let self, target == services.targetObservation,
                      reply.result?["ok"] as? Bool == true,
                      let updated = reply.result?["new_count"] as? Int else { return }
                if let index = liveItems.firstIndex(where: { $0.id == item.id }) {
                    let old = liveItems[index]
                    liveItems[index] = DaveLiveItem(dictionary: [
                        "item_id": old.itemID, "kind": old.kind, "group": old.group,
                        "text_id": old.textID, "name_en": old.nameEN, "name_zh": old.nameZH,
                        "count": updated, "max_count": old.maxCount,
                        "is_use": old.isUse
                    ]) ?? old
                }
            }
        )
    }

    var fishFarmIgnoreDensityEnabled: Bool = false
    var lastRipenedCount: Int? = nil
    @ObservationIgnored private var fishFarmIgnoreDensityGeneration: UInt64 = 0

    private static let slice3OperationKeys: [String: String] = [
        "farm_water_all": "daveTheDiver.slice3.farmWaterAll",
        "farm_instant_ripe": "daveTheDiver.slice3.farmInstantRipe",
        "fishfarm_breed_hatch": "daveTheDiver.slice3.fishFarmBreedHatch",
        "fishfarm_ignore_density": "daveTheDiver.slice3.fishFarmIgnoreDensity"
    ]

    var slice3UnavailableReason: TrainerTextToken? {
        guard connected, scene?.ready == true else { return .init(key: "daveTheDiver.status.unavailable") }
        return unavailableReason(.slice3Action)
    }

    func runSlice3Action(_ cmd: String) {
        guard slice3UnavailableReason == nil,
              let operation = Self.slice3OperationKeys[cmd] else { return }
        let target = services.targetObservation
        services.session.send(
            DaveTheDiverCommand.slice3Action, connected: true,
            params: ["cmd": cmd], operation: operation, announceSuccess: true,
            reply: { [weak self] reply in
                guard let self, target == self.services.targetObservation,
                      cmd == "farm_instant_ripe",
                      reply.result?["ok"] as? Bool == true,
                      let count = reply.result?["ripened"] as? Int else { return }
                self.lastRipenedCount = count
            }
        )
    }

    func setFishFarmIgnoreDensity(_ enabled: Bool) {
        guard slice3UnavailableReason == nil else { return }
        let previous = fishFarmIgnoreDensityEnabled
        fishFarmIgnoreDensityGeneration &+= 1
        let generation = fishFarmIgnoreDensityGeneration
        let target = services.targetObservation
        fishFarmIgnoreDensityEnabled = enabled
        var confirmedValue: Bool?
        services.session.send(
            DaveTheDiverCommand.slice3Action, connected: true,
            params: ["cmd": "fishfarm_ignore_density", "enabled": enabled],
            operation: "daveTheDiver.slice3.fishFarmIgnoreDensity", announceSuccess: true,
            reply: { [weak self] reply in
                guard let self, generation == self.fishFarmIgnoreDensityGeneration,
                      target == self.services.targetObservation else { return }
                if reply.result?["ok"] as? Bool == true,
                   let confirmed = reply.result?["enabled"] as? Bool {
                    confirmedValue = confirmed
                    self.fishFarmIgnoreDensityEnabled = confirmed
                } else {
                    self.fishFarmIgnoreDensityEnabled = previous
                }
            },
            completion: { [weak self] _ in
                guard let self, generation == self.fishFarmIgnoreDensityGeneration,
                      target == self.services.targetObservation,
                      confirmedValue == nil else { return }
                self.fishFarmIgnoreDensityEnabled = previous
            }
        )
    }

    func toggleLock(_ key: DaveValue) {
        guard connected, let scene, scene.ready, valueReason(key) == nil, unavailableReason(.setLock) == nil else { return }
        send(.setLock, operation: key.definition.label.rawKey,
             params: ["field": key.rawValue, "locked": !locked.contains(key), "generation": scene.generation])
    }

    func disableAll() {
        guard disableAllReason == nil else { return }
        armedMultipliers.removeAll()
        fishFarmIgnoreDensityEnabled = false
        send(.disableAll, operation: "host.disableAll")
    }

    func multiplierEnabled(_ key: DaveValue) -> Bool {
        if armedMultipliers.contains(key) { return true }
        return (values[key] ?? 1.0) > 1.0
    }

    func multiplierDisplayText(_ key: DaveValue) -> String {
        guard let field = DaveWorkbenchPercent.field(key, active: active) else { return observedText(key) }
        if let current = values[key], current > 1.0 { return field.editable(current) }
        return field.editable(rememberedMultipliers[key] ?? 2.0)
    }

    func toggleMultiplier(_ key: DaveValue) {
        guard key == .moneyMultiplier || key == .itemMultiplier else { return }
        guard connected, unavailableReason(.setValue) == nil, !readOnly.contains(key) else { return }
        if multiplierEnabled(key) {
            if let current = values[key], current > 1.0 {
                rememberedMultipliers[key] = current
            }
            armedMultipliers.remove(key)
            if let scene, scene.ready, values[key] != nil, (values[key] ?? 1.0) > 1.0 {
                send(.setValue, operation: key.definition.label.rawKey,
                     params: ["field": key.rawValue, "value": 1.0, "generation": scene.generation])
            }
        } else {
            let target = max(2.0, rememberedMultipliers[key] ?? 2.0)
            rememberedMultipliers[key] = target
            armedMultipliers.insert(key)
            if let scene, scene.ready, values[key] != nil {
                send(.setValue, operation: key.definition.label.rawKey,
                     params: ["field": key.rawValue, "value": target, "generation": scene.generation])
            }
        }
    }

    func setValue(_ key: DaveValue, _ value: Double) {
        guard valueReason(key) == nil, bounds(key).contains(value),
              !key.usesIntegers || Int(exactly: value) != nil else { return }
        if key == .gameSpeed {
            guard Float(desiredSpeed) != Float(value) else { return }
            let id = TrainerDesiredIntents.enqueue(value, in: &pendingSpeed, acknowledged: acknowledgedSpeed)
            send(.setGameSpeed, operation: key.definition.label.rawKey, params: ["value": value]) { [weak self] in
                guard let self else { return }
                TrainerDesiredIntents.settle(id, in: &pendingSpeed)
            }
        } else if let scene, scene.ready, let observed = values[key], Float(observed) != Float(value) {
            send(.setValue, operation: key.definition.label.rawKey,
                 params: ["field": key.rawValue, "value": value, "generation": scene.generation])
        }
    }

    func toggle(_ feature: TrainerCheatDefinition) {
        guard feature.kind == .toggle, featureReason(feature.id) == nil else { return }
        if feature.id == DaveShortcut.infiniteToolCharges.rawValue {
            guard let battery = switches[DaveShortcut.infiniteBattery.rawValue],
                  let items = switches[DaveShortcut.infiniteItems.rawValue] else { return }
            let next = !(battery.enabled || items.enabled)
            let bID = battery.enqueue(next)
            send(.setFeature, operation: feature.label.rawKey, params: ["feature": DaveShortcut.infiniteBattery.rawValue, "enabled": next]) {
                battery.settle(bID)
            }
            let iID = items.enqueue(next)
            send(.setFeature, operation: feature.label.rawKey, params: ["feature": DaveShortcut.infiniteItems.rawValue, "enabled": next]) {
                items.settle(iID)
            }
            return
        }
        guard let control = switches[feature.id] else { return }
        let next = !control.enabled
        let id = control.enqueue(next)
        send(.setFeature, operation: feature.label.rawKey, params: ["feature": feature.id, "enabled": next]) {
            control.settle(id)
        }
    }

    private func send(_ command: DaveTheDiverCommand, operation: String,
                      params: [String: Any] = [:], completion: (() -> Void)? = nil) {
        let observation = services.targetObservation
        services.session.send(command, connected: connected, params: params, operation: operation,
                              announceSuccess: false, completion: { [weak self] success in
            defer { completion?() }
            guard let self, observation == services.targetObservation else { return }
            if [.setValue, .setFeature, .setLock, .setGameSpeed, .disableAll].contains(command) {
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
        if restartRequired && command.requiresTrustedTarget(connected: connected) {
            return TrainerTextToken(key: "daveTheDiver.status.restart")
        }
        return admission.issue(for: command, connected: connected)
            ?? (barrier ? TrainerTextToken(key: "daveTheDiver.action.busy") : nil)
    }

    func refreshFromHost() {
        // Startup, activation and process discovery may arrive in one turn.
        // A replacement launch still needs its own observation.
        let target = services.targetObservation
        guard refreshing?.target != target else { return }
        let id = UUID()
        refreshing = (id, target)
        services.session.send(
            DaveTheDiverCommand.status, connected: connected, operation: "host.refreshStatus",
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
            operation: export ? "daveTheDiver.diagnostics.export" : "daveTheDiver.diagnostics.title",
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
                    diagnosticsError = .init(key: backendStatus.error, arguments: backendStatus.errorArguments)
                }
            }
        )
    }

    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        guard reply.command == BackendManagementCommand.diagnostics.rawValue, reply.isForCurrentTarget,
              let payload = reply.result, payload["connected"] as? Bool == false,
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
                lastRipenedCount = nil
                editGeneration &+= 1
            }
            let ready = nextScene?.ready == true
            let capabilities = ready ? Set(payload["available"] as? [String] ?? []) : []
            let running = Set(payload["active"] as? [String] ?? []).intersection(capabilities)
            let controlsChanged = capabilities != available || running != active
            if capabilities != available { available = capabilities }
            if running != active { active = running }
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
            if nextScene?.ready == true, let generation = nextScene?.generation {
                for key in armedMultipliers where next[key] != nil {
                    let target = max(2.0, rememberedMultipliers[key] ?? 2.0)
                    if let current = next[key], abs(current - target) > 0.001, unavailableReason(.setValue) == nil {
                        send(.setValue, operation: key.definition.label.rawKey,
                             params: ["field": key.rawValue, "value": target, "generation": generation])
                    }
                }
            }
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
