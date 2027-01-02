import CoreFoundation
import Foundation

typealias SelectedWorkerAdapter = Hades2Worker

final class Hades2Worker: WorkerAdapter {
    typealias Object = [String: Any]
    static let actionFields = Hades2PublishedState.actionFields
    private let diagnosticReport = WorkerDiagnosticsReport()
    private let presence: Hades2Presence
    private let connection: Hades2Connection?
    private let provider: (any Hades2SessionProviding)?
    private let preparation: Hades2Preparation?
    private let steamLaunch: WorkerSteamLaunch?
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
    private let declaredWorkbench: Bool
    private var workbenchMaterials = Hades2PackMaterials()
    private var workbenchLastNotice: BackendValue?
    private var workbenchCatalog: (owner: ObjectIdentifier, generation: String, revision: Int?, fields: Object)?
    private var workbenchBrowsableCatalog: (version: String, rows: [Object])?
    private var metricOwners = Hades2MetricOwners()

    // Keep the published snapshot by value. Untouched collections share the resident's
    // immutable storage. A replay is not a fresh baseline for the next patch.
    private func publish(_ reply: WorkerReply, full: Bool, retainsSpeedReceipt: Bool = false) -> WorkerReply {
        if declaredWorkbench { return reply }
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
         preparation: Hades2Preparation? = nil, steamLaunch: WorkerSteamLaunch? = nil, declaredWorkbench: Bool = false) {
        self.declaredWorkbench = declaredWorkbench
        self.connection = connection
        self.provider = provider
        self.preparation = preparation
        self.steamLaunch = steamLaunch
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
        guard !reader.residentMutationUnavailable, (capabilities?["setFeature"] as? NSNumber) === kCFBooleanTrue else {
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
        if !profiles.initialized && !profiles.isWriteBlocked && !reader.residentMutationUnavailable {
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

    private func retire(disableEffects: Bool = false, localOnly: Bool = false) throws {
        workbenchCatalog = nil
        metricOwners.retire()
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
                if localOnly { try reader.closeLocally() }
                else if disableEffects { try reader.disconnect() }
                else { try reader.close() }
            case .restartRequired:
                session = nil
                return
            case nil: return
            }
            session = nil
        } catch {
            session = .restartRequired(owner)
            if disableEffects, let failure = error as? WorkerFailure { throw failure }
            throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired", diagnostic: String(describing: error))
        }
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        Hades2Mailbox.requestDeadline = SelectedWorkerCommand(rawValue: request.command).map {
            request.replyDeadline(timeout: $0.timeout)
        }
        defer { Hades2Mailbox.requestDeadline = nil }
        if request.command.hasPrefix("core.save."), let saves {
            errorState = nil
            replyReplayed()
            defer { saves.codec.finishRequest() }
            return try saves.worker.service.managementReply(request.command, fields: request.params)
        }
        let priorCatalogRevision = reader?.catalogRevision
        let reply = try dispatch(request.command, params: request.moduleParameters(), requestID: request.id)
        if declaredWorkbench, reply.payload["connected"] != nil {
            // Mutations refresh the directory only when their accepted observation
            // changed its revision. Passive reads never issue a resident request.
            let changed = reader?.catalogRevision != nil && reader?.catalogRevision != priorCatalogRevision
            if changed || ["status", "connect", "resource_status"].contains(request.command) {
                do { try observeWorkbenchCatalogIfNeeded(reply) }
                catch let failure as WorkerFailure {
                    // A failed catalog read preserves the preceding result.
                    // It has no current directory authority; expose its actual
                    // reason and retry only on a later explicit observation.
                    var unavailable = reply.payload
                    unavailable["catalogIssue"] = ["key": failure.presentation, "arguments": failure.presentationArguments]
                    let observation = completeWorkbenchObservation(WorkerReply(unavailable, target: reply.target))
                    return try workbenchResponse(observation, request: request, forceCatalog: true)
                }
            }
            let observation = completeWorkbenchObservation(reply)
            return try workbenchResponse(observation, request: request, forceCatalog: request.command == "resource_status")
        }
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile:
            return OfflineProfileMetadataResponse(reply: reply)
        default: return reply.wireResponse
        }
    }

