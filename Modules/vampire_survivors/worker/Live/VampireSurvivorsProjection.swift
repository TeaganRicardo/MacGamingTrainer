import Foundation

/// A number the player can edit, in command units.
struct VampireSurvivorsValue {
    let id: String
    let bounds: ClosedRange<Double>?
    let whole: Bool

    private init(_ id: String, _ bounds: ClosedRange<Double>?, whole: Bool = false) {
        self.id = id
        self.bounds = bounds
        self.whole = whole
    }

    static let run: [Self] = [
        .init("health", 1...9_999_999), .init("maxHealth", 1...9_999_999), .init("xp", 0...999_999_999),
        .init("level", 1...999_999, whole: true), .init("stageTime", 0...999_999, whole: true),
        .init("runCoins", 0...999_999_999_999, whole: true), .init("kills", nil, whole: true),
        .init("revivals", 0...999, whole: true), .init("rerolls", 0...999, whole: true),
        .init("skips", 0...999, whole: true), .init("banishes", 0...999, whole: true),
        .init("maxWeaponSlots", 1...20, whole: true), .init("maxPassiveSlots", 1...20, whole: true),
        .init("amount", 0...99, whole: true), .init("charm", 0...9999, whole: true),
        .init("armor", -999...9999), .init("recovery", 0...9999),
        // The radius itself, as the pause screen shows it. The game starts everyone at 30.
        .init("magnet", 1...9999),
        // Factors: 1 is the character's normal amount.
        .init("might", 0.1...100), .init("area", 0.1...50), .init("projectileSpeed", 0.1...50),
        .init("duration", 0.1...50), .init("cooldown", 0.01...5), .init("moveSpeed", 0.1...20),
        .init("luck", 0...100), .init("growth", 0.1...100),
        .init("greed", 0.1...100), .init("curse", 0...100), .init("defang", 0...1),
    ]
    static let profile: [Self] = [
        .init("coins", 0...999_999_999_999, whole: true), .init("adventureStars", 0...999_999, whole: true),
    ]

    /// The game keeps most of these in single precision. Small ones are shown
    /// as the shortest number that is the same Float, large ones exactly.
    func reading(_ raw: Double) -> BackendValue {
        if whole { return Int64(exactly: raw.rounded(.towardZero)).map(BackendValue.integer) ?? .init(number: raw) }
        let single = Float(raw)
        return BackendValue(number: abs(single) < 16_777_216 ? Double("\(single)") ?? raw : Double(single))
    }
}

/// Shows the game's readings and catalog on the page. Lists stay browsable
/// without a game; actions carry the run or profile they were shown for.
enum VampireSurvivorsProjection {
    static let runActions = [
        "triggerLevelUp", "triggerVacuum", "clearEnemies", "triggerGoldFever",
        "triggerGoldFinger", "openMerchant", "openArcanaSelection", "openSurvarotSelection",
    ]
    static let chests = ["normal", "evolution"]

