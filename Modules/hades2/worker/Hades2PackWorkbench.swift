import CoreFoundation
import Foundation

/// A complete declared workbench projects the same confirmed resident and
/// durable preference evidence as the embedded page, never another store.
enum Hades2PackWorkbench {
    typealias Control = WorkbenchState.Control
    typealias Text = WorkbenchState.Text
    static func declared(in manifest: [String: Any]) -> Bool {
        manifest["packSchemaVersion"] != nil && (manifest["capabilities"] as? [String: Any])?["workbench"] is String
    }
    static func featureTitle(_ id: String) -> String {
        let base = id.hasSuffix("Enabled") ? String(id.dropLast("Enabled".count)) : id
        switch base {
        case "gameSpeed", "damageMultiplier", "invincibility", "infiniteAmmo":
            return "host.control." + base
        case "infiniteMoney": return "host.control.infiniteGold"
        case "moneyMultiplier": return "host.control.goldGainMultiplier"
        default: return "hades2.feature." + base
        }
    }
    static func statTitle(_ id: String) -> String {
        switch id {
        case "moveSpeed": "host.control.movementSpeed"
        case "attackSpeed", "enemyProjectileSpeed": "host.control." + id
        case "enemyHealth": "host.control.enemyHealthMultiplier"
        default: "hades2.stat." + id
        }
    }
    static let generationBoundCommands: Set<String> = ["set_vital", "lock_vital", "set_resource", "lock_resource",
        "set_rerolls", "lock_rerolls", "set_counter", "lock_biome_time", "set_stat", "set_element", "lock_element", "open_sell_traits"]
    static let metricDomains = ["hero", "run", "money", "elements", "session"]
    static let sessionStats: Set<String> = ["grasp", "crit", "enemyDamage", "enemyHealth"]
    static let heroStats: Set<String> = ["dodge", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed", "manaRegen",
        "castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost", "enemyProjectileSpeed"]
    static let defaultHeroMetrics: Set<String> = ["health", "maxHealth", "mana", "maxMana", "armor", "primedMana"]
    static func metricOwnerDomain(_ command: String, params: [String: Any]) -> String? {
        if command == "set_resource" || command == "lock_resource" {
            guard let resource = params["resource"] as? String else { return nil }
            return resource == "Money" ? "money" : "profile"
        }
        if command == "set_rerolls" || command == "lock_rerolls" { return "run" }
        if command == "set_element" || command == "lock_element" { return "elements" }
        if command == "set_stat", let stat = params["stat"] as? String, sessionStats.contains(stat) { return "session" }
        return ["set_vital", "lock_vital", "set_counter", "lock_biome_time", "set_stat"].contains(command) ? "hero" : nil
    }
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
        // The stored preference carries its fixed multiplier, which this command refuses.
        next["multiplier"] = nil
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
        let canMutate = generation != nil && state["status"] != .string("restart_required") && state["runtimeOutcomeUnknown"] != .bool(true)
        let desired = object(state["desiredFeatures"]), active = object(state["activeFeatures"]), support = object(state["featureSupport"])
        let capabilities = object(state["capabilities"]), locks = object(state["desiredLocks"])
        let unavailable = Text("host.workbench.unavailable")
        var controls: [String: Control] = [:]
        if let materials { controls["materials"] = .init(resource: materials) }
        let maintenanceIssue: Text? = connected || number(state["pid"]) != nil ? .init("hades2.manage.signatureExplanation") : nil
        for id in ["prepareSigning", "restoreSigning"] { controls[id] = .init(issue: maintenanceIssue) }
        // A signature does not make this build connect.
        if maintenanceIssue == nil, string(state["unsupportedBuild"]) != nil {
            controls["prepareSigning"]?.issue = .init("hades2.status.runtimeImageRequired")
        }
        for id in ["invincibility", "infiniteHealth", "infiniteMana", "infiniteMoney", "infiniteRerolls", "forceEnableRerolls",
                   "instantCastCooldown", "hexAlwaysReady", "infiniteAmmo", "autoMiniGames", "moneyMultiplierEnabled", "resourceMultiplierEnabled", "boonRarityEnabled"] {
            let observed: Bool?
            if !connected { observed = false }
            else if live, state["status"] == .string("ready"), case .bool(let value) = active[id] { observed = value }
            else { observed = nil }
            controls[id] = .init(value: desired[id], active: observed,
                issue: support[id] == .bool(false) ? .init("hades2.workbench.unsupported") : (desired[id] == nil ? unavailable : nil),
                dormant: object(state["dormantFeatures"])[id] == .bool(true))
        }
        for id in ["damageMultiplier", "moneyMultiplier", "resourceMultiplier", "gameSpeed"] {
            let issue: Text? = id == "gameSpeed" && connected && support[id] != .bool(true)
                ? (support[id] == .bool(false) ? .init("hades2.workbench.unsupported") : unavailable) : nil
            let actual = id == "gameSpeed" ? number(object(state["runtimeDiagnostics"])["gameSpeedAppliedValue"])
                : number(object(state["metricApplied"])[id])
            let readback: WorkbenchState.Readback = live ? .init(kind: .configured, value: actual) : .init(kind: .setting)
            controls[id] = .init(value: number(state[id]), issue: issue, readback: readback)
        }
        let damageLocked = locks["damageMultiplier"] == .bool(true)
        let damageDormant = object(state["dormantFeatures"])["damageMultiplier"] == .bool(true)
        controls["damageMultiplierLock"] = .init(value: locks["damageMultiplier"],
            active: live && damageLocked && active["damageMultiplier"] == .bool(true) && !damageDormant,
            issue: locks["damageMultiplier"] == nil || number(state["damageMultiplier"]) == nil ? unavailable : nil,
            dormant: damageDormant)
        let vitalLocks = object(locks["vitals"])
        for (id, capability, maximum) in [("health", "setHealth", "maxHealth"), ("mana", "setMana", "maxMana"),
                                          ("armor", "setArmor", nil), ("primedMana", "setPrimedMana", nil)] as [(String, String, String?)] {
            let value = live ? number(state[id]) : nil, max = live ? maximum.flatMap { number(state[$0]) } : nil
            let editable = canMutate && capabilities[capability] == .bool(true)
            let ceiling = id == "primedMana" ? number(state["maxMana"]) : id == "mana" ? (live ? number(state["availableMana"]) : nil) : max
            controls[id] = .init(value: value, issue: editable && value != nil ? nil : unavailable, binding: binding, maximum: max, ceiling: ceiling)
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
        let unavailableStats = ["castRadius":"castUnavailable","castDuration":"castUnavailable","attackRange":"combatUnavailable",
            "specialRange":"combatUnavailable","dashInterval":"dashIntervalUnavailable","manaCost":"manaUnavailable","enemyProjectileSpeed":"projectileUnavailable"]
        for id in ["grasp", "dodge", "crit", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed", "manaRegen",
                   "enemyDamage", "enemyHealth", "castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost", "enemyProjectileSpeed"] {
            let row = object(stats[id]), current = live ? number(row["value"]) : nil, actual = live ? number(row["observedPercent"]) : nil
            let target = live ? number(row["target"]) : nil, relative = relativeStats.contains(id)
            let editableValue = current.map { relative ? target ?? $0 : $0 }
            let supported = relative || addedStats.contains(id) ? statSupport[id] == .bool(true) && statAvailable[id] == .bool(true)
                : statSupport[id] != .bool(false) && statAvailable[id] != .bool(false)
            let canClear = canMutate && capabilities["setStats"] == .bool(true) && supported, editable = canClear && (!relative || actual != nil)
            let desired = number(statLocks[id]), effective = live && row["locked"] == .bool(true) && (desired == nil || (target?.number == desired?.number && (!relative || actual != nil)))
            let statIssue: Text = statSupport[id] == .bool(false) ? .init("hades2.workbench.unsupported") :
                unavailableStats[id].map { .init("hades2.stat." + $0) } ?? unavailable
            controls[id] = .init(value: editableValue, issue: editable && editableValue != nil ? nil : statIssue, binding: binding,
                readback: relative ? .init(kind: .configured, value: actual) : id == "crit" ? .init(kind: .setting) : nil)
            controls[id + "Lock"] = .init(value: .bool(desired != nil), active: effective, issue: editable && (row["locked"] == .bool(true) || current != nil) ? nil : statIssue, binding: binding)
            if relative { controls[id + "Clear"] = .init(issue: canClear ? nil : statIssue, binding: binding) }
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
        // The Worker reports only positive native owner evidence; Core owns
        // the draft, maximum/current ordering, first claim and paired lock.
        let scopes = object(state["workbenchMetricScope"])
        let recovery = object(state["recovery"])
        let metricScopeAllowed = state["status"] != .string("restart_required") &&
            state["runtimeImageRequired"] != .bool(true) && state["runtimeOutcomeUnknown"] != .bool(true) &&
            state["localCleanup"] == nil &&
            (state["recovery"] == nil || state["recovery"] == .null || recovery["outcome"] == .string("unconfirmed"))
        for domain in metricDomains {
            let scope = object(scopes[domain]), native = string(scope["token"])
            let token = string(scope["grant"]).flatMap(UUID.init(uuidString:))
            let eligible = metricScopeAllowed && canMutate && native != nil && token != nil && scope["phase"] == .string("eligibleOwner")
            let awaiting = metricScopeAllowed && token != nil && native == nil && domain == "hero" && scope["phase"] == .string("awaitingOwner")
            // The bool is positive permission to stage only a missing reading
            // of this existing owner. Existing hard issues remain authoritative.
            var stageable: [String: Bool] = [:]
            switch domain {
            case "money": stageable["money"] = scope["supported"] == .bool(true)
            case "run": stageable["rerolls"] = scope["rerollsSupported"] == .bool(true)
            case "elements":
                let supported = object(scope["supported"])
                for id in ["Fire", "Water", "Earth", "Air", "Aether"] { stageable["element" + id] = supported[id] == .bool(true) }
            case "session":
                for id in sessionStats {
                    // Grasp reads a profile cache. The session hook itself
                    // does not prove an unobserved profile's scalar target.
                    stageable[id] = statSupport[id] == .bool(true) && statAvailable[id] == .bool(true) && id != "grasp"
                }
            default:
                stageable = ["health": true, "maxHealth": true, "armor": true,
                    "primedMana": scope["primedManaSupported"] == .bool(true),
                    "mana": scope["manaSupported"] == .bool(true), "maxMana": scope["manaSupported"] == .bool(true),
                    "spellCharge": true, "biomeTime": scope["biomeActive"] == .bool(true)]
                for id in heroStats { stageable[id] = statSupport[id] == .bool(true) && statAvailable[id] == .bool(true) }
                for id in relativeStats {
                    if eligible, let native { controls[id + "Clear"]?.binding?["expectedMetricOwner"] = .string(native) }
                    else { controls[id + "Clear"]?.binding = nil; if controls[id + "Clear"]?.issue == nil { controls[id + "Clear"]?.issue = unavailable } }
                }
            }
            for (id, mayStage) in stageable {
                guard var control = controls[id] else { continue }
                if eligible, let native, let token {
                    control.binding?["expectedMetricOwner"] = .string(native)
                    if mayStage, control.value == nil {
                        // Crit is an absolute Trainer setting, not a measured
                        // game probability; an explicit unset value is writable.
                        if id == "crit", capabilities["setStats"] == .bool(true), number(statLocks[id]) == nil {
                            control.value = .null
                        }
                        control.issue = nil
                    }
                    if control.issue == nil, control.binding != nil {
                        control.preEntry = .init(token: token, phase: .eligibleOwner)
                    }
                } else if awaiting, let token, defaultHeroMetrics.contains(id), control.value == nil {
                    control.binding = nil; control.issue = nil
                    control.preEntry = .init(token: token, phase: .awaitingOwner)
                } else {
                    control.binding = nil
                    if control.issue == nil { control.issue = unavailable }
                }
                controls[id] = control
                let lockID = id + "Lock"
                guard var lock = controls[lockID] else { continue }
                let conflict = (id == "money" && desired["infiniteMoney"] == .bool(true)) ||
                    (id == "rerolls" && desired["infiniteRerolls"] == .bool(true))
                if eligible, let native, let token {
                    lock.binding?["expectedMetricOwner"] = .string(native)
                    if control.preEntry?.phase == .eligibleOwner, number(control.value) == nil,
                       mayStage, !conflict, lock.value == .bool(false), lock.active != true {
                        lock.value = nil; lock.active = nil; lock.issue = nil
                        lock.preEntry = .init(token: token, phase: .eligibleOwner)
                    } else if control.preEntry?.phase == .eligibleOwner, lock.issue == nil, lock.binding != nil {
                        lock.preEntry = .init(token: token, phase: .eligibleOwner)
                    }
                } else if control.preEntry?.phase == .awaitingOwner, let token, !conflict,
                          lock.value == .bool(false), lock.active != true {
                    lock.value = nil; lock.active = nil; lock.issue = nil; lock.binding = nil
                    lock.preEntry = .init(token: token, phase: .awaitingOwner)
                } else {
                    lock.binding = nil
                    if lock.issue == nil { lock.issue = unavailable }
                }
                controls[lockID] = lock
            }
        }
        let garden = canMutate && capabilities["matureGarden"] == .bool(true) ? string(state["gardenScopeToken"]) : nil
        controls["matureGarden"] = .init(issue: garden == nil ? .init("hades2.garden.unavailable") : nil,
            binding: garden.map { ["scopeToken": .string($0)] })
        let ready = Hades2PackScenes.isReady(state)
        controls.merge(Hades2PackScenes.project(state, ready: ready)) { _, value in value }
        let acquisition = Hades2PackAcquisition.project(state, ready: ready)
        controls.merge(acquisition.controls) { _, value in value }
        let rarity = object(state["boonRarity"]), raritySupported = support["boonRarityEnabled"] != .bool(false), rarityEnabled = desired["boonRarityEnabled"] == .bool(true)
        controls["boonMinimumRarity"] = .init(value: rarity["target"], issue: raritySupported && rarity["target"] != nil ? nil : unavailable,
            choices: ["Common", "Rare", "Epic", "Heroic"].map { .init(id: $0, title: .init("hades2.rarity." + $0)) },
            readback: .init(kind: .setting))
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
        let runtimeImageRequired = state["runtimeImageRequired"] == .bool(true)
        var sessionIssues: [String: Text] = [:]
        if !connected && runtimeImageRequired { sessionIssues["connect"] = .init("hades2.status.runtimeImageRequired") }
        let revision = object(state["runtimeDiagnostics"])["revision"]
        return .init(connected: connected, waiting: !connected && state["status"] == .string("waiting"),
                     status: status.map { .init($0) }, detail: detail, controls: controls,
                     lists: acquisition.lists.isEmpty ? nil : acquisition.lists,
                     connectionMode: .attachable, sessionIssues: sessionIssues,
                     currentIssues: currentIssues(state, controls: controls, materials: materials),
                     gameVersion: version.isEmpty ? nil : version, runtimeRevision: string(revision) ?? number(revision).map { String(describing: $0.foundation) },
                     scene: scene(state, generation: generation))
    }
    /// What Core compares when the log missed the end of a load. Every reload of the game's scripts starts a new generation.
    /// The game's own "loading" can still have the last run's hero, so it is no evidence that the run has ended.
    private static func scene(_ state: BackendFields, generation: String?) -> WorkbenchState.Scene? {
        guard state["connected"] == .bool(true) else { return nil }
        switch string(state["scene"]) {
        case "main_menu": return .init(phase: .menu)
        case "crossroads", "run":
            guard state["status"] == .string("ready"), let generation else { return nil }
            return .init(phase: .ready, owners: ["generation": generation])
        default: return nil
        }
    }
    private static func currentIssues(_ state: BackendFields, controls: [String: Control],
                                      materials: WorkbenchState.ResourceObservation?) -> [WorkbenchState.CurrentIssue] {
        var issues: [WorkbenchState.CurrentIssue] = []
        func append(_ id: String, _ text: Text, title: Text? = nil) {
            issues.append(.init(id: id, text: text, title: title))
        }
        func strings(_ value: BackendValue?) -> [String] {
            if case .array(let values) = value { return values.compactMap(string) }
            return []
        }
        let warnings = strings(state["warnings"]), arguments = object(state["warningArguments"])
        for (i, key) in warnings.enumerated() where !key.isEmpty {
            append("warning.\(i)", .init(key, arguments: strings(arguments[key])))
        }
        let errors = object(state["featureErrors"]), presentations = object(state["featureErrorPresentations"])
        for id in Set(errors.keys).union(presentations.keys).sorted() {
            let report = object(presentations[id]), key = string(report["presentation"])
            guard key != nil || string(errors[id]).map({ !$0.isEmpty }) == true else { continue }
            let title = featureTitle(id)
            append("runtime." + id, .init(key ?? "hades2.error.runtimeActionFailed", arguments: strings(report["arguments"])),
                   title: title.hasPrefix("host.control.") || BackendFiles.localizedTextIfPresent(title, "en") != nil ? .init(title) : nil)
        }
        switch string(object(state["recovery"])["outcome"]) {
        case "unknown", "unconfirmed": append("recovery", .init("host.backend.error.targetOutcomeUnknown"))
        case "confirmed": append("recovery", .init("hades2.recovery.confirmed"))
        case "unavailable": append("recovery", .init("hades2.error.recoveryFailed"))
        default:
            if state["status"] == .string("restart_required") { append("recovery", .init("host.status.restartRequired")) }
        }
        if let build = string(state["unsupportedBuild"]) {
            issues.append(.unsupportedGame("hades2.status.runtimeImageRequired", installed: build))
        } else if state["runtimeImageRequired"] == .bool(true) { append("runtime-image", .init("hades2.status.runtimeImageRequired")) }
        if state["status"] == .string("incompatible") { append("compatibility", .init("hades2.status.unverifiedBanner")) }

        let locks = object(state["desiredLocks"])
        func pending(_ id: String, control: String, title: Text, target: String, key: String = "hades2.lock.pendingValue") {
            guard controls[control]?.active != true else { return }
            append("pendingLock." + id, .init(key, arguments: [target]), title: title)
        }
        func render(_ value: BackendValue?) -> String? { number(value)?.number.map { String(format: "%g", $0) } }
        for (id, raw) in object(locks["vitals"]).sorted(by: { $0.key < $1.key }) {
            let target = object(raw)
            if let current = render(target["current"]) {
                pending("vital." + id, control: id + "Lock", title: .init("hades2.vital." + id),
                        target: render(target["max"]).map { current + " / " + $0 } ?? current)
            }
        }
        for (id, raw) in object(locks["stats"]).sorted(by: { $0.key < $1.key }) {
            guard var value = render(raw) else { continue }
            let seconds = ["dashInterval", "castDuration"].contains(id)
            if ["dodge","crit","chargeSpeed","moveSpeed","sprintSpeed","dashSpeed","attackSpeed","castRadius","attackRange",
                "specialRange","manaCost","enemyProjectileSpeed","enemyDamage","enemyHealth"].contains(id) { value += "%" }
            pending("stat." + id, control: id + "Lock", title: .init(statTitle(id)), target: value,
                    key: seconds ? "hades2.lock.pendingSeconds" : id == "manaRegen" ? "hades2.lock.pendingPerSecond" : "hades2.lock.pendingValue")
        }
        for (id, raw) in object(locks["elements"]).sorted(by: { $0.key < $1.key }) {
            if let value = render(raw) {
                pending("element." + id, control: "element" + id + "Lock", title: .init("hades2.element." + id), target: value)
            }
        }
        for (id, raw) in object(locks["resources"]).sorted(by: { $0.key < $1.key }) {
            guard let value = render(raw) else { continue }
            if id == "Money" { pending("resource.Money", control: "moneyLock", title: .init("hades2.vital.runGold"), target: value) }
            else if materials?.items[id]?.active != true {
                append("pendingLock.resource." + id, .init("hades2.lock.pendingValue", arguments: [value]),
                       title: .init("hades2.lock.resource", arguments: [id]))
            }
        }
        if let target = render(locks["rerolls"]) {
            pending("rerolls", control: "rerollsLock", title: .init("hades2.metric.rerolls"), target: target)
        }
        if locks["biomeTime"] == .bool(true) && controls["biomeTimeLock"]?.active != true {
            append("pendingLock.biomeTime", .init("hades2.lock.pendingFreeze"), title: .init("hades2.metric.biomeTime"))
        }
        return issues
    }

    private static let reportKeys: Set<String> = ["connected", "status", "scene", "version", "pid", "hasCurrentRuntimeObservations", "catalogGeneration", "catalogRevision", "warnings", "warningArguments", "recovery", "runtimeOutcomeUnknown", "localCleanup", "unsupportedBuild", "runtimeImageRequired",
        "workbenchCatalogBrowsableOnly", "desiredFeatures", "activeFeatures", "featureSupport", "capabilities", "desiredLocks", "residentDesiredLocks", "boonRarity", "damageMultiplier", "moneyMultiplier", "resourceMultiplier", "gameSpeed", "runtimeDiagnostics", "metricApplied", "workbenchMetricScope", "metricOwnerScope",
        "health", "maxHealth", "healthLocked", "mana", "maxMana", "availableMana", "manaLocked", "armor", "armorLocked", "primedMana", "primedManaLocked", "money", "moneyLocked", "rerolls", "rerollsLocked", "spellCharge", "spellChargeCost", "biomeTime", "biomeTimeLocked",
        "gardenScopeToken", "stats", "statAvailable", "statSupport", "elements", "gatheringProbabilities", "gatheringTargets", "chaosGateProbability", "chaosGateTarget", "facilityChoices", "facilityOptions", "facilityReason",
        "worldActions", "occurrenceTargets", "rewards", "boons", "nativeRarityOrder", "catalogIssue", "currentRunTraits", "resources", "profiles", "shortcuts", "loadedProfile", "operation", "lastAction", "requestId", "actionOutcome", "featureErrors", "featureErrorPresentations", "dormantFeatures", "preferenceApplyError"]
    static func inputFields(_ raw: [String: Any]) throws -> BackendFields {
        if raw["connected"] == nil { return try raw.mapValues(BackendValue.init) }
        return try raw.filter { reportKeys.contains($0.key) }.mapValues(BackendValue.init)
    }
    /// Keep shortcut feedback on the existing workbench object. A successful
    /// response can then encode the entire catalog once, directly into the reply.
    private struct Report: Codable {
        let state: WorkbenchState
        let feedback: String?
        private enum Keys: String, CodingKey { case shortcutFeedback }

        init?(_ input: BackendFields, materials: WorkbenchState.ResourceObservation?,
              request: WorkerInvocation?, notice: WorkbenchState.ReceiptNotice?) {
            guard var state = project(input, materials: materials) else { return nil }
            state.notice = notice
            self.state = state
            feedback = string(input["localCleanup"]) != nil ? "unconfirmed"
                : request.flatMap { shortcutFeedback($0, state: input) }
        }
        init(from decoder: Decoder) throws {
            state = try WorkbenchState(from: decoder)
            feedback = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .shortcutFeedback)
        }
        func encode(to encoder: Encoder) throws {
            try state.encode(to: encoder)
            var extra = encoder.container(keyedBy: Keys.self)
            try extra.encodeIfPresent(feedback, forKey: .shortcutFeedback)
        }
    }

