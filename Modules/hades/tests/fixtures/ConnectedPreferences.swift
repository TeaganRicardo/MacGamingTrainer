import Foundation

enum ConnectedPreferences {
    typealias Fields = HadesPreferences.Fields

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases = try BackendFiles.json(Data(contentsOf: root.appendingPathComponent("input.json")))
        let owner = ProcessLifetime(pid: 42, identity: "owned")
        let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/fixture"))
        for (name, input) in cases {
            let sample = input as! Fields
            let home = root.appendingPathComponent(name)
            let settings = VersionedDocumentStore(path: home.appendingPathComponent("preferences.json"),
                                                  versions: HadesPreferences.versions)
            let profiles = HadesPreferences.profiles(in: home.appendingPathComponent("profiles"))
            _ = try profiles.save("Case", payload: sample["profile"] as! Fields, shortcuts: sample["shortcuts"])
            let journal = RuntimeRecoveryJournal(path: home.appendingPathComponent("journal"),
                                                 codec: HadesRecoveryJournal.format)
            let connection = HadesColdConnect(journal: journal)
            var results = [Fields]()
            for step in sample["steps"] as! [Fields] {
                let action = SelectedWorkerCommand(rawValue: step["command"] as! String)!
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                var rows = step["rows"] as! [Fields]
                var trace = [Fields]()
                var shortcuts: Any?
                var errorCode: String?
                if action == .loadProfile {
                    let record = try profiles.load("Case")
                    shortcuts = record["shortcuts"]
                    try HadesPreferences.save(record["features"] as! Fields, to: settings)
                } else if action == .disableAll {
                    try HadesPreferences.save(HadesPreferences.defaults, to: settings)
                }
                let desired = try HadesPreferences.load(from: settings)
                func send(_ id: String, _ method: String, _ params: Fields) throws -> HadesColdConnect.Receipt {
                    let marker = try journal.read()!.requests[0]
                    let expected = action == .connect && method == "configure" ? "connect" : method
                    precondition(marker.method == expected && marker.outcome == .unknown && !connection.ready)
                    trace.append(["method": method, "params": params, "desired": try HadesPreferences.load(from: settings)])
                    if method == "set_fishing_chance" && name == "refused" {
                        throw HadesColdConnect.Refusal(id: id, reason: .invalidValue)
                    }
                    if method == "set_fishing_chance" && name == "lost" { throw POSIXError(.ETIMEDOUT) }
                    var raw = rows.removeFirst()
                    var meta = raw["__mgtReceipt"] as! [String: String]
                    meta["id"] = id
                    raw["__mgtReceipt"] = meta
                    return .init(bytes: try JSONSerialization.data(withJSONObject: raw), sequence: UInt64(trace.count)) {
                        let pending = try journal.read()!.requests[0]
                        precondition((pending.outcome == .confirmed || pending.outcome == .unconfirmed) && pending.receipt?["ackId"] as? String == id)
                        if method == "set_fishing_chance" && name == "lostAck" { throw POSIXError(.ETIMEDOUT) }
                    }
                }
                if action == .connect {
                    connection.detach()
                    try connection.connect(target, socketPath: "/fixture", deadline: deadline, current: { owner },
                        bootstrap: { request in
                            ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                                "cleanupPending": false, "tainted": false] as Fields]
                        }, verifiedPing: { _, _ in true }, configure: {
                            try send($0, "configure", ["features": HadesPreferences.residentFeatures(desired)])
                        })
                }
                do {
                    _ = try connection.applyResidentPreferences(action, desired: desired, deadline: deadline,
                                                               current: { owner }, dispatch: send)
                    precondition(rows.isEmpty)
                } catch let failure as WorkerFailure { errorCode = failure.code }
                let result: Fields = ["trace": trace, "state": connection.observed?.sceneReply().payload as Any,
                                      "error": errorCode as Any, "shortcuts": shortcuts as Any,
                                      "desired": try HadesPreferences.load(from: settings),
                                      "recovery": try journal.describe() as Any]
                results.append(result)
                if errorCode != nil { break }
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: ["name": name, "steps": results] as Fields),
                         as: UTF8.self))
        }
    }
}
