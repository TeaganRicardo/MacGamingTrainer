import Foundation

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

/// Relationship identity belongs to the physical occurrence (including duplicates), not the NPC name.
/// Only catalogue-backed records may enter the ordinary domain; unknown fields stay in Advanced.
extension HadesLuaBrowser {
    private static let owners = ["Gift", "NPCInteractions", "AssistUnlocks"]
    private static let labels = [
        "GameState": ["长期进度", "Persistent progress"],
        "Gift": ["关系与赠礼", "Relationships and gifts"],
        "Value": ["赠礼进度", "Gift progress"],
        "NewTraits": ["新获信物与效果", "Newly granted traits"],
        "NPCInteractions": ["角色互动次数", "Character interaction counts"],
        "AssistUnlocks": ["伙伴解锁", "Companion unlocks"],
    ]

    private func label(_ key: HadesLuaValue, _ locale: String, _ catalog: HadesSaveCatalog) -> String {
        let name = key.display
        return catalog.names[name]?[locale] ?? Self.labels[name]?[locale == "zh-CN" ? 0 : 1] ?? name
    }

    func relationship(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (2...5).contains(keys.count), case .string(let state) = keys[0], state.elementsEqual("GameState".utf8),
              case .string(let ownerKey) = keys[1], let root = Self.owners.first(where: { ownerKey.elementsEqual($0.utf8) })
        else { return nil }
        let catalog = try HadesSaveCatalog.shared.get()
        let ids = catalog.nativeIds
        if keys.count >= 3 {
            let options = root == "AssistUnlocks" ? ids.traits : ids.characters
            guard case .string(let raw) = keys[2], let name = String(data: raw, encoding: .utf8),
                  let known = options.firstIndex(of: name), options[known].utf8.elementsEqual(raw),
                  catalog.names[name] != nil, !ids.diagnostics.contains(name) else { return nil }
        }
        if keys.count >= 4 {
            guard root == "Gift", case .string(let field) = keys[3],
                  field == Data("NewTraits".utf8) || (keys.count == 4 && field == Data("Value".utf8)) else { return nil }
        }
        var name = label(keys.last!, language, catalog), english = label(keys.last!, "en", catalog)
        if keys.count == 5 {
            guard case .number(let bits) = keys[4] else { return nil }
            let index = Double(bitPattern: bits)
            guard index.isFinite, index >= 1, index.rounded() == index else { return nil }
            let suffix = String(format: " #%.0f", index)
            english = "Newly granted trait" + suffix
            name = language == "zh-CN" ? "新获信物与效果" + suffix : english
        }
        // All roots share GameState. Each character/companion owns its descendants;
        // indexed grants form one subgroup under that character's NewTraits table.
        let owner = keys.count >= 3 ? 2 : 0
        let group = keys.count == 5 ? 3 : (keys.count >= 3 ? 1 : 0)
        let groupID = keys.count == 5 ? path[4] : path[owner + 1]
        let table = item.kind == "table", editable = keys.count >= 3 && !table
        var row: SaveObject = [
            "id": path.last!, "baselineGeneration": generation, "name": name, "englishName": english,
            "group": label(keys[group], language, catalog), "groupId": groupID,
            "owner": label(keys[owner], language, catalog), "ownerId": path[owner + 1],
            "valueType": item.kind, "displayValue": item.display, "hasChildren": table, "editable": editable,
            "operations": editable ? ["set"] : [], "warning": Self.physicalWarning(language),
        ]
        if full || !table { row["typedValue"] = item.typed }
        return row
    }

    func relationships(_ params: SaveObject) throws -> SaveObject {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery",
                                  "Invalid relationship query, owner or page.")
        guard let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit),
              let query = (params["query"] ?? "") as? String, query.unicodeScalars.count <= 256 else { throw invalid }
        let catalog = try HadesSaveCatalog.shared.get()
        let words = HadesCatalog.folded(query).split(whereSeparator: \.isWhitespace)
        var breadcrumbs = [[String: String]]()
        var groups = [String: [SaveObject]](), order = [String](), matches = Set<String>()
        func visit(_ node: HadesLuaValue, _ path: [String], _ keys: [HadesLuaValue], depth: Int, include: Bool) throws {
            guard let row = try relationship(node, path: path, keys: keys, full: false) else {
                if !include { throw invalid }
                return
            }
            if include {
                let owner = row["ownerId"] as! String
                if groups[owner] == nil { order.append(owner) }
                groups[owner, default: []].append(row)
                if !words.isEmpty && !matches.contains(owner) {
                    var terms = ["name", "englishName", "owner", "group", "displayValue"].compactMap { row[$0] as? String }
                    for key in keys { terms += [label(key, "en", catalog), label(key, "zh-CN", catalog)] }
                    if keys.count == 5 { terms.append("新获信物与效果 #" + keys.last!.display) }
                    let text = HadesCatalog.folded(terms.joined(separator: " "))
                    if words.allSatisfy({ text.range(of: $0, options: .literal) != nil }) { matches.insert(owner) }
                }
            }
            guard keys.count < 5, depth > 0 || !query.isEmpty, case .table(_, let entries) = node else { return }
            for (i, entry) in entries.enumerated() {
                try visit(entry.value, path + [path.last! + "/\(i * 2 + 1)"], keys + [entry.key], depth: depth - 1, include: true)
            }
        }
        if let parent = params["parentId"], !(parent is NSNull) {
            guard let id = parent as? String else { throw invalid }
            let (node, path, keys, tokens) = try resolve(id)
            guard Self.isGlobalValue(tokens), case .table = node else { throw invalid }
            breadcrumbs = zip(path, ["Lua"] + keys.map { label($0, language, catalog) }).map { ["id": $0, "name": $1] }
            try visit(node, path, keys, depth: 1, include: false)
        } else {
            // An ambiguous domain root isn't a unique ordinary owner. Its children still
            // have occurrence-specific IDs when navigated physically.
            func unique(_ item: HadesLuaValue, _ key: String) -> (String, HadesLuaValue)? {
                guard case .table(_, let entries) = item else { return nil }
                let target = HadesCatalogKey.text(Data(key.utf8))
                let indexes = entries.indices.filter { target.matches(entries[$0].key) }
                guard indexes.count == 1, let i = indexes.first else { return nil }
                return ("/\(i * 2 + 1)", entries[i].value)
            }
            let root = prefix + "0"
            if let (slot, state) = unique(document.values[0], "GameState") {
                for key in Self.owners {
                    guard let (child, node) = unique(state, key) else { continue }
                    try visit(node, [root, root + slot, root + slot + child],
                              [.string(Data("GameState".utf8)), .string(Data(key.utf8))], depth: 2, include: true)
                }
            }
        }
        var rows = [SaveObject](), total = 0, start = offset
        for owner in order where words.isEmpty || matches.contains(owner) {
            let group = groups[owner]!
            if total + group.count > offset && rows.count < limit {
                if rows.isEmpty { start = total }
                rows += group
            }
            total += group.count
        }
        return ["workspaceId": params["workspaceId"]!, "baselineGeneration": generation, "rows": rows, "total": total,
                "offset": start, "limit": rows.count, "nextOffset": start + rows.count,
                "parentId": params["parentId"] ?? NSNull(), "breadcrumbs": breadcrumbs]
    }
}
