import Foundation

/// Exact terminal receipt released, but the business result was not proved.
/// WorkerRouter reports this separately from a settled operation.
struct RecoveredUnconfirmedOutcome: Error {}

/// The exact native receipt proved that the original action did not start.
struct RecoveredNotStartedOutcome: Error {}


/// One optional game-owned observer per Worker process. Its only output is a
/// finite lifecycle signal; log contents and paths never enter the JSONL wire.
protocol WorkerLifecycleObserver: AnyObject {
    func observe(_ request: BackendLifecycleRequest) -> Bool
    func stop()
}


/// The worker is built with one module. Game payloads do not enter the Host ABI.
protocol WorkerAdapter: AnyObject {
    init(dataDirectory: URL) throws
    func configureSessionIdentity(_ identity: BackendProtocolExpectation)
    func response(_ request: WorkerInvocation) throws -> any WorkerResponse
    func stateForError() -> WorkerErrorObservation?
    func replyReplayed()
    func close()
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)?
    /// A worker may start a copy of itself for one bounded task. Returns the exit status.
    static func helper(_ mode: String) -> Int32
    /// Settle the outcome a lost worker left unknown for `requestID` from the
    /// game's own retained receipt, never by sending anything again. True only
    /// when that exact request is now settled. Modules without proof say false.
    func recoverOutcome(requestID: String) throws -> Bool
}

extension WorkerAdapter {
    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {}
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? { nil }
    func stateForError() -> WorkerErrorObservation? { nil }
    func replyReplayed() {}
    func recoverOutcome(requestID: String) throws -> Bool { false }
    static func helper(_ mode: String) -> Int32 { 64 }
}

/// The router sends only typed, already admitted data to the selected module.
struct WorkerInvocation {
    let id: String
    let command: String
    let params: BackendFields
    /// The Host's `BackendRequestDeadline`, if it sent one. The Host stops
    /// waiting then, however late this request arrived.
    var deadline: UInt64? = nil

    /// When a command with this contract `timeout` must have its answer. The
    /// Host stops waiting at that timeout, counted from when it dispatched the
    /// request, which may be well before it arrived here. A second is kept for
    /// the reply itself.
    func replyDeadline(timeout: TimeInterval) -> ContinuousClock.Instant {
        let received = ContinuousClock.now
        var remaining = Duration.seconds(timeout)
        if let deadline {
            let now = BackendRequestDeadline.now()
            remaining = min(remaining, .nanoseconds(Int64(clamping: deadline > now ? deadline - now : 0)))
        }
        return received.advanced(by: remaining - .seconds(1))
    }

    /// Old domain implementations may still use local object models. A Save
    /// Editor codec must refuse an integer it could only write rounded.
    func moduleParameters() -> [String: Any] {
        let exactIntegers = command.hasPrefix("save_editor_")
        return params.mapValues { $0.foundation(exactIntegers: exactIntegers) }
    }
}

struct WorkerErrorObservation {
    let fields: BackendFields
    let target: BackendTargetScope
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

extension BackendTargetScope {
    init(evidence: [String: Any]?) {
        switch evidence?["kind"] as? String {
        case "independent": self = .independent
        case "process": self = .process((evidence?["pid"] as? NSNumber).flatMap(Int.init(exactly:)))
        default: self = .observation
        }
    }
}

/// A module's local object model, never a router request or response.
struct WorkerReply {
    let payload: [String: Any]
    let target: [String: Any]

    init(_ payload: [String: Any], target: [String: Any] = ["kind": "independent"]) {
        self.payload = payload
        self.target = target
    }

    init(_ payload: [String: Any], scope: BackendTargetScope) {
        self.payload = payload
        switch scope {
        case .independent:
            target = ["kind": "independent"]
        case .observation:
            target = ["kind": "observation"]
        case .process(let pid):
            target = pid.map { ["kind": "process", "pid": $0] } ?? ["kind": "observation"]
        }
    }

    private struct FieldsResponse: WorkerResponse {
        let target: BackendTargetScope
        let body: () throws -> BackendFields

        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            try TypedWorkerReply(body: body(), target: target).encode(id: id, identity: identity)
        }
    }

    var wireResponse: any WorkerResponse {
        FieldsResponse(target: BackendTargetScope(evidence: target)) { try payload.mapValues(BackendValue.init) }
    }

    var errorObservation: WorkerErrorObservation? {
        guard let fields = try? payload.mapValues(BackendValue.init),
              (try? JSONEncoder().encode(fields)) != nil else { return nil }
        return WorkerErrorObservation(fields: fields, target: BackendTargetScope(evidence: target))
    }
}

/// Management receipts that also return module-owned observation fields.
/// Only shared shapes are projected here; irregular or future values stay
/// exactly where the module put them.
struct MixedWorkerManagementResponse: WorkerResponse {
    enum Layout { case profileLoad, diagnostics }
    let reply: WorkerReply
    let layout: Layout

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private static func objectRows(_ value: BackendValue?) -> [BackendFields]? {
        guard case .array(let items) = value else { return nil }
        let fields = items.compactMap { item -> BackendFields? in
            if case .object(let row) = item { return row }
            return nil
        }
        return fields.count == items.count ? fields : nil
    }

    private struct ProfileLoad: Codable {
        let opaque: BackendFields
        let profiles: [BackendFields]?
        let loadedProfile: String?
        let shortcuts: BackendValue?

        init(_ payload: BackendFields) {
            var opaque = payload
            profiles = objectRows(payload["profiles"])
            if profiles != nil { opaque["profiles"] = nil }
            if case .string(let name) = opaque["loadedProfile"] {
                loadedProfile = name
                opaque["loadedProfile"] = nil
            } else { loadedProfile = nil }
            shortcuts = opaque.removeValue(forKey: "shortcuts")
            self.opaque = opaque
        }

