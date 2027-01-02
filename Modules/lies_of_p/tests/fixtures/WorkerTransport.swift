import Foundation

/// A deterministic in-memory target for the real pack Worker and Core JSONL router.
/// No native helper, launch path, game files or process discovery are compiled in.
/// The trace lives only in the fixture's temporary HOME; it records actual calls
/// (rather than trusting reply content to prove that a one-shot was not replayed).
final class LiesOfPTransport: LiesOfPTransporting {
    static let bootstrap = DisabledBootstrap.self
    private var session = LiesOfPObservation(state: .notRunning)
    private var desired = LiesOfPSettings()
    private var scene = 0
    private var selectedNonce: UInt64 = 4294967300
    private var selectedCount = 4
    private var acquisitionNonce: UInt64 = 8589934596
    private var humanityPoints = 119
    private var wheelCount = 4
    private func clearCaptures() {
        session.selectedItem=nil;session.humanityCapture=nil;session.wheelCapture=nil
    }
    private var restartChecks = 0
    private var pendingCleanupReads = 0
    private var nextStatusFailure: WorkerFailure?
    private let traceFile: URL
    private let scenario: String
    private var trace: [String] = []

    init(dataDirectory: URL) throws {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        traceFile = dataDirectory.appendingPathComponent("worker-fixture-trace.txt")
        scenario = (try? String(contentsOf: dataDirectory.appendingPathComponent("worker-fixture-scenario.txt"), encoding: .utf8)) ?? ""
        switch scenario {
        case "external-debug-signed-no-record":
            session = .init(state: .available, pid: 42, preparation: .prepared,
                            buildWarnings: ["Steam build metadata unavailable; executable UUID and bundle version verified."])
        case "external-stock": session = .init(state: .signatureRequired, pid: 42, preparation: .stock)
        case "external-incompatible":
            session = .init(state: .incompatible, pid: 42, preparation: .conflict, unsupportedBuild: "9.9.9 · Steam 1")
        case "stopped-external-debug-signed-no-record": session = .init(state: .notRunning, preparation: .conflict)
        case "stopped-stock": session = .init(state: .notRunning, preparation: .stock, canPrepare: true)
        case "stopped-incompatible":
            session = .init(state: .notRunning, preparation: .conflict, unsupportedBuild: "9.9.9 · Steam 1")
        default: session = .init(state: .notRunning, preparation: .prepared, canRestore: true)
        }
        try Data().write(to: traceFile, options: .atomic)
    }

