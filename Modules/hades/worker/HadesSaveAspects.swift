import Foundation

/// Read the small semantic indexes once, without decoding the scene archive.
struct HadesSaveCatalog: Decodable {
    struct Aspect: Decodable {
        let index, maxRank: Int
        let startsUnlocked: Bool
        let trait: String
    }
    struct NativeIDs: Decodable {
        let characters, traits, diagnostics, quests, flags, cosmetics, chapters: Set<String>
        let codex: [String: Set<String>]
        let rooms, encounters, meta: Set<String>
    }
    let nativeIds: NativeIDs
    let mirrorRows: [[String]]
    let names: [String: [String: String]]
    let weaponOrder: [String]
    let weapons: [String: [Aspect]]

    static let shared = Result {
        let url = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("backend/save_catalog.json")
        let data = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard data.weaponOrder.count == data.weapons.count,
              Set(data.weaponOrder) == Set(data.weapons.keys) else { throw CocoaError(.fileReadCorruptFile) }
        for (weapon, aspects) in data.weapons {
            guard aspects.enumerated().allSatisfy({ $1.index == $0 + 1 }),
                  ([weapon] + aspects.map(\.trait)).allSatisfy({ key in
                      data.names[key]?["en"] != nil && data.names[key]?["zh-CN"] != nil
                  }) else { throw CocoaError(.fileReadCorruptFile) }
        }
        return data
    }
}

struct HadesSaveAspects {
    let file: HadesSaveDocument
    let catalog: HadesCatalog
    private static let empty = HadesLuaValue.table(arrayCount: 0, entries: [])

    static func owns(_ id: String) -> Bool {
        id.hasPrefix("aspectSelection:") || id.hasPrefix("aspectRank:")
    }

    private static func metadata(_ group: String, _ zh: Bool) -> SaveObject {
        ["group": group, "owner": zh ? "兵器形态选择" : "Selected weapon aspects",
         "operations": ["set"], "hasChildren": false,
         "warning": zh ? "修改下次装备使用的形态记录；当前挑战角色的兵器和效果可在下方单独编辑。"
                       : "Edits the aspect used on next equip. Current-run weapons and traits are separately editable below."]
    }

    func rows(_ language: String, ids: Set<String>? = nil) throws -> [SaveObject] {
        guard let state = file.values[0].child("GameState", missing: .none),
              let selections = state.child("LastWeaponUpgradeData", missing: Self.empty) else { return [] }
        let unlocks = state.child("WeaponUnlocks", missing: Self.empty)
        let data = try HadesSaveCatalog.shared.get()
        let zh = language == "zh-CN"
        var rows = [SaveObject]()
        for weapon in data.weaponOrder {
            let selector = "aspectSelection:" + weapon
            let prefix = "aspectRank:" + weapon + ":"
            if let ids, !ids.contains(selector), !ids.contains(where: { $0.hasPrefix(prefix) }) { continue }
            let key = HadesCatalogKey.text(Data(weapon.utf8))
            let one = HadesLuaValue.number(bits: 1.0.bitPattern)
            guard let last = selections.child(key, missing: Self.empty) else { continue }
            let selected: HadesLuaValue
            if case .table = last {
                guard let index = last.child("Index", missing: one) else { continue }
                selected = index
            } else { selected = one }
            let aspects = data.weapons[weapon]!
            let group = data.names[weapon]![language]!
            func row(_ id: String, _ name: String, _ english: String, _ value: HadesLuaValue) -> SaveObject {
                var item = Self.metadata(group, zh)
                item.merge(["id": id, "domain": "equipment", "name": name, "englishName": english,
                            "value": value.typed, "editable": true, "valueType": "number", "displayValue": value.display,
                            "ownerId": "weapon:" + weapon, "groupId": "weapon:" + weapon]) { _, field in field }
                if ids != nil { item["reviewUsesInput"] = true }
                return item
            }
            if ids?.contains(selector) != false {
                let english = data.names[weapon]!["en"]! + " · next-equip aspect"
                var item = row(selector, zh ? group + " · 下次装备形态" : english, english, selected)
                if ids != nil {
                    // The displayed default is not necessarily stored. All
                    // three linked fields must already agree for a raw no-op.
                    let recent = state.child("LastInteractedWeaponUpgrade", missing: Self.empty)
                    if case .number(let index) = last.child("Index", missing: .none),
                       case .string(let name) = recent?.child("WeaponName", missing: .none),
                       case .number(let slot) = recent?.child("ItemIndex", missing: .none) {
                        item["beforePresent"] = name == Data(weapon.utf8) && slot == index
                    } else { item["beforePresent"] = false }
                }
                item["choices"] = aspects.map { aspect -> SaveObject in
                    ["name": data.names[aspect.trait]![language]!,
                     "value": HadesLuaValue.number(bits: Double(aspect.index).bitPattern).typed,
                     "descriptions": catalog.traitDescription(aspect.trait)]
                }
                rows.append(item)
            }
            guard let owner = unlocks?.child(key, missing: Self.empty) else { continue }
            let ranks: HadesLuaValue
            if case .table = owner { ranks = owner } else { ranks = Self.empty }
            for aspect in aspects {
                let id = prefix + String(aspect.index)
                if let ids, !ids.contains(id) { continue }
                guard case .number(let bits) = ranks.child(.index(aspect.index), missing: .number(bits: 0)),
                      Double(bitPattern: bits).isFinite else { continue }
                let names = data.names[aspect.trait]!
                var item = row(id, names[language]!, names["en"]!, .number(bits: bits))
                if ids != nil {
                    if case .number = ranks.child(.index(aspect.index), missing: .none) { item["beforePresent"] = true }
                    else { item["beforePresent"] = false }
                }
                item["constraints"] = ["min": 0, "max": aspect.maxRank, "integer": true] as SaveObject
                rows.append(item)
            }
        }
        return rows
    }

