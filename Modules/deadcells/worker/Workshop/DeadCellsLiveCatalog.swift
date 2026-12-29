import CoreFoundation
import Foundation

/// Pure CastleDB catalog projection. No game session, writes or target operations.
struct DeadCellsLiveCatalog {
    typealias Rows = [String: [[String: Any]]]
    typealias Languages = [String: [String: String]]
    private typealias Row = [String: Any]

    struct Choice: Encodable, Equatable {
        let id: String
        let title: String
        let names: [String: String]
        let category: String?

        fileprivate func categorized(_ category: String) -> Choice {
            Choice(id: id, title: title, names: names, category: category)
        }
    }

    struct Level: Encodable {
        let choice: Choice
        let dlc: String?
        let exits: [String]
    }

    struct Equipment: Encodable {
        let choice: Choice
        let dlc: String?
    }

    struct Mutation: Encodable {
        let choice: Choice
        let canAdd: Bool
    }

    struct Outfit: Encodable {
        let cosmetic: Equipment
        let hasHead: Bool
        let onlyDefaultHead: Bool
        let incompatibleHeads: Set<String>

        fileprivate func accepts(_ head: String) -> Bool {
            !incompatibleHeads.contains(head) && (!onlyDefaultHead || head == "BaseFlame")
        }
    }

    struct WardrobeWitness {
        let generation: Int
        let outfitID: String
        let headID: String
    }

    struct WardrobeSelection: Encodable {
        let generation: Int
        let currentID: String
        let current: Choice?
        let choices: [Choice]
    }

    let levels: [String: Level]
    let items: [String: Choice]
    let mutations: [Mutation]
    let affixes: [String: Choice]
    let equipment: [Equipment]
    let outfits: [Outfit]
    let heads: [Equipment]
    let discoverableBlueprints: [Choice]
    let legendaryCandidates: Set<String>
    let rangedWeapons: Set<String>

    // Same stock-build allowlist as DISCOVERABLE_*_BLUEPRINTS. Its order is
    // preserved; item names and current drop witnesses still come from CastleDB.
    private static let gearBlueprints = [
        "Anathema", "BarrelLauncher", "CupidityDagger", "HeavyAxe", "IceShield", "Misericord",
        "MoneyShooter", "OilSword", "SpikedBoots", "Tombstone", "Whip",
    ]
    private static let outfitBlueprints = [
        "GuillainThief", "PrisonerCrossbowMan", "PrisonerKamikaze", "PrisonerSkeleton",
    ]
    private static let dualTags: Set<String> = ["DualWeaponBase", "DualWeaponOffhand"]

