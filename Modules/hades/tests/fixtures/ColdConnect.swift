import Foundation

enum Mode: String, CaseIterable {
    case house, courtyard, run, loading, death
    case refused, unreleased, noPeer, replaced, beforeSend, lost, stale, wrongMethod, wrongSequence
    case invalid, numeric, rebound, lostAck, staleAck, unverifiedStatus, pingTimeout, pingTainted
}

@main
enum ColdConnect {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let rows = try BackendFiles.json(Data(contentsOf: directory.appendingPathComponent("receipts.json")))
        let lifetime = ProcessLifetime(pid: 42, identity: "fixture-owner")
        let target = BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable("/fixture"))
        for name in Set(Mode.allCases.map(\.rawValue)).union(rows.keys).sorted() {
            let mode = Mode(rawValue: name)
            let file = directory.appendingPathComponent(name)
            let journal = RuntimeRecoveryJournal(path: file, codec: JournalFormat.singleRequest(version: 2))
            let attempt = HadesColdConnect(journal: journal)
            var trace = [String]()
            var current = lifetime
            var code: String?
            var ackID: String?
            func run(_ connection: HadesColdConnect) throws {
                try connection.connect(target, socketPath: "/fixture", deadline: .now.advanced(by: .seconds(5)),
                    current: {
                        if mode == .beforeSend && trace.last == "ping" && FileManager.default.fileExists(atPath: file.path) {
                            return nil
                        }
                        return current
                    }, bootstrap: { request in
                        trace.append("bootstrap")
                        let record = try journal.describe()
                        precondition(record?["outcome"] as? String == "unknown" && record?["method"] as? String == "connect")
                        let state: [String: Any] = ["pid": NSNull(), "pendingResumePid": NSNull(),
                                                    "cleanupPending": mode == .unreleased, "tainted": false]
                        if mode == .refused {
                            return ["id": request.id, "state": state, "error": ["code": "incompatible"]]
                        }
                        return ["id": request.id, "state": state, "result": true]
                    }, verifiedPing: { path, verified in
                        precondition(path == "/fixture" && verified == lifetime)
                        trace.append("ping")
                        let pending = try journal.read()
                        precondition(!connection.ready && connection.observed == nil && pending == nil)
                        if mode == .replaced { current = ProcessLifetime(pid: 42, identity: "reused") }
                        if mode == .pingTimeout { throw POSIXError(.ETIMEDOUT) }
                        if mode == .pingTainted {
                            throw WorkerFailure("restart_required", "hades.error.restartRequired")
                        }
                        return mode != .noPeer
                    }, configure: { id in
                        trace.append("configure")
                        let record = try journal.describe()
                        precondition(!connection.ready && record?["outcome"] as? String == "unknown")
                        if mode == .lost { throw POSIXError(.ETIMEDOUT) }
                        if mode == .rebound { connection.detach() }
                        var raw = (rows[name] ?? rows["house"]) as! [String: Any]
                        var meta = raw["__mgtReceipt"] as! [String: String]
                        if mode != .stale { meta["id"] = id }
                        if mode == .wrongMethod { meta["method"] = "status" }
                        raw["__mgtReceipt"] = meta
                        var state = raw["result"] as! [String: Any]
                        if mode == .invalid { state["heroId"] = "" }
                        if mode == .numeric { state["heroReady"] = 1 }
                        if mode == .unverifiedStatus { state["scene"] = "loading" }
                        raw["result"] = state
                        return .init(bytes: try JSONSerialization.data(withJSONObject: raw),
                                     sequence: mode == .wrongSequence ? 0 : 17) {
                            trace.append("ack")
                            let row = try journal.read()!.requests[0]
                            precondition(!connection.ready && connection.observed == nil && row.outcome == .confirmed)
                            precondition(row.receipt?["ackId"] as? String == id && row.receipt?["ackSequence"] as? Int == 17)
                            ackID = id
                            if mode == .lostAck { throw POSIXError(.ETIMEDOUT) }
                            if mode == .staleAck { connection.detach() }
                        }
                    })
            }
            do { try run(attempt) } catch let error as WorkerFailure { code = error.code }
            let previous = try BackendFiles.read(file)
            if let previous {
                let calls = trace
                let restarted = RuntimeRecoveryJournal(path: file, codec: JournalFormat.singleRequest(version: 2))
                do { try run(HadesColdConnect(journal: restarted)); fatalError("replayed") }
                catch let error as WorkerFailure { precondition(error.code == "restart_required") }
                let after = try Data(contentsOf: file)
                precondition(previous == after && calls == trace)
            }
            let result: [String: Any] = ["mode": name, "trace": trace, "ready": attempt.ready,
                                         "scene": attempt.observed?.scene as Any, "hero": attempt.observed?.heroID as Any,
                                         "code": code as Any, "ackID": ackID as Any]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            attempt.detach()
            precondition(!attempt.ready && attempt.observed == nil)
        }
    }
}
