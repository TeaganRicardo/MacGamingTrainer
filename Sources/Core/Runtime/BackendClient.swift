import CoreFoundation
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

    public init(key: String, arguments: [String] = []) {
        self.key = key
        self.arguments = arguments
    }
}

struct BackendProtocolExpectation {
    let gameID: String
    let hostProtocolVersion: Int
    let moduleProtocolVersion: Int
}

package struct BackendFailure: Equatable {
    package let code: String
    package let presentation: String
    let diagnostic: String?
    package let recoveryPath: String?
    /// Optional positional arguments for a presentation key. A game module
    /// sends the bare key and the values it needs; Core carries them without
    /// knowing the wording, and the owning module renders the sentence.
    package let presentationArguments: [String]
    package var outcomeUnknown = false
}

enum BackendTargetScope {
    case independent, observation, process(Int?)

    init(evidence: [String: Any]?) {
        switch evidence?["kind"] as? String {
        case "independent": self = .independent
        case "process": self = .process(evidence?["pid"] as? Int)
        default: self = .observation
        }
    }

    var isProcess: Bool {
        if case .process = self { return true }
        return false
    }
}

package struct BackendReply {
    let requestID: String
    let command: String
    let hostProtocolVersion: Int
    let moduleProtocolVersion: Int
    let gameID: String
    /// Language-neutral operation identity. Diagnostics log the key; the UI
    /// resolves the wording through the owning presentation layer.
    let operation: TrainerTextToken
    let announceSuccess: Bool
    package let success: Bool
    package let result: [String: Any]?
    package let state: [String: Any]?
    package let failure: BackendFailure?
    let targetScope: BackendTargetScope
    var targetAccepted = false
    var admittedObservation: UUID?
}

/// Game-agnostic request lifecycle around BackendProcess. It owns JSONL request
/// IDs, one-at-a-time ordering, queue coalescing, timeouts and host/module
/// protocol verification. A game model only interprets the opaque result/state.
final class BackendClient {
    private struct Request {
        let id: String
        let admittedAt: TimeInterval
        let command: String
        let params: [String: Any]
        let operation: String
        let operationArguments: [String]
        let coalesceKey: String?
        let announceSuccess: Bool
        let timeout: TimeInterval
        let canDispatch: (() -> Bool)?
        let started: (() -> Void)?
        let reply: ((BackendReply) -> Void)?
        let failed: ((BackendFailure) -> Void)?
        let completion: ((Bool) -> Void)?
    }

    private struct Receipt {
        let success: Bool
        let result: [String: Any]?
        let state: [String: Any]?
        let failure: BackendFailure?
        let terminal: Bool

        init?(_ message: [String: Any]) {
            guard let success = Self.jsonBoolean(message["ok"]) else { return nil }
            self.success = success
            state = message["state"] as? [String: Any]
            guard message["state"] == nil || state != nil else { return nil }

            if success {
                guard let result = message["result"] as? [String: Any], message["error"] == nil else { return nil }
                self.result = result
                failure = nil
                terminal = false
            } else {
                guard message["result"] == nil,
                      let detail = message["error"] as? [String: Any],
                      let code = detail["code"] as? String,
                      let presentation = detail["presentation"] as? String else { return nil }
                let diagnostic = detail["diagnostic"] as? String
                let recoveryPath = detail["recoveryPath"] as? String
                let arguments = detail["arguments"] as? [String]
                let outcomeUnknown = Self.jsonBoolean(detail["outcomeUnknown"])
                let terminal = Self.jsonBoolean(detail["terminal"])
                guard detail["diagnostic"] == nil || diagnostic != nil,
                      detail["recoveryPath"] == nil || recoveryPath != nil,
                      detail["arguments"] == nil || arguments != nil,
                      detail["outcomeUnknown"] == nil || outcomeUnknown != nil,
                      detail["terminal"] == nil || terminal != nil,
                      code != "outcome_unknown" || outcomeUnknown != false else { return nil }

                result = nil
                failure = BackendFailure(
                    code: code,
                    presentation: presentation,
                    diagnostic: diagnostic,
                    recoveryPath: recoveryPath,
                    presentationArguments: arguments ?? [],
                    outcomeUnknown: outcomeUnknown ?? (code == "outcome_unknown")
                )
                self.terminal = terminal ?? false
            }
        }

        private static func jsonBoolean(_ field: Any?) -> Bool? {
            guard let number = field as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
    }