    private func record(_ event: String) {
        trace.append(event)
        // Test-owned directory. A broken trace must fail the witness, not be hidden.
        try! Data((trace.joined(separator: "\n") + "\n").utf8).write(to: traceFile, options: .atomic)
    }

    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        nil
    }

    /// Model installed pure policy independently of a current live owner.
    /// Detached discovery proves neither; an unbound menu has pure intent
    /// only, and may never acquire speed or fabricated gauges from the fixture.
    private var installed: LiesOfPEventCapabilities {
        guard session.state == .connected, scenario != "unsupported-events" else { return [] }
        if scenario == "health-only" { return .health }
        if scenario == "reinforcement-no-cap" { return .nativeIntent.subtracting(.keepReinforcementMaterials) }
        if scenario == "grindstone-no-cap" { return .nativeIntent.subtracting(.keepSpecialGrindstone) }
        return .nativeIntent
    }

    private var bound: LiesOfPEventCapabilities {
        guard session.binding != nil, session.state == .connected, scenario != "unsupported-events" else { return [] }
        if scenario == "health-only" { return .health }
        var caps = LiesOfPEventCapabilities.nativeEvents
        if scenario == "reinforcement-no-cap" { caps.remove(.keepReinforcementMaterials) }
        if scenario == "grindstone-no-cap" { caps.remove(.keepSpecialGrindstone) }
        if scenario != "acq-ordinary-mounted" && (!scenario.hasPrefix("selected-") || scenario == "selected-no-cap") {
            caps.remove(.selectedItem)
        }
        if !scenario.hasPrefix("acq-") || scenario == "acq-no-cap" { caps.subtract([.humanityIncrease,.wheelGrant]) }
        if session.weightPending || scenario == "weight-no-cap" { caps.remove(.weightPenalty) }
        return caps
    }

    private var policy: LiesOfPEventCapabilities { session.binding == nil ? installed : bound }

    private func reported() -> LiesOfPObservation {
        session.intentCapabilities = installed
        session.eventCapabilities = bound
        if !bound.contains(.weightPenalty) { session.weightActive = nil }
        session.durabilityOrdinaryVerified = bound.contains(.durability)
        // The mock never performs or observes an actual movement action.
        session.lightDashObserved = bound.contains(.lightDash) ? false : nil
        return session
    }

    private func enterScene() {
        if session.binding != nil { desired.retireUnlockedFactors() }
        session.supportsErgoLock = true
        session.ergoTarget = nil
        scene += 1
        session.binding = String(scene)
        session.activeMask = 0
        clearCaptures()
        session.health = .init(current: 20, maximum: 100)
        session.stamina = .init(current: -2, maximum: 80)
        session.fable = .init(current: 0, maximum: 300)
        session.legion = scenario == "missing-legion" ? nil : .init(current: 35, maximum: 100)
        // The partial direct durability policy needs a current verified
        // positive point balance; no weapon or a broken weapon is dormant.
        session.hasWeapon = ["eligible-durability", "zero-durability"].contains(scenario)
        session.weaponOwner = session.hasWeapon ? "101" : nil
        session.durability = session.hasWeapon ? .init(current: scenario == "zero-durability" ? 0 : 30, maximum: 50) : nil
        session.ergo = 4321
        session.level = 10
        session.nextLevelErgo = 500
        session.attributes = Array(11...16)
        var attributeRanges = Array(repeating: 9...100, count: 6)
        if scenario == "acq-ordinary-mounted" { attributeRanges[0] = 11...104 }
        session.progression = scenario == "unsaved-progression" ? nil
            : .init(level: 10...543, attributes: attributeRanges)
        session.humanity = scenario.hasPrefix("acq-") ? humanityPoints : 2
        session.humanityLevel = scenario.hasPrefix("acq-") ? LiesOfPHumanityCapture.band(for: humanityPoints) : 1
        // The fixture's verified scene retirement releases the old exact
        // target; no saved preference or pure apply can arm the new owner.
        session.weightArmed = false
        session.weightPending = false
        session.weightActive = bound.contains(.weightPenalty) ? false : nil
        measureEffects()
        if scenario == "speed-non-grid" { session.speed = Double(Float(1.105)) }
    }

    private func measureEffects(preserveSpeed: Bool = false) {
        guard session.binding != nil else { return }
        // Legion deliberately reports no active effect to exercise feedback.
        // The native speed contract requires exact setter readback, not a
        // silently accepted clamp. Attribute observations are read-only.
        session.criticalRate = bound.contains(.criticalRate) ? desired.criticalRate : nil
        session.activeMask = desired.mask & bound.rawValue & ~UInt32(8)
        if (session.durability?.current ?? 0) <= 0 { session.activeMask &= ~UInt32(16) }
        if !preserveSpeed {
            session.speed = ["acq-ordinary-mounted", "speed-float32"].contains(scenario)
                ? Double(Float(desired.speed)) : desired.speed
            session.speedOwned = desired.speed != 1
        }
        session.factorLocks = desired.factorLocks.intersection(bound)
        session.ergoGainFactor = bound.contains(.ergoGain) ? desired.ergoGain : nil
        session.damageFactor = bound.contains(.damage) ? desired.damageFactor : nil
        session.defenseFactor = bound.contains(.defense) ? desired.defenseFactor : nil
        session.movementFactor = bound.contains(.movement) ? desired.movementFactor : nil
        session.guardFactor = bound.contains(.perfectGuard) ? desired.guardFactor : nil
        session.attackSpeedFactor = bound.contains(.attackSpeed) ? desired.attackSpeedFactor : nil
        session.enemyAnimationFactor = bound.contains(.enemyAnimation) ? desired.enemyAnimationFactor : nil
        session.activeAttributes = 0
    }

    func status(passive: Bool) throws -> LiesOfPObservation {
        record(passive ? "passive" : "status")
        if session.awaitingObservation && passive {
            return .init(state: .connected, pid: session.pid, awaitingObservation: true)
        }
        if !passive, let failure = nextStatusFailure {
            nextStatusFailure = nil
            if failure.code == "observation_unavailable" { session = .init(state: .transportUnavailable, pid: session.pid) }
            else if failure.code == "not_ready" || failure.code == "runtime_not_ready" { session.awaitingObservation = true }
            throw failure
        }
        session.awaitingObservation = false
        // A passive probe returns the last confirmed same-lease observation.
        // It does not enter a scene or dispatch a native read.
        if passive, session.state == .connected { return reported() }
        clearCaptures()
        if !passive, session.state == .restartRequired {
            restartChecks += 1
            // The controlled replacement is visible only after two active probes.
            // No operation may clear the old process fence by itself.
            if restartChecks == 2 { session = .init(state: .available, pid: 43) }
        }
        if !passive, session.weightPending, scenario == "weight-cleanup-pending" {
            pendingCleanupReads += 1
            if pendingCleanupReads == 2 {
                // The fixture's external native lifecycle event now proves
                // old-row cleanup and a new ready owner. An active status
                // observes that event; no DisableAll retry caused it.
                enterScene()
                record("weight-cleanup-proven:\(session.binding!)")
            }
        }
        if !passive, scenario == "lock-replacement", session.binding == "1" { enterScene() }
        if !passive, scenario == "acq-ordinary-mounted", session.state == .connected,
           session.binding != nil {
            let nextScene = traceFile.deletingLastPathComponent().appendingPathComponent("next-scene")
            if FileManager.default.fileExists(atPath: nextScene.path) {
                try FileManager.default.removeItem(at: nextScene)
                desired.speed = 1
                enterScene()
                record("scene-speed-reset:\(session.binding!)")
            }
        }
        if session.state == .connected && session.binding == nil { enterScene() }
        return reported()
    }

    func launch() throws {
        guard session.state == .notRunning else {
            throw WorkerFailure("game_running", "host.backend.error.gameRunning", arguments: [WorkerConfiguration.displayName])
        }
        record("launch")
        // This is a normal Steam launch, whatever the installed signature/build.
        // A stopped external copy has no Trainer maintenance receipt, but
        // its independently observed live eligibility can still permit attach.
        let externallySigned = scenario == "stopped-external-debug-signed-no-record"
        let state: LiesOfPObservation.State = externallySigned ? .available
            : session.preparation == .stock ? .signatureRequired
            : session.preparation == .prepared ? .available : .incompatible
        session = .init(state: state, pid: 42, preparation: externallySigned ? .prepared : session.preparation)
    }

    func prepare(restore: Bool) throws -> LiesOfPObservation {
        record(restore ? "restore-attempt" : "prepare-attempt")
        guard session.state == .notRunning else { throw WorkerFailure("game_running", "host.workbench.quitFirst") }
        guard restore ? session.canRestore : session.canPrepare else {
            throw WorkerFailure("incompatible", "liesOfP.error.incompatible")
        }
        record(restore ? "restore-signature" : "prepare-signature")
        session = restore ? .init(state: .notRunning, preparation: .stock, canPrepare: true)
            : .init(state: .notRunning, preparation: .prepared, canRestore: true)
        return reported()
    }

    func connect(until deadline: ContinuousClock.Instant) throws -> LiesOfPObservation {
        record("connect")
        if session.state == .restartRequired {
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").aboutEarlierAction(requestID: session.earlierRequestID)
        }
        if session.state == .connected { return reported() }
        if session.state == .signatureRequired { throw WorkerFailure("attach_denied", "liesOfP.error.signatureRequired") }
        if session.state == .incompatible { throw WorkerFailure("incompatible", "liesOfP.error.incompatible") }
        guard session.state == .available else { throw WorkerFailure("not_running", "liesOfP.error.notRunning") }
        let pid = session.pid
        desired = .init()
        session = .init(state: .connected, pid: pid, preparation: .prepared)
        if ["ready-on-connect", "conflicting-active", "conflicting-attributes", "conflicting-speed", "conflicting-gain", "conflicting-damage", "conflicting-defense", "conflicting-movement", "conflicting-guard", "conflicting-attack-speed", "conflicting-enemy-animation", "conflicting-critical-rate", "unproven-ready"].contains(scenario) { enterScene() }
        if scenario == "conflicting-active" { session.activeMask = 1 }
        if scenario == "conflicting-attributes" { session.activeAttributes = 1 }
        if scenario == "conflicting-speed" { session.speed = 2; session.speedOwned = true }
        if scenario == "conflicting-gain" { session.ergoGainFactor = 2 }
        if scenario == "conflicting-damage" { session.damageFactor = 2 }
        if scenario == "conflicting-defense" { session.defenseFactor = 2 }
        if scenario == "conflicting-movement" { session.movementFactor = 2 }
        if scenario == "conflicting-guard" { session.guardFactor = 2 }
        if scenario == "conflicting-attack-speed" { session.attackSpeedFactor = 2 }
        if scenario == "conflicting-enemy-animation" { session.enemyAnimationFactor = 0.5 }
        if scenario == "conflicting-critical-rate" { session.criticalRate = 0 }
        var first = reported()
        // A verified new fake lease resets its own resident state. Never cache
        // this one-shot proof in `session` or repeat it on existing connects.
        // conflicting-active is intentionally inconsistent to test the guard.
        first.freshDefaultLease = scenario != "unproven-ready"
        return first
    }

    func apply(_ settings: LiesOfPSettings, requestID: String, preserveSpeed: Bool) throws -> LiesOfPObservation {
        precondition(session.state == .connected)
        // Any effect not advertised by this fake lease is a fixture failure,
        // independent of whether the Workbench claimed it was unavailable.
        precondition(!settings.weightPenalty && settings == settings.nativeProjection(policy))
        precondition(!preserveSpeed || settings.speed == 1)
        record("apply:\(requestID)")
        clearCaptures()
        if requestID == "unknown" {
            restartChecks = 0
            session = .init(state: .restartRequired, pid: session.pid, earlierRequestID: requestID)
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        // Refusal injection is before any durable setting is applied. The
        // explicit scenarios distinguish same lease, replacement and poison.
        switch requestID {
        case "speed-clamp":
            precondition(!preserveSpeed && settings.speed == 3)
            session.speed = 2
            session.speedOwned = true
            session.awaitingObservation = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        case "definite-invalid": throw WorkerFailure.invalid("Fixture rejected packet")
        case "definite-value": throw WorkerFailure("invalid_value", "liesOfP.error.ergoGain")
        case "definite-not-ready": throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        case "loading-write":
            session.awaitingObservation = true
            throw WorkerFailure("runtime_not_ready", "liesOfP.error.notReady")
        case "refusal-read-loading":
            nextStatusFailure = WorkerFailure("runtime_not_ready", "liesOfP.error.notReady")
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        case "refusal-replaced":
            session = .init(state: .available, pid: 43)
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        case "refusal-poisoned":
            session = .init(state: .transportUnavailable, pid: session.pid)
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        case "refusal-read-unavailable":
            nextStatusFailure = WorkerFailure("not_ready", "liesOfP.error.notReady")
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        case "refusal-read-unknown":
            nextStatusFailure = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        case "target-changed":
            session = .init(state: .available, pid: 43)
            throw WorkerFailure("target_changed", "liesOfP.error.changed")
        default: break
        }
        let priorSpeed = desired.speed
        desired = settings
        if preserveSpeed { desired.speed = priorSpeed }
        measureEffects(preserveSpeed: preserveSpeed)
        return reported()
    }

    private func checkOwner(_ binding: String, requestID: String) throws {
        // Model game-thread retirement between the last read and a command.
        if requestID == "scene-race" { enterScene() }
        guard session.state == .connected, binding == session.binding else {
            record("stale:\(requestID)")
            throw WorkerFailure("stale_action", "liesOfP.error.changed")
        }
    }

    private func releaseWeight() {
        let uncertainCleanup = ["weight-cleanup-pending", "weight-disconnect-pending"].contains(scenario)
        if uncertainCleanup && (session.weightPending || session.weightActive == true) {
            if !session.weightPending { pendingCleanupReads = 0 }
            // A known acknowledged cleanup-pending state is not an unknown
            // mutation, and not confirmation of restored native weight.
            session.weightArmed = false
            session.weightPending = true
            session.weightActive = nil
        } else {
            session.weightArmed = false
            session.weightPending = false
            session.weightActive = bound.contains(.weightPenalty) ? false : nil
        }
    }

    func setWeightPenalty(_ enabled: Bool, binding: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding, requestID: requestID)
        precondition(bound.contains(.weightPenalty) || (!enabled && session.weightArmed))
        record("weight:\(requestID):\(binding):\(enabled)")
        clearCaptures()
        if requestID == "weight-lost" {
            restartChecks = 0
            session = .init(state: .restartRequired, pid: session.pid, earlierRequestID: requestID)
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        if enabled {
            session.weightArmed = true
            session.weightPending = false
            session.weightActive = ["weight-heavy", "weight-cleanup-pending", "weight-disconnect-pending"].contains(scenario)
        } else {
            releaseWeight()
        }
        return reported()
    }

    func disableAll(requestID: String) throws -> LiesOfPObservation {
        precondition(session.state == .connected)
        record("disable-all:\(requestID)")
        switch requestID {
        case "disable-refused":
            throw WorkerFailure("not_ready", "liesOfP.error.eventUnavailable")
        case "disable-loading":
            session.awaitingObservation = true
            throw WorkerFailure("runtime_not_ready", "liesOfP.error.notReady")
        case "disable-unconfirmed":
            session.awaitingObservation = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        default: break
        }
        session.ergoTarget = nil
        clearCaptures()
        desired = .init()
        measureEffects()
        releaseWeight()
        return reported()
    }

    func queryHumanity(binding: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding,requestID:requestID)
        precondition(bound.contains(.humanityIncrease))
        clearCaptures()
        record("humanity-query:\(requestID):\(binding)")
        acquisitionNonce += 1
        let band=LiesOfPHumanityCapture.band(for:humanityPoints)!
        session.humanity=humanityPoints;session.humanityLevel=band
        session.humanityCapture = .init(points:humanityPoints,band:band,nonce:String(acquisitionNonce),savePending:false)
        return reported()
    }

    func increaseHumanity(_ amount: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding,requestID:requestID)
        precondition(bound.contains(.humanityIncrease))
        guard let capture=session.humanityCapture,capture.nonce==nonce,amount>0,amount<=capture.remaining else {
            throw WorkerFailure("stale_action","liesOfP.error.acquisitionRefresh")
        }
        clearCaptures()
        if requestID=="acq-race" {
            record("humanity-refused:\(requestID)")
            throw WorkerFailure("stale_action","liesOfP.error.changed")
        }
        record("humanity-increase:\(requestID):\(binding):\(nonce):\(amount)")
        humanityPoints += amount
        if requestID=="acq-lost" {
            restartChecks=0;session = .init(state: .restartRequired, pid: session.pid, earlierRequestID: requestID)
            throw WorkerFailure("outcome_unknown","host.backend.error.targetOutcomeUnknown")
        }
        let band=LiesOfPHumanityCapture.band(for:humanityPoints)!
        session.humanity=humanityPoints;session.humanityLevel=band
        if requestID == "acq-malformed" {
            clearCaptures()
            session.awaitingObservation = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        }
        session.humanityCapture = .init(points:humanityPoints,band:band,nonce:nil,savePending:true)
        return reported()
    }

    func queryWheel(binding: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding,requestID:requestID)
        precondition(bound.contains(.wheelGrant))
        clearCaptures()
        record("wheel-query:\(requestID):\(binding)")
        acquisitionNonce += 1
        session.wheelCapture = .init(count:wheelCount,cap:12,stored:2,nonce:String(acquisitionNonce),savePending:false)
        return reported()
    }

    func grantWheel(_ amount: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding,requestID:requestID)
        precondition(bound.contains(.wheelGrant))
        guard let capture=session.wheelCapture,capture.nonce==nonce,amount>0,amount<=capture.remaining else {
            throw WorkerFailure("stale_action","liesOfP.error.acquisitionRefresh")
        }
        clearCaptures()
        if requestID=="acq-race" {
            record("wheel-refused:\(requestID)")
            throw WorkerFailure("stale_action","liesOfP.error.changed")
        }
        record("wheel-grant:\(requestID):\(binding):\(nonce):\(amount)")
        wheelCount += amount
        if requestID=="acq-lost" {
            restartChecks=0;session = .init(state: .restartRequired, pid: session.pid, earlierRequestID: requestID)
            throw WorkerFailure("outcome_unknown","host.backend.error.targetOutcomeUnknown")
        }
        if requestID == "acq-malformed" {
            clearCaptures()
            session.awaitingObservation = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        }
        session.wheelCapture = .init(count:wheelCount,cap:capture.cap,stored:capture.stored,nonce:nil,savePending:true)
        return reported()
    }

    func querySelectedItem(binding: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding, requestID: requestID)
        precondition(bound.contains(.selectedItem))
        clearCaptures()
        record("selected-query:\(requestID):\(binding)")
        if requestID == "selected-unavailable" {
            session.selectedItem = nil
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        }
        selectedNonce += 1
        session.selectedItem = .init(rule: 18, count: selectedCount, cap: 12, stored: 2,
                                     nonce: String(selectedNonce), savePending: false)
        return reported()
    }

    func setSelectedItemCount(_ value: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding, requestID: requestID)
        precondition(bound.contains(.selectedItem))
        guard let captured = session.selectedItem, captured.nonce == nonce && (1...captured.cap).contains(value) else {
            throw WorkerFailure("stale_action", "liesOfP.error.selectedItemRefresh")
        }
        session.selectedItem = nil // one shot, no re-use even if the selection changes
        if requestID == "selected-race" {
            record("selected-refused:\(requestID)")
            throw WorkerFailure("stale_action", "liesOfP.error.changed")
        }
        record("selected-set:\(requestID):\(binding):\(nonce):\(value)")
        selectedCount = value
        if requestID == "selected-lost" {
            restartChecks = 0
            session = .init(state: .restartRequired, pid: session.pid, earlierRequestID: requestID)
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        if requestID == "selected-malformed" {
            clearCaptures()
            session.awaitingObservation = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        }
        session.selectedItem = .init(rule: captured.rule, count: value, cap: captured.cap,
                                     stored: captured.stored,
                                     nonce: nil, savePending: true)
        return reported()
    }

    func lockErgo(_ target: Int?, binding: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding, requestID: requestID)
        record("balance-lock:\(requestID):\(binding):\(target ?? -1)")
        session.ergoTarget = target
        return reported()
    }

    func setErgo(_ value: Int, binding: String, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding, requestID: requestID)
        if requestID == "gauge-race" {
            session.legion = nil
            record("refused:\(requestID)")
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        }
        record("ergo:\(requestID):\(binding):\(value)")
        clearCaptures()
        if session.ergoTarget != nil { session.ergoTarget = value }
        session.ergo = value
        if requestID == "retired-success" {
            var receipt = reported()
            receipt.retiredByLifecycle = true
            enterScene()
            session.awaitingObservation = true
            return receipt
        }
        return reported()
    }

    func setMetric(_ metric: LiesOfPMetric, to value: Int, binding: String, weaponOwner: String?, requestID: String) throws -> LiesOfPObservation {
        try checkOwner(binding, requestID: requestID)
        if metric.isDurability && weaponOwner != session.weaponOwner { throw WorkerFailure("stale_action", "liesOfP.error.changed") }
        record("metric:\(requestID):\(binding):\(metric.id):\(value)")
        clearCaptures()
        if requestID == "metric-lost" {
            restartChecks = 0
            session = .init(state: .restartRequired, pid: session.pid, earlierRequestID: requestID)
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        func moved(_ vital: LiesOfPVital?) -> LiesOfPVital? {
            vital.map { LiesOfPVital(current: value, maximum: $0.maximum) }
        }
        // An unreachable maximum leaves the existing gauge intact.
        if metric.isMaximum && requestID == "metric-skipped" {
            throw WorkerFailure("invalid_value", "liesOfP.error.maximumUnrepresentable")
        }
        func capped(_ vital: LiesOfPVital?) -> LiesOfPVital? {
            vital.map { LiesOfPVital(current: min($0.current, value), maximum: value) }
        }
        func invest(_ index: Int, _ points: Int) {
            session.attributes?[index] += points
            session.level = session.level.map { $0 + points }
        }
        switch metric {
        case .health: session.health = moved(session.health)
        case .stamina: session.stamina = moved(session.stamina)
        case .fable: session.fable = moved(session.fable)
        case .legion: session.legion = moved(session.legion)
        case .durability: session.durability = moved(session.durability)
        case .humanity: humanityPoints = value
        case .humanityLevel:
            // The native side keeps the points of the band that is already reached.
            if session.humanityLevel != value { humanityPoints = LiesOfPHumanityCapture.thresholds[value - 1] }
        case .maxHealth: session.health = capped(session.health)
        case .maxStamina: session.stamina = capped(session.stamina)
        case .maxFable: session.fable = capped(session.fable)
        case .maxLegion: session.legion = capped(session.legion)
        case .maxDurability: session.durability = capped(session.durability)
        case .level: invest(0, value - (session.level ?? value))
        case .vitality, .vigor, .capacity, .motivity, .technique, .advance:
            let index = LiesOfPSettings.attributeIDs.firstIndex(of: metric.id)!
            invest(index, value - (session.attributes?[index] ?? value))
        }
        if metric.isHumanity {
            session.humanity = humanityPoints
            session.humanityLevel = LiesOfPHumanityCapture.band(for: humanityPoints)
        }
        return reported()
    }

    func disconnect(requestID: String) throws {
        precondition(session.state == .connected)
        record("disconnect:\(requestID)")
        desired = .init()
        if session.weightArmed || session.weightPending { releaseWeight() }
        let pending = session.weightPending
        session = .init(state: .available, pid: session.pid)
        if pending { throw WorkerFailure("cleanup_pending", "liesOfP.error.weightCleanupPending") }
    }

    func close() {
        if session.state == .connected { session = .init(state: .available, pid: session.pid) }
    }
}

/// The synthetic business-logic worker never runs a native bootstrap helper.
enum DisabledBootstrap {
    static func serve(_ mode: String) -> Int32 { 64 }
}
