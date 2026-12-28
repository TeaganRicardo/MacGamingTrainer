import Foundation

/// Projects the validated Worker receipt onto the declared page.
/// The pack reports complete readings and opaque owners; only Core renders them.
struct DeadCellsPackWorkbench {
    typealias Fields = [String: Any]

    struct Metric {
        let id: String
        let field: String
        let editable: Bool
        init(_ id: String, _ field: String, editable: Bool = true) {
            self.id = id; self.field = field; self.editable = editable
        }
    }

    struct Setting {
        let id: String
        let field: String
        let desired: String
        let toggle: Bool
        init(_ id: String, field: String? = nil, desired: String? = nil, toggle: Bool = true) {
            self.id = id; self.field = field ?? id; self.desired = desired ?? field ?? id; self.toggle = toggle
        }
    }

    static let metrics = [
        Metric("health", "life"), Metric("cells", "cells"), Metric("gold", "money"), Metric("flasks", "healings"),
        Metric("brutality", "brutalityTier"), Metric("tactics", "tacticTier"), Metric("survival", "survivalTier"),
        Metric("curse", "curseCounter"), Metric("malaise", "heroInfection"), Metric("scrollFragments", "scrollFragments"),
        Metric("levelTime", "gameTimeS"), Metric("areaKills", "areaKills", editable: false),
        Metric("activeBossCells", "activeBossCells", editable: false), Metric("extraJumps", "extraJumps"),
        Metric("bossStemCells", "bossStemCells", editable: false), Metric("forgeLevel", "forgeInvestedPlus", editable: false),
        Metric("forgeInvestedPlusPlus", "forgeInvestedPlusPlus", editable: false), Metric("forgeInvestedS", "forgeInvestedS", editable: false),
        Metric("recyclingLevel", "recyclingLevel", editable: false), Metric("goldReservesLevel", "goldReservesLevel", editable: false),
    ]
    static let settings = [
        Setting("invincibility", field: "invincible"), Setting("infiniteHealth", field: "lifeLock", desired: "infiniteHealth"),
        Setting("noSkillCooldowns"), Setting("infiniteAmmo"), Setting("rapidFire"), Setting("invisible"),
        Setting("infiniteGold"), Setting("infiniteCells"), Setting("noMalaise"), Setting("freezeTimer", field: "stopGameTime"),
        Setting("infiniteFlasks", field: "unlimitedFlasks"), Setting("unlimitedJumps"), Setting("revealHidden"),
        Setting("oneHitKills"), Setting("noKnockback"), Setting("freeMovement"), Setting("ignoreDoorConditions"),
    ] + (["gameSpeed", "movementSpeed", "damageMultiplier", "cellsMultiplier"] + DeadCellsLiveFields.dropChances)
        .map { Setting($0, toggle: false) }
    static let lockFields = Dictionary(uniqueKeysWithValues:
        metrics.filter { DeadCellsMetricLocks.runFields.contains($0.field) }.map { ($0.id + "Lock", $0.field) }
        + DeadCellsMetricLocks.factors.map { ($0 + "Lock", $0) })
    static let qualityChoices: [Fields] = [
        ["id": "0", "title": ["key": "deadcells.feature.quality.normal"]],
        ["id": "1", "names": ["en": "+", "zh-CN": "+"]],
        ["id": "2", "names": ["en": "++", "zh-CN": "++"]],
        ["id": "3", "names": ["en": "S", "zh-CN": "S"]],
    ]
    private static let finiteAmmo: Set<String> = ["StartBow", "FastBow", "PreciseBow", "LongBow", "CloseCombatBow", "FrostBow",
        "HeavyBow", "MarkBow", "DualBow", "MagicBow", "Blowgun", "SonicCrossbow", "ThrowingKnife",
        "BulletBlade", "FrostCrossBow"]

    let live: Fields?
    let desired: Fields
    let waiting: Bool
    let descriptions: [String: [String: String]]
    let statusKey: String?
    var preEntry: Fields? = nil

