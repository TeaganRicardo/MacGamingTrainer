import Foundation

/// Both Advanced browsing and non-text dialogue rows use the same physical
/// occurrence IDs and lossless scalar representations.
extension Hades2SaveAdvanced {
    enum Key: Hashable {
        case string(Data), number(Double), boolean(Bool), integer(NSNumber)

        static func text(_ name: String) -> Self { .string(Data(name.utf8)) }

        // JSON distinguishes a parent path [1] from [1.0] in an opaque ID.
        // Both address the same numeric Lua key, distinct from true and "1".
        var lookup: Self {
            if case .integer(let n) = self { return .number(n.doubleValue) }
            return self
        }

        init(component: Any) throws {
            let tag = component as? SaveObject
            let kind = tag?["luaType"] as? String
            let raw = tag?["value"] ?? component
            if let encoding = tag?["encoding"], !(encoding is NSNull) {
                guard let token = raw as? String else { throw invalid }
                switch (kind, encoding as? String) {
                case ("string", "base64"):
                    guard let bytes = Data(base64Encoded: token) else { throw invalid }
                    self = .string(bytes)
                case ("number", "nonfinite") where token == "inf" || token == "-inf":
                    self = .number(token == "inf" ? .infinity : -.infinity)
                case ("number", "ieee754"):
                    guard token.utf8.count == 16, token.allSatisfy(\.isHexDigit),
                          let bits = UInt64(token, radix: 16) else { throw invalid }
                    let number = Double(bitPattern: bits.byteSwapped)
                    guard !number.isNaN else { throw invalid }
                    self = .number(number)
                default: throw invalid
                }
            } else if let text = raw as? String, tag == nil || kind == "string" {
                self = .text(text)
            } else if let flag = saveBool(raw) {
                guard tag == nil || kind == "boolean" else { throw invalid }
                self = .boolean(flag)
            } else if let n = raw as? NSNumber, let value = Double(exactly: n), value.isFinite,
                      tag == nil || kind == "number" || (kind == "integer" && value.rounded() == value) {
                self = String(cString: n.objCType) == "d" ? .number(value) : .integer(n)
            } else {
                throw invalid
            }
        }

        init(_ value: LuaValue) {
            switch value {
            case .string(let bytes): self = .string(bytes)
            case .number(let bits): self = .number(Double(bitPattern: bits))
            case .boolean(let flag): self = .boolean(flag)
            case .table, .null: preconditionFailure("Invalid decoded Lua key")
            }
        }

        var display: String {
            switch self {
            case .string(let bytes): String(data: bytes, encoding: .utf8) ?? "base64:" + bytes.base64EncodedString()
            case .integer(let n): n.stringValue
            // Swift switches to exponent notation above 2^53; Python keeps
            // these integral doubles in decimal until 1e16, including in IDs.
            case .number(let n) where abs(n) > 9_007_199_254_740_992 && abs(n) < 1e16:
                String(Int64(n)) + ".0"
            case .number(let number): String(number)
            case .boolean(let flag): flag ? "True" : "False"
            }
        }

        // Python compares payload keys as Unicode scalars after surrogateescape.
        // Use the same lossless byte walk for ordering and opaque identities.
        static func scalars(_ bytes: Data) -> AnyIterator<UInt32> {
            var index = bytes.startIndex
            return AnyIterator {
                guard index < bytes.endIndex else { return nil }
                var decoder = UTF8(), tail = bytes[index...].makeIterator()
                switch decoder.decode(&tail) {
                case .scalarValue(let scalar):
                    index += scalar.utf8.count
                    return scalar.value
                case .error:
                    defer { index += 1 }
                    return 0xdc00 + UInt32(bytes[index])
                case .emptyInput: preconditionFailure("Missing path byte")
                }
            }
        }

        var identity: String {
            switch self {
            case .integer(let n): return n.stringValue
            case .boolean(let flag): return String(flag)
            case .number(let x):
                return x.isFinite ? display : #"{"luaType":"number","encoding":"nonfinite","value":"\#(x)"}"#
            case .string(let bytes):
                // Match the escaped path token, including Python's surrogate
                // escapes for individual non-UTF8 Lua bytes.
                var result = "\""
                for code in Self.scalars(bytes) {
                    if let scalar = Unicode.Scalar(code) {
                        switch scalar {
                        case "\"": result += "\\\""
                        case "\\": result += "\\\\"
                        case "\n": result += "\\n"
                        case "\t": result += "\\t"
                        case "\r": result += "\\r"
                        case "\u{8}": result += "\\b"
                        case "\u{c}": result += "\\f"
                        case " "..."~": result.unicodeScalars.append(scalar)
                        default:
                            for unit in scalar.utf16 { result += String(format: "\\u%04x", unit) }
                        }
                    } else {
                        result += String(format: "\\u%04x", code)
                    }
                }
                return result + "\""
            }
        }
    }