    /// A trait-name hit includes the entire matching weapon, not just its
    /// matching rank. Keep the same owner boundaries when paging this subset.
    static func filtered(_ rows: [SaveObject], query: String, offset: Int,
                         limit: Int) throws -> (rows: [SaveObject], start: Int, total: Int) {
        let data = try HadesSaveCatalog.shared.get()
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let groups = Dictionary(grouping: rows) { $0["ownerId"] as! String }
        var matches = [SaveObject](), start = offset, count = 0
        for weapon in data.weaponOrder {
            guard let group = groups["weapon:" + weapon] else { continue }
            let aliases = data.names[weapon]!.values.joined(separator: " ")
            if group.contains(where: { row in
                var terms = ["name", "englishName", "owner", "group", "displayValue"].compactMap { row[$0] as? String }
                terms.append(aliases)
                let parts = (row["id"] as! String).split(separator: ":")
                if parts.count == 3 {
                    let trait = data.weapons[weapon]![Int(parts[2])! - 1].trait
                    terms.append(contentsOf: data.names[trait]!.values)
                }
                let joined = terms.joined(separator: " ").lowercased()
                return words.allSatisfy { joined.contains($0) }
            }) {
                if count + group.count > offset, matches.count < limit {
                    if matches.isEmpty { start = count }
                    matches += group
                }
                count += group.count
            }
        }
        return (matches, start, count)
    }

    struct Selection {
        let weapon: String
        let aspect: HadesSaveCatalog.Aspect

        var key: HadesCatalogKey { .text(Data(weapon.utf8)) }
        var rankPath: [HadesCatalogKey] { ["GameState", "WeaponUnlocks", key, .index(aspect.index)] }

        /// Validate after every rank in the candidate has been applied.
        func requireUnlock(in file: HadesSaveDocument) throws {
            if aspect.startsUnlocked { return }
            guard case .number(let bits) = try Self.original(rankPath, file), Double(bitPattern: bits) > 0 else {
                throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.aspectRequiresUnlock",
                                  "Unlock or rank this aspect before selecting it.")
            }
        }

        static func original(_ path: [HadesCatalogKey], _ file: HadesSaveDocument) throws -> HadesLuaValue {
            var owner = file.values[0]
            for (index, key) in path.enumerated() {
                guard let child = owner.child(key, missing: index == path.count - 1 ? .none : empty) else {
                    throw SaveFailure.value("No unique aspect owner.")
                }
                owner = child
            }
            return owner
        }

        struct Link {
            let path: [HadesCatalogKey]
            let id, name: String
            let before, after: HadesLuaValue
        }

