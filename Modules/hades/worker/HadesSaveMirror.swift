import Foundation

/// One Mirror switch controls both native talent keys. Keep their original
/// values: an unchecked row may have zero, one, or two fields to change.
struct HadesSaveMirror {
    private struct Talent {
        let key: String
        let names: [String: String]
    }

    private static let pairs = Result {
        let catalog = try HadesSaveCatalog.shared.get()
        var keys = Set<String>()
        return try catalog.mirrorRows.map { pair in
            guard pair.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
            return try pair.map { key in
                guard keys.insert(key).inserted, let names = catalog.names[key],
                      names["en"] != nil, names["zh-CN"] != nil else { throw CocoaError(.fileReadCorruptFile) }
                return Talent(key: key, names: names)
            }
        }
    }

    private static let game: HadesCatalogKey = "GameState"
    private static let unlocked: HadesCatalogKey = "MetaUpgradesUnlocked"
    let id: String
    private let fields: [(talent: Talent, original: HadesLuaValue)]

    static func read(_ document: HadesSaveDocument, ids: Set<String>? = nil) throws -> [Self] {
        guard let game = document.values[0].child(game, missing: .none),
              let owner = game.child(unlocked, missing: .table(arrayCount: 0, entries: [])) else { return [] }
        return try pairs.get().enumerated().compactMap { index, pair in
            let id = "mirror:\(index + 1)"
            if let ids, !ids.contains(id) { return nil }
            var fields = [(Talent, HadesLuaValue)]()
            for talent in pair {
                guard let original = owner.child(.text(Data(talent.key.utf8)), missing: .none) else { return nil }
                fields.append((talent, original))
            }
            return Self(id: id, fields: fields)
        }
    }

    static func metadata(_ language: String) -> SaveObject {
        let zh = language == "zh-CN"
        return ["group": zh ? "夜之圣镜 · 成对天赋解锁" : "Mirror · paired talent unlocks",
                "owner": zh ? "夜之圣镜" : "Mirror of Night", "hasChildren": false, "operations": ["set"],
                "warning": zh ? "直接设置成对解锁状态；资源消耗与剧情资格保持为独立记录。"
                              : "Sets the paired unlock state. Resource spending and story eligibility are separate records."]
    }

    var keys: [HadesLuaValue] { fields.map { .string(Data($0.talent.key.utf8)) } }

    func row(_ language: String) -> SaveObject {
        func name(_ language: String) -> String { fields.map { $0.talent.names[language]! }.joined(separator: " / ") }
        let value = HadesLuaValue.boolean(changes(to: true).isEmpty)
        var result: SaveObject = ["id": id, "domain": "progression", "name": name(language), "englishName": name("en"),
                                  "ownerId": id, "groupId": id, "valueType": value.kind,
                                  "displayValue": value.display, "value": value.typed, "editable": true]
        result.merge(Self.metadata(language)) { _, field in field }
        return result
    }

    private func changes(to enabled: Bool) -> [(talent: Talent, original: HadesLuaValue)] {
        fields.filter {
            if case .boolean(let flag) = $0.original { return flag != enabled }
            return true
        }
    }

    // A half-unlocked pair displays false but its left and right slots may
    // still change. Only a fully recorded match has no linked writes.
    static func unchanged(_ id: String, value: Any?, baseline: HadesSaveDocument) throws -> Bool {
        guard case .boolean(let flag) = try HadesLuaValue.typedScalar(value) else { return false }
        return try read(baseline, ids: [id]).first?.changes(to: flag).isEmpty == true
    }

    static func edit(_ draft: inout HadesSaveResources.Document, id: String, value: Any?) throws {
        guard let typed = value as? SaveObject, typed["luaType"] as? String == "boolean",
              typed["encoding"] == nil || typed["encoding"] is NSNull,
              let enabled = saveBool(typed["value"]), let row = try read(draft.file, ids: [id]).first else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                              "Mirror row unlock requires a boolean and a unique pair.")
        }
        let replacement = HadesLuaValue.boolean(enabled)
        // A paired edit owns both slots, including any unchanged half.
        for field in row.fields {
            let key = Data(field.talent.key.utf8)
            guard try draft.claim(.mirror(key), physical: false, value: replacement),
                  !field.original.sameScalar(as: replacement) else { continue }
            let path = [game, unlocked, .text(key)]
            try draft.file.values[0].setCatalogValue(replacement, at: path[...])
        }
    }

    /// Core has already removed no-ops. Compare only its remaining Mirror
    /// actions to the pinned baseline, not to a new parse of the live file.
    static func project(_ review: SaveObject, baseline: HadesSaveDocument, language: String) throws -> SaveObject {
        var result = review
        var actions = review["actions"] as! [SaveObject]
        let ids = Set(actions.map { $0["id"] as! String })
        var count = 0
        for row in try read(baseline, ids: ids) {
            let index = actions.firstIndex { $0["id"] as? String == row.id }!
            let typed = actions[index]["typedValue"] as! SaveObject
            let enabled = typed["value"] as! Bool
            let effects = row.changes(to: enabled).map { field in
                ["id": "linked:('GameState', 'MetaUpgradesUnlocked', '\(field.talent.key)')",
                 "name": field.talent.names[language]!, "before": field.original.display, "after": String(enabled)]
            }
            actions[index]["effects"] = effects
            count += effects.count
        }
        result["actions"] = actions
        result["effectCount"] = count
        return result
    }
}

extension HadesLuaBrowser {
    static let progressionRoots = [
        "MetaUpgrades", "MetaUpgradesUnlocked", "MetaUpgradeStagesUnlocked", "MetaUpgradesSelected",
        "MetaUpgradeState", "AssistUnlocks", "ActiveMutators",
    ]

    static func mirrorSlot(_ index: Int) -> (zh: String, en: String) {
        ("圣镜天赋行 #\(index)", "Mirror talent row #\(index)")
    }

    func progression(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (2...3).contains(keys.count), case .string(let state) = keys[0], state.elementsEqual("GameState".utf8),
              case .string(let bytes) = keys[1],
              let root = Self.progressionRoots.first(where: { bytes.elementsEqual($0.utf8) }) else { return nil }
        if root == "AssistUnlocks" { return try relationship(item, path: path, keys: keys, full: full) }
        let catalog = try HadesSaveCatalog.shared.get()
        var slot: Int?
        if keys.count == 3 {
            switch root {
            case "MetaUpgradeStagesUnlocked": return nil
            case "MetaUpgradesSelected":
                guard case .number(let bits) = keys[2], let index = Int(exactly: Double(bitPattern: bits)),
                      (1...catalog.mirrorRows.count).contains(index) else { return nil }
                slot = index
            default:
                let ids = catalog.nativeIds
                guard case .string(let raw) = keys[2], let name = String(validating: raw, as: UTF8.self),
                      let found = ids.meta.firstIndex(of: name), ids.meta[found].utf8.elementsEqual(raw),
                      catalog.names[name] != nil, !ids.diagnostics.contains(name) else { return nil }
            }
        }
        var row = storedRow(item, path: path, keys: keys, full: full, catalog: catalog, entity: nil)
        if let slot {
            let title = Self.mirrorSlot(slot)
            row["name"] = language == "zh-CN" ? title.zh : title.en
            row["englishName"] = title.en
        }
        return row
    }
}
