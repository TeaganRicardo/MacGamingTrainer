import CoreFoundation
import Foundation

/// Internal command identities are not a second frontend protocol. Raw values
/// are preserved only as the existing request/journal method identifiers.
enum DeadCellsLiveCommand: String {
    case launch = "live_launch"
    case state = "live_state"
    case observe = "live_observe"
    case applyPreferences = "live_apply_preferences"
    case set = "live_set"
    case disable = "live_disable"
    case encounter = "live_encounter"
    case mutation = "live_mutation"
    case resetMutations = "live_reset_mutations"
    case grantRune = "live_grant_rune"
    case completeCollector = "live_complete_collector"
    case blueprintDiscovery = "live_blueprint_discovery"
    case affix = "live_affix"
    case outfit = "live_outfit"
    case head = "live_head"
    case makeLegendary = "live_make_legendary"
    case reforge = "live_reforge"
    case addScroll = "live_add_scroll"
    case refillFlasks = "live_refill_flasks"
    case refreshShop = "live_refresh_shop"
    case restockShop = "live_restock_shop"
    case gearLevel = "live_gear_level"
    case gearQuality = "live_gear_quality"
    case spawnEquipment = "live_spawn_equipment"
}

/// The worker's live commands over the Direct route: the port of the adapter's
/// live dispatch (parameter validation, ownership, desired settings) and the
/// overlay session's request/readback rules. Every confirmed receipt replaces
/// the observed state; only a confirmed readback or outcome is presented.
final class DeadCellsLiveController {
    private enum Op {
        static let status: Int32 = 0
        static let spawnEquipment: Int32 = 100
        static let disableEffects: Int32 = 101
        static let addMutation: Int32 = 102
        static let removeMutation: Int32 = 103
        static let addAffix: Int32 = 104
        static let removeAffix: Int32 = 105
        static let revealMap: Int32 = 106
        static let takeExit: Int32 = 108
        static let addScroll: Int32 = 111
        static let refillFlasks: Int32 = 112
        static let refreshShop: Int32 = 113
        static let immuneMalaise: Int32 = 122
        static let setGearLevel: Int32 = 123
        static let reforgeAffixes: Int32 = 132
        static let resetMutations: Int32 = 133
        static let grantRune: Int32 = 135
        static let setGearQuality: Int32 = 139
        static let restockShop: Int32 = 140
        static let outfit: Int32 = 141
        static let applyPreferences: Int32 = 142
        static let head: Int32 = 145
        static let makeLegendary: Int32 = 146
        static let collectorComplete: Int32 = 147
        static let discoverBlueprint: Int32 = 152
        static let activateTeleporters: Int32 = 160
        static let setMetricLock: Int32 = 173
        static let setAreaKills: Int32 = 174
        static let setAmmo: [String: Int32] = ["weapon1": 171, "weapon2": 172]
    }

    private static let targetChanged: Set<String> = [
        "stale_scene", "stale_metric_owner", "stale_item", "outfit_unavailable", "head_unavailable",
    ]
    private static let invalid = WorkerFailure("invalid_value", "deadcells.error.invalidValue")
    private static let waiting = WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
    private static let decimalScale = DeadCellsLiveWrite.decimalScale
    private static let blueprintChanceShift = 17
    private static let dropChanceBits = 7
    private static let cellDropBonusShift = 17 + 7
    private static let multiplierBits = 9
    private static let multiplierMask = (1 << 9) - 1

    private let route: any DeadCellsLiveRoute
    private let catalogLoader: () throws -> DeadCellsLiveCatalog
    private var catalog: DeadCellsLiveCatalog?
    private var observed: DeadCellsLiveObservation?
    private var pid: Int32?
    private var lastAttachingPID: Int32?
    private var errorState: DeadCellsLiveState?
    private var activeRequestID: String?

    init(route: any DeadCellsLiveRoute, catalogLoader: @escaping () throws -> DeadCellsLiveCatalog) {
        self.route = route
        self.catalogLoader = catalogLoader
    }

    var connectionDiagnostics: (ok: Bool, status: String?, detail: String) {
        if observed != nil {
            return (true, nil, "host.connected")
        }
        if pid != nil {
            return (false, "warning", "deadcells.status.waiting")
        }
        return (false, "warning", "deadcells.status.connectionUnavailable")
    }

    func stateForError() -> DeadCellsLiveState? {
        defer { errorState = nil }
        return errorState
    }

    func close() {
        route.close()
        invalidateObservation()
        pid = nil
        lastAttachingPID = nil
    }

    func invalidateObservation() {
        _ = route.metricPreEntry(.unavailable)
        observed = nil
    }

    func unresolvedEffects() throws -> [DeadCellsUnresolvedEffect] {
        try route.unresolvedEffects()
    }

    func runs(_ pid: Int32) -> Bool { route.runs(pid) }

    func detachedMetricGrant() -> MetricPreEntry? { route.metricPreEntry(.stopped) }
    func unsupportedBuild(rechecking: Bool) -> String? { route.unsupportedBuild(rechecking: rechecking) }

    private func metricGrant(owner: Int32?) -> MetricPreEntry? {
        route.metricPreEntry(owner.map(DeadCellsMetricOpportunity.ready) ?? .unavailable)
    }

