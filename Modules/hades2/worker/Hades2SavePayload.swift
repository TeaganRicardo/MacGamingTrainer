import Foundation

extension Hades2SaveAdvanced {
    /// Projected byte differences cannot detect an unchanged linked write
    /// or a dependency read by a semantic action. Reserve those exact paths
    /// in the same candidate, including ancestor replacement in either order.
    struct RawPaths {
        let paths: [[Key]]

        init(_ edits: [PayloadEdit] = []) {
            paths = edits.compactMap(\.mainPath)
        }

        func check(_ path: [String]) throws {
            guard !paths.isEmpty else { return }
            let keys = path.map(Key.text)
            if paths.contains(where: { $0.starts(with: keys) || keys.starts(with: $0) }) {
                throw PayloadEdit.conflict
            }
        }
    }

    struct PayloadEdit {
        // The first index selects a serialized value (zero is the main
        // Lua root). Remaining indices are physical table positions.
        private(set) var indices: [Int]
        enum Vector { case header, names, extras }
        let vector: Vector?
        let appendAt: Int?
        let member: (id: String, key: Key)?
        var adding: Bool { appendAt != nil || member != nil }
        let mainPath: [Key]?
        var main: Bool { mainPath != nil }
        let before: LuaValue
        let after: LuaValue?

        // This envelope is one revisable Changes action. Only its verified
        // leaf edits may reach installation, never the submitted main table.
        private(set) var rootLeaves: [Self]?

        var unchanged: Bool {
            if let rootLeaves { return rootLeaves.isEmpty }
            if adding { return after == nil }
            return after.map { before.sameEncoding(as: $0) } ?? false
        }

        var structural: Bool {
            if adding || after == nil { return true }
            if case .table = before { return true }
            if case .table? = after { return true }
            return false
        }

        func invalidatesDraft(at path: [Int], absent: Bool) -> Bool {
            if member != nil { return false }
            if let vector { return appendAt == nil && vector == .extras && path[0] != 0 }
            if after == nil {
                if indices.count == 1 { return path[0] >= indices[0] }
                // Only the final index is serialized in the row ID. Sibling
                // suffixes move, but their descendants retain their own IDs.
                if !absent, path.count == indices.count, path.dropLast() == indices.dropLast(),
                   path.last! > indices.last! { return true }
            }
            return structural && path.starts(with: indices)
        }

        init(row: SaveObject, operation: String, input: Any?) throws {
            vector = row["vector"] as? Vector
            appendAt = row["appendAt"] as? Int
            member = (row["newKey"] as? Key).map { (row["id"] as! String, $0.lookup) }
            indices = vector == nil ? row["payloadIndices"] as! [Int] : []
            mainPath = row["mainPath"] as? [Key]
            before = row["payloadValue"] as! LuaValue
            // A present nil is a value, not removal. Only an explicit typed
            // node can change the type of the source slot.
            if operation == "unset" { after = nil }
            else if let node = input as? SaveObject {
                after = try Self.decode(node, depth: member == nil ? indices.count - 1 : indices.count)
            }
            else { after = try Self.decode(["luaType": scalar(before).type, "value": input ?? NSNull()]) }
        }

        private init(indices: [Int], path: [Key], before: LuaValue, after: LuaValue) {
            self.indices = indices
            mainPath = path
            self.before = before
            self.after = after
            vector = nil
            appendAt = nil
            member = nil
        }

