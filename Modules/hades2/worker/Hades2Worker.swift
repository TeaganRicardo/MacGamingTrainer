import CoreFoundation
import Foundation

typealias SelectedWorkerAdapter = Hades2Worker

final class Hades2Worker: WorkerAdapter {
    typealias Object = [String: Any]
    static let actionFields = Hades2PublishedState.actionFields
    private let presence: Hades2Presence
    private let connection: Hades2Connection?
    private let provider: (any Hades2SessionProviding)?
    private let preparation: Hades2Preparation?
    private enum Session {
        case waiting(Hades2Connection.Candidate)
        case observed(Hades2SnapshotReader)
        case restartRequired(ProcessLifetime)
    }
    private var session: Session?
    private var reader: Hades2SnapshotReader? {
        if case .observed(let reader) = session { return reader }
        return nil
    }
    private var latest: Hades2Presence.Snapshot? {
        if case .waiting(let candidate) = session {
            return .init(owner: candidate.owner, state: Hades2Presence.waiting(candidate.owner),
                         connectionLost: false, tainted: false)
        }
        if case .restartRequired(let owner) = session {
            return .init(owner: owner, state: ["pid": owner.pid, "hasCurrentRuntimeObservations": false],
                         connectionLost: true, tainted: true)
        }
        return reader?.latest
    }
    typealias Saves = (worker: WorkerSave<Hades2SaveCodec>, codec: Hades2SaveCodec)
    private let saves: Saves?
    private let profiles: Hades2Profiles?
    private var errorState: WorkerReply?
    private var committedShortcuts: Any?
    private var preferenceApplyError: String?
    private var timeWarpSpeed: Double?
    private var timeWarpPID: Int32?
    private var timeWarpError: Object?
    private var previous: Object?

    // Keep the published snapshot by value. Untouched collections share the resident's
    // immutable storage. A replay is not a fresh baseline for the next patch.
    private func publish(_ reply: WorkerReply, full: Bool, retainsSpeedReceipt: Bool = false) -> WorkerReply {
        if reply.payload["connected"] == nil { previous = nil; return reply }
        defer { previous = reply.payload }
        guard !full, let previous else { return reply }
        let changed = Hades2PublishedState.delta(reply.payload, previous: previous,
                                                 retainsSpeedReceipt: retainsSpeedReceipt)
        return WorkerReply(changed, target: reply.target)
    }

    func replyReplayed() { previous = nil }

    init(reader: Hades2SnapshotReader?, presence: Hades2Presence, saves: Saves? = nil, profiles: Hades2Profiles? = nil,
         connection: Hades2Connection? = nil, provider: (any Hades2SessionProviding)? = nil,
         preparation: Hades2Preparation? = nil) {
        self.connection = connection
        self.provider = provider
        self.preparation = preparation
        self.presence = presence
        self.profiles = profiles
        self.saves = saves
        session = reader.map(Session.observed)
    }

    private func configuration(_ action: SelectedWorkerCommand, _ params: Object) throws -> WorkerReply {
        guard let profiles else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
        do {
            switch action {
            case .scan: return try profiles.refresh(presence)
            case .disconnect: return profiles.disconnected()
            case .runtimeReset: return profiles.observation() // No resident generation to reset.
            default: return try profiles.run(action, params)
            }
        } catch {
            previous = nil
            errorState = profiles.observation()
            throw error
        }
    }

    private var desiredGameSpeed: Double {
        Hades2DesiredReconciler.number(profiles?.values["gameSpeed"]) ?? 1.0
    }

    private func invalidateTimeWarpObservation(markDirty: Bool) {
        timeWarpSpeed = nil
        timeWarpPID = nil
        timeWarpError = nil
        if markDirty { profiles?.runtimeDirty = true }
    }

    private func timeWarpErrorPayload(_ failure: WorkerFailure) -> Object {
        ["presentation": failure.presentation, "arguments": failure.presentationArguments]
    }

    private func observeGameSpeed(reader: Hades2SnapshotReader) throws {
        guard reader.supportsTimeWarp && reader.allowsTimeWarp else { return }
        let pid = reader.latest.owner.pid
        if timeWarpPID == pid && timeWarpSpeed != nil { return }
        do {
            let actual = try reader.currentSpeed()
            timeWarpSpeed = actual
            timeWarpPID = pid
            timeWarpError = nil
            if abs(actual - desiredGameSpeed) > 1e-6 {
                profiles?.runtimeDirty = true
            }
        } catch let failure as WorkerFailure {
            profiles?.runtimeDirty = true
            timeWarpError = timeWarpErrorPayload(failure)
            throw failure
        }
    }

    @discardableResult
    private func applyGameSpeed(reader: Hades2SnapshotReader, value: Double, requestID: String? = nil) throws -> Double {
        do {
            let actual = try reader.setSpeed(value, requestID: requestID)
            timeWarpSpeed = actual
            timeWarpPID = reader.latest.owner.pid
            timeWarpError = nil
            return actual
        } catch let failure as WorkerFailure {
            timeWarpError = timeWarpErrorPayload(failure)
            throw failure
        }
    }

    private func projectConnected(
        _ reply: WorkerReply,
        owner: ProcessLifetime? = nil,
        includeApplyError: Bool = true,
        includeRecovery: Bool = true
    ) -> WorkerReply {
        guard let profiles else { return reply }
        let overlaid = profiles.overlay(
            onto: reply.payload,
            presence: includeRecovery ? presence : nil,
            observing: owner ?? latest?.owner,
            timeWarpSpeed: timeWarpSpeed,
            timeWarpError: timeWarpError,
            preferenceApplyError: includeApplyError ? preferenceApplyError : nil
        )
        return WorkerReply(overlaid, target: reply.target)
    }

    private func connectedErrorState(reader: Hades2SnapshotReader, failure: WorkerFailure) -> WorkerReply? {
        if let state = projectError(reader.resourceError(failure, presence: presence)) {
            return state
        }
        guard profiles != nil, let raw = reader.lastRawState else { return nil }
        return projectConnected(WorkerReply(raw, target: ["kind": "process", "pid": reader.latest.owner.pid]),
                                owner: reader.latest.owner)
    }

    private func projectError(_ reply: WorkerReply?) -> WorkerReply? {
        guard let reply else { return nil }
        guard let profiles else { return reply }
        return WorkerReply(
            profiles.overlay(onto: reply.payload, presence: presence, observing: latest?.owner,
                             timeWarpSpeed: timeWarpSpeed, timeWarpError: timeWarpError,
                             preferenceApplyError: preferenceApplyError),
            target: reply.target
        )
    }

    private func reconcilePreferences(reader: Hades2SnapshotReader, observed: Object, forceFull: Bool) throws -> WorkerReply {
        guard let profiles else {
            return WorkerReply(observed, target: ["kind": "process", "pid": reader.latest.owner.pid])
        }
        try reader.requireUsable()
        if profiles.persistenceDirty {
            try profiles.saveCurrent()
        }
        let speedTarget = desiredGameSpeed
        try observeGameSpeed(reader: reader)
        var speedConfirmed = !reader.supportsTimeWarp || (timeWarpSpeed.map { abs($0 - speedTarget) <= 1e-6 } ?? false)
        if reader.supportsTimeWarp && reader.allowsTimeWarp && (forceFull || !speedConfirmed) {
            do {
                let actual = try applyGameSpeed(reader: reader, value: speedTarget)
                speedConfirmed = abs(actual - speedTarget) <= 1e-6
            } catch let failure as WorkerFailure {
                if failure.code != "time_warp_unsupported" || reader.isTainted {
                    throw failure
                }
                try reader.requireUsable()
                speedConfirmed = false
            }
        }
        let capabilities = observed["capabilities"] as? Object
        guard (capabilities?["setFeature"] as? NSNumber) === kCFBooleanTrue else {
            profiles.runtimeDirty = true
            return projectConnected(WorkerReply(observed, target: ["kind": "process", "pid": reader.latest.owner.pid]))
        }
        let calls = Hades2DesiredReconciler.executableCalls(desired: profiles.values, observed: observed, forceFull: forceFull)
        var after = observed
        let executedBatch = !calls.isEmpty
        if executedBatch {
            let reply = try reader.reconcile(calls: calls)
            after = reply.payload
        }
        let outcome = Hades2DesiredReconciler.evaluate(desired: profiles.values, after: after, executedBatch: executedBatch)
        if !outcome.normalizedVitalLocks.isEmpty {
            try profiles.updateNormalizedVitalLocks(outcome.normalizedVitalLocks)
        }
        if outcome.confirmed && speedConfirmed {
            profiles.runtimeDirty = false
            preferenceApplyError = nil
        } else {
            profiles.runtimeDirty = true
        }
        return projectConnected(WorkerReply(after, target: ["kind": "process", "pid": reader.latest.owner.pid]))
    }

