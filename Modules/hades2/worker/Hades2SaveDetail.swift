import Foundation

extension Hades2SaveAdvanced {
    // Existing keys match their encoded identity directly. For a missing
    // key Foundation cannot decode Python's lone low-surrogate byte escapes.
    // Preserve escaped backslashes and valid pairs; decode all other text
    // with Foundation, then require the canonical byte-for-byte ID below.
    private static let byteEscapes = try! NSRegularExpression(
        pattern: #"\\\\|\\ud[89ab][0-9a-f]{2}\\ud[c-f][0-9a-f]{2}|\\udc([89a-f][0-9a-f])"#)

    private static func newKey(_ token: Substring) throws -> Key {
        if let raw = try? JSONSerialization.jsonObject(with: Data(token.utf8), options: .fragmentsAllowed) {
            return try Key(component: raw)
        }
        guard token.first == "\"", token.last == "\"", token.contains("\\udc") else { throw invalid }
        let body = String(token.dropFirst().dropLast())
        var bytes = Data(), start = body.startIndex
        func appendText(until end: String.Index) throws {
            let json = Data("\"\(body[start..<end])\"".utf8)
            guard let text = try JSONSerialization.jsonObject(with: json, options: .fragmentsAllowed) as? String
                else { throw invalid }
            bytes.append(contentsOf: text.utf8)
        }
        for match in byteEscapes.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            guard let hex = Range(match.range(at: 1), in: body), let escape = Range(match.range, in: body) else { continue }
            try appendText(until: escape.lowerBound)
            bytes.append(UInt8(body[hex], radix: 16)!)
            start = escape.upperBound
        }
        try appendText(until: body.endIndex)
        return .string(bytes)
    }

    // Match the opaque token against actual source keys, not a lossy decoded
    // JSON string: Lua may contain arbitrary bytes escaped as unpaired surrogates.
    // A parent path from the Host can spell an integral Lua number as 1 or 1.0.
    private static func consume(_ path: inout Substring, in owner: LuaValue) throws -> (Key, Int) {
        for (index, entry) in owner.entries.enumerated() {
            let key = Key(entry.key)
            var spellings = [key]
            if case .number(let value) = key {
                // Lua compares both zero signs equal. Query retains the
                // caller's numeric spelling only for parent components.
                if value == 0 { spellings.append(.number(-value)) }
                if let n = Int64(exactly: value) { spellings.append(.integer(NSNumber(value: n))) }
                else if let n = UInt64(exactly: value) { spellings.append(.integer(NSNumber(value: n))) }
            }
            for spelling in spellings {
                let token = spelling.identity
                if path == token || path.hasPrefix(token + ",") {
                    path = path.dropFirst(token.count)
                    return (spelling, index)
                }
            }
        }
        throw invalid
    }

    // Stage and Detail must agree on the exact physical owner, including
    // duplicate ancestors, numeric parent spellings and the original suffix.
    func resolve(_ id: String, original: Hades2SaveDocument) throws
            -> (row: SaveObject, path: [Key], indices: [Int], value: LuaValue) {
        let container = id.hasPrefix("save-container:")
        let prefix = container ? "save-container:[" : "advanced:["
        guard id.hasPrefix(prefix), let end = id.lastIndex(of: "]"), end >= id.index(id.startIndex, offsetBy: prefix.count),
              id[end...].hasPrefix("]:") else { throw Self.invalid }
        let suffix = id[end...].dropFirst(2)
        var remaining = id[..<end].dropFirst(prefix.count)
        var owner = container ? Self.containerView(original) : original.values[0]
        var path = [Key](), indices = [Int]()
        var row: SaveObject
        while true {
            guard path.count < 130, case .table = owner else { throw Self.invalid }
            if suffix == "new", let key = try? Self.newKey(remaining) {
                guard try Self.child(key, of: owner) == nil else { throw Self.invalid }
                row = physical(path, nil, key, .null, false, container: container)
                if container {
                    if path == [.text("payload")] || path == [.text("header"), .text("notable_lua_data")] {
                        guard case .integer(let position) = key, position.intValue > owner.entries.count else {
                            throw Self.invalid
                        }
                        if path.first == .text("header") {
                            row["englishName"] = Self.notable.en
                            row["name"] = zh ? Self.notable.cn : Self.notable.en
                        }
                    } else if path.first != .text("payload") || path.count < 2 { throw Self.invalid }
                }
                // Only an independently editable table can own a new key.
                // Linked fields remain visible when created by semantic edits.
                if container || Self.independent(path.isEmpty ? [key] : path) {
                    row["editable"] = true
                    row["mutationKinds"] = ["set", "unset"]
                    row["readOnlyReason"] = nil
                }
                path.append(key)
                owner = .null
                break
            }
            let (key, position) = try Self.consume(&remaining, in: owner)
            indices.append(position)
            path.append(key)
            guard let child = try Self.child(key, of: owner) else { throw Self.invalid }
            if remaining.isEmpty {
                guard let index = Int(suffix), index == position else { throw Self.invalid }
                // Reuse Query's row, including names, types and read-only
                // permissions. Container roots follow all physical Lua keys.
                var parent = path.dropLast().map(Self.wire)
                if container && !parent.isEmpty { parent[0] = ["saveContainer": path[0].display] }
                let offset = container && parent.isEmpty ? original.values[0].entries.count + index : index
                let page = try browse(original, path: parent, search: "", offset: offset, limit: 1)
                guard let item = page.items.first else { throw Self.invalid }
                row = item
                owner = child
                break
            }
            guard remaining.first == ",", !container || path != [.text("main")] else { throw Self.invalid }
            remaining.removeFirst()
            owner = child
        }
        // Verify the complete source identity before building the candidate.
        // Its physical offsets can change; follow only the original typed keys.
        guard (row["id"] as? String)?.utf8.elementsEqual(id.utf8) == true else { throw Self.invalid }
        return (row, path, indices, owner)
    }

    func detail(_ id: String, original: Hades2SaveDocument,
                effective: () throws -> Hades2SaveDocument) throws -> SaveObject {
        let source = try resolve(id, original: original)
        var row = source.row
        let container = id.hasPrefix("save-container:")
        let candidate = try effective()
        var value: LuaValue? = container ? Self.containerView(candidate) : candidate.values[0]
        for key in source.path {
            guard let current = value else { break }
            value = try Self.child(key, of: current)
        }
        row["entryId"] = id
        row["sourcePresent"] = !id.hasSuffix(":new")
        row["effectivePresent"] = value != nil
        row["typedValue"] = Self.typed(value ?? .null)
        return row
    }
}
