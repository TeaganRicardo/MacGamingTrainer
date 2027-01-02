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
                try verifyAspects(catalog: source.catalog, directory: directory)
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

    /// The recorded run supplies the Hero and room. Its Aspect, boon,
    /// Keepsake and Companion are written here, as the resident reports them.
    private static func verifyAspects(catalog: HadesCatalog, directory: URL) throws {
        typealias Row = [String: Any]
        let scenes = try JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("scenes.json"))) as! [Row]
        func trait(_ name: String, _ member: Int, _ rarity: String) -> Row {
            ["instanceId": "trait:\(name):\(member)", "name": name, "rarity": rarity, "level": 1]
        }
        let boon = trait("ZeusWeaponTrait", 2, "Rare"), keepsake = trait("ChaosBoonTrait", 3, "Epic")
        let companion = trait("FuryAssistTrait", 4, "Common")
        let old = trait("SwordBaseUpgradeTrait", 1, "Heroic"), new = trait("SwordConsecrationTrait", 5, "Epic")
        let request: Row = ["trait": "SwordConsecrationTrait", "rarity": "Epic"]

        struct Refused: Error { let code: String; let text: String }
        /// Each case connects afresh, sends at most one command and polls it.
        func apply(_ name: String, _ action: SelectedWorkerCommand = .applyAspect, params: Row = request,
                   mounted: [Row], answer: [Row]) throws -> (ready: Bool, traits: [Row]?, sent: Int, refused: Refused?) {
            let folder = directory.appendingPathComponent("aspect-" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var run = scenes.first { ($0["result"] as! Row)["scene"] as? String == "run" }!
            var state = run["result"] as! Row
            state["traits"] = mounted
            run["result"] = state
            run["__mgtReceipt"] = ["id": "", "method": "configure"]
            try JSONSerialization.data(withJSONObject: [run]).write(to: folder.appendingPathComponent("scenes.json"))
            let source = try RecordedScenes(dataDirectory: folder)
            _ = try source.dispatch("connect", params: [:], requestID: "connect")
            var frames = answer, sent = 0, sequence = UInt64(100), refused: Refused?
            do {
                _ = try source.connection.traitAction(action,
                    params: params.merging(["target": ["heroId": source.connection.observed!.heroID]]) { own, _ in own },
                    requestID: name, catalog: catalog, deadline: ContinuousClock.now.advanced(by: .seconds(5)),
                    current: { source.owner }, exchange: { id, step in
                        if case .submit(let command, let values) = step {
                            sent += 1
                            precondition(command == action && Set(values.keys) == ["target", "requestId", "trait", "rarity"], name)
                        }
                        var frame = frames.removeFirst()
                        frame["id"] = id
                        if let traits = frame.removeValue(forKey: "traits") {
                            state["traits"] = traits
                            frame["result"] = state
                        }
                        sequence += 1
                        return .init(bytes: try JSONSerialization.data(withJSONObject: frame), sequence: sequence) {}
                    })
            } catch let error as WorkerFailure { refused = Refused(code: error.code, text: error.presentation) }
            precondition(frames.isEmpty, name)
            return (source.connection.ready, source.connection.observed?.fields["traits"] as? [Row], sent, refused)
        }
        func done(_ traits: [Row], started: Bool = true) -> [Row] {
            [["state": "pending", "mutationStarted": false], ["state": "running", "mutationStarted": started],
             ["state": "complete", "mutationStarted": started, "traits": traits]]
        }
        func failed(_ key: String, started: Bool = false) -> [Row] {
            [["state": "error", "mutationStarted": started, "error": "[string \"resident\"]:7: hades.error." + key]]
        }

        let held = [old, boon, keepsake, companion]
        for (name, mounted, answer) in [("switch", held, [new, boon, keepsake, companion]),
                                        ("first", [boon], [boon, new])] {
            let result = try apply(name, mounted: mounted, answer: done(answer))
            precondition(result.refused == nil && result.ready && result.sent == 1, name)
            precondition(NSArray(array: result.traits!).isEqual(answer), name)
        }
        // Choosing what is already applied changes nothing, and must say so.
        let same = [new, boon, keepsake]
        let unchanged = try apply("same", mounted: same, answer: done(same, started: false))
        precondition(unchanged.refused == nil && unchanged.ready)

        // None of these proves that the chosen Aspect replaced the old one.
        var wrongRank = new; wrongRank["rarity"] = "Common"
        var reused = new; reused["instanceId"] = "trait:SwordConsecrationTrait:1"
        var borrowed = new; borrowed["instanceId"] = "trait:SwordConsecrationTrait:2"
        for (name, answer) in [
            ("kept-old", [old, boon, keepsake, companion]), ("both", [old, new, boon, keepsake, companion]),
            ("wrong-rank", [wrongRank, boon, keepsake, companion]), ("reused", [reused, boon, keepsake, companion]),
            ("borrowed", [borrowed, keepsake, companion]),
            ("no-aspect", [boon, keepsake, companion]), ("lost-keepsake", [new, boon, companion]),
            ("lost-companion", [new, boon, keepsake]), ("lost-boon", [new, keepsake, companion]),
        ] {
            let result = try apply(name, mounted: held, answer: done(answer))
            precondition(result.refused?.code == "outcome_unknown" && !result.ready, name)
        }

        // The Aspect may change weapon effects while combat counters advance,
        // but every existing boon, Hammer and permanent Chaos blessing stays.
        let hammer = trait("SwordBackstabTrait", 8, "Common")
        let chaos = trait("ChaosBlessingMeleeTrait", 9, "Rare")
        let temporary = trait("TemporaryMoveSpeedTrait", 10, "Common")
        var stack = trait("AthenaWeaponTrait", 6, "Rare")
        stack["instanceId"] = "trait:AthenaWeaponTrait:6,7"
        stack["level"] = 2
        stack["memberRarities"] = ["6": "Rare", "7": ""]
        stack["rarityOwner"] = "6"
        var timed = boon; timed["remainingUses"] = 3; timed["cooldown"] = 2
        var advanced = timed; advanced["remainingUses"] = 2; advanced["cooldown"] = 1
        let upgraded = [old, timed, keepsake, companion, hammer, stack, chaos, temporary]
        let survived = [new, advanced, keepsake, companion, hammer, stack, chaos]
        let combat = try apply("combat-counters", mounted: upgraded, answer: done(survived))
        precondition(combat.refused == nil && combat.ready && combat.sent == 1)
        precondition(NSArray(array: combat.traits!).isEqual(survived))

        var changedBoon = advanced; changedBoon["rarity"] = "Epic"
        var replacedHammer = hammer; replacedHammer["instanceId"] = "trait:SwordBackstabTrait:11"
        var changedStack = stack; changedStack["memberRarities"] = ["6": "Rare", "7": "Rare"]
        let reducedStack = trait("AthenaWeaponTrait", 6, "Rare")
        for (name, answer) in [
            ("changed-boon-rank", [new, changedBoon, keepsake, companion, hammer, stack, chaos]),
            ("lost-hammer", [new, advanced, keepsake, companion, stack, chaos]),
            ("replaced-hammer", [new, advanced, keepsake, companion, replacedHammer, stack, chaos]),
            ("changed-member-rank", [new, advanced, keepsake, companion, hammer, changedStack, chaos]),
            ("reduced-boon-level", [new, advanced, keepsake, companion, hammer, reducedStack, chaos]),
            ("lost-chaos-blessing", [new, advanced, keepsake, companion, hammer, stack]),
        ] {
            let result = try apply(name, mounted: upgraded, answer: done(answer))
            precondition(result.refused?.code == "outcome_unknown" && !result.ready && result.sent == 1, name)
        }

        // A refusal before anything changed keeps the connection and says why.
        for key in ["forceEquipmentUnavailable", "traitWeaponRequired"] {
            let result = try apply(key, mounted: held, answer: failed(key))
            precondition(result.refused?.text == "hades.error." + key && result.ready && result.sent == 1, key)
        }
        let late = try apply("late", mounted: held, answer: failed("outcomeUnknown", started: true))
        precondition(late.refused?.code == "outcome_unknown" && !late.ready)

        // Each command takes its own kinds only, and nothing is sent otherwise.
        for (name, action, params) in [
            ("boon", SelectedWorkerCommand.applyAspect, ["trait": "ZeusWeaponTrait", "rarity": "Epic"] as Row),
            ("rank", .applyAspect, ["trait": "SwordConsecrationTrait", "rarity": "Duo"]),
            ("unknown", .applyAspect, ["trait": "Unknown", "rarity": "Epic"]),
            ("acquired", .addTrait, ["trait": "SwordConsecrationTrait", "rarity": "Epic", "level": 1]),
        ] {
            let result = try apply(name, action, params: params, mounted: held, answer: [])
            precondition(result.refused?.code == "invalid_value" && result.sent == 0 && result.ready, name)
        }

        // The resident receives the Aspect before its rank.
        let program = try HadesResidentProgram(directory: directory.appendingPathComponent("backend"))
        let lua = try program.command("one", method: "apply_aspect", values: request.merging(["target": ["heroId": "hero"]]) { own, _ in own })
        precondition(lua.hasSuffix(
            "runtime.submit_trait_command('one','apply_aspect',table.pack(\"SwordConsecrationTrait\",\"Epic\")))"), lua)
    }
}


private func fixtureRoute(_ router: WorkerRouter, _ fields: [String: Any]) throws -> Data {
    try router.route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
}