    private func finishStatusObservation(reader: Hades2SnapshotReader, reply: WorkerReply) throws -> WorkerReply {
        guard let profiles else { return reply }
        if reader.lastGenerationReset {
            invalidateTimeWarpObservation(markDirty: true)
        }
        if !profiles.initialized && !profiles.isWriteBlocked {
            try profiles.adoptFromRuntime(reply.payload)
        }
        try observeGameSpeed(reader: reader)
        if profiles.isPreferenceDirty {
            return try reconcilePreferences(reader: reader, observed: reply.payload, forceFull: false)
        }
        return projectConnected(reply, owner: reader.latest.owner)
    }

    private func admit(_ candidate: Hades2Connection.Candidate, deferred: Bool = false) throws -> WorkerReply {
        do {
            if deferred {
                try candidate.requireLease()
                if provider != nil { candidate.clearConnectDeadline() }
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                return publish(projectConnected(waiting, owner: candidate.owner), full: true)
            }
            let accepted = try candidate.firstStatus()
            session = .observed(accepted.reader)
            let projected = try finishStatusObservation(reader: accepted.reader, reply: accepted.reply)
            return publish(projected, full: true)
        } catch let failure as WorkerFailure where provider != nil && failure.code == "waiting" {
            // A live game still loading its Lua tables keeps its verified lease
            // in waiting/loading state instead of dropping the connection.
            do {
                try candidate.requireLease()
                candidate.clearConnectDeadline()
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                return publish(projectConnected(waiting, owner: candidate.owner), full: true)
            } catch {
                try retire()
                if (error as? WorkerFailure)?.code == "restart_required" { session = .restartRequired(candidate.owner) }
                errorState = profiles?.observation()
                throw error
            }
        } catch {
            try retire()
            if (error as? WorkerFailure)?.code == "restart_required" { session = .restartRequired(candidate.owner) }
            errorState = profiles?.observation()
            throw error
        }
    }

