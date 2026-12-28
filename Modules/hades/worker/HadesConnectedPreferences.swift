import Foundation

extension HadesPreferences {
    /// Only the feature portion is accepted by configure. Locks, rarity,
    /// occurrence choices and native speed have different owners.
    static func residentFeatures(_ settings: Fields) -> Fields {
        var features = settings.filter { featureKeys.contains($0.key) }
        for (legacy, current) in aliases { features[legacy] = features.removeValue(forKey: current) }
        return features
    }


}

extension HadesColdConnect {
    /// Resident phase only. The caller owns profile storage, shortcut delivery
    /// and native speed. Connect has already sent its initial configure once.
    func applyResidentPreferences(
        _ action: SelectedWorkerCommand, desired: HadesPreferences.Fields,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        dispatch: (String, String, HadesPreferences.Fields) throws -> Receipt
    ) throws -> Observation {
        func send(_ method: String, _ params: HadesPreferences.Fields) throws -> Observation {
            try perform(method, scope: action == .disableAll ? .session : .hero,
                        deadline: deadline, current: current, validate: { row in
                            guard row.hasResidentPreferences else { return false }
                            if method == "configure" {
                                return row.matchesMetricConfiguration(desired)
                            }
                            return true
                        },
                        dispatch: { try dispatch($0, method, params) })
        }

        if action == .disableAll {
            let result = try send(action.rawValue, [:])
            guard HadesPreferences.residentEffectsCleared(result.fields) else {
                // The command finished and its authenticated observation is
                // still usable. Do not claim release or poison the lease.
                throw WorkerFailure("effects_unconfirmed", "host.backend.error.effectsUnconfirmed")
            }
            return result
        }
        guard action == .connect || action == .loadProfile,
              let values = try? HadesPreferences.normalize(desired, HadesPreferences.versions.upperBound)
        else { throw WorkerFailure("invalid_value", "hades.error.invalidValue") }
        if action == .loadProfile {
            _ = try send("configure", ["features": HadesPreferences.residentFeatures(values)])
        }
        guard let configured = observed, ready else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        guard configured.hasResidentPreferences, configured.matchesMetricConfiguration(values) else {
            throw WorkerFailure("debugger_protocol", "hades.error.connectionReplyInvalid")
        }
        var state = try restoreLocks(values, deadline: deadline, current: current,
                                     validate: { $0.hasResidentPreferences }) { id, params in
            try dispatch(id, "configure_locks", params)
        }
        if state.fields["boonRarityTarget"] as? String != values["boonRarityTarget"] as? String ||
            state.fields["boonForceLegendary"] as? Bool != values["boonForceLegendary"] as? Bool ||
            state.fields["boonForceDuo"] as? Bool != values["boonForceDuo"] as? Bool {
            state = try send(SelectedWorkerCommand.setBoonRarity.rawValue, [
                "target": values["boonRarityTarget"]!, "forceLegendary": values["boonForceLegendary"]!,
                "forceDuo": values["boonForceDuo"]!,
            ])
        }
        for (key, command) in [("fishingChance", SelectedWorkerCommand.setFishingChance),
                               ("chaosGateChance", .setChaosGateChance)] {
            // Zero is an explicit override. Null clears an observed override.
            if !(values[key] is NSNull) || state.fields[key] is NSNumber {
                state = try send(command.rawValue, ["chance": values[key]!])
            }
        }
        return state
    }
}

extension HadesColdConnect.Observation {
    /// A coefficient and its gate are one configuration. A correctly typed
    /// but contradictory resident receipt cannot acknowledge the requested
    /// configuration, nor can a missing active flag prove release.
    func matchesMetricConfiguration(_ expected: HadesPreferences.Fields, names: Set<String> = HadesPreferences.metricFeatures) -> Bool {
        guard let values = fields["features"] as? HadesPreferences.Fields,
              let active = fields["activeFeatures"] as? HadesPreferences.Fields else { return false }
        return names.allSatisfy { name in
            let gate = HadesPreferences.metricGate(name)
            guard let target = BackendFiles.number(expected[name]),
                  BackendFiles.number(values[name]) == target,
                  let enabled = expected[gate] as? Bool,
                  HadesPreferences.receiptBool(values[gate]) == enabled,
                  let running = HadesPreferences.receiptBool(active[gate]) else { return false }
            return enabled || !running
        }
    }

    /// Never substitute intended values for missing readback. Validation uses
    /// the same canonical types as persistence, not equality to the request.
    var hasResidentPreferences: Bool {
        guard let raw = fields["features"] as? HadesPreferences.Fields else { return false }
        var values = HadesPreferences.defaults.filter { !HadesPreferences.featureKeys.contains($0.key) }
        for (name, value) in raw {
            let key = HadesPreferences.aliases[name] ?? name
            guard HadesPreferences.featureKeys.contains(key), values[key] == nil else { return false }
            values[key] = value
        }
        for key in ["boonRarityTarget", "boonForceLegendary", "boonForceDuo", "resourceLocks"] {
            values[key] = fields[key]
        }
        for key in ["healthLock", "moneyLock", "rerollsLock"] {
            guard let enabled = fields[key + "ed"] as? Bool else { return false }
            if enabled {
                guard let value = fields[key], !(value is NSNull) else { return false }
                values[key] = value
            }
        }
        return (try? HadesPreferences.normalize(values, HadesPreferences.versions.upperBound)) != nil
    }
}
