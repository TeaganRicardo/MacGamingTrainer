import Foundation

extension Hades2SaveAdvanced {
    struct PayloadEdit {
        // Physical indices relative to the extra-value sequence, not names.
        // The first is zero-based here, excluding the document's main root.
        let indices: [Int]
        let before: LuaValue
        let after: LuaValue?

        var unchanged: Bool { after.map { before.sameEncoding(as: $0) } ?? false }

        func invalidatesDraft(at path: [Int]) -> Bool {
            if after == nil {
                if indices.count == 1 { return path[0] >= indices[0] }
                // Only the final index is serialized in the row ID. Sibling
                // suffixes move, but their descendants retain their own IDs.
                if path.count == indices.count, path.dropLast() == indices.dropLast(),
                   path.last! > indices.last! { return true }
                return path.starts(with: indices)
            }
            guard path.starts(with: indices) else { return false }
            if case .table = before { return true }
            if case .table? = after { return true }
            return false
        }

        init(row: SaveObject, operation: String, input: Any?) throws {
            indices = row["payloadIndices"] as! [Int]
            before = row["payloadValue"] as! LuaValue
            // A present nil is a value, not removal. Only an explicit typed
            // node can change the type of the source slot.
            if operation == "unset" { after = nil }
            else if let node = input as? SaveObject { after = try Self.decode(node, depth: indices.count - 1) }
            else { after = try Self.decode(["luaType": scalar(before).type, "value": input ?? NSNull()]) }
        }

        // Install from the end of each table so deleting an earlier entry
        // never retargets another edit. Equal/ancestor paths sort together.
        static func install(_ edits: [Self], in file: inout Hades2SaveDocument) throws {
            let ordered = edits.sorted { $1.indices.lexicographicallyPrecedes($0.indices) }
            for (i, edit) in ordered.enumerated() {
                if (edit.indices.count == 1 && edit.after == nil && edits.count > 1)
                    || (i > 0 && ordered[i - 1].indices.starts(with: edit.indices)) {
                    throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                      "Save Editor Advanced actions overlap; revise or remove the existing action first.")
                }
                let slot = edit.indices[0] + 1
                let value = try edit.replacing(file.values[slot], at: edit.indices.dropFirst())
                file.replaceExtra(slot, with: value)
            }
        }

        private func replacing(_ value: LuaValue, at path: ArraySlice<Int>) throws -> LuaValue? {
            guard let index = path.first else { return after }
            guard case .table(var array, var entries) = value else { throw Self.invalidValue }
            if let updated = try replacing(entries[index].value, at: path.dropFirst()) {
                entries[index].value = updated
            } else {
                entries.remove(at: index)
                if index < array { array -= 1 }
            }
            return .table(array: array, entries: entries)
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
