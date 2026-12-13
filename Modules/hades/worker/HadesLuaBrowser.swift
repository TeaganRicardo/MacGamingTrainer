import Foundation

extension HadesLuaValue {
    static func typedNumber(_ value: Any?) throws -> Double {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                  "Expected a Lua number or its eight IEEE-754 bytes.")
        guard let typed = value as? [String: Any], typed["luaType"] as? String == "number" else { throw invalid }
        let amount: Double
        if typed["encoding"] as? String == "ieee754" {
            guard let hex = typed["value"] as? String, hex.utf8.count == 16,
                  hex.allSatisfy(\.isHexDigit), let bits = UInt64(hex, radix: 16) else { throw invalid }
            amount = Double(bitPattern: bits.byteSwapped)
        } else {
            guard typed["encoding"] == nil || typed["encoding"] is NSNull, saveBool(typed["value"]) == nil,
                  let number = typed["value"] as? NSNumber, let exact = Double(exactly: number),
                  exact.isFinite else { throw invalid }
            amount = exact
        }
        return amount
    }

    /// Indices come from the same document's validated physical value path.
    fileprivate mutating func replaceValue(at indices: ArraySlice<Int>, with replacement: Self) {
        guard let index = indices.first else { self = replacement; return }
        guard case .table(let count, var entries) = self else { preconditionFailure("Expected a validated table") }
        entries[index].value.replaceValue(at: indices.dropFirst(), with: replacement)
        self = .table(arrayCount: count, entries: entries)
    }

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
            if let value = String(validating: bytes, as: UTF8.self) { return ["luaType": kind, "value": value] }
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
            return String(validating: bytes, as: UTF8.self) ?? "base64:" + bytes.base64EncodedString()
        case .table(_, let entries): return "\(entries.count) entries"
        }
    }
}

/// A read of one Core workspace baseline. A path indexes physical occurrences:
/// root, then 2*i for an entry key or 2*i+1 for its value. Never index by name.
struct HadesLuaBrowser {
    let codec: HadesSaveResources
    let document: HadesSaveDocument
    let generation: String
    let language: String

    var prefix: String { "p:\(generation):" }

    func resolve(_ id: String) throws -> (item: HadesLuaValue, path: [String], keys: [HadesLuaValue], tokens: [Int]) {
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
        var keys = [HadesLuaValue](), tokens = [root]
        for component in path.dropFirst() {
            let token = try index(component)
            guard case .table(_, let entries) = item, entries.indices.contains(token / 2) else { throw invalid }
            let entry = entries[token / 2]
            keys.append(entry.key)
            tokens.append(token)
            item = token.isMultiple(of: 2) ? entry.key : entry.value
            ancestors.append(ancestors.last! + "/\(token)")
        }
        return (item, ancestors, keys, tokens)
    }

    // Restrict writes to the two numeric Hero fields with no header projection
    // or overlap with GameState balances. A key may itself hold a nested table.
    private static func heroField(_ keys: [String], tokens: [Int]) -> Bool {
        tokens.count == 4 && tokens[0] == 0 && tokens[1] % 2 == 1 && tokens[2] % 2 == 1 &&
        keys.starts(with: ["CurrentRun", "Hero"]) && (keys[2] == "Health" || keys[2] == "MaxHealth")
    }

    static func physicalWarning(_ language: String) -> String {
        language == "zh-CN" ? "此字段的完整游戏影响尚未确认；将按所选类型和物理位置写入。"
                             : "The complete gameplay impact is unknown. This writes the selected type and physical occurrence."
    }

    static func heroMetadata(_ language: String) -> SaveObject {
        let zh = language == "zh-CN"
        return ["group": zh ? "扎格列欧斯" : "Zagreus",
                "owner": zh ? "当前挑战 › 扎格列欧斯" : "Current run › Zagreus",
                "operations": ["set"], "hasChildren": false,
                "warning": physicalWarning(language)]
    }

    // Even path tokens select keys, including table-valued keys that could
    // otherwise look like real GameState descendants.
    static func isGlobalValue(_ tokens: [Int]) -> Bool {
        tokens.first == 0 && tokens.dropFirst().allSatisfy { !$0.isMultiple(of: 2) }
    }