    private func workbenchResponse(_ observation: WorkerReply, request: WorkerInvocation,
                                   forceCatalog: Bool) throws -> Hades2PackWorkbench.Response {
        let input = try Hades2PackWorkbench.inputFields(observation.payload)
        let materials = workbenchMaterials.observe(input, ownerToken: workbenchMaterialOwner, forceCatalog: forceCatalog)
        let notice: WorkbenchState.ReceiptNotice?
        if let key = Hades2PackWorkbench.string(input["localCleanup"]) {
            notice = .init(text: .init(key), tone: .warning)
        } else {
            let command = SelectedWorkerCommand(rawValue: request.command)
            // Explicit refreshes may reconcile preferences, so they are not
            // pure observations for admission. They still observe earlier
            // asynchronous action receipts rather than own those actions.
            let observation = command == .status || command == .resourceStatus || command?.pureObservation == true
            notice = Hades2PackWorkbench.actionNotice(input["lastAction"], previous: &workbenchLastNotice,
                                                      currentRequestID: observation ? nil : request.id)
        }
        return .init(reply: observation, input: input, materials: materials, request: request, notice: notice)
    }

    private var workbenchMaterialOwner: String? {
        guard let reader, reader.allowsTimeWarp,
              let start = reader.latest.owner.nativeReceiptStartToken else { return nil }
        return "\(reader.latest.owner.pid):\(start)"
    }

    private func completeWorkbenchObservation(_ reply: WorkerReply) -> WorkerReply {
        guard reply.payload["connected"] != nil else { return reply }
        var complete = reply.payload
        if complete["desiredFeatures"] == nil, let profiles { complete = profiles.observation().payload.merging(complete) { _, observed in observed } }
        let candidate: Hades2Connection.Candidate?
        if case .waiting(let waiting) = session { candidate = waiting } else { candidate = nil }
        complete["workbenchMetricScope"] = metricOwners.observe(complete, scan: profiles?.scan.metricInstallation,
            presence: presence, reader: reader, candidate: candidate, canOfferDefaultHero: profiles?.isWriteBlocked == false)
        return WorkerReply(workbenchCatalogOverlay(complete), target: reply.target)
    }

    private func observeWorkbenchCatalogIfNeeded(_ reply: WorkerReply) throws {
        guard let reader, reader.allowsTimeWarp, let generation = reply.payload["catalogGeneration"] as? String,
              reply.payload["status"] as? String == "ready", !reader.residentMutationUnavailable,
              BackendFiles.integer(reply.payload["catalogRevision"]) == reader.catalogRevision,
              (reply.payload["hasCurrentRuntimeObservations"] as? NSNumber) !== kCFBooleanFalse else { return }
        if let cached = workbenchCatalog, cached.owner == ObjectIdentifier(reader), cached.revision == reader.catalogRevision,
           Hades2PackWorkbench.matchesGeneration(cached.generation, generation) { return }
        // A missing or superseded catalog does not authorize any action.
        guard let catalog = try reader.catalog(generation) else { return }
        installWorkbenchCatalog(catalog, generation: generation, reader: reader)
    }

    private func installWorkbenchCatalog(_ catalog: WorkerReply, generation: String, reader: Hades2SnapshotReader) {
        let fields = catalog.payload.filter { ["boons", "rewards", "nativeRarityOrder", "occurrenceTargets"].contains($0.key) }
        workbenchCatalog = (ObjectIdentifier(reader), generation, reader.catalogRevision, fields)
        if let version = reader.lastRawState?["version"] as? String, !version.isEmpty,
           let rows = (fields["rewards"] ?? fields["boons"]) as? [Object] {
            workbenchBrowsableCatalog = (version, Hades2PackScenes.browsableCatalog(rows))
        }
    }

