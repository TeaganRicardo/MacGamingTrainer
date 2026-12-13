import Foundation

extension HadesLuaBrowser {
    static let summaryID = "h:notable_lua_data"
    static let headerIDs = [
        "h:timestamp", "h:location", "h:completed_runs", "h:accumulated_meta_points",
        "h:active_shrine_points", "h:easy_mode", "h:hard_mode", summaryID,
        "h:map_name", "h:next_map_name",
    ]

    // The SGB1 summary is a string vector. Its Lua table shape is part of the
    // pending edit; only the ordered byte strings are stored in the header.
    static func summaryLabels(_ wire: Any?) throws -> (arrayCount: Int, labels: [Data]) {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                  "Expected an ordered table with matching array and hash counts.")
        let invalidList = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                                      "Summary labels must be consecutive one-based strings.")
        guard let table = wire as? SaveObject, table["luaType"] as? String == "table" else { throw invalidList }
        guard let rows = table["entries"] as? [SaveObject] else { throw invalid }
        let pairs = table["encoding"] as? String == "pairs"
        guard pairs ? rows.count.isMultiple(of: 2) : table["encoding"] == nil || table["encoding"] is NSNull else {
            throw invalid
        }
        let count = pairs ? rows.count / 2 : rows.count
        guard let array = BackendFiles.integer(table["arraySize"] ?? 0), (0...count).contains(array),
              BackendFiles.integer(table["hashSize"] ?? (count - array)) == count - array else { throw invalid }
        var labels = [Data]()
        for index in 0..<count {
            let key, value: Any
            if pairs {
                key = rows[2 * index]
                value = rows[2 * index + 1]
            } else {
                let pair = rows[index]
                guard pair.count == 2, let k = pair["key"], let v = pair["value"] else { throw invalid }
                key = k
                value = v
            }
            guard case .number(let bits) = try HadesLuaValue.typedScalar(key), Double(bitPattern: bits) == Double(index + 1),
                  case .string(let bytes) = try HadesLuaValue.typedScalar(value) else { throw invalidList }
            labels.append(bytes)
        }
        return (array, labels)
    }

    func headerValue(_ id: String) throws -> HadesLuaValue {
        let header = document.header
        let value: HadesLuaValue
        switch id {
        case "h:timestamp": value = .string(Data(String(header.timestamp).utf8))
        case "h:location": value = .string(header.location)
        case "h:completed_runs": value = .number(bits: Double(header.completedRuns).bitPattern)
        case "h:accumulated_meta_points": value = .number(bits: Double(header.accumulatedMetaPoints).bitPattern)
        case "h:active_shrine_points": value = .number(bits: Double(header.activeShrinePoints).bitPattern)
        case "h:easy_mode": value = .number(bits: Double(header.easyMode).bitPattern)
        case "h:hard_mode": value = .number(bits: Double(header.hardMode).bitPattern)
        case Self.summaryID:
            value = .table(arrayCount: header.notable.count, entries: header.notable.enumerated().map {
                (.number(bits: Double($0.offset + 1).bitPattern), .string($0.element))
            })
        case "h:map_name": value = .string(header.map)
        case "h:next_map_name": value = .string(header.nextMap)
        default: throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery", "Unknown SGB1 field.")
        }
        return value
    }

    func headerRow(_ id: String, catalog: HadesSaveCatalog) throws -> SaveObject {
        let key = HadesLuaValue.string(Data(id.utf8.dropFirst(2)))
        let value = try headerValue(id)
        return [
            "id": id, "baselineGeneration": generation, "name": label(key, language, catalog),
            "englishName": label(key, "en", catalog), "group": language == "zh-CN" ? "文件头" : "File header",
            "owner": "SGB1", "ownerId": "header", "groupId": "header", "valueType": value.kind,
            "displayValue": value.display, "typedValue": value.typed, "hasChildren": false,
            "editable": true, "operations": ["set"], "warning": Self.physicalWarning(language),
        ]
    }

    // Even unknown fields under a recognized entity keep its group boundary.
    private static func rawEntity(_ keys: [HadesLuaValue]) -> Int? {
        switch keys.first?.display {
        case "TextLinesRecord": return 2
        case "CodexStatus": return 3
        case "GameState":
            guard keys.count >= 3 else { return nil }
            let owner = keys[1].display
            guard owner.utf8.allSatisfy({ $0 < 128 }) else { return nil }
            if relationshipRoots.contains(owner) || narrativeRoots.contains(owner) { return 3 }
            switch owner {
            case "WeaponUnlocks", "LastWeaponUpgradeData", "KeepsakeChambers", "RunHistory",
                 "TimesClearedWeapon", "WeaponRecordsClearTime", "WeaponRecordsShrinePoints": return 3
            default: return nil
            }
        default: return nil
        }
    }

    /// Interpret labels, not capabilities: a table key or an extra Lua root
    /// may have the same name as an editable global without being one.
    func rawRow(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], tokens: [Int], full: Bool,
                catalog: HadesSaveCatalog) throws -> (row: SaveObject, known: Bool) {
        let zh = language == "zh-CN"
        guard !keys.isEmpty else {
            let owner = "root:\(tokens[0])"
            var root: SaveObject = [
                "id": path[0], "baselineGeneration": generation, "name": zh ? "保存的全局状态" : "Saved globals",
                "englishName": "Saved globals", "group": zh ? "全局状态" : "Global state", "groupId": owner,
                "owner": "", "ownerId": owner, "valueType": item.kind, "displayValue": item.display,
                "hasChildren": item.kind == "table", "editable": false, "operations": [String](),
            ]
            if full || item.kind != "table" { root["typedValue"] = item.typed }
            return (root, false)
        }
        let key = tokens.last!.isMultiple(of: 2)
        let sceneKey = key && keys.count == 2 && keys[0].display == "TextLinesRecord"
        let purpose = sceneKey ? nil : try ordinaryRow(item, path: path, keys: keys, full: full)
        var row = purpose ?? storedRow(item, path: path, keys: keys, full: full, catalog: catalog,
                                       entity: Self.rawEntity(keys))
        if key { row["name"] = (row["name"] as! String) + (zh ? " · 键" : " · key") }
        let hero = keys.count == 3 && Self.heroField(keys.map(\.display), tokens: tokens)
        if !hero || (!key && item.kind != "number") { row.removeValue(forKey: "warning") }
        if key || !hero || item.kind != "number" {
            row["editable"] = false
            row["operations"] = [String]()
        }
        return (row, purpose != nil)
    }

    func advancedPage(_ params: SaveObject) throws -> SaveObject {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery", "Invalid table or page.")
        guard let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit),
              let query = (params["query"] ?? "") as? String, query.unicodeScalars.count <= 256 else { throw invalid }
        let catalog = try HadesSaveCatalog.shared.get()
        let words = HadesCatalog.folded(query).split(whereSeparator: \.isWhitespace)
        var rows = [SaveObject](), total = 0, start = offset
        var breadcrumbs = [[String: String]]()

        // Header, root and value/key pairs are contiguous owners. Stream the
        // matching groups; a limit or offset never splits one in two.
        func accept(_ group: [SaveObject]) {
            if total + group.count > offset && rows.count < limit {
                if rows.isEmpty { start = total }
                rows += group
            }
            total += group.count
        }
        func walk(_ node: HadesLuaValue, path: [String], keys: [HadesLuaValue], tokens: [Int]) throws {
            guard case .table(_, let entries) = node else { return }
            let base = path.last!
            let end = total + entries.count * 2
            // Without a search, only expand the requested window, even on
            // later pages of a large table. A nonempty query follows both
            // sides of every pair, including tables used as keys.
            let first = query.isEmpty ? max(0, (offset - total) / 2) : 0
            if query.isEmpty { total += min(first, entries.count) * 2 }
            for i in entries.indices.dropFirst(first) {
                if query.isEmpty && rows.count >= limit { break }
                let entry = entries[i]
                let childKeys = keys + [entry.key]
                let valueID = base + "/\(2 * i + 1)", keyID = base + "/\(2 * i)"
                let title = label(entry.key, language, catalog) + " · \(i + 1)"
                var pair = [SaveObject](), matched = words.isEmpty
                for (item, id, slot) in [(entry.value, valueID, 2 * i + 1), (entry.key, keyID, 2 * i)] {
                    let projection = try rawRow(item, path: path + [id], keys: childKeys,
                                                  tokens: tokens + [slot], full: false, catalog: catalog)
                    var row = projection.row
                    row["owner"] = title
                    row["ownerId"] = valueID
                    if !matched { matched = try matchesSearch(row, keys: childKeys, words: words, catalog: catalog, known: projection.known) }
                    pair.append(row)
                }
                if matched { accept(pair) }
                if !query.isEmpty, case .table = entry.key {
                    try walk(entry.key, path: path + [keyID], keys: childKeys, tokens: tokens + [2 * i])
                }
                if !query.isEmpty, case .table = entry.value {
                    try walk(entry.value, path: path + [valueID], keys: childKeys, tokens: tokens + [2 * i + 1])
                }
            }
            if query.isEmpty { total = end }
        }

        if let parent = params["parentId"], !(parent is NSNull) {
            guard let id = parent as? String else { throw invalid }
            let (node, path, keys, tokens) = try resolve(id)
            guard case .table = node else { throw invalid }
            breadcrumbs = zip(path, ["Lua"] + keys.map { label($0, language, catalog) }).map { ["id": $0, "name": $1] }
            try walk(node, path: path, keys: keys, tokens: tokens)
        } else {
            if !words.isEmpty || offset < Self.headerIDs.count {
                let header = try Self.headerIDs.map { try headerRow($0, catalog: catalog) }
                let matched = try header.contains { row in
                    let key = HadesLuaValue.string(Data((row["id"] as! String).utf8.dropFirst(2)))
                    return try matchesSearch(row, keys: [key], words: words, catalog: catalog, known: false)
                }
                if matched { accept(header) }
            } else { total = Self.headerIDs.count }
            for (index, node) in document.values.enumerated() {
                let path = [prefix + String(index)]
                if words.isEmpty && (total < offset || rows.count >= limit) {
                    total += 1
                } else {
                    let root = try rawRow(node, path: path, keys: [], tokens: [index], full: false, catalog: catalog).row
                    if try matchesSearch(root, keys: [], words: words, catalog: catalog, known: false) { accept([root]) }
                }
                try walk(node, path: path, keys: [], tokens: [index])
            }
        }
        return ["workspaceId": params["workspaceId"]!, "baselineGeneration": generation, "parentId": params["parentId"] ?? NSNull(),
                "breadcrumbs": breadcrumbs, "rows": rows, "total": total, "offset": start, "limit": rows.count,
                "nextOffset": start + rows.count]
    }
}

