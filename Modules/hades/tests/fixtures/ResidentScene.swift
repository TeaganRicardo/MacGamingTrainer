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

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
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
        case "set_value":
            let hero = (params["target"] as! [String: String])["heroId"]!
            precondition(params["field"] as? String == "money" && params["value"] as? Int == 71)
            precondition(connection.observed?.scene == "house" && connection.observed?.heroID == hero)
            _ = try connection.perform(command, requestID: requestID, deadline: deadline, current: { owner },
                                       validate: { $0.fields["money"] as? Int == 71 }, dispatch: next)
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
            try BackendFiles.json(fixtureRoute(router, ["id": id, "command": command, "params": params]))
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
                    if field == "catalog" { equipment[id] = ["keepsake", "companion"].contains(item["kind"] as! String) }
                    return [id, item["name"] as! String]
                }
            }
            try emit(["language": language, "ordered": ordered])
        }
        // The handwritten native replay supplies its one admissible reward; the
        // shipped Lua replay uses the independently declared Workbench catalog.
        let packChoices: (rewards: [String: [HadesCatalog.Row]], chamberObjects: [HadesCatalog.Row]) =
            CommandLine.arguments.contains("--trait-contracts")
            ? try source.catalog.packChoices() : (["olympian": [["id": "fixtureReward"]]], [])
        var houseEdit: (request: [String: Any], receipt: Data, hero: String)?
        var houseEditReplayed = false
        for index in 0..<source.rows.count {
            let recordedMethod = (source.rows[0]["__mgtReceipt"] as! [String: String])["method"]
            let command = index == 0 ? "connect" : recordedMethod == "set_value" ? "set_value" : "status"
            var request: [String: Any] = ["command": command, "id": "step-\(index)"]
            if command == "set_value" {
                request["params"] = ["field": "money", "value": 71,
                                     "target": ["heroId": source.connection.observed!.heroID,
                                                "metricOwner": source.connection.observed!.metricOwner!]] as [String: Any]
            }
            let bytes = try fixtureRoute(router, request)
            let repeated = try fixtureRoute(router, request)
            precondition(bytes == repeated)
            let reply = try BackendFiles.json(bytes)
            if reply["ok"] as? Bool != true {
                precondition(source.connection.observed == nil && !source.connection.ready)
                try emit(reply)
                continue
            }
            let observed = source.connection.observed!
            if command == "set_value" {
                houseEdit = (request, bytes, observed.heroID)
            } else if observed.scene == "run", let houseEdit, !houseEditReplayed {
                // Lua replaced the House Hero with a Run Hero reusing its ObjectId.
                // The serial router must return the frozen House receipt without another write.
                precondition(observed.heroID != houseEdit.hero && observed.fields["money"] as? Int == 0)
                let count = source.sequence
                let replayed = try fixtureRoute(router, houseEdit.request)
                precondition(replayed == houseEdit.receipt && source.sequence == count)
                precondition(source.connection.observed?.heroID == observed.heroID &&
                             source.connection.observed?.fields["money"] as? Int == 0)
                houseEditReplayed = true
            }
            if index == 0 && CommandLine.arguments.dropFirst(3).contains("--trait-contracts") {
                try verifyTraitContracts(catalog: source.catalog, observed: observed)
            }
            let receipt = reply["result"] as! [String: Any]
            let target = receipt["target"] as! [String: String]
            let traits = observed.fields["traits"] as? [[String: Any]] ?? []
            func warning(_ command: String, _ fields: [String: Any]) -> String? {
                HadesPackReadings.successWarning(command, params: fields.merging(["target": target]) { _, v in v },
                    before: receipt, receipt: receipt, isEquipment: { equipment[$0] == true })
            }
            let warnings = traits.map { trait in warning("add_trait", ["trait": trait["name"]!]) as Any }
            let controls = HadesPackReadings.controls(receipt, rewards: packChoices.rewards,
                gainChoices: source.catalog.gainResourceChoices, chamberObjects: packChoices.chamberObjects)
            let pending = try source.journal.read()
            precondition(pending == nil)
            try emit(["reply": reply, "checks": observed.sceneChecks, "ready": source.connection.ready,
                      "reward": controls["spawnOlympian"]?["binding"] != nil,
                      "temporaryWarning": warning("set_value", ["field": "godGauge"]) as Any,
                      "rewardWarning": warning("spawn_reward", [:]) as Any,
                      "traitWarnings": warnings])
        }
        source.close()
        let restarted = try RecordedScenes(dataDirectory: directory)
        let fresh = try WorkerRouter(adapter: restarted)
        let refusal = try BackendFiles.json(fixtureRoute(fresh, ["id": "fresh", "command": "status"]))
        precondition(restarted.connection.observed == nil && restarted.trace.isEmpty)
        try emit(["trace": source.trace, "restart": refusal, "houseEditReplayed": houseEditReplayed])
    }

    private static func verifyTraitContracts(catalog: HadesCatalog, observed: HadesColdConnect.Observation) throws {
        // The corresponding game effects still run in the individual Lua fixtures.
        for id in ["TemporaryDoorHealTrait_Patroclus", "TemporaryImprovedWeaponTrait_Patroclus",
                   "UpgradedTemporaryLastStandHealTrait"] {
            let params: [String: Any] = ["trait": id, "rarity": "Common", "level": 1]
            let grant = try HadesTraitEdit(grant: .addTrait, params: params, previous: observed, catalog: catalog)
            precondition(Set(grant.values.keys) == Set(params.keys) &&
                         grant.values["trait"] as? String == id &&
                         grant.values["rarity"] as? String == "Common" &&
                         grant.values["level"] as? Int == 1, id)
        }

        let pair: [String: Any] = ["blessing": "ChaosBlessingMeleeTrait", "curse": "ChaosCurseNoMoneyTrait",
                                   "rarity": "Rare", "encounters": 3]
        let grant = try HadesTraitEdit(grant: .addChaosPair, params: pair, previous: observed, catalog: catalog)
        precondition(Set(grant.values.keys) == Set(pair.keys) &&
                     grant.values["blessing"] as? String == "ChaosBlessingMeleeTrait" &&
                     grant.values["curse"] as? String == "ChaosCurseNoMoneyTrait" &&
                     grant.values["rarity"] as? String == "Rare" && grant.values["encounters"] as? Int == 3)
        var wrongPair = pair
        wrongPair["blessing"] = "ZeusWeaponTrait"
        let curse: [String: Any] = ["trait": "ChaosCurseNoMoneyTrait", "rarity": "Common", "level": 1]
        for (action, parameters) in [(SelectedWorkerCommand.addChaosPair, wrongPair), (.addTrait, curse)] {
            do {
                _ = try HadesTraitEdit(grant: action, params: parameters, previous: observed, catalog: catalog)
                fatalError("Accepted invalid grant: \(action.rawValue)")
            } catch let error as WorkerFailure { precondition(error.code == "invalid_value") }
        }

        var fields = observed.fields
        fields["traits"] = [["instanceId": "effect:1", "name": "TemporaryDoorHealTrait_Patroclus", "canSetUses": true]]
        let bytes = try JSONSerialization.data(withJSONObject: [
            "__mgtReceipt": ["id": "combat", "method": "status"], "result": fields,
        ])
        let trait = try HadesColdConnect.Observation(bytes, id: "combat", read: .status, pid: observed.pid)
        do {
            _ = try HadesTraitEdit(.setTraitUses, params: ["instanceId": "effect:1", "uses": -1],
                                   previous: trait, catalog: catalog)
            fatalError("Accepted negative remaining uses")
        } catch let error as WorkerFailure { precondition(error.code == "invalid_value") }

        // The actual HadesTraitEdit gate proves the selected physical group
        // was rebuilt; a same-name sibling is not its successor.
        let selectedID = "trait:ZeusWeaponTrait:1", siblingID = "trait:ZeusWeaponTrait:2"
        let successorID = "trait:ZeusWeaponTrait:3,4"
        let selected: [String: Any] = ["instanceId": selectedID, "name": "ZeusWeaponTrait",
                    "rarity": "Common", "level": 1, "canEdit": true]
        var sibling = selected; sibling["instanceId"] = siblingID; sibling["canEdit"] = false
        var successor = selected
        successor["instanceId"] = successorID; successor["rarity"] = "Rare"; successor["level"] = 2
        func observation(_ rows: [[String: Any]], owner: String = observed.heroID, pid: Int32 = observed.pid) throws -> HadesColdConnect.Observation {
            var status = observed.fields
            status["heroId"] = owner
            status["traits"] = rows
            return try .init(JSONSerialization.data(withJSONObject: [
                "__mgtReceipt": ["id": "replacement", "method": "status"], "result": status,
            ]), id: "replacement", read: .status, pid: pid)
        }
        let before = try observation([sibling, selected])
        let edit = try HadesTraitEdit(.updateTrait, params: ["instanceId": selectedID, "rarity": "Rare", "level": 2],
                                     previous: before, catalog: catalog)
        let after = try observation([sibling, successor])
        precondition(edit.confirmed(after))
        let hint = HadesTraitEdit.confirmedReplacement(of: selectedID, previous: before, current: after)
        precondition(hint?.previous == selectedID && hint?.successor == successorID)
        func noReplacement(_ changed: HadesColdConnect.Observation) {
            precondition(HadesTraitEdit.confirmedReplacement(of: selectedID, previous: before, current: changed) == nil)
        }
        try noReplacement(observation([sibling, successor], owner: observed.heroID + ":other"))
        try noReplacement(observation([sibling, successor], pid: observed.pid + 1))
        try noReplacement(observation([sibling, selected]))
        try noReplacement(observation([sibling]))
        var another = successor; another["instanceId"] = "trait:ZeusWeaponTrait:5,6"
        let ambiguous = try observation([sibling, successor, another])
        precondition(!edit.confirmed(ambiguous))
        noReplacement(ambiguous)
        var reused = successor; reused["instanceId"] = "trait:ZeusWeaponTrait:1,4"
        try noReplacement(observation([sibling, reused]))
    }
}


private func fixtureRoute(_ router: WorkerRouter, _ fields: [String: Any]) throws -> Data {
    try router.route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
}