    static func scalar(_ value: LuaValue) -> (type: String, wire: Any, tagged: SaveObject?) {
        switch value {
        case .null: return ("nil", NSNull(), nil)
        case .boolean(let flag): return ("boolean", flag, nil)
        case .string(let data):
            if let text = value.text { return ("string", text, nil) }
            let tag = ["luaType": "string", "encoding": "base64", "value": data.base64EncodedString()]
            return ("string", tag, tag)
        case .number(let bits):
            let n = Double(bitPattern: bits)
            if n.isFinite && bits != (-0.0).bitPattern { return ("number", n, nil) }
            let standard = n.isInfinite || bits == Double.nan.bitPattern
            let token = standard ? String(n) : withUnsafeBytes(of: bits.littleEndian) {
                $0.map { String(format: "%02x", $0) }.joined()
            }
            let tag = ["luaType": "number", "encoding": standard ? "nonfinite" : "ieee754", "value": token]
            return ("number", tag, tag)
        case .table: return ("table", NSNull(), nil)
        }
    }

    static func typed(_ value: LuaValue) -> SaveObject {
        if case .table(let array, let entries) = value {
            return ["luaType": "table", "arraySize": array, "hashSize": entries.count - array,
                    "entries": entries.map { ["key": typed($0.key), "value": typed($0.value)] }]
        }
        let item = scalar(value)
        return item.tagged ?? ["luaType": item.type, "value": item.wire]
    }

    static func wire(_ key: Key) -> Any {
        switch key {
        case .boolean(let flag): return flag
        case .integer(let n): return n
        case .number(let n): return n.isFinite ? n : scalar(.number(bits: n.bitPattern)).wire
        case .string(let bytes): return scalar(.string(bytes)).wire
        }
    }

    // Keep linked owners on their semantic controls until the raw editor
    // can also prove ownership of derived writes (including unchanged ones).
    private static let linkedOwners = Set([
        "GiftRecord", "GiftResourceRecord", "Resources", "LifetimeResourcesGained",
        "QuestStatus", "QuestsCompleted", "UnviewedLastResourceGained",
        "MetaUpgradeState", "MetaUpgradeCardLayout", "MetaUpgradeLimitLevel", "MaxMetaUpgradeCostCache",
        "MetaUpgradeCostCache", "MetaUpgradeUnlockedCountCache", "MetaUpgradeMaxLevelCountCache",
        "WeaponsUnlocked", "LastWeaponUpgradeName", "FamiliarsUnlocked", "FamiliarUpgrades",
        "EquippedFamiliar", "WorldUpgrades", "WorldUpgradesAdded",
    ].map(Key.text))

    static func independent(_ path: [Key]) -> Bool {
        if path.first == .text("GameState") { return path.count > 1 && !linkedOwners.contains(path[1]) }
        if path.first == .text("CurrentRun") {
            return path.count > 1 && path[1] != .text("ResourcesGained") && path[1] != .text("Hero")
        }
        return true
    }

