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

    private func envelope(_ id: String?, ok: Bool) -> [String: Any] {
        ["id": id as Any, "type": "result", "ok": ok,
         "gameID": identity.gameID, "protocolVersion": identity.hostProtocolVersion,
         "moduleProtocolVersion": identity.moduleProtocolVersion]
    }

    func errorReply(_ id: String?, _ failure: WorkerFailure, state: WorkerReply? = nil,
                    terminal: Bool = false) throws -> Data {
        var message = envelope(id, ok: false)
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

    func route(_ request: [String: Any]) throws -> Data {
        guard let id = Self.validID(request["id"]) else {
            return try errorReply(nil, .invalid("request id must be a UTF-8 string of 1 to 128 characters"))
        }
        let key = Data(id.utf8)
        let stamp = try fingerprint(request)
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
        guard let params = (request["params"] ?? [String: Any]()) as? [String: Any] else {
            return try errorReply(id, .invalid("params must be a JSON object"), state: adapter.stateForError())
        }
        let reply: Data
        do {
            let result = command == "hello" ? hello : try adapter.dispatch(command, params: params, requestID: id)
            var message = envelope(id, ok: true)
            message["result"] = result.payload
            message["targetScope"] = result.target
            if JSONSerialization.isValidJSONObject(message) {
                reply = try JSONSerialization.data(withJSONObject: message)
            } else {
                reply = try errorReply(id, WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown",
                    diagnostic: "Backend returned a non-JSON-safe result."), state: adapter.stateForError(), terminal: true)
            }
        } catch let failure as WorkerFailure {
            reply = try errorReply(id, failure, state: adapter.stateForError())
        } catch {
            reply = try errorReply(id, WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                diagnostic: String(describing: error)), state: adapter.stateForError())
        }
        receipts[key] = (stamp, reply)
        order.append(key)
        if order.count > 256 { receipts.removeValue(forKey: order.removeFirst()) }
        return reply
    }
}
