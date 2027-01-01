import CoreFoundation
import Foundation

/// Connected durable-preference overlay, first-attach adoption, and confirmed
/// lock capture mirroring `adapter.py` (`#1503`).
extension Hades2Profiles {
    func overlay(
        onto base: Fields,
        presence: Hades2Presence? = nil,
        observing owner: ProcessLifetime? = nil,
        timeWarpSpeed: Double? = nil,
        timeWarpError: Fields? = nil,
        preferenceApplyError: String? = nil
    ) -> Fields {
        var state = base
        let desired = values.filter { Hades2Preferences.toggles.contains($0.key) }
        state["desiredFeatures"] = desired
        for (key, value) in desired { state[key] = value }
        for key in Hades2Preferences.multipliers.keys { state[key] = values[key] }
        state["boonRarity"] = values["boonRarity"]
        state["gatheringProbabilities"] = values["gatheringProbabilities"]
        state["chaosGateProbability"] = values["chaosGateProbability"]
        state["desiredLocks"] = [
            "damageMultiplier": values["damageMultiplierLocked"]!,
            "stats": values["statLocks"]!,
            "vitals": values["vitalLocks"]!,
            "resources": values["resourceLocks"]!,
            "elements": values["elementLocks"]!,
            "rerolls": values["rerollsLock"]!,
            "biomeTime": values["biomeTimerFrozen"]!,
        ] as Fields

        var active = state["activeFeatures"] as? Fields ?? [:]
        // Capture native coefficients before the desired preferences replace
        // the displayed number. A disabled gate is only a saved setting.
        var metricApplied: Fields = [:]
        if Hades2DesiredReconciler.bool(base["connected"]) == true,
           Hades2DesiredReconciler.bool(base["hasCurrentRuntimeObservations"]) != false,
           base["status"] as? String == "ready" {
            for (id, gate) in [("damageMultiplier", "damageMultiplier"), ("moneyMultiplier", "moneyMultiplierEnabled"),
                               ("resourceMultiplier", "resourceMultiplierEnabled")] {
                if Hades2DesiredReconciler.bool(active[gate]) == true,
                   let actual = Hades2DesiredReconciler.number(base[id]) {
                    metricApplied[id] = actual
                }
            }
        }
        state["metricApplied"] = metricApplied
        // The overlay above publishes the saved target. Only the original
        // resident receipt can confirm that this exact factor is mounted.
        active["damageMultiplier"] = Hades2DesiredReconciler.bool(active["damageMultiplier"]) == true
            && Hades2DesiredReconciler.bool(values["damageMultiplierLocked"]) == true
            && Hades2DesiredReconciler.bool(base["damageMultiplierLocked"]) == true
            && Hades2DesiredReconciler.numberEqual(base["damageMultiplier"], values["damageMultiplier"])
        active["gameSpeed"] = timeWarpSpeed.map { abs($0 - 1.0) > 1e-6 } ?? false
        state["activeFeatures"] = active

        var support = state["featureSupport"] as? Fields ?? [:]
        support["gameSpeed"] = true
        state["featureSupport"] = support

        var errors = state["featureErrors"] as? Fields ?? [:]
        errors.removeValue(forKey: "gameSpeed")
        state["featureErrors"] = errors

        var presentations: Fields = [:]
        for (feature, rawMessage) in errors {
            if let message = rawMessage as? String, !message.isEmpty {
                presentations[feature] = Hades2RuntimeErrorPresentation.featureErrorPresentation(message)
            }
        }
        if let timeWarpError { presentations["gameSpeed"] = timeWarpError }
        state["featureErrorPresentations"] = presentations

        if var diagnostics = state["runtimeDiagnostics"] as? Fields {
            diagnostics["gameSpeedMethod"] = "processTimeWarp"
            diagnostics["gameSpeedAppliedValue"] = timeWarpSpeed as Any? ?? NSNull()
            state["runtimeDiagnostics"] = diagnostics
        }

        if let preferenceApplyError {
            state["preferenceApplyError"] = preferenceApplyError
        }

        // Preserve scan-level installation metadata (version, warnings, steamBuild)
        if state["version"] == nil { state["version"] = scan.version }
        if state["steamBuild"] == nil, let build = scan.fields["steamBuild"] { state["steamBuild"] = build }
        if let scanWarnings = scan.fields["warnings"] as? [String], !scanWarnings.isEmpty {
            let existing = state["warnings"] as? [String] ?? []
            var merged: [String] = []
            var seen: Set<String> = []
            for item in scanWarnings + existing where seen.insert(item).inserted { merged.append(item) }
            state["warnings"] = merged
            var args = scan.fields["warningArguments"] as? [String: [String]] ?? [:]
            if let existingArgs = state["warningArguments"] as? [String: [String]] {
                for (k, v) in existingArgs { args[k] = v }
            }
            state["warningArguments"] = args
        }

        if let presence {
            if let pending = presence.recovery(observing: owner) {
                state["recovery"] = pending
                if pending["outcome"] as? String != "unconfirmed" { state["status"] = "restart_required" }
            } else {
                state["recovery"] = NSNull()
            }
        }
        return state
    }

