import Foundation

/// Projects live native state + browsable official catalogs onto `WorkbenchState`
/// and validates every live command request against exact declared bounds & owners.
enum VampireSurvivorsProjection {
    private static let runFloatBounds: [String: ClosedRange<Double>] = [
        "health": 1...9_999_999,
        "maxHealth": 1...9_999_999,
        "xp": 0...999_999_999,
    ]

    private static let runIntBounds: [String: ClosedRange<Int64>] = [
        "level": 1...999_999,
        "stageTime": 0...999_999,
        "runCoins": 0...999_999_999_999,
        "revivals": 0...999,
        "rerolls": 0...999,
        "skips": 0...999,
        "banishes": 0...999,
        "maxWeaponSlots": 1...20,
        "maxPassiveSlots": 1...20,
    ]

    private static let profileIntBounds: [String: ClosedRange<Int64>] = [
        "coins": 0...999_999_999_999,
        "adventureStars": 0...999_999,
    ]

    private static let statPercentBounds: [String: ClosedRange<Int>] = [
        "might": 10...10000, "area": 10...5000, "projectileSpeed": 10...5000, "duration": 10...5000,
        "cooldown": 1...500, "moveSpeed": 10...2000, "magnet": 10...10000, "luck": 0...10000,
        "growth": 10...10000, "greed": 10...10000, "curse": 0...10000, "defang": 0...100,
    ]

    private static let statScalarBounds: [String: (ClosedRange<Double>, whole: Bool)] = [
        "amount": (0...99, true),
        "armor": (-999...9999, false),
        "recovery": (0...9999, false),
        "charm": (0...9999, true),
    ]

    private static let allowedRunActions: Set<String> = [
        "triggerLevelUp", "triggerVacuum", "clearEnemies", "triggerGoldFever",
        "triggerGoldFinger", "openMerchant", "openArcanaSelection", "openSurvarotSelection",
    ]

    private static let allowedBulkOps: Set<String> = [
        "maxAllPowerUps", "unlockAllCharacters", "unlockAllStages",
        "unlockAllArcanas", "unlockAllCollection", "unlockAllSecrets",
    ]

    private static let allowedUnlockCategories: [String] = [
        "characters", "stages", "weapons", "arcanas", "secrets", "collection",
    ]

    private struct GenericProof: Codable {
        let method: String
        let packet: String
    }

