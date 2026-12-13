import Foundation

/// No socket or process provider. Each scripted receipt is consumed once
/// through the actual cold Connect reader and its subsequent status path.
final class RecordedScenes: WorkerAdapter {
    let connection: HadesColdConnect
    let journal: RuntimeRecoveryJournal
    let catalog: HadesCatalog
    let owner = ProcessLifetime(pid: 42, identity: "scene-fixture")
    var rows: [[String: Any]]
    var sequence: UInt64 = 0
    var trace = [String]()

    init(dataDirectory: URL) throws {
        let file = dataDirectory.appendingPathComponent("scenes.json")
        rows = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [[String: Any]]
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                         codec: JournalFormat.singleRequest(version: 2))
        connection = HadesColdConnect(journal: journal)
        catalog = try HadesCatalog(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        func next(_ id: String) throws -> HadesColdConnect.Receipt {
            var raw = rows.removeFirst()
            var metadata = raw["__mgtReceipt"] as! [String: String]
            metadata["id"] = id
            raw["__mgtReceipt"] = metadata
            trace.append(metadata["method"]!)
            let marker = try journal.read()!.requests[0]
            precondition(marker.method == command && marker.outcome == .unknown && !connection.ready)
            sequence += 1
            return .init(bytes: try JSONSerialization.data(withJSONObject: raw), sequence: sequence) { [self] in
                let saved = try journal.read()!.requests[0]
                precondition(saved.method == command && saved.receipt?["ackId"] as? String == id)
                precondition(saved.outcome == .confirmed && !connection.ready)
            }
        }
        switch command {
        case "catalog": return WorkerReply(try catalog.reply(params))
        case "connect":
            let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/fixture"))
            try connection.connect(target, socketPath: "/fixture", deadline: deadline, current: { owner },
                bootstrap: { request in
                    ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                                                                  "tainted": false, "cleanupPending": false] as [String: Any]]
                }, verifiedPing: { _, peer in peer == owner }, configure: next)
        case "status":
            try connection.status(deadline: deadline, current: { owner }, read: next)
        default: fatalError("A scene replay may not issue \(command)")
        }
        return connection.observed!.sceneReply()
    }

    func close() { connection.detach() }
}

@main
enum ResidentScene {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = try RecordedScenes(dataDirectory: directory)
        let router = try WorkerRouter(adapter: source)
        func route(_ command: String, _ id: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
            try BackendFiles.json(router.route(["id": id, "command": command, "params": params]))
        }
        func emit(_ row: [String: Any]) throws {
            print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
        }
        var equipment = [String: Bool]()
        for language in ["en", "zh-CN"] {
            let catalog = try route("catalog", language, ["language": language])["result"] as! [String: Any]
            var ordered = [String: [[String]]]()
            for field in ["catalog", "resourceCatalog"] {
                ordered[field] = (catalog[field] as! [[String: Any]]).map { item in
                    let id = item["id"] as! String
                    if field == "catalog" { equipment[id] = HadesScenePolicy.isEquipment(item["kind"] as! String) }
                    return [id, item["name"] as! String]
                }
            }
            try emit(["language": language, "ordered": ordered])
        }
        for index in 0..<source.rows.count {
            let command = index == 0 ? "connect" : "status"
            let request = ["command": command, "id": "step-\(index)"]
            let bytes = try router.route(request)
            let repeated = try router.route(request)
            precondition(bytes == repeated)
            let reply = try BackendFiles.json(bytes)
            if reply["ok"] as? Bool != true {
                precondition(source.connection.observed == nil && !source.connection.ready)
                try emit(reply)
                continue
            }
            let observed = source.connection.observed!
            let policy = HadesScenePolicy(scene: observed.scene)
            let owned = !observed.heroID.isEmpty
            let traits = observed.fields["traits"] as? [[String: Any]] ?? []
            let warnings = traits.map { trait in
                policy.warning(runOwned: owned && equipment[trait["name"] as! String] != true) as Any
            }
            let pending = try source.journal.read()
            precondition(pending == nil)
            try emit(["reply": reply, "checks": observed.sceneChecks, "ready": source.connection.ready,
                      "reward": owned && policy.allowsReward(hasWorld: observed.fields["world"] is [String: Any]),
                      "temporaryWarning": policy.warning(runOwned: owned) as Any,
                      "rewardWarning": policy.warning(runOwned: owned, key: HadesScenePolicy.rewardReset) as Any,
                      "traitWarnings": warnings])
        }
        source.close()
        let restarted = try RecordedScenes(dataDirectory: directory)
        let fresh = try WorkerRouter(adapter: restarted)
        let refusal = try BackendFiles.json(fresh.route(["id": "fresh", "command": "status"]))
        precondition(restarted.connection.observed == nil && restarted.trace.isEmpty)
        try emit(["trace": source.trace, "restart": refusal])
    }
}
