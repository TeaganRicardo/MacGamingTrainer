import CoreFoundation
import Foundation

/// A single verified endpoint for the target selected by HadesPresence.
/// Construction must not bootstrap. A false Ping means absent, never tainted,
/// incompatible or timed out. Close releases local resources only.
protocol HadesDirectMailbox: AnyObject {
    var socketPath: String { get }
    func ping(_ path: String, owner: ProcessLifetime, deadline: ContinuousClock.Instant) throws -> Bool
    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any]
    func configure(_ id: String, features: HadesPreferences.Fields,
                   deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt
    func status(_ id: String, resuming: Bool, deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt
    func currentSpeed(journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double?
    func send(_ id: String, method: String, values: [String: Any],
              deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt
    func setSpeed(_ value: Double, journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double
    /// The key of the next command's receipt.
    var nextReceiptKey: MailboxRetainedKey? { get }
    /// A separate lease on a mailbox already in the game, only to settle a lost
    /// worker's receipt. Nil without a healthy mailbox.
    func recoveryLease() throws -> (any RetainedReceiptLease)?
    func close() throws
}

extension HadesDirectMailbox {
    var nextReceiptKey: MailboxRetainedKey? { nil }
    func recoveryLease() throws -> (any RetainedReceiptLease)? { nil }
}

final class HadesWorkerSession {
    enum ClockSample {
        case unobserved, observed(Double), verificationFailed
    }

    // nil on a reply means the command did not sample the clock. A real
    // .unobserved sample, unlike nil, invalidates the previous readback.
    private var lastClock: ClockSample = .unobserved
    private var resetSpeedOnClose = false
    private var pendingPreferences: HadesPreferences.Fields?

    // A valid acknowledged observation is still useful for diagnostics, but
    // cannot authorize another edit until an explicit Connect rereads both sides.
    private let lockRecovery: HadesLockRecovery
    var lockPersistenceFailure: WorkerFailure? { lockRecovery.failure(for: owner.lifetime) }

    func finishLockRecoveryAfterConnect(preferences: HadesPreferences.Fields, store: VersionedDocumentStore,
                                        deadline: ContinuousClock.Instant) throws {
        guard let failure = lockPersistenceFailure else { return }
        // The acknowledged status must agree with the stored lock map, not
        // just have a valid shape. Also reject a document changed during Connect.
        guard let row = observation, row.hasLoadedResources, row.hasValidLocks,
              let live = try? HadesPreferences.resourceLocks(row.fields["resourceLocks"]),
              let saved = try HadesPreferences.existing(from: store),
              (saved as NSDictionary).isEqual(to: preferences),
              live == (try HadesPreferences.resourceLocks(saved["resourceLocks"])),
              connection.isCurrent(deadline: deadline, current: current) else { throw failure }
        try connection.requireClear()
        lockRecovery.reconcile(owner.lifetime)
    }

    private let owner: BackendTarget
    private let mailbox: any HadesDirectMailbox
    private let journal: RuntimeRecoveryJournal
    private let connection: HadesColdConnect
    var observation: HadesColdConnect.Observation? { connection.observed }
    let metricLease = UUID()

    init(_ owner: BackendTarget, mailbox: any HadesDirectMailbox, journal: RuntimeRecoveryJournal,
         lockRecovery: HadesLockRecovery) {
        self.lockRecovery = lockRecovery
        self.owner = owner
        self.mailbox = mailbox
        self.journal = journal
        connection = HadesColdConnect(journal: journal)
    }

    func matches(_ process: HadesPresence.Observation) -> Bool {
        guard let target = process.verifiedTarget else { return false }
        return target.lifetime.same(owner.lifetime) && target.executable.url == owner.executable.url
    }

    private func current() -> ProcessLifetime? {
        let pid = owner.lifetime.pid
        guard let lifetime = ProcessLifetime.identify(pid), lifetime.same(owner.lifetime),
              let path = TrainerTargetExecutable.path(for: pid),
              TrainerTargetExecutable(path).url == owner.executable.url else { return nil }
        return lifetime
    }

    func start(preferences: HadesPreferences.Fields, deadline: ContinuousClock.Instant) throws -> ClockSample {
        let box = mailbox
        try connection.connect(owner, socketPath: box.socketPath, deadline: deadline,
            current: current, bootstrap: box.bootstrap, verifiedPing: { path, lifetime in
                try box.ping(path, owner: lifetime, deadline: deadline)
            }, configure: { id in
                try box.configure(id, features: HadesPreferences.residentFeatures(preferences), deadline: deadline)
            }, validateConfigure: { $0.hasResidentPreferences && $0.matchesMetricConfiguration(preferences) },
            resume: { id in try box.status(id, resuming: true, deadline: deadline) })
        pendingPreferences = preferences
        return try readyClock(deadline: deadline)
    }

    func refresh(preferences: HadesPreferences.Fields, deadline: ContinuousClock.Instant) throws -> ClockSample {
        var resuming = false
        try connection.status(deadline: deadline, current: current, renew: { [self] in
            // A save load can replace Lua while the verified native peer stays
            // alive. Rebind only that peer, never attach to the game again.
            try mailbox.close()
            guard try mailbox.ping(mailbox.socketPath, owner: owner.lifetime, deadline: deadline) else {
                throw WorkerFailure("not_connected", "hades.error.notConnected")
            }
            resuming = true
            pendingPreferences = preferences
        }) { id in
            try mailbox.status(id, resuming: resuming, deadline: deadline)
        }
        return try readyClock(deadline: deadline)
    }

    // Restore durable intent once, after the first playable observation.
    // A worker restart can rejoin a resident with older settings.
    private func readyClock(deadline: ContinuousClock.Instant) throws -> ClockSample {
        // Don't restore a stale profile before checking the acknowledged state.
        if lockPersistenceFailure != nil { pendingPreferences = nil }
        guard let settings = pendingPreferences, connection.ready, let observed = observation,
              observed.hasResidentPreferences else { return try readClock(deadline: deadline) }
        pendingPreferences = nil
        let expected = HadesPreferences.residentFeatures(settings)
        let actual = observed.fields["features"] as? NSDictionary
        let mode: SelectedWorkerCommand = actual?.isEqual(to: expected) == true ? .connect : .loadProfile
        _ = try connection.applyResidentPreferences(mode, desired: settings, deadline: deadline, current: current) {
            try self.mailbox.send($0, method: $1, values: $2, deadline: deadline)
        }
        let sample = try readClock(deadline: deadline)
        if case .observed(let value) = sample, let desired = (settings["gameSpeed"] as? NSNumber)?.doubleValue {
            // A changed speed belongs to the lease that wrote it, and the game
            // resets it only for that lease's worker. Write a matching speed
            // too, so this lease owns the reset if its worker exits.
            // Until that write succeeds, close still resets the speed seen here.
            resetSpeedOnClose = value != 1
            if desired != 1 || value != 1 {
                return try setSpeed(desired, deadline: deadline)
            }
        }
        return sample
    }

    // Both paths above have accepted and acknowledged a fresh observation.
    // No clock sampling on passive reads, error projection or failed ACK.
    private func readClock(deadline: ContinuousClock.Instant) throws -> ClockSample {
        guard connection.ready else { return .unobserved }
        guard connection.isCurrent(deadline: deadline, current: current) else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        try connection.requireClear()
        do {
            let value = try mailbox.currentSpeed(journal: journal, deadline: deadline)
            return value.map(ClockSample.observed) ?? .unobserved
        } catch let failure as WorkerFailure where failure.code == "time_warp_verify_failed" {
            // The status and lease remain valid. Do not promote the rejected
            // scalar or the desired setting to an effective speed.
            return .verificationFailed
        }
    }

    func reply(_ process: HadesPresence.Observation, desiredSpeed: Double, clock: ClockSample? = nil,
               deadline: ContinuousClock.Instant) throws -> WorkerReply {
        guard matches(process), connection.isCurrent(deadline: deadline, current: current),
              let observed = connection.observed, !observed.ready || connection.ready else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        // A new receipt may have arrived since the observation was accepted.
        // Never overwrite it with a cached connected projection.
        try connection.requireClear()
        let reply = observed.sceneReply()
        var state = reply.payload
        var features = state["features"] as? HadesPreferences.Fields ?? [:]
        // Saved locks are restored with the first ready Hero. Until a save is loaded, show what will be restored.
        if !observed.hasLoadedResources, let locks = pendingPreferences?["resourceLocks"] { state["resourceLocks"] = locks }
        var speed = HadesPreferences.unobservedSpeed(desiredSpeed)
        // Only reuse evidence after the owner, observation and journal checks.
        if !connection.ready { lastClock = .unobserved }
        else if let clock { lastClock = clock }
        switch clock ?? lastClock {
        case .unobserved: break
        case .observed(let value):
            speed["actual"] = HadesPreferences.speedCoefficient(value)
            speed["active"] = Float(value) != 1
        case .verificationFailed:
            speed["errorPresentation"] = "host.timeWarp.error.verifyFailed"
            speed["errorArguments"] = [String(format: "%g", desiredSpeed), "-"]
        }
        features["gameSpeed"] = speed
        state["features"] = features
        state["heroReady"] = connection.ready
        state["version"] = process.version
        state["releaseMetadataWarnings"] = process.warnings ?? []
        state["recovery"] = try journal.describe(observing: owner.lifetime) as Any? ?? NSNull()
        return WorkerReply(state, target: reply.target)
    }

    /// Explicit Disconnect differs from transport retirement: disable the
    /// resident plan, but leave its durable preferences for the next Connect.
    /// The existing journal admits this write and fences every uncertain result.
    func disconnect() throws {
        pendingPreferences = nil
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            _ = try connection.applyResidentPreferences(.disableAll, desired: HadesPreferences.defaults,
                                                        deadline: deadline, current: current) { id, method, values in
                try self.mailbox.send(id, method: method, values: values, deadline: deadline)
            }
        } catch let failure as WorkerFailure where failure.code == "effects_unconfirmed" {
            // The resident receipt was authenticated and acknowledged. Its
            // known incomplete release doesn't prevent an independent clock
            // reset on the same healthy lease.
            try close()
            throw failure
        } catch {
            // Closing the lease is still necessary. Never follow a failed
            // resident reset with a new speed write on an unverified route.
            connection.detach()
            try? mailbox.close()
            throw error
        }
        try close()
    }

    func close(allowSpeedReset: Bool = true) throws {
        defer { connection.detach() }
        if allowSpeedReset && resetSpeedOnClose && current() != nil {
            do {
                // Losing a scene can invalidate the observation before close.
                // The process lease and durable journal still own this reset.
                do { try journal.requireClear(owner.lifetime) }
                catch { throw HadesColdConnect.refusal(error, by: journal, for: owner.lifetime) }
                let actual = try mailbox.setSpeed(1, journal: journal, deadline: .now.advanced(by: .seconds(8)))
                guard actual == 1 else {
                    throw WorkerFailure("effects_unconfirmed", "host.backend.error.effectsUnconfirmed")
                }
            } catch {
                try? mailbox.close()
                throw error
            }
        }
        do { try mailbox.close() }
        catch { throw WorkerFailure("detach_failed", "hades.error.disconnectFailed", diagnostic: String(describing: error)) }
    }
}

extension HadesWorkerSession {
    private func setSpeed(_ value: Double, deadline: ContinuousClock.Instant) throws -> ClockSample {
        try connection.requireClear()
        // A failed write must not leave the earlier speed looking verified.
        lastClock = .unobserved
        let actual: Double
        do {
            actual = try mailbox.setSpeed(value, journal: journal, deadline: deadline)
        } catch let failure as WorkerFailure where failure.code == "time_warp_verify_failed" {
            lastClock = .verificationFailed
            throw failure
        }
        resetSpeedOnClose = actual != 1
        return .observed(actual)
    }

    func change(_ action: SelectedWorkerCommand, params: [String: Any], requestID: String,
                catalog: HadesCatalog, store: VersionedDocumentStore, desired: HadesPreferences.Fields?,
                deadline: ContinuousClock.Instant) throws -> ClockSample? {
        // Cancel the durable enable intent before checking the native route.
        // If storage failed, still attempt to remove effects when admitted.
        var saveFailure: Error?
        if action == .disableAll, let desired {
            pendingPreferences = nil
            do { try HadesPreferences.save(desired, to: store) } catch { saveFailure = error }
        }
        let saveLock = action == .lockResource && (params["resource"] as? String).map(HadesPreferences.resources.contains) == true
        guard connection.isCurrent(deadline: deadline, current: current),
              connection.ready || desired != nil || action == .setResource || saveLock else {
            throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
        }
        try connection.requireClear()
        func send(_ id: String, _ method: String, _ values: [String: Any]) throws -> HadesColdConnect.Receipt {
            try mailbox.send(id, method: method, values: values, deadline: deadline)
        }
        if let desired {
            let speedOnly = action == .setFeature && params["feature"] as? String == "gameSpeed"
            if action == .loadProfile && !connection.ready {
                // Locks and Hero-owned effects wait for a playable scene.
                pendingPreferences = desired
                return try setSpeed((desired["gameSpeed"] as! NSNumber).doubleValue, deadline: deadline)
            }
            var incompleteResidentCleanup = false
            if action == .loadProfile || action == .disableAll {
                do {
                    _ = try connection.applyResidentPreferences(action, desired: desired, deadline: deadline,
                                                                  current: current, dispatch: send)
                } catch let failure as WorkerFailure where action == .disableAll && failure.code == "effects_unconfirmed" {
                    incompleteResidentCleanup = true
                }
            } else if !speedOnly {
                var values = params
                if action == .setFeature, let key = params["feature"] as? String {
                    values["feature"] = HadesPreferences.aliases.first { $0.value == key }?.key ?? key
                    values["value"] = desired[key]
                    if HadesPreferences.metricFeatures.contains(key) {
                        values["metricEnabled"] = desired[HadesPreferences.metricGate(key)]
                    }
                }
                _ = try connection.perform(action.rawValue, scope: .session, requestID: requestID, deadline: deadline, current: current,
                    validate: { row in
                        guard row.hasResidentPreferences else { return false }
                        guard action == .setFeature, let key = params["feature"] as? String else { return true }
                        if HadesPreferences.metricFeatures.contains(key) {
                            return row.matchesMetricConfiguration(desired, names: [key])
                        }
                        if let metric = HadesPreferences.metricFeatures.first(where: { HadesPreferences.metricGate($0) == key }) {
                            return row.matchesMetricConfiguration(desired, names: [metric])
                        }
                        return true
                    }, dispatch: { try send($0, action.rawValue, values) })
            }
            var sample: ClockSample?
            if speedOnly || action == .disableAll || action == .loadProfile {
                guard let speed = desired["gameSpeed"] as? NSNumber else { throw BackendStorageError.malformed }
                sample = try setSpeed(speed.doubleValue, deadline: deadline)
                if action == .disableAll, let sample, case .observed(let actual) = sample, actual != 1 {
                    throw WorkerFailure("effects_unconfirmed", "host.backend.error.intentClearedEffectsUnconfirmed")
                }
            }
            if let saveFailure { throw saveFailure }
            if incompleteResidentCleanup {
                throw WorkerFailure("effects_unconfirmed", "host.backend.error.intentClearedEffectsUnconfirmed")
            }
            if action == .disableAll, let failure = lockPersistenceFailure {
                // Use the existing reset only. Its success does not replace
                // the requirement for an explicit fresh Connect.
                guard let row = observation, row.hasValidLocks,
                      let locks = try? HadesPreferences.resourceLocks(row.fields["resourceLocks"]), locks.isEmpty,
                      let saved = try HadesPreferences.existing(from: store),
                      (saved as NSDictionary).isEqual(to: desired) else { throw failure }
            }
            if action != .disableAll && action != .loadProfile {
                try HadesPreferences.save(desired, to: store)
            }
            if pendingPreferences != nil { pendingPreferences = desired }
            return sample
        }
        switch action {
        case .setResource:
            _ = try connection.editPermanentResource(params: params, requestID: requestID, preferences: store,
                                                       deadline: deadline, current: current, dispatch: send)
        case .setValue, .gainResource:
            _ = try connection.heroValueAction(action, params: params, requestID: requestID, preferences: store,
                                                deadline: deadline, current: current, dispatch: send)
        case .lockVital, .lockResource, .lockRerolls:
            try changeLock(action, params: params, requestID: requestID, store: store, deadline: deadline)
        case .spawnReward, .generateFishing, .generateChaosGate, .generateChamberObject,
             .applyWorldExit, .cancelWorldExit, .applyWorldOccurrence, .cancelWorldOccurrence:
            _ = try connection.roomChoice(action, params: params, requestID: requestID, catalog: catalog,
                                          nextReceiptKey: mailbox.nextReceiptKey,
                                          deadline: deadline, current: current) { try send($0, action.rawValue, $1) }
        case .addTrait, .updateTrait, .removeTrait, .setTraitUses, .expireTrait, .refreshTrait,
             .addChaosPair, .applyAspect, .openSellTraits:
            _ = try connection.traitAction(action, params: params, requestID: requestID, catalog: catalog,
                                           deadline: deadline, current: current) { id, step in
                switch step {
                case .submit(let command, let values): return try send(id, command.rawValue, values)
                case .poll:
                    Thread.sleep(forTimeInterval: 0.016)
                    return try send(id, "trait_command_result", [:])
                }
            }
        default: throw WorkerFailure.invalid("Unknown connected action")
        }
        // The gameplay receipt has already been acknowledged. A separate
        // clock read must not turn a confirmed action into an apparent failure.
        if pendingPreferences != nil { pendingPreferences = try? HadesPreferences.load(from: store) }
        return nil
    }

    private func changeLock(_ action: SelectedWorkerCommand, params: [String: Any], requestID: String,
                            store: VersionedDocumentStore, deadline: ContinuousClock.Instant) throws {
        guard let previous = observation else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        guard let flag = params["locked"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw invalid }
        let locked = flag.boolValue
        if action == .lockResource, let name = params["resource"] as? String, name != "Money" {
            _ = try connection.changePermanentLock(resource: name, locked: locked,
                expectedOwner: params["expectedResourceOwner"] as? String, requestID: requestID,
                preferences: store, deadline: deadline, current: current, onPersistenceFailure: { failure in
                    // The acknowledged edit is not an outstanding game request.
                    // Retire stale profile restoration without replay or rollback.
                    self.pendingPreferences = nil
                    self.lockRecovery.record(failure, for: self.owner.lifetime)
                }) {
                try self.mailbox.send($0, method: $1, values: $2, deadline: deadline)
            }
            return
        }
        var preferences = try HadesPreferences.load(from: store)
        let key: String
        switch action {
        case .lockVital:
            guard params["vital"] as? String == "health" else { throw invalid }
            key = "healthLock"
        case .lockRerolls:
            guard !locked || preferences["infiniteRerolls"] as? Bool == false else { throw invalid }
            key = "rerollsLock"
        case .lockResource:
            guard params["resource"] as? String == "Money",
                  !locked || preferences["infiniteMoney"] as? Bool == false else { throw invalid }
            key = "moneyLock"
        default: throw invalid
        }
        guard let target = params["target"] as? [String: Any], previous.metricTargetMatches(target) else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        let result = try connection.perform(action.rawValue, requestID: requestID, deadline: deadline, current: current,
            validate: { $0.hasValidLocks && $0.metricTargetMatches(target) &&
                HadesPreferences.matchesRawLock(key, locked: locked, receipt: $0.fields) },
            dispatch: { try self.mailbox.send($0, method: action.rawValue, values: params, deadline: deadline) })
        preferences[key] = locked ? result.fields[key] : NSNull()
        try HadesPreferences.save(preferences, to: store)
    }
}
