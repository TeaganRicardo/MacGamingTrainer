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
        let rooms, encounters, meta, companions: Set<String>
        let fish, objectives: [String]
    }
    let nativeIds: NativeIDs
    let mirrorRows: [[String]]
    let names: [String: [String: String]]
    let questRewards: [String: HadesSaveReward.Policy]
    let weaponOrder: [String]
    let weapons: [String: [Aspect]]

    static let shared = Result {
        let url = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("data/save_catalog.json")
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

extension HadesSaveProvider {
    init() {
        regionName = { id, language in (try? HadesSaveCatalog.shared.get())?.names[id]?[language] }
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
        ["group": group, "owner": BackendFiles.localizedText("hades.worker.saveAspects.selected.weapon.aspects", zh ? "zh-CN" : "en"),
         "operations": ["set"], "hasChildren": false,
         "warning": BackendFiles.localizedText("hades.worker.saveAspects.edits.the.aspect.used.on.next.equip.current.run.weapons.and.trai", zh ? "zh-CN" : "en")]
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
                return item
            }
            if ids?.contains(selector) != false {
                let english = data.names[weapon]!["en"]! + BackendFiles.localizedText("hades.worker.saveAspects.next.equip.aspect", "en")
                var item = row(selector, zh ? group + BackendFiles.localizedText("hades.worker.saveAspects.next.equip.aspect", "zh-CN") : english, english, selected)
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
            let after: HadesLuaValue
        }

        func links(_ language: String) -> [Link] {
            let zh = language == "zh-CN"
            let number = HadesLuaValue.number(bits: Double(aspect.index).bitPattern)
            let edits: [([HadesCatalogKey], String, String, HadesLuaValue)] = [
                (["GameState", "LastWeaponUpgradeData", key, "Index"],
                 "('GameState', 'LastWeaponUpgradeData', '\(weapon)', 'Index')",
                 BackendFiles.localizedText("hades.worker.saveAspects.selected.weapon.aspects", zh ? "zh-CN" : "en"), number),
                (["GameState", "LastInteractedWeaponUpgrade", "WeaponName"],
                 "('GameState', 'LastInteractedWeaponUpgrade', 'WeaponName')",
                 BackendFiles.localizedText("hades.worker.saveAspects.last.selected.aspect", zh ? "zh-CN" : "en"), .string(Data(weapon.utf8))),
                (["GameState", "LastInteractedWeaponUpgrade", "ItemIndex"],
                 "('GameState', 'LastInteractedWeaponUpgrade', 'ItemIndex')",
                 BackendFiles.localizedText("hades.worker.saveAspects.aspect.index", zh ? "zh-CN" : "en"), number)
            ]
            return edits.map { path, id, name, after in
                Link(path: path, id: "linked:" + id, name: name, after: after)
            }
        }
    }

    /// Called only after Core has admitted this exact catalog ID. A first
    /// unlock publishes the same selection as an explicit next-equip edit;
    /// leveling an existing rank (even a stored zero) does not.
    struct Change {
        let choice: Selection
        let isRank: Bool
        let selects: Bool

        init(_ id: String, _ value: HadesLuaValue, _ file: HadesSaveDocument) throws {
            let parts = id.split(separator: ":")
            let weapon = String(parts[1])
            let aspects = try HadesSaveCatalog.shared.get().weapons[weapon]!
            let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                                      "Choose a valid aspect index or rank.")
            guard case .number(let bits) = value, let number = Int(exactly: Double(bitPattern: bits)) else { throw invalid }
            isRank = parts.count == 3
            let index = isRank ? Int(parts[2])! : number
            guard (1...aspects.count).contains(index) else { throw invalid }
            choice = Selection(weapon: weapon, aspect: aspects[index - 1])
            if isRank {
                guard (0...choice.aspect.maxRank).contains(number) else { throw invalid }
                if case .none = try Selection.original(choice.rankPath, file) { selects = number > 0 }
                else { selects = false }
            } else {
                selects = true
            }
        }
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
