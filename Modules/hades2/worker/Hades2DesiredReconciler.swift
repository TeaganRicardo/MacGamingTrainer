import CoreFoundation
import Foundation

/// Exact port of `desired_reconciliation.py` and `vital_state.py`.
/// Computes diff actions, filters by resident owner capabilities, executes one
/// batch, and confirms post-batch readback including native vital clamps.
enum Hades2DesiredReconciler {
    typealias Object = [String: Any]

    struct Action {
        let command: String
        let params: Object
        let mismatch: String
        let requiresRequestID: Bool
    }

    struct Outcome {
        let confirmed: Bool
        let mismatches: [String]
        let normalizedVitalLocks: [String: Object]
    }

    private static let vitalOrder = ["health", "mana", "armor", "primedMana"]
    private static let vitalCapability: [String: String] = [
        "health": "setHealth",
        "mana": "setMana",
        "armor": "setArmor",
        "primedMana": "setPrimedMana",
    ]

    static func number(_ value: Any?) -> Double? {
        BackendFiles.number(value)
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    static func numberEqual(_ left: Any?, _ right: Any?) -> Bool {
        guard let a = number(left), let b = number(right) else { return false }
        return abs(a - b) <= 1e-6
    }

    static func normalizeVitalLocks(_ raw: Any?) -> [String: Object] {
        guard let input = raw as? Object else { return [:] }
        var result: [String: Object] = [:]
        for vital in vitalOrder {
            guard let row = input[vital] as? Object, let current = number(row["current"]) else { continue }
            let minimum = vital == "health" ? 1.0 : 0.0
            guard current >= minimum && current <= Double(Hades2CommandValidation.maxAmount) else { continue }
            if (vital == "armor" || vital == "primedMana") {
                result[vital] = ["current": row["current"]!]
            } else {
                guard let maximum = number(row["max"]),
                      maximum >= minimum && maximum <= Double(Hades2CommandValidation.maxAmount) else { continue }
                let clamped = min(current, maximum)
                result[vital] = ["current": clamped == current ? row["current"]! : clamped, "max": row["max"]!]
            }
        }
        return result
    }

    static func observedVitalValues(_ vital: String, in observed: Object) -> Object? {
        guard vitalOrder.contains(vital), let current = observed[vital] else { return nil }
        var row: Object = ["current": current]
        if vital != "armor" && vital != "primedMana" {
            let maxKey = "max" + vital.prefix(1).uppercased() + vital.dropFirst()
            guard let maxVal = observed[maxKey] else { return nil }
            row["max"] = maxVal
        }
        guard let normalized = normalizeVitalLocks([vital: row])[vital],
              objectsEqual(normalized, row) else { return nil }
        return normalized
    }

    static func observedVitalLock(_ vital: String, in observed: Object) -> Object? {
        guard bool(observed[vital + "Locked"]) == true else { return nil }
        return observedVitalValues(vital, in: observed)
    }

    static func confirmedReplayVitalLock(_ vital: String, wanted: Object, in observed: Object) -> Object? {
        guard let actual = observedVitalLock(vital, in: observed),
              var expectedCurrent = number(wanted["current"]),
              let actualCurrent = number(actual["current"])
        else { return nil }
        if vital != "armor" && vital != "primedMana" {
            guard let expectedMax = number(wanted["max"]),
                  let actualMax = number(actual["max"]),
                  abs(actualMax - expectedMax) <= 1e-6
            else { return nil }
            expectedCurrent = min(expectedCurrent, expectedMax)
        }
        if vital == "mana", let available = number(observed["availableMana"]) {
            expectedCurrent = min(expectedCurrent, max(0, available))
        }
        return abs(actualCurrent - expectedCurrent) <= 1e-6 ? actual : nil
    }

    private static func capability(_ observed: Object, _ name: String) -> Bool {
        guard let capabilities = observed["capabilities"] as? Object else { return false }
        return bool(capabilities[name]) == true
    }

    private static func rowsByID(_ value: Any?) -> [String: Object] {
        guard let rows = value as? [Any] else { return [:] }
        var map: [String: Object] = [:]
        for item in rows {
            if let row = item as? Object, let id = row["id"] as? String {
                map[id] = row
            }
        }
        return map
    }

    private static func boonRarityEqual(_ observed: Any?, _ desired: Object) -> Bool {
        guard let obs = observed as? Object else { return false }
        return (obs["target"] as? String) == (desired["target"] as? String)
            && numberEqual(obs["multiplier"], desired["multiplier"])
            && bool(obs["forceLegendary"]) == bool(desired["forceLegendary"])
            && bool(obs["forceDuo"]) == bool(desired["forceDuo"])
    }

    static func objectsEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
        if lhs == nil && rhs == nil { return true }
        if lhs is NSNull && rhs is NSNull { return true }
        if let a = bool(lhs), let b = bool(rhs) { return a == b }
        if bool(lhs) != nil || bool(rhs) != nil { return false }
        if let a = number(lhs), let b = number(rhs) { return abs(a - b) <= 1e-6 }
        if let a = lhs as? String, let b = rhs as? String { return a == b }
        if let a = lhs as? Object, let b = rhs as? Object {
            guard a.count == b.count else { return false }
            for (k, v) in a {
                guard let bv = b[k], objectsEqual(v, bv) else { return false }
            }
            return true
        }
        if let a = lhs as? [Any], let b = rhs as? [Any] {
            guard a.count == b.count else { return false }
            for (av, bv) in zip(a, b) {
                guard objectsEqual(av, bv) else { return false }
            }
            return true
        }
        return false
    }

