import Foundation

extension HadesColdConnect {
    /// Both direct edits and gains are Hero-scoped. In contrast, set_resource
    /// has its own permanent owner and must not enter this path.
    func heroValueAction(
        _ action: SelectedWorkerCommand, params: HadesPreferences.Fields, requestID: String,
        preferences: VersionedDocumentStore, deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        dispatch: (String, String, HadesPreferences.Fields) throws -> Receipt
    ) throws -> Observation {
        guard ready, let before = observed, isCurrent(deadline: deadline, current: current) else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        guard before.hasValidLocks else {
            throw WorkerFailure("debugger_protocol", "hades.error.connectionReplyInvalid")
        }
        guard let target = params["target"] as? HadesPreferences.Fields,
              let hero = target["heroId"] as? String, !hero.isEmpty else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        guard hero.utf8.elementsEqual(before.heroID.utf8) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleTarget")
        }
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        guard WorkerRouter.validID(requestID) != nil else { throw invalid }
        var values: HadesPreferences.Fields = ["target": ["heroId": hero], "requestId": requestID]
        if action == .setValue {
            guard before.metricTargetMatches(target) else {
                throw WorkerFailure("stale_target", "hades.error.staleTarget")
            }
            values["target"] = target
        }
        var saveOwner: String?
        func send(_ validate: (Observation) -> Bool) throws -> Observation {
            try perform(action.rawValue, requestID: requestID, deadline: deadline, current: current,
                        validate: { row in
                            row.hasValidLocks && (action != .setValue || row.metricTargetMatches(target)) &&
                            (saveOwner == nil || row.resourceOwnerMatches(saveOwner)) && validate(row)
                        },
                        dispatch: { try dispatch($0, action.rawValue, values) })
        }

        switch action {
        case .gainResource:
            guard let resource = params["resource"] as? String,
                  resource == "Money" || HadesPreferences.resources.contains(resource),
                  let amount = try? HadesPreferences.number(params["amount"], 1...1_000_000, integral: true)
            else { throw invalid }
            if resource != "Money" {
                guard before.hasLoadedResources else {
                    throw WorkerFailure("runtime_not_ready", "hades.error.resourcesNotReady")
                }
                let supplied = params["expectedResourceOwner"] as? String
                guard before.resourceOwnerMatches(supplied) else {
                    throw WorkerFailure("stale_target", "hades.error.staleTarget")
                }
                saveOwner = supplied
                values["expectedResourceOwner"] = supplied
            }
            values["resource"] = resource
            values["amount"] = Int(amount)
            let result = try send { row in
                let fields = row.fields
                let limit = Double.greatestFiniteMagnitude
                guard (try? HadesPreferences.number(fields["gained"], -limit...limit)) != nil else { return false }
                if resource == "Money" {
                    guard let locked = fields["moneyLocked"] as? Bool, let money = Self.observedCount(fields["money"])
                    else { return false }
                    return !locked || Self.observedCount(fields["moneyLock"]) == money
                }
                guard fields["resourcesReady"] as? Bool == true,
                      let locks = try? HadesPreferences.resourceLocks(fields["resourceLocks"]),
                      let counts = fields["resources"] as? HadesPreferences.Fields,
                      let count = Self.observedCount(counts[resource]) else { return false }
                return locks[resource].map { Double($0) == count } ?? true
            }
            // A game rule or a lock can consume the action without increasing
            // the balance. Do not infer success from the requested amount.
            if (result.fields["gained"] as! NSNumber).doubleValue <= 0 {
                let locks = result.fields["resourceLocks"] as? HadesPreferences.Fields
                let locked = resource == "Money" ? result.fields["moneyLocked"] as? Bool == true : locks?[resource] != nil
                throw WorkerFailure("gain_unchanged", locked ? "hades.error.gainLocked" : "hades.error.gainBlocked")
            }
            return result
        case .setValue:
            guard let field = params["field"] as? String,
                  ["health", "maxHealth", "money", "rerolls", "godGauge", "biomeTime"].contains(field) else { throw invalid }
            let vital = field == "health" || field == "maxHealth"
            guard let value = try? HadesPreferences.number(params["value"], (vital ? 1 : 0)...(field == "biomeTime" ? 999_999 : 1_000_000_000),
                                                           integral: true)
            else { throw invalid }
            if field == "biomeTime" {
                // An expired countdown keeps counting below zero and can be refilled.
                guard BackendFiles.number(before.fields[field]) != nil else {
                    throw WorkerFailure("runtime_not_ready", "hades.biomeTime.inactive")
                }
                let features = before.fields["features"] as? HadesPreferences.Fields
                guard value > 0 || HadesPreferences.receiptBool(features?[HadesPreferences.deadlineLock]) == false else {
                    throw WorkerFailure("invalid_value", "hades.error.biomeTimeFrozenZero")
                }
            }
            values["field"] = field
            values["value"] = Int(value)
            let lock = vital ? "healthLock" : field + "Lock"
            if field == "godGauge" || field == "biomeTime" {
                let result = try send { Self.observedCount($0.fields[field]) != nil }
                return try Self.confirmAdjustedValue(result, field: field, requested: value)
            }
            let previous = try HadesPreferences.load(from: preferences)
            let locked = !(previous[lock] is NSNull)
            guard before.fields[lock + "ed"] as? Bool == locked else {
                throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
            }
            var next = previous
            let result = try send { row in
                let fields = row.fields
                guard fields[lock + "ed"] as? Bool == locked, let count = Self.observedCount(fields[field]),
                      (!locked && field == "maxHealth") || count == value else { return false }
                if vital {
                    guard let health = Self.observedCount(fields["health"]),
                          let max = Self.observedCount(fields["maxHealth"]), health >= 1, max >= health else { return false }
                    if locked {
                        guard let pair = fields[lock] as? HadesPreferences.Fields,
                              Self.observedCount(pair["current"]) == health, Self.observedCount(pair["max"]) == max
                        else { return false }
                    }
                } else if locked && Self.observedCount(fields[lock]) != count { return false }
                guard locked else { return true }
                next[lock] = fields[lock]
                return (try? HadesPreferences.normalize(next, HadesPreferences.versions.upperBound)) != nil
            }
            if locked {
                do { try HadesPreferences.save(next, to: preferences) }
                catch {
                    // Only a confirmed edit reaches this branch. Restore the
                    // preceding durable locks once, never repeat the edit.
                    _ = try restoreLocks(previous, deadline: deadline, current: current,
                                         validate: { $0.metricTargetMatches(target) }) { id, params in
                        var scoped = params
                        scoped["target"] = target
                        return try dispatch(id, "configure_locks", scoped)
                    }
                    throw error
                }
            }
            return try Self.confirmAdjustedValue(result, field: field, requested: value)
        default: throw invalid
        }
    }

    /// Native Aid rules and unlocked maximum-health calculation can return a
    /// different authoritative value. The completed receipt remains usable;
    /// only the requested value is not confirmed.
    private static func confirmAdjustedValue(_ result: Observation, field: String, requested: Double) throws -> Observation {
        try requireValueReadback(actual: observedCount(result.fields[field])!, requested: requested)
        return result
    }

    static func requireValueReadback(actual: Double, requested: Double) throws {
        guard actual == requested else {
            throw WorkerFailure("value_adjusted", "hades.error.valueAdjusted",
                                arguments: [String(Int(requested)), Int(exactly: actual).map { String($0) } ?? String(actual)])
        }
    }

    private static func observedCount(_ raw: Any?) -> Double? {
        try? HadesPreferences.number(raw, 0...Double.greatestFiniteMagnitude)
    }
}