    /// Discovery walks the original main Lua tree, not the container namespaces.
    /// Keep the full occurrence trail for descendants of duplicate tables: the
    /// same final index can occur under both parents, but neither can be edited.
    func discover(_ root: LuaValue, excluding semantic: Set<[Key]>, search: String, filter: String) -> [SaveObject] {
        let needle = search.folding(options: .caseInsensitive, locale: nil)
        func matches(_ text: String) -> Bool {
            text.folding(options: .caseInsensitive, locale: nil).utf8.contains(needle.utf8)
        }
        func matchesValue(_ value: LuaValue) -> Bool {
            switch value {
            case .null, .table: return false
            case .boolean, .number: return matches(Key(value).display)
            case .string(let bytes):
                if let text = value.text { return matches(text) }
                // Python searches the surrogate-escaped bytes before the UI
                // renders Base64. Invalid bytes separate searchable UTF-8 runs.
                var decoder = UTF8(), input = bytes.makeIterator(), run = ""
                while true {
                    switch decoder.decode(&input) {
                    case .scalarValue(let scalar): run.unicodeScalars.append(scalar)
                    case .error:
                        if matches(run) { return true }
                        run = ""
                    case .emptyInput: return matches(run)
                    }
                }
            }
        }
        var rows = [SaveObject](), path = [Key](), trail = [Int]()
        func visit(_ entries: [LuaValue.Entry], ancestorAmbiguous: Bool) {
            let duplicates = Self.duplicateKeys(entries)
            for (index, entry) in entries.enumerated() {
                let key = Key(entry.key)
                let ambiguous = ancestorAmbiguous || duplicates.contains(key)
                path.append(key)
                trail.append(index)
                defer { path.removeLast(); trail.removeLast() }
                let state = ambiguous ? "ambiguous" : "unknown"
                if (filter == "all" || filter == "readOnly" || filter == "editable" || filter == state),
                   (matchesValue(entry.key) || matchesValue(entry.value)), !semantic.contains(path) {
                    var row = physical(Array(path.dropLast()), index, key, entry.value, ambiguous,
                                       discoveryTrail: ancestorAmbiguous ? trail : [index])
                    row["state"] = state
                    row["reasonCode"] = ambiguous ? "ambiguousRaw" : "unknownRaw"
                    let editable = row["editable"] as! Bool
                    if filter == "editable" ? editable : (filter != "readOnly" || !editable) { rows.append(row) }
                }
                if case .table(_, let children) = entry.value { visit(children, ancestorAmbiguous: ambiguous) }
            }
        }
        visit(root.entries, ancestorAmbiguous: false)
        return rows
    }

    static func operations(_ value: LuaValue) -> [String] {
        if case .table = value { return ["set", "unset", "addMembership", "removeMembership"] }
        return ["set", "unset"]
    }

    func physical(_ prefix: [Key], _ index: Int?, _ key: Key, _ value: LuaValue, _ ambiguous: Bool,
                  container: Bool = false, discoveryTrail: [Int]? = nil) -> SaveObject {
        let name = key.display
        let warning = zh ? "这是按实际 Lua 类型和路径编辑的原始数据；用途或游戏内影响可能未知。请检查修改和关联效果。"
            : "This edits raw data by its actual Lua type and path. Its purpose or in-game effects may be unknown; inspect the changes and linked effects."
        let item = Self.scalar(value)
        let path = prefix + [key]
        var wire = path.map(Self.wire)
        if container { wire[0] = ["saveContainer": path[0].display] }
        let kind = container ? "save-container:" : "advanced:"
        let suffix: String
        if let discoveryTrail { suffix = discoveryTrail.map(String.init).joined(separator: ".") }
        else { suffix = index.map(String.init) ?? "new" }
        var row: SaveObject = [
            "id": kind + "[" + path.map(\.identity).joined(separator: ",") + "]:" + suffix,
            "domain": "advanced", "rawId": name, "name": name, "englishName": name,
            "path": wire, "valueType": item.type, "value": NSNull(),
            "editable": false, "pathAmbiguous": ambiguous, "mutationKinds": [String](),
        ]
        if item.type == "table" { row["childCount"] = value.entries.count }
        if ambiguous && discoveryTrail != nil {
            row["value"] = item.wire
            row["reason"] = zh ? "此原始路径存在重复键或路径歧义；仅允许只读检查。"
                : "This raw path contains duplicate keys or ambiguous ownership and is read-only."
            return row
        }
        row["warning"] = warning
        row["reason"] = warning
        if ambiguous {
            row["readOnlyReason"] = zh ? "此路径包含重复的物理 Lua 键，无法唯一确定写入目标。"
                : "This path contains duplicate physical Lua keys, so its write target is ambiguous."
            row["readOnlyReasonDiagnostic"] = "Save Editor Advanced path has duplicate physical keys."
            if item.type != "number" { row["value"] = item.wire }
        } else {
            if !container, index != nil, Self.independent(path) {
                row["editable"] = true
                row["mutationKinds"] = Self.operations(value)
            } else {
                row["readOnlyReason"] = zh ? "原生存档编辑器暂时只支持查看这条记录。"
                    : "Native Save Editor can currently only display this record."
            }
            if item.tagged == nil { row["value"] = item.wire }
            else if item.type == "string" { row["valueType"] = "binary" }
            else { row["typedValue"] = item.tagged }
        }
        return row
    }
}
