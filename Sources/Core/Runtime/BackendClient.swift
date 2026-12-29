import Foundation

/// A language-neutral presentation token contributed by a game module.
///
/// A game model must stay free of localized copy, but the Host still has to
/// render that model's status, operation titles, banners and errors. A token
/// carries only a stable key plus runtime arguments, so the module keeps the
/// identity while the module's own presentation layer owns the wording.
///
/// The reference fixture and any future module use the same type; Core never
/// learns a module's key namespace or vocabulary.
public struct TrainerTextToken: Hashable {
    public let key: String
    public let arguments: [String]
    /// The action this message is about. The rendered text starts with its
    /// name, so "do not repeat it" says what not to repeat.
    package private(set) var action: Action?

    package struct Action: Hashable {
        package let key: String
        package let arguments: [String]
    }

    public init(key: String, arguments: [String] = []) {
        self.key = key
        self.arguments = arguments
    }

    package func about(_ operation: TrainerTextToken?) -> TrainerTextToken {
        guard let operation, !operation.key.isEmpty else { return self }
        var token = self
        token.action = Action(key: operation.key, arguments: operation.arguments)
        return token
    }
}

package struct BackendReply {
    let requestID: String
    package let command: String
    let hostProtocolVersion: Int
    let moduleProtocolVersion: Int
    let gameID: String
    /// Language-neutral operation identity. Diagnostics log the key; the UI
    /// resolves the wording through the owning presentation layer.
    let operation: TrainerTextToken
    let announceSuccess: Bool
    package let success: Bool
    let projectedResult: [String: Any]?
    let projectedState: [String: Any]?
    let deferredBody: TrainerJSON.Receipt?
    package var result: [String: Any]? { projectedResult ?? deferredBody?.object("result") }
    package var state: [String: Any]? { projectedState ?? deferredBody?.object("state") }
    package let failure: BackendFailure?
    let targetScope: BackendTargetScope
    let hello: BackendHello?
    let save: BackendSaveReply?
    let managementPayload: Data?

    /// Passive diagnostics can use a Pack-specific command. Inspect only the
    /// envelope keys so unrelated status receipts stay lazy.
    fileprivate static func carriesDiagnostics(_ result: [String: Any]?, _ body: TrainerJSON.Receipt?) -> Bool {
        if let result { return result["diagnostics"] != nil || result["checks"] != nil }
        return body?.hasMember("diagnostics", in: "result") == true || body?.hasMember("checks", in: "result") == true
    }

    var hasDiagnosticReport: Bool { Self.carriesDiagnostics(projectedResult, deferredBody) }

    package var isForCurrentTarget: Bool { targetAccepted }
    package var processTargetIdentifier: Int? {
        if case .process(let pid) = targetScope { return pid }
        return nil
    }
    package var isIndependentTargetReply: Bool {
        if case .independent = targetScope { return true }
        return false
    }

    /// Read the module's management body from the original, validated reply,
    /// not from a Foundation dictionary round trip.
    package func decodeManagementResult<Body: Decodable>(_ body: Body.Type) -> Body? {
        guard let managementPayload else { return nil }
        return (try? JSONDecoder().decode(BackendManagementBody<Body>.self, from: managementPayload))?.result
    }
    var targetAccepted = false
    var admittedObservation: UUID?
    /// This request's outcome retired its own observation; Core already
    /// scheduled a read-only reconciliation, not a connection replay.
    var retiredByOutcome = false
}

private struct BackendManagementBody<Body: Decodable>: Decodable {
    let result: Body
}

/// Game-agnostic request lifecycle around BackendProcess. It owns JSONL request
/// IDs, one-at-a-time ordering, queue coalescing, timeouts and host/module
/// protocol verification. A game model only interprets the opaque result/state.
@MainActor
final class BackendClient {
    private struct Request {
        let id: String
        let admittedAt: TimeInterval
        let command: String
        let body: BackendRequestBody
        let operation: String
        let operationArguments: [String]
        let coalesceKey: String?
        let announceSuccess: Bool
        let timeout: TimeInterval
        var pureObservation = false
        var mayHaveMutated: Bool { command != "hello" && !pureObservation }
        let canDispatch: (() -> Bool)?
        let started: (() -> Void)?
        let awaitingGreeting: (() -> Void)?
        let reply: ((BackendReply) -> Void)?
        let failed: ((BackendFailure) -> Void)?
        let completion: ((Bool) -> Void)?
        var internalGreeting = false
    }

