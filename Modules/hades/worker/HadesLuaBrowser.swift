import Foundation

extension HadesLuaValue {
    var kind: String {
        switch self {
        case .none: return "nil"
        case .boolean: return "boolean"
        case .number: return "number"
        case .string: return "string"
        case .table: return "table"
        }
    }

    var typed: [String: Any] {
        switch self {
        case .none: return ["luaType": kind]
        case .boolean(let flag): return ["luaType": kind, "value": flag]
        case .number(let bits):
            let value = Double(bitPattern: bits)
            if !value.isFinite || value == 0 && value.sign == .minus {
                return ["luaType": kind, "encoding": "ieee754", "value": String(format: "%016llx", bits.byteSwapped)]
            }
            return ["luaType": kind, "value": value]
        case .string(let bytes):
            if let value = String(data: bytes, encoding: .utf8) { return ["luaType": kind, "value": value] }
            return ["luaType": kind, "encoding": "base64", "value": bytes.base64EncodedString()]
        case .table(let count, let entries):
            return ["luaType": kind, "encoding": "pairs", "arraySize": count, "hashSize": entries.count - count,
                    "entries": entries.flatMap { [$0.key.typed, $0.value.typed] }]
        }
    }

    var display: String {
        switch self {
        case .none: return "nil"
        case .boolean(let flag): return String(flag)
        case .number(let bits):
            let value = Double(bitPattern: bits)
            if !value.isFinite || value == 0 && value.sign == .minus {
                return "IEEE754:" + String(format: "%016llx", bits.byteSwapped)
            }
            let text = String(value)
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        case .string(let bytes):
            return String(data: bytes, encoding: .utf8) ?? "base64:" + bytes.base64EncodedString()
        case .table(_, let entries): return "\(entries.count) entries"
        }
    }
}

/// A read of one Core workspace baseline. A path indexes physical occurrences:
/// root, then 2*i for an entry key or 2*i+1 for its value. Never index by name.
struct HadesLuaBrowser {
    let document: HadesSaveDocument
    let generation: String
    let language: String

    private var prefix: String { "p:\(generation):" }

    private func resolve(_ id: String) throws -> (item: HadesLuaValue, path: [String], keys: [String], isKey: Bool) {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                  "Missing or stale physical Lua occurrence.")
        guard id.hasPrefix(prefix) else { throw invalid }
        let path = id.dropFirst(prefix.count).split(separator: "/", maxSplits: 251, omittingEmptySubsequences: false)
        guard path.count <= 251 else { throw invalid }
        func index(_ field: Substring) throws -> Int {
            guard field.utf8.allSatisfy({ (48...57).contains($0) }), let position = Int(field) else { throw invalid }
            return position
        }
        let root = try index(path[0])
        guard document.values.indices.contains(root) else { throw invalid }
        var item = document.values[root]
        var ancestors = [prefix + String(root)]
        var keys = [String](), isKey = false
        for component in path.dropFirst() {
            let token = try index(component)
            guard case .table(_, let entries) = item, entries.indices.contains(token / 2) else { throw invalid }
            let entry = entries[token / 2]
            keys.append(entry.key.display)
            isKey = token.isMultiple(of: 2)
            item = isKey ? entry.key : entry.value
            ancestors.append(ancestors.last! + "/\(token)")
        }
        return (item, ancestors, keys, isKey)
    }

    private func row(_ item: HadesLuaValue, id: String, keys: [String], groupID: String,
                     key: Bool, full: Bool) -> [String: Any] {
        let table = item.kind == "table", zh = language == "zh-CN"
        let name = keys.last ?? (zh ? "保存的全局状态" : "Saved globals")
        let group = keys.dropLast().last ?? (zh ? "全局状态" : "Global state")
        var result: [String: Any] = [
            "id": id, "baselineGeneration": generation, "valueType": item.kind,
            "displayValue": item.display, "hasChildren": table, "editable": false, "operations": [String](),
            "name": name + (key ? (zh ? " · 键" : " · key") : ""),
            "englishName": keys.last ?? "Saved globals", "groupId": groupID, "group": group,
            "ownerId": groupID, "owner": keys.dropLast().joined(separator: " › "),
        ]
        if full || !table { result["typedValue"] = item.typed }
        return result
    }

    func detail(_ id: String) throws -> [String: Any] {
        let (item, path, keys, key) = try resolve(id)
        let group = path.dropLast().last ?? "root:" + path[0].dropFirst(prefix.count)
        return row(item, id: path.last!, keys: keys, groupID: group, key: key, full: true)
    }

    /// Both rows belong to the value owner, even when the requested offset
    /// falls on its key or the page limit is odd. Only expand the selected page.
    func children(_ id: String, offset: Int, limit: Int) throws -> [String: Any] {
        let (node, ancestors, keys, _) = try resolve(id)
        guard case .table(_, let entries) = node, offset >= 0, (1...200).contains(limit) else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery", "Invalid table or page.")
        }
        let total = entries.count * 2
        let start = offset < total ? offset - offset % 2 : offset
        let base = ancestors.last!
        var rows = [[String: Any]]()
        for i in entries.indices.dropFirst(start / 2).prefix((limit + 1) / 2) {
            let owner = base + "/\(2 * i + 1)"
            let entry = entries[i]
            let name = entry.key.display
            for (element, path) in [(entry.value, owner), (entry.key, base + "/\(2 * i)")] {
                var output = row(element, id: path, keys: keys + [name], groupID: base, key: path != owner, full: false)
                output["ownerId"] = owner
                output["owner"] = name + " · \(i + 1)"
                rows.append(output)
            }
        }
        let crumbs = zip(ancestors, ["Lua"] + keys).map { ["id": $0, "name": $1] }
        return ["parentId": id, "breadcrumbs": crumbs, "rows": rows, "total": total,
                "baselineGeneration": generation, "offset": start, "limit": rows.count, "nextOffset": start + rows.count]
    }
}
