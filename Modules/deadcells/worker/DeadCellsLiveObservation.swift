import Foundation

/// One complete live observation produced by the Dead Cells runtime
/// overlay, decoded natively for the Direct route (backend/runtime/session.py
/// `_observation`). Only a complete, well-formed receipt for this command
/// sequence yields a value. Decoding a record does not confirm its outcome.
struct DeadCellsLiveObservation: Equatable {
    struct Row: Equatable {
        let field: DeadCellsLiveField
        let value: DeadCellsLiveValue
        let editable: Bool

        var json: [String: Any] {
            [
                "id": field.id, "category": field.category, "titleKey": field.titleKey,
                "nativeName": NSNull(), "kind": field.kind.rawValue,
                "minimum": field.minimum.map(\.json) ?? NSNull(), "maximum": field.maximum.map(\.json) ?? NSNull(),
                "value": value.json, "editable": editable,
            ]
        }
    }

    struct RuneGrant: Equatable {
        let id: String
        let available: Bool
        let owned: Bool
        let active: Bool
    }

    struct PermanentRunes: Equatable {
        let profileGeneration: Int
        let grants: [RuneGrant]
    }

    struct LoadoutItem: Equatable {
        let slot: String
        let token: Int
        let itemID: String
        let level: Int
        let affixes: [String]
        let inactiveAffixes: [String]
        let compatibleAffixes: [String]
        /// A legendary conversion also makes the item colorless and drops its quality.
        var isLegendary: Bool {
            affixes.contains("Legendary") && affixes.contains("Colorless") && !affixes.contains("QualityUp")
        }
    }

    /// The readback that must follow a Legendary conversion. The exact same
    /// predicate checks the immediate and retained receipts; the latter cannot
    /// rely on the lost worker's captured loadout.
    struct LegendaryProof: Codable, Equatable {
        struct Binding: Codable, Equatable {
            let slot: String
            let token: Int
            let itemID: String
            let level: Int

            init(_ item: LoadoutItem) {
                slot = item.slot
                token = item.token
                itemID = item.itemID
                level = item.level
            }
        }

        let runID: Int
        let selected: Binding
        let others: [Binding]

        init(runID: Int, selected: LoadoutItem, loadout: [LoadoutItem]) {
            self.runID = runID
            self.selected = Binding(selected)
            others = loadout.filter { $0.slot != selected.slot }.map(Binding.init)
        }

        func proves(_ observation: DeadCellsLiveObservation) -> Bool {
            guard observation.runID == runID,
                  let converted = observation.loadout.first(where: { $0.slot == selected.slot }),
                  Binding(converted) == selected, converted.isLegendary else { return false }
            return observation.loadout.filter { $0.slot != selected.slot }.map(Binding.init) == others
        }
    }

    struct Ammunition: Equatable {
        let current: Int
        let capacity: Int
        let token: Int
    }

    struct CollectorSelection: Equatable {
        let menuID: Int
        let id: String
        let cost: Int
        let investedCells: Int
        let unlocked: Bool
        let available: Bool
    }

    struct WardrobeWitness: Equatable {
        let generation: Int
        let outfitID: String
        let headID: String
    }

    struct Encounter: Equatable {
        let sceneID: Int
        let levelID: String
        let remainingEnemies: Int?
        let totalEnemies: Int?
        let mapRevealed: Bool
        let shopRerollAvailable: Bool
    }

    static let fieldCount = DeadCellsLiveFields.fields.count
    static let trailingCount = 14 + DeadCellsLiveFields.equipmentSlots.count
    static let tokenCount = 2 + fieldCount + trailingCount

    let sequence: UInt64
    let runID: Int
    let metricLocks: [String: Int]?
    let metricOwner: Int32?
    let rows: [Row]
    let permanentRunes: PermanentRunes
    let loadout: [LoadoutItem]
    let collectorSelection: CollectorSelection?
    let wardrobeWitness: WardrobeWitness?
    let ammunition: [String: Ammunition]
    let mutations: [String]
    let ownedDLC: [String]
    let encounter: Encounter
    let spawnedItem: String?
    let spawnedLevel: Int?
    let outcome: String
    let detail: String
    /// The discoverable blueprint IDs a status receipt or discovery receipt
    /// reported; the payload turns them into catalog choices.
    var blueprintDiscovery: [String]?