    private let process: BackendProcess
    private let maxQueueDepth: Int
    private var requirement: BackendProtocolRequirement?
    private var negotiated: BackendProtocolExpectation?
    private var current: Request?
    private var queue: [Request] = []
    private var timeoutTask: Task<Void, Never>?
    private var deliveringReply = false
    private var terminalFailureReported = false
    private var greetingVerified = false
    private var negotiatedCapabilities: Set<String> = []
    private var greetingActivityPending = false
    private var stderrTail = ""
    private var scopedStderrLine = ""
    private(set) var lastDispatchedRequestID: String?

    private var onRequestStarted: ((TrainerTextToken, Bool) -> Void)?
    private var onGreetingDrained: (() -> Void)?
    private var onReply: ((inout BackendReply) -> Void)?
    private var onLifecycleEvent: ((BackendLifecycleEvent) -> Void)?
    private var onLifecycleCapability: ((Bool) -> Void)?
    private var onProtocolMismatch: ((BackendFailure) -> Void)?
    private var onStderr: ((String) -> Void)?
    private var onScopedStderr: ((String, String?) -> Void)?
    private var onLog: ((String) -> Void)?
    private var onTermination: ((Int32, String) -> Void)?
    private var onClientError: ((BackendFailure, Bool) -> Void)?

    init(process: BackendProcess, maxQueueDepth: Int = 64) {
        self.process = process
        self.maxQueueDepth = max(1, maxQueueDepth)
    }

    var isRunning: Bool { process.isRunning }
    var isStarted: Bool { process.isStarted }
    #if MGT_DEVELOPMENT_WORKER
    var canHandOff: Bool { !hasInFlightRequest && queue.isEmpty && !deliveringReply }
    #endif
    var hasInFlightRequest: Bool { current != nil }
    var negotiatedProtocol: BackendProtocolExpectation? { negotiated }
    var negotiatedHostProtocolVersion: Int? { negotiated?.hostProtocolVersion }
    var negotiatedModuleProtocolVersion: Int? { negotiated?.moduleProtocolVersion }
    var capabilities: Set<String> { negotiatedCapabilities }
    var supportsLifecycleEvents: Bool? {
        greetingVerified ? negotiatedCapabilities.contains(BackendProtocolCapability.lifecycleEventsV1) : nil
    }
    var queuedRequestCount: Int { queue.count }

    func start(
        scriptURL: URL,
        expectation: BackendProtocolExpectation,
        onRequestStarted: @escaping (TrainerTextToken, Bool) -> Void,
        onReply: @escaping (inout BackendReply) -> Void,
        onProtocolMismatch: @escaping (BackendFailure) -> Void,
        onStderr: @escaping (String) -> Void,
        onLog: @escaping (String) -> Void,
        onTermination: @escaping (Int32, String) -> Void,
        onClientError: @escaping (BackendFailure, Bool) -> Void,
        onScopedStderr: ((String, String?) -> Void)? = nil,
        onGreetingDrained: (() -> Void)? = nil,
        onLifecycleEvent: ((BackendLifecycleEvent) -> Void)? = nil,
        onLifecycleCapability: ((Bool) -> Void)? = nil
    ) throws {
        try start(
            scriptURL: scriptURL,
            requirement: BackendProtocolRequirement(
                gameID: expectation.gameID,
                hostProtocolRange: expectation.hostProtocolRange,
                moduleProtocolVersion: expectation.moduleProtocolVersion
            ),
            onRequestStarted: onRequestStarted,
            onReply: onReply,
            onProtocolMismatch: onProtocolMismatch,
            onStderr: onStderr,
            onLog: onLog,
            onTermination: onTermination,
            onClientError: onClientError,
            onScopedStderr: onScopedStderr,
            onGreetingDrained: onGreetingDrained,
            onLifecycleEvent: onLifecycleEvent,
            onLifecycleCapability: onLifecycleCapability
        )
    }