    private static func ownerAvailable(_ action: Action, in observed: Object) -> Bool {
        switch action.command {
        case "stage_desired_locks", "set_feature", "set_boon_rarity",
             "set_gathering_probabilities", "set_chaos_gate_probability", "lock_biome_time":
            return capability(observed, "setFeature")
        case "set_stat":
            let available = observed["statAvailable"] as? Object ?? [:]
            guard let stat = action.params["stat"] as? String else { return false }
            return capability(observed, "setStats") && bool(available[stat]) == true
        case "set_vital", "lock_vital":
            guard let vital = action.params["vital"] as? String, let cap = vitalCapability[vital] else { return false }
            return capability(observed, cap)
        case "set_resource", "lock_resource":
            return capability(observed, "setResource")
        case "set_rerolls", "lock_rerolls":
            return capability(observed, "setRerolls")
        case "set_element", "lock_element":
            return capability(observed, "setElements")
        default:
            return false
        }
    }

    private static func stageMissingOwnerLocks(desired: Object, observed: Object) -> Action? {
        let statLocks = desired["statLocks"] as? Object ?? [:]
        let vitalLocks = desired["vitalLocks"] as? Object ?? [:]
        let resourceLocks = desired["resourceLocks"] as? Object ?? [:]
        let elementLocks = desired["elementLocks"] as? Object ?? [:]
        let rerollsLock = desired["rerollsLock"] ?? NSNull()
        let snapshot: Object = [
            "statLocks": statLocks,
            "vitalLocks": vitalLocks,
            "resourceLocks": resourceLocks,
            "elementLocks": elementLocks,
            "rerollsLock": rerollsLock,
        ]
        let existing = observed["residentDesiredLocks"] as? Object ?? [:]
        let heldStats = Set(statLocks.keys).union((existing["statLocks"] as? Object ?? [:]).keys)
        let heldVitals = Set(vitalLocks.keys).union((existing["vitalLocks"] as? Object ?? [:]).keys)
        let heldResources = !resourceLocks.isEmpty || !(existing["resourceLocks"] as? Object ?? [:]).isEmpty
        let heldElements = !elementLocks.isEmpty || !(existing["elementLocks"] as? Object ?? [:]).isEmpty
        let heldRerolls = !(rerollsLock is NSNull) || (existing["rerollsLock"] != nil && !(existing["rerollsLock"] is NSNull))
        let statsAvail = observed["statAvailable"] as? Object ?? [:]

        var missing = heldStats.contains { !(capability(observed, "setStats") && bool(statsAvail[$0]) == true) }
        missing = missing || heldVitals.contains { vital in
            guard let cap = vitalCapability[vital] else { return false }
            return !capability(observed, cap)
        }
        missing = missing || (heldResources && !capability(observed, "setResource"))
        missing = missing || (heldElements && !capability(observed, "setElements"))
        missing = missing || (heldRerolls && !capability(observed, "setRerolls"))
        guard missing, !objectsEqual(existing, snapshot) else { return nil }
        return Action(command: "stage_desired_locks", params: snapshot, mismatch: "residentDesiredLocks", requiresRequestID: false)
    }

