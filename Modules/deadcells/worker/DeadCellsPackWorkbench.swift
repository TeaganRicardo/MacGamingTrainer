import Foundation

/// Projects the validated Worker receipt onto the declared page.
/// The pack reports complete readings and opaque owners; only Core renders them.
struct DeadCellsPackWorkbench {
    typealias Fields = [String: Any]

    struct Metric {
        let id: String
        let field: String
        init(_ id: String, _ field: String) { self.id = id; self.field = field }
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
        Metric("health", "life"), Metric("maxHealth", "maxLife"), Metric("cells", "cells"), Metric("gold", "money"),
        Metric("flasks", "healings"),
        Metric("brutality", "brutalityTier"), Metric("tactics", "tacticTier"), Metric("survival", "survivalTier"),
        Metric("curse", "curseCounter"), Metric("malaise", "heroInfection"), Metric("scrollFragments", "scrollFragments"),
        Metric("levelTime", "gameTimeS"), Metric("areaKills", "areaKills"),
        Metric("activeBossCells", "activeBossCells"), Metric("extraJumps", "extraJumps"),
        Metric("bossStemCells", "bossStemCells"), Metric("forgeLevel", "forgeInvestedPlus"),
        Metric("forgeInvestedPlusPlus", "forgeInvestedPlusPlus"), Metric("forgeInvestedS", "forgeInvestedS"),
        Metric("recyclingLevel", "recyclingLevel"), Metric("goldReservesLevel", "goldReservesLevel"),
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

    let live: DeadCellsLiveState?
    let desired: Fields
    let waiting: Bool
    let descriptions: [String: [String: String]]
    let statusKey: String?
    var preEntry: MetricPreEntry? = nil

    private var presentation: DeadCellsLivePresentation? { live?.presentation }
    private var observation: DeadCellsLiveObservation? { presentation?.observation }
    var ready: Bool { live?.phase == .ready }
    var pid: Int? { live?.pid.map(Int.init) }
    var run: Int? { observation?.runID }
    var profile: Int? { observation?.permanentRunes.profileGeneration }
    private var scene: Int? { observation?.encounter.sceneID }
    private var rows: Fields {
        Dictionary(uniqueKeysWithValues: (observation?.rows ?? []).map { ($0.field.id, $0.value.json) })
    }
    private var metricLocks: [String: Int]? { observation?.metricLocks }

    var effectsCleared: Bool { observation?.effectsReadBackAsCleared == true }
    var hasActiveEffects: Bool {
        let fields = rows
        return metricLocks?.values.contains(where: { $0 > 0 }) == true ||
            ["gameSpeed", "movementSpeed", "damageMultiplier", "cellsMultiplier"].contains {
                (fields[$0] as? NSNumber).map { $0.doubleValue != 1 } == true
            } || DeadCellsLiveFields.dropChances.contains { (fields[$0] as? Int ?? -1) >= 0 }
            || Self.settings.filter(\.toggle).contains { fields[$0.field] as? Bool == true }
            || fields["extraJumpsOverridden"] as? Bool == true
    }
    private var gear: [DeadCellsLiveObservation.LoadoutItem] { observation?.loadout ?? [] }
    private var unavailable: String { ready ? "deadcells.status.notAvailableInRun" : statusKey ?? "deadcells.status.connectionUnavailable" }
    private var runOwner: Fields? { guard ready, let pid, let run else { return nil }; return ["pid": pid, "runId": run] }
    private var metricOwner: Fields? {
        guard var owner = runOwner, let token = observation?.metricOwner, token > 0 else { return nil }
        owner["metricOwner"] = Int(token)
        return owner
    }

