import Foundation

/// One serial router and replay window per worker process. Cache the encoded
/// receipt, not adapter-owned state or the path to an already consumed file.
final class WorkerRouter {
    private let adapter: any WorkerAdapter
    private let identity = WorkerConfiguration.identity
    private let hello: TypedWorkerReply<BackendHello>
    private var receipts: [Data: (fingerprint: Data, reply: Data)] = [:]
    private var order: [Data] = []

    init(adapter: any WorkerAdapter) throws {
        self.adapter = adapter
        let game = try JSONDecoder().decode(BackendFields.self, from: Data(WorkerConfiguration.gameJSON.utf8))
        hello = TypedWorkerReply(body: BackendHello(backendVersion: WorkerConfiguration.backendVersion,
            hostProtocolVersion: identity.hostProtocolVersion, game: game), target: .independent)
    }

    func errorReply(_ id: String?, _ failure: WorkerFailure, state: WorkerReply? = nil,
                    terminal: Bool = false) throws -> Data {
        var detail = failure
        if terminal {
            detail.outcomeUnknown = true
            detail.terminal = true
        }
        var evidence: BackendFields?
        if let state, JSONSerialization.isValidJSONObject(state.payload) {
            evidence = try state.payload.mapValues(BackendValue.init)
        }
        let target = evidence == nil ? nil : state.map { BackendTargetScope(evidence: $0.target) }
        return try JSONEncoder().encode(BackendResult<BackendFields>(
            id: id, identity: identity, targetScope: target, state: evidence, outcome: .failure(detail)))
    }

    // Modules also validate IDs for their own adapter receipts.
    static func validID(_ value: String?) -> String? {
        BackendInboundRequest.validatedName(value)
    }

    /// JSON encoders may write 1.0 as 1. Record numeric kinds in the same
    /// canonical object order so those two mutations cannot share a receipt.
    private func fingerprint(_ request: BackendFields) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = try encoder.encode(request)
        data.append(0)
        func numbers(_ item: BackendValue) {
            switch item {
            case .real: data.append(1)
            case .integer, .unsigned: data.append(2)
            case .object(let fields):
                for key in fields.keys.sorted() { numbers(fields[key]!) }
            case .array(let items): items.forEach(numbers)
            default: break
            }
        }
        numbers(.object(request))
        return data
    }

    // In-process fixture adapters can still supply their locally constructed
    // dictionaries. WorkerMain sends only token-aware typed ingress.
    func route(_ fields: [String: Any]) throws -> Data {
        try route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
    }

    func route(_ request: BackendInboundRequest, payload: Data? = nil) throws -> Data {
        guard let id = request.id else {
            return try errorReply(nil, .invalid("request id must be a UTF-8 string of 1 to 128 characters"))
        }
        let key = Data(id.utf8)
        let wideIntegers = try payload.flatMap { try WideSaveIntegers(request, payload: $0) }
        let fields = request.fields
        var stamp = try fingerprint(fields)
        if let wideIntegers {
            stamp.append(0)
            stamp.append(contentsOf: wideIntegers.witness.utf8)
        }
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
            else if let wideIntegers, !wideIntegers.exact {
                // Out-of-range Save edits still need the owning codec's error.
                var invalid = params.mapValues(\.foundation)
                wideIntegers.restoreIfInexact(in: &invalid)
                result = try adapter.dispatch(command, params: invalid, requestID: id)
            } else {
                result = try adapter.response(BackendRequest(id: id, command: command, params: params))
            }
            dispatched = true
            reply = try result.encode(id: id, identity: identity)
        } catch let failure as WorkerFailure {
            reply = try errorReply(id, failure, state: adapter.stateForError())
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

// Beyond Int64/UInt64 the parser has only a Double. Recover integer spellings
// for Save validation and replay, never changing decimal or exponent semantics.
private struct WideSaveIntegers {
    let witness: String
    let exact: Bool
    let query: Bool

    // Walk typed entries in physical order, key before value. JSON object
    // member order is not significant and unrelated request fields are ignored.
    private static func numbers(_ object: Any, query: Bool) -> [NSNumber] {
        let params = (object as? [String: Any])?["params"] as? [String: Any]
        if query {
            // A path key may be a bare number or a typed Lua scalar.
            return (params?["path"] as? [Any] ?? []).compactMap {
                ($0 as? NSNumber) ?? (($0 as? [String: Any])?["value"] as? NSNumber)
            }
        }
        var result = [NSNumber]()
        func visit(_ item: Any?) {
            if let node = item as? [String: Any] {
                if let n = node["value"] as? NSNumber { result.append(n) }
                if let entries = node["entries"] as? [[String: Any]] {
                    for entry in entries {
                        visit(entry["key"])
                        visit(entry["value"])
                    }
                }
            } else if let n = item as? NSNumber { result.append(n) }
        }
        visit(params?["value"])
        return result
    }

    init?(_ request: BackendInboundRequest, payload: Data) throws {
        let command = request.command
        query = command == "save_editor_query" && request.parameters?["domain"] == .string("advanced")
        guard query || command == "save_editor_stage" else { return nil }
        // This compatibility witness only applies to legacy Save Editor codecs.
        let inputs = Self.numbers(request.fields.mapValues(\.foundation), query: query)
        let wide = inputs.indices.filter {
            abs(inputs[$0].doubleValue) >= 0x1p63 && String(cString: inputs[$0].objCType) == "d"
        }
        guard !wide.isEmpty else { return nil }
        var tokens = [String]()
        let indexed = try TrainerJSON.object(with: payload) { token in
            tokens.append(token)
            return NSNumber(value: tokens.count - 1)
        }
        let indices = Self.numbers(indexed, query: query)
        var integers = [String](), valid = true
        for position in wide {
            let raw = tokens[indices[position].intValue]
            guard !raw.contains(where: { ".eE".contains($0) }) else { continue }
            // Position distinguishes [wide integer, float] from the opposite
            // pair even if every parsed Double is identical.
            integers.append("\(position):\(raw)")
            if TrainerJSON.exactIntegerDecimal(inputs[position].doubleValue) != raw { valid = false }
        }
        guard !integers.isEmpty else { return nil }
        witness = integers.joined(separator: ",")
        exact = valid
    }

    func restoreIfInexact(in params: inout [String: Any]) {
        guard !exact else { return }
        if query {
            // Never let an inexact parent select a neighboring writable row.
            params["path"] = self
            return
        }
        // A complete table is one atomic edit. Reject the entire value
        // rather than pass a rounded member to the selected module.
        if var typed = params["value"] as? [String: Any], typed["entries"] == nil {
            typed["value"] = self
            params["value"] = typed
        } else { params["value"] = self }
    }
}