        init(from decoder: Decoder) throws {
            self.init(try decoder.singleValueContainer().decode(BackendFields.self))
        }

        func encode(to encoder: Encoder) throws {
            var keys = encoder.container(keyedBy: Key.self)
            for (key, value) in opaque { try keys.encode(value, forKey: Key(stringValue: key)) }
            try keys.encodeIfPresent(profiles, forKey: Key(stringValue: "profiles"))
            try keys.encodeIfPresent(loadedProfile, forKey: Key(stringValue: "loadedProfile"))
            try keys.encodeIfPresent(shortcuts, forKey: Key(stringValue: "shortcuts"))
        }
    }

    private struct Diagnostics: Codable {
        let opaque: BackendFields
        let checks: [BackendFields]?
        let state: BackendFields?

        init(_ payload: BackendFields) {
            var opaque = payload
            checks = objectRows(payload["checks"])
            if checks != nil { opaque["checks"] = nil }
            if case .object(let fields) = opaque["state"] {
                state = fields
                opaque["state"] = nil
            } else { state = nil }
            self.opaque = opaque
        }

        init(from decoder: Decoder) throws {
            self.init(try decoder.singleValueContainer().decode(BackendFields.self))
        }

        func encode(to encoder: Encoder) throws {
            var keys = encoder.container(keyedBy: Key.self)
            for (key, value) in opaque { try keys.encode(value, forKey: Key(stringValue: key)) }
            try keys.encodeIfPresent(checks, forKey: Key(stringValue: "checks"))
            try keys.encodeIfPresent(state, forKey: Key(stringValue: "state"))
        }
    }

    private struct DiagnosticsEnvelope: Codable {
        let opaque: BackendFields
        let diagnostics: Diagnostics?

        init(_ payload: BackendFields) {
            var opaque = payload
            if case .object(let report) = opaque["diagnostics"] {
                diagnostics = Diagnostics(report)
                opaque["diagnostics"] = nil
            } else { diagnostics = nil }
            self.opaque = opaque
        }

        init(from decoder: Decoder) throws {
            self.init(try decoder.singleValueContainer().decode(BackendFields.self))
        }

        func encode(to encoder: Encoder) throws {
            var keys = encoder.container(keyedBy: Key.self)
            for (key, value) in opaque { try keys.encode(value, forKey: Key(stringValue: key)) }
            try keys.encodeIfPresent(diagnostics, forKey: Key(stringValue: "diagnostics"))
        }
    }

    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
        let fields = try reply.payload.mapValues(BackendValue.init)
        let target = BackendTargetScope(evidence: reply.target)
        switch layout {
        case .profileLoad:
            return try TypedWorkerReply(body: ProfileLoad(fields), target: target).encode(id: id, identity: identity)
        case .diagnostics:
            return try TypedWorkerReply(body: DiagnosticsEnvelope(fields), target: target).encode(id: id, identity: identity)
        }
    }
}

/// The shipped Hades modules share offline inventory and newer-profile
/// management. Their mixed live/detached load replies remain module-owned.
struct OfflineProfileMetadataResponse: WorkerResponse {
    private struct Body: Codable {
        var profiles: [BackendProfileEntry]?
        var saved: Bool?
        var deleted: Bool?
        var name: String?
        var profileBytes: String?
        var shortcuts: BackendFields?
        var desired: BackendFields?
        var profileRecoveryPath: String?
    }

    let reply: WorkerReply
    // Some commands promise an inventory (or a byte export); the general
    // metadata response also permits a standalone saved/deleted summary.
    var requiresInventoryOrExport = false

    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
        let payload = reply.payload
        let body: Body
        if requiresInventoryOrExport, let bytes = payload["profileBytes"] as? String {
            // Export is opaque. It is not an inventory or a request to decode the profile.
            body = Body(profileBytes: bytes)
        } else {
            let rows = payload["profiles"] as? [[String: Any]]
            guard !requiresInventoryOrExport || rows != nil else { throw BackendStorageError.malformed }
            let profiles = try rows?.map { row -> BackendProfileEntry in
                guard let id = row["id"] as? String, let name = row["name"] as? String,
                      let updatedAt = row["updatedAt"] as? String else { throw BackendStorageError.malformed }
                return BackendProfileEntry(id: id, name: name, updatedAt: updatedAt,
                    newerSchemaVersion: row["newerSchemaVersion"] as? String,
                    newerPayloadVersion: row["newerPayloadVersion"] as? String,
                    shortcuts: try (row["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init))
            }
            body = Body(profiles: profiles, saved: payload["saved"] as? Bool, deleted: payload["deleted"] as? Bool,
                        name: payload["name"] as? String, profileBytes: payload["profileBytes"] as? String,
                        shortcuts: try (payload["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init),
                        desired: try (payload["desired"] as? [String: Any])?.mapValues(BackendValue.init),
                        profileRecoveryPath: payload["profileRecoveryPath"] as? String)
        }
        return try TypedWorkerReply(body: body, target: BackendTargetScope(evidence: reply.target)).encode(id: id, identity: identity)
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

    /// The same failure when an earlier action's result is the unknown one,
    /// and this request was refused because of it or only read it.
    var aboutEarlierAction: Self { aboutEarlierAction(requestID: nil) }

    func aboutEarlierAction(requestID: String?) -> Self {
        var failure = self
        failure.earlierAction = true
        failure.earlierRequestID = requestID
        return failure
    }

    var asCompletedUnconfirmed: Self {
        var failure = self
        failure.outcomeUnknown = true
        failure.completedUnconfirmed = true
        return failure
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
