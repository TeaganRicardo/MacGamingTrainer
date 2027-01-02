import Foundation

/// What the numeric and preference controls show, read from the Worker's receipt.
/// A detached receipt can confirm intent, but its placeholder zeroes are not Hero readings.
enum HadesPackReadings {
    typealias Fields = [String: Any]

    /// Only immutable pack definitions can be shared between replies. Action
    /// bindings, allowed subjects and current effects come from each receipt.
    struct CatalogWireValues {
        private let lists: BackendFields
        private let inputs: BackendFields

        init(_ traits: HadesPackTraitCatalog) throws {
            lists = try traits.lists.mapValues(BackendValue.init)
            inputs = try traits.acquisitionInputs.mapValues(BackendValue.init)
        }

        func response(_ reply: WorkerReply) -> any WorkerResponse {
            Response(reply: reply, catalog: self)
        }

        // The router marks the action dispatched before calling encode. A
        // malformed receipt must retain the normal unknown-outcome semantics.
        private struct Response: WorkerResponse {
            let reply: WorkerReply
            let catalog: CatalogWireValues

            func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
                var body = reply.payload
                guard var report = body.removeValue(forKey: "workbench") as? Fields,
                      let lists = report.removeValue(forKey: "lists") as? [String: [Fields]],
                      let aspects = lists[HadesPackTraitCatalog.aspectList],
                      let controls = report.removeValue(forKey: "controls") as? [String: Fields] else {
                    return try reply.wireResponse.encode(id: id, identity: identity)
                }
                var fields = try body.mapValues(BackendValue.init)
                var workbench = try report.mapValues(BackendValue.init)
                let live = try controls.filter { catalog.inputs[$0.key] == nil }.mapValues(BackendValue.init)
                workbench["controls"] = .object(catalog.inputs.merging(live) { _, current in current })
                let held = [HadesPackTraitCatalog.aspectList: try BackendValue(aspects)]
                workbench["lists"] = .object(catalog.lists.merging(held) { _, current in current })
                fields["workbench"] = .object(workbench)
                return try TypedWorkerReply(body: fields, target: .init(evidence: reply.target))
                    .encode(id: id, identity: identity)
            }
        }
    }

    struct PermanentResource: Equatable {
        let amount: Double
        let lockedAt: Int?
    }

    /// The save can be writable in the House before a Hero exists. A zero balance
    /// or zero-valued lock is not an absent resource; a retired save contributes none.
    static func permanentResources(_ receipt: Fields) -> [String: PermanentResource] {
        guard receipt["connected"] as? Bool == true, receipt["scene"] as? String != "main_menu",
              receipt["resourcesReady"] as? Bool == true, let balances = receipt["resources"] as? [String: NSNumber] else { return [:] }
        let locks = receipt["resourceLocks"] as? [String: Int] ?? [:]
        var result: [String: PermanentResource] = [:]
        for id in HadesPreferences.resources {
            if let balance = balances[id] {
                result[id] = PermanentResource(amount: balance.doubleValue, lockedAt: locks[id])
            }
        }
        return result
    }

    private static func ownerReady(_ feature: String, in receipt: Fields) -> Bool {
        let owner = feature == "resourceMultiplierEnabled" || feature == "resourceMultiplier" ? "resourcesReady" : "heroReady"
        return receipt["connected"] as? Bool == true && receipt[owner] as? Bool == true
    }

    /// A concrete successful reply may confirm an effect, a saved intent, or neither.
    /// No state from a previous request participates.
    static func shortcutFeedback(_ command: String, params: Fields, receipt: Fields) -> String? {
        guard let connected = receipt["connected"] as? Bool else { return nil }
        switch command {
        case "toggle_world_exit":
            guard let request = try? exitRequest(params) else { return nil }
            return shortcutFeedback(request.command, params: request.params, receipt: receipt)
        case "toggle_world_occurrence":
            let request = occurrenceRequest(params)
            return shortcutFeedback(request.command, params: request.params, receipt: receipt)
        // A chosen room or encounter waits for the next exit. Another reward for the room behind an exit does not.
        case "apply_world_exit": return replacesReward(params, receipt: receipt) ? "completed" : "deferred"
        case "apply_world_occurrence": return "deferred"
        // These routes return only after their native action-specific receipt
        // has been verified and acknowledged by HadesWorkerSession.change.
        case "cancel_world_exit", "cancel_world_occurrence",
             "spawn_reward", "generate_fishing", "generate_chaos_gate", "generate_chamber_object", "open_sell_traits",
             "gain_resource", "add_trait", "apply_aspect", "update_trait", "remove_trait", "set_trait_level", "set_trait_rarity",
             "set_trait_uses", "expire_trait", "refresh_trait", "add_chaos_pair":
            return "completed"
        case "load_profile":
            // The successful profile route committed the selected file's
            // preferences; its native effects may still await a ready scene.
            return connected && receipt["status"] as? String == "ready" ? "completed" : "deferred"
        case "disable_all":
            guard connected else { return "deferred" }
            guard HadesPreferences.residentEffectsCleared(receipt),
                  let settings = receipt["features"] as? Fields,
                  let speed = settings["gameSpeed"] as? Fields,
                  BackendFiles.number(speed["actual"]) == 1, !(speed["errorPresentation"] is String) else {
                return "unconfirmed"
            }
            return "disabled"
        case "set_feature":
            guard let feature = params["feature"] as? String, let features = receipt["features"] as? Fields else { return nil }
            if feature == "gameSpeed" {
                guard let speed = features[feature] as? Fields,
                      !(speed["errorPresentation"] is String),
                      let desired = BackendFiles.number(speed["desired"], in: 0...10),
                      let requested = BackendFiles.number(params["value"], in: 0...10),
                      Float(desired) == Float(requested) else { return "unconfirmed" }
                if !connected { return "deferred" }
                guard let actual = BackendFiles.number(speed["actual"], in: 0...10),
                      Float(actual) == Float(desired) else { return "unconfirmed" }
                return "completed"
            }
            guard HadesPreferences.toggles.contains(feature) else { return nil }
            guard let expected = HadesPreferences.receiptBool(params["value"]),
                  HadesPreferences.receiptBool(features[feature]) == expected else { return "unconfirmed" }
            if !connected { return expected ? "deferred" : "disabled" }
            guard ownerReady(feature, in: receipt) else { return "deferred" }
            let dormant = HadesPreferences.receiptBool((receipt["dormantFeatures"] as? Fields)?[feature]) == true
            if expected && dormant { return "deferred" }
            guard HadesPreferences.receiptBool((receipt["activeFeatures"] as? Fields)?[feature]) == expected else { return "unconfirmed" }
            return expected ? "enabled" : "disabled"
        default:
            return nil
        }
    }

    private static func replacesReward(_ params: Fields, receipt: Fields) -> Bool {
        guard params["reward"] is String, let room = params["room"] as? String, let token = params["doorToken"] as? String,
              let door = ((receipt["world"] as? Fields)?["doors"] as? [Fields])?.first(where: {
                  ($0["doorToken"] as? String)?.utf8.elementsEqual(token.utf8) == true
              }) else { return false }
        return room == "current" || room == door["roomKind"] as? String
    }

    /// An acknowledged hub edit has the same next-run lifetime warning as
    /// the incumbent controls. Inspect the admitted Hero and its exact trait,
    /// not a name selected later or an unrelated replacement receipt.
    static func successWarning(_ command: String, params: Fields, before: Fields, receipt: Fields,
                               isEquipment: (String) -> Bool) -> String? {
        guard ["house", "courtyard"].contains(before["scene"] as? String ?? ""),
              let owner = (before["target"] as? [String: String])?["heroId"],
              (params["target"] as? [String: String])?["heroId"] == owner,
              (receipt["target"] as? [String: String])?["heroId"] == owner,
              receipt["connected"] as? Bool == true else { return nil }
        let temporary = "hades.warning.runOwnedReset"
        switch command {
        case "set_value":
            switch params["field"] as? String {
            case "health", "maxHealth": return before["healthLocked"] as? Bool == true ? nil : temporary
            case "money": return before["moneyLocked"] as? Bool == true ? nil : temporary
            case "rerolls": return before["rerollsLocked"] as? Bool == true ? nil : temporary
            case "godGauge": return temporary
            default: return nil
            }
        case "gain_resource":
            return params["resource"] as? String == "Money" && before["moneyLocked"] as? Bool != true ? temporary : nil
        case "spawn_reward":
            return params["roomId"] == nil ? "hades.warning.spawnedRewardReset" : nil
        case "add_trait":
            guard let trait = params["trait"] as? String else { return nil }
            return isEquipment(trait) ? nil : temporary
        case "add_chaos_pair", "refresh_trait": return temporary
        case "update_trait", "set_trait_level", "set_trait_rarity", "remove_trait", "expire_trait", "set_trait_uses":
            guard let id = params["instanceId"] as? String,
                  let trait = (before["traits"] as? [Fields])?.first(where: { ($0["instanceId"] as? String)?.utf8.elementsEqual(id.utf8) == true }),
                  let name = trait["name"] as? String else { return nil }
            if command == "set_trait_uses" {
                return BackendFiles.integer(params["uses"]) == 0 && trait["canExpire"] as? Bool == true && isEquipment(name) ? nil : temporary
            }
            return isEquipment(name) ? nil : temporary
        default: return nil
        }
    }

    /// Level and rarity are independent edits. Resolve the untouched component
    /// from the exact observed instance, never from an unrelated UI draft.
    static func traitComponentRequest(_ params: Fields, traits: [Fields], levelEdit: Bool) throws -> Fields {
        guard let id = params["instanceId"] as? String,
              let trait = traits.first(where: { ($0["instanceId"] as? String)?.utf8.elementsEqual(id.utf8) == true }),
              let rarity = trait["rarity"] as? String, let level = trait["level"] as? Int else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleTrait")
        }
        let field = levelEdit ? "level" : "rarity"
        guard let choice = params[field] else { throw WorkerFailure("invalid_value", "hades.error.invalidValue") }
        var request = params
        request["rarity"] = levelEdit ? rarity : choice
        request["level"] = levelEdit ? choice : level
        return request
    }

    /// One stable button dispatches to the already-validated native commands.
    /// Cancelling does not infer a replacement lease from an observation.
    static func occurrenceRequest(_ params: Fields) -> (command: String, params: Fields) {
        if params["leaseToken"] != nil {
            var cancel = params
            cancel.removeValue(forKey: "targetID")
            return ("cancel_world_occurrence", cancel)
        }
        return ("apply_world_occurrence", params)
    }

    static func exitRequest(_ params: Fields) throws -> (command: String, params: Fields) {
        var request = params
        guard let choice = request.removeValue(forKey: "choice") as? String, !choice.isEmpty else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        if choice.hasPrefix("cancel:") {
            let token = String(choice.dropFirst("cancel:".count))
            guard !token.isEmpty else { throw WorkerFailure("invalid_value", "hades.error.invalidValue") }
            request["leaseToken"] = token
            return ("cancel_world_exit", request)
        }
        let parts = choice.split(separator: ">", maxSplits: 1, omittingEmptySubsequences: false)
        guard let room = parts.first, !room.isEmpty, parts.count == 1 || !parts[1].isEmpty else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        request["room"] = String(room)
        if parts.count == 2 { request["reward"] = String(parts[1]) }
        return ("apply_world_exit", request)
    }

    private static let gods: Set<String> = ["ZeusUpgrade", "PoseidonUpgrade", "AthenaUpgrade", "AphroditeUpgrade", "AresUpgrade",
                                            "ArtemisUpgrade", "DionysusUpgrade", "DemeterUpgrade", "HermesUpgrade"]

    /// Per-door groups preserve the native default and exact installed lease.
    static func exitControls(_ world: Fields, rewards: [String: [Fields]]) -> (doors: Fields, targets: Fields) {
        let languages = ["en", "zh-CN"]
        let rewardRows = ["olympian", "pickup", "special"].flatMap { rewards[$0] ?? [] }
        let rank = Dictionary(uniqueKeysWithValues: rewardRows.enumerated().compactMap { index, row in (row["id"] as? String).map { ($0, index) } })
        func help(_ reward: String) -> Any? { rewardRows.first { $0["id"] as? String == reward }?["help"] }
        func text(_ key: String, _ language: String) -> String { BackendFiles.localizedText(key, language) }
        func roomName(_ room: String, _ language: String) -> String {
            if room == "current" { return text("hades.worldActions.currentRoom", language) }
            if ["combat", "miniboss", "story", "shop", "reprieve"].contains(room) {
                return text("hades.worldActions.route." + room, language)
            }
            return text("hades.worldActions.unknownRoom", language)
        }
        func rewardName(_ reward: String, _ language: String) -> String {
            let canonical = reward.hasSuffix("RunProgress") ? String(reward.dropLast("RunProgress".count)) : reward
            if let names = rewardRows.first(where: { $0["id"] as? String == canonical })?["names"] as? [String: String],
               let name = names[language] { return name }
            let key = ["Story": "hades.worldActions.route.story", "Shop": "hades.worldActions.route.shop",
                       "Boon": "hades.worldActions.boonReward"][canonical] ?? "hades.worldActions.unknownReward"
            return text(key, language)
        }
        var doors = [Fields](), targets = [Fields]()
        for (index, door) in (world["doors"] as? [Fields] ?? []).enumerated() {
            guard let token = (door["doorToken"] ?? door["id"]) as? String else { continue }
            let originalReward = door["reward"] as? String ?? ""
            let actualRoom = door["roomKind"] as? String ?? ""
            let doorNames = Dictionary(uniqueKeysWithValues: languages.map { language in
                (language, BackendFiles.localizedText("hades.worldActions.exitNumber", language, [String(index + 1)]))
            })
            let doorMetadata = Dictionary(uniqueKeysWithValues: languages.map { language in
                var metadata: [String] = []
                if !actualRoom.isEmpty { metadata.append(roomName(actualRoom, language)) }
                else if let room = door["roomName"] as? String, !room.isEmpty { metadata.append(roomName(room, language)) }
                else { metadata.append(text("hades.worldActions.unknownTarget", language)) }
                if originalReward.isEmpty { metadata.append(text("hades.worldActions.noReward", language)) }
                else if originalReward != "Empty" && !(originalReward == "Story" && actualRoom == "story")
                            && !(originalReward == "Shop" && actualRoom == "shop") {
                    metadata.append(rewardName(originalReward, language))
                }
                return (language, metadata)
            })
            var exit: Fields = ["id": token, "names": doorNames, "detailNames": doorMetadata]
            exit["help"] = help(originalReward)
            doors.append(exit)
            let rows = door["targets"] as? [Fields] ?? []
            let rooms = rows.filter { $0["kind"] as? String == "roomCategory" }
            let offeredRewards = rows.filter { $0["kind"] as? String == "reward" && $0["id"] is String }
            let shown = offeredRewards.enumerated().sorted { first, second in
                let one = rank[first.element["id"] as! String] ?? .max, two = rank[second.element["id"] as! String] ?? .max
                return one == two ? first.offset < second.offset : one < two
            }.map(\.element)
            func names(_ room: String) -> [String: String] {
                Dictionary(uniqueKeysWithValues: languages.map { ($0, roomName(room, $0)) })
            }
            /// A room type that takes a reward is a submenu of those rewards.
            func place(_ room: String, reward: String?, acceptsReward: Bool) -> Fields {
                guard reward != nil || acceptsReward else { return ["names": names(room)] }
                let own = Dictionary(uniqueKeysWithValues: languages.map { language in
                    (language, reward.map { rewardName($0, language) } ?? text("hades.worldActions.anyReward", language))
                })
                var result: Fields = ["names": own, "menu": names(room)]
                if let reward {
                    result["help"] = help(reward)
                    result["section"] = ["key": gods.contains(reward) ? "hades.worldActions.gods" : "hades.worldActions.rewards"]
                }
                return result
            }
            if let lease = door["activeLease"] as? Fields, let leaseToken = lease["leaseToken"] as? String,
               let room = lease["room"] as? String {
                let reward = lease["reward"] as? String
                let accepts = rooms.first { $0["id"] as? String == room }?["acceptsReward"] as? Bool == true
                targets.append(["id": "cancel:" + leaseToken, "group": token, "selected": true, "latched": true, "inputEnabled": false,
                                "button": ["key": "hades.worldActions.undo"]].merging(place(room, reward: reward, acceptsReward: accepts)) { own, _ in own })
                continue
            }
            var local = [Fields]()
            func append(_ room: Fields, reward: Fields? = nil, any: Bool = false) {
                let roomID = room["id"] as! String
                let rewardID = reward?["id"] as? String
                let accepts = room["acceptsReward"] as? Bool == true
                let id = rewardID.map { roomID + ">" + $0 } ?? roomID
                let enabled = room["enabled"] as? Bool != false && reward?["enabled"] as? Bool != false
                let currentRoom = roomID == "current" || roomID == actualRoom || roomID == door["roomName"] as? String
                var choice = place(roomID, reward: rewardID, acceptsReward: accepts && any)
                choice["id"] = id
                choice["group"] = token
                choice["enabled"] = enabled
                func notes(_ codes: [Any?]) -> [Fields] {
                    var seen = Set<String>()
                    return codes.compactMap { $0 as? String }.filter { seen.insert($0).inserted }.map { code in
                        let key = "hades.worldActions.unavailable." + code
                        return ["key": BackendFiles.localizedTextIfPresent(key, "en") == nil ? "hades.worldActions.unavailable.native_ineligible" : key]
                    }
                }
                if enabled {
                    let warnings = notes([rewardID != nil && currentRoom ? door["rewardWarning"] : room["warning"], reward?["warning"]])
                    if !warnings.isEmpty { choice["warnings"] = warnings }
                } else { choice["detail"] = notes([reward?["reason"] ?? room["reason"] ?? "native_ineligible"]) }
                local.append(choice)
            }
            for room in rooms {
                let id = room["id"] as! String
                let accepts = room["acceptsReward"] as? Bool == true
                if accepts {
                    if room["enabled"] as? Bool == false { append(room); continue }
                    if id != "current" { append(room, any: true) }
                    for reward in shown { append(room, reward: reward) }
                } else { append(room) }
            }
            // Another reward for the room that the exit already holds comes first.
            let open = rooms.filter { $0["enabled"] as? Bool != false }
            let usable = offeredRewards.filter { $0["enabled"] as? Bool != false }.map { $0["id"] as! String }
            var preferred: String?
            if let room = open.first(where: { room in
                let id = room["id"] as! String
                return room["acceptsReward"] as? Bool == true && (id == "current" || id == actualRoom || id == door["roomName"] as? String)
            }), let reward = usable.first(where: { $0 != originalReward }) { preferred = (room["id"] as! String) + ">" + reward }
            preferred = preferred ?? open.lazy.compactMap { room -> String? in
                let id = room["id"] as! String
                guard room["acceptsReward"] as? Bool == true else { return id }
                return usable.first.map { id + ">" + $0 } ?? (id == "current" ? nil : id)
            }.first
            for i in local.indices where local[i]["id"] as? String == preferred { local[i]["selected"] = true }
            targets += local
        }
        var doorInput: Fields = ["choices": doors]
        if let first = doors.first?["id"] { doorInput["selected"] = first }
        return (doorInput, ["choices": targets])
    }

    static func controls(_ receipt: Fields, rewards: [String: [Fields]] = [:], gainChoices: [Fields] = [], chamberObjects: [Fields] = []) -> [String: Fields] {
        let connected = receipt["connected"] as? Bool == true
        let ready = connected && receipt["heroReady"] as? Bool == true
        let features = receipt["features"] as? Fields ?? [:]
        let active = receipt["activeFeatures"] as? [String: Bool] ?? [:]
        func waits(_ id: String) -> Bool {
            connected && HadesPreferences.receiptBool((receipt["dormantFeatures"] as? Fields)?[id]) == true
        }
        var result: [String: Fields] = [:]

        for (id, value) in features where !(value is NSNull) {
            if id == "gameSpeed" {
                if let speed = value as? Fields, let desired = BackendFiles.number(speed["desired"], in: 0...10) {
                    var readback: Fields = ["kind": "setting"]
                    if receipt["connected"] as? Bool == true, !(speed["errorPresentation"] is String),
                       let coefficient = BackendFiles.number(speed["actual"], in: 0...10) {
                        readback = ["kind": "configured", "value": HadesPreferences.speedCoefficient(coefficient)]
                    }
                    result[id] = ["value": HadesPreferences.speedCoefficient(desired), "readback": readback]
                }
            } else if let lock = HadesPreferences.lockControls[id], let enabled = HadesPreferences.receiptBool(value) {
                let confirmed = ready && enabled && HadesPreferences.receiptBool((receipt["activeFeatures"] as? Fields)?[id]) == true && !waits(id)
                result[lock] = ["value": enabled, "active": confirmed, "dormant": enabled && waits(id)]
            } else if HadesPreferences.toggles.contains(id) {
                var control: Fields = ["value": value, "dormant": HadesPreferences.receiptBool(value) == true && waits(id)]
                if !connected { control["active"] = false }
                else if ownerReady(id, in: receipt) {
                    control["active"] = HadesPreferences.receiptBool((receipt["activeFeatures"] as? Fields)?[id])
                }
                result[id] = control
            } else if HadesPreferences.metricFeatures.contains(id) {
                var readback: Fields = ["kind": connected ? "configured" : "setting"]
                if ready, let applied = receipt["metricApplied"] as? Fields,
                   let coefficient = BackendFiles.number(applied[id]) {
                    readback["value"] = coefficient
                }
                result[id] = ["value": value, "readback": readback]
            } else if HadesPreferences.featureKeys.contains(id) {
                result[id] = ["value": value]
            }
        }

        for id in ["fishingChance", "chaosGateChance"] {
            // The Worker explicitly reports null for the native probability.
            // Zero is an override, not the absence of one.
            if let chance = receipt[id] { result[id] = ["value": chance, "readback": ["kind": "setting"]] }
        }

        let target = receipt["target"] as? [String: String]
        let ownsHero = ready && target?["heroId"]?.isEmpty == false
        let metricOwner = receipt["metricOwner"] as? String
        let metricTarget: [String: String]? = target.flatMap { target in
            guard ownsHero, let metricOwner, !metricOwner.isEmpty else { return nil }
            return target.merging(["metricOwner": metricOwner]) { _, value in value }
        }
        let unavailable: Fields = ["key": connected ? "hades.error.heroNotReady" : "hades.error.notConnected"]
        for id in ["health", "maxHealth", "money", "rerolls", "godGauge", "biomeTime"] {
            guard ownsHero else {
                result[id] = ["issue": unavailable]
                continue
            }
            var state: Fields = [:]
            if let metricTarget {
                state["binding"] = ["target": metricTarget]
            } else {
                state["issue"] = unavailable
            }
            if let value = receipt[id], !(value is NSNull), BackendFiles.number(value) != nil {
                state["value"] = value
            }
            if id == "health", let maximum = receipt["maxHealth"], BackendFiles.number(maximum) != nil {
                state["maximum"] = maximum
                state["ceiling"] = maximum
            } else if id == "godGauge", let maximum = receipt["maxGodGauge"], BackendFiles.number(maximum) != nil {
                state["ceiling"] = maximum
            }
            if id == "godGauge", HadesPreferences.receiptBool(receipt["metricGaugeReady"]) == false {
                state["issue"] = ["key": "hades.error.runtimeNotReady"]
            } else if id == "biomeTime", state["value"] == nil {
                state["issue"] = ["key": "hades.biomeTime.inactive"]
            }
            result[id] = state
        }
        // Only a running countdown can be frozen. A saved freeze can always be released.
        if result["biomeTimeLock"]?["value"] as? Bool == false {
            let deadline = result["biomeTime"] ?? [:]
            if let issue = deadline["issue"] {
                result["biomeTimeLock"]?["issue"] = issue
            } else if (BackendFiles.number(deadline["value"]) ?? 0) <= 0 {
                result["biomeTimeLock"]?["issue"] = ["key": "hades.biomeTime.expired"]
            }
        }

        for (id, conflict) in [("healthLock", nil), ("moneyLock", "infiniteMoney"), ("rerollsLock", "infiniteRerolls")] as [(String, String?)] {
            guard let locked = HadesPreferences.receiptBool(receipt[id + "ed"]) else { continue }
            var state: Fields = ["value": locked, "active": metricTarget != nil && locked &&
                HadesPreferences.matchesRawLock(id, locked: true, receipt: receipt)]
            if metricTarget == nil {
                state["issue"] = unavailable
            } else if !locked, let conflict, features[conflict] as? Bool == true {
                state["issue"] = ["key": "host.workbench.unavailable"]
            } else if let metricTarget {
                state["binding"] = ["target": metricTarget]
            }
            result[id] = state
        }
        if let target = receipt["boonRarityTarget"] as? String,
           let legendary = receipt["boonForceLegendary"] as? Bool,
           let duo = receipt["boonForceDuo"] as? Bool {
            result["boonRarityTarget"] = [
                "value": target, "readback": ["kind": "setting"], "choices": ["Common", "Rare", "Epic", "Heroic"].map {
                    ["id": $0, "title": ["key": "hades.rarity." + $0]] as Fields
                },
            ]
            result["forceLegendary"] = ["value": legendary, "active": ready && active["boonRarityEnabled"] == true && legendary]
            result["forceDuo"] = ["value": duo, "active": ready && active["boonRarityEnabled"] == true && duo]
            if features["boonRarityEnabled"] as? Bool != true {
                for id in ["forceLegendary", "forceDuo"] {
                    result[id]!["issue"] = ["key": "host.workbench.unavailable"]
                }
            }
        }
        let world = receipt["world"] as? Fields
        if ownsHero, let target {
            let scene = receipt["scene"] as? String ?? ""
            // An open game screen can close without a new receipt. The game checks it when the Pool is opened.
            if scene == "run", (world?["roomId"] as? String)?.isEmpty == false {
                result["openSellTraits"] = ["binding": ["target": target]]
            } else {
                result["openSellTraits"] = ["issue": ["key": ["house", "courtyard"].contains(scene)
                    ? "hades.purgingPool.requiresChamber" : "hades.purgingPool.unavailable"]]
            }
        } else {
            result["openSellTraits"] = ["issue": unavailable]
        }
        for (id, flag, reasonKey, prefix, fallback) in [
            ("generateFishing", "canFish", "fishingReason", "hades.fishing.unavailable.", "room"),
            ("generateChaosGate", "canChaos", "chaosReason", "hades.chaosGate.unavailable.", "progression"),
        ] {
            if !ownsHero { result[id] = ["issue": unavailable]; continue }
            guard let world, let room = world["roomId"] as? String, !room.isEmpty, let target else {
                result[id] = ["issue": ["key": prefix + "scene"]]; continue
            }
            if world[flag] as? Bool == true {
                result[id] = ["binding": ["target": target, "roomId": room] as Fields]
            } else {
                result[id] = ["issue": ["key": prefix + (world[reasonKey] as? String ?? fallback)]]
            }
        }
        if let world, ownsHero, let target, let roomID = world["roomId"] as? String, !roomID.isEmpty {
            let exits = exitControls(world, rewards: rewards)
            result["exitDoorChoice"] = exits.doors
            result["exitTargetChoice"] = exits.targets
            result["applyWorldExit"] = ["binding": ["target": target, "roomId": roomID] as Fields]
            let lease = world["occurrence"] as? Fields
            let current = lease?["target"] as? String
            let token = lease?["leaseToken"] as? String
            var choices: [Fields] = (world["occurrenceTargets"] as? [Fields] ?? []).map {
                ["id": $0["id"]!, "title": ["key": "hades.occurrence.target." + ($0["sourceId"] as! String)],
                 "section": ["key": ($0["kind"] as? String == "shop") ? "hades.occurrence.shop" : "hades.occurrence.characters"]]
            }
            if let current, !choices.contains(where: { $0["id"] as? String == current }),
               let sourceID = current.split(separator: ":", maxSplits: 1).last {
                choices.append(["id": current, "title": ["key": "hades.occurrence.target." + sourceID]])
            }
            var input: Fields = ["choices": choices]
            var binding: Fields = ["target": target, "roomId": roomID]
            var action: Fields = ["button": ["key": "host.control.apply"], "latched": false]
            if let current, let token {
                input["value"] = current
                input["inputEnabled"] = false
                binding["leaseToken"] = token
                action["button"] = ["key": "host.cancel"]
                action["latched"] = true
            } else if let first = choices.first?["id"] { input["selected"] = first }
            if binding["leaseToken"] == nil && choices.isEmpty {
                action["issue"] = ["key": "hades.occurrence.noTarget"]
            } else { action["binding"] = binding }
            result["occurrenceChoice"] = input
            result["applyWorldOccurrence"] = action
        } else {
            result["exitDoorChoice"] = ["choices": [Fields]()]
            result["exitTargetChoice"] = ["choices": [Fields]()]
            result["applyWorldExit"] = ["issue": unavailable]
            result["occurrenceChoice"] = ["choices": [Fields]()]
            result["applyWorldOccurrence"] = ["issue": unavailable]
        }
        if let world, ownsHero, let target, let roomID = world["roomId"] as? String, !roomID.isEmpty {
            let available = Set(world["objects"] as? [String] ?? [])
            let blocked = world["objectReasons"] as? [String: String] ?? [:]
            let choices = chamberObjects.compactMap { original -> Fields? in
                let id = original["id"] as! String
                guard available.contains(id) || blocked[id] != nil else { return nil }
                var choice = original
                if let issue = blocked[id] {
                    choice["enabled"] = false
                    choice["detail"] = [["key": issue]]
                }
                return choice
            }
            var input: Fields = ["choices": choices]
            if let first = choices.first(where: { $0["enabled"] as? Bool != false }) { input["selected"] = first["id"] }
            result["chamberObjectChoice"] = input
            if available.isEmpty { result["generateChamberObject"] = ["issue": ["key": "hades.chamberObject.empty"]] }
            else { result["generateChamberObject"] = ["binding": ["target": target, "roomId": roomID] as Fields] }
        } else {
            result["chamberObjectChoice"] = ["choices": [Fields]()]
            result["generateChamberObject"] = ["issue": unavailable]
        }
        let resourceIssue: Fields = ["key": connected ? "hades.error.resourcesNotReady" : "hades.error.notConnected"]
        let writable = permanentResources(receipt)
        let resourceOwner = (receipt["resourceOwnerToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var resourceItems: [String: Fields] = writable.mapValues { item in
            guard let resourceOwner else { return ["value": item.amount, "issue": resourceIssue] }
            return ["value": item.amount, "locked": item.lockedAt != nil,
                    "active": item.lockedAt.map { Double($0) == item.amount } == true,
                    "binding": ["expectedResourceOwner": resourceOwner]]
        }
        // A lock outlives the loaded save. Without a reading it is intent only, never an active effect.
        for id in (receipt["resourceLocks"] as? [String: Int] ?? [:]).keys where resourceItems[id] == nil {
            resourceItems[id] = ["locked": true, "active": false, "issue": resourceIssue]
        }
        // Previously observed amounts are display-only and never revive a lock.
        if writable.isEmpty, connected, !["main_menu", "loading"].contains(receipt["scene"] as? String ?? ""),
           let last = (receipt["lastRuntimeObservation"] as? Fields)?["resources"] as? [String: NSNumber] {
            for id in HadesPreferences.resources {
                if let value = last[id] { resourceItems[id] = ["value": value.doubleValue, "issue": resourceIssue] }
            }
        }
        result["permanentResources"] = ["resource": ["items": resourceItems, "missingIssue": resourceIssue] as Fields]
        result["gainResourceChoice"] = ["choices": gainChoices, "selected": "MetaPoints"]
        result["gainAmount"] = ["value": 100]
        if ownsHero, let target {
            var binding: Fields = ["target": target]
            binding["expectedResourceOwner"] = resourceOwner
            result["gainResource"] = ["binding": binding]
        } else {
            result["gainResource"] = ["issue": unavailable]
        }
        for (group, suffix) in [("olympian", "Olympian"), ("pickup", "Pickup"), ("special", "Special")] {
            let options = rewards[group] ?? []
            let input = "reward" + suffix, action = "spawn" + suffix
            var choice: Fields = ["choices": options]
            if let first = options.first?["id"] { choice["selected"] = first }
            result[input] = choice
            guard ownsHero, let target else { result[action] = ["issue": unavailable]; continue }
            if options.isEmpty { result[action] = ["issue": ["key": "hades.spawn.noItems"]]; continue }
            if let room = world?["roomId"] as? String, receipt["scene"] as? String == "run" {
                result[action] = ["binding": ["target": target, "roomId": room] as Fields]
            } else if world == nil && ["house", "courtyard"].contains(receipt["scene"] as? String ?? "") {
                result[action] = ["binding": ["target": target]]
            } else {
                result[action] = ["issue": ["key": "host.workbench.unavailable"]]
            }
        }
        return result
    }

    static func recoveryText(_ outcome: String?) -> String {
        switch outcome {
        case "unknown", "unconfirmed": return "host.backend.error.targetOutcomeUnknown"
        case "confirmed": return "hades.error.commandResultConnectionLost"
        default: return "hades.error.recoveryFailed"
        }
    }

    /// The main menu, a load with nobody there, or a playable scene with its Hero and room. Nil when none is certain.
    static func scene(_ receipt: Fields) -> Fields? {
        guard receipt["connected"] as? Bool == true, let scene = receipt["scene"] as? String else { return nil }
        let hero = (receipt["target"] as? [String: String])?["heroId"], world = receipt["world"] as? Fields
        if scene == "main_menu" { return ["phase": "menu"] }
        if scene == "loading" {
            return receipt["heroReady"] as? Bool != true && hero == nil && world == nil ? ["phase": "loading"] : nil
        }
        guard ["run", "house", "courtyard"].contains(scene), receipt["status"] as? String ?? "ready" == "ready",
              receipt["heroReady"] as? Bool == true, let hero, !hero.isEmpty else { return nil }
        var owners = ["hero": hero]
        if let room = world?["roomId"] as? String, !room.isEmpty { owners["room"] = room }
        return ["phase": "ready", "owners": owners]
    }

    /// Ordinary default-player health can be staged before the first owner;
    /// run counters/Aid and selected resources require their actual scope.
    static func addMetricGrant(_ grant: MetricPreEntry, to report: inout Fields) {
        guard var controls = report["controls"] as? [String: Fields] else { return }
        let wire = ["token": grant.token.uuidString, "phase": grant.phase.rawValue]
        switch grant.phase {
        case .awaitingOwner:
            for id in ["health", "maxHealth", "healthLock"] {
                guard let row = controls[id], let issue = row["issue"] as? Fields,
                      ["hades.error.heroNotReady", "hades.error.notConnected"].contains(issue["key"] as? String ?? ""),
                      id != "healthLock" || row["value"] as? Bool == false else { continue }
                controls[id] = ["preEntry": wire]
            }
        case .eligibleOwner:
            for id in ["health", "maxHealth", "money", "rerolls", "godGauge", "biomeTime", "healthLock", "moneyLock", "rerollsLock"] {
                guard let row = controls[id], row["issue"] == nil, row["binding"] != nil else { continue }
                controls[id]?["preEntry"] = wire
            }
        }
        report["controls"] = controls
    }

    static func report(_ receipt: Fields, rewards: [String: [Fields]], gainChoices: [Fields] = [], chamberObjects: [Fields] = []) -> Fields? {
        guard let connected = receipt["connected"] as? Bool else { return nil }
        let scene = receipt["scene"] as? String
        let status: String
        switch receipt["status"] as? String {
        case "ready":
            switch scene {
            case "house": status = "hades.status.house"
            case "courtyard": status = "hades.status.courtyard"
            case "run": status = "host.status.run"
            default: status = "host.status.operable"
            }
        case "waiting":
            switch scene {
            case "loading": status = "host.status.loading"
            case "main_menu": status = "host.status.mainMenu"
            default: status = "host.status.awaitingScene"
            }
        case "restart_required":
            status = receipt["lastRuntimeObservation"] is Fields ? "hades.status.restartRequiredLastObserved" : "host.status.restartRequired"
        case "not_running": status = "host.status.notRunning"
        case "not_installed": status = "host.status.notInstalled"
        case "incompatible": status = "hades.error.unsupportedBuild"
        case "backend_stopped": status = "host.status.backendStopped"
        default: status = connected ? "host.connected" : "host.disconnected"
        }
        let detail: Fields
        if let version = receipt["version"] as? String, !version.isEmpty {
            if let pid = receipt["pid"] as? Int {
                detail = ["key": "host.status.buildDetailWithPID", "arguments": [version, String(pid)]]
            } else {
                detail = ["key": "host.status.buildDetail", "arguments": [version]]
            }
        } else {
            detail = ["key": "host.status.awaitingDetect"]
        }
        var report: Fields = ["connected": connected, "waiting": !connected && receipt["status"] as? String == "waiting", "status": ["key": status],
                              "detail": detail, "controls": controls(receipt, rewards: rewards, gainChoices: gainChoices, chamberObjects: chamberObjects)]
        report["scene"] = Self.scene(receipt)
        report["gameVersion"] = receipt["version"] as? String
        report["runtimeRevision"] = receipt["runtimeRevision"] as? String
        var issues: [Fields] = []
        if let build = receipt["unsupportedBuild"] as? String {
            issues.append(["id": WorkbenchState.CurrentIssue.unsupportedGameID,
                           "text": ["key": "hades.error.unsupportedBuild", "arguments": [build]] as Fields])
        } else if let warnings = receipt["releaseMetadataWarnings"] as? [String], !warnings.isEmpty {
            issues.append(["id": "release-metadata", "text": ["key": "hades.status.releaseMetadataAdvisory",
                "arguments": [warnings.joined(separator: ", ")]] as Fields])
        }
        if let features = receipt["features"] as? Fields, let speed = features["gameSpeed"] as? Fields,
           let error = speed["errorPresentation"] as? String {
            issues.append(["id": "runtime.gameSpeed", "title": ["key": "host.control.gameSpeed"], "text":
                ["key": error, "arguments": speed["errorArguments"] as? [String] ?? []] as Fields])
        }
        if let recovery = receipt["recovery"] as? Fields,
           (receipt["pid"] as? NSNumber)?.intValue == nil || (recovery["pid"] as? NSNumber)?.intValue == nil ||
               (receipt["pid"] as? NSNumber)?.intValue == (recovery["pid"] as? NSNumber)?.intValue {
            issues.append(["id": "recovery", "text": ["key": recoveryText(recovery["outcome"] as? String)]])
        } else if receipt["status"] as? String == "restart_required" {
            issues.append(["id": "recovery", "text": ["key": status]])
        }
        if !issues.isEmpty { report["currentIssues"] = issues }
        return report
    }
}