    private let process: BackendProcess
    private let maxQueueDepth: Int
    private var expectation: BackendProtocolExpectation?
    private var current: Request?
    private var queue: [Request] = []
    private var currentTimeoutWorkItem: DispatchWorkItem?
    private var deliveringReply = false
    private var terminalFailureReported = false
    private var stderrTail = ""
    private var scopedStderrLine = ""
    private(set) var lastDispatchedRequestID: String?

    private var onRequestStarted: ((TrainerTextToken, Bool) -> Void)?
    private var onReply: ((inout BackendReply) -> Void)?
    private var onProtocolMismatch: ((BackendFailure) -> Void)?
    private var onStderr: ((String) -> Void)?
    private var onScopedStderr: ((String, String?) -> Void)?
    private var onLog: ((String) -> Void)?
    private var onTermination: ((Int32, String) -> Void)?
    private var onClientError: ((BackendFailure, Bool) -> Void)?

    init(process: BackendProcess = BackendProcess(), maxQueueDepth: Int = 64) {
        self.process = process
        self.maxQueueDepth = max(1, maxQueueDepth)
    }

    var isRunning: Bool { process.isRunning }
    var isStarted: Bool { process.isStarted }
    var hasInFlightRequest: Bool { current != nil }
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
        onScopedStderr: ((String, String?) -> Void)? = nil
    ) throws {
        guard !process.isStarted else { return }
        self.expectation = expectation
        self.onRequestStarted = onRequestStarted
        self.onReply = onReply
        self.onProtocolMismatch = onProtocolMismatch
        self.onStderr = onStderr
        self.onScopedStderr = onScopedStderr
        scopedStderrLine = ""
        lastDispatchedRequestID = nil
        self.onLog = onLog
        self.onTermination = onTermination
        self.onClientError = onClientError
        stderrTail = ""
        deliveringReply = false
        terminalFailureReported = false
        cancelCurrentTimeout()
        current = nil
        queue.removeAll()

        try process.start(
            scriptURL: scriptURL,
            gameID: expectation.gameID,
            onMessage: { [weak self] message in self?.receive(message) },
            onProtocolError: { [weak self] message in self?.protocolViolation(message) },
            onStderr: { [weak self] message in self?.receiveStderr(message) },
            onTermination: { [weak self] status in self?.terminated(status) },
            onProfile: { [weak self] record in self?.onLog?(record) }
        )
    }

    func flushStderr() {
        process.flushStderr { [weak self] message in
            self?.receiveStderr(message)
        }
    }