    /// Decode the fixed base and, for the current overlay, its typed lock trailer.
    init?(tokens: [String], sequence: UInt64) {
        if (Self.tokenCount + 1...Self.tokenCount + 2).contains(tokens.count) {
            guard let locks = DeadCellsMetricLocks.decode(tokens[Self.tokenCount]) else { return nil }
            metricLocks = locks
        } else {
            guard tokens.count == Self.tokenCount else { return nil }
            metricLocks = nil
        }
        if tokens.count == Self.tokenCount + 2 {
            guard let owner = DeadCellsLiveFields.metricOwner(tokens[Self.tokenCount + 1]) else { return nil }
            metricOwner = owner
        } else { metricOwner = nil }
        guard tokens[0] == String(sequence),
              let run = Int32(tokens[1]) else { return nil }
        guard tokens.allSatisfy(DeadCellsLiveReceipt.validToken) else { return nil }
        let fieldTokens = Array(tokens[2..<(2 + Self.fieldCount)])
        let trailing = Array(tokens[(2 + Self.fieldCount)...])
        var rows = [Row]()
        var runeValues = [String: DeadCellsLiveValue]()
        for (field, token) in zip(DeadCellsLiveFields.fields, fieldTokens) {
            // Malaise is "-" when the game holds no finite value.
            if ["heroInfection", "healings"].contains(field.id) && token == "-" { continue }
            guard let value = DeadCellsLiveValue(token, as: field.kind.valueKind) else { return nil }
            if DeadCellsLiveFields.runeStateIDs.contains(field.id) {
                runeValues[field.id] = value
            } else {
                rows.append(Row(field: field, value: value,
                                editable: DeadCellsLiveFields.editableFields.contains(field.id)))
            }
        }
        guard case .integer(let generation)? = runeValues["runeProfileGeneration"] else { return nil }
        var grants = [RuneGrant]()
        for rune in DeadCellsLiveFields.permanentRunes {
            func flag(_ key: String) -> Bool? {
                guard case .boolean(let value)? = runeValues["\(rune).\(key)"] else { return nil }
                return value
            }
            guard let available = flag("available"), let owned = flag("owned"), let active = flag("active") else {
                return nil
            }
            grants.append(RuneGrant(id: rune, available: available, owned: owned, active: active))
        }

        let item = trailing[0], level = trailing[1], outcome = trailing[2], detail = trailing[3]
        let biome = trailing[4], scene = trailing[5], remaining = trailing[6], total = trailing[7]
        let revealed = trailing[8], dlc = trailing[9], mutations = trailing[10]
        let slots = DeadCellsLiveFields.equipmentSlots
        let equipment = Array(trailing[11..<(11 + slots.count)])
        let shop = trailing[11 + slots.count], collector = trailing[12 + slots.count]
        let wardrobe = trailing[13 + slots.count]
        guard biome == "-" || Self.isIdentifier(biome), let sceneID = Int32(scene).map(Int.init),
              let mapRevealed = Self.boolean(revealed), let shopRerollAvailable = Self.boolean(shop),
              let mutationIDs = Self.identifiers(mutations), let dlcIDs = Self.identifiers(dlc) else { return nil }
        let remainingEnemies: Int?
        do { remainingEnemies = try Self.optionalInt(remaining) } catch { return nil }
        let totalEnemies: Int?
        do { totalEnemies = try Self.optionalInt(total) } catch { return nil }
        if let remainingEnemies, remainingEnemies < 0 { return nil }
        if let totalEnemies, totalEnemies < 0 { return nil }
        if let remainingEnemies, let totalEnemies, remainingEnemies <= totalEnemies {
            guard let kills = Int32(exactly: totalEnemies - remainingEnemies) else { return nil }
            rows.append(Row(field: DeadCellsLiveFields.areaKills, value: .integer(kills), editable: false))
        }

        var loadout = [LoadoutItem]()
        var ammunition = [String: Ammunition]()
        for (slot, raw) in zip(slots, equipment) {
            if raw == "-" { continue }
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            // Older records omit the optional seventh (compatible affix) component.
            guard (6...7).contains(parts.count), let token = Int(parts[0]),
                  Self.isIdentifier(parts[1]), let gearLevel = Int(parts[2]),
                  let affixes = Self.identifiers(parts[3]), let inactive = Self.identifiers(parts[4]),
                  let compatible = Self.identifiers(parts.count == 7 ? parts[6] : "-") else { return nil }
            if parts[5] != "-" {
                let magazine = parts[5].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                guard magazine.count == 2, let current = Int(magazine[0]), let capacity = Int(magazine[1]),
                      current >= 0, capacity >= 0 else {
                    return nil
                }
                ammunition[slot] = Ammunition(current: current, capacity: capacity, token: token)
            }
            loadout.append(LoadoutItem(
                slot: slot, token: token, itemID: parts[1], level: gearLevel,
                affixes: affixes, inactiveAffixes: inactive, compatibleAffixes: compatible))
        }

        var collectorSelection: CollectorSelection?
        if collector != "-" {
            let parts = collector.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 6, let menu = Int(parts[0]), menu >= 0, Self.isIdentifier(parts[1]),
                  let cost = Int(parts[2]), cost >= 0, let invested = Int(parts[3]), invested >= 0,
                  let unlocked = Self.boolean(parts[4]), let available = Self.boolean(parts[5]) else { return nil }
            collectorSelection = CollectorSelection(menuID: menu, id: parts[1], cost: cost, investedCells: invested,
                                                    unlocked: unlocked, available: available)
        }

        var wardrobeWitness: WardrobeWitness?
        if wardrobe != "-" {
            let parts = wardrobe.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let appearance = Int(parts[0]), 0 < appearance, appearance < 2_147_483_648,
                  Self.isIdentifier(parts[1]), Self.isIdentifier(parts[2]) else { return nil }
            wardrobeWitness = WardrobeWitness(generation: appearance, outfitID: parts[1], headID: parts[2])
        }

        let spawnedItem: String? = item == "-" ? nil : item
        var spawnedLevel: Int?
        if item == "-" {
            guard level == "-" || level == "0" else { return nil }
        } else {
            guard Self.isIdentifier(item), let value = Int(level) else { return nil }
            spawnedLevel = value
        }

        self.sequence = sequence
        runID = Int(run)
        self.rows = rows
        permanentRunes = PermanentRunes(profileGeneration: Int(generation), grants: grants)
        self.loadout = loadout
        self.collectorSelection = collectorSelection
        self.wardrobeWitness = wardrobeWitness
        self.ammunition = ammunition
        self.mutations = mutationIDs
        self.ownedDLC = dlcIDs
        encounter = Encounter(sceneID: sceneID, levelID: biome, remainingEnemies: remainingEnemies,
                              totalEnemies: totalEnemies, mapRevealed: mapRevealed,
                              shopRerollAvailable: shopRerollAvailable)
        self.spawnedItem = spawnedItem
        self.spawnedLevel = spawnedLevel
        self.outcome = outcome
        self.detail = detail
        blueprintDiscovery = nil
    }