    func adoptFromRuntime(_ decoded: Fields) throws {
        guard !initialized, !isWriteBlocked else { return }
        var adopted = values
        let desired = decoded["desiredFeatures"] as? Fields ?? [:]
        for key in Hades2Preferences.toggles {
            if let b = Hades2DesiredReconciler.bool(desired[key]) { adopted[key] = b }
        }
        for key in Hades2Preferences.multipliers.keys where key != "gameSpeed" {
            if let n = Hades2DesiredReconciler.number(decoded[key]) { adopted[key] = n }
        }
        adopted["damageMultiplierLocked"] = Hades2DesiredReconciler.bool(decoded["damageMultiplierLocked"])
            ?? (Hades2DesiredReconciler.number(adopted["damageMultiplier"]) != 1)
        if let rarity = decoded["boonRarity"] as? Fields {
            adopted["boonRarity"] = Hades2Preferences.sanitize(["boonRarity": rarity])["boonRarity"]
        }
        if let gathering = decoded["gatheringProbabilities"] as? Fields {
            adopted["gatheringProbabilities"] = Hades2Preferences.sanitize(
                ["gatheringProbabilities": gathering]
            )["gatheringProbabilities"]
        }
        if let chaos = decoded["chaosGateProbability"] {
            adopted["chaosGateProbability"] = Hades2Preferences.sanitize(
                ["chaosGateProbability": chaos]
            )["chaosGateProbability"]
        }

        var statLocks: Fields = [:]
        for (key, rawRow) in decoded["stats"] as? Fields ?? [:] {
            if let row = rawRow as? Fields,
               Hades2DesiredReconciler.bool(row["locked"]) == true,
               let target = row["target"],
               Hades2DesiredReconciler.number(target) != nil {
                statLocks[key] = target
            }
        }
        adopted["statLocks"] = statLocks

        let residentLocks = decoded["residentDesiredLocks"] as? Fields ?? [:]
        if let residentVitals = residentLocks["vitalLocks"] as? Fields {
            adopted["vitalLocks"] = Hades2DesiredReconciler.normalizeVitalLocks(residentVitals)
        } else {
            var vitals: Fields = [:]
            for vital in ["health", "mana", "armor", "primedMana"] {
                if let row = Hades2DesiredReconciler.observedVitalLock(vital, in: decoded) { vitals[vital] = row }
            }
            adopted["vitalLocks"] = Hades2DesiredReconciler.normalizeVitalLocks(vitals)
        }

        var resourceLocks: Fields = [:]
        for item in decoded["resources"] as? [Any] ?? [] {
            if let row = item as? Fields,
               Hades2DesiredReconciler.bool(row["locked"]) == true,
               let id = row["id"] as? String,
               let count = BackendFiles.integer(row["count"]) {
                resourceLocks[id] = count
            }
        }
        if let residentResources = residentLocks["resourceLocks"] as? Fields {
            if let money = residentResources["Money"] {
                resourceLocks["Money"] = money
            } else {
                resourceLocks.removeValue(forKey: "Money")
            }
        } else if Hades2DesiredReconciler.bool(decoded["moneyLocked"]) == true {
            resourceLocks["Money"] = BackendFiles.integer(decoded["money"]) ?? 0
        }
        adopted["resourceLocks"] = resourceLocks

        if let residentRerolls = residentLocks["rerollsLock"] {
            adopted["rerollsLock"] = residentRerolls
        } else if Hades2DesiredReconciler.bool(decoded["rerollsLocked"]) == true {
            adopted["rerollsLock"] = decoded["rerolls"] ?? NSNull()
        } else {
            adopted["rerollsLock"] = NSNull()
        }
        adopted["biomeTimerFrozen"] = Hades2DesiredReconciler.bool(decoded["biomeTimeLocked"]) == true

        var elementLocks: Fields = [:]
        for item in decoded["elements"] as? [Any] ?? [] {
            if let row = item as? Fields,
               Hades2DesiredReconciler.bool(row["locked"]) == true,
               let id = row["id"] as? String,
               let count = BackendFiles.integer(row["count"]) {
                elementLocks[id] = count
            }
        }
        adopted["elementLocks"] = elementLocks

        values = Hades2Preferences.sanitize(adopted)
        initialized = true
        runtimeDirty = false
        try saveCurrent()
    }

