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
    static func heroField(_ keys: [String], tokens: [Int]) -> Bool {
        tokens.count == 4 && tokens[0] == 0 && tokens[1] % 2 == 1 && tokens[2] % 2 == 1 &&
        keys.starts(with: ["CurrentRun", "Hero"]) && (keys[2] == "Health" || keys[2] == "MaxHealth")
    }

    static func physicalWarning(_ language: String) -> String {
        language == "zh-CN" ? "此字段的完整游戏影响尚未确认；将按所选类型和物理位置写入。"
                             : "The complete gameplay impact is unknown. This writes the selected type and physical occurrence."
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
        if !item.sameScalar(as: replacement), let (field, number) = projectedHeader(id, keys: keys, replacement: replacement) {
            try draft.setHeader(field, value: .number(bits: Double(number).bitPattern), projected: true)
        }
        draft.file.values[0].replaceValue(at: tokens.dropFirst().map { $0 / 2 }[...], with: replacement)
    }

    func detail(_ id: String, full: Bool = true) throws -> SaveObject {
        let catalog = try HadesSaveCatalog.shared.get()
        if id.hasPrefix("h:") { return try headerRow(id, catalog: catalog) }
        let (item, path, keys, tokens) = try resolve(id)
        if Self.isGlobalValue(tokens), let fields = try ordinaryRow(item, path: path, keys: keys, full: full) { return fields }
        return try rawRow(item, path: path, keys: keys, tokens: tokens, full: full, catalog: catalog).row
    }
}
