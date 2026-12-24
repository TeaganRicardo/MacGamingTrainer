import Foundation

extension Hades2SaveArcana {
    struct Effect {
        let raw: SaveObject
        let title: String
        var owner: String?
        var localized: SaveObject {
            var result = raw
            result["name"] = title
            return result
        }
    }

    /// One physical change appears once. Match the last single-card edit
    /// which reproduces it; a combination-only effect goes to the last action.
    static func review(_ state: LuaValue, _ labels: Labels, _ edits: [Edit], _ plan: Plan) throws -> [Effect] {
        var combined = try effects(state, labels, edits, plan)
        if combined.isEmpty { return [] }
        if edits.count == 1 {
            for i in combined.indices { combined[i].owner = edits[0].id }
            return combined
        }
        let positions = Dictionary(uniqueKeysWithValues: combined.indices.map { (combined[$0].raw["id"] as! String, $0) })
        for edit in edits {
            let solo = try Plan(state, edits: [edit])
            for single in try effects(state, labels, [edit], solo) {
                if let i = positions[single.raw["id"] as! String],
                   NSDictionary(dictionary: single.raw).isEqual(to: combined[i].raw) {
                    combined[i].owner = edit.id
                }
            }
        }
        return combined
    }

    private static func effects(_ state: LuaValue, _ labels: Labels, _ edits: [Edit], _ plan: Plan) throws -> [Effect] {
        let before = try table(state, "MetaUpgradeState")
        let direct = Set(edits.map(\.id))
        var result = [Effect]()
        func emit(_ id: String, _ key: String, _ name: String, _ title: String, _ old: Any, _ new: Any,
                  from: String? = nil, to: String? = nil) {
            var row: SaveObject = ["id": "linked:" + id, "domain": "progression", "rawId": key,
                                   "name": name, "operation": "set", "before": old, "after": new]
            row["beforeDisplay"] = from
            row["afterDisplay"] = to
            result.append(Effect(raw: row, title: title))
        }
        for (key, record) in plan.records.entries {
            guard let name = key.text, index[name] != nil, case .table = record else { continue }
            let prior = try table(before, name)
            for (field, chinese) in [fields[0], fields[2], fields[1]] {
                let id = "card:\(name):\(field)"
                if direct.contains(id) { continue }
                let old = try value(prior.child(field), field)
                let new = try value(record.child(field), field)
                if !(old as! NSNumber).isEqual(new) {
                    let title = labels.title(name, chinese: labels.zh) + " · " + (labels.zh ? chinese : field)
                    emit(id, name, "Arcana \(field) · \(name)", title, old, new)
                }
            }
            if let bonus = try prior.child("AdjacencyBonuses"), case .table = bonus,
               let old = try bonus.child("CustomMultiplier"), !old.isNil,
               try record.child("AdjacencyBonuses")?.child("CustomMultiplier") == nil {
                let key = "AdjacencyBonuses:" + name
                let title = labels.zh ? (labels.cn[name] ?? name) + BackendFiles.localizedText("hades2.worker.saveArcanaEffects.adjacency.multiplier", "zh-CN")
                                      : (labels.en[name] ?? name) + BackendFiles.localizedText("hades2.worker.saveArcanaEffects.adjacency.multiplier", "en")
                let data = try old.arcanaReceipt()
                emit("arcanaCache:" + key, key, name + BackendFiles.localizedText("hades2.worker.saveArcanaEffects.adjacency.multiplier", "en"), title,
                     data.value, NSNull(), from: data.display)
            }
        }
        for (key, en, cn) in caches {
            guard let (_, new) = plan.caches.first(where: { $0.0 == key }) else { continue }
            let old = try state.child(key) ?? .null
            if case .number(let a) = old, case .number(let b) = new, Double(bitPattern: a) == Double(bitPattern: b) { continue }
            let left = try old.arcanaReceipt(), right = try new.arcanaReceipt(layout: true)
            emit("arcanaCache:" + key, key, en, labels.zh ? cn : en, left.value, right.value,
                 from: left.display, to: right.display)
        }
        return result
    }
}

private extension LuaValue {
    // Typed Save receipts preserve table order, allocation hints and raw
    // number/string encodings. Display text follows the existing Host wire.
    func arcanaReceipt(layout: Bool = false) throws -> (value: Any, display: String?) {
        let typed = try arcanaNode(layout: layout)
        if let scalar = typed.node["value"], typed.node["encoding"] == nil { return (scalar, nil) }
        return (typed.node, typed.text)
    }

    func arcanaNode(layout: Bool) throws -> (node: SaveObject, text: String) {
        func scalar(_ type: String, _ value: Any, _ encoding: String? = nil) throws -> (SaveObject, String) {
            var node: SaveObject = ["luaType": type, "value": value]
            node["encoding"] = encoding
            let extra = encoding.map { #", "encoding": "\#($0)""# } ?? ""
            let printed: String
            if case .number(let bits) = self, encoding == nil {
                let n = Double(bitPattern: bits)
                printed = layout ? String(format: "%.0f", n) : String(n)
            } else {
                printed = String(decoding: try JSONSerialization.data(withJSONObject: value,
                    options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
            }
            return (node, #"{"luaType": "\#(type)"\#(extra), "value": \#(printed)}"#)
        }
        switch self {
        case .null: return try scalar("nil", NSNull())
        case .boolean(let flag): return try scalar("boolean", flag)
        case .string(let data):
            if let text { return try scalar("string", text) }
            return try scalar("string", data.base64EncodedString(), "base64")
        case .number(let bits):
            let n = Double(bitPattern: bits)
            if n.isInfinite || bits == Double.nan.bitPattern { return try scalar("number", String(n), "nonfinite") }
            if n.isNaN || bits == (-0.0).bitPattern {
                return try scalar("number", String(format: "%016llx", bits.byteSwapped), "ieee754")
            }
            return try scalar("number", n)
        case .table(let array, let entries):
            var pairs = [SaveObject](), lines = [String]()
            for entry in entries {
                let key = try entry.key.arcanaNode(layout: layout), value = try entry.value.arcanaNode(layout: layout)
                pairs.append(["key": key.node, "value": value.node])
                lines.append(#"{"key": \#(key.text), "value": \#(value.text)}"#)
            }
            let hash = entries.count - array
            return (["luaType": "table", "arraySize": array, "hashSize": hash, "entries": pairs],
                    #"{"luaType": "table", "arraySize": \#(array), "hashSize": \#(hash), "entries": [\#(lines.joined(separator: ", "))]}"#)
        }
    }
}
