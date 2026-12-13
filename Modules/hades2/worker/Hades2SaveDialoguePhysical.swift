import Foundation

/// Non-text keys and binary choices in the dialogue tables use the existing
/// physical occurrence wire format. No nested table is decoded into an action.
extension Hades2SaveNarrative {
    enum Key: Hashable {
        case string(Data), number(Double), boolean(Bool)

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
            case .number(let number): String(number)
            case .boolean(let flag): flag ? "True" : "False"
            }
        }

        var identity: String {
            switch self {
            case .boolean(let flag): return String(flag)
            case .number(let x):
                return x.isFinite ? String(x) : #"{"luaType":"number","encoding":"nonfinite","value":"\#(x)"}"#
            case .string(let bytes):
                // Match the escaped path token, including Python's surrogate
                // escapes for individual non-UTF8 Lua bytes.
                var result = "\""
                var index = bytes.startIndex
                while index < bytes.endIndex {
                    var decoder = UTF8(), tail = bytes[index...].makeIterator()
                    switch decoder.decode(&tail) {
                    case .scalarValue(let scalar):
                        index += scalar.utf8.count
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
                    case .error:
                        result += String(format: "\\udc%02x", bytes[index])
                        index += 1
                    case .emptyInput: preconditionFailure("Missing path byte")
                    }
                }
                return result + "\""
            }
        }
    }

    private func scalar(_ value: LuaValue) -> (type: String, wire: Any, tagged: SaveObject?) {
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

    func physical(_ owner: String, _ index: Int, _ entry: LuaValue.Entry, _ ambiguous: Bool) -> SaveObject {
        let key = Key(entry.key)
        let name = key.display
        let warning = zh ? "这是按实际 Lua 类型和路径编辑的原始数据；用途或游戏内影响可能未知。请检查修改和关联效果。"
            : "This edits raw data by its actual Lua type and path. Its purpose or in-game effects may be unknown; inspect the changes and linked effects."
        let item = scalar(entry.value)
        let pathKey: Any
        if case .number(let n) = key, n.isFinite { pathKey = n }
        else { pathKey = scalar(entry.key).wire }
        var row: SaveObject = [
            "id": #"advanced:["GameState","\#(owner)",\#(key.identity)]:\#(index)"#,
            "domain": "advanced", "rawId": name, "name": name, "englishName": name,
            "path": ["GameState", owner, pathKey], "valueType": item.type, "value": NSNull(),
            "warning": warning, "reason": warning, "editable": !ambiguous, "pathAmbiguous": ambiguous,
        ]
        if item.type == "table" { row["childCount"] = entry.value.entries.count }
        if ambiguous {
            row["mutationKinds"] = [String]()
            row["readOnlyReason"] = zh ? "此路径包含重复的物理 Lua 键，无法唯一确定写入目标。"
                : "This path contains duplicate physical Lua keys, so its write target is ambiguous."
            row["readOnlyReasonDiagnostic"] = "Save Editor Advanced path has duplicate physical keys."
            if item.type != "number" { row["value"] = item.wire }
        } else {
            row["mutationKinds"] = item.type == "table" ? ["set", "unset", "addMembership", "removeMembership"] : ["set", "unset"]
            if item.tagged == nil { row["value"] = item.wire }
            else if item.type == "string" { row["valueType"] = "binary" }
            else { row["typedValue"] = item.tagged }
        }
        return row
    }
}