    var ready: Bool { live?["phase"] as? String == "ready" }
    var pid: Int? { live?["pid"] as? Int }
    var run: Int? { live?["runId"] as? Int }
    var profile: Int? { (live?["permanentRunes"] as? Fields)?["profileGeneration"] as? Int }
    private var scene: Int? { (live?["encounter"] as? Fields)?["sceneId"] as? Int }
    private var rows: Fields {
        Dictionary(uniqueKeysWithValues: (live?["rows"] as? [Fields] ?? []).compactMap { row in
            guard let id = row["id"] as? String, let value = row["value"] else { return nil }
            return (id, value)
        })
    }
    private var metricLocks: [String: Int]? { live?["metricLocks"] as? [String: Int] }
    private var hasMetricLocks: Bool { metricLocks?.values.contains(where: { $0 > 0 }) == true }

    var effectsCleared: Bool {
        let fields = rows
        return !hasMetricLocks && fields["lifeLock"] as? Bool == false && fields["stopGameTime"] as? Bool == false
            && (fields["gameSpeed"] as? Double) == 1
            && ["movementSpeed", "damageMultiplier", "cellsMultiplier"].allSatisfy { (fields[$0] as? NSNumber)?.doubleValue ?? 1 == 1 }
            && !DeadCellsLiveFields.dropChances.contains { (fields[$0] as? Int ?? -1) >= 0 }
            && !Self.settings.filter(\.toggle).contains { fields[$0.field] as? Bool == true }
            && fields["extraJumpsOverridden"] as? Bool != true
    }
    var hasActiveEffects: Bool {
        let fields = rows
        return hasMetricLocks || ["gameSpeed", "movementSpeed", "damageMultiplier", "cellsMultiplier"].contains {
            (fields[$0] as? NSNumber).map { $0.doubleValue != 1 } == true
        } || DeadCellsLiveFields.dropChances.contains { (fields[$0] as? Int ?? -1) >= 0 }
            || Self.settings.filter(\.toggle).contains { fields[$0.field] as? Bool == true }
            || fields["extraJumpsOverridden"] as? Bool == true
    }
    var gear: [Fields] { live?["equipment"] as? [Fields] ?? [] }
    private var unavailable: String { ready ? "deadcells.status.notAvailableInRun" : statusKey ?? "deadcells.status.connectionUnavailable" }
    private var runOwner: Fields? { guard ready, let pid, let run else { return nil }; return ["pid": pid, "runId": run] }
    private var metricOwner: Fields? {
        guard var owner = runOwner, let token = live?["metricOwner"] as? Int, token > 0 else { return nil }
        owner["metricOwner"] = token
        return owner
    }

    /// A provisional grant never contains a value or a native binding. A ready
    /// control must independently have its actual value and exact owner.
    private func metricControl(value: Any?, preEntryEligible: Bool = true) -> Fields {
        if ready {
            let owner = metricOwner
            var result = control(value: value, binding: value != nil ? owner : nil,
                                 issue: value == nil || owner == nil ? unavailable : nil)
            if preEntryEligible, value != nil, owner != nil, preEntry?["phase"] as? String == "eligibleOwner" {
                result["preEntry"] = preEntry
            }
            return result
        }
        if preEntryEligible, let preEntry, preEntry["phase"] as? String == "awaitingOwner" { return ["preEntry": preEntry] }
        return control(issue: unavailable)
    }
    private var sceneOwner: Fields? {
        guard var owner = runOwner, let scene else { return nil }; owner["sceneId"] = scene; return owner
    }
    private var profileOwner: Fields? {
        guard var owner = runOwner, let profile else { return nil }; owner["profileGeneration"] = profile; return owner
    }
    /// A selection belongs to the entire rendered run/loadout. Slot names
    /// alone are not authority to adopt replacement equipment.
    private var equipmentOwner: Fields? {
        guard var owner = runOwner, !gear.isEmpty else { return nil }
        var slots: [String: Int] = [:]
        for row in gear {
            guard let slot = row["slot"] as? String, DeadCellsLiveFields.equipmentSlots.contains(slot),
                  let token = row["token"], case .integer(let number) = try? BackendValue(token),
                  let exact = Int(exactly: number), exact > 0, slots[slot] == nil else { return nil }
            slots[slot] = exact
        }
        owner["slots"] = slots
        return owner
    }