        // The sheet prefills the effective tree, which can already contain
        // pending semantic edits. Only changed leaves belong to this action.
        // Rebind them by typed key to the pinned source, never by display index.
        mutating func planRoot(effective: LuaValue, previous: [Self]) throws {
            var edits = Dictionary(uniqueKeysWithValues: previous.map { ($0.indices, $0) })
            func visit(_ source: LuaValue, _ current: LuaValue, _ proposed: LuaValue,
                       path: [Key], indices: [Int]) throws {
                guard case .table(_, let original) = source, case .table(let array, let entries) = current,
                      case .table(let size, let updated) = proposed, size == array, entries.count == updated.count
                    else { throw Self.invalidValue }
                let duplicates = duplicateKeys(entries)
                let positions = Dictionary(grouping: original.indices, by: { Key(original[$0].key) })
                for (entry, next) in zip(entries, updated) {
                    guard entry.key.sameEncoding(as: next.key) else { throw Self.invalidValue }
                    if entry.value.sameEncoding(as: next.value) { continue }
                    let key = Key(entry.key)
                    guard !duplicates.contains(key),
                          let matches = positions[key], matches.count == 1 else { throw Self.invalidValue }
                    let i = matches[0], child = indices + [i], keys = path + [key]
                    let old = original[i].value
                    switch (entry.value, next.value) {
                    case (.table, .table):
                        try visit(old, entry.value, next.value, path: keys, indices: child)
                    case (.table, _), (_, .table): throw Self.invalidValue
                    default:
                        guard independent(keys) else { throw Self.invalidValue }
                        guard edits[child] != nil || old.sameEncoding(as: entry.value) else { throw Self.conflict }
                        edits[child] = old.sameEncoding(as: next.value) ? nil
                            : Self(indices: child, path: keys, before: old, after: next.value)
                    }
                }
            }
            guard let after else { throw Self.invalidValue }
            try visit(before, effective, after, path: [], indices: [0])
            rootLeaves = Array(edits.values)
        }

        // Review keeps the submitted order and allocation. On disk both
        // sequences are dense vectors in numeric key order, not Lua tables.
        static func sequence(_ value: LuaValue?, in vector: Vector) throws -> [LuaValue] {
            guard case .table(_, let entries)? = value,
                  entries.count <= (vector == .names ? 1_000_000 : 254) else { throw Self.invalidValue }
            var values = [LuaValue?](repeating: nil, count: entries.count)
            for (key, item) in entries {
                guard case .number(let bits) = key, let i = Int(exactly: Double(bitPattern: bits)),
                      i > 0, i <= values.count, values[i - 1] == nil else { throw Self.invalidValue }
                values[i - 1] = item
            }
            return values.map { $0! }
        }

        // Input table order is a review detail; SGB1 has one exact field
        // order per layout. Never default or silently discard cosmetics.
        func headerBytes(_ header: Hades2SaveHeader) throws -> Data {
            guard case .table(_, let entries)? = after else { throw Self.invalidValue }
            var fields = [Key: LuaValue]()
            for entry in entries {
                guard fields.updateValue(entry.value, forKey: Key(entry.key)) == nil else { throw Self.invalidValue }
            }
            guard case .number(let bits)? = fields[.text("game_version")],
                  let version = UInt16(exactly: Double(bitPattern: bits)), Hades2SaveHeader.versions.contains(version)
                else { throw Self.invalidValue }
            if version == 0x11, fields[.text("cosmetics_points")] != nil { throw Self.conflict }
            let layout = headerFields(header, cosmetics: version == 0x12)
            guard fields.count == layout.count else { throw Self.invalidValue }
            var data = Data()
            for field in layout {
                guard let value = fields[.text(field.key)] else { throw Self.invalidValue }
                if field.key == "notable_lua_data" {
                    let names = try Self.sequence(value, in: .names)
                    withUnsafeBytes(of: UInt32(names.count).littleEndian) { data.append(contentsOf: $0) }
                    data.append(try Self.nameBytes(names))
                } else {
                    let width = field.key == "cosmetics_points" ? 4 : header.scalarRanges[field.key]!.count
                    let encoded = try HeaderEdit.encode(field.key, before: scalar(field.value).wire,
                                                        width: width, input: typed(value))
                    data.append(encoded.0)
                }
            }
            return data
        }

        static func additions(_ edits: [Self], to vector: Vector, count: Int) throws -> [LuaValue] {
            let members = edits.filter { $0.vector == vector && $0.appendAt != nil }.sorted { $0.appendAt! < $1.appendAt! }
            guard count + members.count <= (vector == .names ? 1_000_000 : 254) else { throw invalidValue }
            return try members.enumerated().map { offset, member in
                guard member.appendAt == count + offset + 1, let value = member.after else { throw invalidValue }
                return value
            }
        }