    private func retire() throws {
        previous = nil
        invalidateTimeWarpObservation(markDirty: false)
        let owner: ProcessLifetime
        do {
            switch session {
            case .waiting(let candidate):
                owner = candidate.owner
                try candidate.discard()
            case .observed(let reader):
                owner = reader.latest.owner
                try reader.close()
            case .restartRequired, nil: return
            }
            session = nil
        } catch {
            session = .restartRequired(owner)
            throw WorkerFailure("restart_required", "hades2.error.restartRequired", diagnostic: String(describing: error))
        }
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        // The Host stops waiting at this command's contract timeout, counted from
        // when it dispatched the request, which may be well before it arrived
        // here. Leave a second for the reply itself.
        Hades2Mailbox.requestDeadline = SelectedWorkerCommand(rawValue: request.command).map {
            command -> ContinuousClock.Instant in
            let received = ContinuousClock.now
            var remaining = Duration.seconds(command.timeout)
            if let deadline = request.deadline {
                let now = BackendRequestDeadline.now()
                remaining = min(remaining, .nanoseconds(Int64(clamping: deadline > now ? deadline - now : 0)))
            }
            return received.advanced(by: remaining - .seconds(1))
        }
        defer { Hades2Mailbox.requestDeadline = nil }
        if request.command.hasPrefix("core.save."), let saves {
            errorState = nil
            replyReplayed()
            defer { saves.codec.finishRequest() }
            return try saves.worker.service.managementReply(request.command, fields: request.params)
        }
        let reply = try dispatch(request.command, params: request.moduleParameters(), requestID: request.id)
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile:
            return OfflineProfileMetadataResponse(reply: reply)
        case .loadProfile: return MixedWorkerManagementResponse(reply: reply, layout: .profileLoad)
        case .diagnostics: return MixedWorkerManagementResponse(reply: reply, layout: .flatDiagnostics)
        default: return reply.wireResponse
        }
    }

    func dispatch(_ command: String, params: Object, requestID: String) throws -> WorkerReply {
        errorState = nil
        if let saves, command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            replyReplayed()
            defer { saves.codec.finishRequest() }
            return WorkerReply(try saves.worker.hades2(command, params: params))
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure("invalid_request", "hades2.error.invalidCommand", diagnostic: "Unknown command.")
        }
        if action == .connect, connection != nil || provider != nil {
            for key in ["probeRuntime", "recoverLostAttach"] {
                if let value = params[key], (value as? NSNumber) !== kCFBooleanTrue, (value as? NSNumber) !== kCFBooleanFalse {
                    throw WorkerFailure("invalid_request", "hades2.error.\(key)Boolean")
                }
            }
            let activeConnection: Hades2Connection
            let target: BackendTarget
            if let connection {
                target = connection.peer.target
                switch session {
                case .waiting, .observed: throw WorkerFailure.invalid("Already connected")
                case .restartRequired(let owner):
                    guard target.lifetime.replaces(owner) else {
                        throw WorkerFailure("restart_required", "hades2.error.restartRequired")
                    }
                    session = nil
                case nil: break
                }
                activeConnection = connection
            } else {
                guard let provider, let profiles else {
                    throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
                }
                switch session {
                case .waiting(let candidate):
                    if try presence.observedApplication()?.lifetime.same(candidate.owner) == true {
                        throw WorkerFailure.invalid("Already connected")
                    }
                    try retire()
                case .observed(let currentReader):
                    if try presence.observedApplication()?.lifetime.same(currentReader.latest.owner) == true {
                        throw WorkerFailure.invalid("Already connected")
                    }
                    try retire()
                case .restartRequired, nil: break
                }
                do {
                    (activeConnection, target) = try provider.prepare(presence: presence, profiles: profiles)
                } catch {
                    previous = nil
                    errorState = profiles.observation()
                    throw error
                }
                if case .restartRequired(let owner) = session {
                    guard target.lifetime.replaces(owner) else {
                        previous = nil
                        errorState = profiles.observation()
                        throw WorkerFailure("restart_required", "hades2.error.restartRequired")
                    }
                    session = nil
                }
            }
            previous = nil
            let candidate: Hades2Connection.Candidate
            do { candidate = try activeConnection.prepare(target) }
            catch let failure as WorkerFailure where failure.code == "restart_required" {
                // The peer can require restart before a lease exists. Keep the
                // same owner fence as a lost acknowledgement or failed release.
                session = .restartRequired(target.lifetime)
                profiles?.refreshRecovery(from: presence)
                errorState = profiles?.observation()
                throw failure
            } catch {
                profiles?.refreshRecovery(from: presence)
                errorState = profiles?.observation()
                throw error
            }
            profiles?.refreshRecovery(from: presence)
            profiles?.runtimeDirty = true
            session = .waiting(candidate)
            return try admit(candidate, deferred: params["probeRuntime"] as? Bool == false)
        }
        switch action {
        case .prepare, .restore:
            guard let preparation, let profiles else {
                throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
            }
            switch session {
            case .waiting, .observed:
                throw WorkerFailure("invalid_request", "hades2.error.disconnectBeforePrepare",
                                    diagnostic: "Disconnect and quit the game before this operation.")
            case .restartRequired, nil: break
            }
            previous = nil
            do {
                let info = action == .prepare
                    ? try preparation.prepare(presence: presence, scan: profiles.scan)
                    : try preparation.restore(presence: presence, scan: profiles.scan)
                let refreshed = try profiles.refresh(presence)
                var payload = refreshed.payload
                payload["operation"] = info
                return publish(WorkerReply(payload, target: refreshed.target), full: true)
            } catch {
                errorState = profiles.observation()
                throw error
            }
        case .launch:
            guard let preparation, let profiles else {
                throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
            }
            previous = nil
            do {
                try preparation.launch()
                return try publish(profiles.refresh(presence), full: true)
            } catch {
                errorState = profiles.observation()
                throw error
            }
        case .connect:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Connect provider is unavailable in this diagnostic fixture.")
        case .disconnect where session != nil:
            guard let last = latest else { throw WorkerFailure("restart_required", "hades2.error.restartRequired") }
            try retire()
            profiles?.runtimeDirty = true
            if last.connectionLost || last.tainted { session = .restartRequired(last.owner) }
            var state = last.projected(disconnected: true) ?? [:]
            state["pid"] = last.owner.pid
            state["connected"] = false
            state["hasCurrentRuntimeObservations"] = false
            state["status"] = last.connectionLost || last.tainted ? "restart_required" : "disconnected"
            let reply = WorkerReply(state, target: ["kind": "process", "pid": last.owner.pid])
            return publish(projectConnected(reply, owner: last.owner, includeApplyError: false), full: true)
        case .disconnect:
            return try publish(configuration(action, params), full: true)
        case .runtimeReset where session == nil:
            return try publish(configuration(action, params), full: true)
        case .scan:
            let refreshed = try configuration(.scan, params)
            let boundOwner: ProcessLifetime?
            switch session {
            case .waiting(let candidate): boundOwner = candidate.owner
            case .observed(let currentReader): boundOwner = currentReader.latest.owner
            case .restartRequired, nil: boundOwner = nil
            }
            if let boundOwner {
                if try presence.observedApplication()?.lifetime.same(boundOwner) != true {
                    try retire()
                    profiles?.runtimeDirty = true
                    return publish(refreshed, full: true)
                }
                if let snapshot = latest, var live = snapshot.projected() {
                    for key in ["version", "warnings", "warningArguments", "steamBuild", "runtimeImageRequired", "recovery"] {
                        if let value = refreshed.payload[key] { live[key] = value }
                    }
                    if snapshot.connectionLost || snapshot.tainted || presence.recovery(observing: boundOwner) != nil {
                        live["status"] = "restart_required"
                    }
                    let reply = WorkerReply(live, target: ["kind": "process", "pid": boundOwner.pid])
                    return publish(projectConnected(reply, owner: boundOwner), full: true)
                }
            }
            if case .restartRequired(let owner) = session,
               try presence.observedApplication()?.lifetime.same(owner) == true {
                var payload = refreshed.payload
                payload["status"] = "restart_required"
                return publish(WorkerReply(payload, target: ["kind": "process", "pid": owner.pid]), full: true)
            }
            return publish(refreshed, full: true)
        case .reloadPreferences:
            guard let profiles else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            profiles.reload()
            if let reader, let raw = reader.lastRawState {
                let reply = WorkerReply(raw, target: ["kind": "process", "pid": reader.latest.owner.pid])
                return publish(projectConnected(reply, owner: reader.latest.owner), full: true)
            }
            if case .waiting(let candidate) = session {
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                return publish(projectConnected(waiting, owner: candidate.owner), full: true)
            }
            return publish(profiles.observation(), full: true)
        case .resetDesired:
            guard let profiles else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            do {
                try profiles.commit(Hades2Preferences.applying(.resetDesired, [:], to: profiles.values))
                profiles.runtimeDirty = true
            } catch {
                previous = nil
                errorState = profiles.observation()
                throw error
            }
            if let reader {
                if try presence.observedApplication()?.lifetime.same(reader.latest.owner) != true {
                    try retire()
                    return publish(profiles.disconnected(refreshRecoveryFrom: presence), full: true)
                }
                if let raw = reader.lastRawState {
                    let reply = WorkerReply(raw, target: ["kind": "process", "pid": reader.latest.owner.pid])
                    return publish(projectConnected(reply, owner: reader.latest.owner), full: true)
                }
            }
            if case .waiting(let candidate) = session {
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                return publish(projectConnected(waiting, owner: candidate.owner), full: true)
            }
            return publish(profiles.observation(), full: true)
        case .setDesired, .setBoonRarityDesired, .setGatheringDesired, .setChaosGateDesired:
            let speedChange = action == .setDesired && params["feature"] as? String == "gameSpeed"
            // Only speed shortcuts opt in. Ordinary edits retain the existing
            // sparse shape, including old same-value durable write receipts.
            let retainsSpeedReceipt = speedChange && Hades2CommandValidation.boolValue(params["includeSpeedReceipt"]) == true
            guard let reader else {
                if case .waiting(let candidate) = session, let profiles {
                    let next = try Hades2Preferences.applying(action, params, to: profiles.values)
                    try profiles.commit(next)
                    profiles.runtimeDirty = true
                    let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                              target: ["kind": "process", "pid": candidate.owner.pid])
                    return publish(projectConnected(waiting, owner: candidate.owner), full: false, retainsSpeedReceipt: retainsSpeedReceipt)
                }
                return try publish(configuration(action, params), full: false, retainsSpeedReceipt: retainsSpeedReceipt)
            }
            guard let profiles else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            let wasDirty = profiles.runtimeDirty
            let next: Object
            do {
                next = try Hades2Preferences.applying(action, params, to: profiles.values)
                try profiles.commit(next)
            } catch {
                previous = nil
                errorState = reader.lastRawState.map {
                    projectConnected(WorkerReply($0, target: ["kind": "process", "pid": reader.latest.owner.pid]), owner: reader.latest.owner)
                } ?? profiles.observation()
                throw error
            }
            profiles.runtimeDirty = true
            let pid = reader.latest.owner.pid
            if speedChange {
                let targetSpeed = desiredGameSpeed
                if reader.supportsTimeWarp && reader.allowsTimeWarp {
                    do {
                        _ = try applyGameSpeed(reader: reader, value: targetSpeed, requestID: requestID)
                        profiles.runtimeDirty = wasDirty
                        preferenceApplyError = nil
                    } catch let failure as WorkerFailure {
                        if reader.hasConnectionError || ["outcome_unknown", "restart_required"].contains(failure.code) {
                            previous = nil
                            errorState = connectedErrorState(reader: reader, failure: failure) ?? profiles.observation()
                            throw failure
                        }
                        preferenceApplyError = failure.diagnostic ?? failure.presentation
                    }
                }
                let base = reader.lastRawState ?? Hades2Presence.waiting(reader.latest.owner)
                return publish(projectConnected(WorkerReply(base, target: ["kind": "process", "pid": pid]),
                                                owner: reader.latest.owner), full: false, retainsSpeedReceipt: retainsSpeedReceipt)
            }
            guard (reader.latestCapabilities["setFeature"] as? NSNumber) === kCFBooleanTrue else {
                let base = reader.lastRawState ?? Hades2Presence.waiting(reader.latest.owner)
                return publish(projectConnected(WorkerReply(base, target: ["kind": "process", "pid": pid]), owner: reader.latest.owner), full: false)
            }
            let residentCommand: String
            let residentParams: Object
            switch action {
            case .setDesired:
                let feature = params["feature"] as! String
                residentCommand = "set_feature"
                residentParams = ["feature": feature, "value": next[feature]!]
            case .setBoonRarityDesired:
                residentCommand = "set_boon_rarity"
                residentParams = next["boonRarity"] as! Object
            case .setGatheringDesired:
                residentCommand = "set_gathering_probabilities"
                residentParams = ["probabilities": next["gatheringProbabilities"] as! Object]
            case .setChaosGateDesired:
                residentCommand = "set_chaos_gate_probability"
                residentParams = ["probability": next["chaosGateProbability"]!]
            default:
                preconditionFailure("Unexpected desired action")
            }
            do {
                let rawReply = try reader.mutate(command: residentCommand, params: residentParams, requestID: nil, strictReceipt: false)
                profiles.runtimeDirty = wasDirty
                preferenceApplyError = nil
                return publish(projectConnected(rawReply, owner: reader.latest.owner), full: false)
            } catch let failure as WorkerFailure {
                if failure.code == "resident_generation_missing" { invalidateTimeWarpObservation(markDirty: true) }
                // Only a definite refusal is an inline error of a saved setting. The
                // Host must see an unknown result as a failure to stop further writes.
                if action == .setDesired && !reader.hasConnectionError
                    && !["outcome_unknown", "restart_required"].contains(failure.code) {
                    preferenceApplyError = failure.diagnostic ?? failure.presentation
                    let base = reader.lastRawState ?? Hades2Presence.waiting(reader.latest.owner)
                    var overlaid = profiles.overlay(onto: base, presence: presence, observing: reader.latest.owner,
                                                    timeWarpSpeed: timeWarpSpeed, timeWarpError: timeWarpError,
                                                    preferenceApplyError: preferenceApplyError)
                    if failure.code == "waiting" { overlaid["status"] = "waiting" }
                    else if failure.code == "disconnected" { overlaid["status"] = "disconnected"; overlaid["connected"] = false }
                    return publish(WorkerReply(overlaid, target: ["kind": "process", "pid": pid]), full: false)
                }
                previous = nil
                errorState = connectedErrorState(reader: reader, failure: failure) ?? profiles.observation()
                throw failure
            }
        case .loadProfile where reader != nil:
            guard let reader, let profiles else {
                throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
            }
            previous = nil
            let loaded: (name: Any, shortcuts: Any, profiles: [Object])
            do {
                loaded = try profiles.loadProfileForConnected(params["name"])
            } catch {
                errorState = reader.lastRawState.map {
                    projectConnected(WorkerReply($0, target: ["kind": "process", "pid": reader.latest.owner.pid]), owner: reader.latest.owner)
                } ?? profiles.observation()
                throw error
            }
            committedShortcuts = loaded.shortcuts
            do {
                let observed = try reader.status()
                let reconciled = try reconcilePreferences(reader: reader, observed: observed.payload, forceFull: true)
                committedShortcuts = nil
                var payload = reconciled.payload
                payload["loadedProfile"] = loaded.name
                payload["shortcuts"] = loaded.shortcuts
                payload["profiles"] = loaded.profiles
                return WorkerReply(payload, target: reconciled.target)
            } catch let failure as WorkerFailure {
                errorState = connectedErrorState(reader: reader, failure: failure) ?? profiles.observation()
                throw failure
            }
        case .loadProfile:
            if case .waiting(let candidate) = session, let profiles {
                previous = nil
                let loaded: (name: Any, shortcuts: Any, profiles: [Object])
                do {
                    loaded = try profiles.loadProfileForConnected(params["name"])
                } catch {
                    let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                              target: ["kind": "process", "pid": candidate.owner.pid])
                    errorState = projectConnected(waiting, owner: candidate.owner)
                    throw error
                }
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                var payload = projectConnected(waiting, owner: candidate.owner).payload
                payload["loadedProfile"] = loaded.name
                payload["shortcuts"] = loaded.shortcuts
                payload["profiles"] = loaded.profiles
                return WorkerReply(payload, target: ["kind": "process", "pid": candidate.owner.pid])
            }
            previous = nil
            return try configuration(action, params)
        case .listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile:
            previous = nil
            return try configuration(action, params)
        case .disableAll:
            return try dispatchDisableAll(params)
        case .diagnostics:
            previous = nil
            guard let profiles, let saves else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            return profiles.scan.diagnostics(
                installation: saves.codec.installation,
                service: saves.worker.service,
                liveRefresh: reader.map { activeReader in
                    {
                        let raw = try activeReader.status()
                        if activeReader.lastGenerationReset {
                            self.invalidateTimeWarpObservation(markDirty: true)
                        }
                        return self.projectConnected(raw, owner: activeReader.latest.owner).payload
                    }
                }
            )
        case .observeStatus, .runtimeReset:
            previous = nil
            if action == .runtimeReset {
                reader?.invalidateGeneration()
                invalidateTimeWarpObservation(markDirty: true)
            }
            let observed = try presence.observeSnapshot(latest)
            return observed.matched
                ? projectConnected(observed.reply, owner: latest?.owner, includeRecovery: false)
                : observed.reply
        case .status:
            if case .waiting(let candidate) = session { return try admit(candidate) }
            guard let reader else {
                previous = nil
                errorState = profiles?.disconnected(refreshRecoveryFrom: presence)
                throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
            }
            var observedRaw: WorkerReply?
            do {
                let raw = try reader.status()
                observedRaw = raw
                let projected = try finishStatusObservation(reader: reader, reply: raw)
                return publish(projected, full: true)
            } catch let failure as WorkerFailure {
                previous = nil
                if let disconnected = reader.disconnectedStatus(failure) {
                    do { try retire() }
                    catch let release as WorkerFailure {
                        errorState = projectError(reader.statusError(release, presence: presence))
                        throw release
                    }
                    profiles?.runtimeDirty = true
                    errorState = projectError(disconnected)
                } else {
                    errorState = projectError(reader.statusError(failure, presence: presence))
                        ?? (observedRaw != nil ? connectedErrorState(reader: reader, failure: failure) : nil)
                }
                throw failure
            }
        case .catalog:
            guard let generation = params["generation"] as? String,
                  let reply = try reader?.catalog(generation) else {
                return WorkerReply([:], target: ["kind": "observation"])
            }
            return reply
        case .setResource, .lockResource, .setVital, .lockVital, .setCounter,
             .lockBiomeTime, .setStat, .setElement, .lockElement, .setRerolls, .lockRerolls,
             .spawnReward, .acquireChaosPair, .openSellTraits,
             .setTraitLevel, .setTraitRarity, .setTraitRemainingUses,
             .expireTrait, .removeTrait, .advanceTraitLifecycle, .openSpecialChoice,
             .generateGathering, .generateChaosGate, .generateChamberFacility, .matureGarden,
             .applyWorldOccurrence, .cancelWorldOccurrence, .applyWorldExit, .cancelWorldExit:
            return try dispatchConnectedValueCommand(action, params: params, requestID: requestID)
        case .saveEditorInventory, .saveEditorOpen, .saveEditorTarget, .saveEditorQuery,
             .saveEditorDetail, .saveEditorStage, .saveEditorUnstage, .saveEditorReview,
             .saveEditorCancel, .saveEditorApply, .saveEditorClose,
             .saveEditorPreviewRecovery, .saveEditorConfirmRecovery:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Save Editor service is unavailable in this diagnostic fixture.")
        }
    }

    private func dispatchDisableAll(_ params: Object) throws -> WorkerReply {
        var teardownPersistenceError: Error?
        if let profiles {
            do {
                try profiles.commit(Hades2Preferences.applying(.resetDesired, [:], to: profiles.values))
                profiles.runtimeDirty = true
            } catch {
                teardownPersistenceError = error
            }
        }
        if let attachedRaw = params["attachedPid"] {
            let attachedPID = BackendFiles.integer(attachedRaw)
            let matchesAttached: Bool
            switch session {
            case .observed(let currentReader):
                if let attachedPID,
                   Int(currentReader.latest.owner.pid) == attachedPID,
                   !currentReader.hasConnectionError,
                   try presence.observedApplication()?.lifetime.same(currentReader.latest.owner) == true {
                    matchesAttached = true
                } else {
                    matchesAttached = false
                }
            case .waiting(let candidate):
                if let attachedPID,
                   Int(candidate.owner.pid) == attachedPID,
                   try presence.observedApplication()?.lifetime.same(candidate.owner) == true {
                    matchesAttached = true
                } else {
                    matchesAttached = false
                }
            case .restartRequired, nil:
                matchesAttached = false
            }
            guard matchesAttached else {
                previous = nil
                if let currentReader = reader, let raw = currentReader.lastRawState {
                    errorState = projectConnected(
                        WorkerReply(raw, target: ["kind": "process", "pid": currentReader.latest.owner.pid]),
                        owner: currentReader.latest.owner
                    )
                } else if case .waiting(let candidate) = session {
                    let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                              target: ["kind": "process", "pid": candidate.owner.pid])
                    errorState = projectConnected(waiting, owner: candidate.owner)
                } else {
                    errorState = profiles?.disconnected(refreshRecoveryFrom: presence)
                }
                throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
            }
        }
        var activeReader = reader
        if activeReader == nil {
            if case .waiting(let candidate) = session {
                do {
                    let accepted = try candidate.firstStatus()
                    session = .observed(accepted.reader)
                    activeReader = accepted.reader
                } catch let failure as WorkerFailure where failure.code == "waiting" {
                    do {
                        try candidate.requireLease()
                        if provider != nil { candidate.clearConnectDeadline() }
                        let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                                  target: ["kind": "process", "pid": candidate.owner.pid])
                        let projected = projectConnected(waiting, owner: candidate.owner, includeApplyError: false)
                        if let teardownPersistenceError {
                            previous = nil
                            errorState = projected
                            throw teardownPersistenceError
                        }
                        return publish(projected, full: true)
                    } catch let leaseError {
                        try retire()
                        if (leaseError as? WorkerFailure)?.code == "restart_required" {
                            session = .restartRequired(candidate.owner)
                        }
                        previous = nil
                        errorState = profiles?.observation()
                        throw leaseError
                    }
                } catch let failure {
                    try retire()
                    if (failure as? WorkerFailure)?.code == "restart_required" {
                        session = .restartRequired(candidate.owner)
                    }
                    previous = nil
                    errorState = profiles?.observation()
                    throw failure
                }
            } else {
                guard let profiles else {
                    throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
                }
                if let provider {
                    let refreshed = try profiles.refresh(presence)
                    if profiles.scan.pid == nil {
                        var state = refreshed.payload
                        state["connected"] = false
                        state["status"] = "not_running"
                        if let teardownPersistenceError {
                            previous = nil
                            errorState = WorkerReply(state, target: refreshed.target)
                            throw teardownPersistenceError
                        }
                        return publish(WorkerReply(state, target: refreshed.target), full: true)
                    }
                    let (conn, target) = try provider.prepare(presence: presence, profiles: profiles)
                    let candidate = try conn.prepare(target)
                    profiles.refreshRecovery(from: presence)
                    session = .waiting(candidate)
                    do {
                        let accepted = try candidate.firstStatus()
                        session = .observed(accepted.reader)
                        activeReader = accepted.reader
                    } catch let failure as WorkerFailure where failure.code == "waiting" {
                        do {
                            try candidate.requireLease()
                            candidate.clearConnectDeadline()
                            let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                                      target: ["kind": "process", "pid": candidate.owner.pid])
                            let projected = projectConnected(waiting, owner: candidate.owner, includeApplyError: false)
                            if let teardownPersistenceError {
                                previous = nil
                                errorState = projected
                                throw teardownPersistenceError
                            }
                            return publish(projected, full: true)
                        } catch let leaseError {
                            try retire()
                            if (leaseError as? WorkerFailure)?.code == "restart_required" {
                                session = .restartRequired(candidate.owner)
                            }
                            previous = nil
                            errorState = profiles.observation()
                            throw leaseError
                        }
                    } catch let failure {
                        try retire()
                        if (failure as? WorkerFailure)?.code == "restart_required" {
                            session = .restartRequired(candidate.owner)
                        }
                        previous = nil
                        errorState = profiles.observation()
                        throw failure
                    }
                } else {
                    previous = nil
                    errorState = profiles.disconnected(refreshRecoveryFrom: presence)
                    throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
                }
            }
        }
        guard let activeReader else {
            throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
        }
        if !activeReader.allowsTimeWarp {
            do {
                _ = try activeReader.status()
            } catch let failure as WorkerFailure where failure.code == "waiting" {
                let waiting = WorkerReply(Hades2Presence.waiting(activeReader.latest.owner),
                                          target: ["kind": "process", "pid": activeReader.latest.owner.pid])
                let projected = projectConnected(waiting, owner: activeReader.latest.owner, includeApplyError: false)
                if let teardownPersistenceError {
                    previous = nil
                    errorState = projected
                    throw teardownPersistenceError
                }
                return publish(projected, full: true)
            } catch let failure as WorkerFailure {
                previous = nil
                if let disconnected = activeReader.disconnectedStatus(failure) {
                    do { try retire() }
                    catch let release as WorkerFailure {
                        errorState = projectError(activeReader.statusError(release, presence: presence))
                        throw release
                    }
                    profiles?.runtimeDirty = true
                    errorState = projectError(disconnected)
                } else {
                    errorState = projectError(activeReader.statusError(failure, presence: presence))
                        ?? connectedErrorState(reader: activeReader, failure: failure)
                        ?? profiles?.observation()
                }
                throw failure
            }
        }
        var teardownSpeedError: WorkerFailure?
        if activeReader.supportsTimeWarp && activeReader.allowsTimeWarp {
            do {
                _ = try applyGameSpeed(reader: activeReader, value: 1.0)
            } catch let failure as WorkerFailure {
                teardownSpeedError = failure
            }
        }
        do {
            let reply = try activeReader.mutate(command: "disable_all", params: [:], requestID: nil, strictReceipt: false)
            let projected = projectConnected(reply, owner: activeReader.latest.owner, includeApplyError: false)
            if let teardownSpeedError {
                previous = nil
                errorState = projected
                throw teardownSpeedError
            }
            if let teardownPersistenceError {
                previous = nil
                errorState = projected
                throw teardownPersistenceError
            }
            profiles?.runtimeDirty = false
            preferenceApplyError = nil
            return publish(projected, full: true)
        } catch let failure as WorkerFailure {
            if failure.code == "resident_generation_missing" { invalidateTimeWarpObservation(markDirty: true) }
            previous = nil
            errorState = connectedErrorState(reader: activeReader, failure: failure)
                ?? profiles?.observation()
            throw failure
        }
    }

    private func dispatchConnectedValueCommand(
        _ action: SelectedWorkerCommand,
        params: Object,
        requestID: String
    ) throws -> WorkerReply {
        var validatedParams: Object?
        do {
            // An invalid request does not probe or retire the current observation.
            let mutation = try Hades2CommandValidation.valueMutation(action, params: params, requestID: requestID)
            let validated = mutation.params
            validatedParams = validated
            guard let reader else {
                throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
            }
            let rawReply: WorkerReply
            if action == .setResource && profiles == nil {
                rawReply = try reader.setResource(
                    validated["resource"] as! String,
                    amount: BackendFiles.integer(validated["amount"])!,
                    requestID: requestID
                )
            } else {
                if !reader.allowsTimeWarp {
                    _ = try reader.status()
                }
                rawReply = try reader.mutate(
                    command: action.rawValue,
                    params: mutation.wireParams,
                    requestID: mutation.requestID,
                    strictReceipt: action == .setResource,
                    allowedOutcomes: action == .setResource ? ["completed", "failed"] : ["completed", "opened", "accepted", "failed", "outcome_unknown"]
                )
            }
            if let profiles,
               profiles.captureCommandPreferences(command: action.rawValue, params: validated, decoded: rawReply.payload) {
                try profiles.saveCurrent()
            }
            return publish(projectConnected(rawReply, owner: reader.latest.owner), full: false)
        } catch let failure as WorkerFailure {
            if failure.code == "resident_generation_missing" { invalidateTimeWarpObservation(markDirty: true) }
            previous = nil
            if let reader {
                if let profiles,
                   ["action_observation_failed", "restart_required"].contains(failure.code),
                   let captured = reader.consumeFailedActionCapture(),
                   (!captured.observationError
                       || (Hades2DesiredReconciler.bool(captured.decoded["applied"]) == true
                           && Hades2DesiredReconciler.bool(captured.decoded["duplicate"]) == false)),
                   profiles.captureCommandPreferences(
                       command: action.rawValue,
                       params: validatedParams ?? params,
                       decoded: captured.decoded
                   ) {
                    try? profiles.saveCurrent()
                }
                errorState = connectedErrorState(reader: reader, failure: failure)
            } else {
                errorState = failure.code == "disconnected"
                    ? profiles?.disconnected(refreshRecoveryFrom: presence)
                    : profiles?.observation()
            }
            throw failure
        }
    }

    /// Only a fresh worker, before it binds the game, settles what its lost
    /// predecessor left unknown. It attaches warm and resends nothing.
    func recoverOutcome(requestID: String) throws -> Bool {
        errorState = nil
        previous = nil
        guard session == nil else { return false }
        let connection: Hades2Connection
        let target: BackendTarget
        if let fixed = self.connection {
            (connection, target) = (fixed, fixed.peer.target)
        } else if let provider, let profiles {
            (connection, target) = try provider.prepare(presence: presence, profiles: profiles)
        } else {
            return false
        }
        defer { profiles?.refreshRecovery(from: presence) }
        return try connection.recoverOutcome(target, requestID: requestID)
    }

    static func helper(_ mode: String) -> Int32 { mode == Hades2Direct.mode ? Hades2Direct.serve() : 64 }

    func stateForError() -> WorkerErrorObservation? { moduleErrorState()?.errorObservation }

    private func moduleErrorState() -> WorkerReply? {
        defer {
            errorState = nil
            committedShortcuts = nil
        }
        guard let reply = errorState else { return nil }
        guard let shortcuts = committedShortcuts else { return reply }
        var state = reply.payload
        state["shortcuts"] = shortcuts
        return WorkerReply(state, target: reply.target)
    }

    func close() {
        saves?.worker.editor.close()
        // WorkerMain calls this on the serial request thread at EOF. Never retry
        // an uncertain release; the existing recovery journal owns its outcome.
        do { try retire() }
        catch { FileHandle.standardError.write(Data("Hades II resident release failed: \(BackendDiagnostic.detail(for: error))\n".utf8)) }
    }
}

