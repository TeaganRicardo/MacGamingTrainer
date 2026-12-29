import CoreFoundation
import Foundation

/// This is the resident projection before durable settings, recovery and Time Warp overlays.
/// A new attachment gets an empty observation; the selected install keeps its text index.
final class Hades2SnapshotReader {
    typealias Object = [String: Any]
    private let source: any Hades2ResidentSource
    private let journal: RuntimeRecoveryJournal?
    private let releaseOwner: (() -> Void)?
    let metricBinding: RuntimeTargetSession<Void, Void>.Binding?
    let metricExecutable: URL?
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
    var catalogRevision: Int? { observation.catalogRevision }
    var peekFailedAction: Object? { failedAction }
    var residentMutationUnavailable: Bool { (lastObservation?["runtimeOutcomeUnknown"] as? NSNumber) === kCFBooleanTrue }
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

    /// Clear the resident effects only for an explicit Disconnect. This does
    /// not edit profiles or shortcuts, and never bypasses the recovery journal.
    func disconnect() throws {
        if connectionError != nil || source.tainted {
            try closeLocally()
            throw WorkerFailure("effects_unconfirmed", "host.backend.error.effectsUnconfirmed")
        }
        do {
            _ = try mutate(command: "disable_all", params: [:], requestID: nil, strictReceipt: false)
        } catch {
            // A failed reset cannot authorize any following write. Release the
            // lease without the normal speed reset and keep the original error.
            try? source.close(allowSpeedReset: false)
            releaseOwner?()
            throw error
        }
        try close()
    }

    func closeLocally() throws {
        defer { releaseOwner?() }
        try source.close(allowSpeedReset: false)
    }

    func close() throws {
        // An accepted result with a lost ACK is terminal even when the source
        // has not marked its own transport tainted.
        defer { releaseOwner?() }
        try source.close(allowSpeedReset: connectionError == nil && !source.tainted)
    }