    private static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value != "-" && !value.contains(",") && !value.contains(":")
    }

    /// Comma-separated identifiers may contain the documented "-" placeholder.
    private static func identifiers(_ raw: String) -> [String]? {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ $0 == "-" || isIdentifier($0) }) else { return nil }
        return parts.filter { $0 != "-" }
    }

    private enum MissingValue: Error { case invalid }

    private static func optionalInt(_ token: String) throws -> Int? {
        if token == "-" { return nil }
        guard let value = Int(token) else { throw MissingValue.invalid }
        return value
    }

    private static func boolean(_ token: String) -> Bool? {
        switch token {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    /// The observed value of one field row, nil when the row is absent.
    func fieldValue(_ id: String) -> DeadCellsLiveValue? {
        rows.first { $0.field.id == id }?.value
    }

    /// The comma-separated detail identifiers, dropping the "-" placeholder
    /// (the adapter's `_identifiers`).
    static func detailIdentifiers(_ raw: String) -> [String] {
        raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.isEmpty && $0 != "-" }
    }

    /// Only the normal status markers may produce a ready read snapshot.
    /// An opaque detail or a well-formed set of fields does not confirm an outcome.
    func confirmedJSON(pid: Int32) -> [String: Any]? {
        guard outcome == "-" || outcome == "blocked" else { return nil }
        return json(pid: pid)
    }

    /// The live state for a decoded receipt whose outcome the caller has
    /// already classified against the command it issued.
    func json(pid: Int32) -> [String: Any] {
        var live: [String: Any] = [
            "phase": "ready", "pid": Int(pid), "runId": runID,
            "rows": rows.map(\.json),
            "permanentRunes": [
                "profileGeneration": permanentRunes.profileGeneration,
                "grants": permanentRunes.grants.map {
                    ["id": $0.id, "available": $0.available, "owned": $0.owned, "active": $0.active] as [String: Any]
                },
            ],
            "loadout": loadout.map { item in
                [
                    "slot": item.slot, "token": item.token, "itemId": item.itemID, "level": item.level,
                    "affixes": item.affixes, "inactiveAffixes": item.inactiveAffixes,
                    "compatibleAffixes": item.compatibleAffixes,
                ] as [String: Any]
            },
            "collectorSelection": collectorSelection.map { selection -> Any in
                [
                    "menuID": selection.menuID, "id": selection.id, "cost": selection.cost,
                    "investedCells": selection.investedCells, "unlocked": selection.unlocked,
                    "available": selection.available,
                ] as [String: Any]
            } ?? NSNull(),
            "wardrobeWitness": wardrobeWitness.map { witness -> Any in
                ["generation": witness.generation, "outfitID": witness.outfitID, "headID": witness.headID]
            } ?? NSNull(),
            "ammunition": ammunition.mapValues {
                ["current": $0.current, "capacity": $0.capacity, "token": $0.token] as [String: Any]
            },
            "mutations": mutations,
            "ownedDlc": ownedDLC,
            "encounter": [
                "sceneId": encounter.sceneID, "levelId": encounter.levelID,
                "remainingEnemies": Self.optional(encounter.remainingEnemies),
                "totalEnemies": Self.optional(encounter.totalEnemies),
                "mapRevealed": encounter.mapRevealed,
                "shopRerollAvailable": encounter.shopRerollAvailable,
            ] as [String: Any],
            "spawnedItem": Self.optional(spawnedItem),
            "spawnedLevel": Self.optional(spawnedLevel),
        ]
        live["metricLocks"] = metricLocks
        live["metricOwner"] = metricOwner.map { Int($0) }
        if let blueprintDiscovery { live["blueprintDiscovery"] = ["choiceIDs": blueprintDiscovery] }
        return live
    }

    private static func optional(_ value: Any?) -> Any { value ?? NSNull() }
}

