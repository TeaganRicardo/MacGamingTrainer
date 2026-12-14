import Foundation

extension Hades2SaveAdvanced {
    // Slot zero is the main root. The remaining top-level values have
    // one-based sequence keys and zero-based physical suffixes.
    func payloadRow(_ key: Int, _ value: LuaValue) -> SaveObject {
        var row = physical([.text("payload")], key - 1, .integer(NSNumber(value: key)), value, false, container: true)
        row["editable"] = true
        row["mutationKinds"] = ["set", "unset"]
        row["readOnlyReason"] = nil
        return row
    }

    struct PayloadEdit {
        let key: Int
        let before: LuaValue
        let after: LuaValue?

        var unchanged: Bool { after.map { before.sameEncoding(as: $0) } ?? false }

        func invalidatesDraft(at position: Int) -> Bool {
            guard let after else { return position >= key }
            guard position == key else { return false }
            if case .table = before { return true }
            if case .table = after { return true }
            return false
        }

        init(key: Int, before: LuaValue, operation: String, input: Any?) throws {
            self.key = key
            self.before = before
            // A present nil is a value, not removal. Only an explicit typed
            // node can change the type of the source slot.
            if operation == "unset" { after = nil }
            else if let node = input as? SaveObject { after = try Self.decode(node) }
            else { after = try Self.decode(["luaType": scalar(before).type, "value": input ?? NSNull()]) }
        }

        private static var invalidValue: SaveFailure {
            SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation", "Invalid extra Lua value.")
        }

        private static func decode(_ node: SaveObject, depth: Int = 0) throws -> LuaValue {
            guard depth <= 128, let kind = node["luaType"] as? String else { throw invalidValue }
            if kind == "table" {
                guard let items = node["entries"] as? [SaveObject],
                      let array = BackendFiles.integer(node["arraySize"] ?? 0), (0...items.count).contains(array),
                      BackendFiles.integer(node["hashSize"] ?? (items.count - array)) == items.count - array
                    else { throw invalidValue }
                let entries = try items.map { item -> LuaValue.Entry in
                    guard item.count == 2, let raw = item["key"] as? SaveObject, let value = item["value"] as? SaveObject
                        else { throw invalidValue }
                    let key = try decode(raw, depth: depth + 1)
                    switch key {
                    case .null, .table: throw invalidValue
                    case .number(let bits) where Double(bitPattern: bits).isNaN: throw invalidValue
                    default: return (key, try decode(value, depth: depth + 1))
                    }
                }
                return .table(array: array, entries: entries)
            }
            if kind == "string" { return .string(try stringBytes(node, failure: invalidValue)) }
            let value = node["value"] ?? NSNull()
            if let encoding = node["encoding"], !(encoding is NSNull) {
                guard kind == "number", let token = value as? String else { throw invalidValue }
                switch encoding as? String {
                case "nonfinite" where ["inf", "-inf", "nan"].contains(token):
                    return .number(bits: Double(token)!.bitPattern)
                case "ieee754" where token.utf8.count == 16 && token.allSatisfy(\.isHexDigit):
                    guard let bits = UInt64(token, radix: 16) else { throw invalidValue }
                    return .number(bits: bits.byteSwapped)
                default: throw invalidValue
                }
            }
            if kind == "nil", value is NSNull { return .null }
            if kind == "boolean", let flag = saveBool(value) { return .boolean(flag) }
            if case .number(let number) = (try? Key(component: node))?.lookup {
                return .number(bits: number.bitPattern)
            }
            throw invalidValue
        }

        static func display(_ node: SaveObject) -> Any {
            node["encoding"] == nil ? node["value"] ?? node : node
        }
    }
}