    init(source: any Hades2ResidentSource, text: Hades2InstalledText, journal: RuntimeRecoveryJournal? = nil,
         releaseOwner: (() -> Void)? = nil, metricBinding: RuntimeTargetSession<Void, Void>.Binding? = nil,
         metricExecutable: URL? = nil) {
        self.source = source
        self.journal = journal
        self.releaseOwner = releaseOwner
        self.metricBinding = metricBinding
        self.metricExecutable = metricExecutable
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

    private func snapshot(_ first: Data, catalogGeneration: String?, initial: InitialStatus? = nil,
                          allowPages: Bool = true) throws -> Object {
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
            guard allowPages else {
                throw Hades2ResidentObservation.Failure("Action receipt must fit one reply")
            }
            let pageLimit = ContinuousClock.now.advanced(by: source.pageTimeout)
            let bytes = try Hades2ResidentObservation.readPages(
                first: row, resultLimit: source.resultLimit, deadline: min(initial?.deadline ?? pageLimit, pageLimit),
                acknowledge: {
                    try initial?.requireLease()
                    pending = false
                    try release(intermediate: true)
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

    private func release(_ receipt: Object? = nil, intermediate: Bool = false) throws {
        do {
            if intermediate { try source.acknowledgePage() }
            else { try source.acknowledge(receipt) }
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
        let pending: OnlineMailboxTransaction?
        do {
            pending = try journal.map { try Hades2ResourceRecovery.begin($0, lifetime: source.lifetime,
                method: "status", allowConfirmed: initial != nil) }
        } catch RecoveryFailure.lifetime {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        }
        var crossed = false
        do {
            try initial?.requireLease()
            let raw = try source.status(acknowledgedRevision: observation.revision)
            crossed = true
            let reply = try accept(decodeSnapshot(raw, initial: initial, statusReceipt: pending), initial: initial, statusReceipt: pending)
            try initial?.requireOwner()
            try settleStatus { try pending?.retireConfirmedAfterAck() }
            return reply
        } catch let failure as Hades2CompletedFailure {
            try completeStatusUnconfirmed(pending, receipt: ["ackSequence": failure.sequence], release: failure.acknowledge)
            invalidateGeneration()
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        } catch let failure as WorkerFailure where !crossed && !source.tainted &&
            (failure.earlierAction || !["outcome_unknown", "restart_required", "restore_failed", "recovery_failed"].contains(failure.code)) {
            // Only a proved pre-reply refusal can withdraw the reservation.
            try settleStatus { try pending?.withdrawNotStarted() }
            if failure.earlierAction {
                // An older, incompatible resident may fail its initial
                // baseline. But an authenticated earlier-action refusal
                // has already released its own complete receipt: do not
                // manufacture a process restart requirement for this route.
                if initial != nil && !failure.completedUnconfirmed {
                    throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
                }
                throw failure
            }
            throw failure.code == "lua_error"
                ? Hades2RuntimeErrorPresentation.present(command: "status", failure: failure)
                : failure
        }
    }

    private func settleStatus(_ settle: () throws -> Void) throws {
        do { try settle() }
        catch RecoveryFailure.lifetime {
            let lost = WorkerFailure("disconnected", "hades2.error.notAttached")
            connectionError = lost
            throw lost
        }
    }

    private func completeStatusUnconfirmed(_ transaction: OnlineMailboxTransaction?, receipt: Object?,
                                           release: () throws -> Void) throws {
        guard let transaction else { return try release() }
        try settleStatus {
            try transaction.recordUnconfirmed(receipt)
            try transaction.acknowledgeUnconfirmed(release)
        }
    }

    private func errorSnapshot(_ failure: WorkerFailure, presence: Hades2Presence) -> Object? {
        guard var state = latest.projected() else { return nil }
        switch failure.code {
        case "waiting": state["status"] = "waiting"
        case "outcome_unknown":
            if failure.completedUnconfirmed || (failure.earlierAction && !source.tainted) {
                state = Hades2Presence.waiting(source.lifetime)
            } else {
                state["status"] = "restart_required"
                state["hasCurrentRuntimeObservations"] = false
            }
        case "restart_required": state["status"] = "restart_required"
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
    /// action, a terminal outcome, and nothing reported unknown. Unlike a
    /// live reply this consumes no observation and matches no observation
    /// generation.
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

    // A malformed effect witness may still identify an intact, terminal
    // resident response. Never release contradictory or runtime-unsafe bytes.
    static func mayReleaseRetainedReceipt(_ bytes: Data, method: String, requestID: String) -> Bool {
        for marker in ["MGT_OUTCOME_UNKNOWN", "MGT_RESIDENT_RESTART_REQUIRED", "outcome_unknown"]
        where bytes.range(of: Data(marker.utf8)) != nil { return false }
        guard let state = (try? TrainerJSON.request(with: bytes)) as? Object,
              state["__trainerStatusPage"] == nil, state["__trainerTraitTrayHandoff"] == nil,
              state["runtimeOutcomeUnknown"] == nil || (state["runtimeOutcomeUnknown"] as? NSNumber) === kCFBooleanFalse,
              let action = state["lastAction"] as? Object,
              (state["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true,
              (action["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true,
              action["command"] as? String == method,
              let outcome = action["outcome"] as? String, ["completed", "opened", "failed"].contains(outcome),
              state["actionOutcome"] as? String == outcome else { return false }
        return true
    }

    func setResource(_ resource: String, amount: Int, requestID: String) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        // A generation reset cannot downgrade an unknown outcome to a stale edit.
        try source.requireUsable()
        try requireResidentMutation()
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
        if command != "disable_all" { try requireResidentMutation() }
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

    func requireResidentMutation() throws {
        guard residentMutationUnavailable else { return }
        let action = lastObservation?["lastAction"] as? Object
        let id = action?["outcome"] as? String == "outcome_unknown" ? action?["requestId"] as? String : nil
        // Only the Lua resident's mutation owner is closed. The exact
        // earlier terminal action does not taint native Time Warp or reads.
        throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            .aboutEarlierAction(requestID: id).asCompletedUnconfirmed
    }

    func reconcile(calls: [(command: String, params: Object)]) throws -> WorkerReply {
        if let connectionError { throw connectionError }
        try source.requireUsable()
        try requireResidentMutation()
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
            catch let failure as WorkerFailure where failure.code == "resident_generation_missing" ||
                failure.completedUnconfirmed || (failure.earlierAction && !source.tainted) {
                invalidateGeneration()
                throw failure
            } catch let failure as WorkerFailure where failure.code == "lua_error" {
                throw Hades2RuntimeErrorPresentation.present(command: command, failure: failure)
            }
            // Resource and reroll locks use the Host ID for deduplication but
            // return plain observations. Only actions require a single-frame receipt.
            let pagesAllowed = spec.requestID == nil || command == "lock_resource" || command == "lock_rerolls"
            let wire = try decodeSnapshot(raw, allowPages: pagesAllowed)
            guard wire.count == 1, let handoff = wire["__trainerTraitTrayHandoff"] as? String else {
                return try accept(wire, receiptSpec: spec)
            }
            // A closing tray acknowledges *no action*. Only that explicit marker allows
            // the original action to cross the next boundary.
            guard ["closing", "unsupported"].contains(handoff) else { throw try completeUnconfirmed() }
            let inTime = ContinuousClock.now.advanced(by: .milliseconds(50)) < deadline
            try release(["actionOutcome": "not_executed", "continueHandoff": handoff == "closing" && inTime])
            if handoff == "unsupported" {
                throw WorkerFailure("incompatible", "hades2.error.traitTrayCloseUnsupported")
            }
            guard inTime else {
                throw WorkerFailure("waiting", "hades2.error.traitTrayCloseTimeout")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func decodeSnapshot(_ raw: Data, initial: InitialStatus? = nil,
                                statusReceipt: OnlineMailboxTransaction? = nil, allowPages: Bool = true) throws -> Object {
        do { return try snapshot(raw, catalogGeneration: nil, initial: initial, allowPages: allowPages) }
        catch let failure as Hades2CompletedFailure {
            if let statusReceipt {
                try completeStatusUnconfirmed(statusReceipt, receipt: ["ackSequence": failure.sequence], release: failure.acknowledge)
            } else {
                try source.recordUnknown(["ackSequence": failure.sequence])
                try source.acknowledgeUnconfirmed(failure.acknowledge)
            }
            invalidateGeneration()
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
        } catch { throw try completeUnconfirmed(statusReceipt: statusReceipt) }
    }

    private func completeUnconfirmed(statusReceipt: OnlineMailboxTransaction? = nil, receipt: Object? = nil) throws -> WorkerFailure {
        // A decoded value/shape error is not transport loss when the exact
        // completed native ticket is still held. Persist before ACK.
        guard source.hasPendingReceipt, connectionError == nil else { return unresolved() }
        if let statusReceipt {
            try completeStatusUnconfirmed(statusReceipt, receipt: receipt) { try release() }
        } else {
            try source.recordUnknown(receipt)
            try release()
        }
        invalidateGeneration()
        return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
    }

    private func unresolved() -> WorkerFailure {
        if let connectionError { return connectionError }
        source.tainted = true
        return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown",
                             diagnostic: "The game operation outcome is unknown and was not retried.")
    }

    private func accept(_ wire: Object, receiptSpec: ReceiptSpec? = nil,
                        initial: InitialStatus? = nil, statusReceipt: OnlineMailboxTransaction? = nil) throws -> WorkerReply {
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
            throw try completeUnconfirmed(statusReceipt: statusReceipt)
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
            let own = action?["outcome"] as? String == "outcome_unknown" && receiptSpec?.requestID.map {
                (action?["requestId"] as? String)?.utf8.elementsEqual($0.utf8) == true
            } == true
            if own {
                throw try completeUnconfirmed(statusReceipt: statusReceipt, receipt: action)
            }
            // A native status can report an earlier asynchronous action. Its
            // identity belongs to that action, never to the later observer.
            if let action, action["outcome"] as? String == "outcome_unknown",
               let id = action["requestId"] as? String, let method = action["command"] as? String {
                try journal?.recordUnconfirmed(source.lifetime, method: method, requestID: id, receipt: action)
            }
            // Lua explicitly permits status and cleanup even while its
            // mutation-owner trust is closed. The fresh snapshot is valid.
            // The actual resident still refuses ordinary Lua mutations.
        }
        if initial != nil {
            let capabilities = state["capabilities"] as? Object
            guard observation.generation != nil, observation.revision != nil,
                  let status = state["status"] as? String, ["ready", "waiting"].contains(status),
                  (capabilities?["setFeature"] as? NSNumber) === kCFBooleanTrue else {
                throw try completeUnconfirmed(statusReceipt: statusReceipt)
            }
        }
        if let statusReceipt {
            try initial?.requireOwner()
            let receipt = state.filter { ["requestId", "actionOutcome", "applied", "lastAction"].contains($0.key) }
            try settleStatus { try statusReceipt.recordConfirmation(receipt) }
            try initial?.requireOwner()
        }
        do {
            // ACK failure takes precedence over the observation diagnostic.
            if let statusReceipt {
                try settleStatus { try statusReceipt.acknowledgeConfirmed { try release(receipt) } }
            } else {
                try release(receipt)
            }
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