    private func workbenchCatalogOverlay(_ state: Object) -> Object {
        if let catalog = workbenchCatalog, let reader, reader.allowsTimeWarp, catalog.owner == ObjectIdentifier(reader),
           Hades2PackWorkbench.matchesGeneration(catalog.generation, state["catalogGeneration"] as? String),
           catalog.revision == reader.catalogRevision, catalog.revision == BackendFiles.integer(state["catalogRevision"]),
           (state["connected"] as? NSNumber) === kCFBooleanTrue,
           (state["hasCurrentRuntimeObservations"] as? NSNumber) !== kCFBooleanFalse {
            return state.merging(catalog.fields) { observed, _ in observed }
        }
        if let browsable = workbenchBrowsableCatalog {
            let version = state["version"] as? String ?? ""
            if !version.isEmpty && version != browsable.version { workbenchBrowsableCatalog = nil }
            else {
                var display = state
                display["rewards"] = browsable.rows
                display["workbenchCatalogBrowsableOnly"] = true
                return display
            }
        }
        return state
    }

    func dispatch(_ command: String, params: Object, requestID: String) throws -> WorkerReply {
        errorState = nil
        if let saves, command.hasPrefix("save_editor_") {
            replyReplayed()
            defer { saves.codec.finishRequest() }
            return WorkerReply(try saves.worker.hades2(command, params: params))
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure("invalid_request", "hades2.error.invalidCommand", diagnostic: "Unknown command.")
        }
        if [.localDisconnect, .localDisableAll, .localQuit].contains(action) {
            guard params.isEmpty else { throw WorkerFailure.invalid("Unexpected local cleanup parameters") }
            return try localCleanup(reset: action != .localDisconnect)
        }
        if [.disconnect, .runtimeReset, .disableAll, .finishSession, .loadProfile].contains(action) { metricOwners.retire() }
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
                case .waiting: throw WorkerFailure.invalid("Already connected")
                case .observed(let currentReader):
                    guard currentReader.hasConnectionError || currentReader.isTainted || !currentReader.allowsTimeWarp else {
                        throw WorkerFailure.invalid("Already connected")
                    }
                    try retire(localOnly: true)
                case .restartRequired:
                    session = nil // prepare() revalidates the actual route and journal.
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
                        if !currentReader.hasConnectionError && !currentReader.isTainted && currentReader.allowsTimeWarp {
                            throw WorkerFailure.invalid("Already connected")
                        }
                    }
                    try retire(localOnly: true)
                case .restartRequired, nil: break
                }
                do {
                    (activeConnection, target) = try provider.prepare(presence: presence, profiles: profiles)
                } catch {
                    previous = nil
                    errorState = profiles.observation()
                    throw error
                }
                if case .restartRequired = session {
                    session = nil // Only the new verified route can admit a connection.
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
        case .localDisconnect, .localDisableAll, .localQuit:
            preconditionFailure("Handled local cleanup")
        case .finishSession:
            guard params.isEmpty else { throw WorkerFailure.invalid("Unexpected finish session parameters") }
            return try finishSession(requestID: requestID)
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
            guard let steamLaunch, let profiles else {
                throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
            }
            previous = nil
            do {
                try steamLaunch.open()
                return try publish(profiles.refresh(presence), full: true)
            } catch {
                errorState = profiles.observation()
                throw error
            }
        case .connect:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Connect provider is unavailable in this diagnostic fixture.")
        case .disconnect where session != nil:
            guard let last = latest else { throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired") }
            profiles?.runtimeDirty = true
            let disconnectingReader = reader
            func detached(restart: Bool) -> WorkerReply {
                var state = last.projected(disconnected: true) ?? [:]
                state["pid"] = last.owner.pid
                state["connected"] = false
                state["hasCurrentRuntimeObservations"] = false
                state["status"] = restart ? "restart_required" : "disconnected"
                state["recovery"] = presence.recovery(observing: last.owner) ?? NSNull()
                // The cleanup observation itself may first report an earlier
                // asynchronous failure. Lua hooks are gone, native effects may remain.
                if disconnectingReader?.residentMutationUnavailable == true {
                    state["localCleanup"] = "host.backend.error.effectsUnconfirmed"
                }
                let reply = WorkerReply(state, target: ["kind": "process", "pid": last.owner.pid])
                return projectConnected(reply, owner: last.owner, includeApplyError: false)
            }
            do { try retire(disableEffects: true) }
            catch {
                // The lease is already released. A failed reset must not leave
                // the Host displaying the last connected/effective snapshot.
                errorState = detached(restart: true)
                throw error
            }
            if last.connectionLost || last.tainted { session = .restartRequired(last.owner) }
            return publish(detached(restart: last.connectionLost || last.tainted), full: true)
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
                    for key in ["version", "warnings", "warningArguments", "steamBuild", "unsupportedBuild", "runtimeImageRequired", "recovery"] {
                        if let value = refreshed.payload[key] { live[key] = value }
                    }
                    if snapshot.connectionLost || snapshot.tainted ||
                        presence.recovery(observing: boundOwner).map({ $0["outcome"] as? String != "unconfirmed" }) == true {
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
            var params = params
            if declaredWorkbench && action == .setBoonRarityDesired, let profiles { params = try Hades2PackWorkbench.rarityParameters(params, current: profiles.values) }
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
            guard !reader.residentMutationUnavailable,
                  (reader.latestCapabilities["setFeature"] as? NSNumber) === kCFBooleanTrue else {
                let base = reader.lastRawState ?? Hades2Presence.waiting(reader.latest.owner)
                return publish(projectConnected(WorkerReply(base, target: ["kind": "process", "pid": pid]), owner: reader.latest.owner), full: false)
            }
            let residentCommand: String
            let residentParams: Object
            switch action {
            case .setDesired:
                let feature = params["feature"] as! String
                residentCommand = "set_feature"
                residentParams = Hades2DesiredReconciler.featureParams(feature, desired: next)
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
        case .diagnostics, .diagnosticsPassive:
            previous = nil
            guard let profiles, let saves else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            return profiles.scan.diagnostics(
                diagnosticReport: diagnosticReport, installation: saves.codec.installation,
                service: saves.worker.service,
                liveRefresh: action == .diagnosticsPassive ? nil : reader.map { activeReader in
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
                workbenchCatalog = nil
                reader?.invalidateGeneration()
                invalidateTimeWarpObservation(markDirty: true)
            }
            let observed = try presence.observeSnapshot(latest)
            return observed.matched
                ? projectConnected(observed.reply, owner: latest?.owner, includeRecovery: false)
                : observed.reply
        case .status, .resourceStatus:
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
            guard let generation = params["generation"] as? String, let reader, let reply = try reader.catalog(generation) else {
                return WorkerReply([:], target: ["kind": "observation"])
            }
            if declaredWorkbench, let state = reader.lastRawState {
                installWorkbenchCatalog(reply, generation: generation, reader: reader)
                return publish(projectConnected(WorkerReply(state, target: ["kind": "process", "pid": reader.latest.owner.pid]), owner: reader.latest.owner), full: true)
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

    /// Local cleanup owns only this worker's lease/durable intent. Never send
    /// a native reset from an unsafe or earlier-unknown route.
    private func localCleanup(reset: Bool) throws -> WorkerReply {
        var persistenceFailure: Error?
        if reset {
            guard let profiles else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            do {
                try profiles.commit(Hades2Preferences.applying(.resetDesired, [:], to: profiles.values))
                profiles.runtimeDirty = true
            } catch { persistenceFailure = error }
        }
        try retire(localOnly: true)
        if let persistenceFailure { throw persistenceFailure }
        let observed = try presence.observeSnapshot(nil).reply
        var payload = projectConnected(observed, includeApplyError: false).payload
        if observed.payload["pid"] as? Int32 != nil || observed.payload["pid"] as? NSNumber != nil {
            payload["localCleanup"] = reset ? "host.backend.error.intentClearedEffectsUnconfirmed"
                                               : "host.backend.error.effectsUnconfirmed"
        }
        return publish(WorkerReply(payload), full: true)
    }

    /// Quit clears durable desired settings even without the game. Native cleanup
    /// belongs only to the lease the Worker held when quit began, never a new process.
    private func finishSession(requestID: String) throws -> WorkerReply {
        let owner = latest?.owner
        func ownsQuitTarget() throws -> Bool {
            guard let owner, let current = latest?.owner,
                  current.same(owner) else { return false }
            return try presence.observedApplication()?.lifetime.same(owner) == true
        }
        var resetFailure: Error?
        do { _ = try dispatch("reset_desired", params: [:], requestID: requestID) }
        catch { resetFailure = error }

        var cleanupFailure: Error?
        do {
            if let owner, try ownsQuitTarget() {
                _ = try dispatchDisableAll(["attachedPid": Int(owner.pid)])
            }
        } catch { cleanupFailure = error }

        let stillOwned: Bool
        do { stillOwned = try ownsQuitTarget() }
        catch {
            // Even a failed process observation must release the old lease.
            if cleanupFailure == nil { cleanupFailure = error }
            stillOwned = false
        }
        let result: WorkerReply
        if stillOwned {
            result = try dispatch("disconnect", params: [:], requestID: requestID)
        } else {
            // Close the old lease without a resident reset when ownership changed.
            try retire()
            result = try publish(configuration(.disconnect, [:]), full: true)
        }
        if let failure = resetFailure ?? cleanupFailure {
            errorState = result
            throw failure
        }
        return result
    }

    private func dispatchDisableAll(_ params: Object) throws -> WorkerReply {
        if params["attachedPid"] == nil {
            let blocked = presence.recovery().map { $0["outcome"] as? String != "unconfirmed" } == true
            if reader?.hasConnectionError == true || reader?.isTainted == true || (reader == nil && blocked) {
                return try localCleanup(reset: true)
            }
        }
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
                let actual = try applyGameSpeed(reader: activeReader, value: 1.0)
                if abs(actual - 1) > 1e-6 {
                    teardownSpeedError = WorkerFailure("effects_unconfirmed", "host.backend.error.intentClearedEffectsUnconfirmed")
                }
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
            if activeReader.residentMutationUnavailable {
                var state = projected.payload
                state["localCleanup"] = "host.backend.error.intentClearedEffectsUnconfirmed"
                return publish(WorkerReply(state, target: projected.target), full: true)
            }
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
        var action = action
        var validatedParams: Object?
        var metricOwner: String?
        do {
            // A known earlier terminal native outcome takes precedence over a
            // stale scoped edit; no new request may masquerade as its cause.
            var commandParams = params
            if declaredWorkbench, Hades2PackWorkbench.metricOwnerDomain(action.rawValue, params: commandParams) != nil {
                try reader?.requireResidentMutation()
            }
            if declaredWorkbench && Hades2PackWorkbench.generationBoundCommands.contains(action.rawValue) {
                let expected = commandParams.removeValue(forKey: "expectedGeneration") as? String
                guard let reader, reader.allowsTimeWarp,
                      Hades2PackWorkbench.matchesGeneration(expected, reader.lastRawState?["catalogGeneration"] as? String) else {
                    throw WorkerFailure("stale_action", "host.workbench.unavailable")
                }
            }
            if declaredWorkbench, let domain = Hades2PackWorkbench.metricOwnerDomain(action.rawValue, params: commandParams) {
                let supplied = commandParams.removeValue(forKey: "expectedMetricOwner") as? String
                let scopes = reader?.lastRawState?["metricOwnerScope"] as? Object
                let native = scopes?[domain] as? Object
                guard let supplied, let actual = native?["token"] as? String,
                      supplied.utf8.elementsEqual(actual.utf8) else { throw WorkerFailure("stale_action", "host.workbench.unavailable") }
                metricOwner = supplied
            }
            if declaredWorkbench && (action == .setResource || action == .lockResource),
               let resource = commandParams["resource"] as? String, resource != "Money" {
                let version = commandParams.removeValue(forKey: "expectedResourceVersion") as? String
                guard workbenchMaterials.admits(resource, version: version, ownerToken: workbenchMaterialOwner, profileToken: metricOwner) else {
                    throw WorkerFailure("stale_action", "host.workbench.unavailable")
                }
            }
            if declaredWorkbench && action == .setStat { commandParams = Hades2PackWorkbench.statLockParameters(commandParams) }
            if declaredWorkbench && (action == .acquireChaosPair ||
                action == .spawnReward && ["exact", "forceExact"].contains(commandParams["packGroup"] as? String ?? "")) {
                let raw = workbenchCatalogOverlay(reader?.lastRawState ?? [:])
                commandParams = try Hades2PackAcquisition.parameters(command: action.rawValue, params: commandParams,
                    state: Hades2PackWorkbench.inputFields(raw))
            } else if declaredWorkbench && [.generateChamberFacility, .applyWorldExit, .applyWorldOccurrence, .spawnReward,
                .setTraitLevel, .setTraitRarity, .setTraitRemainingUses, .expireTrait, .removeTrait, .advanceTraitLifecycle].contains(action) {
                let raw = workbenchCatalogOverlay(reader?.lastRawState ?? [:])
                let (nativeCommand, native) = try Hades2PackScenes.parameters(action.rawValue, params: commandParams, current: Hades2PackWorkbench.inputFields(raw))
                action = SelectedWorkerCommand(rawValue: nativeCommand)!
                commandParams = native
            }
            let mutation = try Hades2CommandValidation.valueMutation(action, params: commandParams, requestID: requestID)
            let validated = mutation.params
            validatedParams = validated
            guard let reader else {
                throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "The game is not connected.")
            }
            let rawReply: WorkerReply
            if action == .setResource && profiles == nil && !declaredWorkbench {
                rawReply = try reader.setResource(
                    validated["resource"] as! String,
                    amount: BackendFiles.integer(validated["amount"])!,
                    requestID: requestID
                )
            } else {
                if !reader.allowsTimeWarp {
                    _ = try reader.status()
                }
                var wire = mutation.wireParams
                if let metricOwner { wire["expectedMetricOwner"] = metricOwner }
                rawReply = try reader.mutate(
                    command: action.rawValue,
                    params: wire,
                    requestID: mutation.requestID,
                    // A keyed mutation must prove this exact action before
                    // its ACK can leave a recoverable business result.
                    strictReceipt: action == .setResource ||
                        (mutation.requestID != nil && !Hades2Profiles.capturedCommands.contains(action.rawValue)),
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

    func stateForError() -> WorkerErrorObservation? {
        guard let reply = moduleErrorState() else { return nil }
        guard declaredWorkbench else { return reply.errorObservation }
        let observation = completeWorkbenchObservation(reply)
        guard let input = try? Hades2PackWorkbench.inputFields(observation.payload) else { return nil }
        let materials = workbenchMaterials.observe(input, ownerToken: workbenchMaterialOwner)
        let outcome = Hades2PackWorkbench.string(Hades2PackWorkbench.object(input["lastAction"])["outcome"])
        let notice = ["failed", "outcome_unknown"].contains(outcome ?? "")
            ? Hades2PackWorkbench.actionNotice(input["lastAction"], previous: &workbenchLastNotice) : nil
        guard let fields = try? Hades2PackWorkbench.fields(input, materials: materials, notice: notice),
              (try? JSONEncoder().encode(fields)) != nil else { return nil }
        return WorkerErrorObservation(fields: fields, target: .init(evidence: observation.target))
    }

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

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
        diagnosticReport.configure(identity: identity)
    }

    func close() {
        saves?.worker.editor.close()
        // WorkerMain calls this on the serial request thread at EOF. Never retry
        // an uncertain release; the existing recovery journal owns its outcome.
        do { try retire() }
        catch { FileHandle.standardError.write(Data("Hades II resident release failed: \(BackendDiagnostic.detail(for: error))\n".utf8)) }
    }
}
