import Foundation

private typealias Row = [String: Any]

/// The only exchange source is the recorded resident fixture. Keep the
/// request and dispatch IDs distinct, including on terminal ACK failure.
private final class EquipmentReplay: WorkerAdapter {
    let session: HadesColdConnect
    let journal: RuntimeRecoveryJournal
    let owner = ProcessLifetime(pid: 42, identity: "equipment-fixture")
    let catalog: HadesCatalog
    var frames: [Row] = []
    var mode = "normal"
    var sends = 0
    var acks = 0
    var sequence: UInt64 = 0

    init(dataDirectory directory: URL) throws {
        journal = RuntimeRecoveryJournal(path: directory, codec: JournalFormat.singleRequest(version: 2))
        session = HadesColdConnect(journal: journal)
        catalog = try HadesCatalog(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: Row, requestID: String) throws -> WorkerReply {
        let action = SelectedWorkerCommand(rawValue: command)!
        let deadline = ContinuousClock.now.advanced(by: .seconds(action.timeout))
        func next(_ id: String) throws -> HadesColdConnect.Receipt {
            let marker = try journal.read()!.requests[0]
            precondition(marker.outcome == .unknown && marker.method == command && !session.ready)
            var row = frames.removeFirst()
            let direct = row["__mgtReceipt"] != nil
            let state = row["state"] as? String
            let waiting = state == "pending" || state == "running"
            if mode == "badPending" && waiting {
                row["mutationStarted"] = true
                frames = [["state": "cancelled", "mutationStarted": false]]
            }
            if mode == "regressed" && state == "complete" { row["mutationStarted"] = false }
            if mode == "startedNoOp" && state == "complete" { row["mutationStarted"] = true }
            if mode == "staleStarted" && state == "error" { row["mutationStarted"] = true }
            if mode == "staleMissing" && state == "error" { row.removeValue(forKey: "mutationStarted") }
            if mode == "dropped" && !waiting { row.removeValue(forKey: "result") }
            let cancelled = !waiting && (mode == "cancelled" || mode == "started")
            if cancelled { row = ["state": "cancelled", "mutationStarted": mode == "started"] }
            if direct {
                var stamp = row["__mgtReceipt"] as! [String: String]
                stamp["id"] = id
                row["__mgtReceipt"] = stamp
            } else {
                row["id"] = mode == "stale" && !waiting ? "old" : id
            }
            if !waiting, var result = row["result"] as? Row {
                switch mode {
                case "changedRank", "retiredElsewhere":
                    var traits = result["traits"] as! [Row]
                    if mode == "changedRank" {
                        traits[0]["rarity"] = "Common"
                    } else {
                        let previous = session.observed!.fields["traits"] as! [Row]
                        let retired = previous[0]["instanceId"] as! String
                        let id = "trait:TrapDamageTrait:" + retired.split(separator: ":").last!
                        traits.append(["instanceId": id, "name": "TrapDamageTrait", "level": 1, "rarity": "Rare"])
                    }
                    result["traits"] = traits
                case "retiredOwner", "borrowSibling", "dropSibling":
                    let prior = session.observed!.fields["traits"] as! [Row]
                    var traits = result["traits"] as! [Row]
                    if mode == "dropSibling" {
                        traits.removeFirst()
                    } else {
                        let donor = prior[mode == "retiredOwner" ? 0 : 1]["instanceId"] as! String
                        let last = traits.count - 1
                        let name = traits[last]["name"] as! String
                        traits[last]["instanceId"] = "trait:" + name + ":" + donor.split(separator: ":").last!
                    }
                    result["traits"] = traits
                case "wrongEquipment": result["traits"] = [Row]()
                case "duplicate": result["traits"] = (result["traits"] as! [Row]) + (result["traits"] as! [Row])
                case "wrongHero": result["heroId"] = "other"
                case "oldRows": result["traits"] = session.observed!.fields["traits"]
                case "lostBlessing": result["traits"] = Array((result["traits"] as! [Row]).dropLast())
                case "lostExisting":
                    var traits = result["traits"] as! [Row]
                    traits.remove(at: 1)
                    result["traits"] = traits
                case "wrongPair", "missingPair":
                    var traits = result["traits"] as! [Row]
                    let last = traits.count - 1
                    traits[last]["blessing"] = mode == "wrongPair" ? "Other" : nil
                    result["traits"] = traits
                case "reuseOwner", "borrowTimer", "retiredTimer", "moveOld", "malformedMembers", "doubleGrant":
                    let prior = session.observed!.fields["traits"] as! [Row]
                    let selected = prior.first { $0["instanceId"] as? String == params["instanceId"] as? String }!
                    let timer = prior.first { $0["name"] as? String == "CooldownTrait" }!
                    let donor = mode == "borrowTimer" || mode == "retiredTimer" ? timer : selected
                    let member = (donor["instanceId"] as! String).split(separator: ":").last!
                    let replacement = action == .updateTrait ? selected["name"] : selected["blessing"]
                    let target = mode == "moveOld" ? "CooldownTrait" : replacement as! String
                    var traits = result["traits"] as! [Row]
                    let priorIDs = Set(prior.compactMap { $0["instanceId"] as? String })
                    let index = traits.firstIndex {
                        $0["name"] as? String == target && (mode == "moveOld" || !priorIDs.contains($0["instanceId"] as! String))
                    }!
                    let id = traits[index]["instanceId"] as! String
                    var members = id.split(separator: ":").last!.split(separator: ",")
                    if mode == "doubleGrant" {
                        members.append("100000")
                        traits[index]["level"] = 2
                    } else {
                        members[0] = mode == "malformedMembers" ? "bad" : member
                    }
                    traits[index]["instanceId"] = "trait:" + target + ":" + members.joined(separator: ",")
                    if mode == "retiredTimer" { traits.removeAll { $0["name"] as? String == "CooldownTrait" } }
                    result["traits"] = traits
                case "singletonMap":
                    var traits = result["traits"] as! [Row]
                    let index = traits.count - 1
                    let id = (traits[index]["instanceId"] as! String).split(separator: ":").last!
                    traits[index]["memberRarities"] = [String(id): "Rare"]
                    result["traits"] = traits
                case "noRanks", "foreignRank", "changedOldRank", "editableMixed", "wrongNewRank", "implicitNewRank",
                     "flippedDisplay", "extraExplicit", "missingOwner":
                    var traits = result["traits"] as! [Row]
                    let prior = session.observed!.fields["traits"] as! [Row]
                    let target = params["trait"] as! String
                    let index = traits.firstIndex { $0["name"] as? String == target }!
                    let old = prior.first { $0["name"] as? String == target }!["memberRarities"] as! [String: String]
                    var ranks = traits[index]["memberRarities"] as! [String: String]
                    let added = ranks.keys.first { old[$0] == nil }!
                    if mode == "changedOldRank" { ranks[old.first { $0.value == "Rare" }!.key] = "Common" }
                    if mode == "foreignRank" { ranks["100000"] = "Common" }
                    if mode == "editableMixed" { traits[index]["canEdit"] = true }
                    if mode == "flippedDisplay" { traits[index]["rarity"] = "Common" }
                    if mode == "missingOwner" { traits[index].removeValue(forKey: "rarityOwner") }
                    if mode == "extraExplicit" {
                        let copy = ranks.keys.first { old[$0] == nil && ranks[$0] == "" }!
                        ranks[copy] = "Common"
                    }
                    if mode == "wrongNewRank" { ranks[added] = "Common" }
                    if mode == "implicitNewRank" { ranks[added] = "" }
                    traits[index]["memberRarities"] = mode == "noRanks" ? nil : ranks
                    result["traits"] = traits
                case "overlap", "borrowed", "departed":
                    let prior = session.observed!.fields["traits"] as! [Row]
                    var previous = prior.last!
                    let id = previous["instanceId"] as! String
                    if mode == "overlap" {
                        // A new group ID containing an already live physical member.
                        previous["instanceId"] = String(id.prefix { $0 != "," })
                        previous["level"] = 1
                        result["traits"] = prior + [previous]
                    } else {
                        // The apparent stack's extra member belongs to the cooldown.
                        let donor = prior.first!["instanceId"] as! String
                        previous["instanceId"] = id + "," + donor.split(separator: ":").last!
                        var ranks = previous["memberRarities"] as! [String: String]
                        ranks[String(donor.split(separator: ":").last!)] = "Rare"
                        previous["memberRarities"] = ranks
                        previous["level"] = 3
                        let surviving = prior.dropLast().dropFirst(mode == "departed" ? 1 : 0)
                        result["traits"] = Array(surviving) + [previous]
                    }
                case "pairedOnly":
                    var traits = result["traits"] as! [Row]
                    let index = traits.count - 1
                    traits[index]["curse"] = "ChaosCurseTrapDamageTrait"
                    traits[index]["blessing"] = traits[index]["name"]
                    result["traits"] = traits
                case "wrongLevel", "wrongDuration", "wrongRarity", "foreignStack", "inertCurse":
                    var traits = result["traits"] as! [Row]
                    let last = traits.count - 1
                    if mode == "foreignStack" { traits[last]["instanceId"] = "trait:TrapDamageTrait:10001,10002,10003" }
                    if mode == "inertCurse" { traits[last]["canExpire"] = false }
                    if mode == "wrongLevel" { traits[last]["level"] = 1 }
                    if mode == "wrongDuration" { traits[last]["remainingUses"] = 5 }
                    if mode == "wrongRarity" { traits[last]["rarity"] = "Common" }
                    result["traits"] = traits
                case "lostPriorPair":
                    var traits = result["traits"] as! [Row]
                    traits.remove(at: traits.count - 2)
                    result["traits"] = traits
                case "earlyBlessing":
                    var traits = result["traits"] as! [Row]
                    var extra = traits.last!
                    extra["instanceId"] = "premature"
                    extra["name"] = extra["blessing"]
                    traits.append(extra)
                    result["traits"] = traits
                case "extra":
                    var traits = result["traits"] as! [Row]
                    var extra = action == .setTraitUses && (params["uses"] as? Int) == 4 || action == .updateTrait
                        ? traits.first! : traits.last!
                    extra["instanceId"] = "another-physical-copy"
                    traits.append(extra)
                    result["traits"] = traits
                case "lostSibling": result["traits"] = (result["traits"] as! [Row]).suffix(1).map { $0 }
                case "unchanged": result["canOpenSellTraits"] = true
                default: break
                }
                row["result"] = result
            }
            sequence += 1
            return .init(bytes: try JSONSerialization.data(withJSONObject: row), sequence: sequence) { [self] in
                let pending = try journal.read()!.requests[0]
                if waiting || cancelled || state == "error" {
                    precondition(pending.outcome == .unknown)
                } else {
                    precondition(pending.outcome == .confirmed && pending.receipt?["ackId"] as? String == id)
                    if mode == "lostAck" { throw BackendStorageError.malformed }
                }
                acks += 1
            }
        }
        switch action {
        case .connect:
            let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/fixture"))
            try session.connect(target, socketPath: "/fixture", deadline: deadline, current: { owner },
                bootstrap: { request in
                    ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                        "tainted": false, "cleanupPending": false] as Row]
                }, verifiedPing: { _, peer in peer == owner }, configure: next)
        case .status:
            try session.status(deadline: deadline, current: { owner }, read: next)
        default:
            var active: String?
            _ = try session.traitAction(action, params: params, requestID: requestID, catalog: catalog,
                deadline: deadline, current: { owner }, exchange: { id, step in
                    switch step {
                    case .submit(let method, let values):
                        precondition(active == nil && method == action && id != requestID)
                        precondition(NSDictionary(dictionary: values).isEqual(to: params.merging(["requestId": requestID]) { _, b in b }))
                        active = id
                        sends += 1
                    case .poll:
                        precondition(active == id && action != .openSellTraits)
                    }
                    return try next(id)
                })
        }
        return session.observed!.sceneReply()
    }

    func close() { session.detach() }
}

