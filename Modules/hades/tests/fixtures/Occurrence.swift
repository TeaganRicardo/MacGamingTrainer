import Foundation

/// Feed the shipping resident's captured envelopes through the diagnostic
/// adapter. There is no process discovery, launch or game transport here.
final class OccurrenceAdapter: WorkerAdapter {
    typealias Row = [String: Any]
    let owner = ProcessLifetime(pid: 42, identity: "owned-fixture")
    let journal: RuntimeRecoveryJournal
    let connection: HadesColdConnect
    static let catalog = Result { try HadesCatalog(directory: URL(fileURLWithPath: CommandLine.arguments[2])) }
    var step = Row()
    var trace = [Row]()
    var acknowledgements = 0

    init(dataDirectory: URL) throws {
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                         codec: HadesRecoveryJournal.format)
        connection = HadesColdConnect(journal: journal)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: Row, requestID: String) throws -> WorkerReply {
        let until = ContinuousClock.now.advanced(by: .seconds(5))
        func reply(_ nonce: String, _ arguments: Row) throws -> HadesColdConnect.Receipt {
            let pending = try journal.read()!.requests[0]
            precondition(!connection.ready && pending.method == command && pending.outcome == .unknown)
            trace.append(["method": command, "values": arguments])
            let mode = step["fault"] as? String
            if mode == "lost" { throw POSIXError(.ETIMEDOUT) }
            let chamber = command == "generate_chamber_object"
            let measured = ["apply_world_exit", "cancel_world_exit", "generate_fishing", "generate_chaos_gate", "spawn_reward"]
            let denial = mode.flatMap(HadesColdConnect.Refusal.Reason.init(rawValue:))
            if chamber || measured.contains(command), mode == "refused" || mode == "reroll" || mode == "unavailable" || denial != nil {
                // Room actions must have complete, unchanged evidence from
                // the failing invocation, not merely a recognized error.
                let fields = chamber ? 4 : (command.hasPrefix("generate_") ? 13 : 3)
                guard let effects = step["effects"] as? [String], effects.count == 2,
                      effects[0].split(separator: ":").count == fields, effects[0] == effects[1]
                else { throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown") }
                if chamber, let denial, [.chamberObjectData, .chamberObjectExists, .chamberObjectPlacement].contains(denial) {
                    let id = step["wrongNonce"] as? Bool == true ? "prior" : nonce
                    throw HadesColdConnect.Refusal(id: id, reason: denial)
                }
            }
            if mode == "unavailable" {
                throw HadesColdConnect.Refusal(id: nonce, reason: .worldUnavailable)
            }
            if mode == "refused" || mode == "staleRefusal" {
                throw HadesColdConnect.Refusal(id: mode == "refused" ? nonce : "prior", reason: .staleRoom)
            }
            if mode == "reroll" || mode == "staleReroll" {
                throw HadesColdConnect.Refusal(id: mode == "reroll" ? nonce : "prior", reason: .staleDoor)
            }
            var raw = step["raw"] as! Row
            var receipt = raw["__mgtReceipt"] as! [String: String]
            receipt["id"] = nonce
            raw["__mgtReceipt"] = receipt
            return .init(bytes: try JSONSerialization.data(withJSONObject: raw), sequence: UInt64(trace.count)) { [self] in
                acknowledgements += 1
                let row = try journal.read()!.requests[0]
                precondition((row.outcome == .confirmed || row.outcome == .unconfirmed) && row.receipt?["ackId"] as? String == nonce)
                if !arguments.isEmpty {
                    precondition(nonce != requestID && row.receipt?["requestId"] as? String == requestID)
                }
                if mode == "ack" { throw POSIXError(.ETIMEDOUT) }
            }
        }
        switch command {
        case "connect":
            let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/fixture"))
            try connection.connect(target, socketPath: "/fixture", deadline: until, current: { owner },
                bootstrap: { request in
                    ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                                                                  "tainted": false, "cleanupPending": false] as Row]
                }, verifiedPing: { _, peer in peer == owner }, configure: { try reply($0, [:]) })
        case "status":
            try connection.status(deadline: until, current: { owner }, read: { try reply($0, [:]) })
        default:
            var last: (id: String, bytes: Data)?
            let result = try connection.roomChoice(
                SelectedWorkerCommand(rawValue: command)!, params: params, requestID: requestID,
                catalog: try Self.catalog.get(), deadline: until, current: { owner },
                dispatch: { nonce, arguments in
                    let receipt = try reply(nonce, arguments)
                    last = (nonce, receipt.bytes)
                    return receipt
                }
            ).sceneReply()
            // What this worker accepts for a provable command, a later one must be able to prove.
            let proven = HadesColdConnect.provenRetainedReceipt(last!.bytes, method: command, requestID: last!.id,
                                                                pid: owner.pid) != nil
            precondition(proven == HadesRoomEffect.provable.contains(SelectedWorkerCommand(rawValue: command)!))
            return result
        }
        return connection.observed!.sceneReply()
    }

    func close() { connection.detach() }
}

