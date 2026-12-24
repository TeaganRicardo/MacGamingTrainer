import Foundation

/// Passive Save Editor presentation. Localization is supplied as already-read display names.
struct Hades2SaveRelationshipLabels {
    typealias Title = (id: String?, cn: String, en: String)
    let en: [String: String]
    let cn: [String: String]
    let zh: Bool

    static func prefix(_ special: Bool) -> String { special ? "specialInteraction:" : "interaction:" }
    static func field(_ special: Bool) -> String { special ? "SpecialInteractRecord" : "NPCInteractions" }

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
        return names.isEmpty ? "SpecialInteractRecord" : names.joined(separator: " / ") + (BackendFiles.localizedText("hades2.worker.saveRelationshipLabels.count", chinese ? "zh-CN" : "en"))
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
        let verb = special ? action(key, chinese) : (BackendFiles.localizedText("hades2.worker.saveRelationshipLabels.conversations", chinese ? "zh-CN" : "en"))
        return (verb + " · " + owner, owner, BackendFiles.localizedText("hades2.worker.saveRelationshipLabels.character.interactions", chinese ? "zh-CN" : "en"))
    }

    func counter(_ key: String, special: Bool, entities: Bool) -> (id: String, row: [String: Any]) {
        let id = Self.prefix(special) + key
        let field = Self.field(special)
        let entity = identity(key)
        let title = titles(key, special: special, chinese: zh)
        let alias = titles(key, special: special, chinese: !zh)
        var search = [alias.name, alias.group]
        var row: [String: Any] = [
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
        return (id, row)
    }
}