    /// A provisional grant never contains a value or a native binding. A ready
    /// control must independently have its actual value and exact owner.
    private func metricControl(value: Any?, preEntryEligible: Bool = true) -> Fields {
        if ready {
            let owner = metricOwner
            var result = control(value: value, binding: value != nil ? owner : nil,
                                 issue: value == nil || owner == nil ? unavailable : nil)
            if preEntryEligible, value != nil, owner != nil, preEntry?.phase == .eligibleOwner {
                result["preEntry"] = preEntry.map { $0.reportValue.foundation }
            }
            return result
        }
        if preEntryEligible, let preEntry, preEntry.phase == .awaitingOwner { return ["preEntry": preEntry.reportValue.foundation] }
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
        for item in gear {
            guard DeadCellsLiveFields.equipmentSlots.contains(item.slot), item.token > 0, slots[item.slot] == nil else { return nil }
            slots[item.slot] = item.token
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
    private typealias Choice = DeadCellsLiveCatalog.Choice
    private func choice(_ row: Choice, id: String? = nil, group: String? = nil) -> Fields {
        let fallback = row.title.isEmpty ? row.id : row.title
        var result: Fields = ["id": id ?? row.id,
                              "names": ["en": row.names["en"] ?? fallback, "zh-CN": row.names["zh-CN"] ?? fallback]]
        result["group"] = group
        result["help"] = descriptions[row.id]
        return result
    }
    private func itemChoice(_ item: DeadCellsLiveObservation.LoadoutItem) -> Choice {
        presentation?.catalog.items[item.itemID] ?? .init(id: item.itemID, title: "", names: [:], category: nil)
    }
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
                // Saved progress cannot be entered before its profile is known.
                controls[metric.id] = metricControl(value: reading, preEntryEligible: metric.field != "heroInfection"
                                                        && !DeadCellsLiveFields.profileEdits.contains(metric.field))
            } else {
                // Kills belong to one area, which can change within the run.
                controls[metric.id] = control(value: reading, binding: reading != nil ? sceneOwner : nil,
                                              issue: reading == nil ? unavailable : nil)
            }
        }
        if ready {
            controls["areaKills"]?["ceiling"] = observation?.encounter.totalEnemies
            // The difficulty in use never exceeds the Boss Stem Cells owned.
            controls["activeBossCells"]?["ceiling"] = observed["bossStemCells"]
            controls["bossStemCells"]?["minimum"] = observed["activeBossCells"]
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
        for (id, slot) in [("ammo", "weapon1"), ("ammoSecondary", "weapon2")] {
            let ammo = observation?.ammunition[slot]
            var owner = runOwner
            owner?["slot"] = slot; owner?["token"] = ammo?.token
            var result = control(value: ready ? ammo?.current : nil, binding: ammo == nil ? nil : owner,
                                 issue: ready && ammo != nil ? nil : unavailable)
            result["capacity"] = ready ? ammo?.capacity : nil
            controls[id] = result
        }
        for setting in Self.settings {
            var reading = ready ? observed[setting.field] : desired[setting.desired]
            // Release restores stock in the game and preserves the saved edit.
            // A missing live reading must never be filled from preferences.
            let released = ready && metricLocks?[setting.field] == 0
                && desired[setting.field + "Locked"] as? Bool == false
                && (reading as? NSNumber)?.doubleValue == 1
            if released { reading = desired[setting.desired] }
            var result = control(value: reading, binding: ready ? runOwner : nil, issue: reading == nil ? unavailable : nil)
            if setting.id == "gameSpeed" || DeadCellsMetricLocks.factors.contains(setting.field) {
                var readback: Fields = ["kind": reading == nil ? "unavailable" : ready && !released ? "coefficient" : "setting"]
                if ready && !released { readback["value"] = observed[setting.field] }
                result["readback"] = readback
            }
            if setting.toggle, let value = reading as? Bool {
                let equipped = gear.contains { item in
                    guard ["weapon1", "weapon2"].contains(item.slot) else { return false }
                    if setting.id == "rapidFire" { return presentation?.catalog.rangedWeapons.contains(item.itemID) == true }
                    return Self.finiteAmmo.contains(item.itemID)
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
        let exits = (presentation?.exitChoices ?? []).map { choice($0) }
        controls["teleportToExit"] = owned(sceneOwner, issue: exits.isEmpty ? "deadcells.status.noExitAvailable" : nil)
        controls["exitChoice"] = optionControl(exits, selected: exits.first?["id"])
        let currentChoices = presentation?.activeMutations ?? []
        let current = currentChoices.map { choice($0) }
        let currentIDs = Set(currentChoices.map(\.id))
        let mutationRows = (presentation?.mutationChoices ?? []).filter { !currentIDs.contains($0.id) }
        let groups = ["brutality", "tactics", "survival", "general"]
        func mutationGroup(_ row: Choice) -> String {
            let category = (row.category ?? "").lowercased()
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
        controls["mutationChoice"] = optionControl(mutationRows.map { choice($0, group: mutationGroup($0)) },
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
        let spawnRows = presentation?.spawnChoices ?? []
        func category(_ row: Choice) -> Fields? {
            guard let value = row.category, ["weapon", "skill"].contains(value) else { return nil }
            return Self.text("deadcells.feature.equipment." + value)
        }
        func sharesName(_ first: Choice, _ second: Choice) -> Bool {
            ["en", "zh-CN"].contains { language in
                (first.names[language] ?? first.title) == (second.names[language] ?? second.title)
            }
        }
        func quality(_ item: DeadCellsLiveObservation.LoadoutItem) -> Int { item.affixes.filter { $0 == "QualityUp" }.count }
        func legendary(_ item: DeadCellsLiveObservation.LoadoutItem) -> Bool { item.affixes.contains("Legendary") }
        func grade(_ item: DeadCellsLiveObservation.LoadoutItem) -> String {
            if legendary(item) { return "deadcells.feature.quality.legendary" }
            let value = quality(item)
            return value == 0 ? "deadcells.feature.quality.normal" : "deadcells.pack.quality." + String(value)
        }
        let slots = gear.map { item -> Fields in
            let names = itemChoice(item)
            var entry = choice(names, id: item.slot)
            let matches = gear.filter { sharesName(names, itemChoice($0)) }
            if matches.count > 1 {
                let copies = matches.filter { $0.itemID == item.itemID }
                var detail: [Fields] = []
                if copies.count < matches.count,
                   let source = spawnRows.first(where: { $0.id == item.itemID }), let label = category(source) {
                    detail.append(label)
                }
                if copies.count > 1 {
                    detail += [Self.text("deadcells.pack.equipmentLevel", arguments: [String(item.level)]), Self.text(grade(item))]
                    let identical = copies.filter { $0.level == item.level && grade($0) == grade(item) }
                    if identical.count > 1, let index = identical.firstIndex(where: { $0.slot == item.slot }) {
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
            let slot = item.slot
            let isLegendary = legendary(item), quality = quality(item)
            levelVariants[slot] = control(value: item.level)
            allow("gearLevel", slot, issue: nil)
            let qualityIssue = slot == "amulet" ? "deadcells.feature.equipment.amuletQualityUnavailable" : isLegendary
                ? "deadcells.feature.equipment.legendaryQualityUnavailable" : (0...3).contains(quality) ? nil : unavailable
            qualityVariants[slot] = optionControl(Self.qualityChoices, value: String(quality), issue: qualityIssue)
            allow("quality", slot, issue: qualityIssue)
            let canMakeLegendary = slot != "amulet" && presentation?.catalog.legendaryCandidates.contains(item.itemID) == true
            allow("makeLegendary", slot, issue: isLegendary ? "deadcells.feature.equipment.alreadyLegendary" :
                canMakeLegendary ? nil : "deadcells.feature.equipment.legendaryUnavailable")
            allow("reforge", slot, issue: slot == "amulet" ? "deadcells.feature.equipment.amuletReforgeUnavailable" : nil)
            let affixes = presentation?.catalog.affixes ?? [:]
            let activeAffixes = item.affixes.compactMap { affixes[$0] }
            let allAffixes = activeAffixes + item.inactiveAffixes.compactMap { affixes[$0] }
            let activeIDs = Set(activeAffixes.map(\.id)), currentIDs = Set(allAffixes.map(\.id))
            var seen = Set<String>()
            let remove = allAffixes.compactMap { row -> Fields? in
                let id = row.id
                guard seen.insert(id).inserted else { return nil }
                var entry = choice(row, id: "remove:" + id)
                let count = allAffixes.filter { $0.id == id }.count
                if count > 1 { entry["count"] = count }
                if !activeIDs.contains(id) { entry["detail"] = [Self.text("deadcells.feature.equipment.inactiveModifier")] }
                entry["enabled"] = row.category != "traits"
                entry["button"] = Self.text("host.control.remove")
                entry["destructive"] = true
                entry["section"] = Self.text("deadcells.feature.equipment.currentModifiers")
                return entry
            }
            let add = item.compatibleAffixes.filter { !currentIDs.contains($0) }.compactMap { id -> Fields? in
                guard let row = affixes[id] else { return nil }
                var entry = choice(row, id: "add:" + id)
                entry["enabled"] = row.category != "traits"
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
        let spawn = spawnRows.map { row -> Fields in
            var entry = choice(row)
            if spawnRows.filter({ sharesName(row, $0) }).count > 1, let label = category(row) { entry["detail"] = [label] }
            return entry
        }
        controls["acquireEquipment"] = owned(sceneOwner, issue: spawn.isEmpty ? "deadcells.feature.acquireEquipment.empty" : nil)
        controls["spawnLevel"] = ["selected": 1]
        if spawn.isEmpty { controls["spawnLevel"]?["issue"] = Self.text(unavailable) }
        controls["spawnQuality"] = optionControl(Self.qualityChoices, selected: "0", issue: spawn.isEmpty ? unavailable : nil)
        controls["spawnChoice"] = optionControl(spawn)
        for (id, head) in [("wearOutfit", false), ("wearHead", true)] {
            let selection = presentation?.wardrobe(head: head)
            var owner = runOwner
            owner?["generation"] = selection?.generation
            let entries = (selection?.choices ?? []).map { choice($0) }
            controls[id] = owned(selection == nil ? nil : owner)
            controls[id + "Choice"] = optionControl(entries, value: selection?.currentID)
        }
    }

    private func progressionControls(into controls: inout [String: Fields]) {
        let discovery = presentation?.blueprintChoices ?? []
        for (id, category) in [("unlockBlueprint", "gear"), ("unlockOutfit", "outfit")] {
            let entries = discovery.filter { $0.category == category }.map { choice($0) }
            controls[id] = owned(profileOwner)
            controls[id + "Choice"] = optionControl(entries, selected: entries.first?["id"])
        }
        let entries = (observation?.permanentRunes.grants ?? []).compactMap { grant -> Fields? in
            guard let row = presentation?.catalog.items[grant.id] else { return nil }
            var entry = choice(row, id: grant.id)
            entry["enabled"] = !grant.owned && grant.available
            if grant.owned || !grant.available { entry["detail"] = [Self.text(grant.owned ? "deadcells.feature.unlockRune.owned" : "deadcells.feature.unlockRune.unavailable")] }
            return entry
        }
        controls["unlockRune"] = owned(profileOwner)
        controls["unlockRuneChoice"] = optionControl(entries, selected: entries.first(where: { $0["enabled"] as? Bool == true })?["id"])
        let collector = observation?.collectorSelection
        var owner = profileOwner
        owner?["menuID"] = collector?.menuID; owner?["id"] = collector?.id
        let unlocked = collector?.unlocked == true
        let issue = collector == nil ? "deadcells.feature.collectorProgress.help" : unlocked ? "deadcells.feature.collectorProgress.unlocked" :
            collector?.available == true ? nil : unavailable
        var result = owned(collector == nil ? nil : owner, issue: issue)
        if let collector, let row = presentation?.catalog.items[collector.id] {
            var subject = choice(row)
            let progress = unlocked ? Self.text("deadcells.feature.collectorProgress.unlocked") :
                Self.text("deadcells.pack.collectorProgress", arguments: [String(collector.investedCells), String(collector.cost)])
            subject["detail"] = [progress]; result["subject"] = subject
        }
        controls["collectorProgress"] = result
    }
}
