import Foundation

enum Mode: String, CaseIterable {
    case house, courtyard, run, loading, death
    case refused, unreleased, noPeer, replaced, beforeSend, lost, stale, wrongMethod, wrongSequence
    case invalid, numeric, rebound, lostAck, staleAck, unverifiedStatus, pingTimeout, pingTainted

    var expected: (code: String?, steps: Int)? {
        switch self {
        case .house: return (nil, 4)
        case .refused: return ("incompatible", 1)
        case .unreleased: return ("outcome_unknown", 1)
        case .beforeSend, .noPeer, .replaced, .pingTimeout: return ("not_connected", 2)
        case .pingTainted: return ("restart_required", 2)
        case .lost, .stale, .wrongMethod, .wrongSequence, .rebound:
            return ("outcome_unknown", 3)
        case .invalid, .numeric, .unverifiedStatus: return ("outcome_unknown", 4)
        case .lostAck, .staleAck: return ("restart_required", 4)
        case .courtyard, .run, .loading, .death: return nil
        }
    }
}

@main
enum ColdConnect {
    /// Run ColdConnect --contract <new-directory> for a minimal contract probe.
    /// The full caller supplies a separate independent observation corpus.
    static func main() throws {
        let standalone = CommandLine.arguments[1] == "--contract"
        let directory = URL(fileURLWithPath: CommandLine.arguments[standalone ? 2 : 1])
        let rows: [String: Any]
        if standalone {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            rows = ["house": ["__mgtReceipt": ["id": "old", "method": "configure"],
                              "result": ["scene": "house", "heroId": "first", "heroReady": true, "status": "ready"]]]
        } else {
            rows = try BackendFiles.json(Data(contentsOf: directory.appendingPathComponent("receipts.json")))
        }
        let lifetime = ProcessLifetime(pid: 42, identity: "fixture-owner")
        let target = BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable("/fixture"))
        for name in Set(Mode.allCases.map(\.rawValue)).union(rows.keys).sorted() {
            let mode = Mode(rawValue: name)
            if standalone && mode?.expected == nil { continue }
            let file = directory.appendingPathComponent(name)
            let journal = RuntimeRecoveryJournal(path: file, codec: HadesRecoveryJournal.format)
            let attempt = HadesColdConnect(journal: journal)
            var trace = [String]()
            var current = lifetime
            var code: String?
            var completedUnconfirmed = false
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
                            precondition(!connection.ready && connection.observed == nil && (row.outcome == .confirmed || row.outcome == .unconfirmed))
                            precondition(row.receipt?["ackId"] as? String == id && row.receipt?["ackSequence"] as? Int == 17)
                            ackID = id
                            if mode == .lostAck { throw POSIXError(.ETIMEDOUT) }
                            if mode == .staleAck { connection.detach() }
                        }
                    })
            }
            do { try run(attempt) } catch let error as WorkerFailure {
                code = error.code
                completedUnconfirmed = error.completedUnconfirmed
            }
            let previous = try BackendFiles.read(file)
            if let previous {
                let calls = trace
                let restarted = RuntimeRecoveryJournal(path: file, codec: HadesRecoveryJournal.format)
                if completedUnconfirmed {
                    let warm = HadesColdConnect(journal: restarted)
                    var read = false
                    try warm.connect(target, socketPath: "/fixture", deadline: .now.advanced(by: .seconds(5)),
                        current: { lifetime }, bootstrap: { _ in fatalError("replayed bootstrap") },
                        verifiedPing: { _, owner in owner == lifetime },
                        configure: { _ in fatalError("replayed configure") }, resume: { id in
                            precondition(!read)
                            read = true
                            let bytes = try JSONSerialization.data(withJSONObject: [
                                "__mgtReceipt": ["id": id, "method": "status"],
                                "result": ["scene": "house", "heroId": "next", "heroReady": true, "status": "ready"] as [String: Any],
                            ])
                            return .init(bytes: bytes, sequence: 18, acknowledge: {})
                        })
                    precondition(read && warm.ready && warm.observed?.heroID == "next")
                } else {
                    do { try run(HadesColdConnect(journal: restarted)); fatalError("replayed") }
                    catch let error as WorkerFailure {
                        let unknown = try restarted.read()!.requests[0].outcome == .unknown
                        precondition(error.code == (unknown ? "outcome_unknown" : "restart_required") && error.earlierAction == unknown)
                    }
                }
                let after = try Data(contentsOf: file)
                precondition(previous == after && calls == trace)
            }
            if standalone, let mode {
                try verify(mode, attempt, code, trace, ackID, previous)
            }
            let result: [String: Any] = ["mode": name, "trace": trace, "ready": attempt.ready,
                                         "scene": attempt.observed?.scene as Any, "hero": attempt.observed?.heroID as Any,
                                         "code": code as Any, "ackID": ackID as Any, "completedUnconfirmed": completedUnconfirmed]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            attempt.detach()
            precondition(!attempt.ready && attempt.observed == nil)
        }
        if standalone {
            try verifyActionRefusals(directory, owner: lifetime, target: target)
        }
    }

    // Structured, correlated pre-effect refusals replace the retired LLDB
    // expression-text classification. Unknown transport outcomes keep a journal.
    static func verifyActionRefusals(_ directory: URL, owner: ProcessLifetime, target: BackendTarget) throws {
        let command = "generate_chamber_object"
        let reasons: [HadesColdConnect.Refusal.Reason] = [
            .runtimeNotReady, .chamberObjectExists, .chamberObjectPlacement, .chamberObjectData,
            .sellDataUnavailable, .sellScreenBusy,
        ]
        let cases = reasons.map { ($0.rawValue, Optional($0)) }
            + [("wrong-nonce", .chamberObjectExists), ("unknown", nil), ("unknown-with-inner-refusal", nil)]
        for (name, reason) in cases {
            let file = directory.appendingPathComponent("action-" + name)
            let journal = RuntimeRecoveryJournal(path: file, codec: HadesRecoveryJournal.format)
            let connection = HadesColdConnect(journal: journal)
            let until = ContinuousClock.now.advanced(by: .seconds(5))
            try connection.connect(target, socketPath: "/fixture", deadline: until, current: { owner },
                bootstrap: { request in
                    ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                                                                  "cleanupPending": false, "tainted": false] as [String: Any]]
                }, verifiedPing: { _, verified in verified == owner }, configure: { id in
                    let bytes = try JSONSerialization.data(withJSONObject: [
                        "__mgtReceipt": ["id": id, "method": "configure"],
                        "result": ["scene": "house", "heroId": "first", "heroReady": true, "status": "ready"] as [String: Any],
                    ])
                    return .init(bytes: bytes, sequence: 1, acknowledge: {})
                })
            var sends = 0
            let clean = reason != nil && name != "wrong-nonce"
            // A game screen that is still open says nothing against the Hero and the room already read.
            let retained = reason == .sellDataUnavailable || reason == .sellScreenBusy
            do {
                _ = try connection.perform(command, deadline: until, current: { owner }, validate: { _ in true }) { id in
                    sends += 1
                    let pending = try journal.read()!.requests[0]
                    precondition(pending.method == command && pending.outcome == .unknown)
                    if let reason {
                        throw HadesColdConnect.Refusal(id: clean ? id : "previous", reason: reason)
                    }
                    let diagnostic = name == "unknown-with-inner-refusal" ? "hades.error.unsupportedRuntime" : nil
                    throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown", diagnostic: diagnostic)
                }
                fatalError("Unexpected accepted action: " + name)
            } catch let failure as WorkerFailure {
                precondition(failure.code == (clean ? "runtime_not_ready" : "outcome_unknown"), name)
                let key = clean ? "hades.error." + reason!.rawValue : "host.backend.error.targetOutcomeUnknown"
                precondition(failure.presentation == key, name)
            }
            precondition(sends == 1 && connection.ready == retained, name)
            let marker = try BackendFiles.read(file)
            if clean {
                precondition(marker == nil && connection.observed?.heroID == (retained ? "first" : ""), name)
                precondition(connection.observed?.scene == (retained ? "house" : "unknown"), name)
                precondition(connection.observed?.hasLoadedResources == false, name)
            } else {
                precondition(connection.observed == nil, name)
                let row = try wireRow(marker!, method: command)
                precondition(row["outcome"] as? String == "unknown" && row["receipt"] is NSNull, name)
            }
        }
    }

    // #1485: distinguish a definite refusal, no delivery, lost result and
    // confirmed configuration with a lost ACK. Read the persisted wire shape
    // directly: the recovery decoder must not supply its own expectations.
    static func verify(_ mode: Mode, _ attempt: HadesColdConnect, _ code: String?,
                       _ trace: [String], _ ackID: String?, _ marker: Data?) throws {
        guard let expected = mode.expected else { fatalError(mode.rawValue) }
        let steps = ["bootstrap", "ping", "configure", "ack"].prefix(expected.steps)
        precondition(code == expected.code && trace.elementsEqual(steps), mode.rawValue)
        precondition((ackID != nil) == (expected.steps == 4))
        if mode == .house {
            precondition(attempt.ready && attempt.observed?.heroID == "first" && attempt.observed?.scene == "house")
        } else {
            precondition(!attempt.ready && attempt.observed == nil)
        }
        let confirmed = mode == .lostAck || mode == .staleAck
        let unconfirmed = mode == .invalid || mode == .numeric || mode == .unverifiedStatus
        if !confirmed && expected.code != "outcome_unknown" {
            precondition(marker == nil)
            return
        }
        let row = try wireRow(marker!, method: "connect")
        precondition(row["outcome"] as? String == (confirmed ? "confirmed" : unconfirmed ? "unconfirmed" : "unknown"))
        if confirmed || unconfirmed {
            let receipt = row["receipt"] as! [String: Any]
            var wanted: [String: Any] = ["method": "connect", "ackId": ackID!, "ackSequence": 17]
            if confirmed {
                wanted["connected"] = true
                wanted["heroId"] = "first"
            }
            // Compare canonical JSON, not Foundation's NSDictionary bridging across
            // independently decoded Swift/NSNumber values on Linux.
            let actual = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
            let expected = try JSONSerialization.data(withJSONObject: wanted, options: [.sortedKeys])
            precondition(actual == expected, "\(mode.rawValue): \(String(decoding: actual, as: UTF8.self)) != \(String(decoding: expected, as: UTF8.self))")
        } else {
            precondition(row["receipt"] is NSNull, mode.rawValue)
        }
    }

    private static func wireRow(_ marker: Data, method: String) throws -> [String: Any] {
        let document = try BackendFiles.json(marker)
        precondition(document["pid"] as? Int == 42 && document["identity"] as? String == "fixture-owner")
        precondition(document["schemaVersion"] as? Int == 5)
        let requests = document["requests"] as! [[String: Any]]
        precondition(requests.count == 1)
        let row = requests[0]
        precondition(row["method"] as? String == method && row["requestId"] is NSNull)
        precondition(!(row["id"] as! String).isEmpty)
        return row
    }
}
