import Foundation

extension HadesLuaBrowser {
    static let summaryID = "h:notable_lua_data"
    static let headerIDs = [
        "h:timestamp", "h:location", "h:completed_runs", "h:accumulated_meta_points",
        "h:active_shrine_points", "h:easy_mode", "h:hard_mode", summaryID,
        "h:map_name", "h:next_map_name",
    ]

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
            "englishName": label(key, "en", catalog), "group": BackendFiles.localizedText("hades.worker.saveAdvanced.file.header", language),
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

    /// Both ordinary and advanced entries name the same physical occurrence.
    func writable(_ input: SaveObject, keys: [HadesLuaValue]) -> SaveObject {
        var row = input
        let field = keys.last?.display ?? ""
        let cache = field.contains("Cache") || keys.count == 2 && (
            keys[0].display == "GameState" && Self.statisticsRoots.contains(field)
            || keys[0].display == "CurrentRun" && field == "GameplayTime")
        row["warning"] = !cache ? Self.physicalWarning(language) : BackendFiles.localizedText("hades.worker.saveAdvanced.edits.the.stored.value.directly.a.later.native.cache.recalculati", language)
        row["editable"] = true
        var operations = ["set"]
        if row["id"] as? String != prefix + "0" { operations.append("unset") }
        if row["hasChildren"] as? Bool == true { operations.append("append") }
        row["operations"] = operations
        return row
    }

    func rawRow(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], tokens: [Int], full: Bool,
                catalog: HadesSaveCatalog) throws -> (row: SaveObject, known: Bool) {
        let zh = language == "zh-CN"
        guard !keys.isEmpty else {
            let owner = "root:\(tokens[0])"
            var root: SaveObject = [
                "id": path[0], "baselineGeneration": generation, "name": BackendFiles.localizedText("hades.worker.saveAdvanced.saved.globals", zh ? "zh-CN" : "en"),
                "englishName": BackendFiles.localizedText("hades.worker.saveAdvanced.saved.globals", "en"), "group": BackendFiles.localizedText("hades.worker.saveAdvanced.global.state", zh ? "zh-CN" : "en"), "groupId": owner,
                "owner": "", "ownerId": owner, "valueType": item.kind, "displayValue": item.display,
                "hasChildren": item.kind == "table",
            ]
            if full || item.kind != "table" { root["typedValue"] = item.typed }
            return (writable(root, keys: keys), false)
        }
        let key = tokens.last!.isMultiple(of: 2)
        let sceneKey = key && keys.count == 2 && keys[0].display == "TextLinesRecord"
        let purpose = sceneKey ? nil : try ordinaryRow(item, path: path, keys: keys, full: full)
        var row = purpose ?? storedRow(item, path: path, keys: keys, full: full, catalog: catalog,
                                       entity: Self.rawEntity(keys))
        if key { row["name"] = (row["name"] as! String) + (BackendFiles.localizedText("hades.worker.saveAdvanced.key", zh ? "zh-CN" : "en")) }
        return (writable(row, keys: keys), purpose != nil)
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

extension HadesSaveDocument {
    mutating func setHeader(_ id: String, value: HadesLuaValue) throws {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                                  "Expected a value of the SGB1 field's encoded type and range.")
        switch (id, value) {
        case (HadesLuaBrowser.summaryID, .table(_, let entries)):
            // Shape is part of the pending intent; SGB1 stores only the ordered bytes.
            header.notable = try entries.enumerated().map { index, pair in
                guard case .number(let bits) = pair.key, Double(bitPattern: bits) == Double(index + 1),
                      case .string(let bytes) = pair.value else { throw invalid }
                return bytes
            }
        case ("h:location", .string(let bytes)): header.location = bytes
        case ("h:map_name", .string(let bytes)): header.map = bytes
        case ("h:next_map_name", .string(let bytes)): header.nextMap = bytes
        case ("h:timestamp", .string(let bytes)):
            // The wire is decimal text: never round a UInt64 timestamp through Double.
            guard let text = String(validating: bytes, as: UTF8.self) else { throw invalid }
            let digits = try text.unicodeScalars.map { scalar -> UInt8 in
                guard scalar.properties.numericType == .decimal,
                      let digit = scalar.properties.numericValue else { throw invalid }
                return 48 + UInt8(digit)
            }
            guard let timestamp = UInt64(String(decoding: digits, as: UTF8.self)) else { throw invalid }
            header.timestamp = timestamp
        case (_, .number(let bits)):
            guard let number = UInt32(exactly: Double(bitPattern: bits)) else { throw invalid }
            if (id == "h:easy_mode" || id == "h:hard_mode") && number > UInt8.max { throw invalid }
            // Caches project integers; signed zero remains distinct only in the typed intent.
            switch id {
            case "h:completed_runs": header.completedRuns = number
            case "h:accumulated_meta_points": header.accumulatedMetaPoints = number
            case "h:active_shrine_points": header.activeShrinePoints = number
            case "h:easy_mode": header.easyMode = UInt8(number)
            case "h:hard_mode": header.hardMode = UInt8(number)
            default: throw invalid
            }
        default: throw invalid
        }
    }
}
