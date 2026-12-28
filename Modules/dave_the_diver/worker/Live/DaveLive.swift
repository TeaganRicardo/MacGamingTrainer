import CoreFoundation
import Foundation

/// Keep durable settings separate from a session's observations and one-shot edits.
final class DaveLive {
    static let unavailable = WorkerFailure("runtime_unavailable", "daveTheDiver.status.unavailable")
    static let unknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
    static let observationUnavailable = WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
    /// An earlier action's result is unknown, so this request was refused.
    static let earlierUnknown = unknown.aboutEarlierAction
    static let restartRequired = WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
    private static let notStarted = WorkerFailure("not_ready", "daveTheDiver.error.notStarted")
    private let direct: DaveDirect
    private let journal: RuntimeRecoveryJournal
    private let session: RuntimeTargetSession<DavePreferences, Snapshot>
    private let store: VersionedDocumentStore
    private let trainer: String
    private let settingsAvailable: Bool
    private var observationCurrent = false

    init(directory: URL) throws {
        // The worker's validated parent is the trainer, not the game. A PID
        // alone is insufficient after a relaunch. An unverified lifetime
        // intentionally gives only this worker access to its own settings.
        let host = getppid()
        trainer = ProcessLifetime.identify(host)?.identity.map { "\(host)/\($0)" } ?? UUID().uuidString
        direct = try DaveDirect(manifest: WorkerConfiguration.manifestURL, directory: directory)
        journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("runtime-recovery.json"),
                                         codec: DaveRecoveryJournal.format)
        store = VersionedDocumentStore(path: directory.appendingPathComponent("dave-settings.json"), versions: 1...6)
        do {
            let settings = try DavePreferences.load(store, trainer: trainer)
            session = RuntimeTargetSession(journal: journal, desired: settings)
            settingsAvailable = true
        } catch {
            // Unknown versions and unreadable files must survive unchanged.
            session = RuntimeTargetSession(journal: journal, desired: DavePreferences())
            settingsAvailable = false
        }
    }

    func close() {
        direct.close()
        session.detach()
        observationCurrent = false
    }

    private enum StatusIssue: String {
        case discovery, restart, recovery, invalidSnapshot, observation, readback
    }

    private func reply(pid: Int32? = nil, restart: Bool = false, issue: StatusIssue? = nil) -> WorkerReply {
        var payload: [String: Any] = ["connected": session.binding != nil, "liveAvailable": pid != nil,
                                      "directState": direct.state.rawValue,
                                      "liveRestartRequired": restart || direct.state == .restart]
        payload.merge(session.desired.payload) { _, latest in latest }
        payload["settingsAvailable"] = settingsAvailable
        if let issue { payload["statusIssue"] = issue.rawValue }
        if let target = direct.targetIssue {
            payload["targetIssue"] = ["key": target.presentation, "arguments": target.presentationArguments]
        }
        if pid == nil {
            payload["preparation"] = direct.observeStoppedPreparation().rawValue
            payload["canLaunch"] = direct.canLaunch
        }
        guard let pid = pid ?? direct.observedPID else {
            return WorkerReply(payload, target: ["kind": "observation"])
        }
        payload["pid"] = Int(pid)
        if observationCurrent, let snapshot = session.observed {
            payload["available"] = Self.features.filter { snapshot.available & $0.value != 0 }.keys.sorted()
            payload["active"] = Self.features.filter { snapshot.active & $0.value != 0 }.keys.sorted()
            payload["actions"] = Self.actions.filter { snapshot.available & $0.value != 0 }.keys.sorted()
            payload["values"] = snapshot.values
            payload["locks"] = snapshot.locked
            payload["readOnly"] = snapshot.readOnly
            payload["frozenFish"] = snapshot.frozenFish
            payload["removedStops"] = snapshot.removedStops
            payload["region"] = snapshot.region
            payload["releases"] = snapshot.releases
            payload["runtimeRevision"] = Int(Packet.tag)
            payload["baseRounds"] = snapshot.baseRounds
            payload["generation"] = snapshot.generation
            payload["maxWasabi"] = snapshot.maxWasabi
        }
        return WorkerReply(payload, target: ["kind": "process", "pid": Int(pid)])
    }

    // Revalidate the existing connection through the same status path.
    // Never connect, reapply settings, or enumerate saves on a scene read.
    func observeScene() -> WorkerReply {
        guard session.binding != nil else { return reply() }
        return status()
    }

    /// Keep save inventory available even on Linux, on an unsupported build,
    /// or while the native runtime is unavailable. A scan never opens a new connection.
    func status() -> WorkerReply { status(unanswered: false) }

    /// `unanswered`: the read on the existing lease did not produce a usable
    /// observation. It may be loading, or its upkeep may have invalidated the
    /// route after hot admission. Only discovery's Ping can tell. Never send
    /// another gameplay packet while classifying that failed read.
    private func status(unanswered: Bool, failedRead: (owner: ProcessLifetime, issue: StatusIssue)? = nil) -> WorkerReply {
        let active: BackendTarget? = unanswered ? nil
            : session.binding.flatMap { direct.activeBoundTarget(matching: $0.lifetime) }
        let target: BackendTarget
        if let active {
            target = active
        } else {
            guard let located = try? direct.locate() else {
                let hadSession = session.binding != nil
                close()
                return reply(issue: hadSession || failedRead != nil ? .discovery : nil)
            }
            target = located
        }
        if direct.state == .restart {
            close()
            return reply(pid: target.lifetime.pid, restart: true, issue: .restart)
        }
        if session.binding?.lifetime.same(target.lifetime) != true { close() }
        // Journal history is independent of an already verified observational
        // route. Its admission still belongs to the next mutation.
        if let owner = session.binding, !unanswered {
            var stage = StatusIssue.readback
            do {
                let snapshot = try direct.exchange(Packet().frame) {
                    stage = .invalidSnapshot
                    return try Snapshot($0, request: Packet())
                }
                stage = .observation
                observationCurrent = true
                do { try session.observe(snapshot, for: owner, verifiedReady: true) }
                catch {
                    // observe() retained the verified read but did not grant
                    // write readiness if the journal was unavailable.
                    return reply(pid: target.lifetime.pid, issue: .recovery)
                }
                try saveSettings(session.desired.forSave(snapshot.saveToken))
                return reply(pid: target.lifetime.pid)
            } catch let idle as DaveDirect.NotStarted where !idle.targetLost {
                // Keep the healthy lease, not stale numeric/action authority.
                // A later explicit read must provide a new verified baseline.
                observationCurrent = false
                if let previous = session.observed {
                    try? session.observe(previous, for: owner, verifiedReady: false)
                }
                if active != nil { return status(unanswered: true) }
                return reply(pid: target.lifetime.pid, issue: .observation)
            } catch {
                close()
                // A failed hot publication or read can see a just-closed
                // native lease without the no-start result above. Its cached
                // discovery state no longer proves the route is healthy.
                // Reclassify once; the cold path already spent its Ping budget.
                if active != nil {
                    return status(unanswered: true, failedRead: (target.lifetime, stage))
                }
                return reply(pid: target.lifetime.pid, issue: stage)
            }
        }
        let retiredIssue = failedRead.flatMap { target.lifetime.same($0.owner) ? $0.issue : nil }
        return reply(pid: target.lifetime.pid,
                     issue: retiredIssue ?? (session.binding != nil && !observationCurrent ? .observation : nil))
    }

    private func exchange(_ request: Packet) throws -> Snapshot {
        try direct.exchange(request.frame) { try Snapshot($0, request: request) }
    }

    /// Live and retained replies use the same Dave packet proof. The shared
    /// transaction owns journal ordering; the transport releases its actual ticket.
    private func exchange(_ packet: Packet, _ transaction: OnlineMailboxTransaction, method: String, requestID: String?,
                          for owner: RuntimeTargetSession<DavePreferences, Snapshot>.Binding) throws -> Snapshot {
        do {
            return try direct.exchange(packet.frame, settle: { (snapshot: Snapshot?, sequence, acknowledge) in
                let receipt = snapshot.map {
                    RuntimeTargetSession<DavePreferences, Snapshot>.OnlineReceipt.confirmed(
                        $0.receipt(method: method, requestID: requestID, sequence: sequence))
                } ?? .unconfirmed(["ackSequence": sequence])
                try self.session.settleOnline(transaction, for: owner, receipt: receipt, acknowledge: acknowledge)
            }) { try Snapshot($0, request: packet) }
        } catch let idle as DaveDirect.NotStarted {
            try session.withdrawOnline(transaction, for: owner)
            throw idle
        }
    }

    private func refused(_ idle: DaveDirect.NotStarted) -> WorkerFailure {
        guard idle.targetLost else { return Self.notStarted }
        let owner = session.binding?.lifetime
        close()
        if idle.requiresRestart {
            if let owner, let id = try? earlierRouteRequestID(for: owner, retained: idle.retainedReceiptPending) {
                return Self.unknown.aboutEarlierAction(requestID: id)
            }
            return Self.restartRequired
        }
        return Self.unavailable
    }

    /// A physical route failure is not an old, acknowledged unconfirmed action.
    /// Only a peer with a retained receipt can refer to the last completed row.
    private func earlierRouteRequestID(for owner: ProcessLifetime, retained: Bool) throws -> String? {
        if retained { return try journal.recoveryRequestID(for: owner) }
        return try journal.unresolvedRequestID(for: owner)
    }

    /// The journal did not admit a request, so nothing was sent. Only an
    /// earlier request that is still unresolved makes the outcome unknown.
    private func notAdmitted(_ error: Error, requestID: String? = nil) -> WorkerFailure {
        switch error {
        case RecoveryFailure.unknown:
            let earlier = session.binding.flatMap { journal.earlierMailboxOutcome(for: $0.lifetime, requestID: requestID) }
            if let earlier, earlier.completedUnconfirmed {
                return Self.unknown.aboutEarlierAction(requestID: earlier.requestID).asCompletedUnconfirmed
            }
            close()
            if let id = earlier?.requestID { return Self.unknown.aboutEarlierAction(requestID: id) }
            return Self.earlierUnknown
        case is RecoveryFailure:
            close()
            return Self.unavailable
        default:
            return WorkerFailure("recovery_failed", Self.notStarted.presentation, diagnostic: String(describing: error))
        }
    }

    private func requireReady(_ owner: RuntimeTargetSession<DavePreferences, Snapshot>.Binding) throws {
        guard !session.ready else { return }
        do { try journal.requireClear(owner.lifetime) } catch { throw notAdmitted(error) }
        throw notAdmitted(RecoveryFailure.lifetime)
    }

    func prepare(restore: Bool) throws -> WorkerReply {
        guard session.binding == nil else { throw Self.unavailable }
        try direct.prepare(restore: restore)
        return status()
    }

    func launch() throws -> WorkerReply {
        guard session.binding == nil else { throw Self.unavailable }
        try direct.launch()
        return WorkerReply([:], target: ["kind": "observation"])
    }

    private static let bootstrapRefusals: Set<String> = [
        "incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost",
    ]

    private static func bootstrapRefused(_ code: String, _ diagnostic: String?) -> WorkerFailure {
        switch code {
        case "attach_denied":
            return WorkerFailure("attach_denied", "daveTheDiver.error.attachDenied", diagnostic: diagnostic)
        case "runtime_not_ready":
            return WorkerFailure("not_ready", "daveTheDiver.status.waiting", diagnostic: diagnostic)
        case "incompatible":
            return WorkerFailure("incompatible", "daveTheDiver.status.incompatible", diagnostic: diagnostic)
        default:
            return WorkerFailure("runtime_unavailable", "daveTheDiver.status.unavailable", diagnostic: diagnostic)
        }
    }

    /// The Host gives up on this command and locks the game soon after
    /// `deadline`, so no step may start that could still be running then.
    func connect(until deadline: ContinuousClock.Instant) throws -> WorkerReply {
        func requireTime(_ seconds: TimeInterval) throws {
            guard ContinuousClock.now.advanced(by: .seconds(seconds)) < deadline else { throw Self.notStarted }
        }
        try requireTime(DaveDirect.rendezvousSeconds)
        let target: BackendTarget
        do {
            // Build verification can consume time too. Recheck at the actual
            // rendezvous boundary before starting a Ping.
            guard let verified = try direct.locate(beforePing: { try requireTime(DaveDirect.rendezvousSeconds) })
            else { throw Self.unavailable }
            target = verified
        } catch {
            close()
            throw (error as? WorkerFailure) ?? Self.unavailable
        }
        guard direct.state != .restart else {
            let retained = direct.retainedReceiptPending
            close()
            if let id = try earlierRouteRequestID(for: target.lifetime, retained: retained) {
                throw Self.unknown.aboutEarlierAction(requestID: id)
            }
            throw Self.restartRequired
        }
        do {
            if session.binding?.lifetime.same(target.lifetime) != true {
                close()
                let owner: RuntimeTargetSession<DavePreferences, Snapshot>.Binding
                do {
                    owner = try session.bind(target)
                    try journal.prepare(owner.lifetime, allowConfirmed: true)
                } catch { throw notAdmitted(error) }
                #if canImport(Darwin) && arch(arm64)
                if !direct.isWarmReady {
                    guard let socketPath = direct.socketPath else { throw Self.unavailable }
                    try requireTime(DaveDirect.rendezvousSeconds) // The Ping after it needs this much.
                    var diagnostic: String?
                    switch try session.bootstrapMailbox(
                        owner,
                        method: "transport.bootstrap_mailbox",
                        socketPath: socketPath,
                        deadline: deadline,
                        definiteRefusals: Self.bootstrapRefusals,
                        allowConfirmed: true,
                        current: { self.direct.currentTarget(target) },
                        dispatch: { request in
                            let reply = try DaveDirectBootstrap.handoff(request, target: target)
                            diagnostic = (reply["error"] as? [String: Any])?["diagnostic"] as? String
                            return reply
                        }
                    ) {
                    case .notSent:
                        throw Self.unavailable
                    case .refused(let code):
                        throw Self.bootstrapRefused(code, diagnostic)
                    case .unknown:
                        throw Self.unknown
                    case .released:
                        break
                    }
                    try requireTime(DaveDirect.rendezvousSeconds)
                    guard let pong = try direct.ping() else { throw Self.unavailable }
                    guard !pong.tainted else { throw Self.restartRequired }
                    guard pong.ready else { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
                }
                #endif
                try requireTime(DaveDirect.rendezvousSeconds)
                try direct.connect(to: target)
            }
            guard let owner = session.binding else { throw Self.unavailable }
            try requireTime(DaveDirect.packetSeconds)
            let snapshot = try exchange(Packet())
            try session.observe(snapshot, for: owner, verifiedReady: true, retireConfirmed: true)
            observationCurrent = true
            try requireReady(owner)
            try saveSettings(session.desired.forSave(snapshot.saveToken))
            try restoreSettings { try requireTime(DaveDirect.packetSeconds) }
            return reply(pid: target.lifetime.pid)
        } catch RecoveryFailure.unknown {
            close()
            throw Self.unknown.aboutEarlierAction(requestID: try? journal.unresolvedRequestID(for: target.lifetime))
        } catch RecoveryFailure.confirmed {
            close()
            throw Self.earlierUnknown
        } catch let idle as DaveDirect.NotStarted {
            let failure = refused(idle)
            close()
            throw failure
        } catch {
            close()
            throw (error as? WorkerFailure) ?? Self.unavailable
        }
    }

    private func restoreSettings(requireTime: () throws -> Void) throws {
        guard let owner = session.binding, session.desired != DavePreferences(), session.pending else { return }
        try requireTime()
        var admitted = false
        do {
            var result: Snapshot?
            try session.restoreIfReady(owner) { [self] settings in
                let method = "restore_desired"
                let transaction = try session.beginOnline(owner, method: method)
                admitted = true
                result = try exchange(Self.settingsPacket(settings), transaction, method: method, requestID: nil, for: owner)
            }
            if let result {
                try session.observe(result, for: owner, verifiedReady: true)
                observationCurrent = true
            }
        } catch let idle as DaveDirect.NotStarted { throw idle }
        catch let failure as WorkerFailure where failure.completedUnconfirmed { throw failure }
        catch { throw admitted ? Self.unknown : notAdmitted(error) }
        if let observed = session.observed { try saveSettings(session.desired.forSave(observed.saveToken)) }
    }

    private func saveSettings(_ settings: DavePreferences) throws {
        guard settings != session.desired else { return }
        do {
            guard settingsAvailable else { throw BackendStorageError.malformed }
            try settings.save(store, trainer: trainer)
            session.stage(settings)
        } catch { throw WorkerFailure("settings_unavailable", "daveTheDiver.status.settings") }
    }

    /// The current request never reached the game. Restore its previous
    /// desired settings, but don't hide an already-unresolved earlier action
    /// if the local store refuses the rollback.
    private func rejectUnsent(_ failure: WorkerFailure, previous: DavePreferences) throws -> Never {
        do { try saveSettings(previous) }
        catch {
            if failure.code == "outcome_unknown" && failure.earlierAction {
                let detail = [failure.diagnostic, "The desired settings could not be restored after the refused request."]
                    .compactMap { $0 }.joined(separator: "\n")
                var prior = WorkerFailure(failure.code, failure.presentation, diagnostic: detail,
                    arguments: failure.presentationArguments, recoveryPath: failure.recoveryPath)
                    .aboutEarlierAction(requestID: failure.earlierRequestID)
                prior.completedUnconfirmed = failure.completedUnconfirmed
                prior.outcomeUnknown = failure.outcomeUnknown
                prior.terminal = failure.terminal
                throw prior
            }
            throw error
        }
        throw failure
    }

    /// The Pack adapter consumes existing receipts. This does not discover
    /// processes, ping the mailbox, or sample the game again.
    var packEvidence: DavePackEvidence {
        let lifetime = session.binding?.lifetime ?? direct.observedLifetime
        // Independent durable edits cannot authorize a future native write
        // while the recovery journal is unresolved or unreadable.
        let detachedAcquisitionClear: Bool
        if session.binding == nil,
           let lifecycle = try? journal.lifecycle(bound: nil, verifiedReady: false, inFlight: nil, observing: lifetime) {
            detachedAcquisitionClear = lifecycle.recovery == .none || lifecycle.recovery == .superseded
        } else {
            detachedAcquisitionClear = false
        }
        return DavePackEvidence(owner: session.binding, snapshot: observationCurrent ? session.observed : nil, desired: session.desired,
                                settingsAvailable: settingsAvailable,
                                recovery: try? journal.describe(observing: lifetime),
                                writable: session.ready, retainedReceiptPending: direct.retainedReceiptPending,
                                liveRestartRequired: direct.state == .restart, observedPID: direct.observedPID, directState: direct.state.rawValue,
                                metricAcquisition: session.binding == nil && !detachedAcquisitionClear ? nil : direct.metricAcquisition,
                                verifiedLifetime: lifetime)
    }

    func quit(requestID: String) throws -> WorkerReply {
        let owner = session.binding
        defer { close() }
        var reset: WorkerReply?
        var resetError: Error?
        do { reset = try resetDesired() } catch { resetError = error }
        // Release the same ready owner if it still exists. The disconnect
        // path itself re-verifies the process and unresolved-request journal.
        if let owner, owner == session.binding {
            reset = try change(.disconnect, params: [:], requestID: requestID)
        }
        if let resetError { throw resetError }
        return reset!
    }

    func localCleanup(reset: Bool) throws -> WorkerReply {
        defer { close() }
        close()
        if reset { _ = try resetDesired() }
        var payload = status().payload
        if direct.observedPID != nil || direct.targetIssue != nil {
            payload["localCleanup"] = reset ? "host.backend.error.intentClearedEffectsUnconfirmed"
                                               : "host.backend.error.effectsUnconfirmed"
        }
        return WorkerReply(payload)
    }

    func resetDesired() throws -> WorkerReply {
        guard settingsAvailable else { throw WorkerFailure("settings_unavailable", "daveTheDiver.status.settings") }
        try saveSettings(DavePreferences())
        return WorkerReply(session.desired.payload, target: ["kind": "independent"])
    }

    func change(_ command: SelectedWorkerCommand, params: [String: Any], requestID: String) throws -> WorkerReply {
        let previous = session.desired
        let settings = try previous.setting(command, params)
        let resetting = command == .disableAll
        let disconnecting = command == .disconnect
        var resetFailure: Error?
        if resetting {
            do { _ = try resetDesired() } catch { resetFailure = error }
        }
        defer { if disconnecting { close() } }
        if session.binding == nil || !session.ready {
            if let resetFailure { throw resetFailure }
            if disconnecting {
                guard params.isEmpty else { throw WorkerFailure.invalid("Unsupported parameters.") }
                return try localCleanup(reset: false)
            }
            if let settings {
                if resetting { return try localCleanup(reset: true) }
                // Durable settings are independent from the blocked live route.
                try saveSettings(settings)
                return WorkerReply(settings.payload, target: ["kind": "independent"])
            }
        }
        let packet: Packet
        if let settings, command != .disableAll { packet = Self.settingsPacket(settings) }
        else { packet = try Self.packet(command, params, observed: session.observed) }
        guard let owner = session.binding, let target = try? direct.locate(),
              target.lifetime.same(owner.lifetime) else { close(); throw direct.targetIssue ?? Self.unavailable }
        if direct.state == .restart { close(); throw Self.restartRequired }
        guard direct.state == .ready else { close(); throw Self.unavailable }
        try requireReady(owner)
        // A generic text editor compares its Double display value. The game
        // consumes Float; an equivalent request must not journal/send a
        // native mutation after a verified same-owner reading.
        if let observed = session.observed {
            if command == .setValue, let field = params["field"] as? String,
               !observed.readOnly.contains(field), observed.values[field] == packet.value {
                return reply(pid: target.lifetime.pid)
            }
            if let settings, settings == previous {
                if command == .setGameSpeed, observed.values["gameSpeed"] == settings.speed {
                    return reply(pid: target.lifetime.pid)
                }
                if command == .setMultiplier, let field = params["feature"] as? String,
                   (observed.rates[field] == settings.rates[field] && observed.rates[field] != nil
                    || !settings.switches.contains(field) && observed.active & Self.features[field]! == 0) {
                    return reply(pid: target.lifetime.pid)
                }
            }
        }
        var stagedSettings = resetting ? nil : settings
        if command == .setLock, let field = params["field"] as? String {
            guard settingsAvailable else { throw WorkerFailure("settings_unavailable", "daveTheDiver.status.settings") }
            guard let observed = session.observed else { throw Self.unavailable }
            if packet.enabled {
                if let current = observed.values[field], Self.validLockValue(field, current) {
                    stagedSettings = try previous.withLock(field, value: current, owner: observed.saveToken)
                }
            } else {
                stagedSettings = try previous.withLock(field, value: nil, owner: observed.saveToken)
            }
        } else if command == .setValue, let field = params["field"] as? String, let observed = session.observed {
            stagedSettings = previous.updatingLockedValue(field, value: packet.value, owner: observed.saveToken)
        }
        if let stagedSettings { try saveSettings(stagedSettings) }
        let result: Snapshot
        // Settings are already saved, and every command is one packet.
        let receiptKey = OwnedMailboxReceiptKey(direct.nextReceiptKey, requestID: requestID, lifetime: owner.lifetime)
        let transaction: OnlineMailboxTransaction
        do {
            transaction = try session.beginOnline(owner, method: command.rawValue, requestID: requestID, receiptKey: receiptKey)
        } catch {
            let failure = notAdmitted(error, requestID: requestID)
            if resetting || disconnecting { throw failure }
            try rejectUnsent(failure, previous: previous)
        }
        do {
            result = try exchange(packet, transaction, method: command.rawValue, requestID: requestID, for: owner)
            try session.observe(result, for: owner, verifiedReady: true)
            observationCurrent = true
        } catch let idle as DaveDirect.NotStarted {
            let failure = refused(idle)
            if resetting || disconnecting { throw failure }
            try rejectUnsent(failure, previous: previous)
        } catch let failure as WorkerFailure where failure.completedUnconfirmed {
            close()
            throw failure
        } catch {
            close()
            throw Self.unknown
        }
        if disconnecting { close() }
        guard result.accepted else {
            if !resetting { try saveSettings(previous.forSave(result.saveToken)) }
            throw WorkerFailure("not_ready", command == .setItemCount ? "daveTheDiver.error.itemKept"
                                                                      : "daveTheDiver.status.waiting")
        }
        var confirmed = session.desired.forSave(result.saveToken)
        if command == .setLock, packet.enabled, let field = params["field"] as? String, let actual = result.values[field] {
            confirmed = try confirmed.withLock(field, value: actual, owner: result.saveToken)
        }
        if let resetFailure { throw resetFailure }
        try saveSettings(confirmed)
        let latest = reply(pid: target.lifetime.pid)
        var payload = latest.payload
        switch command {
        // The game may keep a different count. Report that one, not the request.
        case .setItemCount:
            payload["itemUpdate"] = ["store": params["store"]!, "item": packet.first, "count": result.results[1]]
        case .waterCrops, .ripenCrops, .breedFish: payload["changed"] = result.results[0]
        default: break
        }
        return WorkerReply(payload, target: latest.target)
    }

    /// Read every owned item once. The names and groups ship with the App.
    func observeItems() throws -> WorkerReply {
        guard let owner = session.binding, let target = try? direct.locate(),
              target.lifetime.same(owner.lifetime) else { close(); throw direct.targetIssue ?? Self.unavailable }
        if direct.state == .restart { close(); throw Self.restartRequired }
        guard direct.state == .ready else { close(); throw Self.unavailable }
        do {
            let asked = session.observed
            let counts = try direct.exchange(Packet.counts.frame) { try ItemCounts($0) }
            // The counts name no save, but the game observed the loaded one with them. A status that
            // still has the same token and generation shows that they are the observed save's.
            let latest = try exchange(Packet())
            observationCurrent = true
            do { try session.observe(latest, for: owner, verifiedReady: true) }
            catch { return reply(pid: target.lifetime.pid, issue: .recovery) }
            try saveSettings(session.desired.forSave(latest.saveToken))
            guard let asked, latest.generation == asked.generation, latest.saveToken == asked.saveToken else {
                return reply(pid: target.lifetime.pid)
            }
            return WorkerReply(["items": counts.stores], target: ["kind": "process", "pid": Int(target.lifetime.pid)])
        } catch let idle as DaveDirect.NotStarted {
            if idle.targetLost { throw refused(idle) }
            // No counts yet. The next eligible Host observation may request them again.
            return reply(pid: target.lifetime.pid)
        } catch {
            close()
            throw Self.observationUnavailable
        }
    }

    /// Settle a lost worker's request from the game's retained receipt. Warm
    /// attach only.
    func recoverOutcome(requestID: String) throws -> Bool {
        #if canImport(Darwin)
        guard session.binding == nil, let target = try direct.running() else { return false }
        return try journal.recoverOutcome(target.lifetime, requestID: requestID, acquire: { _ in
            try direct.recoveryLease(target)
        }, mayReleaseUnconfirmed: { row, receipt in
            // Exact native sequence and compatible packet echo, but not
            // sufficient to prove the requested effect.
            return receipt.status == 0 && Snapshot.carriesRetainedReceipt(receipt.bytes, method: row.method)
        }, prove: { row, receipt in
            Snapshot.provenRetainedReceipt(receipt.bytes, method: row.method, requestID: requestID,
                                           sequence: receipt.key.sequence)
        })
        #else
        return false
        #endif
    }
}