    func start(
        scriptURL: URL,
        requirement: BackendProtocolRequirement,
        onRequestStarted: @escaping (TrainerTextToken, Bool) -> Void,
        onReply: @escaping (inout BackendReply) -> Void,
        onProtocolMismatch: @escaping (BackendFailure) -> Void,
        onStderr: @escaping (String) -> Void,
        onLog: @escaping (String) -> Void,
        onTermination: @escaping (Int32, String) -> Void,
        onClientError: @escaping (BackendFailure, Bool) -> Void,
        onScopedStderr: ((String, String?) -> Void)? = nil,
        onGreetingDrained: (() -> Void)? = nil,
        onLifecycleEvent: ((BackendLifecycleEvent) -> Void)? = nil,
        onLifecycleCapability: ((Bool) -> Void)? = nil
    ) throws {
        guard !process.isStarted else { return }
        guard requirement.hostProtocolRange.isValid else {
            throw BackendFileChannel.failure("Invalid Host protocol range.")
        }
        self.requirement = requirement
        negotiated = nil
        negotiatedCapabilities = []
        self.onRequestStarted = onRequestStarted
        self.onReply = onReply
        self.onProtocolMismatch = onProtocolMismatch
        self.onStderr = onStderr
        self.onScopedStderr = onScopedStderr
        self.onGreetingDrained = onGreetingDrained
        self.onLifecycleEvent = onLifecycleEvent
        self.onLifecycleCapability = onLifecycleCapability
        scopedStderrLine = ""
        lastDispatchedRequestID = nil
        self.onLog = onLog
        self.onTermination = onTermination
        self.onClientError = onClientError
        stderrTail = ""
        deliveringReply = false
        terminalFailureReported = false
        greetingVerified = false
        greetingActivityPending = false
        cancelCurrentTimeout()
        current = nil
        queue.removeAll()

        try process.start(
            scriptURL: scriptURL,
            gameID: requirement.gameID,
            hostProtocolRange: requirement.hostProtocolRange,
            capabilities: BackendProtocolCapability.hostSupported,
            onReceipt: { [weak self] message in self?.receive(message) },
            onProtocolError: { [weak self] message in self?.protocolViolation(message) },
            onStderr: { [weak self] message in self?.receiveStderr(message) },
            onTermination: { [weak self] status in self?.terminated(status) },
            onProfile: { [weak self] record in self?.onLog?(record) }
        )
    }

    func writeLifecycleObservation(_ request: BackendLifecycleRequest) throws {
        try process.writeLifecycleObservation(request)
    }

    func flushStderr() {
        process.flushStderr { [weak self] message in
            self?.receiveStderr(message)
        }
    }