    func send(
        _ command: String,
        params: [String: Any] = [:],
        operation: String,
        operationArguments: [String] = [],
        coalesceKey: String? = nil,
        announceSuccess: Bool = true,
        timeout: TimeInterval = 6.0,
        canDispatch: (() -> Bool)? = nil,
        started: (() -> Void)? = nil,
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
        let request = Request(
            id: UUID().uuidString,
            admittedAt: admissionStarted,
            command: command,
            params: params,
            operation: operation,
            operationArguments: operationArguments,
            coalesceKey: coalesceKey,
            announceSuccess: announceSuccess,
            timeout: timeout.isFinite && timeout > 0 ? timeout : 6.0,
            canDispatch: canDispatch,
            started: started,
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
            replaced.failed?(cancelledFailure)
            replaced.completion?(false)
            onLog?("合并排队 \(request.command) · \(key)")
            return
        }
        guard queue.count < maxQueueDepth else {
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
        onLog?("排队 \(request.command) · \(request.id)")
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
        BackendOperationProfile.emit("host.request_queue", id: request.id, command: request.command,
            seconds: BackendOperationProfile.now() - request.admittedAt, log: onLog)
        current = request
        lastDispatchedRequestID = request.id
        request.started?()
        onRequestStarted?(TrainerTextToken(key: request.operation, arguments: request.operationArguments), request.announceSuccess)
        let sendStarted = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
        scheduleTimeout(for: request)
        onLog?("请求 \(request.command) · \(request.id) · timeout=\(String(format: "%.1f", request.timeout))s")
        process.send(["id": request.id, "command": request.command, "params": request.params]) { [weak self] failure in
            guard let self, self.current?.id == request.id, !self.terminalFailureReported else { return }
            BackendOperationProfile.emit("host.request_encode_write", id: request.id, command: request.command,
                seconds: BackendOperationProfile.now() - sendStarted, log: self.onLog)
            guard let failure else { return }
            self.terminalFailureReported = failure.terminal
            self.cancelCurrentTimeout()
            self.current = nil
            let queued = failure.terminal ? self.takeQueuedRequests() : []
            self.deliveringReply = true
            let requestFailure = BackendFailure(
                code: "backend_send_failed",
                presentation: "host.backend.error.sendFailed",
                diagnostic: failure.error.localizedDescription,
                recoveryPath: nil,
                presentationArguments: [],
                outcomeUnknown: failure.outcomeUnknown
            )
            self.onClientError?(requestFailure, failure.terminal)
            if failure.terminal { self.process.stop() }
            request.failed?(requestFailure)
            request.completion?(false)
            self.complete(queued, success: false)
            self.deliveringReply = false
            if !failure.terminal { self.flushNext() }
        }
    }


    private func receive(_ message: [String: Any]) {
        guard let id = message["id"] as? String else {
            protocolViolation("后端结果缺少 request id。")
            return
        }
        guard let request = current, id == request.id else {
            onLog?("忽略未知请求结果 \(id)")
            return
        }
        guard message["type"] as? String == "result" else {
            protocolViolation("请求 \(id) 收到非 result 消息。")
            return
        }
        guard let expectation else {
            protocolViolation("BackendClient 缺少协议期望值。")
            return
        }

        let hostVersion = message["protocolVersion"] as? Int
        let moduleVersion = message["moduleProtocolVersion"] as? Int
        let gameID = message["gameID"] as? String
        guard hostVersion == expectation.hostProtocolVersion,
              moduleVersion == expectation.moduleProtocolVersion,
              gameID == expectation.gameID else {
            terminalFailureReported = true
            cancelCurrentTimeout()
            current = nil
            let queued = takeQueuedRequests()
            process.stop()
            let actualHost = hostVersion.map(String.init) ?? "未知"
            let actualModule = moduleVersion.map(String.init) ?? "未知"
            let actualGame = gameID ?? "未知"
            let failure = BackendFailure(
                code: "protocol_mismatch",
                presentation: "host.backend.error.protocolMismatch",
                diagnostic: "host expected v\(expectation.hostProtocolVersion), actual \(actualHost); module expected v\(expectation.moduleProtocolVersion), actual \(actualModule); game=\(actualGame)",
                recoveryPath: nil,
                presentationArguments: [], outcomeUnknown: true
            )
            onProtocolMismatch?(failure)
            request.failed?(failure)
            request.completion?(false)
            complete(queued, success: false)
            return
        }

        guard let receipt = Receipt(message) else {
            protocolViolation("请求 \(id) 收到无效的结果回执。")
            return
        }
        var reply = BackendReply(
            requestID: request.id,
            command: request.command,
            hostProtocolVersion: hostVersion!,
            moduleProtocolVersion: moduleVersion!,
            gameID: gameID!,
            operation: TrainerTextToken(key: request.operation, arguments: request.operationArguments),
            announceSuccess: request.announceSuccess,
            success: receipt.success,
            result: receipt.result,
            state: receipt.state,
            failure: receipt.failure,
            targetScope: BackendTargetScope(evidence: message["targetScope"] as? [String: Any])
        )

        cancelCurrentTimeout()
        current = nil
        if receipt.terminal { terminalFailureReported = true }
        deliveringReply = true
        let applyStarted = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
        onReply?(&reply)
        let cancelled = receipt.terminal ? takeQueuedRequests() :
            (receipt.failure?.outcomeUnknown == true ? takeUnsafeQueuedRequests() : [])
        request.reply?(reply)
        request.completion?(receipt.success)
        complete(cancelled, success: false)
        if receipt.terminal { process.stop() }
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

    private func scheduleTimeout(for request: Request) {
        cancelCurrentTimeout()
        let item = DispatchWorkItem { [weak self] in
            self?.requestTimedOut(id: request.id)
        }
        currentTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + request.timeout, execute: item)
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
            outcomeUnknown: true
        )
        onClientError?(failure, true)
        process.stop()
        complete(outstanding, success: false, failure: failure, activeID: request.id)
    }

    private func protocolViolation(_ message: String) {
        guard !terminalFailureReported else { return }
        terminalFailureReported = true
        let outcomeUnknown = current != nil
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
            code: "backend_interrupted", presentation: "host.backend.error.outcomeUnknown",
            diagnostic: "request=\(request.command) id=\(request.id)", recoveryPath: nil,
            presentationArguments: [], outcomeUnknown: true
        )
        onClientError?(failure, true)
        return failure
    }

    private func flushNext() {
        guard current == nil, !deliveringReply, !queue.isEmpty else { return }
        dispatch(queue.removeFirst())
    }

    private func cancelCurrentTimeout() {
        currentTimeoutWorkItem?.cancel()
        currentTimeoutWorkItem = nil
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