private extension DeadCellsLiveFieldKind {
    var valueKind: DeadCellsLiveValue.Kind {
        switch self {
        case .integer: return .integer
        case .number: return .number
        case .boolean: return .boolean
        }
    }
}

extension DeadCellsLiveObservation {
    /// The outcomes with which the overlay refuses an action, and their messages.
    static let refusals: [String: String] = [
        "stale_metric_owner": "staleRun", "stale_item": "staleItem", "stale_profile": "staleProfile", "stale_scene": "staleScene",
        "blocked": "actionUnavailable", "exit_unavailable": "exitUnavailable",
        "scroll_unavailable": "scrollUnavailable", "shop_unavailable": "shopUnavailable",
        "shop_restock_unavailable": "shopRestockUnavailable", "outfit_unavailable": "outfitUnavailable",
        "head_unavailable": "headUnavailable",
    ]

    /// Whether the overlay finished a plain value write. The values it reports
    /// say whether the game kept the change.
    var isPlainWrite: Bool { outcome == "blocked" || outcome == "-" }

    /// Whether an "ok" receipt contains the operation's successful readback.
    /// Legendary also needs the issued loadout, not merely some Legendary item.
    func reportsSuccess(of method: String, legendaryProof: LegendaryProof? = nil) -> Bool {
        switch method {
        case "live_complete_collector":
            guard let collectorSelection else { return false }
            return collectorSelection.unlocked && collectorSelection.investedCells == 0
                && detail == collectorSelection.id
        case "live_refresh_shop": return shopReroll != nil
        case "live_restock_shop": return ["1", "2", "3"].contains(detail)
        case "live_spawn_equipment":
            return spawnedItem != nil && spawnedLevel != nil && ["0", "1", "2", "3"].contains(detail)
        case "live_make_legendary": return legendaryProof?.proves(self) == true
        case "live_grant_rune": return permanentRunes.grants.contains { $0.owned && $0.active }
        case "live_outfit", "live_head": return wardrobeWitness != nil
        default: return true
        }
    }