    func send(
        _ command: String,
        body: BackendRequestBody = .legacy([:]),
        operation: String,
        operationArguments: [String] = [],
        coalesceKey: String? = nil,
        announceSuccess: Bool = true,
        timeout: TimeInterval = 6.0,
        pureObservation: Bool = false,
        canDispatch: (() -> Bool)? = nil,
        started: (() -> Void)? = nil,
        awaitingGreeting: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        failed: ((BackendFailure) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let admissionStarted = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
        guard process.isRunning && !terminalFailureReported else {
            let failure = BackendFailure(
                code: "backend_unavailable",
                presentation: "host.backend.error.unavailable",
                diagnostic: nil,
                recoveryPath: nil,
                presentationArguments: []
            )
            onClientError?(failure, true)
            failed?(failure)
            completion?(false)
            return
        }
        guard MGTModuleManifestContract.isValidCommandTimeout(timeout) else {
            let failure = BackendFailure(code: "invalid_request", presentation: "host.backend.error.invalidRequest",
                diagnostic: "Invalid request timeout; expected 1 nanosecond through 24 hours.",
                recoveryPath: nil, presentationArguments: [])
            failed?(failure)
            completion?(false)
            return
        }
        let id = UUID().uuidString
        let request = Request(
            id: id,
            admittedAt: admissionStarted,
            command: command,
            body: body,
            operation: operation,
            operationArguments: operationArguments,
            coalesceKey: coalesceKey,
            announceSuccess: announceSuccess,
            timeout: timeout,
            pureObservation: pureObservation,
            canDispatch: canDispatch,
            started: started,
            awaitingGreeting: awaitingGreeting,
            reply: reply,
            failed: failed,
            completion: completion
        )

        BackendOperationProfile.emit("host.admission", id: request.id, command: command,
            seconds: BackendOperationProfile.now() - admissionStarted, log: onLog)
        if current != nil || deliveringReply {
            enqueue(request)
            return
        }
        dispatch(request)
    }

    /// Development replacement must verify the greeting, not just a generic
    /// success wrapper. Older Swift workers already emit this same v1 body.
    func sendHello(completion: @escaping (Bool) -> Void) {
        var greetingAccepted = false
        send("hello", body: .typed(BackendTypedParameters(BackendHello.Parameters())),
            operation: "hello", announceSuccess: false, reply: { reply in
            greetingAccepted = reply.hello?.matches(gameID: reply.gameID, protocolVersion: reply.hostProtocolVersion) == true
        }, completion: { ok in completion(ok && greetingAccepted) })
    }

    /// A Worker observes its target only once greeted. Greet one that has no
    /// request waiting to do so; nothing else is sent.
    func greet() {
        guard process.isRunning, !terminalFailureReported, !greetingVerified,
              current == nil, queue.isEmpty, !deliveringReply else { return }
        dispatch(internalGreeting(awaitingGreeting: nil))
    }

    private func internalGreeting(awaitingGreeting: (() -> Void)?) -> Request {
        var hello = Request(id: UUID().uuidString, admittedAt: BackendOperationProfile.now(),
            command: "hello", body: .typed(BackendTypedParameters(BackendHello.Parameters())),
            operation: "hello", operationArguments: [], coalesceKey: nil, announceSuccess: false,
            timeout: 6, canDispatch: nil, started: nil, awaitingGreeting: awaitingGreeting,
            reply: nil, failed: nil, completion: nil)
        hello.internalGreeting = true
        return hello
    }

    func stop() {
        let activeID = current?.id
        let failure = reportInterruptedRequest()
        terminalFailureReported = true
        let outstanding = takeOutstandingRequests()
        process.stop()
        complete(outstanding, success: false, failure: failure, activeID: activeID)
    }

    private func enqueue(_ request: Request) {
        if let key = request.coalesceKey, let index = queue.lastIndex(where: { $0.coalesceKey == key }) {
            let replaced = queue[index]
            queue[index] = request
            if index == 0 && current?.internalGreeting == true {
                // The first unsent request can be coalesced while hello is
                // active. Its replacement owns the pending admission state.
                request.awaitingGreeting?()
            }
            replaced.failed?(cancelledFailure)
            replaced.completion?(false)
            onLog?("merged queued request \(request.command) · \(key)")
            return
        }
        // The first business request waiting behind the private hello owns
        // the active slot; it does not consume an additional queued slot.
        let capacity = maxQueueDepth + (current?.internalGreeting == true ? 1 : 0)
        guard queue.count < capacity else {
            let failure = BackendFailure(
                code: "backend_queue_full",
                presentation: "host.backend.error.queueFull",
                diagnostic: "queueLimit=\(maxQueueDepth) operation=\(request.operation)",
                recoveryPath: nil,
                presentationArguments: []
            )
            onClientError?(failure, false)
            request.failed?(failure)
            request.completion?(false)
            return
        }
        queue.append(request)
        // The first request behind a greeting sent alone owns its admission.
        if queue.count == 1 && current?.internalGreeting == true { request.awaitingGreeting?() }
        onLog?("queued \(request.command) · \(request.id)")
    }

    private func dispatch(_ request: Request) {
        if request.canDispatch?() == false {
            deliveringReply = true
            request.failed?(cancelledFailure)
            request.completion?(false)
            deliveringReply = false
            flushNext()
            return
        }
        guard process.isRunning && !terminalFailureReported else {
            terminalFailureReported = true
            greetingActivityPending = false
            let queued = takeQueuedRequests()
            let failure = BackendFailure(
                code: "backend_unavailable",
                presentation: "host.backend.error.unavailable",
                diagnostic: nil,
                recoveryPath: nil,
                presentationArguments: []
            )
            onClientError?(failure, true)
            request.failed?(failure)
            request.completion?(false)
            complete(queued, success: false)
            process.stop()
            return
        }
        // Never put an application command on the wire until this process
        // has returned a validated, typed hello. A development handoff's
        // explicit hello goes through the same validation below.
        if !greetingVerified && request.command != "hello" {
            queue.insert(request, at: 0)
            dispatch(internalGreeting(awaitingGreeting: request.awaitingGreeting))
            return
        }
        BackendOperationProfile.emit("host.request_queue", id: request.id, command: request.command,
            seconds: BackendOperationProfile.now() - request.admittedAt, log: onLog)
        current = request
        if request.internalGreeting {
            // Preserve admission while compatibility is checked without
            // reporting a business request ID, scope or execution start.
            greetingActivityPending = true
            request.awaitingGreeting?()
            guard current?.id == request.id, !terminalFailureReported else { return }
        } else {
            greetingActivityPending = false
            lastDispatchedRequestID = request.id
            request.started?()
            onRequestStarted?(TrainerTextToken(key: request.operation, arguments: request.operationArguments), request.announceSuccess)
        }
        let sendStarted = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
        let deadline = scheduleTimeout(for: request)
        onLog?("request \(request.command) · \(request.id) · timeout=\(String(format: "%.1f", request.timeout))s")
        process.send(id: request.id, command: request.command, body: request.body, deadline: deadline) { [weak self] failure in
            guard let self, self.current?.id == request.id, !self.terminalFailureReported else { return }
            BackendOperationProfile.emit("host.request_encode_write", id: request.id, command: request.command,
                seconds: BackendOperationProfile.now() - sendStarted, log: self.onLog)
            guard let failure else { return }
            // A failed greeting makes this process unusable. A business
            // command has not been sent, even if the greeting itself was.
            let terminal = failure.terminal || request.command == "hello"
            self.terminalFailureReported = terminal
            if terminal { self.greetingActivityPending = false }
            self.cancelCurrentTimeout()
            self.current = nil
            let queued = terminal ? self.takeQueuedRequests() : []
            self.deliveringReply = true
            let requestFailure = BackendFailure(
                code: "backend_send_failed",
                presentation: "host.backend.error.sendFailed",
                diagnostic: BackendDiagnostic.detail(for: failure.error),
                recoveryPath: nil,
                presentationArguments: [],
                outcomeUnknown: request.mayHaveMutated && failure.outcomeUnknown
            )
            self.onClientError?(requestFailure, terminal)
            if terminal { self.process.stop() }
            request.failed?(requestFailure)
            request.completion?(false)
            self.complete(queued, success: false)
            self.deliveringReply = false
            if !terminal { self.flushNext() }
        }
    }

    /// Foundation's Int decoding accepts rounded decimal/exponent tokens. A
    /// protocol greeting is an identity contract, not an approximate number.
    /// Inspect the validated receipt's original numeric spellings at all
    /// negotiated version paths instead of changing ordinary business decoding.
    private func greetingHasExactVersions(
        _ payload: Data,
        hostVersion: Int,
        moduleVersion: Int,
        hello: BackendHello
    ) -> Bool {
        guard let index = try? TrainerJSON.indexEncodedNumbers(payload),
              case .object(let root) = index.root.nodes[0],
              let bodySlot = root["result"], case .object(let body) = index.root.nodes[bodySlot] else { return false }
        let bytes = Array(payload)
        func matches(_ fields: [String: Int], _ key: String, _ expected: Int) -> Bool {
            guard let node = fields[key], case .number(let ordinal) = index.root.nodes[node],
                  index.ranges.indices.contains(ordinal) else { return false }
            return String(decoding: bytes[index.ranges[ordinal]], as: UTF8.self) == String(expected)
        }
        guard matches(root, "protocolVersion", hostVersion),
              matches(root, "moduleProtocolVersion", moduleVersion),
              matches(body, "hostProtocolVersion", hostVersion) else { return false }
        if let rangeSlot = body["hostProtocolRange"] {
            guard let range = hello.hostProtocolRange,
                  case .object(let rangeFields) = index.root.nodes[rangeSlot],
                  matches(rangeFields, "minimum", range.minimum),
                  matches(rangeFields, "maximum", range.maximum) else { return false }
        }
        if body["lifecycleEventsVersion"] != nil {
            guard let version = hello.lifecycleEventsVersion,
                  matches(body, "lifecycleEventsVersion", version) else { return false }
        }
        return true
    }

    private func failProtocolMismatch(request: Request, diagnostic: String, outcomeUnknown: Bool) {
        terminalFailureReported = true
        greetingActivityPending = false
        cancelCurrentTimeout()
        current = nil
        let queued = takeQueuedRequests()
        process.stop()
        let failure = BackendFailure(
            code: "protocol_mismatch",
            presentation: "host.backend.error.protocolMismatch",
            diagnostic: diagnostic,
            recoveryPath: nil,
            presentationArguments: [],
            outcomeUnknown: outcomeUnknown
        )
        onProtocolMismatch?(failure)
        request.failed?(failure)
        request.completion?(false)
        complete(queued, success: false)
    }

    func rejectLifecycleSequence() {
        protocolViolation("Worker lifecycle event sequence is discontinuous.")
    }

    private func receive(_ received: BackendProcess.Received) {
        if received.isLifecycle {
            guard !terminalFailureReported, greetingVerified,
                  negotiatedCapabilities.contains(BackendProtocolCapability.lifecycleEventsV1),
                  let negotiated, let event = received.lifecycle, event.matches(negotiated) else {
                protocolViolation("Invalid Worker lifecycle event.")
                return
            }
            onLifecycleEvent?(event)
            return
        }
        guard let envelope = received.envelope, let id = envelope.id else {
            protocolViolation("Backend result is missing a request ID.")
            return
        }
        guard let request = current, id == request.id else {
            onLog?("Ignored a result for an unknown request.")
            return
        }
        guard envelope.type == "result" else {
            protocolViolation("Request \(id) received a non-result message.")
            return
        }
        guard let requirement else {
            protocolViolation("BackendClient is missing protocol expectations.")
            return
        }

        let hostVersion = envelope.protocolVersion
        let moduleVersion = envelope.moduleProtocolVersion
        let gameID = envelope.gameID
        let envelopeMatches: Bool
        let mismatchDiagnostic: () -> String
        if let negotiated {
            envelopeMatches = hostVersion == negotiated.hostProtocolVersion
                && moduleVersion == negotiated.moduleProtocolVersion
                && gameID == negotiated.gameID
            mismatchDiagnostic = {
                let actualHost = hostVersion.map(String.init) ?? "unknown"
                let actualModule = moduleVersion.map(String.init) ?? "unknown"
                let actualGame = gameID ?? "unknown"
                return "host expected v\(negotiated.hostProtocolVersion), actual \(actualHost); module expected v\(negotiated.moduleProtocolVersion), actual \(actualModule); game=\(actualGame)"
            }
        } else {
            let hostOK = hostVersion.map(requirement.hostProtocolRange.contains) ?? false
            let moduleOK = moduleVersion.map { actualModule in
                actualModule >= 1 && (requirement.moduleProtocolVersion.map { $0 == actualModule } ?? true)
            } ?? false
            envelopeMatches = hostOK && moduleOK && gameID == requirement.gameID
            mismatchDiagnostic = {
                let range = requirement.hostProtocolRange
                let expectedHost = range.minimum == range.maximum
                    ? "v\(range.minimum)" : "v\(range.minimum)...v\(range.maximum)"
                let expectedModule = requirement.moduleProtocolVersion.map { "v\($0)" } ?? "v1..."
                let actualHost = hostVersion.map(String.init) ?? "unknown"
                let actualModule = moduleVersion.map(String.init) ?? "unknown"
                let actualGame = gameID ?? "unknown"
                return "host expected \(expectedHost), actual \(actualHost); module expected \(expectedModule), actual \(actualModule); game=\(actualGame)"
            }
        }
        guard envelopeMatches else {
            failProtocolMismatch(
                request: request,
                diagnostic: mismatchDiagnostic(),
                outcomeUnknown: request.mayHaveMutated
            )
            return
        }

        guard let outcome = envelope.outcome else {
            protocolViolation("Request \(id) received an invalid result receipt.")
            return
        }
        let success: Bool
        let failure: BackendFailure?
        switch outcome {
        case .success: success = true; failure = nil
        case .failure(let error):
            success = false
            if request.pureObservation, error.outcomeUnknown, !error.earlierAction,
               error.code != "restart_required" {
                // This command cannot have started a gameplay mutation. A
                // broken route or unreadable result is not a new write.
                failure = BackendFailure(
                    code: "observation_unavailable",
                    presentation: "host.backend.error.observationUnavailable",
                    diagnostic: error.diagnostic, recoveryPath: error.recoveryPath,
                    presentationArguments: [], terminal: error.terminal
                )
            } else if request.pureObservation, error.code == "restart_required", !error.earlierAction {
                failure = BackendFailure(code: error.code, presentation: error.presentation,
                    diagnostic: error.diagnostic, recoveryPath: error.recoveryPath,
                    presentationArguments: error.presentationArguments, terminal: error.terminal)
            } else { failure = error }
        }
        let terminal = failure?.terminal ?? false
        var reply = BackendReply(
            requestID: request.id,
            command: request.command,
            hostProtocolVersion: hostVersion!,
            moduleProtocolVersion: moduleVersion!,
            gameID: gameID!,
            operation: TrainerTextToken(key: request.operation, arguments: request.operationArguments),
            announceSuccess: request.announceSuccess,
            success: success,
            projectedResult: received.result,
            projectedState: received.state,
            deferredBody: received.deferredBody,
            failure: failure,
            targetScope: envelope.targetScope,
            hello: success && request.command == "hello"
                ? (try? JSONDecoder().decode(BackendHello.Read.self, from: received.payload))?.result : nil,
            save: success && TrainerSaveRequest.Command(rawValue: request.command) != nil
                ? (try? JSONDecoder().decode(BackendSaveReply.Read.self, from: received.payload))?.result : nil,
            managementPayload: success && (BackendManagementCommand(rawValue: request.command) != nil
                || BackendReply.carriesDiagnostics(received.result, received.deferredBody))
                ? received.payload : nil
        )

        if request.command == "hello" {
            let workerRange = reply.hello?.effectiveHostProtocolRange
            let workerCapabilities = reply.hello?.effectiveCapabilities ?? []
            let negotiatedHost = workerRange.flatMap { requirement.hostProtocolRange.negotiated(with: $0) }
            guard reply.success,
                  let hostVersion, let moduleVersion,
                  let hello = reply.hello,
                  greetingHasExactVersions(received.payload, hostVersion: hostVersion, moduleVersion: moduleVersion, hello: hello),
                  hello.matches(gameID: requirement.gameID, protocolVersion: hostVersion),
                  negotiatedHost == hostVersion,
                  requirement.requiredCapabilities.isSubset(of: workerCapabilities)
            else {
                failProtocolMismatch(
                    request: request,
                    diagnostic: "Worker did not return a compatible typed hello.",
                    outcomeUnknown: false
                )
                return
            }
            negotiated = BackendProtocolExpectation(
                gameID: requirement.gameID,
                hostProtocolVersion: hostVersion,
                moduleProtocolVersion: moduleVersion,
                hostProtocolRange: workerRange!
            )
            negotiatedCapabilities = workerCapabilities
            greetingVerified = true
            onLifecycleCapability?(workerCapabilities.contains(BackendProtocolCapability.lifecycleEventsV1))
        }
        cancelCurrentTimeout()
        current = nil
        if terminal { terminalFailureReported = true }
        deliveringReply = true
        let applyStarted = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
        if !request.internalGreeting { onReply?(&reply) }
        let cancelled = terminal ? takeQueuedRequests() :
            (failure?.outcomeUnknown == true ? takeUnsafeQueuedRequests() : [])
        request.reply?(reply)
        request.completion?(success)
        complete(cancelled, success: false)
        if terminal { process.stop() }
        BackendOperationProfile.emit("host.reply_callbacks", id: request.id, command: request.command,
            seconds: BackendOperationProfile.now() - applyStarted, log: onLog)
        BackendOperationProfile.emit("host.end_to_end", id: request.id, command: request.command,
            seconds: BackendOperationProfile.now() - request.admittedAt, log: onLog)
        deliveringReply = false
        flushNext()
    }

    private func receiveStderr(_ message: String) {
        let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { stderrTail = String((stderrTail + "\n" + clean).suffix(4000)) }
        guard let onScopedStderr else {
            if !clean.isEmpty { onStderr?(clean) }
            return
        }
        // FileHandle reads can split lines and mix output from two requests.
        var batch = ""
        var batchID: String?
        func appendLine(_ text: String, requestID: String?) {
            if !batch.isEmpty && batchID != requestID {
                onScopedStderr(batch, batchID)
                batch = ""
            }
            batchID = requestID
            if !batch.isEmpty { batch += "\n" }
            batch += text
        }
        let parts = message.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            scopedStderrLine += part
            if index < parts.count - 1 {
                let fields = scopedStderrLine.split(separator: " ", maxSplits: 2)
                if fields.count == 3, fields[0] == "MGT-REQUEST", UUID(uuidString: String(fields[1])) != nil {
                    appendLine(String(fields[2]), requestID: String(fields[1]))
                } else if !scopedStderrLine.isEmpty {
                    appendLine(scopedStderrLine, requestID: nil)
                }
                scopedStderrLine = ""
            } else if scopedStderrLine.utf8.count > 65_536 {
                appendLine(scopedStderrLine, requestID: nil)
                scopedStderrLine = ""
            }
        }
        if !batch.isEmpty { onScopedStderr(batch, batchID) }
    }