/// This is the resident projection before durable settings, recovery and Time Warp overlays.
/// A new attachment gets an empty observation; the selected install keeps its text index.
final class Hades2SnapshotReader {
    typealias Object = [String: Any]
    private let source: any Hades2ResidentSource
    private let journal: RuntimeRecoveryJournal?
    private let releaseOwner: (() -> Void)?
    private let text: Hades2InstalledText
    private let localization: Hades2CatalogLocalization
    private var observation = Hades2ResidentObservation()
    private var connectionError: WorkerFailure?
    private var failedAction: Object?
    private var failedActionCapture: (decoded: Object, observationError: Bool)?
    private(set) var lastGenerationReset = false
    func consumeFailedActionCapture() -> (decoded: Object, observationError: Bool)? {
        defer { failedActionCapture = nil }
        return failedActionCapture
    }

    // Replaying a response invalidates the delta baseline, never this resident's observation.
    private var lastObservation: Object?
    var lastRawState: Object? { lastObservation }
    var latestCapabilities: Object { (lastObservation?["capabilities"] as? Object) ?? [:] }
    var hasConnectionError: Bool { connectionError != nil }
    var isTainted: Bool { source.tainted }
    var supportsTimeWarp: Bool { source.supportsTimeWarp }
    var allowsTimeWarp: Bool { observation.generation != nil }
    var peekFailedAction: Object? { failedAction }
    var latest: Hades2Presence.Snapshot {
        .init(owner: source.lifetime, state: lastObservation, connectionLost: connectionError != nil, tainted: source.tainted)
    }