    // Apply the configured factor and its gate together, including on
    // reconnect. An unlocked non-neutral target must not flash into effect.
    static func featureParams(_ key: String, desired: Object) -> Object {
        if key == "damageMultiplier" || key == "damageMultiplierLocked" {
            return ["feature": "damageMultiplier", "value": desired["damageMultiplier"] ?? 1.0,
                    "locked": bool(desired["damageMultiplierLocked"]) ?? (number(desired["damageMultiplier"]) != 1)]
        }
        return ["feature": key, "value": desired[key] ?? NSNull()]
    }

    static func diff(desired: Object, observed: Object, forceFull: Bool) -> [Action] {
        var actions: [Action] = []
        if let staged = stageMissingOwnerLocks(desired: desired, observed: observed) {
            actions.append(staged)
        }
        var lockReleases: [Action] = []
        var lockUpdates: [Action] = []
        let desiredFeatures = observed["desiredFeatures"] as? Object ?? [:]

        for key in Hades2Preferences.toggles {
            let wanted = bool(desired[key]) ?? false
            if forceFull || bool(desiredFeatures[key]) != wanted {
                actions.append(Action(command: "set_feature", params: ["feature": key, "value": wanted],
                                      mismatch: "feature:\(key)", requiresRequestID: false))
            }
        }
        for key in ["damageMultiplier", "moneyMultiplier", "resourceMultiplier"] {
            let wanted = desired[key]
            let gateChanged = key == "damageMultiplier"
                && bool(desired["damageMultiplierLocked"]) != bool(observed["damageMultiplierLocked"])
            if forceFull || gateChanged || !numberEqual(observed[key], wanted) {
                actions.append(Action(command: "set_feature", params: featureParams(key, desired: desired),
                                      mismatch: "feature:\(key)", requiresRequestID: false))
            }
        }
        let wantedRarity = desired["boonRarity"] as? Object ?? [:]
        if forceFull || !boonRarityEqual(observed["boonRarity"], wantedRarity) {
            actions.append(Action(command: "set_boon_rarity", params: wantedRarity,
                                  mismatch: "boonRarity", requiresRequestID: false))
        }
        let wantedGathering = desired["gatheringProbabilities"] as? Object ?? [:]
        let observedGathering = observed["gatheringProbabilities"] as? Object ?? [:]
        if forceFull || !objectsEqual(observedGathering, wantedGathering) {
            actions.append(Action(command: "set_gathering_probabilities", params: ["probabilities": wantedGathering],
                                  mismatch: "gatheringProbabilities", requiresRequestID: false))
        }
        let wantedChaos = desired["chaosGateProbability"] ?? NSNull()
        let observedChaos = observed["chaosGateProbability"] ?? NSNull()
        let chaosMatches = (wantedChaos is NSNull) ? (observedChaos is NSNull) : numberEqual(observedChaos, wantedChaos)
        if forceFull || !chaosMatches {
            actions.append(Action(command: "set_chaos_gate_probability", params: ["probability": wantedChaos],
                                  mismatch: "chaosGateProbability", requiresRequestID: false))
        }

        let observedStats = observed["stats"] as? Object ?? [:]
        let wantedStats = desired["statLocks"] as? Object ?? [:]
        let lockedStats = Set(observedStats.compactMap { key, val -> String? in
            guard let row = val as? Object, bool(row["locked"]) == true else { return nil }
            return key
        })
        for stat in lockedStats.subtracting(wantedStats.keys).sorted() {
            lockReleases.append(Action(command: "set_stat", params: ["stat": stat, "locked": false],
                                       mismatch: "stat:\(stat)", requiresRequestID: false))
        }
        for stat in wantedStats.keys.sorted() {
            let value = wantedStats[stat]!
            let row = observedStats[stat] as? Object
            let matches = row != nil && bool(row?["locked"]) == true && numberEqual(row?["target"], value)
            if forceFull || !matches {
                lockUpdates.append(Action(command: "set_stat", params: ["stat": stat, "locked": true, "value": value],
                                          mismatch: "stat:\(stat)", requiresRequestID: false))
            }
        }

        let wantedVitals = desired["vitalLocks"] as? Object ?? [:]
        for vital in vitalOrder {
            if bool(observed[vital + "Locked"]) == true && wantedVitals[vital] == nil {
                lockReleases.append(Action(command: "lock_vital", params: ["vital": vital, "locked": false],
                                           mismatch: "vital:\(vital)", requiresRequestID: false))
            }
        }
        for vital in vitalOrder {
            guard let row = wantedVitals[vital] as? Object else { continue }
            for field in ["max", "current"] {
                if field == "max" && (vital == "armor" || vital == "primedMana") { continue }
                guard let value = row[field] else { continue }
                let stateKey = field == "current" ? vital : ("max" + vital.prefix(1).uppercased() + vital.dropFirst())
                if forceFull || !numberEqual(observed[stateKey], value) {
                    lockUpdates.append(Action(command: "set_vital", params: ["vital": vital, "field": field, "value": value],
                                              mismatch: "vital:\(vital)", requiresRequestID: false))
                }
            }
            if forceFull || bool(observed[vital + "Locked"]) != true {
                lockUpdates.append(Action(command: "lock_vital", params: ["vital": vital, "locked": true],
                                          mismatch: "vital:\(vital)", requiresRequestID: false))
            }
        }

        let resourceRows = rowsByID(observed["resources"])
        let wantedResources = desired["resourceLocks"] as? Object ?? [:]
        var lockedResources = Set(resourceRows.compactMap { id, row in bool(row["locked"]) == true ? id : nil })
        if bool(observed["moneyLocked"]) == true { lockedResources.insert("Money") }
        for resource in lockedResources.subtracting(wantedResources.keys).sorted() {
            lockReleases.append(Action(command: "lock_resource", params: ["resource": resource, "locked": false],
                                       mismatch: "resource:\(resource)", requiresRequestID: true))
        }
        for resource in wantedResources.keys.sorted() {
            guard let amount = BackendFiles.integer(wantedResources[resource]) else { continue }
            let observedAmount = resource == "Money" ? observed["money"] : resourceRows[resource]?["count"]
            let observedLocked = resource == "Money"
                ? (bool(observed["moneyLocked"]) == true)
                : (bool(resourceRows[resource]?["locked"]) == true)
            if forceFull || !numberEqual(observedAmount, amount) {
                lockUpdates.append(Action(command: "set_resource", params: ["resource": resource, "amount": amount],
                                          mismatch: "resource:\(resource)", requiresRequestID: true))
            }
            if forceFull || !observedLocked {
                lockUpdates.append(Action(command: "lock_resource", params: ["resource": resource, "locked": true],
                                          mismatch: "resource:\(resource)", requiresRequestID: true))
            }
        }

        let wantedFrozen = bool(desired["biomeTimerFrozen"]) == true
        let observedFrozen = bool(observed["biomeTimeLocked"]) ?? false
        if observedFrozen != wantedFrozen {
            let action = Action(command: "lock_biome_time", params: ["locked": wantedFrozen],
                                mismatch: "biomeTimer", requiresRequestID: false)
            if wantedFrozen { lockUpdates.append(action) } else { lockReleases.append(action) }
        }

        let wantedRerolls = BackendFiles.integer(desired["rerollsLock"])
        let observedRerollsLocked = bool(observed["rerollsLocked"]) == true
        if let wantedRerolls {
            if forceFull || !numberEqual(observed["rerolls"], wantedRerolls) {
                lockUpdates.append(Action(command: "set_rerolls", params: ["amount": wantedRerolls],
                                          mismatch: "rerolls", requiresRequestID: true))
            }
            if forceFull || !observedRerollsLocked {
                lockUpdates.append(Action(command: "lock_rerolls", params: ["locked": true],
                                          mismatch: "rerolls", requiresRequestID: true))
            }
        } else if observedRerollsLocked {
            lockReleases.append(Action(command: "lock_rerolls", params: ["locked": false],
                                       mismatch: "rerolls", requiresRequestID: true))
        }

        let elementRows = rowsByID(observed["elements"])
        let wantedElements = desired["elementLocks"] as? Object ?? [:]
        let lockedElements = Set(elementRows.compactMap { id, row in bool(row["locked"]) == true ? id : nil })
        for element in lockedElements.subtracting(wantedElements.keys).sorted() {
            lockReleases.append(Action(command: "lock_element", params: ["element": element, "locked": false],
                                       mismatch: "element:\(element)", requiresRequestID: false))
        }
        for element in wantedElements.keys.sorted() {
            guard let amount = BackendFiles.integer(wantedElements[element]) else { continue }
            let row = elementRows[element] ?? [:]
            if forceFull || !numberEqual(row["count"], amount) {
                lockUpdates.append(Action(command: "set_element", params: ["element": element, "amount": amount],
                                          mismatch: "element:\(element)", requiresRequestID: false))
            }
            if forceFull || bool(row["locked"]) != true {
                lockUpdates.append(Action(command: "lock_element", params: ["element": element, "locked": true],
                                          mismatch: "element:\(element)", requiresRequestID: false))
            }
        }

        actions.append(contentsOf: lockReleases)
        actions.append(contentsOf: lockUpdates)
        return actions
    }

