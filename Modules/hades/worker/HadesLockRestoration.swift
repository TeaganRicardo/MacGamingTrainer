import CoreFoundation
import Foundation

extension HadesColdConnect {
    /// Reconcile once after a verified configure, not on every status poll.
    /// The caller supplies the durable document, never a one-shot action.
    func restoreLocks(
        _ preferences: HadesPreferences.Fields, deadline: ContinuousClock.Instant,
        current: () -> ProcessLifetime?, validate: (Observation) -> Bool = { _ in true },
        dispatch: (String, HadesPreferences.Fields) throws -> Receipt
    ) throws -> Observation {
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        guard let desired = try? LockSettings(preferences) else { throw invalid }
        guard let before = observed, ready, isCurrent(deadline: deadline, current: current) else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        guard let existing = try? LockSettings(observed: before.fields) else {
            throw WorkerFailure("debugger_protocol", "hades.error.connectionReplyInvalid")
        }
        let includeResources = !existing.resources.isEmpty || !desired.resources.isEmpty
        guard !includeResources || before.fields["resourcesReady"] as? Bool == true else {
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        }
        // A stale configure must not pair a fixed value with an infinite toggle.
        let features = before.fields["features"] as? HadesPreferences.Fields
        for (value, toggle) in [(desired.money, "moneyNoDecrease"), (desired.rerolls, "rerollsNoDecrease")]
            where value != nil {
            guard let enabled = features?[toggle] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID(),
                  !enabled.boolValue else { throw invalid }
        }
        if desired.matchesReadback(before.fields) { return before }
        var params: HadesPreferences.Fields = ["health": preferences["healthLock"]!, "money": preferences["moneyLock"]!,
                                              "rerolls": preferences["rerollsLock"]!]
        if includeResources { params["resourceLocks"] = desired.resources }
        return try perform("configure_locks", deadline: deadline, current: current, validate: {
            desired.matchesReadback($0.fields) && validate($0) &&
                (!includeResources || $0.fields["resourcesReady"] as? Bool == true)
        }, dispatch: { try dispatch($0, params) })
    }
}

extension HadesColdConnect.Observation {
    var hasValidLocks: Bool { (try? LockSettings(observed: fields)) != nil }
}

/// Missing flags are not a clear. Require a complete, valid snapshot before
/// deciding that a lock is absent or acknowledging a new observation.
private struct LockSettings: Equatable {
    let health: [String: Double]?
    let money: Int?
    let rerolls: Int?
    let resources: [String: Int]

    init(_ settings: HadesPreferences.Fields) throws {
        let values = try HadesPreferences.normalize(settings, HadesPreferences.versions.upperBound)
        if let pair = values["healthLock"] as? HadesPreferences.Fields {
            health = try pair.mapValues { try HadesPreferences.number($0, 1...Double.greatestFiniteMagnitude) }
        } else { health = nil }
        money = values["moneyLock"] as? Int
        rerolls = values["rerollsLock"] as? Int
        resources = values["resourceLocks"] as! [String: Int]
    }

    /// Lock configuration is exact, not an adjustable gameplay suggestion.
    /// The receipt must report both the requested lock targets and their
    /// actual values, including the loaded-save material balances.
    func matchesReadback(_ fields: HadesPreferences.Fields) -> Bool {
        guard let observed = try? LockSettings(observed: fields), observed == self else { return false }
        // A ready Hero can legitimately lack a native reading (for example,
        // rerolls before their owner initializes). Exact armed intent survives,
        // but the projection will not mark it active without that reading.
        func observedValue(_ key: String, matches target: Double) -> Bool {
            guard let raw = fields[key], !(raw is NSNull) else { return true }
            return BackendFiles.number(raw) == target
        }
        if let health {
            guard observedValue("health", matches: health["current"]!),
                  observedValue("maxHealth", matches: health["max"]!) else { return false }
        } else if !HadesPreferences.matchesRawLock("healthLock", locked: false, receipt: fields) { return false }
        if let money {
            guard observedValue("money", matches: Double(money)) else { return false }
        } else if !HadesPreferences.matchesRawLock("moneyLock", locked: false, receipt: fields) { return false }
        if let rerolls {
            guard observedValue("rerolls", matches: Double(rerolls)) else { return false }
        } else if !HadesPreferences.matchesRawLock("rerollsLock", locked: false, receipt: fields) { return false }
        let balances = fields["resources"] as? HadesPreferences.Fields
        return resources.allSatisfy { key, expected in
            BackendFiles.number(balances?[key]) == Double(expected)
        }
    }

    init(observed fields: HadesPreferences.Fields) throws {
        var settings = HadesPreferences.defaults
        for key in ["healthLock", "moneyLock", "rerollsLock"] {
            guard let enabled = fields[key + "ed"] as? Bool else { throw BackendStorageError.malformed }
            if enabled {
                guard let value = fields[key], !(value is NSNull) else { throw BackendStorageError.malformed }
                settings[key] = value
            }
        }
        let features = fields["features"] as? HadesPreferences.Fields
        for (key, toggle) in [("moneyLock", "moneyNoDecrease"), ("rerollsLock", "rerollsNoDecrease")]
            where !(settings[key] is NSNull) {
            guard let flag = features?[toggle] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                  !flag.boolValue else { throw BackendStorageError.malformed }
        }
        settings["resourceLocks"] = fields["resourceLocks"]
        try self.init(settings)
    }
}