        func links(_ file: HadesSaveDocument, _ language: String) throws -> [Link] {
            let zh = language == "zh-CN"
            let number = HadesLuaValue.number(bits: Double(aspect.index).bitPattern)
            let edits: [([HadesCatalogKey], String, String, HadesLuaValue)] = [
                (["GameState", "LastWeaponUpgradeData", key, "Index"],
                 "('GameState', 'LastWeaponUpgradeData', '\(weapon)', 'Index')",
                 zh ? "兵器形态选择" : "Selected weapon aspects", number),
                (["GameState", "LastInteractedWeaponUpgrade", "WeaponName"],
                 "('GameState', 'LastInteractedWeaponUpgrade', 'WeaponName')",
                 zh ? "最近选择的形态" : "Last selected aspect", .string(Data(weapon.utf8))),
                (["GameState", "LastInteractedWeaponUpgrade", "ItemIndex"],
                 "('GameState', 'LastInteractedWeaponUpgrade', 'ItemIndex')",
                 zh ? "形态序号" : "Aspect index", number)
            ]
            return try edits.compactMap { path, id, name, after in
                let before = try Self.original(path, file)
                switch (before, after) {
                case (.number(let a), .number(let b)) where a == b: return nil
                case (.string(let a), .string(let b)) where a == b: return nil
                default: return Link(path: path, id: "linked:" + id, name: name, before: before, after: after)
                }
            }
        }
    }

    /// Called only after Core has admitted this exact catalog ID. A first
    /// unlock publishes the same selection as an explicit next-equip edit;
    /// leveling an existing rank (even a stored zero) does not.
    private struct Change {
        let choice: Selection
        let rank: Double?
        let selects: Bool

        init(_ id: String, _ value: Any?, _ file: HadesSaveDocument) throws {
            let parts = id.split(separator: ":")
            let weapon = String(parts[1])
            let aspects = try HadesSaveCatalog.shared.get().weapons[weapon]!
            let amount = try HadesLuaValue.typedNumber(value)
            let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                                      "Choose a valid aspect index or rank.")
            guard let number = Int(exactly: amount) else { throw invalid }
            let index = parts.count == 3 ? Int(parts[2])! : number
            guard (1...aspects.count).contains(index) else { throw invalid }
            choice = Selection(weapon: weapon, aspect: aspects[index - 1])
            if parts.count == 3 {
                guard (0...choice.aspect.maxRank).contains(number) else { throw invalid }
                rank = amount
                if case .none = try Selection.original(choice.rankPath, file) { selects = number > 0 }
                else { selects = false }
            } else {
                rank = nil
                selects = true
            }
        }
    }

    /// Core admits and validates the selector ID before reporting any
    /// overlap. A fully unchanged baseline assignment owns no writes.
    static func unchanged(_ id: String, value: Any?, baseline: HadesSaveDocument) throws -> Bool {
        let choice = try Change(id, value, baseline).choice
        guard try choice.links(baseline, "en").isEmpty else { return false }
        try choice.requireUnlock(in: baseline)
        return true
    }

    static func edit(_ draft: inout HadesSaveResources.Document, id: String, value: Any?) throws {
        let change = try Change(id, value, draft.file)
        let choice = change.choice
        if let rank = change.rank {
            try draft.file.values[0].setCatalogValue(.number(bits: rank.bitPattern), at: choice.rankPath[...])
        }
        guard change.selects else { return }
        // All selectors, including those on different weapons, own the same
        // last-interacted pair. A shared assignment is fine; a conflicting one is not.
        if let prior = draft.selection, prior.weapon != choice.weapon || prior.aspect.index != choice.aspect.index {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.overlappingActions",
                              "The staged edits disagree about the last selected aspect.")
        }
        draft.selection = choice
        if change.rank == nil { draft.explicit = true }
        for link in try choice.links(draft.file, "en") {
            try draft.file.values[0].setCatalogValue(link.after, at: link.path[...])
        }
    }

    func project(_ review: SaveObject, language: String) throws -> SaveObject {
        var output = review
        var actions = review["actions"] as! [SaveObject]
        let ids = Set(actions.map { $0["id"] as! String })
        let original = try rows(language, ids: ids)
        var count = review["effectCount"] as! Int
        for row in original {
            let id = row["id"] as! String
            let index = actions.firstIndex { $0["id"] as? String == id }!
            for key in ["group", "owner", "operations", "hasChildren", "warning", "choices"] {
                actions[index][key] = row[key]
            }
            let change = try Change(id, actions[index]["typedValue"], file)
            guard change.selects else { continue }
            let effects = try change.choice.links(file, language).map {
                ["id": $0.id, "name": $0.name, "before": $0.before.display, "after": $0.after.display]
            }
            actions[index]["effects"] = effects
            count += effects.count
        }
        output["actions"] = actions
        output["effectCount"] = count
        return output
    }
}
