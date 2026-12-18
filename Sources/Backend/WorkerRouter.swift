import Foundation

/// One serial router and replay window per worker process. Cache the encoded
/// receipt, not adapter-owned state or the path to an already consumed file.
final class WorkerRouter {
    private let adapter: any WorkerAdapter
    private let identity = WorkerConfiguration.identity
    private let hello: WorkerReply
    private var receipts: [Data: (fingerprint: Data, reply: Data)] = [:]
    private var order: [Data] = []

    init(adapter: any WorkerAdapter) throws {
        self.adapter = adapter
        hello = WorkerReply([
            "backendVersion": WorkerConfiguration.backendVersion,
            "hostProtocolVersion": identity.hostProtocolVersion,
            "game": try JSONSerialization.jsonObject(with: Data(WorkerConfiguration.gameJSON.utf8)),
        ])
    }

    func errorReply(_ id: String?, _ failure: WorkerFailure, state: WorkerReply? = nil,
                    terminal: Bool = false) throws -> Data {
        var message = identity.envelope(id, ok: false)
        var detail = failure.fields
        if terminal {
            detail["outcomeUnknown"] = true
            detail["terminal"] = true
        }
        message["error"] = detail
        if let state, JSONSerialization.isValidJSONObject(state.payload) {
            message["state"] = state.payload
            message["targetScope"] = state.target
        }
        return try JSONSerialization.data(withJSONObject: message)
    }

    static func validID(_ value: Any?) -> String? {
        guard let id = value as? String, (1...128).contains(id.unicodeScalars.count) else { return nil }
        return id
    }

    /// JSONSerialization writes 1.0 as 1. Keep the numeric kind as well:
    /// set_gold accepts the integer but rejects the float.
    private func fingerprint(_ request: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: request, options: .sortedKeys)
        data.append(0)
        func numbers(_ item: Any) {
            if let value = item as? NSNumber {
                data.append(UInt8(bitPattern: value.objCType.pointee))
            } else if let object = item as? [String: Any] {
                for key in object.keys.sorted() { numbers(object[key]!) }
            } else if let list = item as? [Any] {
                list.forEach(numbers)
            }
        }
        numbers(request)
        return data
    }

    func route(_ request: [String: Any], payload: Data? = nil) throws -> Data {
        guard let id = Self.validID(request["id"]) else {
            return try errorReply(nil, .invalid("request id must be a UTF-8 string of 1 to 128 characters"))
        }
        let key = Data(id.utf8)
        let wideIntegers = try payload.flatMap { try WideSaveIntegers(request, payload: $0) }
        var stamp = try fingerprint(request)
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
        guard let command = Self.validID(request["command"]) else {
            return try errorReply(id, .invalid("command must be a non-empty string of at most 128 characters"),
                                  state: adapter.stateForError())
        }
        guard var params = (request["params"] ?? [String: Any]()) as? [String: Any] else {
            return try errorReply(id, .invalid("params must be a JSON object"), state: adapter.stateForError())
        }
        wideIntegers?.restoreIfInexact(in: &params)
        let reply: Data
        var dispatched = false
        do {
            let result = command == "hello" ? hello : try adapter.dispatch(command, params: params, requestID: id)
            dispatched = true
            var message = identity.envelope(id, ok: true)
            message["result"] = result.payload
            message["targetScope"] = result.target
            guard JSONSerialization.isValidJSONObject(message) else { throw CocoaError(.propertyListWriteInvalid) }
            reply = try JSONSerialization.data(withJSONObject: message)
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

    init?(_ request: [String: Any], payload: Data) throws {
        let command = request["command"] as? String
        query = command == "save_editor_query" && (request["params"] as? [String: Any])?["domain"] as? String == "advanced"
        guard query || command == "save_editor_stage" else { return nil }
        let inputs = Self.numbers(request, query: query)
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