    static func project(_ state: inout WorkbenchState, status: VampireSurvivorsNativeStatus?,
                        writable: Bool, catalog: VampireSurvivorsCatalog) {
        func issue(_ missing: String) -> WorkbenchState.Text {
            .init("vampireSurvivors.issue." + (!state.connected ? "offline"
                : status?.isOnline == false ? missing : "onlineDisabled"))
        }
        let runIssue = issue("runRequired"), profileIssue = issue("profileRequired")
        let run = state.connected ? status?.run : nil, profile = state.connected ? status?.profile : nil
        let editable = writable && status?.offlinePlay == true
        let runBinding: BackendFields? = editable ? run.map { ["runOwner": .string($0.owner)] } : nil
        let profileBinding: BackendFields? = editable ? profile.map { ["profileOwner": .string($0.owner)] } : nil

        func values(_ rows: [VampireSurvivorsValue], _ readings: [String: Double]?, _ binding: BackendFields?,
                    _ issue: WorkbenchState.Text) {
            for row in rows {
                let value = readings?[row.id].map(row.reading)
                // A value without a reading has nothing to change.
                let usable = value != nil && (binding != nil || row.bounds == nil)
                state.controls[row.id] = .init(value: value, issue: usable ? nil : issue,
                                               binding: usable && row.bounds != nil ? binding : nil)
            }
        }
        values(VampireSurvivorsValue.run, run?.values, runBinding, runIssue)
        values(VampireSurvivorsValue.profile, profile?.values, profileBinding, profileIssue)

        func actions(_ ids: [String], _ binding: BackendFields?, _ issue: WorkbenchState.Text) {
            for id in ids { state.controls[id] = .init(issue: binding == nil ? issue : nil, binding: binding) }
        }
        actions(runActions + ["spawnTreasureChest", "spawnPickup", "triggerRandomEvent", "acquireEquipment", "grantArcana"],
                runBinding, runIssue)
        actions(["maxAllPowerUps"] + VampireSurvivorsCatalog.unlockCategories.map { "unlockAll" + $0.capitalized },
                profileBinding, profileIssue)

        let eggs = profile?.eggs ?? [:], ranks = profile?.powerUps ?? [:]
        state.lists = catalog.lists
        for index in state.lists!["characters"]!.indices {
            guard let count = eggs[state.lists!["characters"]![index].id] else { continue }
            // The game counts eggs in single precision, and not always in whole ones.
            let shown = Int64(exactly: count).map(String.init) ?? "\(Float(count))"
            state.lists!["characters"]![index].detail = [.init("vampireSurvivors.detail.eggs", arguments: [shown])]
        }
        state.controls["chestKind"] = .init(choices: chests.map {
            .init(id: $0, title: .init("vampireSurvivors.chest." + $0))
        }, selected: .string(chests[0]))
        state.controls["pickupChoice"] = .init(list: "pickups", selected: .string("ROAST"))
        state.controls["eventChoice"] = .init(list: "events", selected: .string("CANDYBOX"))
        state.controls["acquireItem"] = .init(list: "equipment", selected: .string("WHIP"))
        state.controls["acquireLevel"] = .init(selected: .integer(1))
        state.controls["arcanaChoice"] = .init(list: "arcanas", selected: .string("4"))

        func subjectActions(_ ids: [String], _ subjects: [String], _ binding: BackendFields?, _ issue: WorkbenchState.Text) {
            for id in ids {
                state.controls[id] = .init(issue: binding == nil ? issue : nil, binding: binding,
                                           allowedSubjects: binding == nil ? [] : subjects)
            }
        }

        let held = run?.equipment ?? []
        let heldIssue = runBinding != nil && held.isEmpty ? WorkbenchState.Text("vampireSurvivors.issue.noEquipment") : runIssue
        let heldBinding = held.isEmpty ? nil : runBinding
        let raisable = held.filter { $0.level < $0.maxLevel }.map(\.instance)
        // The game removes the first item of a type, never a later one.
        let removable = held.filter { item in
            held.first { $0.kind == item.kind && $0.id == item.id }?.instance == item.instance
        }.map(\.instance)
        state.controls["equippedItem"] = .init(choices: held.map { item in
            .init(id: item.instance, names: catalog.weaponNames(item.id),
                  detail: [.init("vampireSurvivors.detail.level", arguments: [String(item.level)])])
        }, selectionOwner: runBinding)
        // The game can only add levels: each one applies its own bonus.
        state.controls["equippedLevel"] = .init(variants: Dictionary(uniqueKeysWithValues: held.map { item in
            (item.instance, .init(value: .integer(Int64(item.level)), minimum: .integer(Int64(item.level)),
                                  ceiling: .integer(Int64(max(item.level, item.maxLevel)))))
        }))
        subjectActions(["setEquipmentLevel", "maxEquipmentLevel"], raisable, heldBinding, heldIssue)
        subjectActions(["removeEquipment"], removable, heldBinding, heldIssue)

        let powerUps = catalog.powerups.keys.sorted(), characters = catalog.characters.keys.sorted()
        state.controls["powerUpSubject"] = .init(list: "powerUps", selectionOwner: profileBinding)
        state.controls["powerUpRank"] = .init(variants: Dictionary(uniqueKeysWithValues: powerUps.map { id in
            (id, .init(value: profile?.powerUps == nil ? nil : .integer(Int64(ranks[id] ?? 0)),
                       minimum: .integer(0), ceiling: .integer(Int64(catalog.powerUpMaxRank(id)))))
        }))
        subjectActions(["setPowerUpRank"], powerUps, profileBinding, profileIssue)
        subjectActions(["maxPowerUpRank"], powerUps.filter { (ranks[$0] ?? 0) < catalog.powerUpMaxRank($0) },
                       profileBinding, profileIssue)

        state.controls["eggCharacter"] = .init(list: "characters", selectionOwner: profileBinding)
        state.controls["eggAddCount"] = .init(variants: Dictionary(uniqueKeysWithValues: characters.map {
            ($0, .init(selected: .integer(100)))
        }))
        subjectActions(["addGoldenEggs"], characters, profileBinding, profileIssue)
        subjectActions(["clearCharacterEggs"], characters.filter { eggs[$0] != nil }, profileBinding, profileIssue)

        let categories = VampireSurvivorsCatalog.unlockCategories
        state.controls["unlockCategory"] = .init(choices: categories.map {
            .init(id: $0, title: .init("vampireSurvivors.unlockCategory." + $0))
        }, selected: .string(categories[0]))
        state.controls["unlockTarget"] = .init(variants: Dictionary(uniqueKeysWithValues: categories.map {
            ($0, .init(list: $0 == "weapons" ? "equipment" : $0))
        }))
        subjectActions(["unlockSingle"], Set(categories.flatMap { catalog.unlockable($0)!.keys }).sorted(),
                       profileBinding, profileIssue)
    }
}