@main
enum Occurrence {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases = try BackendFiles.json(Data(contentsOf: root.appendingPathComponent("cases.json")))
        for (name, rows) in cases {
            let directory = root.appendingPathComponent(name)
            let adapter = try OccurrenceAdapter(dataDirectory: directory)
            let router = try WorkerRouter(adapter: adapter)
            for step in rows as! [[String: Any]] {
                if step["detach"] as? Bool == true { adapter.close() }
                adapter.step = step
                let request = step["request"] as! [String: Any]
                let acks = adapter.acknowledgements
                let sends = adapter.trace.count
                let bytes = try fixtureRoute(router, request)
                let decoded = try BackendFiles.json(bytes)
                // Conflicts are fresh errors, not cached receipts.
                if (decoded["error"] as? [String: Any])?["code"] as? String != "duplicate_conflict" {
                    let duplicate = try fixtureRoute(router, request)
                    precondition(duplicate == bytes)
                }
                if let error = decoded["error"] as? [String: Any], error["code"] as? String == "outcome_unknown" {
                    precondition(adapter.acknowledgements == acks + (error["completedUnconfirmed"] as? Bool == true ? 1 : 0))
                }
                if sends < adapter.trace.count, step["fault"] != nil,
                   (decoded["error"] as? [String: Any])?["code"] as? String == "runtime_not_ready" {
                    let pending = try adapter.journal.read()
                    let waiting = adapter.connection.observed
                    precondition(pending == nil && waiting?.ready == false && waiting?.heroID == "")
                    precondition(waiting?.fields["world"] == nil && waiting?.hasLoadedResources == false)
                }
                let row: [String: Any] = ["case": name, "reply": decoded,
                                           "sends": adapter.trace.count, "ready": adapter.connection.ready]
                print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
            }
            let saved = try BackendFiles.read(adapter.journal.path)
            adapter.close()
            if let saved {
                let replacement = try OccurrenceAdapter(dataDirectory: directory)
                let outcome = try replacement.journal.read()!.requests[0].outcome
                if outcome == .unconfirmed {
                    try replacement.journal.requireClear(replacement.owner)
                    let next = try replacement.journal.begin(replacement.owner, method: "status")
                    let removed = try replacement.journal.finish(next)
                    precondition(removed)
                } else {
                    let retry = try fixtureRoute(WorkerRouter(adapter: replacement), ["id": "new-owner-check", "command": "connect"])
                    let error = try BackendFiles.json(retry)["error"] as! [String: Any]
                    let unknown = outcome == .unknown
                    precondition(error["code"] as? String == (unknown ? "outcome_unknown" : "restart_required"))
                    precondition(error["earlierAction"] as? Bool ?? false == unknown)
                }
                let after = try Data(contentsOf: adapter.journal.path)
                precondition(replacement.trace.isEmpty && after == saved)
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: ["case": name, "trace": adapter.trace]),
                         as: UTF8.self))
        }
    }
}


private func fixtureRoute(_ router: WorkerRouter, _ fields: [String: Any]) throws -> Data {
    try router.route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
}