    func requireUsable() throws {
        if let connectionError { throw connectionError }
        try source.requireUsable()
    }

    func currentSpeed() throws -> Double {
        if let connectionError { throw connectionError }
        try source.requireUsable()
        return try source.currentSpeed()
    }

    func setSpeed(_ speed: Double, requestID: String? = nil) throws -> Double {
        if let connectionError { throw connectionError }
        try source.requireUsable()
        return try source.setSpeed(speed, requestID: requestID)
    }

    func close() throws {
        // An accepted result with a lost ACK is terminal even when the source
        // has not marked its own transport tainted.
        defer { releaseOwner?() }
        try source.close(allowSpeedReset: connectionError == nil && !source.tainted)
    }

    init(source: any Hades2ResidentSource, text: Hades2InstalledText, journal: RuntimeRecoveryJournal? = nil,
         releaseOwner: (() -> Void)? = nil) {
        self.source = source
        self.journal = journal
        self.releaseOwner = releaseOwner
        self.text = text
        text.revalidate()
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        localization = Hades2CatalogLocalization(
            text: text, terminology: module.appendingPathComponent("ui_terminology.json"),
            displayName: WorkerConfiguration.displayName)
    }

    // A run-log reset retires the generation, not the attachment or its recovery
    // obligations. Only a fresh resident status can supply another baseline.
    func invalidateGeneration() {
        observation.invalidate()
        source.invalidateGeneration()
        text.revalidate()
        guard lastObservation != nil else { return }
        lastObservation = Hades2Presence.waiting(source.lifetime)
    }