    /// Returns the same deadline for the worker, which reads the request later.
    private func scheduleTimeout(for request: Request) -> UInt64 {
        cancelCurrentTimeout()
        // The deadline starts at dispatch, even if the actor has not yet
        // scheduled the timer. Like DispatchTime, exclude system sleep.
        let deadline = SuspendingClock.now + .seconds(request.timeout)
        let workerDeadline = BackendRequestDeadline.after(request.timeout)
        let id = request.id
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .suspending) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.requestTimedOut(id: id)
        }
        return workerDeadline
    }

    private func requestTimedOut(id: String) {
        guard !terminalFailureReported, let request = current, request.id == id else { return }
        terminalFailureReported = true
        let outstanding = takeOutstandingRequests()
        let failure = BackendFailure(
            code: "backend_timeout",
            presentation: "host.backend.error.timeout",
            diagnostic: "request=\(request.command) id=\(request.id) timeout=\(String(format: "%.1f", request.timeout))s",
            recoveryPath: nil,
            presentationArguments: [],
            outcomeUnknown: request.mayHaveMutated
        )
        onClientError?(failure, true)
        process.stop()
        complete(outstanding, success: false, failure: failure, activeID: request.id)
    }

    private func protocolViolation(_ message: String) {
        guard !terminalFailureReported else { return }
        terminalFailureReported = true
        let outcomeUnknown = current.map { $0.mayHaveMutated } ?? false
        let activeID = current?.id
        let outstanding = takeOutstandingRequests()
        let failure = BackendFailure(
            code: "backend_protocol_error",
            presentation: "host.backend.error.protocolError",
            diagnostic: message,
            recoveryPath: nil,
            presentationArguments: [],
            outcomeUnknown: outcomeUnknown
        )
        onClientError?(failure, true)
        process.stop()
        complete(outstanding, success: false, failure: failure, activeID: activeID)
    }

    private func terminated(_ status: Int32) {
        // BackendProcess drains the pipe before termination is delivered.
        // EOF terminates a final fragment even if the worker omitted LF.
        if !scopedStderrLine.isEmpty { receiveStderr("\n") }
        let activeID = current?.id
        let failure = reportInterruptedRequest()
        terminalFailureReported = true
        let outstanding = takeOutstandingRequests()
        complete(outstanding, success: false, failure: failure, activeID: activeID)
        onTermination?(status, stderrTail.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func reportInterruptedRequest() -> BackendFailure? {
        guard !terminalFailureReported, let request = current else { return nil }
        let failure = BackendFailure(
            code: "backend_interrupted",
            presentation: request.command == "hello" ? "host.backend.error.unavailable"
                : request.pureObservation ? "host.backend.error.observationUnavailable" : "host.backend.error.outcomeUnknown",
            diagnostic: "request=\(request.command) id=\(request.id)", recoveryPath: nil,
            presentationArguments: [], outcomeUnknown: request.mayHaveMutated
        )
        onClientError?(failure, true)
        return failure
    }

    private func flushNext() {
        guard current == nil, !deliveringReply else { return }
        if !queue.isEmpty {
            dispatch(queue.removeFirst())
        } else if greetingActivityPending {
            // All waiting work became stale. No business start/reply will
            // clear admission, so release the private greeting activity.
            greetingActivityPending = false
            onGreetingDrained?()
        }
    }

    private func cancelCurrentTimeout() {
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    private func takeQueuedRequests() -> [Request] {
        let queued = queue
        queue.removeAll()
        return queued
    }

    /// A lifetime-aware owner may retain independent work or work for a new
    /// target. Unclassified queued work retains the conservative cancellation.
    private func takeUnsafeQueuedRequests() -> [Request] {
        let pending = takeQueuedRequests()
        var cancelled: [Request] = []
        for request in pending {
            if request.canDispatch?() == true {
                queue.append(request)
            } else {
                cancelled.append(request)
            }
        }
        return cancelled
    }

    private func takeOutstandingRequests() -> [Request] {
        greetingActivityPending = false
        cancelCurrentTimeout()
        var requests: [Request] = []
        if let active = current { requests.append(active) }
        current = nil
        requests.append(contentsOf: takeQueuedRequests())
        deliveringReply = false
        return requests
    }

    private var cancelledFailure: BackendFailure {
        BackendFailure(code: "backend_cancelled", presentation: "host.backend.error.notSent",
            diagnostic: nil, recoveryPath: nil, presentationArguments: [])
    }

    private func complete(_ requests: [Request], success: Bool, failure: BackendFailure? = nil, activeID: String? = nil) {
        for request in requests {
            if !success { request.failed?(request.id == activeID ? failure ?? cancelledFailure : cancelledFailure) }
            request.completion?(success)
        }
    }
}
