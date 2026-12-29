import Foundation

/// One serial router and replay window per worker process. Cache the encoded
/// receipt, not adapter-owned state or the path to an already consumed file.
final class WorkerRouter {
    private let adapter: any WorkerAdapter
    private let identity: BackendProtocolExpectation
    let lifecycle: (any WorkerLifecycleObserver)?
    private let hello: TypedWorkerReply<BackendHello>
    private var receipts: [Data: (fingerprint: Data, reply: Data)] = [:]
    private var order: [Data] = []

    init(
        adapter: any WorkerAdapter,
        identity: BackendProtocolExpectation = WorkerConfiguration.identity,
        emitLifecycle: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void = { _, _, _ in }
    ) throws {
        self.adapter = adapter
        self.identity = identity
        adapter.configureSessionIdentity(identity)
        self.lifecycle = adapter.makeLifecycleObserver(emit: emitLifecycle)
        let game = try JSONDecoder().decode(BackendFields.self, from: Data(WorkerConfiguration.gameJSON.utf8))
        var capabilities = [BackendProtocolCapability.fileChannelV1]
        if lifecycle != nil { capabilities.append(BackendProtocolCapability.lifecycleEventsV1) }
        hello = TypedWorkerReply(body: BackendHello(
            backendVersion: WorkerConfiguration.backendVersion,
            hostProtocolVersion: identity.hostProtocolVersion,
            game: game,
            lifecycleEventsVersion: lifecycle == nil ? nil : 1,
            hostProtocolRange: identity.hostProtocolRange,
            capabilities: capabilities
        ), target: .independent)
    }

    func stopLifecycle() { lifecycle?.stop() }

    func errorReply(_ id: String?, _ failure: WorkerFailure, state: WorkerErrorObservation? = nil,
                    terminal: Bool = false) throws -> Data {
        var detail = failure
        if terminal {
            detail.outcomeUnknown = true
            detail.terminal = true
        }
        return try JSONEncoder().encode(BackendResult<BackendFields>(
            id: id, identity: identity, targetScope: state?.target, state: state?.fields, outcome: .failure(detail)))
    }

    // Modules also validate IDs for their own adapter receipts.
    static func validID(_ value: String?) -> String? {
        BackendInboundRequest.validatedName(value)
    }

    /// JSON encoders may write 1.0 as 1 and round an integer beyond 64 bits.
    /// Record numeric kinds and those digits in the same canonical object
    /// order so two such mutations cannot share a receipt.
    private func fingerprint(_ request: BackendFields) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = try encoder.encode(request)
        data.append(0)
        func numbers(_ item: BackendValue) {
            switch item {
            case .real: data.append(1)
            case .integer, .unsigned: data.append(2)
            case .wide(let digits):
                data.append(3)
                data.append(contentsOf: digits.utf8)
            case .object(let fields):
                for key in fields.keys.sorted() { numbers(fields[key]!) }
            case .array(let items): items.forEach(numbers)
            default: break
            }
        }
        numbers(.object(request))
        return data
    }

    private func recoverOutcome(_ params: BackendFields) throws -> any WorkerResponse {
        guard params.count == 1, case .string(let requestID)? = params["requestId"],
              Self.validID(requestID) != nil else {
            throw WorkerFailure.invalid("requestId must be a UTF-8 string of 1 to 128 characters")
        }
        let result: BackendOutcomeRecovery.Reply
        do {
            result = .init(requestId: requestID, settled: try adapter.recoverOutcome(requestID: requestID))
        } catch is RecoveredUnconfirmedOutcome {
            result = .init(requestId: requestID, settled: false, releasedUnconfirmed: true)
        } catch is RecoveredNotStartedOutcome {
            result = .init(requestId: requestID, settled: false, releasedNotStarted: true)
        }
        return TypedWorkerReply(body: result, target: .independent)
    }

    func route(_ request: BackendInboundRequest) throws -> Data {
        guard let id = request.id else {
            return try errorReply(nil, .invalid("request id must be a UTF-8 string of 1 to 128 characters"))
        }
        let key = Data(id.utf8)
        let stamp = try fingerprint(request.fields)
        if let previous = receipts[key] {
            guard stamp == previous.fingerprint else {
                return try errorReply(id, WorkerFailure("duplicate_conflict", "host.backend.error.invalidRequest",
                    diagnostic: "request id was reused with different content"))
            }
            adapter.replyReplayed()
            return previous.reply
        }
        guard let command = request.command else {
            return try errorReply(id, .invalid("command must be a non-empty string of at most 128 characters"),
                                  state: adapter.stateForError())
        }
        guard let params = request.parameters else {
            return try errorReply(id, .invalid("params must be a JSON object"), state: adapter.stateForError())
        }
        let reply: Data
        var dispatched = false
        do {
            let result: any WorkerResponse
            if command == "hello" { result = hello }
            else if command == BackendOutcomeRecovery.command { result = try recoverOutcome(params) }
            else {
                result = try adapter.response(WorkerInvocation(id: id, command: command, params: params,
                                                              deadline: request.deadline))
            }
            dispatched = true
            reply = try result.encode(id: id, identity: identity)
        } catch let failure as WorkerFailure {
            reply = try errorReply(id, failure, state: adapter.stateForError())
        } catch let error as BackendTargetError where !dispatched {
            reply = try errorReply(id, error.workerFailure, state: adapter.stateForError())
        } catch where dispatched {
            reply = try errorReply(id, WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown",
                diagnostic: "Backend returned a non-JSON-safe result."), state: adapter.stateForError(), terminal: true)
        } catch {
            reply = try errorReply(id, WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                diagnostic: BackendDiagnostic.detail(for: error)), state: adapter.stateForError())
        }
        receipts[key] = (stamp, reply)
        order.append(key)
        if order.count > 256 { receipts.removeValue(forKey: order.removeFirst()) }
        return reply
    }
}

extension BackendTargetError {
    /// The one explanation of a game process that no Worker may choose.
    var workerFailure: WorkerFailure {
        switch self {
        case .invalidManifest:
            return WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                 diagnostic: "module.json does not describe a usable game.")
        case .ambiguous:
            return WorkerFailure("ambiguous_target", "host.backend.error.multipleGameProcesses",
                                 arguments: [WorkerConfiguration.displayName])
        case .identityUnavailable, .replaced:
            return WorkerFailure("target_unidentified", "host.backend.error.gameProcessUnidentified",
                                 diagnostic: String(describing: self), arguments: [WorkerConfiguration.displayName])
        }
    }
}