@main
enum Equipment {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let phaseFile = folder.appendingPathComponent("native-phase.txt")
        try "load-rows".write(to: phaseFile, atomically: true, encoding: .utf8)
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("rows.json"))) as! [Row]
        let switching = CommandLine.arguments[3] == "switching"
        let shard = switching ? 0 : Int(CommandLine.arguments[4])!
        let shardCount = switching ? 1 : Int(CommandLine.arguments[5])!
        let scenarios = switching
            ? [("normal", -1), ("retiredOwner", 3), ("borrowSibling", 4), ("dropSibling", 3), ("dropSibling", 4),
               ("duplicate", 4), ("changedRank", 4), ("retiredElsewhere", 3), ("retiredOwner", 5), ("dropSibling", 5), ("oldRows", 4), ("wrongHero", 3), ("lostAck", 4)]
            : [("normal", -1), ("badPending", 1), ("dropped", 1), ("stale", 1),
                              ("wrongEquipment", 1), ("duplicate", 1), ("cancelled", 1), ("started", 1),
                              ("wrongHero", 1), ("lostAck", 1), ("regressed", 2), ("unchanged", 4), ("lostAck", 4),
                              ("regressed", 1), ("oldRows", 9), ("oldRows", 10), ("oldRows", 11), ("lostSibling", 12),
                              ("oldRows", 13), ("oldRows", 14), ("lostAck", 14), ("lostBlessing", 16),
                              ("wrongPair", 16), ("missingPair", 16), ("extra", 16), ("extra", 11), ("extra", 13),
                              ("extra", 7), ("startedNoOp", 7), ("staleStarted", 13), ("staleMissing", 13),
                              ("extra", 18), ("lostBlessing", 20), ("extra", 20), ("lostExisting", 20),
                              ("doubleGrant", 16), ("pairedOnly", 9), ("missingPair", 27),
                              ("reuseOwner", 9), ("borrowTimer", 9), ("retiredTimer", 9), ("moveOld", 9),
                              ("malformedMembers", 9), ("reuseOwner", 16), ("borrowTimer", 16),
                              ("retiredTimer", 16), ("moveOld", 16), ("reuseOwner", 20), ("reuseOwner", 25),
                              ("oldRows", 21), ("regressed", 21), ("wrongLevel", 22), ("wrongRarity", 22),
                              ("wrongHero", 23), ("wrongPair", 23), ("wrongDuration", 23), ("earlyBlessing", 23),
                              ("overlap", 22), ("borrowed", 22), ("departed", 22), ("pairedOnly", 26),
                              ("foreignStack", 22), ("inertCurse", 23), ("oldRows", 24), ("extra", 24), ("lostPriorPair", 24), ("lostAck", 24),
                              ("noRanks", 28), ("foreignRank", 28), ("changedOldRank", 28), ("editableMixed", 28),
                              ("wrongNewRank", 29), ("implicitNewRank", 29), ("lostAck", 28),
                              ("extraExplicit", 28), ("flippedDisplay", 28), ("missingOwner", 28), ("singletonMap", 30)]
        for (scenarioIndex, scenario) in scenarios.enumerated() where scenarioIndex % shardCount == shard {
            let (mode, index) = scenario
            let label = index < 0 ? mode : "\(mode)-\(index)"
            try "replay:\(label)".write(to: phaseFile, atomically: true, encoding: .utf8)
            let fixture = try EquipmentReplay(dataDirectory: folder.appendingPathComponent(label))
            let router = try WorkerRouter(adapter: fixture)
            for (i, row) in rows.enumerated() {
                let request = row["request"] as! Row
                let action = SelectedWorkerCommand(rawValue: request["command"] as! String)!
                precondition(action.timeout == row["timeout"] as! Double)
                if i == 1 {
                    let input = request["params"] as! Row
                    for (k, v): (String, Any) in [("level", true), ("trait", "Unknown"), ("level", 2), ("rarity", "Missing")] {
                        var bad = input
                        bad[k] = v
                        let check = try BackendFiles.json(fixtureRoute(router, ["id": "invalid-\(k)-\(v)", "command": action.rawValue, "params": bad]))
                        precondition((check["error"] as? Row)?["code"] as? String == "invalid_value")
                    }
                }
                if i == 1 || i == 4 {
                    for hero in ["", "stale"] {
                        var invalid = request["params"] as! Row
                        invalid["target"] = ["heroId": hero]
                        let stale = try BackendFiles.json(fixtureRoute(router, ["id": "bad-\(i)-\(hero)", "command": action.rawValue,
                                                                       "params": invalid]))
                        let error = stale["error"] as! Row
                        precondition(error["code"] as? String == (hero.isEmpty ? "stale_target" : "runtime_not_ready"))
                        precondition(error["presentation"] as? String == "hades.error.staleTarget")
                    }
                }
                if switching && i == 8 {
                    let run = rows[6]["expected"] as! Row
                    let current = request["params"] as! Row
                    var wrongHero = current
                    wrongHero["target"] = run["target"]
                    let old = try BackendFiles.json(fixtureRoute(router, ["id": "retiredHero", "command": action.rawValue, "params": wrongHero]))
                    precondition((old["error"] as? Row)?["presentation"] as? String == "hades.error.staleTarget")
                    let id = (run["traits"] as! [Row]).first!["instanceId"]!
                    let retired: Row = ["instanceId": id, "target": current["target"]!]
                    let stale = try BackendFiles.json(fixtureRoute(router, ["id": "oldInstance", "command": "remove_trait", "params": retired]))
                    precondition((stale["error"] as? Row)?["presentation"] as? String == "hades.error.staleTrait")
                }
                if i == 10 {
                    let retired = (rows[9]["request"] as! Row)["params"] as! Row
                    let stale = try BackendFiles.json(fixtureRoute(router, ["id": "retired", "command": action.rawValue, "params": retired]))
                    precondition((stale["error"] as? Row)?["presentation"] as? String == "hades.error.staleTrait")
                }
                if mode == "normal", let invalid = row["invalid"] as? [Row] {
                    for sample in invalid {
                        let check = try BackendFiles.json(fixtureRoute(router, sample["request"] as! Row))
                        let got = check["error"] as! Row
                        let expected = sample["error"] as! Row
                        precondition(got["code"] as? String == expected["code"] as? String)
                        precondition(got["presentation"] as? String == expected["presentation"] as? String)
                    }
                }
                if i == index { fixture.mode = mode }
                fixture.frames = row["frames"] as! [Row]
                if i == index && (mode == "staleStarted" || mode == "staleMissing") {
                    let stale = rows.last!["refusal"] as! Row
                    fixture.frames = stale["frames"] as! [Row]
                }
                let raw = try fixtureRoute(router, request)
                let repeated = try fixtureRoute(router, request)
                precondition(raw == repeated)
                if mode == "badPending" && i == index {
                    precondition(fixture.frames.count == 1)
                } else { precondition(fixture.frames.isEmpty) }
                if action != .connect && action != .status {
                    var changed = request
                    changed["params"] = ["target": ["heroId": "conflict"]]
                    let collision = try BackendFiles.json(fixtureRoute(router, changed))
                    precondition((collision["error"] as? Row)?["code"] as? String == "duplicate_conflict")
                }
                let reply = try BackendFiles.json(raw)
                let error = (reply["error"] as? Row)?["code"] as? String
                if i == index {
                    if mode == "cancelled" {
                        let marker = try fixture.journal.read()
                        precondition(error == "runtime_not_ready" && marker == nil && fixture.session.ready)
                        precondition((reply["error"] as? Row)?["presentation"] as? String == "hades.error.runtimeNotReady")
                        break
                    }
                    precondition(error == (mode == "lostAck" ? "restart_required" : "outcome_unknown"),
                                 "\(label): \(error ?? "unexpected success")")
                    precondition(!fixture.session.ready && fixture.session.observed == nil)
                    let fresh = try EquipmentReplay(dataDirectory: folder.appendingPathComponent(label))
                    let restarted = try WorkerRouter(adapter: fresh)
                    let refused = try BackendFiles.json(fixtureRoute(restarted, rows[0]["request"] as! Row))
                    let refusal = refused["error"] as? Row
                    precondition(refusal?["code"] as? String == error)
                    precondition(refusal?["earlierAction"] as? Bool ?? false == (error == "outcome_unknown"))
                    precondition(fresh.sequence == 0 && fresh.sends == 0)
                    break
                }
                guard let state = reply["result"] as? Row else { fatalError("\(label) \(i) \(reply)") }
                let expected = row["expected"] as! Row
                for key in ["traits", "target", "canOpenSellTraits", "scene"] {
                    precondition((state[key] as! NSObject).isEqual(expected[key]))
                }
                let saved = try fixture.journal.read()
                precondition(saved == nil && fixture.session.ready)
                if mode == "normal", let rejected = row["refusal"] as? Row {
                    fixture.frames = rejected["frames"] as! [Row]
                    let original = rejected["request"] as! Row
                    let bytes = try fixtureRoute(router, original)
                    let again = try fixtureRoute(router, original)
                    let failure = try BackendFiles.json(bytes)["error"] as! Row
                    let expected = rejected["error"] as! Row
                    precondition(failure["code"] as? String == expected["code"] as? String)
                    precondition(failure["presentation"] as? String == expected["presentation"] as? String)
                    let marker = try fixture.journal.read()
                    precondition(bytes == again && fixture.frames.isEmpty && marker == nil)
                    let stale = expected["presentation"] as? String == "hades.error.staleTrait"
                    precondition(fixture.session.ready == !stale)
                    if stale {
                        precondition(fixture.session.observed?.heroID == "")
                        precondition(fixture.session.observed?.fields["traits"] == nil)
                    }
                }
            }
            print(label, fixture.sends, fixture.acks)
        }
        try "complete".write(to: phaseFile, atomically: true, encoding: .utf8)
    }
}


private func fixtureRoute(_ router: WorkerRouter, _ fields: [String: Any]) throws -> Data {
    try router.route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
}
