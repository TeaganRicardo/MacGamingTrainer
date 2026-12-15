import CoreFoundation
import Foundation

typealias SelectedWorkerAdapter = Hades2Worker

final class Hades2Worker: WorkerAdapter {
    typealias Object = [String: Any]
    static let actionFields: Set<String> = ["requestId", "duplicate", "applied", "actionOutcome", "actionError", "lootObjectId"]
    private let presence: Hades2Presence
    private let connection: Hades2Connection?
    private let provider: Hades2SessionProvider?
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
    private var previous: Object?

    // Keep the published snapshot by value. Untouched collections share the resident's
    // immutable storage. A replay is not a fresh baseline for the next patch.
    private func publish(_ reply: WorkerReply, full: Bool) -> WorkerReply {
        if reply.payload["connected"] == nil { previous = nil; return reply }
        defer { previous = reply.payload }
        guard !full, let previous else { return reply }
        var changed = Object()
        for (key, value) in reply.payload {
            if Self.actionFields.contains(key) || (key == "lastAction" && value is Object)
                || (previous[key] as? NSObject)?.isEqual(value) != true {
                changed[key] = value
            }
        }
        for key in previous.keys where reply.payload[key] == nil { changed[key] = NSNull() }
        return WorkerReply(changed, target: reply.target)
    }

    func replyReplayed() { previous = nil }