    /// Commands whose confirmed receipt can also change durable preferences.
    /// Only these reach `captureCommandPreferences`; a receipt alone does not
    /// complete one, so a lost worker's retained receipt never settles it.
    static let capturedCommands: Set<String> = [
        "set_stat", "set_vital", "lock_vital", "set_resource", "lock_resource", "lock_biome_time",
        "set_rerolls", "lock_rerolls", "set_element", "lock_element",
    ]

    /// Captures durable lock updates owned by one confirmed runtime mutation.
    /// Returns true if `values` changed and must be persisted.
    func captureCommandPreferences(command: String, params: Fields, decoded: Fields) -> Bool {
        guard Self.capturedCommands.contains(command) else { return false }
        switch command {
        case "set_stat":
            guard let stat = params["stat"] as? String else { return false }
            var locks = values["statLocks"] as? Fields ?? [:]
            let hasLocked = params["locked"] != nil
            let locked = Hades2DesiredReconciler.bool(params["locked"])
            if !hasLocked || (locked == true && params["value"] == nil) {
                let residentLocks = decoded["residentDesiredLocks"] as? Fields ?? [:]
                let observed = residentLocks["statLocks"] as? Fields ?? [:]
                guard let target = observed[stat], Hades2DesiredReconciler.number(target) != nil else { return false }
                locks[stat] = target
            } else if locked == true {
                guard let target = params["value"], Hades2DesiredReconciler.number(target) != nil else { return false }
                locks[stat] = target
            } else if locked == false {
                locks.removeValue(forKey: stat)
            } else {
                return false
            }
            values["statLocks"] = locks
            return true

        case "set_vital", "lock_vital":
            guard let vital = params["vital"] as? String, Hades2CommandValidation.vitals.contains(vital) else { return false }
            var locks = values["vitalLocks"] as? Fields ?? [:]
            if command == "set_vital" && locks[vital] == nil { return false }
            if command == "lock_vital" {
                guard let locked = Hades2DesiredReconciler.bool(params["locked"]) else { return false }
                if !locked {
                    locks.removeValue(forKey: vital)
                    values["vitalLocks"] = locks
                    return true
                }
            }
            var row = Hades2DesiredReconciler.observedVitalLock(vital, in: decoded)
            if row == nil, command == "set_vital", Hades2DesiredReconciler.bool(decoded[vital + "Locked"]) == false,
               let actual = Hades2DesiredReconciler.observedVitalValues(vital, in: decoded),
               let field = params["field"] as? String, let edited = actual[field],
               var pending = locks[vital] as? Fields {
                pending[field] = edited
                row = Hades2DesiredReconciler.normalizeVitalLocks([vital: pending])[vital]
            }
            guard let finalRow = row else { return false }
            locks[vital] = finalRow
            values["vitalLocks"] = locks
            return true

        case "set_resource":
            guard let resource = params["resource"] as? String,
                  let amount = BackendFiles.integer(params["amount"]) else { return false }
            var locks = values["resourceLocks"] as? Fields ?? [:]
            guard locks[resource] != nil else { return false }
            locks[resource] = amount
            values["resourceLocks"] = locks
            return true

        case "lock_resource":
            guard let resource = params["resource"] as? String, !resource.isEmpty,
                  let locked = Hades2DesiredReconciler.bool(params["locked"]) else { return false }
            var locks = values["resourceLocks"] as? Fields ?? [:]
            if !locked {
                locks.removeValue(forKey: resource)
            } else if resource == "Money" {
                guard let amount = BackendFiles.integer(decoded["money"]) else { return false }
                locks[resource] = amount
            } else {
                let row = (decoded["resources"] as? [Any] ?? [])
                    .compactMap { $0 as? Fields }
                    .first { $0["id"] as? String == resource }
                guard let count = BackendFiles.integer(row?["count"]) else { return false }
                locks[resource] = count
            }
            values["resourceLocks"] = locks
            return true

        case "lock_biome_time":
            guard let locked = Hades2DesiredReconciler.bool(params["locked"]),
                  Hades2DesiredReconciler.bool(decoded["biomeTimeLocked"]) == locked else { return false }
            values["biomeTimerFrozen"] = locked
            return true

        case "set_rerolls":
            guard !(values["rerollsLock"] is NSNull), values["rerollsLock"] != nil,
                  let amount = BackendFiles.integer(params["amount"]) else { return false }
            values["rerollsLock"] = amount
            return true

        case "lock_rerolls":
            guard let locked = Hades2DesiredReconciler.bool(params["locked"]) else { return false }
            if !locked {
                values["rerollsLock"] = NSNull()
            } else {
                guard let amount = BackendFiles.integer(decoded["rerolls"]) else { return false }
                values["rerollsLock"] = amount
            }
            return true

        case "set_element":
            guard let element = params["element"] as? String,
                  let amount = BackendFiles.integer(params["amount"]) else { return false }
            var locks = values["elementLocks"] as? Fields ?? [:]
            guard locks[element] != nil else { return false }
            locks[element] = amount
            values["elementLocks"] = locks
            return true

        case "lock_element":
            guard let element = params["element"] as? String, !element.isEmpty,
                  let locked = Hades2DesiredReconciler.bool(params["locked"]) else { return false }
            var locks = values["elementLocks"] as? Fields ?? [:]
            if !locked {
                locks.removeValue(forKey: element)
            } else {
                let row = (decoded["elements"] as? [Any] ?? [])
                    .compactMap { $0 as? Fields }
                    .first { $0["id"] as? String == element }
                guard let count = BackendFiles.integer(row?["count"]) else { return false }
                locks[element] = count
            }
            values["elementLocks"] = locks
            return true

        default:
            return false
        }
    }

    func updateNormalizedVitalLocks(_ normalized: [String: Fields]) throws {
        guard !normalized.isEmpty else { return }
        var locks = values["vitalLocks"] as? Fields ?? [:]
        for (vital, row) in normalized { locks[vital] = row }
        values["vitalLocks"] = locks
        try saveCurrent()
    }
}