    func dispatch(_ command: DeadCellsLiveCommand, params: [String: Any], requestID: String? = nil,
                  preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        errorState = nil
        activeRequestID = requestID
        defer { activeRequestID = nil }
        do {
            switch command {
            case .launch: return try launch(params, preferences: &preferences)
            case .state: return try state(params, preferences: &preferences)
            case .observe:
                guard params.isEmpty else { throw Self.invalid }
                return try read(attaching: false, preferences: &preferences)
            case .applyPreferences: return try applyPreferences(params, preferences: &preferences)
            case .set: return try set(params, preferences: &preferences)
            case .disable: return try disable(params, preferences: &preferences)
            case .encounter: return try encounter(params, preferences: &preferences)
            case .mutation: return try mutation(params, preferences: &preferences)
            case .resetMutations: return try resetMutations(params, preferences: &preferences)
            case .grantRune: return try grantRune(params, preferences: &preferences)
            case .completeCollector: return try completeCollector(params, preferences: &preferences)
            case .blueprintDiscovery: return try blueprintDiscovery(params, preferences: &preferences)
            case .affix: return try affix(params, preferences: &preferences)
            case .outfit: return try wardrobe(params, head: false, preferences: &preferences)
            case .head: return try wardrobe(params, head: true, preferences: &preferences)
            case .makeLegendary: return try makeLegendary(params, preferences: &preferences)
            case .reforge: return try reforge(params, preferences: &preferences)
            case .addScroll:
                return try runAction(params, method: .addScroll, operation: Op.addScroll,
                                     preferences: &preferences)
            case .refillFlasks:
                return try runAction(params, method: .refillFlasks, operation: Op.refillFlasks,
                                     preferences: &preferences)
            case .refreshShop: return try shop(params, refresh: true, preferences: &preferences)
            case .restockShop: return try shop(params, refresh: false, preferences: &preferences)
            case .gearLevel: return try gearLevel(params, preferences: &preferences)
            case .gearQuality: return try gearQuality(params, preferences: &preferences)
            case .spawnEquipment: return try spawnEquipment(params, preferences: &preferences)
            }
        } catch let stale as DeadCellsLiveStale {
            recordStale(stale)
            throw WorkerFailure("stale_run", "deadcells.live.staleRun")
        } catch let mismatch as DeadCellsLiveMismatch {
            // A definitely refused preference apply still carries the
            // verified native observation. It must not hide the run that
            // finished connecting before the settings were refused.
            recordMismatch(mismatch, publishApplyReadback: command == .applyPreferences && !mismatch.failure.outcomeUnknown)
            throw mismatch.failure
        } catch let failure as WorkerFailure where failure.outcomeUnknown || failure.earlierAction
                || ["not_connected", "observation_unavailable", "restart_required", "runtime_not_ready"].contains(failure.code)
                || ([.state, .observe].contains(command) && failure.code == "incompatible") {
            // No fresh receipt authorizes the old run. Preserve the durable
            // settings, retire live controls, and let a later pure observation
            // independently establish the current run.
            _ = route.metricPreEntry(.unavailable)
            observed = nil
            errorState = failure.code == "runtime_not_ready" ? .waiting(pid: pid, failed: true) : .unavailable(pid: pid)
            throw failure
        }
    }

    // MARK: - Catalog and state

    private func loadCatalog() throws -> DeadCellsLiveCatalog {
        if let catalog { return catalog }
        do {
            let loaded = try catalogLoader()
            catalog = loaded
            return loaded
        } catch let failure as WorkerFailure {
            throw failure
        } catch {
            throw WorkerFailure("live_io_error", "deadcells.live.ioError", diagnostic: String(describing: error))
        }
    }

    private func requireReady() throws -> DeadCellsLiveObservation {
        guard let observed else { throw Self.waiting }
        return observed
    }

    private func requireObservedRun(_ raw: Any?) throws -> DeadCellsLiveObservation {
        let observation = try requireReady()
        guard let run = Self.int(raw), run == observation.runID else {
            throw WorkerFailure("stale_run", "deadcells.live.staleRun")
        }
        return observation
    }

    /// Replace the observed state with one confirmed receipt, carrying the
    /// blueprint discovery list across receipts of the same profile generation.
    @discardableResult
    private func record(_ observation: DeadCellsLiveObservation,
                        runChanged: Bool = false) -> DeadCellsLiveObservation {
        var next = observation
        if runChanged {
            next.blueprintDiscovery = DeadCellsLiveObservation.detailIdentifiers(observation.detail)
        } else if let previous = observed,
                  previous.permanentRunes.profileGeneration == observation.permanentRunes.profileGeneration,
                  let discovery = previous.blueprintDiscovery {
            next.blueprintDiscovery = discovery
        }
        observed = next
        return next
    }

    private static func decodeObservation(_ receipt: DeadCellsLiveReceipt) -> DeadCellsLiveObservation? {
        DeadCellsLiveObservation(tokens: receipt.rawTokens, sequence: receipt.sequence)
    }

    private func recordStale(_ stale: DeadCellsLiveStale) {
        pid = stale.pid
        guard let observation = Self.decodeObservation(stale.receipt) else { return }
        let recorded = record(observation, runChanged: true)
        errorState = try? readyReply(recorded, pid: stale.pid)
    }

    private func recordMismatch(_ mismatch: DeadCellsLiveMismatch, publishApplyReadback: Bool) {
        pid = mismatch.pid
        let previousRun = observed?.runID
        guard let observation = Self.decodeObservation(mismatch.receipt) else { return }
        let recorded = record(observation, runChanged: previousRun != nil && observation.runID != previousRun)
        guard mismatch.stateful || publishApplyReadback else { return }
        errorState = try? readyReply(recorded, pid: mismatch.pid)
    }

    private func readyReply(_ observation: DeadCellsLiveObservation, pid: Int32) throws -> DeadCellsLiveState {
        .ready(observation, pid: pid, catalog: try loadCatalog(), preEntry: metricGrant(owner: observation.metricOwner))
    }

    /// A passive observation can retire an earlier attachment, but it
    /// cannot claim the new game's pending preference application.
    private func observePreferenceOwner(_ pid: Int32, readOnly: Bool, preferences: inout DeadCellsPreferences) {
        if readOnly {
            if lastAttachingPID != pid { lastAttachingPID = nil }
        } else {
            if lastAttachingPID != pid && !DeadCellsPreferences.isDefault(preferences.desired) {
                preferences.markPending(true)
            }
            lastAttachingPID = pid
        }
    }