    init(rows: Rows, names: Languages) {
        var levels = [String: Level]()
        for row in rows["level", default: []] {
            guard let choice = Self.choice(row, labelKey: "name", names: names) else { continue }
            levels[choice.id] = Level(choice: choice, dlc: row["dlc"] as? String,
                                      exits: (row["nextLevels"] as? [Row] ?? []).compactMap { $0["level"] as? String })
        }
        self.levels = levels

        var items = [String: Choice]()
        var itemOrder = [String]()
        var mutations = [String: Mutation]()
        var equipment = [String: Equipment]()
        var cosmetics = [String: (group: Int, entry: Equipment)]()
        var legendary = Set<String>(), ranged = Set<String>()
        for row in rows["item", default: []] {
            guard let choice = Self.choice(row, labelKey: "name", names: names) else { continue }
            let id = choice.id
            if items.updateValue(choice, forKey: id) == nil { itemOrder.append(id) }
            guard let group = row["group"] as? Int else { continue }
            let tags = Self.tags(row)
            let dlc = row["dlc"] as? String
            if group == 5 && tags.contains("Ranged") { ranged.insert(id) }
            if (0...6).contains(group) && tags.isDisjoint(with: Self.dualTags) {
                if Self.isTrue(row["droppable"]) {
                    equipment[id] = Equipment(choice: choice.categorized(group >= 4 ? "weapon" : "skill"), dlc: dlc)
                }
                let props = row["commonProps"] as? Row ?? [:]
                if !Self.hasValue(props["legendaryForm"]) && tags.isDisjoint(with: ["NoAffix", "RustyItem"]) {
                    legendary.insert(id)
                }
            }
            if group == 12 {
                let tier = (row["tier1"] as? String ?? "").lowercased()
                let category = switch tier {
                case "tactic", "tactical": "tactics"
                case "": "general"
                default: tier
                }
                mutations[id] = Mutation(choice: choice.categorized(category),
                                         canAdd: !id.hasSuffix("Depleted") && !tags.contains("Deprecated"))
            }
            if (13...14).contains(group) && !tags.contains("Deprecated") {
                cosmetics[id] = (group, Equipment(choice: choice, dlc: dlc))
            }
        }
        self.items = items
        self.mutations = itemOrder.compactMap { mutations[$0] }
        self.equipment = itemOrder.compactMap { equipment[$0] }
        self.legendaryCandidates = legendary
        self.rangedWeapons = ranged

        let affixGroups = ["stats", "traits", "common", "rare", "legendary"]
        var affixes = [String: Choice]()
        for row in rows["affix", default: []] {
            guard let group = row["group"] as? Int, affixGroups.indices.contains(group),
                  let choice = Self.choice(row, labelKey: "desc", names: names, props: row["props"] as? Row ?? [:])
            else { continue }
            affixes[choice.id] = choice.categorized(affixGroups[group])
        }
        self.affixes = affixes

        let skins = rows["skin", default: []]
        var outfits = [String: Outfit]()
        var outfitOrder = [String]()
        for row in skins where row["group"] as? Int == 1 {
            guard let id = row["item"] as? String, let cosmetic = cosmetics[id], cosmetic.group == 13 else { continue }
            let incompatible = (row["incompatibleHeads"] as? [Row] ?? []).compactMap { $0["head"] as? String }
            let outfit = Outfit(cosmetic: cosmetic.entry, hasHead: Self.isTrue(row["head"]),
                                onlyDefaultHead: Self.isTrue(row["onlyDefaultHead"]), incompatibleHeads: Set(incompatible))
            if outfits.updateValue(outfit, forKey: id) == nil { outfitOrder.append(id) }
        }
        self.outfits = outfitOrder.compactMap { outfits[$0] }
        var seenHeads = Set<String>()
        self.heads = rows["customHead", default: []].compactMap { row in
            guard let id = row["item"] as? String, let cosmetic = cosmetics[id], cosmetic.group == 14,
                  seenHeads.insert(id).inserted else { return nil }
            return cosmetic.entry
        }

        self.discoverableBlueprints = Self.discovery(rows: rows, items: items)
    }

    func exitChoices(from level: String, ownedDLC: Set<String>) -> [Choice] {
        var seen = Set<String>()
        return (levels[level]?.exits ?? []).compactMap { id in
            guard seen.insert(id).inserted, let exit = levels[id], Self.owns(exit.dlc, ownedDLC) else { return nil }
            return exit.choice
        }
    }

    func wardrobeChoices(witness: WardrobeWitness?, ownedDLC: Set<String>, head: Bool) -> WardrobeSelection? {
        guard let witness, let current = outfits.first(where: { $0.cosmetic.choice.id == witness.outfitID }),
              !head || current.hasHead else { return nil }
        let currentID = head ? witness.headID : witness.outfitID
        let compatible = head
            ? heads.filter { current.accepts($0.choice.id) }
            : outfits.filter { $0.accepts(witness.headID) }.map(\.cosmetic)
        let choices = compatible.filter { Self.owns($0.dlc, ownedDLC) }.map(\.choice)
        return WardrobeSelection(generation: witness.generation, currentID: currentID,
                                 current: items[currentID], choices: choices)
    }