        static func nameBytes(_ names: [LuaValue]) throws -> Data {
            var data = Data()
            for name in names {
                guard case .string(let bytes) = name, bytes.count <= Hades2SaveHeader.maxTextBytes,
                      String(data: bytes, encoding: .utf8) != nil else { throw Self.invalidValue }
                withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { data.append(contentsOf: $0) }
                data.append(bytes)
            }
            return data
        }

        // The semantic projection may have inserted or removed siblings.
        // Follow the original typed keys, never a shifted physical offset.
        // A changed key sequence with duplicates owns that entire table.
        private func projected(from source: LuaValue, to candidate: LuaValue) throws -> Self {
            var old = source, new = candidate, result = self
            for depth in indices.indices.dropFirst() {
                let entry = old.entries[indices[depth]]
                let key = Key(entry.key)
                guard !old.ambiguousChange(to: new),
                      let index = new.entries.firstIndex(where: { Key($0.key) == key }) else { throw Self.conflict }
                result.indices[depth] = index
                old = entry.value
                new = new.entries[index].value
            }
            if let member {
                guard case .table = new, !old.ambiguousChange(to: new),
                      !new.entries.contains(where: { Key($0.key) == member.key }) else { throw Self.conflict }
            } else if !before.sameEncoding(as: new) { throw Self.conflict }
            return result
        }

        static var conflict: SaveFailure {
            SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                        "Save Editor Advanced actions overlap; revise or remove the existing action first.")
        }

        // Install from the end of each table so deleting an earlier entry
        // never retargets another edit. Equal/ancestor paths sort together.
        static func install(_ edits: [Self], source: LuaValue, in file: inout Hades2SaveDocument) throws {
            let extraCount = edits.count { !$0.main }
            let ordered = try edits.map { edit in
                try edit.main ? edit.projected(from: source, to: file.values[0]) : edit
            }.sorted {
                if $0.indices != $1.indices { return $1.indices.lexicographicallyPrecedes($0.indices) }
                // Appends address the parent, after all existing children.
                // Match Python's Advanced ID order vs native container key order.
                guard let left = $0.member, let right = $1.member else { return $0.member != nil }
                if $0.main { return left.id.utf8.lexicographicallyPrecedes(right.id.utf8) }
                switch (left.key, right.key) {
                case let (.boolean(a), .boolean(b)): return !a && b
                case let (.number(a), .number(b)): return a < b
                case let (.string(a), .string(b)): return Key.scalars(a).lexicographicallyPrecedes(Key.scalars(b))
                case (.boolean, _), (.number, .string): return true
                default: return false
                }
            }
            for (i, edit) in ordered.enumerated() {
                if (edit.indices.count == 1 && edit.after == nil && extraCount > 1)
                    || (edit.member == nil && i > 0 && ordered[i - 1].indices.starts(with: edit.indices)) {
                    throw conflict
                }
                let slot = edit.indices[0]
                let value = try edit.replacing(file.values[slot], at: edit.indices.dropFirst())
                file.replacePayload(slot, with: value)
            }
        }

        private func replacing(_ value: LuaValue, at path: ArraySlice<Int>) throws -> LuaValue? {
            guard let index = path.first else {
                guard let member else { return after }
                guard case .table(let array, var entries) = value, let after,
                      !entries.contains(where: { Key($0.key) == member.key }) else { throw Self.conflict }
                let key: LuaValue
                switch member.key {
                case .string(let bytes): key = .string(bytes)
                case .number(let n): key = .number(bits: n.bitPattern)
                case .boolean(let flag): key = .boolean(flag)
                case .integer: preconditionFailure("Expected a canonical Lua key")
                }
                entries.append((key, after))
                return .table(array: array, entries: entries)
            }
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
            SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation", "Invalid Lua payload value.")
        }

        private static func decode(_ node: SaveObject, depth: Int = 0) throws -> LuaValue {
            guard depth <= 128 else {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation", "Luabins nesting exceeds 128.")
            }
            guard let kind = node["luaType"] as? String else { throw invalidValue }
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
