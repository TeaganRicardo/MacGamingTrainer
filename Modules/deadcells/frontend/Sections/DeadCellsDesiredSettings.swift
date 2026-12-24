import Foundation
import Observation
import TrainerCore

/// The snapshot contains only the values reported by the worker. Pending
/// requests are a separate layer, so omitted keys cannot acknowledge an edit.
@MainActor
private struct DeadCellsSettingsSnapshot {
    let dropChances: [String: Int]
    let multipliers: [DeadCellsLocalMultiplier: Double]
    let cells: Int?
    let toggles: [String: Bool]
    let health: Bool?
    let speed: Double?

    init(_ desired: [String: Any]) {
        dropChances = Dictionary(uniqueKeysWithValues: DeadCellsCheats.runSettings.compactMap { field in
            (desired[field.id] as? Int).map { (field.id, $0) }
        })
        multipliers = Dictionary(uniqueKeysWithValues: DeadCellsLocalMultiplier.allCases.compactMap { field in
            (desired[field.rawValue] as? NSNumber).map { (field, $0.doubleValue) }
        })
        cells = desired["cellsMultiplier"] as? Int
        toggles = desired.compactMapValues { $0 as? Bool }
        health = desired[DeadCellsCheats.infiniteHealth.id] as? Bool
        speed = (desired[DeadCellsCheats.gameSpeed.id] as? NSNumber)?.doubleValue
    }
}

@MainActor
@Observable
final class DeadCellsDesiredSettings {
    var numericControlsExpanded = false
    var liveRefresh: TrainerRefreshEdit<DeadCellsModel.ValueEdit>?

    /// The worker reports a complete durable snapshot. Never rebuild it from
    /// visible controls: they may contain queued edits or one-shot values.
    @ObservationIgnored private(set) var acknowledgedSettings: [String: Any]?
    /// What the backend last reported.
    private(set) var infiniteHealth = false
    private(set) var acknowledgedGameSpeed = DeadCellsGameSpeed.defaultValue
    fileprivate var desiredDropChances: [String: Int] = [:]
    fileprivate var desiredMultipliers: [DeadCellsLocalMultiplier: Double] = [:]
    fileprivate var desiredCellsMultiplier = 1
    /// Queued desired edits; each request settles only its own entry.
    fileprivate var pendingInfiniteHealth: TrainerDesiredIntents<Bool>?
    fileprivate var desiredToggles: [String: Bool] = [:]
    fileprivate var pendingToggles: [String: TrainerDesiredIntents<Bool>] = [:]
    fileprivate var pendingGameSpeed: TrainerDesiredIntents<Double>?
    fileprivate var pendingMultipliers: [DeadCellsLocalMultiplier: TrainerDesiredIntents<Double>] = [:]
    fileprivate var pendingCellsMultiplier: TrainerDesiredIntents<Int>?
    fileprivate var pendingDropChances: [String: TrainerDesiredIntents<Int>] = [:]

    func apply(_ desired: [String: Any]) {
        let snapshot = DeadCellsSettingsSnapshot(desired)
        acknowledgedSettings = desired
        for (field, value) in snapshot.dropChances where value != desiredDropChances[field] {
            desiredDropChances[field] = value
        }
        for (field, value) in snapshot.multipliers where value != desiredMultipliers[field] {
            desiredMultipliers[field] = value
        }
        if let value = snapshot.cells, value != desiredCellsMultiplier { desiredCellsMultiplier = value }
        if desiredToggles != snapshot.toggles { desiredToggles = snapshot.toggles }
        if let value = snapshot.health, value != infiniteHealth { infiniteHealth = value }
        if let value = snapshot.speed, value != acknowledgedGameSpeed { acknowledgedGameSpeed = value }
    }

    func retireRun() { pendingMultipliers.removeAll() }