    init(reader: Hades2SnapshotReader?, presence: Hades2Presence, saves: Saves? = nil, profiles: Hades2Profiles? = nil,
         connection: Hades2Connection? = nil, provider: Hades2SessionProvider? = nil,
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

    private func admit(_ candidate: Hades2Connection.Candidate, deferred: Bool = false) throws -> WorkerReply {
        do {
            if deferred {
                try candidate.requireLease()
                if provider != nil { candidate.clearConnectDeadline() }
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                return publish(waiting, full: true)
            }
            let accepted = try candidate.firstStatus()
            session = .observed(accepted.reader)
            return publish(accepted.reply, full: true)
        } catch let failure as WorkerFailure where provider != nil && failure.code == "waiting" {
            // A live game still loading its Lua tables keeps its verified lease
            // in waiting/loading state instead of dropping the connection.
            do {
                try candidate.requireLease()
                candidate.clearConnectDeadline()
                let waiting = WorkerReply(Hades2Presence.waiting(candidate.owner),
                                          target: ["kind": "process", "pid": candidate.owner.pid])
                return publish(waiting, full: true)
            } catch {
                try retire()
                if (error as? WorkerFailure)?.code == "restart_required" { session = .restartRequired(candidate.owner) }
                throw error
            }
        } catch {
            try retire()
            if (error as? WorkerFailure)?.code == "restart_required" { session = .restartRequired(candidate.owner) }
            throw error
        }
    }

    private func retire() throws {
        previous = nil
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

    func dispatch(_ command: String, params: Object, requestID: String) throws -> WorkerReply {
        errorState = nil
        if let saves, command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            replyReplayed()
            defer { saves.codec.finishRequest() }
            return WorkerReply(try saves.worker.hades2(command, params: params))
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure("invalid_request", "hades2.error.invalidCommand", diagnostic: "未知命令。")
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
                                    diagnostic: "请断开连接并退出游戏后操作。")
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
        case .disconnect where session != nil:
            guard let last = latest else { throw WorkerFailure("restart_required", "hades2.error.restartRequired") }
            try retire()
            if last.connectionLost || last.tainted { session = .restartRequired(last.owner) }
            var state = last.projected(disconnected: true) ?? [:]
            state["pid"] = last.owner.pid
            state["connected"] = false
            state["hasCurrentRuntimeObservations"] = false
            state["status"] = last.connectionLost || last.tainted ? "restart_required" : "disconnected"
            return publish(WorkerReply(state, target: ["kind": "process", "pid": last.owner.pid]), full: true)
        case .disconnect where session == nil, .runtimeReset where session == nil:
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
                    return publish(refreshed, full: true)
                }
                if let snapshot = latest, var live = snapshot.projected() {
                    for key in ["version", "warnings", "warningArguments", "steamBuild", "runtimeImageRequired", "recovery"] {
                        if let value = refreshed.payload[key] { live[key] = value }
                    }
                    if snapshot.connectionLost || snapshot.tainted || presence.recovery(observing: boundOwner) != nil {
                        live["status"] = "restart_required"
                    }
                    return publish(WorkerReply(live, target: ["kind": "process", "pid": boundOwner.pid]), full: true)
                }
            }
            if case .restartRequired(let owner) = session,
               try presence.observedApplication()?.lifetime.same(owner) == true {
                var payload = refreshed.payload
                payload["status"] = "restart_required"
                return publish(WorkerReply(payload, target: ["kind": "process", "pid": owner.pid]), full: true)
            }
            return publish(refreshed, full: true)
        case .reloadPreferences, .resetDesired:
            let updated = try configuration(action, params)
            if let snapshot = latest, var live = snapshot.projected(), session != nil {
                for key in ["desiredFeatures", "desiredLocks", "boonRarity", "gatheringProbabilities", "chaosGateProbability"]
                    + Hades2Preferences.toggles + Array(Hades2Preferences.multipliers.keys) {
                    if let value = updated.payload[key] { live[key] = value }
                }
                return publish(WorkerReply(live, target: ["kind": "process", "pid": snapshot.owner.pid]), full: true)
            }
            return publish(updated, full: true)
        case .setDesired, .setBoonRarityDesired, .setGatheringDesired, .setChaosGateDesired:
            let updated = try configuration(action, params)
            if let snapshot = latest, var live = snapshot.projected(), session != nil {
                for key in ["desiredFeatures", "desiredLocks", "boonRarity", "gatheringProbabilities", "chaosGateProbability"]
                    + Hades2Preferences.toggles + Array(Hades2Preferences.multipliers.keys) {
                    if let value = updated.payload[key] { live[key] = value }
                }
                return publish(WorkerReply(live, target: ["kind": "process", "pid": snapshot.owner.pid]), full: false)
            }
            return publish(updated, full: false)
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            previous = nil
            return try configuration(action, params)
        case .diagnostics:
            previous = nil
            guard let profiles, let saves else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
            return profiles.scan.diagnostics(
                installation: saves.codec.installation,
                service: saves.worker.service,
                liveRefresh: reader.map { activeReader in { try activeReader.status().payload } }
            )
        case .observeStatus, .runtimeReset:
            previous = nil
            if action == .runtimeReset { reader?.invalidateGeneration() }
            return try presence.observe(latest)
        case .status:
            if case .waiting(let candidate) = session { return try admit(candidate) }
            guard let reader else {
                previous = nil
                errorState = profiles?.disconnected(refreshRecoveryFrom: presence)
                throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "请先连接游戏。")
            }
            do {
                return try publish(reader.status(), full: true)
            } catch let failure as WorkerFailure {
                previous = nil
                if let disconnected = reader.disconnectedStatus(failure) {
                    do { try retire() }
                    catch let release as WorkerFailure {
                        errorState = reader.statusError(release, presence: presence)
                        throw release
                    }
                    errorState = disconnected
                } else {
                    errorState = reader.statusError(failure, presence: presence)
                }
                throw failure
            }
        case .catalog:
            guard let generation = params["generation"] as? String,
                  let reply = try reader?.catalog(generation) else {
                return WorkerReply([:], target: ["kind": "observation"])
            }
            return reply
        case .setResource:
            do {
                // An invalid request does not probe or retire the current observation.
                guard let amount = BackendFiles.integer(params["amount"]), (0...999999).contains(amount) else {
                    throw WorkerFailure("invalid_request", "hades2.error.amountRange",
                                        diagnostic: "数量必须是 0–999999 的整数。", arguments: ["999999"])
                }
                guard let resource = params["resource"] as? String, !resource.isEmpty else {
                    throw WorkerFailure("invalid_request", "hades2.error.selectResource", diagnostic: "请选择资源。")
                }
                guard let reader else {
                    throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "请先连接游戏。")
                }
                return try publish(reader.setResource(resource, amount: amount, requestID: requestID), full: false)
            } catch let failure as WorkerFailure {
                previous = nil
                if let reader {
                    errorState = reader.resourceError(failure, presence: presence)
                } else {
                    errorState = failure.code == "disconnected"
                        ? profiles?.disconnected(refreshRecoveryFrom: presence)
                        : profiles?.observation()
                }
                throw failure
            }
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Unsupported Hades II diagnostic operation.")
        }
    }

    static func helper(_ mode: String) -> Int32 { mode == Hades2Direct.mode ? Hades2Direct.serve() : 64 }

    func stateForError() -> WorkerReply? {
        defer { errorState = nil }
        return errorState
    }

    func close() {
        saves?.worker.editor.close()
        // WorkerMain calls this on the serial request thread at EOF. Never retry
        // an uncertain release; the existing recovery journal owns its outcome.
        do { try retire() }
        catch { FileHandle.standardError.write(Data("Hades II resident release failed: \(error)\n".utf8)) }
    }
}