extension HadesSaveResources.Document {
    mutating func setHeader(_ id: String, value: HadesLuaValue, projected: Bool) throws {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                                  "Expected a value of the SGB1 field's encoded type and range.")
        switch (id, value) {
        case ("h:location", .string(let bytes)): file.header.location = bytes
        case ("h:map_name", .string(let bytes)): file.header.map = bytes
        case ("h:next_map_name", .string(let bytes)): file.header.nextMap = bytes
        case ("h:timestamp", .string(let bytes)):
            // The wire is decimal text: never round a UInt64 timestamp through Double.
            guard let text = String(validating: bytes, as: UTF8.self) else { throw invalid }
            let digits = try text.unicodeScalars.map { scalar -> UInt8 in
                guard scalar.properties.numericType == .decimal,
                      let digit = scalar.properties.numericValue else { throw invalid }
                return 48 + UInt8(digit)
            }
            guard let timestamp = UInt64(String(decoding: digits, as: UTF8.self)) else { throw invalid }
            file.header.timestamp = timestamp
        case (_, .number(let bits)):
            guard let number = UInt32(exactly: Double(bitPattern: bits)) else { throw invalid }
            if (id == "h:easy_mode" || id == "h:hard_mode") && number > UInt8.max { throw invalid }
            // Caches project integers; signed zero remains distinct only in the typed intent.
            guard try claim(.header(id), physical: projected, value: .number(bits: Double(number).bitPattern)) else { return }
            switch id {
            case "h:completed_runs": file.header.completedRuns = number
            case "h:accumulated_meta_points": file.header.accumulatedMetaPoints = number
            case "h:active_shrine_points": file.header.activeShrinePoints = number
            case "h:easy_mode": file.header.easyMode = UInt8(number)
            case "h:hard_mode": file.header.hardMode = UInt8(number)
            default: throw invalid
            }
        default: throw invalid
        }
    }
}