    func retireWorker() {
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

extension DeadCellsModel {
    // Only the focused editor remains interactive during Refresh. Keep its
    // commit local until the reply confirms which run still owns it.
    enum ValueEdit {
        case value(String, Double)
        case ammo(Int, slot: String, token: Int)
        case multiplier(DeadCellsLocalMultiplier, Double)
        case cellsMultiplier(Int)
    }

    func commitValueEdit(_ edit: ValueEdit) {
        if let liveRefresh = settings.liveRefresh, canKeepLiveDraft {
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
        settings.liveRefresh != nil && liveReady && admission.issue(for: DeadCellsCommand.liveSet, connected: true) == nil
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
        liveReady ? live?.flag("lifeLock") == true : settings.pendingInfiniteHealth?.visible ?? settings.infiniteHealth
    }
    var gameSpeedRange: ClosedRange<Double> { DeadCellsGameSpeed.range }
    var gameSpeed: Double {
        liveReady ? liveValue("gameSpeed") ?? DeadCellsGameSpeed.defaultValue
            : settings.pendingGameSpeed?.visible ?? settings.acknowledgedGameSpeed
    }

    var gameSpeedEditorText: String {
        liveReady ? liveValue("gameSpeed").map(gameSpeedText) ?? "" : gameSpeedText(gameSpeed)
    }

    func gameSpeedText(_ value: Double) -> String {
        TrainerPercentField.wholeGameSpeed.editable(value)
    }

    private func normalizedMultiplier(_ value: Double) -> Double {
        Double(String(format: "%.2f", value)) ?? value
    }

    func liveValue(_ field: String) -> Double? {
        liveReady ? live?.value(field) : nil
    }

    /// A snapshot row is a game sample only while it has a value. A dash is
    /// never labeled as a current or previous sample.
    func liveReadback(observed: Bool) -> TrainerValueReadback {
        guard observed else { return .unavailable }
        return numericObservationDelayed ? .previous : .sample
    }

    func liveValueReadback(_ field: String) -> TrainerValueReadback {
        liveReadback(observed: liveValue(field) != nil)
    }

    func liveValueUnavailableReason(_ field: String) -> TrainerTextToken? {
        guard liveValue(field) != nil else { return liveValueUnavailableReason }
        return unavailableReason(.liveSet)
    }

    func setLiveValue(_ field: String, value: Double) {
        guard value.isFinite, let current = liveValue(field), current != value else { return }
        let operation = "deadcells.field.\(field)"
        if let integer = Int(exactly: value) {
            setLive(field, value: integer, operation: operation)
        } else {
            setLive(field, value: value, operation: operation)
        }
    }

    func setLiveAmmo(_ value: Int, slot: String, token: Int) {
        guard liveReady, unavailableReason(.liveSet) == nil, let runID = live?.runId,
              let ammo = live?.ammunition?[slot], ammo.token == token,
              (0...ammo.capacity).contains(value), ammo.current != value else { return }
        send(.liveAmmo(runID: runID, slot: slot, token: token, value: value), operation: DeadCellsWorkbench.ammo.titleKey)
    }

    func setLive(
        _ field: String, value: Any, operation: String, announceSuccess: Bool = true,
        reply: ((BackendReply) -> Void)? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        guard liveReady, unavailableReason(.liveSet) == nil else { completion?(false); return }
        send(.liveSet(field: field, value: value), operation: operation, announceSuccess: announceSuccess,
             reply: reply, completion: completion)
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
        settings.pendingToggles[field]?.visible ?? settings.desiredToggles[field] ?? false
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
            acknowledged: liveReady ? observed : settings.desiredToggles[field] ?? false,
            pending: liveReady ? nil : settings.pendingToggles[field],
            connected: liveReady,
            observedActive: observed && equipped,
            dormant: observed && !equipped,
            canActivate: liveReady && issue == nil,
            unavailableReason: issue
        )
    }

    func toggleLiveFeature(_ id: String, completion: ((Bool) -> Void)? = nil) {
        let field = nativeToggleField(id)
        guard liveToggleUnavailableReason(id) == nil,
              let function = DeadCellsCheats.catalog.definition(id: id), function.kind == .toggle else { return }
        if liveReady, let state = live?.flag(field) {
            setLive(field, value: !state, operation: function.label.rawKey, completion: completion)
            return
        }
        let value = !desiredToggle(field)
        let requestID = TrainerDesiredIntents.enqueue(
            value, in: &settings.pendingToggles[field], acknowledged: settings.desiredToggles[field] ?? false
        )
        send(.setDesiredToggle(field: field, value: value), operation: function.label.rawKey, completion: { [weak self] success in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingToggles[field]) }
            completion?(success)
        })
    }

    var freezeTimerUnavailableReason: TrainerTextToken? { liveToggleUnavailableReason("freezeTimer") }
    var freezeTimerPresentation: TrainerFeaturePresentation { liveTogglePresentation("freezeTimer") }
    func toggleFreezeTimer() { toggleLiveFeature("freezeTimer") }