    /// The merchant's previous and remaining rerolls, as a refresh reports them.
    var shopReroll: (previous: Int, remaining: Int)? {
        let parts = detail.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2, let previous = parts[0], let remaining = parts[1] else { return nil }
        return (previous, remaining)
    }

    /// Exact scope evidence for the newly guarded run metric mutations. It is
    /// proof context only, never replayable command data.
    struct MetricProof: Codable {
        let run: Int
        let owner: Int32
        let field: String
        let lockTarget: Int?
        let scalarTarget: DeadCellsLiveValue?
        let scalarLockTarget: Int?

        init(run: Int, owner: Int32, field: String, lockTarget: Int? = nil,
             scalarTarget: DeadCellsLiveValue? = nil, scalarLockTarget: Int? = nil) {
            self.run = run; self.owner = owner; self.field = field
            self.lockTarget = lockTarget; self.scalarTarget = scalarTarget; self.scalarLockTarget = scalarLockTarget
        }

        func proves(_ observation: DeadCellsLiveObservation) -> Bool {
            guard observation.runID == run else { return false }
            if observation.outcome == "stale_metric_owner" { return true }
            guard observation.metricOwner == owner, observation.fieldValue(field) != nil else { return false }
            if let lockTarget {
                if observation.outcome == "blocked" { return true }
                guard observation.outcome == "ok", observation.metricLocks?[field] == lockTarget else { return false }
                return lockTarget == 0 || DeadCellsMetricLocks.wire(field, observation.fieldValue(field)?.json) == lockTarget - 1
            }
            // A plain scalar outcome is not a success marker. Without the
            // expected effect (including an already armed fixed target), a
            // lost receipt cannot settle this mutation as confirmed.
            guard let scalarTarget, observation.isPlainWrite, observation.detail == "-",
                  let actual = observation.fieldValue(field),
                  let declaration = DeadCellsLiveFields.fields.first(where: { $0.id == field }),
                  actual.matches(scalarTarget, decimal: declaration.kind == .number) else { return false }
            return scalarLockTarget == nil || observation.metricLocks?[field] == scalarLockTarget
        }
    }

    /// A receipt must prove the selected effect, not just a successful-looking
    /// result for some other target. Persist only the evidence needed by the
    /// live verifier, never a replayable packet.
    struct ActionProof: Codable {
        let method: String
        let runID: Int
        let witness: Witness

        enum Witness: Codable {
            case nativeOutcome
            case revealMap
            case teleporters
            case mutation(id: String, added: Bool)
            case rune(profile: Int, ordinal: Int)
            case collector(profile: Int, menu: Int, id: String)
            case blueprint(profile: Int, id: String?)
            case ammunition(slot: String, token: Int, amount: Int)
            case affix(slot: String, token: Int, itemID: String, id: String, previousCount: Int, added: Bool)
            case wardrobe(head: Bool, id: String)
            case spawn(id: String, level: Int, quality: Int)
            case scalar(field: String, expected: DeadCellsLiveValue, expectedLock: Int?)
            case disable(includesLocks: Bool)
            case preferences(values: [String: DeadCellsLiveValue], locks: [String: Int]?)