    private static func discovery(rows: Rows, items: [String: Choice]) -> [Choice] {
        var chances = [String: Double]()
        for row in rows["blueprintDrop", default: []] {
            if let id = row["id"] as? String, let chance = row["chance"] as? Double { chances[id] = chance }
        }
        var sources = Set<String>()
        for mob in rows["mob", default: []] {
            guard isTrue(mob["active"]), let group = mob["group"] as? Int, (0...3).contains(group),
                  !hasValue(mob["dlc"]) else { continue }
            for drop in mob["blueprints"] as? [Row] ?? [] {
                guard let item = drop["item"] as? String, drop["minDifficulty"] as? Int == 0,
                      let rarity = drop["rarity"] as? String, let chance = chances[rarity],
                      chance > 0 && chance < 1 else { continue }
                sources.insert(item)
            }
        }
        let skinned = Set(rows["skin", default: []].compactMap { $0["item"] as? String })
        let outfitIDs = Set(outfitBlueprints)
        let gearIDs = Set(gearBlueprints)
        let excluded = dualTags.union([
            "AutoUnlocked", "Deprecated", "FlawlessBlueprint", "NeedManualUnlock", "UnlockInPublicEvent",
        ])
        var eligible = Set<String>()
        for row in rows["item", default: []] {
            guard let id = row["id"] as? String, sources.contains(id), let group = row["group"] as? Int,
                  gearIDs.contains(id) && (4...6).contains(group)
                    || outfitIDs.contains(id) && group == 13 && skinned.contains(id),
                  isTrue(row["droppable"]), !hasValue(row["dlc"]), let cost = row["cellCost"] as? Double, cost > 0,
                  tags(row).isDisjoint(with: excluded) else { continue }
            let props = row["commonProps"] as? Row ?? [:]
            if !props.keys.contains(where: { $0.hasPrefix("req") || $0 == "item" }) { eligible.insert(id) }
        }
        return (gearBlueprints + outfitBlueprints).compactMap {
            eligible.contains($0) ? items[$0]?.categorized(outfitIDs.contains($0) ? "outfit" : "gear") : nil
        }
    }

    private static func choice(_ row: Row, labelKey: String, names: Languages, props: Row = [:]) -> Choice? {
        guard let id = row["id"] as? String, let label = row[labelKey] as? String,
              labelKey == "desc" || !label.isEmpty else { return nil }
        var localized = names.compactMapValues { $0[label].map { render($0, props: props) } }
        let title = localized["en"] ?? render(label, props: props)
        localized["en"] = title
        return Choice(id: id, title: title, names: localized, category: nil)
    }

    private static func render(_ label: String, props: Row) -> String {
        let text = label.replacing(#/::([+*\w]+)::([%％])?/#) { match in
            let key = String(match.1.drop(while: { $0 == "+" }))
            let suffix = String(match.2 ?? "")
            let raw = props[key]
            let values: [Any] = (raw as? [Any]) ?? raw.map { [$0] } ?? []
            let numbers = values.compactMap { $0 as? NSNumber }.filter { CFGetTypeID($0) != CFBooleanGetTypeID() }
            if !numbers.isEmpty && numbers.count == values.count {
                let scale = suffix.isEmpty ? 1.0 : 100.0
                return numbers.map { String(format: "%g", $0.doubleValue * scale) }.joined(separator: "–") + suffix
            }
            return (raw as? String ?? "…") + suffix
        }
        return text.replacing(#/\{([^{}@]+)@[^{}]+\}/#, with: { String($0.1) })
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func tags(_ row: Row) -> Set<String> {
        Set((row["tags"] as? [Row] ?? []).compactMap { $0["tag"] as? String })
    }

    private static func owns(_ dlc: String?, _ ownedDLC: Set<String>) -> Bool {
        guard let dlc, !dlc.isEmpty else { return true }
        return ownedDLC.contains(dlc)
    }

    private static func isTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    private static func hasValue(_ value: Any?) -> Bool {
        switch value {
        case let text as String: return !text.isEmpty
        case let number as NSNumber: return number.doubleValue != 0
        case let values as [Any]: return !values.isEmpty
        case let values as Row: return !values.isEmpty
        default: return false
        }
    }
}