    static func project(_ state: inout WorkbenchState, status: VampireSurvivorsNativeStatus?,
                        writable: Bool, catalog: VampireSurvivorsCatalog) {
        let connected = state.connected
        let onlineBlocked = status?.isOnline == true
        let offlineIssue = WorkbenchState.Text("vampireSurvivors.issue.offline")
        let runIssue = WorkbenchState.Text(onlineBlocked ? "vampireSurvivors.issue.onlineDisabled"
            : (connected ? "vampireSurvivors.issue.runRequired" : "vampireSurvivors.issue.offline"))
        let profileIssue = WorkbenchState.Text(onlineBlocked ? "vampireSurvivors.issue.onlineDisabled"
            : (connected ? "vampireSurvivors.issue.profileRequired" : "vampireSurvivors.issue.offline"))

        let run = connected && !onlineBlocked ? status?.run : nil
        let profile = connected && !onlineBlocked ? status?.profile : nil
        let runBinding: BackendFields? = (writable && run != nil) ? ["runOwner": .string(run!.owner)] : nil
        let profileBinding: BackendFields? = (writable && profile != nil) ? ["profileOwner": .string(profile!.owner)] : nil

        func metric(_ id: String, value: BackendValue?, binding: BackendFields?, issue: WorkbenchState.Text) {
            state.controls[id] = .init(value: value, issue: binding == nil ? issue : nil, binding: binding)
        }

        // Primary & collapsed profile metrics
        metric("coins", value: profile.map { .integer(Int64($0.coins.rounded(.towardZero))) },
               binding: profileBinding, issue: profileIssue)
        metric("adventureStars", value: profile.map { .integer(Int64($0.adventureStars.rounded(.towardZero))) },
               binding: profileBinding, issue: profileIssue)

        // Primary & collapsed run metrics
        metric("health", value: run.map { BackendValue(number: $0.health) }, binding: runBinding, issue: runIssue)
        metric("maxHealth", value: run.map { BackendValue(number: $0.maxHealth) }, binding: runBinding, issue: runIssue)
        metric("level", value: run.map { .integer(Int64($0.level)) }, binding: runBinding, issue: runIssue)
        metric("stageTime", value: run.map { .integer(Int64($0.stageTime)) }, binding: runBinding, issue: runIssue)
        metric("xp", value: run.map { BackendValue(number: $0.xp) }, binding: runBinding, issue: runIssue)
        metric("runCoins", value: run.map { .integer(Int64($0.runCoins.rounded(.towardZero))) },
               binding: runBinding, issue: runIssue)
        state.controls["kills"] = .init(value: run.map { .integer(Int64($0.kills)) },
                                        issue: run == nil ? runIssue : nil)
        metric("revivals", value: run.map { .integer(Int64($0.revivals)) }, binding: runBinding, issue: runIssue)
        metric("rerolls", value: run.map { .integer(Int64($0.rerolls)) }, binding: runBinding, issue: runIssue)
        metric("skips", value: run.map { .integer(Int64($0.skips)) }, binding: runBinding, issue: runIssue)
        metric("banishes", value: run.map { .integer(Int64($0.banishes)) }, binding: runBinding, issue: runIssue)
        metric("maxWeaponSlots", value: run.map { .integer(Int64($0.maxWeaponSlots)) }, binding: runBinding, issue: runIssue)
        metric("maxPassiveSlots", value: run.map { .integer(Int64($0.maxPassiveSlots)) }, binding: runBinding, issue: runIssue)

        // 16 PlayerModifierStats cards
        let statValues: [(String, BackendValue?)] = [
            ("might", run.map { BackendValue(number: $0.might) }),
            ("area", run.map { BackendValue(number: $0.area) }),
            ("projectileSpeed", run.map { BackendValue(number: $0.projectileSpeed) }),
            ("duration", run.map { BackendValue(number: $0.duration) }),
            ("amount", run.map { .integer(Int64($0.amount)) }),
            ("cooldown", run.map { BackendValue(number: $0.cooldown) }),
            ("armor", run.map { BackendValue(number: $0.armor) }),
            ("recovery", run.map { BackendValue(number: $0.recovery) }),
            ("moveSpeed", run.map { BackendValue(number: $0.moveSpeed) }),
            ("magnet", run.map { BackendValue(number: $0.magnet) }),
            ("luck", run.map { BackendValue(number: $0.luck) }),
            ("growth", run.map { BackendValue(number: $0.growth) }),
            ("greed", run.map { BackendValue(number: $0.greed) }),
            ("curse", run.map { BackendValue(number: $0.curse) }),
            ("charm", run.map { .integer(Int64($0.charm)) }),
            ("defang", run.map { BackendValue(number: $0.defang) }),
        ]
        for (id, val) in statValues {
            metric(id, value: val, binding: runBinding, issue: runIssue)
        }

        // Run one-shot actions
        for actionID in allowedRunActions {
            state.controls[actionID] = .init(issue: runBinding == nil ? runIssue : nil, binding: runBinding)
        }

        // Shared browsable catalog lists (real game data, browsable offline while actions stay disabled)
        let weaponChoices = catalog.weapons.keys.sorted().map { catalog.weaponChoice($0) }
        let arcanaChoices = catalog.arcanas.keys.sorted { lhs, rhs in
            if let a = Int(lhs), let b = Int(rhs) { return a < b }
            return lhs < rhs
        }.map { catalog.arcanaChoice($0) }
        let characterChoices = catalog.characters.keys.sorted().map { id in
            WorkbenchState.Choice(id: id, names: catalog.characters[id]?.names, help: catalog.characters[id]?.help)
        }
        let stageChoices = catalog.stages.keys.sorted().map { id in
            WorkbenchState.Choice(id: id, names: catalog.stages[id]?.names, help: catalog.stages[id]?.help)
        }
        let secretChoices = catalog.secrets.keys.sorted().map { id in
            WorkbenchState.Choice(id: id, names: catalog.secrets[id]?.names)
        }
        let powerUpChoices = catalog.powerups.keys.sorted().map { id in
            WorkbenchState.Choice(id: id, names: catalog.powerups[id]?.names, help: catalog.powerups[id]?.help)
        }
        let pickupChoices = VampireSurvivorsCatalog.curatedPickupIDs.map { catalog.pickupChoice($0) }
        let eventChoices = VampireSurvivorsCatalog.curatedEventIDs.map { catalog.eventChoice($0) }
        let chestChoices: [WorkbenchState.Choice] = [
            .init(id: "normal", title: .init("vampireSurvivors.chest.normal")),
            .init(id: "evolution", title: .init("vampireSurvivors.chest.evolution")),
            .init(id: "arcana", title: .init("vampireSurvivors.chest.arcana")),
        ]
        state.lists = [
            "equipment": weaponChoices,
            "arcanas": arcanaChoices,
            "characters": characterChoices,
            "stages": stageChoices,
            "secrets": secretChoices,
        ]

        // Spawners & Random Event
        state.controls["chestKind"] = .init(choices: chestChoices, selected: .string("normal"))
        state.controls["spawnTreasureChest"] = .init(issue: runBinding == nil ? runIssue : nil, binding: runBinding)
        state.controls["pickupChoice"] = .init(choices: pickupChoices, selected: .string("ROAST"))
        state.controls["spawnPickup"] = .init(issue: runBinding == nil ? runIssue : nil, binding: runBinding)
        state.controls["eventChoice"] = .init(choices: eventChoices, selected: .string("CANDYBOX"))
        state.controls["triggerRandomEvent"] = .init(issue: runBinding == nil ? runIssue : nil, binding: runBinding)

        // Force Next Level-Up Choice (latches with Cancel button while armed)
        let latchedItem = run?.forcedLevelUpItem
        state.controls["forceLevelUpChoice"] = .init(
            value: latchedItem.map { .string($0) },
            list: "equipment",
            selected: latchedItem == nil ? .string("WHIP") : nil,
            inputEnabled: latchedItem == nil
        )
        state.controls["forceLevelUpItem"] = .init(
            issue: runBinding == nil ? runIssue : nil,
            binding: runBinding,
            button: latchedItem != nil ? .init("vampireSurvivors.button.cancel") : nil,
            latched: latchedItem != nil ? true : nil
        )

        // Equipment Editor (live inventory only — empty when disconnected, never fabricated)
        let eqItems = run?.equipment ?? []
        let eqChoices = eqItems.map { item in
            WorkbenchState.Choice(
                id: item.instance,
                names: catalog.weaponNames(item.id),
                detail: [.init("vampireSurvivors.detail.level", arguments: [String(item.level)])]
            )
        }
        var eqVariants: [String: WorkbenchState.InputVariant] = [:]
        for item in eqItems {
            eqVariants[item.instance] = .init(
                value: .integer(Int64(item.level)),
                minimum: .integer(1),
                ceiling: .integer(Int64(max(item.maxLevel, item.level)))
            )
        }
        let eqIDs = eqItems.map(\.instance)
        let eqActionIssue: WorkbenchState.Text? = runBinding == nil ? runIssue
            : (eqItems.isEmpty ? .init("vampireSurvivors.issue.noEquipment") : nil)
        state.controls["equippedItem"] = .init(choices: eqChoices, selectionOwner: runBinding)
        state.controls["equippedLevel"] = .init(variants: eqVariants)
        for id in ["setEquipmentLevel", "maxEquipmentLevel", "removeEquipment"] {
            state.controls[id] = .init(issue: eqActionIssue, binding: eqActionIssue == nil ? runBinding : nil,
                                       allowedSubjects: eqActionIssue == nil ? eqIDs : [])
        }

        // Acquire Equipment & Arcana
        state.controls["acquireLevel"] = .init(selected: .integer(1))
        state.controls["acquireItem"] = .init(list: "equipment", selected: .string("WHIP"))
        state.controls["acquireEquipment"] = .init(issue: runBinding == nil ? runIssue : nil, binding: runBinding)
        state.controls["arcanaChoice"] = .init(list: "arcanas", selected: .string("4"))
        state.controls["grantArcana"] = .init(issue: runBinding == nil ? runIssue : nil, binding: runBinding)

        // PowerUp Editor (detached: empty subject choices when disconnected; connected: full PowerUps)
        if profileBinding != nil {
            var puVariants: [String: WorkbenchState.InputVariant] = [:]
            for id in catalog.powerups.keys {
                let maxR = catalog.powerUpMaxRank(id)
                puVariants[id] = .init(selected: .integer(Int64(maxR)), minimum: .integer(0), ceiling: .integer(Int64(maxR)))
            }
            let puIDs = powerUpChoices.map(\.id)
            state.controls["powerUpSubject"] = .init(choices: powerUpChoices, selectionOwner: profileBinding)
            state.controls["powerUpRank"] = .init(variants: puVariants)
            state.controls["setPowerUpRank"] = .init(binding: profileBinding, allowedSubjects: puIDs)
            state.controls["maxPowerUpRank"] = .init(binding: profileBinding, allowedSubjects: puIDs)
        } else {
            state.controls["powerUpSubject"] = .init(choices: [])
            state.controls["powerUpRank"] = .init(variants: [:])
            state.controls["setPowerUpRank"] = .init(issue: profileIssue, allowedSubjects: [])
            state.controls["maxPowerUpRank"] = .init(issue: profileIssue, allowedSubjects: [])
        }

        // Golden Egg Editor
        if profileBinding != nil {
            var eggVariants: [String: WorkbenchState.InputVariant] = [:]
            for id in catalog.characters.keys {
                eggVariants[id] = .init(selected: .integer(100), minimum: .integer(1), ceiling: .integer(1_000_000))
            }
            let charIDs = characterChoices.map(\.id)
            state.controls["eggCharacter"] = .init(list: "characters", selectionOwner: profileBinding)
            state.controls["eggAddCount"] = .init(variants: eggVariants)
            state.controls["addGoldenEggs"] = .init(binding: profileBinding, allowedSubjects: charIDs)
            state.controls["clearCharacterEggs"] = .init(binding: profileBinding, allowedSubjects: charIDs)
        } else {
            state.controls["eggCharacter"] = .init(choices: [])
            state.controls["eggAddCount"] = .init(variants: [:])
            state.controls["addGoldenEggs"] = .init(issue: profileIssue, allowedSubjects: [])
            state.controls["clearCharacterEggs"] = .init(issue: profileIssue, allowedSubjects: [])
        }

        // Unified Single-Item Unlock Editor
        if profileBinding != nil {
            let categoryChoices: [WorkbenchState.Choice] = allowedUnlockCategories.map {
                .init(id: $0, title: .init("vampireSurvivors.unlockCategory.\($0)"))
            }
            let targetVariants: [String: WorkbenchState.InputVariant] = [
                "characters": .init(list: "characters"),
                "stages": .init(list: "stages"),
                "weapons": .init(list: "equipment"),
                "arcanas": .init(list: "arcanas"),
                "secrets": .init(list: "secrets"),
                "collection": .init(list: "equipment"),
            ]
            let allTargets = Array(Set(characterChoices.map(\.id) + stageChoices.map(\.id)
                + weaponChoices.map(\.id) + arcanaChoices.map(\.id) + secretChoices.map(\.id)))
            state.controls["unlockCategory"] = .init(choices: categoryChoices, selected: .string("characters"))
            state.controls["unlockTarget"] = .init(variants: targetVariants)
            state.controls["unlockSingle"] = .init(binding: profileBinding, allowedSubjects: allTargets)
        } else {
            state.controls["unlockCategory"] = .init(choices: [])
            state.controls["unlockTarget"] = .init(variants: [:])
            state.controls["unlockSingle"] = .init(issue: profileIssue, allowedSubjects: [])
        }

        // Permanent Bulk Progression Actions
        for op in allowedBulkOps {
            state.controls[op] = .init(issue: profileBinding == nil ? profileIssue : nil, binding: profileBinding)
        }
        _ = offlineIssue
    }