    private static func text(_ key: String, arguments: [String]? = nil) -> Fields {
        var text: Fields = ["key": key]; text["arguments"] = arguments; return text
    }
    private func control(value: Any? = nil, binding: Fields? = nil, issue: String? = nil) -> Fields {
        var result: Fields = [:]
        result["value"] = value; result["binding"] = binding
        if let issue { result["issue"] = Self.text(issue) }
        return result
    }
    private func owned(_ owner: Fields?, issue: String? = nil) -> Fields {
        control(binding: owner, issue: owner == nil ? unavailable : issue)
    }
    private func choice(_ row: Fields, id: String? = nil, group: String? = nil) -> Fields? {
        guard let identifier = id ?? row["id"] as? String else { return nil }
        let names = row["names"] as? [String: String] ?? [:]
        let fallback = (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? row["itemId"] as? String ?? identifier
        var result: Fields = ["id": identifier, "names": ["en": names["en"] ?? fallback, "zh-CN": names["zh-CN"] ?? fallback]]
        result["group"] = group
        result["help"] = descriptions[row["itemId"] as? String ?? row["id"] as? String ?? identifier]
        return result
    }
    private func choices(_ key: String) -> [Fields] { (live?[key] as? [Fields] ?? []).compactMap { choice($0) } }
    private func optionControl(_ entries: [Fields], value: Any? = nil, selected: Any? = nil, issue: String? = nil) -> Fields {
        var result = control(value: value, issue: issue ?? (entries.isEmpty ? unavailable : nil))
        result["choices"] = entries; result["selected"] = selected; return result
    }

    var report: Fields {
        let observed = rows
        var controls: [String: Fields] = [:]
        for metric in Self.metrics {
            var reading = ready ? observed[metric.field] : nil
            if ["malaise", "levelTime"].contains(metric.id), let value = reading as? Double {
                reading = (value * 100).rounded() / 100
            }
            if DeadCellsLiveFields.metricOwnerFields.contains(metric.field) {
                // Malaise needs the exact observed Hero, but cannot be
                // entered before that mechanic exists in a particular run.
                controls[metric.id] = metricControl(value: reading, preEntryEligible: metric.field != "heroInfection")
            } else {
                controls[metric.id] = control(value: reading, binding: metric.editable && reading != nil ? runOwner : nil,
                                              issue: reading == nil ? unavailable : nil)
            }
        }
        for (id, field) in Self.lockFields {
            let factor = DeadCellsMetricLocks.factors.contains(field)
            let target = ready ? metricLocks?[field] : nil
            let armed = factor ? desired[field + "Locked"] as? Bool : target.map { $0 > 0 }
            let available = ready ? target != nil && observed[field] != nil : factor
            var lock = factor ? control(value: armed, binding: ready ? runOwner : nil, issue: available ? nil : unavailable)
                : metricControl(value: available ? armed : nil)
            let actual = DeadCellsMetricLocks.wire(field, observed[field])
            let wanted = factor ? DeadCellsMetricLocks.wire(field, desired[field]) : actual
            lock["active"] = ready && armed == true && (target ?? 0) > 0
                && actual == wanted && actual.map({ $0 + 1 }) == target
            controls[id] = lock
        }
        controls["health"]?["maximum"] = ready ? observed["maxLife"] : nil
        for (id, slot) in [("ammo", "weapon1"), ("ammoSecondary", "weapon2")] {
            let ammo = (live?["ammunition"] as? [String: Fields])?[slot]
            var owner = runOwner
            owner?["slot"] = slot; owner?["token"] = ammo?["token"]
            var result = control(value: ready ? ammo?["current"] : nil, binding: ammo == nil ? nil : owner,
                                 issue: ready && ammo != nil ? nil : unavailable)
            result["capacity"] = ready ? ammo?["capacity"] : nil
            controls[id] = result
        }
        for setting in Self.settings {
            var reading = ready ? observed[setting.field] : desired[setting.desired]
            // Release restores stock in the game and preserves the saved edit.
            // A missing live reading must never be filled from preferences.
            if ready, metricLocks?[setting.field] == 0, desired[setting.field + "Locked"] as? Bool == false,
               (reading as? NSNumber)?.doubleValue == 1 { reading = desired[setting.desired] }
            var result = control(value: reading, binding: ready ? runOwner : nil, issue: reading == nil ? unavailable : nil)
            if setting.id == "gameSpeed" {
                result["readback"] = ["kind": reading == nil ? "unavailable" : ready ? "coefficient" : "setting"]
            }
            if setting.toggle, let value = reading as? Bool {
                let equipped = gear.contains { item in
                    guard ["weapon1", "weapon2"].contains(item["slot"] as? String ?? "") else { return false }
                    if setting.id == "rapidFire" { return item["ranged"] as? Bool == true }
                    return Self.finiteAmmo.contains(item["itemId"] as? String ?? "")
                }
                let dormant = ["rapidFire", "infiniteAmmo"].contains(setting.id) && !equipped
                result["active"] = ready && value && !dormant
                if ready && value && dormant { result["dormant"] = true }
            }
            controls[setting.id] = result
        }
        for (id, field) in [("refillFlasks", "healings"), ("liftCurse", "curseCounter"), ("clearMalaise", "heroInfection")] {
            controls[id] = owned(id == "refillFlasks" ? runOwner : metricOwner,
                                 issue: observed[field] == nil ? unavailable : nil)
        }
        controls["addScroll"] = owned(runOwner)
        for id in ["revealMap", "activateTeleporters", "refreshShop", "restockShop"] { controls[id] = owned(sceneOwner) }
        let exits = choices("exitChoices")
        controls["teleportToExit"] = owned(sceneOwner, issue: exits.isEmpty ? "deadcells.status.noExitAvailable" : nil)
        controls["exitChoice"] = optionControl(exits, selected: exits.first?["id"])
        let current = choices("activeMutations")
        let currentIDs = Set(current.compactMap { $0["id"] as? String })
        let mutationRows = (live?["mutationChoices"] as? [Fields] ?? []).filter { !currentIDs.contains($0["id"] as? String ?? "") }
        let groups = ["brutality", "tactics", "survival", "general"]
        func mutationGroup(_ row: Fields) -> String {
            let category = (row["category"] as? String ?? "").lowercased()
            return groups.contains(category) ? category : "general"
        }
        let availableGroups: [Fields] = groups.filter { g in mutationRows.contains { mutationGroup($0) == g } }.map {
            ["id": $0, "title": Self.text($0 == "general" ? "deadcells.feature.mutationGroup.general" : "deadcells.stat." + $0)]
        }
        controls["removeMutation"] = owned(runOwner)
        controls["removeMutationChoice"] = optionControl(current, issue: current.isEmpty ? "deadcells.status.selectMutation" : nil)
        controls["resetMutations"] = owned(runOwner)
        controls["acquireMutation"] = owned(runOwner)
        controls["mutationGroup"] = optionControl(availableGroups, selected: availableGroups.first?["id"])
        controls["mutationChoice"] = optionControl(mutationRows.compactMap { choice($0, group: mutationGroup($0)) },
                                                   issue: mutationRows.isEmpty ? "deadcells.status.selectMutation" : nil)
        equipmentControls(into: &controls)
        progressionControls(into: &controls)
        var result: Fields = ["connected": ready, "controls": controls, "settings": desired]
        if waiting { result["waiting"] = true }
        if let statusKey { result["status"] = Self.text(statusKey); result["detail"] = Self.text(statusKey) }
        else if !ready { result["detail"] = Self.text(unavailable) }
        return result
    }

    private func equipmentControls(into controls: inout [String: Fields]) {
        let spawnRows = live?["spawnChoices"] as? [Fields] ?? []
        func category(_ row: Fields) -> Fields? {
            guard let value = row["category"] as? String, ["weapon", "skill"].contains(value) else { return nil }
            return Self.text("deadcells.feature.equipment." + value)
        }
        func sharesName(_ first: Fields, _ second: Fields) -> Bool {
            let a = first["names"] as? [String: String] ?? [:], b = second["names"] as? [String: String] ?? [:]
            return ["en", "zh-CN"].contains { language in
                let one = a[language] ?? first["title"] as? String
                let two = b[language] ?? second["title"] as? String
                return one != nil && one == two
            }
        }
        func grade(_ row: Fields) -> String {
            let quality = row["quality"] as? Int ?? 0
            if row["legendary"] as? Bool == true { return "deadcells.feature.quality.legendary" }
            return quality == 0 ? "deadcells.feature.quality.normal" : "deadcells.pack.quality." + String(quality)
        }
        let slots = gear.compactMap { row -> Fields? in
            guard let slot = row["slot"] as? String, var entry = choice(row, id: slot) else { return nil }
            let matches = gear.filter { sharesName(row, $0) }
            if matches.count > 1 {
                let copies = matches.filter { $0["itemId"] as? String == row["itemId"] as? String }
                var detail: [Fields] = []
                if copies.count < matches.count,
                   let source = spawnRows.first(where: { $0["id"] as? String == row["itemId"] as? String }), let label = category(source) {
                    detail.append(label)
                }
                if copies.count > 1, let level = row["level"] as? Int {
                    detail += [Self.text("deadcells.pack.equipmentLevel", arguments: [String(level)]), Self.text(grade(row))]
                    let identical = copies.filter { $0["level"] as? Int == level && grade($0) == grade(row) }
                    if identical.count > 1, let index = identical.firstIndex(where: { $0["slot"] as? String == slot }) {
                        detail.append(Self.text("deadcells.pack.equipmentCopy", arguments: [String(index + 1)]))
                    }
                }
                if !detail.isEmpty { entry["detail"] = detail }
            }
            return entry
        }
        let equipmentOwner = equipmentOwner
        let options = equipmentOwner == nil ? [] : slots
        controls["equippedSlot"] = optionControl(options, selected: options.first?["id"])
        controls["equippedSlot"]?["selectionOwner"] = equipmentOwner
        var levelVariants: [String: Fields] = [:], qualityVariants: [String: Fields] = [:], modifierVariants: [String: Fields] = [:]
        let operations = ["gearLevel", "quality", "makeLegendary", "setModifier", "reforge"]
        var allowed = Dictionary(uniqueKeysWithValues: operations.map { ($0, [String]()) })
        var subjectActions: [String: [String: Fields]] = [:]
        func allow(_ operation: String, _ slot: String, issue: String?) {
            if let issue { subjectActions[operation, default: [:]][slot] = ["issue": Self.text(issue)] }
            else { allowed[operation, default: []].append(slot) }
        }
        for item in gear where equipmentOwner != nil {
            guard let slot = item["slot"] as? String else { continue }
            let legendary = item["legendary"] as? Bool == true
            let quality = item["quality"] as? Int
            let levelIssue = item["level"] == nil ? unavailable : nil
            levelVariants[slot] = control(value: item["level"], issue: levelIssue)
            allow("gearLevel", slot, issue: levelIssue)
            let qualityIssue = slot == "amulet" ? "deadcells.feature.equipment.amuletQualityUnavailable" : legendary
                ? "deadcells.feature.equipment.legendaryQualityUnavailable" : quality.map { (0...3).contains($0) } == true
                ? nil : unavailable
            qualityVariants[slot] = optionControl(Self.qualityChoices, value: quality.map(String.init), issue: qualityIssue)
            allow("quality", slot, issue: qualityIssue)
            allow("makeLegendary", slot, issue: legendary ? "deadcells.feature.equipment.alreadyLegendary" :
                item["canMakeLegendary"] as? Bool == true ? nil : "deadcells.feature.equipment.legendaryUnavailable")
            allow("reforge", slot, issue: slot == "amulet" ? "deadcells.feature.equipment.amuletReforgeUnavailable" : nil)
            let activeAffixes = item["affixes"] as? [Fields] ?? []
            let allAffixes = activeAffixes + (item["inactiveAffixes"] as? [Fields] ?? [])
            let activeIDs = Set(activeAffixes.compactMap { $0["id"] as? String })
            let currentIDs = Set(allAffixes.compactMap { $0["id"] as? String })
            let compatible = live?["compatibleAffixChoices"] as? [String: Fields] ?? [:]
            var seen = Set<String>()
            let remove = allAffixes.compactMap { row -> Fields? in
                guard let id = row["id"] as? String, seen.insert(id).inserted, var entry = choice(row, id: "remove:" + id) else { return nil }
                let count = allAffixes.filter { $0["id"] as? String == id }.count
                if count > 1 { entry["count"] = count }
                if !activeIDs.contains(id) { entry["detail"] = [Self.text("deadcells.feature.equipment.inactiveModifier")] }
                entry["enabled"] = row["category"] as? String != "traits"
                entry["button"] = Self.text("deadcells.feature.equipment.removeModifier")
                entry["destructive"] = true
                entry["section"] = Self.text("deadcells.feature.equipment.currentModifiers")
                return entry
            }
            let add = (item["compatibleAffixes"] as? [String] ?? []).filter { !currentIDs.contains($0) }.compactMap { id -> Fields? in
                guard let row = compatible[id], var entry = choice(row, id: "add:" + id) else { return nil }
                entry["enabled"] = row["category"] as? String != "traits"
                entry["button"] = Self.text("deadcells.feature.equipment.addModifier")
                entry["section"] = Self.text("deadcells.feature.equipment.compatibleModifiers")
                return entry
            }
            let modifierIssue = (remove + add).contains { $0["enabled"] as? Bool != false } ? nil : "deadcells.feature.equipment.noEditableModifiers"
            modifierVariants[slot] = optionControl(remove + add, issue: modifierIssue)
            allow("setModifier", slot, issue: modifierIssue)
        }
        controls["gearLevelInput"] = ["variants": levelVariants]
        controls["gearQualityInput"] = ["variants": qualityVariants]
        controls["modifierChoice"] = ["variants": modifierVariants]
        for operation in operations {
            var action = owned(equipmentOwner)
            action["allowedSubjects"] = allowed[operation]
            action["subjectActions"] = subjectActions[operation]
            controls[operation] = action
        }
        let spawn = spawnRows.compactMap { row -> Fields? in
            guard var entry = choice(row) else { return nil }
            if spawnRows.filter({ sharesName(row, $0) }).count > 1, let label = category(row) { entry["detail"] = [label] }
            return entry
        }
        controls["acquireEquipment"] = owned(sceneOwner, issue: spawn.isEmpty ? "deadcells.feature.acquireEquipment.empty" : nil)
        controls["spawnLevel"] = ["selected": 1]
        if spawn.isEmpty { controls["spawnLevel"]?["issue"] = Self.text(unavailable) }
        controls["spawnQuality"] = optionControl(Self.qualityChoices, selected: "0", issue: spawn.isEmpty ? unavailable : nil)
        controls["spawnChoice"] = optionControl(spawn)
        for (id, key) in [("wearOutfit", "outfitSelection"), ("wearHead", "headSelection")] {
            let selection = live?[key] as? Fields
            var owner = runOwner
            owner?["generation"] = selection?["generation"]
            let entries = (selection?["choices"] as? [Fields] ?? []).compactMap { choice($0) }
            controls[id] = owned(selection == nil ? nil : owner)
            controls[id + "Choice"] = optionControl(entries, value: selection?["currentID"])
        }
    }

    private func progressionControls(into controls: inout [String: Fields]) {
        let discovery = (live?["blueprintDiscovery"] as? Fields)?["choices"] as? [Fields] ?? []
        for (id, category) in [("unlockBlueprint", "gear"), ("unlockOutfit", "outfit")] {
            let entries = discovery.filter { $0["category"] as? String == category }.compactMap { choice($0) }
            controls[id] = owned(profileOwner)
            controls[id + "Choice"] = optionControl(entries, selected: entries.first?["id"])
        }
        let grants = (live?["permanentRunes"] as? Fields)?["grants"] as? [Fields] ?? []
        let entries = grants.compactMap { row -> Fields? in
            guard let raw = row["choice"] as? Fields, var entry = choice(raw, id: row["id"] as? String) else { return nil }
            let owned = row["owned"] as? Bool == true
            let available = row["available"] as? Bool == true
            entry["enabled"] = !owned && available
            if owned || !available { entry["detail"] = [Self.text(owned ? "deadcells.feature.unlockRune.owned" : "deadcells.feature.unlockRune.unavailable")] }
            return entry
        }
        controls["unlockRune"] = owned(profileOwner)
        controls["unlockRuneChoice"] = optionControl(entries, selected: entries.first(where: { $0["enabled"] as? Bool == true })?["id"])
        let collector = live?["collectorSelection"] as? Fields
        var owner = profileOwner
        owner?["menuID"] = collector?["menuID"]; owner?["id"] = collector?["id"]
        let unlocked = collector?["unlocked"] as? Bool == true
        let issue = collector == nil ? "deadcells.feature.collectorProgress.help" : unlocked ? "deadcells.feature.collectorProgress.unlocked" :
            collector?["available"] as? Bool == true ? nil : unavailable
        var result = owned(collector == nil ? nil : owner, issue: issue)
        if let collector, let raw = collector["choice"] as? Fields, var subject = choice(raw) {
            let progress = unlocked ? Self.text("deadcells.feature.collectorProgress.unlocked") :
                Self.text("deadcells.pack.collectorProgress", arguments: [String(collector["investedCells"] as? Int ?? 0), String(collector["cost"] as? Int ?? 0)])
            subject["detail"] = [progress]; result["subject"] = subject
        }
        controls["collectorProgress"] = result
    }
}