    static func executableCalls(desired: Object, observed: Object, forceFull: Bool) -> [(command: String, params: Object)] {
        diff(desired: desired, observed: observed, forceFull: forceFull)
            .filter { ownerAvailable($0, in: observed) }
            .map { action in
                var params = action.params
                if action.requiresRequestID {
                    params["requestId"] = "replay-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
                }
                return (action.command, params)
            }
    }

    static func evaluate(desired: Object, after: Object, executedBatch: Bool) -> Outcome {
        var effectiveDesired = desired
        var normalizedVitals: [String: Object] = [:]
        if executedBatch, let wantedVitals = desired["vitalLocks"] as? Object {
            for (vital, rawWanted) in wantedVitals {
                guard let wanted = rawWanted as? Object,
                      let actual = confirmedReplayVitalLock(vital, wanted: wanted, in: after),
                      !objectsEqual(actual, wanted) else { continue }
                normalizedVitals[vital] = actual
            }
            if !normalizedVitals.isEmpty {
                var merged = wantedVitals
                for (k, v) in normalizedVitals { merged[k] = v }
                effectiveDesired["vitalLocks"] = merged
            }
        }
        let remaining = diff(desired: effectiveDesired, observed: after, forceFull: false)
        var seen: Set<String> = []
        var mismatches: [String] = []
        for action in remaining where seen.insert(action.mismatch).inserted {
            mismatches.append(action.mismatch)
        }
        return Outcome(confirmed: mismatches.isEmpty, mismatches: mismatches, normalizedVitalLocks: normalizedVitals)
    }
}