            /// The same selected-effect predicate is applied on a live
            /// positive action and on recovery of its retained receipt.
            func check(_ next: DeadCellsLiveObservation) -> DeadCellsLiveVerdict? {
                let unavailable = WorkerFailure("action_unavailable", "deadcells.live.actionUnavailable")
                let staleItem = WorkerFailure("stale_item", "deadcells.live.staleItem")
                switch self {
                case .nativeOutcome: return nil
                case .revealMap:
                    return next.encounter.mapRevealed ? nil : .refused(unavailable)
                case .teleporters:
                    return Int(next.detail) != nil ? nil : .contradicted
                case .mutation(let id, let added):
                    return next.mutations.contains(id) == added ? nil : .refused(unavailable)
                case .rune(let profile, let ordinal):
                    guard next.permanentRunes.profileGeneration == profile,
                          next.permanentRunes.grants.indices.contains(ordinal) else { return .contradicted }
                    let grant = next.permanentRunes.grants[ordinal]
                    return grant.owned && grant.active ? nil : .contradicted
                case .collector(let profile, let menu, let id):
                    guard let after = next.collectorSelection, after.id == id, after.menuID == menu,
                          next.permanentRunes.profileGeneration == profile else { return .contradicted }
                    return nil
                case .blueprint(let profile, let id):
                    guard next.permanentRunes.profileGeneration == profile else { return .contradicted }
                    if let id { return next.detail == id ? nil : .contradicted }
                    let choices = DeadCellsLiveObservation.detailIdentifiers(next.detail)
                    guard choices.allSatisfy(DeadCellsLiveFields.discoverableBlueprints.contains) else {
                        return .refused(WorkerFailure("runtime_unavailable", "deadcells.live.waitingForRun"))
                    }
                    return nil
                case .ammunition(let slot, let token, let amount):
                    guard let actual = next.ammunition[slot], actual.token == token else { return .targetChanged(staleItem) }
                    return actual.current == amount ? nil : .targetChanged(WorkerFailure("blocked", "deadcells.live.actionUnavailable"))
                case .affix(let slot, let token, let itemID, let id, let previousCount, let added):
                    guard let current = next.loadout.first(where: { $0.slot == slot && $0.token == token }),
                          current.itemID == itemID else { return .targetChanged(staleItem) }
                    let count = (current.affixes + current.inactiveAffixes).filter { $0 == id }.count
                    return (added ? count > previousCount : count < previousCount) ? nil : .refused(unavailable)
                case .wardrobe(let head, let id):
                    guard let after = next.wardrobeWitness, (head ? after.headID : after.outfitID) == id else {
                        return .contradicted
                    }
                    return nil
                case .spawn(let id, let level, let quality):
                    return next.spawnedItem == id && next.spawnedLevel == level && next.detail == String(quality) ? nil : .contradicted
                case .scalar(let field, let expected, _):
                    guard plainPrerequisites(next), let actual = next.fieldValue(field),
                          let declaration = DeadCellsLiveFields.fields.first(where: { $0.id == field }),
                          actual.matches(expected, decimal: declaration.kind == .number) else { return .contradicted }
                    return nil
                case .disable:
                    guard plainPrerequisites(next), next.effectsReadBackAsCleared else { return .contradicted }
                    return nil
                case .preferences(let values, let locks):
                    guard values.allSatisfy({ field, expected in
                        let decimal = DeadCellsLiveFields.fields.first(where: { $0.id == field })?.kind == .number
                        return next.fieldValue(field)?.matches(expected, decimal: decimal) == true
                    }), locks?.allSatisfy({ next.metricLocks?[$0.key] == $0.value }) ?? true else {
                        return .contradicted
                    }
                    return nil
                }
            }