    // MARK: Desired settings

    func setInfiniteHealth(_ value: Bool, completion: ((Bool) -> Void)? = nil) {
        let operation = "deadcells.field.lifeLock"
        if liveReady {
            setLive("lifeLock", value: value, operation: operation, completion: completion)
            return
        }
        // Queue first: a request refused before it is sent settles here too.
        let requestID = TrainerDesiredIntents.enqueue(value, in: &settings.pendingInfiniteHealth, acknowledged: settings.infiniteHealth)
        send(
            .setInfiniteHealth(value),
            operation: operation,
            completion: { [weak self] success in
                defer { completion?(success) }
                // The reply has been applied; only this request's entry retires.
                if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingInfiniteHealth) }
            }
        )
    }

    @discardableResult
    func setGameSpeed(_ rawValue: Double, reply: ((BackendReply) -> Void)? = nil,
                      completion: ((Bool) -> Void)? = nil) -> Bool {
        guard desiredUnavailableReason == nil, gameSpeedRange.contains(rawValue) else { return false }
        let value = normalizedMultiplier(rawValue)
        guard abs(gameSpeed - value) >= 0.0001 else { return false }
        if liveReady {
            setLive("gameSpeed", value: value, operation: "deadcells.status.updatingGameSpeed",
                    announceSuccess: false, reply: reply, completion: completion)
            return true
        }
        let requestID = TrainerDesiredIntents.enqueue(value, in: &settings.pendingGameSpeed, acknowledged: settings.acknowledgedGameSpeed)
        send(
            .setGameSpeed(value),
            operation: "deadcells.status.updatingGameSpeed",
            announceSuccess: false,
            reply: reply,
            completion: { [weak self] success in
                if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingGameSpeed) }
                completion?(success)
            }
        )
        return true
    }

    func localMultiplier(_ field: DeadCellsLocalMultiplier) -> Double {
        // An edit is visible until its receipt; the observed row stays authoritative.
        if case let .multiplier(key, value) = settings.liveRefresh?.heldValue(generation: editGeneration), key == field {
            return normalizedMultiplier(value)
        }
        return settings.pendingMultipliers[field]?.visible ?? (liveReady ? liveValue(field.rawValue) : settings.desiredMultipliers[field]) ?? 1.0
    }

    // Edits and acknowledged preferences are allowed to have neutral defaults.
    // A ready run that omits a coefficient is not evidence of a neutral value.
    func multiplierEditorValue(_ field: DeadCellsLocalMultiplier) -> Double? {
        guard !liveReady || liveValue(field.rawValue) != nil else { return nil }
        return localMultiplier(field)
    }

    var cellsMultiplierEditorValue: Double? {
        liveReady ? liveValue("cellsMultiplier").flatMap(Int.init(exactly:)).map(Double.init)
            : Double(cellsMultiplier)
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
        let requestID = TrainerDesiredIntents.enqueue(value, in: &settings.pendingMultipliers[field], acknowledged: current)
        sendMultiplier(request, field: DeadCellsWorkbenchMultiplier(field), expected: value) { [weak self] in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingMultipliers[field]) }
        }
    }

    var cellsMultiplier: Int {
        liveReady ? (liveValue("cellsMultiplier").flatMap(Int.init(exactly:)) ?? 1)
            : settings.pendingCellsMultiplier?.visible ?? settings.desiredCellsMultiplier
    }

    var cellsMultiplierRange: ClosedRange<Int> { 1 ... 20 }

    var cellsMultiplierUnavailableReason: TrainerTextToken? {
        liveReady ? liveValueUnavailableReason("cellsMultiplier") : desiredUnavailableReason
    }

    func setCellsMultiplier(_ value: Int) {
        guard cellsMultiplierRange.contains(value), value != cellsMultiplier, cellsMultiplierUnavailableReason == nil else {
            return
        }
        if liveReady {
            sendMultiplier(.liveSet(field: "cellsMultiplier", value: value), field: .cellsMultiplier,
                           expected: Double(value))
            return
        }
        let requestID = TrainerDesiredIntents.enqueue(
            value, in: &settings.pendingCellsMultiplier, acknowledged: settings.desiredCellsMultiplier
        )
        sendMultiplier(.setCellsMultiplier(value), field: .cellsMultiplier, expected: Double(value)) { [weak self] in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingCellsMultiplier) }
        }
    }

    private func sendMultiplier(_ request: DeadCellsRequest, field: DeadCellsWorkbenchMultiplier,
                                expected: Double, settled: (() -> Void)? = nil) {
        let owner: (pid: Int32, runID: Int)?
        if request.command == .liveSet {
            guard let pid = live?.pid, let runID = live?.runId else { settled?(); return }
            owner = (pid, runID)
        } else {
            owner = nil
        }
        let generation = editGeneration
        var waitingNotice: UUID?
        let operation = field == .cellsMultiplier ? field.titleKey : "deadcells.feature." + field.rawValue
        send(request, operation: operation, announceSuccess: false, started: { [weak self] in
            guard let self, self.editGeneration == generation else { return }
            self.feedbackCenter.present("deadcells.multiplierReceipt.waiting",
                arguments: [field.titleKey, field.field.display(expected)], tone: .information)
            waitingNotice = self.feedbackCenter.notice?.id
        }, reply: { [weak self] receipt in
            guard let self, self.editGeneration == generation, receipt.success,
                  self.backendSession.acceptsCurrentReply(receipt), let result = receipt.result,
                  let confirmed = field.receiptValue(result, liveOwner: owner), confirmed == expected else { return }
            let key = owner == nil ? "deadcells.multiplierReceipt.saved" : "deadcells.multiplierReceipt.applied"
            self.feedbackCenter.present(key, arguments: [field.titleKey, field.field.display(confirmed)], tone: .success)
        }, completion: { [weak self] _ in
            if let waitingNotice { self?.feedbackCenter.dismiss(waitingNotice) }
            settled?()
        })
    }

    func dropChance(_ field: String) -> Int {
        liveReady ? (liveValue(field).flatMap(Int.init(exactly:)) ?? -1)
            : settings.pendingDropChances[field]?.visible ?? settings.desiredDropChances[field] ?? -1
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
            value, in: &settings.pendingDropChances[field], acknowledged: settings.desiredDropChances[field] ?? -1
        )
        send(.setDropChance(field: field, value: value), operation: operation, announceSuccess: false, completion: { [weak self] _ in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingDropChances[field]) }
        })
    }

    /// Validates a finished Game Speed field edit once; no keystroke commits.
    func gameSpeedCompletion(
        _ completion: TrainerTextField.Completion,
        localization: TrainerLocalizationStore
    ) -> String {
        guard completion.changed else { return completion.text }
        let current = gameSpeedEditorText
        if let reason = desiredUnavailableReason {
            return completion.rejected(message: localization.string(reason), restoring: current)
        }
        let value: Double
        do { value = try TrainerPercentField.wholeGameSpeed.parse(completion.text) }
        catch TrainerPercentField.InputError.legacyFactor(let percent) {
            return completion.rejected(message: localization.string("host.percent.legacyFactor", arguments: [percent]), restoring: current)
        } catch {
            let message = liveReady ? "deadcells.error.liveGameSpeedRange" : "deadcells.error.gameSpeedRange"
            return completion.rejected(message: localization.string(message), restoring: current)
        }
        setGameSpeed(value)
        return gameSpeedEditorText
    }

    func featurePresentation(_ cheat: TrainerCheatDefinition) -> TrainerFeaturePresentation {
        if cheat.kind == .toggle && cheat.id != DeadCellsCheats.infiniteHealth.id {
            return liveTogglePresentation(cheat.id)
        }
        let supported = cheat.id == DeadCellsCheats.infiniteHealth.id
        let observed = liveReady && live?.flag("lifeLock") == true
        return TrainerFeaturePresentation(
            acknowledged: liveReady ? observed : settings.infiniteHealth,
            pending: liveReady ? nil : settings.pendingInfiniteHealth,
            supported: supported,
            connected: connected,
            observedActive: observed,
            canActivate: connected,
            unavailableReason: liveReady && live?.flag("lifeLock") == nil
                ? liveValueUnavailableReason : desiredUnavailableReason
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

    var disableAllUnavailableReason: TrainerTextToken? {
        unavailableReason(liveReady ? .liveDisable : .disableAll)
    }

    func disableAll() { disableAll(completion: nil) }

    func disableAll(completion: ((Bool) -> Void)?) {
        let request: DeadCellsRequest = liveReady ? .liveResetAll : .disableAll
        guard unavailableReason(request.command) == nil else { return }
        send(request, operation: "host.disableAll", completion: completion)
    }
}
