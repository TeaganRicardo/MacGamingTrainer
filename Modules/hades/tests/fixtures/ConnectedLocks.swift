import Foundation

enum ConnectedLocks {
    typealias Fields = HadesPreferences.Fields

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let rows = try BackendFiles.json(Data(contentsOf: root.appendingPathComponent("locks.json")))
        let lifetime = ProcessLifetime(pid: 42, identity: "synthetic")
        let target = BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable("/fixture"))
        for (name, raw) in rows.sorted(by: { $0.key < $1.key }) {
            let data = raw as! Fields
            let first = data["initial"] as! Fields
            let file = root.appendingPathComponent(name)
            let journal = RuntimeRecoveryJournal(path: file, codec: HadesRecoveryJournal.format)
            let settings = VersionedDocumentStore(path: root.appendingPathComponent(name + ".json"),
                                                  versions: HadesPreferences.versions)
            try HadesPreferences.save(data["desired"] as! Fields, to: settings)
            let durable = try HadesPreferences.load(from: settings)
            let bytes = try Data(contentsOf: settings.path)
            var sent = [Fields]()
            var acknowledged = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            func receipt(_ row: Fields, id: String, ack: @escaping () throws -> Void) throws -> HadesColdConnect.Receipt {
                var envelope = row
                var meta = row["__mgtReceipt"] as! [String: String]
                meta["id"] = id
                envelope["__mgtReceipt"] = meta
                return .init(bytes: try JSONSerialization.data(withJSONObject: envelope), sequence: 23, acknowledge: ack)
            }
            func connect(_ attempt: HadesColdConnect) throws {
                try attempt.connect(target, socketPath: "/fixture", deadline: deadline, current: { lifetime },
                    bootstrap: { request in
                        ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                            "cleanupPending": false, "tainted": false] as Fields]
                    }, verifiedPing: { _, _ in true }, configure: { try receipt(first, id: $0, ack: {}) })
            }
            let connection = HadesColdConnect(journal: journal)
            try connect(connection)
            let before = try JSONSerialization.data(withJSONObject: connection.observed!.fields, options: .sortedKeys)
            var current: ProcessLifetime? = lifetime
            var code: String?
            do {
                _ = try connection.restoreLocks(durable, deadline: deadline, current: { current }) { id, params in
                    sent.append(params)
                    let marker = try journal.read()!.requests[0]
                    precondition(marker.outcome == .unknown && marker.method == "configure_locks" && !connection.ready)
                    let during = try JSONSerialization.data(withJSONObject: connection.observed!.fields, options: .sortedKeys)
                    precondition(before == during)
                    if name == "lost" { throw POSIXError(.ETIMEDOUT) }
                    if name == "refused" || name == "wrongRefusal" {
                        throw HadesColdConnect.Refusal(id: name == "refused" ? id : "old", reason: .invalidValue)
                    }
                    if name == "replaced" {
                        current = ProcessLifetime(pid: 42, identity: "next")
                        throw HadesColdConnect.Refusal(id: id, reason: .cancelledBeforeStart)
                    }
                    if name == "cancelled" { throw HadesColdConnect.Refusal(id: id, reason: .cancelledBeforeStart) }
                    if name == "staleOwner" { throw HadesColdConnect.Refusal(id: id, reason: .staleTarget) }
                    if name == "untyped" { throw WorkerFailure("runtime_not_ready", "hades.error.invalidValue") }
                    return try receipt(data["reply"] as! Fields, id: id) {
                        let confirmed = try journal.read()!.requests[0]
                        precondition((confirmed.outcome == .confirmed || confirmed.outcome == .unconfirmed) && confirmed.receipt?["ackId"] as? String == id)
                        precondition(!connection.ready && confirmed.receipt?["requestId"] == nil)
                        if name == "lostAck" { throw POSIXError(.ETIMEDOUT) }
                        acknowledged = true
                    }
                }
            } catch let error as WorkerFailure {
                if name == "refused" { precondition(error.presentation == "hades.error.invalidValue") }
                if name == "cancelled" { precondition(error.presentation == "hades.error.runtimeNotReady") }
                if name == "refused" || name == "cancelled" { precondition(connection.ready) }
                if name == "staleOwner" { precondition(!connection.ready) }
                code = error.code
            }
            let after = try Data(contentsOf: settings.path)
            precondition(after == bytes)
            if let outstanding = try BackendFiles.read(file) {
                precondition(!connection.ready && connection.observed == nil)
                let fresh = RuntimeRecoveryJournal(path: file, codec: HadesRecoveryJournal.format)
                let outcome = try fresh.read()!.requests[0].outcome
                if outcome == .unconfirmed {
                    try fresh.requireClear(lifetime)
                    let next = try fresh.begin(lifetime, method: "status")
                    let removed = try fresh.finish(next)
                    precondition(removed)
                } else {
                    do { try connect(HadesColdConnect(journal: fresh)); fatalError("replayed unresolved settings") }
                    catch let error as WorkerFailure {
                        let unknown = outcome == .unknown
                        precondition(error.code == (unknown ? "outcome_unknown" : "restart_required") && error.earlierAction == unknown)
                    }
                }
                let still = try Data(contentsOf: file)
                precondition(still == outstanding)
            }
            let output: Fields = ["name": name, "sent": sent, "ack": acknowledged, "error": code as Any,
                                  "state": connection.observed?.sceneReply().payload as Any]
            print(String(decoding: try JSONSerialization.data(withJSONObject: output), as: UTF8.self))
        }
    }
}
