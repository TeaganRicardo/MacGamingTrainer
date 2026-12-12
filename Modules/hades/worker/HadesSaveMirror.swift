import Foundation

/// One Mirror switch controls both native talent keys. Keep their original
/// values: an unchecked row may have zero, one, or two fields to change.
struct HadesSaveMirror {
    private struct Talent {
        let key: String
        let names: [String: String]
    }

    private struct Catalog: Decodable {
        let mirrorRows: [[String]]
        let names: [String: [String: String]]
    }

    // The full save catalog includes thousands of scenes. Decode only the
    // Mirror data when first used, not on worker launch or for each action.
    private static let pairs = Result {
        let file = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("backend/save_catalog.json")
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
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

    private static let game = Data("GameState".utf8)
    private static let unlocked = Data("MetaUpgradesUnlocked".utf8)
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
                guard let original = owner.child(Data(talent.key.utf8), missing: .none) else { return nil }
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

    func row(_ language: String, lookup: Bool = false) -> SaveObject {
        func name(_ language: String) -> String { fields.map { $0.talent.names[language]! }.joined(separator: " / ") }
        let value = HadesLuaValue.boolean(changes(to: true).isEmpty)
        // Core's search columns are name + englishName. Supply both languages
        // for lookup, but stage and review with the user's localized name.
        let title = name(lookup ? "zh-CN" : language)
        var result: SaveObject = ["id": id, "domain": "progression", "name": title, "englishName": name("en"),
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

    static func edit(_ draft: inout HadesSaveDocument, id: String, value: Any?) throws {
        guard let typed = value as? SaveObject, typed["luaType"] as? String == "boolean",
              typed["encoding"] == nil || typed["encoding"] is NSNull,
              let enabled = saveBool(typed["value"]), let row = try read(draft, ids: [id]).first else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                              "Mirror row unlock requires a boolean and a unique pair.")
        }
        for field in row.changes(to: enabled) {
            let path = [game, unlocked, Data(field.talent.key.utf8)]
            try draft.values[0].setCatalogValue(.boolean(enabled), at: path[...])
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
