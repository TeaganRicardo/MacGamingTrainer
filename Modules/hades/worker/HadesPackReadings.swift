import Foundation

/// The numeric and preference controls use the same receipt as the built-in page.
/// A detached receipt can confirm intent, but its placeholder zeroes are not Hero readings.
enum HadesPackReadings {
    typealias Fields = [String: Any]

    struct PermanentResource: Equatable {
        let amount: Double
        let lockedAt: Int?
    }

    /// The save can be writable in the House before a Hero exists. A zero balance
    /// or zero-valued lock is not an absent resource; a retired save contributes none.
    static func permanentResources(_ receipt: Fields) -> [String: PermanentResource] {
        guard receipt["connected"] as? Bool == true, receipt["resourcesReady"] as? Bool == true,
              let balances = receipt["resources"] as? [String: NSNumber] else { return [:] }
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
        case "apply_world_exit", "cancel_world_exit", "apply_world_occurrence", "cancel_world_occurrence":
            return "deferred"
        case "spawn_reward", "generate_fishing", "generate_chaos_gate", "generate_chamber_object", "open_sell_traits":
            return "completed"
        case "disable_all":
            guard connected else { return "deferred" }
            guard let settings = receipt["features"] as? Fields,
                  let active = receipt["activeFeatures"] as? [String: Bool],
                  HadesPreferences.toggles.allSatisfy({ settings[$0] as? Bool == false && active[$0] != true }) else {
                return "unconfirmed"
            }
            return "disabled"
        case "set_feature":
            guard let feature = params["feature"] as? String, let features = receipt["features"] as? Fields else { return nil }
            if feature == "gameSpeed" {
                guard let speed = features[feature] as? Fields,
                      !(speed["errorPresentation"] is String),
                      let desired = BackendFiles.number(speed["desired"], in: 0...10),
                      desired == BackendFiles.number(params["value"], in: 0...10) else { return "unconfirmed" }
                return !connected || BackendFiles.number(speed["actual"], in: 0...10) == desired ? "completed" : "unconfirmed"
            }
            guard HadesPreferences.toggles.contains(feature) else { return nil }
            guard let expected = params["value"] as? Bool, features[feature] as? Bool == expected else { return "unconfirmed" }
            let active = (receipt["activeFeatures"] as? [String: Bool])?[feature]
            let dormant = (receipt["dormantFeatures"] as? [String: Bool])?[feature] == true
            if !ownerReady(feature, in: receipt) || dormant { return "deferred" }
            guard active == expected else { return "unconfirmed" }
            return expected ? "enabled" : "disabled"
        default:
            return nil
        }
    }

    static func controls(_ receipt: Fields, rewards: [String: [Fields]] = [:], gainChoices: [Fields] = [], chamberObjects: [Fields] = []) -> [String: Fields] {
        let connected = receipt["connected"] as? Bool == true
        let ready = connected && receipt["heroReady"] as? Bool == true
        let features = receipt["features"] as? Fields ?? [:]
        let active = receipt["activeFeatures"] as? [String: Bool] ?? [:]
        var result: [String: Fields] = [:]

        for (id, value) in features where !(value is NSNull) {
            if id == "gameSpeed" {
                if let speed = value as? Fields, let desired = speed["desired"] {
                    result[id] = ["value": desired, "readback": ["kind": "setting"]]
                }
            } else if HadesPreferences.toggles.contains(id) {
                result[id] = ["value": value, "active": ownerReady(id, in: receipt) && active[id] == true]
            } else if HadesPreferences.featureKeys.contains(id) {
                result[id] = ["value": value]
            }
        }

        let target = receipt["target"] as? [String: String]
        let ownsHero = ready && target?["heroId"]?.isEmpty == false
        let unavailable: Fields = ["key": connected ? "hades.error.heroNotReady" : "hades.error.notConnected"]
        for id in ["health", "maxHealth", "money", "rerolls", "godGauge"] {
            guard ownsHero, let value = receipt[id], !(value is NSNull), let target else {
                result[id] = ["issue": unavailable]
                continue
            }
            var state: Fields = ["value": value, "binding": ["target": target]]
            if id == "health", let maximum = receipt["maxHealth"], !(maximum is NSNull) {
                state["maximum"] = maximum
            }
            result[id] = state
        }

        for (id, conflict) in [("healthLock", nil), ("moneyLock", "infiniteMoney"), ("rerollsLock", "infiniteRerolls")] as [(String, String?)] {
            guard let locked = receipt[id + "ed"] as? Bool else { continue }
            var state: Fields = ["value": locked, "active": ownsHero && locked]
            if !ownsHero {
                state["issue"] = unavailable
            } else if !locked, let conflict, features[conflict] as? Bool == true {
                state["issue"] = ["key": "host.workbench.unavailable"]
            } else if let target {
                state["binding"] = ["target": target]
            }
            result[id] = state
        }
        if let target = receipt["boonRarityTarget"] as? String,
           let legendary = receipt["boonForceLegendary"] as? Bool,
           let duo = receipt["boonForceDuo"] as? Bool {
            result["boonRarityTarget"] = [
                "value": target, "choices": ["Common", "Rare", "Epic", "Heroic"].map {
                    ["id": $0, "title": ["key": "hades.rarity." + $0]] as Fields
                }, "binding": ["forceLegendary": legendary, "forceDuo": duo],
            ]
            result["forceLegendary"] = ["value": legendary, "active": ready && active["boonRarityEnabled"] == true && legendary,
                "binding": ["target": target, "forceDuo": duo] as Fields]
            result["forceDuo"] = ["value": duo, "active": ready && active["boonRarityEnabled"] == true && duo,
                "binding": ["target": target, "forceLegendary": legendary] as Fields]
        }
        if ownsHero, let target {
            result["openSellTraits"] = receipt["canOpenSellTraits"] as? Bool == true
                ? ["binding": ["target": target]]
                : ["issue": ["key": ["house", "courtyard"].contains(receipt["scene"] as? String ?? "")
                    ? "hades.purgingPool.requiresChamber" : "hades.purgingPool.unavailable"]]
        } else {
            result["openSellTraits"] = ["issue": unavailable]
        }
        let world = receipt["world"] as? Fields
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
        result["gainResourceChoice"] = ["choices": gainChoices, "selected": "MetaPoints"]
        result["gainAmount"] = ["value": 100]
        if ownsHero, let target {
            result["gainResource"] = ["binding": ["target": target]]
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
        case "restart_required": status = "host.status.restartRequired"
        case "not_running": status = "host.status.notRunning"
        case "not_installed": status = "host.status.notInstalled"
        case "incompatible": status = "host.status.incompatible"
        default: status = connected ? "host.connected" : "host.disconnected"
        }
        return ["connected": connected, "status": ["key": status], "controls": controls(receipt, rewards: rewards, gainChoices: gainChoices, chamberObjects: chamberObjects)]
    }
}
