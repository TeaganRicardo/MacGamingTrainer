import Foundation

private let invalid = SaveFailure(
    "save_editor_invalid", "hades.saveEditor.error.invalidTypedValue", "Invalid typed Lua entry.")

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

extension HadesLuaValue {
    static func typedScalar(_ value: Any?) throws -> Self {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                  "Expected a typed Lua scalar.")
        guard let typed = value as? SaveObject, let kind = typed["luaType"] as? String else { throw invalid }
        let plain = typed["encoding"] == nil || typed["encoding"] is NSNull
        switch kind {
        case "nil" where plain: return .none
        case "boolean" where plain:
            guard let flag = saveBool(typed["value"]) else { throw invalid }
            return .boolean(flag)
        case "number": return .number(bits: try typedNumber(value).bitPattern)
        case "string":
            guard let text = typed["value"] as? String else { throw invalid }
            if plain { return .string(Data(text.utf8)) }
            // Foundation can decode "====" as a NUL. Require complete quartets and
            // at most two trailing pads, but keep Python's tolerance of nonzero pad bits.
            let padding = text.hasSuffix("==") ? 2 : text.hasSuffix("=") ? 1 : 0
            guard typed["encoding"] as? String == "base64", text.utf8.count % 4 == 0,
                  text.utf8.dropLast(padding).allSatisfy({ byte in
                      switch byte {
                      case 65...90, 97...122, 48...57, 43, 47: return true
                      default: return false
                      }
                  }), let bytes = Data(base64Encoded: text) else { throw invalid }
            return .string(bytes)
        default: throw invalid
        }
    }
}

extension HadesLuaValue {
    static func tree(_ input: Any?, depth: Int = 0, requireSizes: Bool = false) throws -> Self {
        guard let node = input as? SaveObject, node["luaType"] as? String == "table" else {
            return try .typedScalar(input)
        }
        guard depth < 250, let rows = node["entries"] as? [SaveObject],
              !requireSizes || (node["arraySize"] != nil && node["hashSize"] != nil) else { throw invalid }
        let flat = node["encoding"] as? String == "pairs"
        guard flat ? rows.count.isMultiple(of: 2) : node["encoding"] == nil || node["encoding"] is NSNull else {
            throw invalid
        }
        let count = flat ? rows.count / 2 : rows.count
        guard let array = BackendFiles.integer(node["arraySize"] ?? 0), (0...count).contains(array),
            BackendFiles.integer(node["hashSize"] ?? (count - array)) == count - array
        else { throw invalid }
        var entries = [Entry]()
        for i in 0..<count {
            let key: Any
            let value: Any
            if flat {
                key = rows[i * 2]
                value = rows[i * 2 + 1]
            } else {
                guard rows[i].count == 2, let k = rows[i]["key"], let v = rows[i]["value"] else { throw invalid }
                key = k
                value = v
            }
            entries.append((try tree(key, depth: depth + 1, requireSizes: requireSizes), try tree(value, depth: depth + 1, requireSizes: requireSizes)))
        }
        return .table(arrayCount: array, entries: entries)
    }

    func same(_ other: Self) -> Bool {
        switch (self, other) {
        case (.none, .none): return true
        case (.boolean(let a), .boolean(let b)): return a == b
        case (.number(let a), .number(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        case (.table(let a, let p), .table(let b, let q)):
            return a == b && p.count == q.count && zip(p, q).allSatisfy { $0.key.same($1.key) && $0.value.same($1.value) }
        default: return false
        }
    }
}