    private struct Body: Codable {
        let workbench: Report
        let profiles: BackendValue?
        let shortcuts: BackendValue?
        let loadedProfile: BackendValue?
        let operation: BackendValue?
    }

    struct Response: WorkerResponse {
        let reply: WorkerReply
        let input: BackendFields
        let materials: WorkbenchState.ResourceObservation
        let request: WorkerInvocation
        let notice: WorkbenchState.ReceiptNotice?
        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            let target = BackendTargetScope(evidence: reply.target)
            guard let report = Report(input, materials: materials, request: request, notice: notice) else {
                return try TypedWorkerReply(body: input, target: target).encode(id: id, identity: identity)
            }
            let body = Body(workbench: report, profiles: input["profiles"], shortcuts: input["shortcuts"],
                            loadedProfile: input["loadedProfile"], operation: input["operation"])
            return try TypedWorkerReply(body: body, target: target).encode(id: id, identity: identity)
        }
    }

    /// Error observations must provide their state as discrete wire fields.
    static func fields(_ input: BackendFields, materials: WorkbenchState.ResourceObservation? = nil,
                       request: WorkerInvocation? = nil, notice: WorkbenchState.ReceiptNotice? = nil) throws -> BackendFields {
        guard let report = Report(input, materials: materials, request: request, notice: notice) else { return input }
        var output = input.filter { ["profiles", "shortcuts", "loadedProfile", "operation"].contains($0.key) }
        var state = try report.state.wireFields()
        state["shortcutFeedback"] = report.feedback.map(BackendValue.string)
        output[WorkbenchState.payloadKey] = .object(state)
        return output
    }

    /// Runtime receipts can transition from accepted to opened on a later
    /// status. The Worker forwards each newly observed result once.
    static func actionNotice(_ receipt: BackendValue?, previous: inout BackendValue?,
                             currentRequestID: String? = nil) -> WorkbenchState.ReceiptNotice? {
        let action = object(receipt)
        guard let requestID = string(action["requestId"]), let command = string(action["command"]),
              let outcome = string(action["outcome"]) else { return nil }
        // A passive report may announce an earlier async action. A new
        // mutation must never borrow that notice as its own effect proof.
        if let currentRequestID, !currentRequestID.utf8.elementsEqual(requestID.utf8) { return nil }
        let identity = BackendValue.object(["requestId": .string(requestID), "command": .string(command),
                                           "outcome": .string(outcome), "error": action["error"] ?? .null])
        guard identity != previous else { return nil }
        previous = identity
        let titles = ["open_sell_traits":"hades2.spawn.purgingPool", "open_special_choice":"hades2.spawn.rewardChoice",
            "generate_gathering":"hades2.receipt.gatheringAction", "generate_chaos_gate":"hades2.shortcut.generateChaosGate",
            "generate_chamber_facility":"hades2.facility.title", "mature_garden":"hades2.garden.title",
            "set_trait_level":"hades2.receipt.traitLevelAction", "set_trait_rarity":"hades2.receipt.traitRarityAction",
            "set_trait_remaining_uses":"hades2.receipt.traitDurationAction", "expire_trait":"hades2.receipt.traitExpiryAction",
            "remove_trait":"hades2.receipt.traitRemoveAction", "advance_trait_lifecycle":"hades2.receipt.traitLifecycleAction"]
        guard let title = titles[command] else { return nil }
        switch outcome {
        case "accepted", "opened", "completed":
            return .init(text: .init("hades2.receipt." + outcome, arguments: [title]), tone: outcome == "accepted" ? .information : .success)
        case "failed":
            let prefixes = ["generate_gathering": "hades2.gathering.unavailable.",
                            "generate_chaos_gate": "hades2.chaosGate.unavailable.",
                            "generate_chamber_facility": "hades2.facility.unavailable."]
            if let prefix = prefixes[command], let error = string(action["error"]), error.hasPrefix(prefix) {
                return .init(text: .init(error), tone: .warning)
            }
            return .init(text: .init("hades2.receipt.failed", arguments: [title]), tone: .warning)
        case "outcome_unknown":
            return .init(text: .init("hades2.receipt.outcomeUnknown", arguments: [title]), tone: .warning)
        default:
            return nil
        }
    }

    /// Only this command's confirmed durable intent or matching native receipt
    /// can determine feedback. A later observation may carry an earlier action.
    static func shortcutFeedback(_ request: WorkerInvocation, state: BackendFields) -> String? {
        let connected = state["connected"] == .bool(true)
        let ready = connected && state["status"] == .string("ready")
            && state["hasCurrentRuntimeObservations"] != .bool(false)
        switch request.command {
        case "set_desired":
            guard let feature = string(request.params["feature"]), let requested = request.params["value"] else { return nil }
            if feature == "gameSpeed" {
                guard number(state["gameSpeed"])?.number == requested.number else { return "unconfirmed" }
                if !connected { return "deferred" }
                guard ready, object(state["featureErrorPresentations"])[feature] == nil,
                      state["preferenceApplyError"] == nil || state["preferenceApplyError"] == .null,
                      number(object(state["runtimeDiagnostics"])["gameSpeedAppliedValue"])?.number == requested.number else {
                    return "unconfirmed"
                }
                return "completed"
            }
            guard case .bool(let enabled) = requested, object(state["desiredFeatures"])[feature] == requested else { return nil }
            // A refused/unsent preference can return an older native snapshot,
            // even one whose active bit happens to match the newly saved intent.
            if let error = state["preferenceApplyError"], error != .null { return "unconfirmed" }
            if let error = object(state["featureErrorPresentations"])[feature], error != .null { return "unconfirmed" }
            if !connected { return enabled ? "deferred" : "disabled" }
            if state["runtimeOutcomeUnknown"] == .bool(true) { return "unconfirmed" }
            guard ready, object(state["capabilities"])["setFeature"] == .bool(true) else { return "deferred" }
            if enabled && object(state["dormantFeatures"])[feature] == .bool(true) { return "deferred" }
            if object(state["activeFeatures"])[feature] == requested { return enabled ? "enabled" : "disabled" }
            return "unconfirmed"
        case "set_stat":
            guard let stat = string(request.params["stat"]), ["moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed", "castRadius"].contains(stat) else { return nil }
            let row = object(object(state["stats"])[stat])
            // The relative control's value is the Trainer layer; the
            // measured coefficient also includes the game's own bonuses.
            if let requested = number(request.params["value"])?.number {
                guard ready, number(row["value"])?.number == requested,
                      number(row["observedPercent"]) != nil,
                      object(state["featureErrorPresentations"])["stat:" + stat] == nil,
                      state["preferenceApplyError"] == nil || state["preferenceApplyError"] == .null else { return "unconfirmed" }
                return "completed"
            }
            guard request.params["locked"] == .bool(false), request.params["preserveValue"] == .bool(false) else { return nil }
            guard ready, state["preferenceApplyError"] == nil || state["preferenceApplyError"] == .null else { return "unconfirmed" }
            // Release restores the Trainer layer to 100, not the measured
            // native bonus, which can be non-100.
            let desired = object(object(state["desiredLocks"])["stats"])
            let resident = object(state["residentDesiredLocks"])["statLocks"]
            guard resident != nil, desired[stat] == nil, object(resident)[stat] == nil,
                  row["locked"] == .bool(false), row["target"] == nil || row["target"] == .null,
                  number(row["value"])?.number == 100 else { return "unconfirmed" }
            return "completed"
        case "prepare", "restore": return state["operation"] == nil ? "unconfirmed" : "completed"
        case "reset_desired": return connected ? "unconfirmed" : "deferred"
        case "disable_all":
            if !ready { return "deferred" }
            let active = object(state["activeFeatures"])
            return !active.isEmpty && active.values.allSatisfy { $0 == .bool(false) } ? "disabled" : "unconfirmed"
        case "apply_world_exit", "apply_world_occurrence", "generate_gathering", "generate_chamber_facility", "generate_chaos_gate",
             "mature_garden", "spawn_reward", "open_sell_traits", "acquire_chaos_pair",
             "set_trait_level", "set_trait_rarity", "set_trait_remaining_uses", "expire_trait",
             "remove_trait", "advance_trait_lifecycle":
            let action = object(state["lastAction"])
            let ownAction = string(action["requestId"]).map { $0.utf8.elementsEqual(request.id.utf8) } == true
            let ownResult = string(state["requestId"]).map { $0.utf8.elementsEqual(request.id.utf8) } == true
            guard ownAction || ownResult else { return "unconfirmed" }
            switch ownAction ? string(action["outcome"]) : string(state["actionOutcome"]) {
            case "accepted": return "deferred"
            case "completed", "opened": return "completed"
            default: return "unconfirmed"
            }
        default: return nil
        }
    }
}