    struct InitialStatus {
        let deadline: ContinuousClock.Instant
        /// Before each request: the lease is held and the deadline has not passed.
        let requireLease: () throws -> Void
        /// After the reply: the lease is held. The game has already run the status.
        let requireOwner: () throws -> Void
    }

    private func snapshot(_ first: Data, catalogGeneration: String?, initial: InitialStatus? = nil) throws -> Object {
        func decode(_ data: Data) throws -> Object {
            guard let row = try TrainerJSON.request(with: data) as? Object else {
                throw Hades2ResidentObservation.Failure("Expected a resident snapshot object")
            }
            return row
        }
        // An intermediate ACK transfers ownership before requesting the next page.
        // If either call fails, there is no final receipt to release or retry.
        var pending = true
        let result = Result { () throws -> Object in
            let row = try decode(first)
            guard row["__trainerStatusPage"] != nil else { return row }
            let pageLimit = ContinuousClock.now.advanced(by: source.pageTimeout)
            let bytes = try Hades2ResidentObservation.readPages(
                first: row, resultLimit: source.resultLimit, deadline: min(initial?.deadline ?? pageLimit, pageLimit),
                acknowledge: {
                    try initial?.requireLease()
                    pending = false
                    try release()
                }, readNext: { offset in
                    try initial?.requireLease()
                    let data = try self.source.page(offset: offset, catalogGeneration: catalogGeneration)
                    pending = true
                    return try decode(data)
                })
            return try decode(bytes)
        }
        // A malformed catalog is disposable. Status keeps its receipt until validation.
        if catalogGeneration != nil && pending { try release() }
        return try result.get()
    }