/// This is the resident projection before durable settings, recovery and Time Warp overlays.
/// A new attachment gets an empty observation; the selected install keeps its text index.
final class Hades2SnapshotReader {
    private typealias Object = [String: Any]
    private let source: any Hades2ResidentSource
    private let journal: RuntimeRecoveryJournal?
    private let releaseOwner: (() -> Void)?
    private let text: Hades2InstalledText
    private let localization: Hades2CatalogLocalization
    private var observation = Hades2ResidentObservation()
    private var connectionError: WorkerFailure?
    private var failedAction: Object?

    // Replaying a response invalidates the delta baseline, never this resident's observation.
    private var lastObservation: Object?
    var latest: Hades2Presence.Snapshot {
        .init(owner: source.lifetime, state: lastObservation, connectionLost: connectionError != nil, tainted: source.tainted)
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
        let requireLease: () throws -> Void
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
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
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
            try initial?.requireLease()
            try finishStatus(pending)
            return reply
        } catch let failure as WorkerFailure where !crossed && !source.tainted &&
            !["outcome_unknown", "restart_required", "restore_failed", "recovery_failed"].contains(failure.code) {
            // Only a proved pre-reply refusal can withdraw the reservation.
            try finishStatus(pending)
            throw failure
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

    func setResource(_ resource: String, amount: Int, requestID: String) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        // A generation reset cannot downgrade an unknown outcome to a stale edit.
        try source.requireUsable()
        guard let generation = observation.generation, let revision = observation.revision else {
            throw WorkerFailure("disconnected", "hades2.error.notConnected")
        }
        let change = Hades2ResourceChange(resource: resource, amount: amount, requestID: requestID, generation: generation)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
        while true {
            let raw: Data
            do { raw = try source.setResource(change, acknowledgedRevision: revision) }
            catch let failure as WorkerFailure where failure.code == "resident_generation_missing" {
                invalidateGeneration()
                throw failure
            }
            let wire = try decodeSnapshot(raw)
            guard wire.count == 1, let handoff = wire["__trainerTraitTrayHandoff"] as? String else {
                return try accept(wire, change: change)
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
                             diagnostic: "游戏调用结果不明，未自动重试；请检查游戏并重启。")
    }

    private func accept(_ wire: Object, change: Hades2ResourceChange? = nil,
                        initial: InitialStatus? = nil, statusReceipt: RecoveryRequest? = nil) throws -> WorkerReply {
        var state: Object
        let receipt: Object?
        do {
            receipt = try change?.receipt(from: wire)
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
                state = try observation.consume(wire, revalidateText: text.revalidate, localize: localization.localize).payload
                if let change, !observation.matches(change.generation) {
                    throw Hades2ResidentObservation.Failure("Resource response generation changed")
                }
            }
        } catch {
            throw unresolved()
        }
        if wire["__trainerActionObservationError"] == nil {
            // Decoding is complete even if the action remains unknown or release fails.
            state = residentState(state)
            lastObservation = state
        }
        let action = state["lastAction"] as? Object
        let unknown = wire["runtimeOutcomeUnknown"] as? NSNumber
        if unknown === kCFBooleanTrue || action?["outcome"] as? String == "outcome_unknown" {
            let failure = unresolved()
            if let action { try finishStatus(statusReceipt, outcome: .unknown, receipt: action) }
            throw failure
        }
        if initial != nil {
            let capabilities = state["capabilities"] as? Object
            guard observation.generation != nil, observation.revision != nil,
                  let status = state["status"] as? String, ["ready", "waiting"].contains(status),
                  (capabilities?["setFeature"] as? NSNumber) === kCFBooleanTrue else { throw unresolved() }
        }
        if let statusReceipt {
            try initial?.requireLease()
            let receipt = state.filter { ["requestId", "actionOutcome", "applied", "lastAction"].contains($0.key) }
            try finishStatus(statusReceipt, outcome: .confirmed, receipt: receipt)
            try initial?.requireLease()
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