    private func observeReply(_ read: DeadCellsLiveRead, readOnly: Bool,
                              preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        switch read {
        case .stopped:
            observed = nil
            pid = nil
            lastAttachingPID = nil
            return .stopped(preEntry: route.metricPreEntry(.stopped))
        case .waiting(let pid, let verifiedNoRun):
            observePreferenceOwner(pid, readOnly: readOnly, preferences: &preferences)
            observed = nil
            self.pid = pid
            return .waiting(pid: pid, preEntry: route.metricPreEntry(verifiedNoRun ? .waiting : .unavailable))
        case .ready(let pid, let receipt):
            let catalog = try loadCatalog()
            guard var observation = Self.decodeObservation(receipt), observation.confirmsStatus else {
                throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable",
                                    diagnostic: "Unrecognized Dead Cells live observation.")
            }
            observation.blueprintDiscovery = DeadCellsLiveObservation.detailIdentifiers(observation.detail)
            let reply = DeadCellsLiveState.ready(observation, pid: pid, catalog: catalog,
                                                  preEntry: metricGrant(owner: observation.metricOwner))
            observePreferenceOwner(pid, readOnly: readOnly, preferences: &preferences)
            observed = observation
            self.pid = pid
            return reply
        }
    }

    // MARK: - Receipt classification

    /// Every command is one packet. Pass `recoverable: false` when the worker
    /// also changes the desired settings after the receipt, because a worker
    /// that settles the receipt later cannot make that change.
    private func send(_ method: DeadCellsLiveCommand, operation: Int32, value: Int32 = 0, payload: Data = Data(),
                      target: Int32 = 0, run: Int32, recoverable: Bool = true, recoveryContext: Data? = nil,
                      verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict)
        throws -> (pid: Int32, observation: DeadCellsLiveObservation) {
        let request = DeadCellsLiveRequest(method: method.rawValue, operation: operation, value: value, run: run,
                                           target: target, payload: payload,
                                           recoverableID: recoverable ? activeRequestID : nil, requestID: activeRequestID,
                                           recoveryContext: recoveryContext,
                                           affectsPreferences: method == .applyPreferences || method == .disable
                                               || (method == .set && !recoverable))
        let read = try route.perform(request, verdict: verdict)
        guard case .ready(let pid, let receipt) = read,
              let observation = Self.decodeObservation(receipt) else {
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown",
                                diagnostic: "Unrecognized Dead Cells \(method.rawValue) receipt")
        }
        return (pid, observation)
    }

    private func attemptVerdict(_ method: DeadCellsLiveCommand, run: Int32, blockedFailure: WorkerFailure? = nil,
                                legendaryProof: DeadCellsLiveObservation.LegendaryProof? = nil,
                                check: @escaping (DeadCellsLiveObservation) -> DeadCellsLiveVerdict?)
        -> (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict {
        { receipt in
            guard let observation = Self.decodeObservation(receipt) else {
                return .contradicted
            }
            let outcome = observation.outcome
            if outcome == "outcome_unknown" { return .contradicted }
            let runChanged = observation.runID != Int(run)
            let known = outcome == "ok" || DeadCellsLiveObservation.refusals[outcome] != nil || outcome == "-"
            guard known, outcome != "-" || runChanged else { return .contradicted }
            if runChanged { return .stale }
            if outcome == "ok" {
                guard observation.reportsSuccess(of: method.rawValue, legendaryProof: legendaryProof) else { return .contradicted }
                return check(observation) ?? .accepted
            }
            let failure = outcome == "blocked" ? (blockedFailure ?? Self.failure(outcome))
                                               : Self.failure(outcome)
            return Self.targetChanged.contains(outcome) ? .targetChanged(failure) : .refused(failure)
        }
    }

    private static func failure(_ outcome: String) -> WorkerFailure {
        WorkerFailure(outcome, "deadcells.live.\(DeadCellsLiveObservation.refusals[outcome] ?? "actionUnavailable")")
    }

    private func attempt(_ method: DeadCellsLiveCommand, operation: Int32, value: Int32 = 0, payload: Data = Data(),
                         target: Int32 = 0, run: Int32, recoverable: Bool = true,
                         legendaryProof: DeadCellsLiveObservation.LegendaryProof? = nil, blockedFailure: WorkerFailure? = nil,
                         metricProof: DeadCellsLiveObservation.MetricProof? = nil,
                         witness: DeadCellsLiveObservation.ActionProof.Witness = .nativeOutcome,
                         check: ((DeadCellsLiveObservation) -> DeadCellsLiveVerdict?)? = nil)
        throws -> (pid: Int32, observation: DeadCellsLiveObservation, detail: String) {
        // A recoverable command's custom success condition must be encoded in
        // the same proof as its live validation, not a transient closure.
        precondition(check == nil || !recoverable || metricProof != nil)
        let actionProof = DeadCellsLiveObservation.ActionProof(method: method.rawValue, runID: Int(run), witness: witness)
        let recoveryContext = try legendaryProof.map { try JSONEncoder().encode($0) }
            ?? metricProof.map { try JSONEncoder().encode($0) }
            ?? (recoverable ? JSONEncoder().encode(actionProof) : nil)
        let result = try send(method, operation: operation, value: value, payload: payload, target: target, run: run,
                              recoverable: recoverable, recoveryContext: recoveryContext,
                              verdict: attemptVerdict(method, run: run, blockedFailure: blockedFailure,
                                                      legendaryProof: legendaryProof, check: { next in
                                                          witness.check(next) ?? check?(next)
                                                      }))
        let recorded = record(result.observation)
        pid = result.pid
        return (result.pid, recorded, recorded.detail)
    }

    private func scalarVerdict(run: Int32, includesLocks: Bool) -> (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict {
        { receipt in
            guard let next = Self.decodeObservation(receipt) else {
                return .contradicted
            }
            guard next.isPlainWrite else { return .contradicted }
            let runChanged = next.runID != Int(run)
            guard runChanged || next.detail == "-" else { return .contradicted }
            if runChanged { return .stale }
            let witness = DeadCellsLiveObservation.ActionProof.Witness.disable(includesLocks: includesLocks)
            guard witness.plainPrerequisites(next) else { return .contradicted }
            // A fully decoded receipt showing effects still active is a
            // known incomplete cleanup, not a broken transport.
            return witness.check(next) == nil ? .accepted :
                .mismatch(WorkerFailure("effects_unconfirmed", "host.backend.error.effectsUnconfirmed"))
        }
    }

    // MARK: - Commands

    private func launch(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard params.isEmpty else { throw Self.invalid }
        try route.launch()
        preferences.markPending(!DeadCellsPreferences.isDefault(preferences.desired))
        return .stopped(preEntry: route.metricPreEntry(.stopped), independent: true)
    }

    private func state(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let readOnly: Bool
        if params.isEmpty {
            readOnly = false
        } else {
            guard params.count == 1, let raw = params["readOnly"], let flag = Self.bool(raw), flag else {
                throw Self.invalid
            }
            readOnly = true
        }
        return try read(attaching: !readOnly, preferences: &preferences)
    }

    /// A read that may not connect also leaves the settings that wait for a new game alone.
    private func read(attaching: Bool, preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        try observeReply(route.observe(attaching: attaching), readOnly: !attaching, preferences: &preferences)
    }

    private func applyPreferences(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["pid", "runId"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let requestedPID = Self.int(params["pid"]), requestedPID == pid.map(Int.init) else {
            throw WorkerFailure("stale_run", "deadcells.live.staleRun")
        }
        guard preferences.preferencesPending else { throw Self.invalid }
        let desired = preferences.effective
        let chance = Self.intSetting(desired, "blueprintDropChance")
        let cells = Self.intSetting(desired, "cellsMultiplier")
        var mask = 0
        for (bit, name) in DeadCellsLiveFields.preferenceFlags.enumerated() where Self.boolSetting(desired, name) {
            mask |= 1 << bit
        }
        let packed = mask | ((chance + 1) << Self.blueprintChanceShift)
            | ((cells - 1) << Self.cellDropBonusShift)
        var packedMultipliers = 0
        var multipliers = [String: Int]()
        for (slot, name) in DeadCellsLiveFields.preferenceMultipliers.enumerated() {
            let percent = Int((Self.numberSetting(desired, name) * Self.decimalScale).rounded(.toNearestOrEven))
            multipliers[name] = percent
            packedMultipliers |= (percent & Self.multiplierMask) << (slot * Self.multiplierBits)
        }
        var loot = 0
        for (slot, name) in DeadCellsLiveFields.lootChances.enumerated() {
            loot |= (Self.intSetting(desired, name) + 1) << (slot * Self.dropChanceBits)
        }
        // Non-neutral settings arm implicitly. Three reserved bits distinguish
        // a pinned neutral setting from one that was explicitly released.
        var expectedLocks: [String: Int] = [:]
        for (index, name) in DeadCellsMetricLocks.factors.enumerated() {
            guard let wire = DeadCellsMetricLocks.wire(name, desired[name]) else { throw Self.invalid }
            let armed = Self.bool(desired[name + "Locked"]) == true
            if armed && wire == DeadCellsMetricLocks.scale(name) {
                loot |= 1 << (DeadCellsLiveFields.lootChances.count * Self.dropChanceBits + index)
            }
            expectedLocks[name] = armed ? wire + 1 : 0
        }
        var expectedValues: [String: DeadCellsLiveValue] = [
            "blueprintDropChance": .integer(Int32(chance)), "cellsMultiplier": .integer(Int32(cells))]
        for name in DeadCellsLiveFields.lootChances {
            expectedValues[name] = .integer(Int32(Self.intSetting(desired, name)))
        }
        for (name, percent) in multipliers {
            expectedValues[name] = .number(Double(percent) / Self.decimalScale)
        }
        for name in DeadCellsLiveFields.preferenceFlags {
            expectedValues[name] = .boolean(Self.boolSetting(desired, name))
        }
        let expected = observation.metricLocks != nil ? expectedLocks : nil
        let run = Int32(observation.runID)
        let result = try attempt(.applyPreferences, operation: Op.applyPreferences, value: Int32(packed),
                                 payload: Self.int32Payload(Int32(loot)), target: Int32(packedMultipliers),
                                 run: run, witness: .preferences(values: expectedValues, locks: expected))
        preferences.applied()
        return try readyReply(result.observation, pid: result.pid)
    }

    private func set(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        if Self.exact(params, ["lockField", "value", "runId"]) ||
            Self.exact(params, ["lockField", "value", "runId", "metricOwner"]) {
            return try setMetricLock(params, preferences: &preferences)
        }
        if Self.exact(params, ["field", "value", "runId", "slot", "token"]) {
            guard let field = params["field"] as? String, field == "ammo",
                  let slot = params["slot"] as? String, Op.setAmmo[slot] != nil else { throw Self.invalid }
            return try setAmmunition(params, slot: slot, preferences: &preferences)
        }
        if Self.exact(params, ["field", "value", "runId", "metricOwner"]) {
            guard let field = params["field"] as? String, DeadCellsLiveFields.metricOwnerFields.contains(field) else {
                throw Self.invalid
            }
            let observation = try requireObservedRun(params["runId"])
            guard let owner = observation.metricOwner, Self.int(params["metricOwner"]) == Int(owner) else {
                throw WorkerFailure("stale_run", "deadcells.live.staleRun")
            }
            return try change(field, params["value"], preferences: &preferences)
        }
        guard Self.exact(params, ["field", "value"]), let field = params["field"] as? String else {
            throw Self.invalid
        }
        if field == "noMalaise" { return try setMalaiseImmunity(params["value"], preferences: &preferences) }
        return try change(field, params["value"], preferences: &preferences)
    }

    private func setMetricLock(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let observation = try requireObservedRun(params["runId"])
        guard let field = params["lockField"] as? String, let enabled = Self.bool(params["value"]),
              observation.metricLocks?[field] != nil, let operation = DeadCellsLiveFields.editableOperations[field],
              let observed = observation.fieldValue(field) else { throw Self.invalid }
        let factor = DeadCellsMetricLocks.factors.contains(field)
        let owner: Int32? = factor ? nil : observation.metricOwner
        if factor {
            guard params["metricOwner"] == nil else { throw Self.invalid }
        } else {
            guard let owner,
                  params["metricOwner"] == nil || Self.int(params["metricOwner"]) == Int(owner) else {
                throw WorkerFailure("stale_run", "deadcells.live.staleRun")
            }
        }
        let target: Any? = factor ? preferences.desired[field] : observed.json
        guard let wire = DeadCellsMetricLocks.wire(field, target), wire >= 0, wire < Int32.max else { throw Self.invalid }
        let encoded = enabled ? wire + 1 : 0
        let proof = owner.map { DeadCellsLiveObservation.MetricProof(run: observation.runID, owner: $0, field: field, lockTarget: encoded) }
        let result = try attempt(.set, operation: Op.setMetricLock, value: Int32(encoded),
                                 payload: owner.map(Self.int32Payload) ?? Data(),
                                 target: operation, run: Int32(observation.runID), recoverable: !factor,
                                 metricProof: proof) { next in
            guard owner == nil || next.metricOwner == owner, next.metricLocks?[field] == encoded else { return .contradicted }
            if enabled || factor {
                let effective = enabled ? wire : DeadCellsMetricLocks.scale(field)
                guard DeadCellsMetricLocks.wire(field, next.fieldValue(field)?.json) == effective else {
                    return .contradicted
                }
            }
            return nil
        }
        if factor { try preferences.syncObserved(field: field + "Locked", value: enabled) }
        return try readyReply(result.observation, pid: result.pid)
    }

    private func setAmmunition(_ params: [String: Any], slot: String,
                               preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let observation = try requireObservedRun(params["runId"])
        guard let magazine = observation.ammunition[slot], let token = Self.int(params["token"]),
              magazine.token == token else {
            throw WorkerFailure("stale_item", "deadcells.live.staleItem")
        }
        guard let value = Self.int(params["value"]), (0...magazine.capacity).contains(value) else {
            throw Self.invalid
        }
        let run = Int32(observation.runID)
        guard let value32 = Int32(exactly: value), let token32 = Int32(exactly: token) else { throw Self.invalid }
        let result = try attempt(.set, operation: Op.setAmmo[slot]!, value: value32,
                                 target: token32, run: run,
                                 witness: .ammunition(slot: slot, token: token, amount: value))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func change(_ fieldID: String, _ raw: Any?,
                        preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard let write = DeadCellsLiveWrite(fieldID, raw: raw) else { throw Self.invalid }
        let observation = try requireReady()
        let run = Int32(observation.runID)
        let before = observation.fieldValue(fieldID)
        let decimal = DeadCellsLiveFields.fields.first(where: { $0.id == fieldID })?.kind == .number
        let (operation, argument, expected) = (write.operation, write.argument, write.expected)
        let expectedLock = observation.metricLocks?[fieldID].flatMap { previous -> Int? in
            guard let wire = DeadCellsMetricLocks.wire(fieldID, expected.json) else { return nil }
            let armed = DeadCellsMetricLocks.factors.contains(fieldID)
                ? wire != DeadCellsMetricLocks.scale(fieldID) : previous != 0
            return armed ? wire + 1 : 0
        }
        let scoped = DeadCellsLiveFields.metricOwnerFields.contains(fieldID)
        let owner = scoped ? observation.metricOwner : nil
        guard !scoped || (owner != nil && before != nil) else {
            throw WorkerFailure("stale_run", "deadcells.live.staleRun")
        }
        let proof = owner.map { DeadCellsLiveObservation.MetricProof(run: observation.runID, owner: $0, field: fieldID,
                                                                    scalarTarget: expected, scalarLockTarget: expectedLock) }
        let recoverable = !DeadCellsPreferences.tracks(field: fieldID)
        let scalarProof = DeadCellsLiveObservation.ActionProof(method: DeadCellsLiveCommand.set.rawValue, runID: Int(run),
            witness: .scalar(field: fieldID, expected: expected, expectedLock: expectedLock))
        let recoveryContext = try proof.map { try JSONEncoder().encode($0) }
            ?? (recoverable ? JSONEncoder().encode(scalarProof) : nil)
        let result = try send(.set, operation: operation, value: argument, target: owner ?? 0, run: run,
                              recoverable: recoverable, recoveryContext: recoveryContext,
                              verdict: scalarVerdict(run: run, field: fieldID, expected: expected, before: before,
                                                     decimal: decimal, expectedLock: expectedLock, owner: owner))
        let next = record(result.observation)
        pid = result.pid
        if let observedValue = next.fieldValue(fieldID) {
            try preferences.syncObserved(field: fieldID, value: observedValue.json)
        }
        return try readyReply(next, pid: result.pid)
    }

    private func scalarVerdict(run: Int32, field: String, expected: DeadCellsLiveValue,
                               before: DeadCellsLiveValue?, decimal: Bool, expectedLock: Int? = nil,
                               owner: Int32? = nil) -> (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict {
        { receipt in
            guard let next = Self.decodeObservation(receipt) else {
                return .contradicted
            }
            if owner != nil, next.outcome == "stale_metric_owner" { return .stale }
            guard next.isPlainWrite else { return .contradicted }
            let runChanged = next.runID != Int(run)
            guard runChanged || next.detail == "-" else { return .contradicted }
            if runChanged { return .stale }
            guard owner == nil || next.metricOwner == owner else { return .contradicted }
            let witness = DeadCellsLiveObservation.ActionProof.Witness.scalar(field: field, expected: expected,
                                                                                 expectedLock: expectedLock)
            guard witness.plainPrerequisites(next) else { return .contradicted }
            return Self.confirmValue(next, field: field, expected: expected, before: before, decimal: decimal)
        }
    }

    private func setMalaiseImmunity(_ raw: Any?,
                                    preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard let enabled = Self.bool(raw) else { throw Self.invalid }
        let observation = try requireReady()
        let run = Int32(observation.runID)
        let before = observation.fieldValue("noMalaise")
        let result = try attempt(.set, operation: Op.immuneMalaise, value: enabled ? 1 : 0, run: run,
                                 recoverable: false) { next in
            Self.confirmValue(next, field: "noMalaise", expected: .boolean(enabled), before: before, decimal: false)
        }
        try preferences.syncObserved(field: "noMalaise", value: enabled)
        return try readyReply(result.observation, pid: result.pid)
    }

    private func disable(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let reset: Bool
        if params.isEmpty {
            reset = false
        } else if Self.exact(params, ["resetDesired"]), Self.bool(params["resetDesired"]) == true {
            reset = true
        } else {
            throw Self.invalid
        }
        let observation = try requireReady()
        let run = Int32(observation.runID)
        let includesLocks = observation.metricLocks != nil
        let proof = DeadCellsLiveObservation.ActionProof(method: DeadCellsLiveCommand.disable.rawValue, runID: Int(run),
                                                          witness: .disable(includesLocks: includesLocks))
        let result = try send(.disable, operation: Op.disableEffects, run: run, recoverable: !reset,
                              recoveryContext: reset ? nil : try JSONEncoder().encode(proof),
                              verdict: scalarVerdict(run: run, includesLocks: includesLocks))
        let next = record(result.observation)
        pid = result.pid
        if reset {
            preferences.resetDesired()
        } else {
            preferences.refreshPending()
        }
        let reply = try readyReply(next, pid: result.pid)
        return reply
    }

    private func encounter(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let action = params["action"] as? String
        var keys: Set<String> = ["action", "runId", "sceneId"]
        if action == "exit" { keys.insert("id") }
        if action == "kills" { keys.insert("value") }
        guard let action, ["reveal", "teleporters", "exit", "kills"].contains(action), Set(params.keys) == keys else {
            throw Self.invalid
        }
        let observation = try requireObservedRun(params["runId"])
        guard let scene = Self.int(params["sceneId"]), scene == observation.encounter.sceneID else {
            throw WorkerFailure("stale_scene", "deadcells.live.staleScene")
        }
        var identifier: String?
        if action == "exit" {
            let catalog = try loadCatalog()
            let exits = catalog.exitChoices(from: observation.encounter.levelID,
                                            ownedDLC: Set(observation.ownedDLC))
            guard let candidate = params["id"] as? String, exits.contains(where: { $0.id == candidate }) else {
                throw WorkerFailure("exit_unavailable", "deadcells.live.exitUnavailable")
            }
            identifier = candidate
        }
        var kills = 0
        if action == "kills" {
            guard let total = observation.encounter.totalEnemies, let count = Self.int(params["value"]),
                  count >= 0, count <= total else { throw Self.invalid }
            kills = count
        }
        let operation: Int32
        let witness: DeadCellsLiveObservation.ActionProof.Witness
        switch action {
        case "reveal": operation = Op.revealMap; witness = .revealMap
        case "teleporters": operation = Op.activateTeleporters; witness = .teleporters
        case "kills": operation = Op.setAreaKills; witness = .areaKills(count: kills)
        default: operation = Op.takeExit; witness = .nativeOutcome
        }
        guard let scene32 = Int32(exactly: scene), let kills32 = Int32(exactly: kills) else { throw Self.invalid }
        let payload = identifier.map { Data($0.utf8) } ?? Data()
        let run = Int32(observation.runID)
        let result = try attempt(.encounter, operation: operation, value: kills32, payload: payload, target: scene32,
                                 run: run, witness: witness)
        if action == "teleporters" && Int(result.detail) == nil { throw Self.invalid }
        return try readyReply(result.observation, pid: result.pid)
    }

    private func mutation(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "action", "id"]), let identifier = params["id"] as? String else {
            throw Self.invalid
        }
        let action = params["action"] as? String
        let observation = try requireObservedRun(params["runId"])
        let catalog = try loadCatalog()
        let candidate = catalog.mutations.first { $0.choice.id == identifier }
        var allowed = false
        if let action, let candidate {
            if action == "add" {
                allowed = candidate.canAdd && !observation.mutations.contains(identifier)
            } else if action == "remove" {
                allowed = observation.mutations.contains(identifier)
            }
        }
        guard allowed, let action else {
            throw WorkerFailure("action_unavailable", "deadcells.live.actionUnavailable")
        }
        let operation: Int32 = action == "add" ? Op.addMutation : Op.removeMutation
        let run = Int32(observation.runID)
        let result = try attempt(.mutation, operation: operation, payload: Data(identifier.utf8), run: run,
                                 witness: .mutation(id: identifier, added: action == "add"))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func resetMutations(_ params: [String: Any],
                                preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        let run = Int32(observation.runID)
        let result = try attempt(.resetMutations, operation: Op.resetMutations, run: run,
                                 blockedFailure: WorkerFailure("mutation_reset_unavailable",
                                                               "deadcells.live.mutationResetUnavailable"))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func grantRune(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "profileGeneration", "runeId"]),
              let rune = params["runeId"] as? String else { throw Self.invalid }
        let catalog = try loadCatalog()
        guard catalog.items[rune] != nil,
              let ordinal = DeadCellsLiveFields.permanentRunes.firstIndex(of: rune) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let generation = Self.int(params["profileGeneration"]),
              generation == observation.permanentRunes.profileGeneration else {
            throw WorkerFailure("stale_profile", "deadcells.live.staleProfile")
        }
        guard observation.permanentRunes.grants[ordinal].available else {
            throw WorkerFailure("blocked", "deadcells.live.actionUnavailable")
        }
        let run = Int32(observation.runID)
        guard let generation32 = Int32(exactly: generation) else { throw Self.invalid }
        let result = try attempt(.grantRune, operation: Op.grantRune, value: Int32(ordinal),
                                 target: generation32, run: run,
                                 witness: .rune(profile: generation, ordinal: ordinal))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func completeCollector(_ params: [String: Any],
                                   preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "profileGeneration", "menuID", "id"]),
              let identifier = params["id"] as? String else { throw Self.invalid }
        let catalog = try loadCatalog()
        guard catalog.items[identifier] != nil else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let generation = Self.int(params["profileGeneration"]),
              generation == observation.permanentRunes.profileGeneration else {
            throw WorkerFailure("stale_profile", "deadcells.live.staleProfile")
        }
        guard let selection = observation.collectorSelection, let menu = Self.int(params["menuID"]),
              menu == selection.menuID, identifier == selection.id else {
            throw WorkerFailure("stale_scene", "deadcells.live.staleScene")
        }
        guard selection.available else { throw WorkerFailure("blocked", "deadcells.live.actionUnavailable") }
        let run = Int32(observation.runID)
        guard let generation32 = Int32(exactly: generation), let menu32 = Int32(exactly: menu) else { throw Self.invalid }
        let result = try attempt(.completeCollector, operation: Op.collectorComplete,
                                 value: generation32, payload: Data(identifier.utf8), target: menu32,
                                 run: run, witness: .collector(profile: generation, menu: menu, id: identifier))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func blueprintDiscovery(_ params: [String: Any],
                                    preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let action = params["action"] as? String
        var keys: Set<String> = ["runId", "profileGeneration", "action"]
        if action == "discover" { keys.insert("id") }
        guard let action, ["options", "discover"].contains(action), Set(params.keys) == keys else {
            throw Self.invalid
        }
        var identifier: String?
        if action == "discover" {
            guard let id = params["id"] as? String else { throw Self.invalid }
            let catalog = try loadCatalog()
            guard catalog.discoverableBlueprints.contains(where: { $0.id == id }) else { throw Self.invalid }
            identifier = id
        }
        let observation = try requireObservedRun(params["runId"])
        guard let generation = Self.int(params["profileGeneration"]),
              generation == observation.permanentRunes.profileGeneration else {
            throw WorkerFailure("stale_profile", "deadcells.live.staleProfile")
        }
        let options = observation.blueprintDiscovery ?? []
        let ordinal: Int32
        if let identifier {
            guard options.contains(identifier) else {
                throw WorkerFailure("blocked", "deadcells.live.actionUnavailable")
            }
            guard let index = DeadCellsLiveFields.discoverableBlueprints.firstIndex(of: identifier) else {
                throw Self.invalid
            }
            ordinal = Int32(index)
        } else {
            ordinal = -1
        }
        let run = Int32(observation.runID)
        guard let generation32 = Int32(exactly: generation) else { throw Self.invalid }
        let result = try attempt(.blueprintDiscovery, operation: Op.discoverBlueprint, value: ordinal,
                                 target: generation32, run: run,
                                 witness: .blueprint(profile: generation, id: identifier))
        let choices = identifier.map { chosen in options.filter { $0 != chosen } }
            ?? DeadCellsLiveObservation.detailIdentifiers(result.detail)
        var next = result.observation
        next.blueprintDiscovery = choices
        observed = next
        return try readyReply(next, pid: result.pid)
    }

    private func affix(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        let action = params["action"] as? String
        guard let action, ["add", "remove"].contains(action),
              Self.exact(params, ["runId", "action", "slot", "token", "id"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        let slot = params["slot"] as? String
        let token = Self.int(params["token"])
        let identifier = params["id"] as? String
        guard let slot, let token,
              let previous = observation.loadout.first(where: { $0.slot == slot && $0.token == token }) else {
            throw WorkerFailure("stale_item", "deadcells.live.staleItem")
        }
        let catalog = try loadCatalog()
        let affixes = catalog.affixes
        if action == "add" {
            guard let identifier, previous.compatibleAffixes.contains(identifier), affixes[identifier] != nil else {
                throw WorkerFailure("affix_unavailable", "deadcells.live.affixUnavailable")
            }
        } else {
            let known = previous.affixes + previous.inactiveAffixes
            guard let identifier, known.contains(identifier),
                  let category = affixes[identifier]?.category, category != "traits" else {
                throw WorkerFailure("affix_unavailable", "deadcells.live.affixUnavailable")
            }
        }
        guard let identifier, let slotIndex = DeadCellsLiveFields.equipmentSlots.firstIndex(of: slot) else {
            throw Self.invalid
        }
        let previousCount = (previous.affixes + previous.inactiveAffixes).filter { $0 == identifier }.count
        let operation: Int32 = action == "add" ? Op.addAffix : Op.removeAffix
        let run = Int32(observation.runID)
        guard let token32 = Int32(exactly: token) else { throw Self.invalid }
        let result = try attempt(.affix, operation: operation, value: Int32(slotIndex),
                                 payload: Data(identifier.utf8), target: token32, run: run,
                                 witness: .affix(slot: slot, token: token, itemID: previous.itemID, id: identifier,
                                                 previousCount: previousCount, added: action == "add"))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func wardrobe(_ params: [String: Any], head: Bool,
                          preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "generation", "id"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let identifier = params["id"] as? String, let generation = Self.int(params["generation"]) else {
            throw Self.invalid
        }
        let failure = WorkerFailure(head ? "head_unavailable" : "outfit_unavailable",
                                    head ? "deadcells.live.headUnavailable" : "deadcells.live.outfitUnavailable")
        let catalog = try loadCatalog()
        guard let witness = observation.wardrobeWitness else { throw failure }
        let active = DeadCellsLiveCatalog.WardrobeWitness(generation: witness.generation, outfitID: witness.outfitID,
                                                          headID: witness.headID)
        guard let selection = catalog.wardrobeChoices(witness: active, ownedDLC: Set(observation.ownedDLC),
                                                      head: head),
              selection.generation == generation, identifier != selection.currentID,
              selection.choices.contains(where: { $0.id == identifier }) else { throw failure }
        let run = Int32(observation.runID)
        guard let generation32 = Int32(exactly: generation) else { throw Self.invalid }
        let result = try attempt(head ? .head : .outfit, operation: head ? Op.head : Op.outfit, value: 1,
                                 payload: Data(identifier.utf8), target: generation32, run: run,
                                 witness: .wardrobe(head: head, id: identifier))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func makeLegendary(_ params: [String: Any],
                               preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "slot", "token"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let slot = params["slot"] as? String, let token = Self.int(params["token"]),
              let target = observation.loadout.first(where: { $0.slot == slot && $0.token == token }) else {
            throw WorkerFailure("stale_item", "deadcells.live.staleItem")
        }
        let catalog = try loadCatalog()
        let candidate = slot != "amulet" && !target.affixes.contains("Legendary")
            && catalog.legendaryCandidates.contains(target.itemID)
        guard candidate else { throw WorkerFailure("blocked", "deadcells.live.actionUnavailable") }
        guard DeadCellsLiveFields.replaceableSlots.contains(slot),
              let slotIndex = DeadCellsLiveFields.equipmentSlots.firstIndex(of: slot) else { throw Self.invalid }
        let proof = DeadCellsLiveObservation.LegendaryProof(runID: observation.runID, selected: target, loadout: observation.loadout)
        let run = Int32(observation.runID)
        guard let token32 = Int32(exactly: token) else { throw Self.invalid }
        let result = try attempt(.makeLegendary, operation: Op.makeLegendary, value: Int32(slotIndex),
                                 target: token32, run: run, legendaryProof: proof)
        return try readyReply(result.observation, pid: result.pid)
    }

    private func reforge(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "slot", "token"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let slot = params["slot"] as? String, DeadCellsLiveFields.replaceableSlots.contains(slot),
              let token = Self.int(params["token"]) else { throw Self.invalid }
        guard observation.loadout.contains(where: { $0.slot == slot && $0.token == token }) else {
            throw WorkerFailure("stale_item", "deadcells.live.staleItem")
        }
        guard let slotIndex = DeadCellsLiveFields.equipmentSlots.firstIndex(of: slot) else { throw Self.invalid }
        let run = Int32(observation.runID)
        guard let token32 = Int32(exactly: token) else { throw Self.invalid }
        let result = try attempt(.reforge, operation: Op.reforgeAffixes, value: Int32(slotIndex),
                                 target: token32, run: run)
        return try readyReply(result.observation, pid: result.pid)
    }

    private func runAction(_ params: [String: Any], method: DeadCellsLiveCommand, operation: Int32,
                           preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        let result = try attempt(method, operation: operation, run: Int32(observation.runID))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func shop(_ params: [String: Any], refresh: Bool,
                      preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "sceneId"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let scene = Self.int(params["sceneId"]), scene == observation.encounter.sceneID else {
            throw WorkerFailure("stale_scene", "deadcells.live.staleScene")
        }
        guard let scene32 = Int32(exactly: scene) else { throw Self.invalid }
        let run = Int32(observation.runID)
        let result = try attempt(refresh ? .refreshShop : .restockShop,
                                 operation: refresh ? Op.refreshShop : Op.restockShop, target: scene32,
                                 run: run)
        if refresh ? result.observation.shopReroll == nil : Int(result.detail) == nil { throw Self.invalid }
        return try readyReply(result.observation, pid: result.pid)
    }

    private func gearLevel(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "slot", "token", "level"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let level = Self.int(params["level"]), (1...50).contains(level),
              let level32 = Int32(exactly: level),
              let slot = params["slot"] as? String,
              let slotIndex = DeadCellsLiveFields.equipmentSlots.firstIndex(of: slot),
              let token = Self.int(params["token"]),
              let token32 = Int32(exactly: token) else { throw Self.invalid }
        guard observation.loadout.contains(where: { $0.slot == slot && $0.token == token }) else {
            throw WorkerFailure("stale_item", "deadcells.live.staleItem")
        }
        let result = try attempt(.gearLevel, operation: Op.setGearLevel, value: Int32(slotIndex),
                                 payload: Self.int32Payload(level32), target: token32,
                                 run: Int32(observation.runID))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func gearQuality(_ params: [String: Any], preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "slot", "token", "quality"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let quality = Self.int(params["quality"]), (0...3).contains(quality),
              let slot = params["slot"] as? String, DeadCellsLiveFields.replaceableSlots.contains(slot) else {
            throw Self.invalid
        }
        guard let token = Self.int(params["token"]),
              observation.loadout.contains(where: { $0.slot == slot && $0.token == token }) else {
            throw WorkerFailure("stale_item", "deadcells.live.staleItem")
        }
        guard let slotIndex = DeadCellsLiveFields.equipmentSlots.firstIndex(of: slot) else { throw Self.invalid }
        guard let quality32 = Int32(exactly: quality), let token32 = Int32(exactly: token) else { throw Self.invalid }
        let result = try attempt(.gearQuality, operation: Op.setGearQuality, value: Int32(slotIndex),
                                 payload: Self.int32Payload(quality32), target: token32,
                                 run: Int32(observation.runID))
        return try readyReply(result.observation, pid: result.pid)
    }

    private func spawnEquipment(_ params: [String: Any],
                                preferences: inout DeadCellsPreferences) throws -> DeadCellsLiveState {
        guard Self.exact(params, ["runId", "sceneId", "id", "level", "quality"]) else { throw Self.invalid }
        let observation = try requireObservedRun(params["runId"])
        guard let scene = Self.int(params["sceneId"]), scene == observation.encounter.sceneID else {
            throw WorkerFailure("stale_scene", "deadcells.live.staleScene")
        }
        guard let identifier = params["id"] as? String else { throw Self.invalid }
        let catalog = try loadCatalog()
        guard let candidate = catalog.equipment.first(where: { $0.choice.id == identifier }),
              candidate.dlc == nil || candidate.dlc!.isEmpty || observation.ownedDLC.contains(candidate.dlc!) else {
            throw WorkerFailure("action_unavailable", "deadcells.live.actionUnavailable")
        }
        guard let level = Self.int(params["level"]), (1...50).contains(level),
              let quality = Self.int(params["quality"]), (0...3).contains(quality) else { throw Self.invalid }
        let payload = Self.int32Payload(Int32(quality)) + Data(identifier.utf8)
        guard let level32 = Int32(exactly: level), let scene32 = Int32(exactly: scene) else { throw Self.invalid }
        let result = try attempt(.spawnEquipment, operation: Op.spawnEquipment, value: level32,
                                 payload: payload, target: scene32, run: Int32(observation.runID),
                                 witness: .spawn(id: identifier, level: level, quality: quality))
        return try readyReply(result.observation, pid: result.pid)
    }

    // MARK: - Value validation and readback

    private static func exact(_ params: [String: Any], _ keys: Set<String>) -> Bool {
        Set(params.keys) == keys
    }

    private static func int(_ raw: Any?) -> Int? {
        BackendFiles.integer(raw)
    }

    private static func bool(_ raw: Any?) -> Bool? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func number(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    private static func intSetting(_ desired: DeadCellsPreferences.Fields, _ name: String) -> Int {
        int(desired[name]) ?? 0
    }

    private static func numberSetting(_ desired: DeadCellsPreferences.Fields, _ name: String) -> Double {
        number(desired[name]) ?? 1.0
    }

    private static func boolSetting(_ desired: DeadCellsPreferences.Fields, _ name: String) -> Bool {
        DeadCellsPreferences.desiredKey(forLiveField: name).flatMap { bool(desired[$0]) } ?? false
    }

    private static func confirmValue(_ observation: DeadCellsLiveObservation, field: String,
                                     expected: DeadCellsLiveValue, before: DeadCellsLiveValue?,
                                     decimal: Bool) -> DeadCellsLiveVerdict {
        let actual = observation.fieldValue(field)
        func matches(_ value: DeadCellsLiveValue?, _ target: DeadCellsLiveValue) -> Bool {
            value?.matches(target, decimal: decimal) == true
        }
        if matches(actual, expected) { return .accepted }
        let outcome = actual == nil ? "unavailable" : (matches(before, actual!) ? "unchanged" : "different")
        if outcome == "unavailable" && field == "heroInfection" {
            return .mismatch(WorkerFailure("malaise_unavailable", "deadcells.live.malaiseUnavailable"))
        }
        if outcome == "different" {
            return .mismatch(WorkerFailure("value_adjusted", "deadcells.live.valueAdjusted",
                                           arguments: [displayText(expected), displayText(actual!)]))
        }
        return .mismatch(WorkerFailure("action_unavailable", "deadcells.live.actionUnavailable"))
    }

    /// The Host resolves module keys in presentation arguments for each language.
    private static func displayText(_ value: DeadCellsLiveValue) -> String {
        switch value {
        case .integer(let value): return String(value)
        case .number(let value): return String(value)
        case .boolean(let value): return value ? "deadcells.live.flagOn" : "deadcells.live.flagOff"
        }
    }

    private static func int32Payload(_ value: Int32) -> Data {
        var little = value.littleEndian
        return withUnsafeBytes(of: &little) { Data($0) }
    }
}
