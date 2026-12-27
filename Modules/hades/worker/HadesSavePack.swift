import Foundation

/// Standalone packs speak the shared Save Editor wire. Lua scalars that JSON cannot
/// represent stay in the codec's existing tagged form; nothing is stringified.
enum HadesSavePack {
    static func toEditor(_ value: Any) -> Any {
        guard let tag = value as? SaveObject, tag["encoding"] == nil else { return value }
        switch tag["luaType"] as? String {
        case "nil": return NSNull()
        case "boolean", "number", "string": return tag["value"] ?? value
        default: return value
        }
    }

    static func toLua(_ value: Any) throws -> SaveObject {
        if value is NSNull { return HadesLuaValue.none.typed }
        if let flag = saveBool(value) { return HadesLuaValue.boolean(flag).typed }
        if let text = value as? String { return HadesLuaValue.string(Data(text.utf8)).typed }
        if let number = value as? NSNumber {
            guard let exact = Double(exactly: number), exact.isFinite else {
                throw SaveFailure.value("The value is not an exactly representable Lua number.")
            }
            return HadesLuaValue.number(bits: exact.bitPattern).typed
        }
        // Validate the authored pair tree, raw bytes or IEEE-754 bits with the game's codec.
        let decoded = try HadesLuaValue.tree(value, requireSizes: true)
        let authored = value as! SaveObject // successful decoding requires a typed object
        if let encoding = authored["encoding"] as? String, encoding == "ieee754" || encoding == "base64" {
            // An explicitly authored scalar is not an ordinary re-selection of a displayed
            // default. Keep its validated encoding for the planner and the draft readback.
            return ["luaType": decoded.kind, "encoding": encoding, "value": authored["value"]!]
        }
        return decoded.typed
    }

    static func request(_ command: String, _ params: SaveObject) throws -> SaveObject {
        if command == "save_editor_query", let navigation = params["navigation"] {
            guard params["domain"] as? String == "advanced", let id = navigation as? String else {
                throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery", "Invalid table navigation.")
            }
            // resolve() checks the baseline carried by this physical occurrence ID.
            var request = params
            request["parentId"] = id
            return request
        }
        guard command == "save_editor_stage", let value = params["value"] else { return params }
        var request = params
        if params["operation"] as? String == "append" {
            guard let pair = value as? SaveObject, let key = pair["key"], let item = pair["value"] else {
                throw SaveFailure.value("Appending a Lua entry needs its key and value.")
            }
            request["value"] = ["key": try toLua(key), "value": try toLua(item)]
        } else {
            request["value"] = try toLua(value)
        }
        return request
    }

    static func reply(_ input: SaveObject, domain: String?, language: String) -> SaveObject {
        func field(_ original: SaveObject, editingRow: Bool) -> SaveObject {
            var field = original
            // The physical browser emits typedValue directly, semantic codecs emit value.
            let value = field.removeValue(forKey: "typedValue") ?? field["value"]
            if let value {
                let presented: Any
                if field["operation"] as? String == "append", let pair = value as? SaveObject,
                   let key = pair["key"], let item = pair["value"] {
                    presented = ["key": toEditor(key), "value": toEditor(item)] as SaveObject
                } else {
                    presented = toEditor(value)
                }
                field["value"] = presented
                if presented is SaveObject { field["valueType"] = "object" }
            }
            if editingRow {
                if (field["operations"] as? [String])?.contains("append") == true {
                    field["appendDefaults"] = ["key": "", "value": ""]
                }
                if domain == "advanced", field["hasChildren"] as? Bool == true {
                    field["navigation"] = field["id"]
                }
                if field["domain"] == nil { field["domain"] = domain ?? "advanced" }
                field["choices"] = (field["choices"] as? [SaveObject] ?? []).map { original in
                    var choice = original
                    if let value = choice["value"] { choice["value"] = toEditor(value) }
                    return choice
                }
            }
            return field
        }
        var result = input
        if let domains = result["domains"] as? [SaveObject] {
            result["domains"] = domains.map { item -> SaveObject in
                let id = item["id"] as! String
                return ["id": id, "title": BackendFiles.localizedText("hades.saveEditor.domain." + id, language)]
            }
        }
        if let rows = input["rows"] as? [SaveObject] {
            result["rows"] = rows.map { field($0, editingRow: true) }
        }
        if domain == "advanced", let crumbs = input["breadcrumbs"] as? [[String: String]] {
            let root = ["title": BackendFiles.localizedText("hades.saveEditor.domain.advanced", language)]
            result["breadcrumbs"] = [root] + crumbs.map { ["title": $0["name"]!, "navigation": $0["id"]!] }
            if let parent = input["parentId"] as? String { result["navigation"] = parent }
        }
        if let row = input["row"] as? SaveObject { result["row"] = field(row, editingRow: true) }
        if let actions = input["actions"] as? [SaveObject] {
            result["actions"] = actions.map { field($0, editingRow: false) }
        }
        if let nested = input["review"] as? SaveObject { result["review"] = reply(nested, domain: domain, language: language) }
        return result
    }
}