    // MARK: - Strict Request Builders

    private static func requireOwner(_ key: String, in params: BackendFields) throws -> String {
        guard case .string(let owner) = params[key], VampireSurvivorsNativeStatus.validOwner(owner) else {
            throw WorkerFailure.invalid("Missing or invalid \(key).")
        }
        return owner
    }

    private static func makeSimpleMutation(method: String, packet: String,
                                           admits: @escaping (VampireSurvivorsNativeStatus) -> Bool) throws -> VampireSurvivorsMutation {
        let ctx = try JSONEncoder().encode(GenericProof(method: method, packet: packet))
        return VampireSurvivorsMutation(
            method: method,
            packet: Data(packet.utf8),
            proofContext: ctx,
            definiteRefusals: [-20: WorkerFailure("not_ready", "host.backend.error.operationFailed")],
            admits: admits,
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(VampireSurvivorsNativeReceipt.self, from: data),
                      receipt.confirmed, let status = receipt.status, status.consistent else { return nil }
                return .init(status: status, proof: ["method": method, "packet": packet])
            }
        )
    }

    static func mutation(for command: SelectedWorkerCommand, params: BackendFields,
                         catalog: VampireSurvivorsCatalog) throws -> VampireSurvivorsMutation {
        switch command {
        case .setRunValue:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "field", "value"],
                  case .string(let field) = params["field"] else {
                throw WorkerFailure.invalid("Invalid run value parameters.")
            }
            let encodedVal: String
            if let bounds = runFloatBounds[field] {
                guard let n = params["value"]?.number, n.isFinite, bounds.contains(n) else {
                    throw WorkerFailure.invalid("Run value outside bounds.")
                }
                encodedVal = String(n)
            } else if let bounds = runIntBounds[field] {
                guard let n = params["value"]?.number, n.isFinite,
                      let iv = Int64(exactly: n), bounds.contains(iv) else {
                    throw WorkerFailure.invalid("Run integer value outside bounds.")
                }
                encodedVal = String(iv)
            } else {
                throw WorkerFailure.invalid("Unknown run value field.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "run_value:\(owner):\(field):\(encodedVal)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .setProfileValue:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "field", "value"],
                  case .string(let field) = params["field"],
                  let bounds = profileIntBounds[field],
                  let n = params["value"]?.number, n.isFinite,
                  let iv = Int64(exactly: n), bounds.contains(iv) else {
                throw WorkerFailure.invalid("Invalid profile value parameters.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "profile_value:\(owner):\(field):\(iv)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        case .setPlayerStat:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "stat", "value"],
                  case .string(let stat) = params["stat"] else {
                throw WorkerFailure.invalid("Invalid stat parameters.")
            }
            let encodedVal: String
            if let bounds = statPercentBounds[stat] {
                let pts = try VampireSurvivorsSettings.parsePercentPoints(params["value"], in: bounds)
                encodedVal = String(Double(pts) / 100.0)
            } else if let (bounds, whole) = statScalarBounds[stat] {
                guard let n = params["value"]?.number, n.isFinite, bounds.contains(n),
                      (!whole || n.rounded() == n) else {
                    throw WorkerFailure.invalid("Stat value outside bounds.")
                }
                encodedVal = whole ? String(Int64(n)) : String(n)
            } else {
                throw WorkerFailure.invalid("Unknown stat name.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "player_stat:\(owner):\(stat):\(encodedVal)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .runAction:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "action"],
                  case .string(let act) = params["action"], allowedRunActions.contains(act) else {
                throw WorkerFailure.invalid("Invalid run action.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "run_action:\(owner):\(act)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .spawnTreasure:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "chest"],
                  case .string(let chest) = params["chest"],
                  ["normal", "evolution", "arcana"].contains(chest) else {
                throw WorkerFailure.invalid("Invalid chest kind.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "spawn_treasure:\(owner):\(chest)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .spawnPickup:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "pickup"],
                  case .string(let pickup) = params["pickup"], catalog.pickups[pickup] != nil else {
                throw WorkerFailure.invalid("Invalid pickup.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "spawn_pickup:\(owner):\(pickup)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .triggerRandomEvent:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "event"],
                  case .string(let ev) = params["event"], VampireSurvivorsCatalog.curatedEventIDs.contains(ev) else {
                throw WorkerFailure.invalid("Invalid random event.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "trigger_random_event:\(owner):\(ev)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .forceLevelUp:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "item"],
                  case .string(let item) = params["item"],
                  item == "CLEAR" || catalog.weapons[item] != nil else {
                throw WorkerFailure.invalid("Invalid force level-up item.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "force_level_up:\(owner):\(item)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .setEquipmentLevel:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "instance", "level"],
                  case .string(let inst) = params["instance"],
                  let lv = params["level"]?.number, let iv = Int(exactly: lv), (1...99).contains(iv),
                  inst.split(separator: ":").count == 3 else {
                throw WorkerFailure.invalid("Invalid equipment level request.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "set_equipment_level:\(owner):\(inst):\(iv)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .maxEquipmentLevel, .removeEquipment:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "instance"],
                  case .string(let inst) = params["instance"],
                  inst.split(separator: ":").count == 3 else {
                throw WorkerFailure.invalid("Invalid equipment instance.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "\(command.rawValue):\(owner):\(inst)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .acquireEquipment:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "item", "level"],
                  case .string(let item) = params["item"], catalog.weapons[item] != nil,
                  let lv = params["level"]?.number, let iv = Int(exactly: lv), (1...8).contains(iv) else {
                throw WorkerFailure.invalid("Invalid equipment acquisition parameters.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "acquire_equipment:\(owner):\(item):\(iv)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .grantArcana:
            let owner = try requireOwner("runOwner", in: params)
            guard Set(params.keys) == ["runOwner", "arcana"],
                  case .string(let arc) = params["arcana"], catalog.arcanas[arc] != nil else {
                throw WorkerFailure.invalid("Invalid Arcana choice.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "grant_arcana:\(owner):\(arc)") {
                $0.runtimeReady && $0.isOnline != true && $0.run?.owner == owner
            }

        case .setPowerupRank:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "powerup", "rank"],
                  case .string(let pu) = params["powerup"], catalog.powerups[pu] != nil,
                  let r = params["rank"]?.number, let iv = Int(exactly: r),
                  (0...catalog.powerUpMaxRank(pu)).contains(iv) else {
                throw WorkerFailure.invalid("Invalid PowerUp rank request.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "set_powerup_rank:\(owner):\(pu):\(iv)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        case .maxPowerupRank:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "powerup"],
                  case .string(let pu) = params["powerup"], catalog.powerups[pu] != nil else {
                throw WorkerFailure.invalid("Invalid PowerUp selection.")
            }
            let maxR = catalog.powerUpMaxRank(pu)
            return try makeSimpleMutation(method: command.rawValue, packet: "max_powerup_rank:\(owner):\(pu):\(maxR)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        case .addGoldenEggs:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "character", "amount"],
                  case .string(let ch) = params["character"], catalog.characters[ch] != nil,
                  let amt = params["amount"]?.number, let iv = Int(exactly: amt),
                  (1...1_000_000).contains(iv) else {
                throw WorkerFailure.invalid("Invalid Golden Egg amount.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "add_golden_eggs:\(owner):\(ch):\(iv)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        case .clearCharacterEggs:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "character"],
                  case .string(let ch) = params["character"], catalog.characters[ch] != nil else {
                throw WorkerFailure.invalid("Invalid character selection.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "clear_character_eggs:\(owner):\(ch)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        case .unlockSingle:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "category", "target"],
                  case .string(let cat) = params["category"], allowedUnlockCategories.contains(cat),
                  case .string(let tgt) = params["target"], !tgt.isEmpty, !tgt.contains(":") else {
                throw WorkerFailure.invalid("Invalid unlock parameters.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "unlock_single:\(owner):\(cat):\(tgt)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        case .bulkProgression:
            let owner = try requireOwner("profileOwner", in: params)
            guard Set(params.keys) == ["profileOwner", "operation"],
                  case .string(let op) = params["operation"], allowedBulkOps.contains(op) else {
                throw WorkerFailure.invalid("Invalid bulk progression operation.")
            }
            return try makeSimpleMutation(method: command.rawValue, packet: "bulk_progression:\(owner):\(op)") {
                $0.runtimeReady && $0.isOnline != true && $0.profile?.owner == owner
            }

        default:
            throw WorkerFailure.invalid("Unsupported live command.")
        }
    }

    static func recoveryMutation(method: String, context: Data) -> VampireSurvivorsMutation? {
        guard let proof = try? JSONDecoder().decode(GenericProof.self, from: context),
              proof.method == method else { return nil }
        return try? makeSimpleMutation(method: method, packet: proof.packet, admits: { $0.runtimeReady })
    }
}
