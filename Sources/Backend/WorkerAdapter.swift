import Foundation

/// The worker is built with one module. Game payloads do not enter the Host ABI.
protocol WorkerAdapter: AnyObject {
    init(dataDirectory: URL) throws
    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply
    func response(_ request: BackendRequest<BackendFields>) throws -> any WorkerResponse
    func stateForError() -> WorkerReply?
    func replyReplayed()
    func close()
    /// A worker may start a copy of itself for one bounded task. Returns the exit status.
    static func helper(_ mode: String) -> Int32
}

extension WorkerAdapter {
    func response(_ request: BackendRequest<BackendFields>) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.params.mapValues(\.foundation), requestID: request.id)
    }

    func stateForError() -> WorkerReply? { nil }
    func replyReplayed() {}
    static func helper(_ mode: String) -> Int32 { 64 }
}

/// Dispatch returns before encoding. An encoding failure after a mutation
/// must be reported as an unknown outcome, never as a rejected request.
protocol WorkerResponse {
    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data
}

struct TypedWorkerReply<Body: Codable>: WorkerResponse {
    let body: Body
    let target: BackendTargetScope

    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
        try JSONEncoder().encode(BackendResult(id: id, identity: identity, targetScope: target, outcome: .success(body)))
    }
}

struct WorkerReply: WorkerResponse {
    let payload: [String: Any]
    let target: [String: Any]

    init(_ payload: [String: Any], target: [String: Any] = ["kind": "independent"]) {
        self.payload = payload
        self.target = target
    }

    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
        try TypedWorkerReply(body: payload.mapValues(BackendValue.init), target: BackendTargetScope(evidence: target))
            .encode(id: id, identity: identity)
    }
}

typealias WorkerFailure = BackendFailure

extension BackendFailure: Error {
    init(_ code: String, _ presentation: String, diagnostic: String? = nil,
         arguments: [String] = [], recoveryPath: String? = nil) {
        self.init(code: code, presentation: presentation, diagnostic: diagnostic,
                  recoveryPath: recoveryPath, presentationArguments: arguments,
                  outcomeUnknown: code == "outcome_unknown")
    }

    static func invalid(_ reason: String) -> Self {
        Self("invalid_request", "host.backend.error.invalidRequest", diagnostic: reason)
    }

    // Standalone diagnostic reports also embed this detail outside RPC.
    var fields: [String: Any] {
        var value: [String: Any] = ["code": code, "presentation": presentation]
        value["diagnostic"] = diagnostic
        value["recoveryPath"] = recoveryPath
        if !presentationArguments.isEmpty { value["arguments"] = presentationArguments }
        return value
    }
}
