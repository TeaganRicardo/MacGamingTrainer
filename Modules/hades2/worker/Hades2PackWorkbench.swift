import CoreFoundation
import Foundation

/// A complete declared workbench projects the same confirmed resident and
/// durable preference evidence as the embedded page, never another store.
enum Hades2PackWorkbench {
    typealias Control = WorkbenchState.Control
    typealias Text = WorkbenchState.Text
    static func declared(in manifest: [String: Any]) -> Bool {
        let key = manifest["packSchemaVersion"] == nil ? "hostCapabilities" : "capabilities"
        return (manifest[key] as? [String: Any])?["workbench"] is String
    }
    static let generationBoundCommands: Set<String> = ["set_vital", "lock_vital", "set_resource", "lock_resource",
        "set_rerolls", "lock_rerolls", "set_counter", "lock_biome_time", "set_stat", "set_element", "lock_element", "open_sell_traits"]
    static func statLockParameters(_ params: [String: Any]) -> [String: Any] {
        guard let raw = params["locked"] as? NSNumber, CFGetTypeID(raw) == CFBooleanGetTypeID(),
              params["value"] == nil, params["preserveValue"] == nil else { return params }
        var result = params; result["preserveValue"] = !raw.boolValue; return result
    }
    static func rarityParameters(_ params: [String: Any], current: [String: Any]) throws -> [String: Any] {
        guard let field = params["workbenchField"] as? String, ["target", "forceLegendary", "forceDuo"].contains(field),
              let value = params["value"], var next = current["boonRarity"] as? [String: Any] else {
            throw WorkerFailure("invalid_request", "hades2.error.invalidRarityTarget")
        }
        if field != "target", (current["boonRarityEnabled"] as? NSNumber) !== kCFBooleanTrue {
            throw WorkerFailure("stale_action", "host.workbench.unavailable")
        }
        next[field] = value; return next
    }
    static func matchesGeneration(_ expected: String?, _ current: String?) -> Bool {
        guard let expected, let current else { return false }
        return current.utf8.elementsEqual(expected.utf8)
    }
    static func object(_ value: BackendValue?) -> BackendFields {
        if case .object(let fields) = value { return fields }; return [:]
    }
    static func string(_ value: BackendValue?) -> String? {
        if case .string(let text) = value { return text }; return nil
    }
    static func number(_ value: BackendValue?) -> BackendValue? {
        switch value { case .integer, .unsigned, .real, .decimal: return value; default: return nil }
    }
    static func rows(_ value: BackendValue?) -> [BackendFields] {
        if case .array(let values) = value { return values.map(object) }; return []
    }
    static func project(_ state: BackendFields, materials: WorkbenchState.ResourceObservation? = nil) -> WorkbenchState? {
        guard case .bool(let connected) = state["connected"] else { return nil }
        let live = connected && state["hasCurrentRuntimeObservations"] != .bool(false)
        let generation = live ? string(state["catalogGeneration"]) : nil
        let binding: BackendFields? = generation.map { ["expectedGeneration": .string($0)] }
        let canMutate = generation != nil && state["status"] != .string("restart_required")
        let desired = object(state["desiredFeatures"]), active = object(state["activeFeatures"]), support = object(state["featureSupport"])
        let capabilities = object(state["capabilities"]), locks = object(state["desiredLocks"])
        let unavailable = Text("host.workbench.unavailable")
        var controls: [String: Control] = [:]
        if let materials { controls["materials"] = .init(resource: materials) }
        let maintenanceIssue: Text? = connected || number(state["pid"]) != nil ? .init("hades2.manage.signatureExplanation") : nil
        for id in ["prepareSigning", "restoreSigning"] { controls[id] = .init(issue: maintenanceIssue) }
        for id in ["invincibility", "infiniteHealth", "infiniteMana", "infiniteMoney", "infiniteRerolls", "forceEnableRerolls",
                   "instantCastCooldown", "hexAlwaysReady", "infiniteAmmo", "autoMiniGames", "moneyMultiplierEnabled", "resourceMultiplierEnabled", "boonRarityEnabled"] {
            controls[id] = .init(value: desired[id], active: live && active[id] == .bool(true),
                issue: support[id] == .bool(false) ? .init("hades2.workbench.unsupported") : (desired[id] == nil ? unavailable : nil))
        }
        for id in ["damageMultiplier", "moneyMultiplier", "resourceMultiplier", "gameSpeed"] {
            let issue: Text? = id == "gameSpeed" && connected && support[id] != .bool(true)
                ? (support[id] == .bool(false) ? .init("hades2.workbench.unsupported") : unavailable) : nil
            let readback: WorkbenchState.Readback? = id == "gameSpeed" ? (live ? .init(kind: .configured,
                value: number(object(state["runtimeDiagnostics"])["gameSpeedAppliedValue"])) : .init(kind: .setting)) : nil
            controls[id] = .init(value: number(state[id]), issue: issue, readback: readback)
        }
        let vitalLocks = object(locks["vitals"])
        for (id, capability, maximum) in [("health", "setHealth", "maxHealth"), ("mana", "setMana", "maxMana"),
                                          ("armor", "setArmor", nil)] as [(String, String, String?)] {
            let value = live ? number(state[id]) : nil, max = live ? maximum.flatMap { number(state[$0]) } : nil
            let editable = canMutate && capabilities[capability] == .bool(true)
            controls[id] = .init(value: value, issue: editable && value != nil ? nil : unavailable, binding: binding, maximum: max)
            if let maximum { controls[maximum] = .init(value: max, issue: editable && max != nil ? nil : unavailable, binding: binding) }
            let target = object(vitalLocks[id]), locked = !target.isEmpty
            let effective = live && state[id + "Locked"] == .bool(true) && (!locked || (value != nil && target["current"]?.number == value?.number && target["max"]?.number == max?.number))
            controls[id + "Lock"] = .init(value: .bool(locked), active: effective, issue: editable ? nil : unavailable, binding: binding)
        }
        for (id, capability, target) in [("money", "setResource", object(locks["resources"])["Money"]), ("rerolls", "setRerolls", locks["rerolls"])] {
            let value = live ? number(state[id]) : nil, editable = canMutate && capabilities[capability] == .bool(true)
            controls[id] = .init(value: value, issue: editable && value != nil ? nil : unavailable, binding: binding)
            let locked = target != nil && target != .null
            let effective = live && state[id + "Locked"] == .bool(true) && (!locked || (value != nil && target?.number == value?.number))
            let conflict = desired[id == "money" ? "infiniteMoney" : "infiniteRerolls"] == .bool(true)
            controls[id + "Lock"] = .init(value: .bool(locked), active: effective, issue: editable && (locked || !conflict) ? nil : unavailable, binding: binding)
        }
        for (id, capability) in [("spellCharge", "setSpellCharge"), ("biomeTime", "setBiomeTime")] {
            let value = live ? number(state[id]) : nil
            let detail: Text? = id == "spellCharge" && live ? number(state["spellChargeCost"])?.number.map {
                .init("hades2.metric.cost", arguments: [String(format: "%.0f", $0)])
            } : nil
            controls[id] = .init(value: value, issue: canMutate && capabilities[capability] == .bool(true) && value != nil ? nil : unavailable, binding: binding, detail: detail)
        }
        let biomeLocked = locks["biomeTime"] == .bool(true)
        controls["biomeTimeLock"] = .init(value: .bool(biomeLocked), active: live && state["biomeTimeLocked"] == .bool(true),
            issue: canMutate && (biomeLocked || capabilities["setBiomeTime"] == .bool(true) && (controls["biomeTime"]?.value?.number ?? 0) > 0) ? nil : unavailable, binding: binding)
        let statLocks = object(locks["stats"]), stats = object(state["stats"]), statSupport = object(state["statSupport"]), statAvailable = object(state["statAvailable"])
        let relativeStats: Set<String> = ["moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed", "castRadius"]
        let addedStats: Set<String> = ["castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost", "enemyProjectileSpeed"]
        for id in ["grasp", "dodge", "crit", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed", "manaRegen",
                   "enemyDamage", "enemyHealth", "castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost", "enemyProjectileSpeed"] {
            let row = object(stats[id]), current = live ? number(row["value"]) : nil, actual = live ? number(row["observedPercent"]) : nil
            let target = live ? number(row["target"]) : nil, relative = relativeStats.contains(id)
            let editableValue = current.map { relative ? target ?? $0 : $0 }
            let supported = relative || addedStats.contains(id) ? statSupport[id] == .bool(true) && statAvailable[id] == .bool(true)
                : statSupport[id] != .bool(false) && statAvailable[id] != .bool(false)
            let canClear = canMutate && capabilities["setStats"] == .bool(true) && supported, editable = canClear && (!relative || actual != nil)
            let desired = number(statLocks[id]), effective = live && row["locked"] == .bool(true) && (desired == nil || (target?.number == desired?.number && (!relative || actual != nil)))
            controls[id] = .init(value: editableValue, issue: editable && editableValue != nil ? nil : unavailable, binding: binding,
                readback: relative ? .init(kind: .configured, value: actual) : nil)
            controls[id + "Lock"] = .init(value: .bool(desired != nil), active: effective, issue: editable && (row["locked"] == .bool(true) || current != nil) ? nil : unavailable, binding: binding)
            if relative { controls[id + "Clear"] = .init(issue: canClear ? nil : unavailable, binding: binding) }
        }
        let elementLocks = object(locks["elements"]), elements = rows(state["elements"])
        for id in ["Fire", "Water", "Earth", "Air", "Aether"] {
            let row = elements.first { $0["id"] == .string(id) } ?? [:]
            let value = live ? number(row["count"]) : nil, editable = canMutate && capabilities["setElements"] == .bool(true) && value != nil
            controls["element" + id] = .init(value: value, issue: editable ? nil : unavailable, binding: binding)
            let target = elementLocks[id], locked = target != nil && target != .null
            let effective = live && row["locked"] == .bool(true) && (!locked || (value != nil && target?.number == value?.number))
            controls["element" + id + "Lock"] = .init(value: .bool(locked), active: effective, issue: editable ? nil : unavailable, binding: binding)
        }
        let garden = canMutate && capabilities["matureGarden"] == .bool(true) ? string(state["gardenScopeToken"]) : nil
        controls["matureGarden"] = .init(issue: garden == nil ? .init("hades2.garden.unavailable") : nil,
            binding: garden.map { ["scopeToken": .string($0)] })
        controls.merge(Hades2PackScenes.project(state, ready: canMutate && state["status"] == .string("ready"))) { _, value in value }
        let rarity = object(state["boonRarity"]), raritySupported = support["boonRarityEnabled"] != .bool(false), rarityEnabled = desired["boonRarityEnabled"] == .bool(true)
        controls["boonMinimumRarity"] = .init(value: rarity["target"], issue: raritySupported && rarity["target"] != nil ? nil : unavailable,
            choices: ["Common", "Rare", "Epic", "Heroic"].map { .init(id: $0, title: .init("hades2.rarity." + $0)) })
        for key in ["forceLegendary", "forceDuo"] {
            controls["boon" + key.prefix(1).uppercased() + key.dropFirst()] = .init(value: rarity[key], active: live && active["boonRarityEnabled"] == .bool(true) && rarity[key] == .bool(true),
                issue: raritySupported && rarityEnabled && rarity[key] != nil ? nil : unavailable)
        }
        let status: String?
        switch string(state["status"]) {
        case "ready": status = state["scene"] == .string("crossroads") ? "hades2.status.crossroads" : state["scene"] == .string("run") ? "host.status.run" : "host.status.operable"
        case "waiting": status = state["scene"] == .string("loading") ? "host.status.loading" : state["scene"] == .string("main_menu") ? "host.status.mainMenu" : "host.status.awaitingScene"
        case "not_running": status = "host.status.notRunning"
        case "not_installed": status = "host.status.notInstalled"
        case "incompatible": status = "host.status.incompatible"
        case "restart_required": status = "host.status.restartRequired"
        case "backend_stopped": status = "host.status.backendStopped"
        default: status = nil
        }
        let version = string(state["version"]) ?? ""
        let detail: Text = version.isEmpty ? .init("host.status.awaitingDetect") : number(state["pid"])?.number.flatMap(Int.init(exactly:)).map {
            .init("host.status.versionDetailWithPID", arguments: [version, String($0)]) } ?? .init("host.status.versionDetail", arguments: [version])
        return .init(connected: connected, status: status.map { .init($0) }, detail: detail, controls: controls)
    }
    private static let reportKeys: Set<String> = ["connected", "status", "scene", "version", "pid", "hasCurrentRuntimeObservations", "catalogGeneration",
        "desiredFeatures", "activeFeatures", "featureSupport", "capabilities", "desiredLocks", "boonRarity", "damageMultiplier", "moneyMultiplier", "resourceMultiplier", "gameSpeed", "runtimeDiagnostics",
        "health", "maxHealth", "healthLocked", "mana", "maxMana", "manaLocked", "armor", "armorLocked", "money", "moneyLocked", "rerolls", "rerollsLocked", "spellCharge", "spellChargeCost", "biomeTime", "biomeTimeLocked",
        "gardenScopeToken", "stats", "statAvailable", "statSupport", "elements", "gatheringProbabilities", "gatheringTargets", "chaosGateProbability", "chaosGateTarget", "facilityChoices", "facilityOptions", "facilityReason",
        "worldActions", "occurrenceTargets", "rewards", "boons", "nativeRarityOrder", "catalogIssue", "currentRunTraits", "resources", "profiles", "shortcuts", "loadedProfile", "operation", "lastAction", "featureErrors", "featureErrorPresentations", "dormantFeatures", "preferenceApplyError"]
    static func inputFields(_ raw: [String: Any]) throws -> BackendFields {
        if raw["connected"] == nil { return try raw.mapValues(BackendValue.init) }
        return try raw.filter { reportKeys.contains($0.key) }.mapValues(BackendValue.init)
    }
    struct Response: WorkerResponse {
        let reply: WorkerReply
        let materials: WorkbenchState.ResourceObservation
        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            let output = try Hades2PackWorkbench.fields(Hades2PackWorkbench.inputFields(reply.payload), materials: materials)
            return try TypedWorkerReply(body: output, target: .init(evidence: reply.target)).encode(id: id, identity: identity)
        }
    }
    static func fields(_ input: BackendFields, materials: WorkbenchState.ResourceObservation? = nil) throws -> BackendFields {
        guard let state = project(input, materials: materials) else { return input }
        var output = input.filter { ["profiles", "shortcuts", "loadedProfile", "operation"].contains($0.key) }
        output[WorkbenchState.payloadKey] = try JSONDecoder().decode(BackendValue.self, from: JSONEncoder().encode(state)); return output
    }
}
