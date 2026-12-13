import Foundation

/// Relationship identity is the saved host, not a displayed character name.
/// For instance two Hecate encounters belong to the same person but write
/// independent counters. A conversation never implies a special interaction.
struct Hades2SaveRelationships {
    typealias Title = (id: String?, cn: String, en: String)
    let en: [String: String]
    let cn: [String: String]
    let zh: Bool

    init(_ text: Hades2InstalledText?, language: String) {
        en = text?.index(language: "en").displayNames ?? [:]
        cn = text?.index(language: "zh-CN").displayNames ?? [:]
        zh = language == "zh-CN"
    }

    static func owns(_ id: String) -> Bool {
        id.hasPrefix("interaction:") || id.hasPrefix("specialInteraction:")
    }

    static func removesStored(_ value: LuaValue) -> Bool {
        switch value {
        case .boolean(false): true
        case .number(let bits): Double(bitPattern: bits) == 0
        default: false
        }
    }

    private func label(_ title: Title, _ chinese: Bool) -> String {
        if let key = title.id, let name = (chinese ? cn : en)[key], !name.isEmpty { return name }
        return chinese ? title.cn : title.en
    }

    private func action(_ key: String, _ chinese: Bool) -> String {
        var names = [String]()
        for function in Self.special[key] ?? [] {
            let name = label(Self.actions[function]!, chinese)
            if !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? "SpecialInteractRecord" : names.joined(separator: " / ") + (chinese ? "次数" : " count")
    }

    private func identity(_ key: String) -> (id: String, name: String) {
        if key.hasPrefix("NPC_") {
            var name = String(key.dropFirst(4))
            let variants = ["_Story_01", "_Field_01", "_Home_01", "_Past_01", "_DreamRun", "_01", "_02", "_03", "_04"]
            if let suffix = variants.first(where: name.hasSuffix) { name.removeLast(suffix.count) }
            return ("person:" + name, name)
        }
        if let person = ["HermesUpgrade": "Hermes", "SpellDrop": "Selene", "TrialUpgrade": "Chaos"][key] {
            return ("person:" + person, person)
        }
        return ((key.hasSuffix("Familiar") ? "familiar:" : "object:") + key, key)
    }

    private func titles(_ key: String, special: Bool, chinese: Bool) -> (name: String, owner: String, group: String) {
        let owner = Self.owners[key].map { label($0, chinese) } ?? (chinese ? cn : en)[key] ?? key
        let verb = special ? action(key, chinese) : (chinese ? "对话次数" : "Conversations")
        return (verb + " · " + owner, owner, chinese ? "角色互动" : "Character interactions")
    }

    func counters(_ state: LuaValue, requested: [String]? = nil,
                  removed: [String: LuaValue] = [:], entities: Bool = false) throws -> [SaveObject] {
        var rows = [SaveObject]()
        for special in [false, true] {
            let prefix = special ? "specialInteraction:" : "interaction:"
            let field = special ? "SpecialInteractRecord" : "NPCInteractions"
            let direct = requested?.filter { $0.hasPrefix(prefix) }
            if direct?.isEmpty == true { continue }
            let table = Result { () throws -> LuaValue in
                guard let owner = try state.child(field), !owner.isNil else { return .table(array: 0, entries: []) }
                guard case .table = owner else { throw LuaValue.Lookup.unsupported }
                return owner
            }
            let known = special ? Set(Self.special.keys) : Self.conversations
            let names: [String]
            if let direct {
                names = direct.map { String($0.dropFirst(prefix.count)) }
            } else {
                var keys = Set(known.map { Data($0.utf8) })
                if !entities, case .success(let owner) = table {
                    for (key, _) in owner.entries {
                        if case .string(let bytes) = key { keys.insert(bytes) }
                    }
                }
                names = keys.sorted { $0.lexicographicallyPrecedes($1) }.compactMap { String(data: $0, encoding: .utf8) }
            }

            for key in names {
                let id = prefix + key
                let raw = !known.contains(key)
                let entity = identity(key)
                let title = titles(key, special: special, chinese: zh)
                let alias = titles(key, special: special, chinese: !zh)
                var search = [alias.name, alias.group]
                var row: SaveObject = [
                    "id": id, "rawId": key, "domain": "relationships", "path": ["GameState", field, key],
                    "name": title.name, "englishName": zh ? alias.name : title.name, "group": title.group,
                    "entityId": entity.id, "entityName": title.owner == key ? entity.name : title.owner,
                    "valueType": "integer", "choices": [String](), "value": 0,
                ]
                if entities { search.append(alias.owner == key ? entity.name : alias.owner) }
                if let context = Self.contexts[key] {
                    row["hostId"] = key
                    row["hostName"] = label(context, zh)
                    if entities { search.append(label(context, !zh)) }
                }
                row["_search"] = search
                if raw {
                    row["rawTyped"] = true
                    row["reason"] = zh
                        ? "此已保存字段用途未编目；按实际类型修改，不重放互动事件。"
                        : "This saved field is not catalogued; edit its actual type without replaying interaction events."
                }
                var issue: String?
                do {
                    if let stored = try table.get().child(key) ?? removed[id] {
                        switch stored {
                        case .number(let bits) where raw:
                            let value = Double(bitPattern: bits)
                            row["valueType"] = "number"
                            guard value.isFinite else { throw LuaValue.Lookup.unsupported }
                            row["value"] = value
                        case .number(let bits):
                            guard let count = Hades2SaveGift.count(Double(bitPattern: bits)) else {
                                throw LuaValue.Lookup.unsupported
                            }
                            row["value"] = count
                        case .boolean(let flag) where raw:
                            row["valueType"] = "boolean"
                            row["value"] = flag
                            row["choices"] = [false, true]
                        case .string where raw && stored.text != nil:
                            row["valueType"] = "string"
                            row["value"] = stored.text
                        default: throw LuaValue.Lookup.unsupported
                        }
                    } else if raw { continue }
                } catch let failure as LuaValue.Lookup {
                    issue = failure == .ambiguous ? "ambiguous" : "unsupported"
                    if case .success = table { row["value"] = NSNull() }
                }
                if row["valueType"] as? String == "integer" {
                    row["constraints"] = ["min": 0, "integer": true, "max": Hades2SaveCodec.maxInteger] as SaveObject
                }
                if let issue {
                    row["ownerState"] = issue
                    row["blockReasonCode"] = issue + "Owner"
                } else if raw { row["warning"] = row["reason"] }
                row["editable"] = issue == nil
                row["mutationKinds"] = issue == nil ? ["set"] : []
                rows.append(row)
            }
        }
        return rows
    }
}