            /// Plain writes carry no successful-action token. Both readers
            /// require their typed shape and the exact lock trailer, if used.
            func plainPrerequisites(_ next: DeadCellsLiveObservation) -> Bool {
                guard next.isPlainWrite, next.detail == "-" else { return false }
                switch self {
                case .scalar(let field, _, let lock):
                    return lock == nil || next.metricLocks?[field] == lock
                case .disable(let includesLocks):
                    return !includesLocks || next.metricLocks != nil
                default: return false
                }
            }

            var plainWrite: Bool {
                switch self {
                case .scalar, .disable: return true
                default: return false
                }
            }
        }

        func proves(_ next: DeadCellsLiveObservation, method: String) -> Bool {
            guard self.method == method, next.runID == runID else { return false }
            if witness.plainWrite {
                return witness.check(next) == nil
            }
            if next.outcome != "ok" { return DeadCellsLiveObservation.refusals[next.outcome] != nil }
            return next.reportsSuccess(of: method) && witness.check(next) == nil
        }
    }

    private var effectsReadBackAsCleared: Bool {
        let toggleFields = DeadCellsLiveFields.preferenceFlags + ["extraJumpsOverridden"]
        let factors = ["gameSpeed", "movementSpeed", "damageMultiplier", "cellsMultiplier"]
        return metricLocks?.values.contains(where: { $0 > 0 }) != true &&
            toggleFields.allSatisfy { fieldValue($0) == .boolean(false) } &&
            factors.allSatisfy { fieldValue($0) == .number(1) || fieldValue($0) == .integer(1) } &&
            DeadCellsLiveFields.dropChances.allSatisfy { fieldValue($0) == .integer(-1) }
    }

    /// The record to journal for a lost worker's command, or nil when its
    /// receipt does not show how the command ended. "-" names no outcome, so it
    /// proves no action.
    static func provenRetainedReceipt(_ bytes: Data, method: String, requestID: String,
                                      sequence: UInt64, proofContext: Data? = nil) -> [String: Any]? {
        guard let text = String(validating: bytes, as: UTF8.self),
              let receipt = DeadCellsLiveReceipt(text, sequence: sequence),
              let observation = DeadCellsLiveObservation(tokens: receipt.rawTokens, sequence: sequence) else { return nil }
        if let proofContext, let proof = try? JSONDecoder().decode(ActionProof.self, from: proofContext) {
            guard proof.proves(observation, method: method) else { return nil }
            return ["method": method, "requestId": requestID, "ackSequence": sequence,
                    "runId": observation.runID, "outcome": observation.outcome]
        }
        if method == "live_set", let proofContext {
            guard let proof = try? JSONDecoder().decode(MetricProof.self, from: proofContext),
                  proof.proves(observation) else { return nil }
            return ["method": method, "requestId": requestID, "ackSequence": sequence,
                    "runId": observation.runID, "outcome": observation.outcome]
        }
        var legendaryProof: LegendaryProof?
        // A legacy keyed row can still prove a definite refusal. A positive
        // conversion must have the proof; when present it also fixes the run.
        if method == "live_make_legendary", let proofContext {
            guard let proof = try? JSONDecoder().decode(LegendaryProof.self, from: proofContext),
                  observation.runID == proof.runID else { return nil }
            legendaryProof = proof
        }
        let shown: Bool
        if method == "live_make_legendary" {
            shown = observation.outcome == "ok"
                ? observation.reportsSuccess(of: method, legendaryProof: legendaryProof)
                : refusals[observation.outcome] != nil
        } else {
            // A legacy keyed receipt can settle an explicitly reported
            // native refusal, never an unproven success or a plain write.
            guard proofContext == nil else { return nil }
            shown = method != "live_disable" && observation.outcome != "ok" &&
                (method != "live_set" || observation.outcome != "blocked") &&
                refusals[observation.outcome] != nil
        }
        guard shown else { return nil }
        return ["method": method, "requestId": requestID, "ackSequence": sequence, "runId": observation.runID,
                "outcome": observation.outcome]
    }
}