    private func release(_ receipt: Object? = nil) throws {
        do {
            try source.acknowledge(receipt)
        } catch {
            observation.invalidate()
            text.revalidate()
            let key = receipt?["actionOutcome"] as? String == "not_executed"
                ? "hades2.error.commandNotExecutedConnectionLost" : "hades2.error.commandResultConnectionLost"
            let failure = WorkerFailure("restart_required", key, diagnostic: String(describing: error))
            connectionError = failure
            throw failure
        }
    }

    private func scoped(_ payload: Object) -> WorkerReply {
        var row = payload
        row["pid"] = source.lifetime.pid
        return WorkerReply(row, target: ["kind": "process", "pid": source.lifetime.pid])
    }

    func status(initial: InitialStatus? = nil) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        try source.requireUsable()
        // Every explicit status can synchronize resident state, not just the
        // first one. Passive observation and catalogs never enter this path.
        let pending: RecoveryRequest?
        do {
            pending = try journal?.begin(source.lifetime, method: "status", allowConfirmed: initial != nil)
        } catch RecoveryFailure.unknown {
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric").aboutEarlierAction
        } catch RecoveryFailure.confirmed {
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        } catch RecoveryFailure.lifetime {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        }
        var crossed = false
        do {
            try initial?.requireLease()
            let raw = try source.status(acknowledgedRevision: observation.revision)
            crossed = true
            let reply = try accept(decodeSnapshot(raw, initial: initial), initial: initial, statusReceipt: pending)
            try initial?.requireOwner()
            try finishStatus(pending)
            return reply
        } catch let failure as WorkerFailure where !crossed && !source.tainted &&
            !["outcome_unknown", "restart_required", "restore_failed", "recovery_failed"].contains(failure.code) {
            // Only a proved pre-reply refusal can withdraw the reservation.
            try finishStatus(pending)
            throw failure.code == "lua_error"
                ? Hades2RuntimeErrorPresentation.present(command: "status", failure: failure)
                : failure
        }
    }

    private func finishStatus(_ request: RecoveryRequest?, outcome: RecoveryOutcome? = nil, receipt: Object? = nil) throws {
        guard let request, let journal else { return }
        guard try journal.finish(request, outcome: outcome, receipt: receipt) else {
            let lost = WorkerFailure("disconnected", "hades2.error.notAttached")
            connectionError = lost
            throw lost
        }
    }

    private func errorSnapshot(_ failure: WorkerFailure, presence: Hades2Presence) -> Object? {
        guard var state = latest.projected() else { return nil }
        switch failure.code {
        case "waiting": state["status"] = "waiting"
        case "outcome_unknown", "restart_required": state["status"] = "restart_required"
        case "action_observation_failed": break
        default: return nil
        }
        state["recovery"] = presence.recovery(observing: source.lifetime) ?? NSNull() as Any
        return state
    }

    /// A clean refusal has withdrawn its status reservation. Loss of journal
    /// ownership or an uncertain result is not evidence of a clean disconnect.
    func disconnectedStatus(_ failure: WorkerFailure) -> WorkerReply? {
        guard failure.code == "disconnected", journal != nil, connectionError == nil, !source.tainted,
              var state = latest.projected(disconnected: true) else { return nil }
        connectionError = failure  // Close the old session without sending a reset.
        state["status"] = "disconnected"
        state["hasCurrentRuntimeObservations"] = false
        state["lastAction"] = NSNull()
        state["recovery"] = NSNull()
        lastObservation = state  // A failed close must project this same retired snapshot.
        return scoped(state)
    }

    func statusError(_ failure: WorkerFailure, presence: Hades2Presence) -> WorkerReply? {
        // A passive reader has no explicit status transaction to report.
        guard journal != nil, var state = errorSnapshot(failure, presence: presence) else { return nil }
        state["lastAction"] = NSNull()
        // A refused or malformed status must not copy a previous action from
        // the cached observation. Only a decoded status can own a receipt.
        if let recovery = state["recovery"] as? Object, recovery["method"] as? String == "status",
           recovery["receipt"] is Object, let lastObservation {
            for key in Hades2Worker.actionFields { state[key] = lastObservation[key] }
            state["lastAction"] = lastObservation["lastAction"] ?? NSNull()
        }
        return scoped(state)
    }

    /// A confirmed action belongs only to this error reply. Passive observation
    /// never publishes it, and a failed observation never replaces the baseline.
    func resourceError(_ failure: WorkerFailure, presence: Hades2Presence) -> WorkerReply? {
        defer { failedAction = nil }
        guard var state = errorSnapshot(failure, presence: presence) else { return nil }
        if let failedAction { state.merge(failedAction) { _, value in value } }
        return scoped(state)
    }

    private struct ReceiptSpec {
        let command: String
        let requestID: String?
        let generation: String
        let strict: Bool
        let allowedOutcomes: Set<String>

        func extract(from state: Object) throws -> Object {
            let observationError = state["__trainerActionObservationError"] is String
            if !strict && !observationError {
                var result: Object = [:]
                for key in ["requestId", "actionOutcome", "applied", "lastAction"] {
                    if let value = state[key] { result[key] = value }
                }
                if result.isEmpty { result["actionOutcome"] = "completed" }
                return result
            }
            guard let requestID,
                  let action = state["lastAction"] as? Object,
                  (state["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true,
                  (action["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true,
                  action["command"] as? String == command,
                  let outcome = state["actionOutcome"] as? String,
                  action["outcome"] as? String == outcome,
                  allowedOutcomes.contains(outcome),
                  (state["applied"] as? NSNumber) === (["completed", "opened"].contains(outcome) ? kCFBooleanTrue : kCFBooleanFalse)
            else { throw Hades2ResidentObservation.Failure("Unverified \(command) receipt") }
            return [
                "lastAction": action,
                "requestId": requestID,
                "actionOutcome": outcome,
                "applied": ["completed", "opened"].contains(outcome),
            ]
        }
    }

    /// The receipt of a lost worker's `method` request, read under the native key
    /// journaled before its submission. Its action record is checked strictly:
    /// the same command, these exact request ID bytes in the result and its
    /// action, a terminal outcome, and nothing reported unknown. Live value
    /// commands check their receipt less strictly, and unlike a live reply this
    /// consumes no observation and matches no observation generation.
    /// Returns the receipt to journal, or nil when the bytes prove nothing.
    static func provenRetainedReceipt(_ bytes: Data, method: String, requestID: String) -> Object? {
        // The game writes the marker anywhere in the text it could not settle.
        for marker in ["MGT_OUTCOME_UNKNOWN", "MGT_RESIDENT_RESTART_REQUIRED", "outcome_unknown"]
        where bytes.range(of: Data(marker.utf8)) != nil { return nil }
        guard let state = (try? TrainerJSON.request(with: bytes)) as? Object,
              state["__trainerStatusPage"] == nil, state["__trainerTraitTrayHandoff"] == nil,
              state["runtimeOutcomeUnknown"] == nil || (state["runtimeOutcomeUnknown"] as? NSNumber) === kCFBooleanFalse
        else { return nil }
        let spec = ReceiptSpec(command: method, requestID: requestID, generation: "", strict: true,
                               allowedOutcomes: ["completed", "opened", "accepted", "failed"])
        return try? spec.extract(from: state)
    }

    func setResource(_ resource: String, amount: Int, requestID: String) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        // A generation reset cannot downgrade an unknown outcome to a stale edit.
        try source.requireUsable()
        guard let generation = observation.generation, let revision = observation.revision else {
            throw WorkerFailure("disconnected", "hades2.error.notConnected")
        }
        let change = Hades2ResourceChange(resource: resource, amount: amount, requestID: requestID, generation: generation)
        let spec = ReceiptSpec(command: "set_resource", requestID: requestID, generation: generation,
                               strict: true, allowedOutcomes: ["completed", "failed"])
        return try runMutation(command: "set_resource", spec: spec) {
            try source.setResource(change, acknowledgedRevision: revision)
        }
    }

    func mutate(
        command: String,
        params: Object,
        requestID: String?,
        strictReceipt: Bool = false,
        allowedOutcomes: Set<String> = ["completed", "opened", "accepted", "failed", "outcome_unknown"],
        timeout: TimeInterval? = nil
    ) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        try source.requireUsable()
        guard let generation = observation.generation else {
            throw WorkerFailure("disconnected", "hades2.error.notConnected")
        }
        let spec = ReceiptSpec(command: command, requestID: requestID, generation: generation,
                               strict: strictReceipt, allowedOutcomes: allowedOutcomes)
        return try runMutation(command: command, spec: spec) {
            try source.mutate(command: command, params: params, generation: generation,
                              requestID: requestID, acknowledgedRevision: observation.revision, timeout: timeout)
        }
    }

    func reconcile(calls: [(command: String, params: Object)]) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        try source.requireUsable()
        guard let generation = observation.generation else {
            throw WorkerFailure("disconnected", "hades2.error.notConnected")
        }
        let spec = ReceiptSpec(command: "replay_preferences", requestID: nil, generation: generation,
                               strict: false, allowedOutcomes: ["completed", "failed"])
        return try runMutation(command: "replay_preferences", spec: spec) {
            try source.reconcile(calls: calls, generation: generation,
                                 acknowledgedRevision: observation.revision, timeout: 5.0)
        }
    }

    private func runMutation(command: String, spec: ReceiptSpec, send: () throws -> Data) throws -> WorkerReply {
        failedActionCapture = nil
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
        while true {
            let raw: Data
            do { raw = try send() }
            catch let failure as WorkerFailure where failure.code == "resident_generation_missing" {
                invalidateGeneration()
                throw failure
            } catch let failure as WorkerFailure where failure.code == "lua_error" {
                throw Hades2RuntimeErrorPresentation.present(command: command, failure: failure)
            }
            let wire = try decodeSnapshot(raw)
            guard wire.count == 1, let handoff = wire["__trainerTraitTrayHandoff"] as? String else {
                return try accept(wire, receiptSpec: spec)
            }
            // A closing tray acknowledges *no action*. Only that explicit marker allows
            // the original action to cross the next boundary.
            try release(["actionOutcome": "not_executed"])
            if handoff == "unsupported" {
                throw WorkerFailure("incompatible", "hades2.error.traitTrayCloseUnsupported")
            }
            guard handoff == "closing" else { throw WorkerFailure("lua_error", "hades2.error.traitTrayCloseTimeout") }
            guard ContinuousClock.now.advanced(by: .milliseconds(50)) < deadline else {
                throw WorkerFailure("waiting", "hades2.error.traitTrayCloseTimeout")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func decodeSnapshot(_ raw: Data, initial: InitialStatus? = nil) throws -> Object {
        do { return try snapshot(raw, catalogGeneration: nil, initial: initial) }
        catch { throw unresolved() }
    }

    private func unresolved() -> WorkerFailure {
        if let connectionError { return connectionError }
        source.tainted = true
        return WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric",
                             diagnostic: "The game operation outcome is unknown and was not retried.")
    }

    private func accept(_ wire: Object, receiptSpec: ReceiptSpec? = nil,
                        initial: InitialStatus? = nil, statusReceipt: RecoveryRequest? = nil) throws -> WorkerReply {
        var state: Object
        let receipt: Object?
        var generationReset = false
        do {
            receipt = try receiptSpec?.extract(from: wire)
            if let receipt, wire["__trainerActionObservationError"] is String {
                // The action is terminal even when its subsequent observation failed. The
                // next explicit status must request a complete baseline, not repeat the action.
                observation.discardRevision()
                state = receipt
                for key in ["duplicate", "actionError", "lootObjectId"] { state[key] = wire[key] }
            } else {
                guard wire["__trainerActionObservationError"] == nil, wire["__trainerTraitTrayHandoff"] == nil else {
                    throw Hades2ResidentObservation.Failure("Expected status, received an action marker")
                }
                let consumed = try observation.consume(wire, revalidateText: text.revalidate, localize: localization.localize)
                state = consumed.payload
                generationReset = consumed.generationReset
                if let receiptSpec, !observation.matches(receiptSpec.generation) {
                    throw Hades2ResidentObservation.Failure("Resource response generation changed")
                }
            }
        } catch {
            throw unresolved()
        }
        lastGenerationReset = generationReset
        if wire["__trainerActionObservationError"] == nil {
            // Decoding is complete even if the action remains unknown or release fails.
            state = residentState(state)
            lastObservation = state
        }
        let action = state["lastAction"] as? Object
        let unknown = wire["runtimeOutcomeUnknown"] as? NSNumber
        if unknown === kCFBooleanTrue || action?["outcome"] as? String == "outcome_unknown" {
            let failure = unresolved()
            if statusReceipt != nil, let action {
                try finishStatus(statusReceipt, outcome: .unknown, receipt: action)
            } else if receiptSpec != nil {
                try? source.recordUnknown(action)
            }
            // A status, or an edit without a receipt, only reports the action.
            let own = action?["outcome"] as? String == "outcome_unknown" && receiptSpec?.requestID.map {
                (action?["requestId"] as? String)?.utf8.elementsEqual($0.utf8) == true
            } == true
            throw own ? failure : failure.aboutEarlierAction
        }
        if initial != nil {
            let capabilities = state["capabilities"] as? Object
            guard observation.generation != nil, observation.revision != nil,
                  let status = state["status"] as? String, ["ready", "waiting"].contains(status),
                  (capabilities?["setFeature"] as? NSNumber) === kCFBooleanTrue else { throw unresolved() }
        }
        if let statusReceipt {
            try initial?.requireOwner()
            let receipt = state.filter { ["requestId", "actionOutcome", "applied", "lastAction"].contains($0.key) }
            try finishStatus(statusReceipt, outcome: .confirmed, receipt: receipt)
            try initial?.requireOwner()
        }
        do {
            // ACK failure takes precedence over the observation diagnostic.
            try release(receipt)
            if let detail = wire["__trainerActionObservationError"] as? String {
                throw WorkerFailure("action_observation_failed", "hades2.error.actionObservationFailed", diagnostic: detail)
            }
        } catch {
            if receipt != nil {
                failedAction = state.filter { Hades2Worker.actionFields.contains($0.key) || $0.key == "lastAction" }
                failedActionCapture = (state, wire["__trainerActionObservationError"] != nil)
            }
            throw error
        }
        return WorkerReply(state, target: ["kind": "process", "pid": source.lifetime.pid])
    }

    private func residentState(_ payload: Object) -> Object {
        var state = payload
        var capabilities = state["capabilities"] as? Object ?? [:]
        capabilities["hotBackup"] = true
        capabilities["hotRestore"] = false
        state["capabilities"] = capabilities
        state["connected"] = true
        state["catalogGeneration"] = observation.generation ?? NSNull() as Any
        state["error"] = nil
        state["pid"] = source.lifetime.pid
        return state
    }

    func catalog(_ generation: String) throws -> WorkerReply? {
        if let connectionError { throw connectionError }
        guard !source.tainted, observation.matches(generation) else { return nil }
        let raw = try source.catalog(generation: generation)
        let row: Object
        do {
            row = try snapshot(raw, catalogGeneration: generation)
        } catch is Hades2ResidentObservation.Failure {
            return nil
        } catch CocoaError.propertyListReadCorrupt {
            return nil
        }
        guard observation.acceptsCatalog(row, requested: generation) else { return nil }
        return scoped(try localization.localize(row))
    }
}
