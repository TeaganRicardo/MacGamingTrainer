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
            var changed: Bool { !before.sameScalar(as: after) }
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
            return try edits.map { path, id, name, after in
                let before = try Self.original(path, file)
                return Link(path: path, id: "linked:" + id, name: name, before: before, after: after)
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

    /// Core admits and validates the aspect ID before reporting any
    /// overlap. A fully unchanged baseline assignment owns no writes.
    static func unchanged(_ id: String, value: Any?, baseline: HadesSaveDocument) throws -> Bool {
        let change = try Change(id, value, baseline)
        let choice = change.choice
        if let rank = change.rank {
            // An absent rank displays 0 but has no stored bits to match.
            return try Selection.original(choice.rankPath, baseline).sameScalar(as: .number(bits: rank.bitPattern))
        }
        guard try !choice.links(baseline, "en").contains(where: \.changed) else { return false }
        try choice.requireUnlock(in: baseline)
        return true
    }

    static func edit(_ draft: inout HadesSaveResources.Document, id: String, value: Any?) throws {
        let change = try Change(id, value, draft.file)
        let choice = change.choice
        if let rank = change.rank {
            let after = HadesLuaValue.number(bits: rank.bitPattern)
            if try draft.claim(.aspect(choice.rankPath), physical: false, value: after) {
                try draft.file.values[0].setCatalogValue(after, at: choice.rankPath[...])
            }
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
            // A selection owns all three fields, even when a physical
            // edit already wrote one or a field matched the baseline.
            guard try draft.claim(.aspect(link.path), physical: false, value: link.after), link.changed else { continue }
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
            let effects = try change.choice.links(file, language).filter(\.changed).map {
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

extension HadesLuaBrowser {
    static let equipmentRoots = [
        "WeaponsUnlocked", "WeaponUnlocks", "LastWeaponUpgradeData", "LastInteractedWeaponUpgrade",
        "KeepsakeChambers", "LastAwardTrait", "LastAssistTrait",
    ]

    func equipment(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (2...4).contains(keys.count), case .string(let state) = keys[0], state.elementsEqual("GameState".utf8),
              case .string(let bytes) = keys[1],
              let root = Self.equipmentRoots.first(where: { bytes.elementsEqual($0.utf8) }) else { return nil }
        let catalog = try HadesSaveCatalog.shared.get()
        var trait: String?
        if keys.count >= 3 {
            guard case .string(let raw) = keys[2], let name = String(validating: raw, as: UTF8.self),
                  !catalog.nativeIds.diagnostics.contains(name) else { return nil }
            switch root {
            case "WeaponsUnlocked", "WeaponUnlocks", "LastWeaponUpgradeData":
                guard let weapon = catalog.weaponOrder.first(where: { raw.elementsEqual($0.utf8) }) else { return nil }
                if keys.count == 4 {
                    if root == "WeaponUnlocks" {
                        let aspects = catalog.weapons[weapon]!
                        guard case .number(let bits) = keys[3], let index = Int(exactly: Double(bitPattern: bits)),
                              (1...aspects.count).contains(index) else { return nil }
                        trait = aspects[index - 1].trait
                    } else {
                        guard root == "LastWeaponUpgradeData", case .string(let field) = keys[3],
                              field.elementsEqual("Index".utf8) else { return nil }
                    }
                }
            case "LastInteractedWeaponUpgrade":
                guard keys.count == 3, name == "WeaponName" || name == "ItemIndex" else { return nil }
            case "KeepsakeChambers":
                let ids = catalog.nativeIds.traits
                guard keys.count == 3, let index = ids.firstIndex(of: name),
                      ids[index].utf8.elementsEqual(raw), catalog.names[name] != nil else { return nil }
            default: return nil
            }
        }
        let grouped = ["WeaponUnlocks", "LastWeaponUpgradeData", "KeepsakeChambers"].contains(root)
        var row = storedRow(item, path: path, keys: keys, full: full, catalog: catalog, entity: grouped ? 3 : nil)
        if let trait {
            row["name"] = catalog.names[trait]![language]
            row["englishName"] = catalog.names[trait]!["en"]
        }
        return row
    }
}