    func replaceScalar(_ id: String, with value: Any?, in draft: inout HadesSaveResources.Document) throws {
        let (item, path, keys, tokens) = try resolve(id)
        let replacement: HadesLuaValue
        guard path.last == id, Self.isGlobalValue(tokens) else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                              "Select an existing global Lua value.")
        }
        if Self.heroField(keys.map(\.display), tokens: tokens), case .number = item {
            replacement = .number(bits: try HadesLuaValue.typedNumber(value).bitPattern)
        } else if try ordinaryRow(item, path: path, keys: keys, full: false)?["editable"] as? Bool == true {
            replacement = try HadesLuaValue.typedScalar(value)
        } else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                              "Select a supported physical scalar.")
        }
        if keys.count == 3, keys[0].display == "GameState", case .string(let key) = keys[2] {
            switch keys[1].display {
            case "Resources":
                guard try draft.claim(.balance(key), physical: true, value: replacement) else { return }
            case "MetaUpgradesUnlocked":
                guard try draft.claim(.mirror(key), physical: true, value: replacement) else { return }
            default: break
            }
        }
        if keys.count >= 3, keys[0].display == "GameState",
           ["WeaponUnlocks", "LastWeaponUpgradeData", "LastInteractedWeaponUpgrade"].contains(keys[1].display) {
            // The Equipment descriptor above admits only exact catalog text
            // keys and one-based aspect indexes on these three paths.
            let address = keys.map { key -> HadesCatalogKey in
                if case .number(let bits) = key { return .index(Int(Double(bitPattern: bits))) }
                return .text(Data(key.display.utf8))
            }
            guard try draft.claim(.aspect(address), physical: true, value: replacement) else { return }
        }
        _ = projectHeader(id, keys: keys, replacement: replacement, into: &draft.file.header)
        draft.file.values[0].replaceValue(at: tokens.dropFirst().map { $0 / 2 }[...], with: replacement)
    }

    private func row(_ item: HadesLuaValue, id: String, keys: [String], groupID: String,
                     tokens: [Int], full: Bool) -> [String: Any] {
        let key = tokens.count > 1 && tokens.last!.isMultiple(of: 2)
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
        if Self.heroField(keys, tokens: tokens), key || item.kind == "number" {
            let health = name == "Health"
            let english = health ? "Life" : "Maximum life"
            let title = zh ? (health ? "生命值" : "生命上限") : english
            result.merge(Self.heroMetadata(language)) { _, value in value }
            result["name"] = title + (key ? (zh ? " · 键" : " · key") : "")
            result["englishName"] = english
            result["editable"] = !key
            if key { result["operations"] = [String]() }
        }
        if full || !table { result["typedValue"] = item.typed }
        return result
    }

    func detail(_ id: String, full: Bool = true) throws -> [String: Any] {
        let (item, path, keys, tokens) = try resolve(id)
        if Self.isGlobalValue(tokens), let fields = try ordinaryRow(item, path: path, keys: keys, full: full) { return fields }
        let group = path.dropLast().last ?? "root:" + path[0].dropFirst(prefix.count)
        return row(item, id: path.last!, keys: keys.map(\.display), groupID: group, tokens: tokens, full: full)
    }

    /// Both rows belong to the value owner, even when the requested offset
    /// falls on its key or the page limit is odd. Only expand the selected page.
    func children(_ id: String, offset: Int, limit: Int) throws -> [String: Any] {
        let (node, ancestors, rawKeys, tokens) = try resolve(id)
        let keys = rawKeys.map(\.display)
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
            var name = entry.key.display
            for (element, token) in [(entry.value, 2 * i + 1), (entry.key, 2 * i)] {
                var output = row(element, id: base + "/\(token)", keys: keys + [entry.key.display],
                                 groupID: base, tokens: tokens + [token], full: false)
                if token % 2 == 1 { name = output["name"] as! String }
                output["ownerId"] = owner
                output["owner"] = name + " · \(i + 1)"
                rows.append(output)
            }
        }
        var titles = keys
        if keys == ["CurrentRun", "Hero"] {
            titles = language == "zh-CN" ? ["当前挑战", "扎格列欧斯"] : ["Current run", "Zagreus"]
        }
        let crumbs = zip(ancestors, ["Lua"] + titles).map { ["id": $0, "name": $1] }
        return ["parentId": id, "breadcrumbs": crumbs, "rows": rows, "total": total,
                "baselineGeneration": generation, "offset": start, "limit": rows.count, "nextOffset": start + rows.count]
    }
}
