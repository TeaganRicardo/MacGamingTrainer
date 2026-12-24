
import Foundation

final class FakeRoute: DeadCellsLiveRoute {
    var sequence: UInt64 = 0
    var fenced = false
    let pid: Int32 = 1234

    private func exchange(_ object: [String: Any]) -> [String: Any] {
        if fenced {
            return ["failure": ["code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"]]
        }
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
        let line = readLine()!
        return try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }

    private func failure(_ reply: [String: Any]) -> WorkerFailure? {
        guard let raw = reply["failure"] as? [String: Any] else { return nil }
        return WorkerFailure(raw["code"] as! String, raw["presentation"] as! String)
    }

    func observe(attaching: Bool) throws -> DeadCellsLiveRead {
        sequence += 1
        let reply = exchange(["call": "observe", "sequence": Int(sequence), "attaching": attaching])
        if let failure = failure(reply) { throw failure }
        if let phase = reply["phase"] as? String {
            return phase == "waiting" ? .waiting(pid: pid) : .stopped
        }
        let text = reply["receipt"] as! String
        guard let receipt = DeadCellsLiveReceipt(text, sequence: sequence),
              let observation = DeadCellsLiveObservation(tokens: receipt.rawTokens, sequence: receipt.sequence),
              observation.outcome == "-" || observation.outcome == "blocked" else {
            fenced = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        return .ready(pid: pid, receipt: receipt)
    }

    func set(_ write: DeadCellsLiveWrite) throws -> DeadCellsLiveRead {
        throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
    }

    func perform(_ request: DeadCellsLiveRequest,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        sequence += 1
        let reply = exchange([
            "call": "perform", "sequence": Int(sequence), "method": request.method,
            "operation": Int(request.operation), "value": Int(request.value), "run": Int(request.run),
            "target": Int(request.target), "recoverable": request.recoverableID == "host-request",
            "payload": request.payload.map { String(format: "%02x", $0) }.joined(),
        ])
        if let failure = failure(reply) { throw failure }
        let text = reply["receipt"] as! String
        guard let receipt = DeadCellsLiveReceipt(text, sequence: sequence) else {
            fenced = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
        let verdict = verdict(receipt)
        // Whatever this worker may settle, a later one must be able to prove.
        if let id = request.recoverableID {
            switch verdict {
            case .stale, .contradicted: break
            default:
                precondition(DeadCellsLiveObservation.provenRetainedReceipt(
                    Data(text.utf8), method: request.method, requestID: id, sequence: sequence) != nil, text)
            }
        }
        switch verdict {
        case .accepted:
            return .ready(pid: pid, receipt: receipt)
        case .stale:
            throw DeadCellsLiveStale(pid: pid, receipt: receipt)
        case .targetChanged(let failure), .mismatch(let failure):
            throw DeadCellsLiveMismatch(pid: pid, receipt: receipt, failure: failure, stateful: true)
        case .refused(let failure):
            throw DeadCellsLiveMismatch(pid: pid, receipt: receipt, failure: failure, stateful: false)
        case .contradicted:
            fenced = true
            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
        }
    }

    func launch() throws { _ = exchange(["call": "launch"]) }

    func close() {}
}

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

let raw = try JSONSerialization.jsonObject(
    with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
let catalog = DeadCellsLiveCatalog(rows: raw["rows"] as! DeadCellsLiveCatalog.Rows,
                                   names: raw["names"] as! DeadCellsLiveCatalog.Languages)
let route = FakeRoute()
let controller = DeadCellsLiveController(route: route) { catalog }
var preferences = DeadCellsPreferences()

while let line = readLine() {
    let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    let command = request["command"] as! String
    let params = request["params"] as? [String: Any] ?? [:]
    do {
        let reply: WorkerReply
        switch command {
        case "prove":
            let record = DeadCellsLiveObservation.provenRetainedReceipt(
                Data((params["receipt"] as! String).utf8), method: params["method"] as! String,
                requestID: "lost", sequence: 3)
            emit(["proven": record.map { $0 as Any } ?? NSNull()])
            continue
        case "status": reply = preferences.observation()
        case "restore_desired": reply = try preferences.restore(params)
        case "set_desired": reply = try preferences.set(params)
        case "disable_all": reply = preferences.commit(DeadCellsPreferences.defaults)
        default: reply = try controller.dispatch(command, params: params, requestID: "host-request",
                                                           preferences: &preferences)
        }
        emit(["ok": true, "result": reply.payload, "target": reply.target, "desired": preferences.desired])
    } catch let failure as WorkerFailure {
        var payload: [String: Any] = ["ok": false, "error": failure.fields, "desired": preferences.desired]
        if let state = controller.stateForError() {
            payload["state"] = state.payload
            payload["stateTarget"] = state.target
        }
        emit(payload)
    } catch {
        emit(["ok": false, "error": ["code": "operation_failed",
                                     "presentation": "host.backend.error.operationFailed"],
              "desired": preferences.desired])
    }
}
