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
    static let relationshipRoots = ["Gift", "NPCInteractions", "AssistUnlocks"]
    static let labels = [
        "MetaUpgrades": ["夜之圣镜 · 当前等级", "Mirror of Night · active ranks"],
        "MetaUpgradesUnlocked": ["夜之圣镜 · 已解锁天赋", "Mirror of Night · unlocked talents"],
        "MetaUpgradesSelected": ["夜之圣镜 · 当前天赋", "Mirror of Night · selected talents"],
        "MetaUpgradeState": ["夜之圣镜 · 备用等级", "Mirror of Night · stored ranks"],
        "MetaUpgradeStagesUnlocked": ["夜之圣镜 · 解锁阶段", "Mirror of Night · unlocked stages"],
        "ActiveMutators": ["已启用挑战条件", "Active challenge conditions"],
        "Resources": ["资源库存", "Resource balances"],
        "LifetimeResourcesGained": ["累计获得资源", "Lifetime resource gains"],
        "LifetimeResourcesSpent": ["累计消耗资源", "Lifetime resource spending"],
        "CurrentRun": ["当前挑战", "Current run"],
        "RunHistory": ["挑战历史", "Run history"],
        "Hero": ["扎格列欧斯", "Zagreus"],
        "WeaponsUnlocked": ["已解锁兵器", "Unlocked weapons"],
        "WeaponUnlocks": ["兵器形态等级", "Weapon aspect ranks"],
        "LastWeaponUpgradeData": ["兵器形态选择", "Selected weapon aspects"],
        "LastInteractedWeaponUpgrade": ["最近选择的形态", "Last selected aspect"],
        "KeepsakeChambers": ["信物遭遇计数", "Keepsake encounter counts"],
        "LastAwardTrait": ["下次装备的信物", "Next-equip keepsake"],
        "LastAssistTrait": ["下次装备的伙伴", "Next-equip companion"],
        "Index": ["形态序号", "Aspect index"],
        "ItemIndex": ["形态序号", "Aspect index"],
        "WeaponName": ["兵器", "Weapon"],
        "Weapons": ["已装备兵器", "Equipped weapons"],
        "Traits": ["祝福与效果", "Boons and effects"],
        "MaxHealth": ["生命上限", "Maximum life"],
        "Health": ["生命值", "Life"],
        "Money": ["卡戎金币", "Charon’s Obol"],
        "NumRerolls": ["重掷次数", "Rerolls"],
        "Name": ["名称", "Name"],
        "Rarity": ["稀有度", "Rarity"],
        "Cleared": ["已成功逃脱", "Escaped"],
        "TimesCleared": ["成功逃脱次数", "Escape count"],
        "TimesClearedWeapon": ["各兵器成功逃脱次数", "Escapes by weapon"],
        "WeaponRecordsClearTime": ["各兵器最快逃脱时间", "Fastest escapes by weapon"],
        "WeaponRecordsShrinePoints": ["各兵器最高热度", "Highest Heat by weapon"],
        "ConsecutiveClears": ["连续成功逃脱次数", "Consecutive escapes"],
        "ConsecutiveClearsRecord": ["连续逃脱纪录", "Consecutive escape record"],
        "CompletedRunsCache": ["挑战次数缓存", "Completed run count cache"],
        "AccumulatedMetaPointsCache": ["黑暗累计值缓存", "Accumulated Darkness cache"],
        "SpentShrinePointsCache": ["已投入热度缓存", "Spent Heat cache"],
        "GameplayTime": ["本次挑战时间（秒）", "Current-run time (seconds)"],
        "TotalRequiredEnemyKills": ["必要敌人击杀数", "Required enemy kills"],
        "RecordClearedShrineThreshold": ["各兵器与首领的热度纪录", "Heat records by weapon and boss chamber"],
        "RecordLastClearedShrineReward": ["各兵器与首领的热度奖励记录", "Heat reward records by weapon and boss chamber"],
        "ClearedWithMetaUpgrades": ["成功逃脱时的圣镜等级纪录", "Mirror rank records on escape"],
        "EncountersOccurredCache": ["遭遇发生次数缓存", "Encounter occurrence count cache"],
        "EncountersCompletedCache": ["遭遇完成次数缓存", "Encounter completion count cache"],
        "EndingRoomName": ["结束房间", "Ending chamber"],
        "EndingMoney": ["结束时金币", "Ending Obol"],
        "WeaponsCache": ["兵器记录", "Recorded weapons"],
        "TraitCache": ["祝福记录", "Recorded boons"],
        "MetaUpgradeCache": ["圣镜记录", "Recorded Mirror talents"],
        "RunDepthCache": ["挑战深度缓存", "Run depth cache"],
        "RoomCountCache": ["房间计数缓存", "Chamber count cache"],
        "BiomeDepthCache": ["区域深度缓存", "Biome depth cache"],
        "MetaPointsCache": ["黑暗记录", "Recorded Darkness"],
        "ShrinePointsCache": ["热度记录", "Recorded Heat"],
        "EndingKeepsakeName": ["结束时信物", "Ending keepsake"],
        "EasyModeLevel": ["神力模式累计强度", "Accumulated God Mode strength"],
        "TargetShrinePointThreshold": ["挑战目标热度", "Target Heat threshold"],
        "SquelchedHermes": ["已关闭赫尔墨斯对白", "Hermes dialogue silenced"],
        "RunClearMessage": ["逃脱结果消息", "Escape result message"],
        "Level": ["等级", "Rank"],
        "timestamp": ["保存时间戳", "Save timestamp"],
        "location": ["保存地点", "Save location"],
        "easy_mode": ["神力模式 · 文件头", "God Mode · file header"],
        "notable_lua_data": ["摘要标签 · 文件头", "Summary labels · file header"],
        "map_name": ["当前地图 · 文件头", "Current map · file header"],
        "next_map_name": ["下一地图 · 文件头", "Next map · file header"],
        "completed_runs": ["挑战次数 · 文件头", "Run count · file header"],
        "accumulated_meta_points": ["黑暗累计值 · 文件头", "Accumulated Darkness · file header"],
        "active_shrine_points": ["热度 · 文件头", "Heat · file header"],
        "hard_mode": ["地狱模式 · 文件头", "Hell Mode · file header"],
        "TextLinesRecord": ["已发生剧情", "Recorded scenes"],
        "CodexStatus": ["冥界宝典记录", "Codex records"],
        "SelectedChapterName": ["当前宝典章节", "Selected Codex chapter"],
        "SelectedEntryNames": ["各章当前宝典条目", "Selected Codex entries by chapter"],
        "Amount": ["宝典累计进度", "Codex accumulated progress"],
        "Unlocked": ["已解锁", "Unlocked"],
        "Flags": ["剧情标志", "Story flags"],
        "HardMode": ["地狱模式", "Hell Mode"],
        "FistUnlocked": ["拳套解锁剧情标志", "Twin Fists unlock story flag"],
        "GunUnlocked": ["坚炮解锁剧情标志", "Adamant Rail unlock story flag"],
        "AspectsUnlocked": ["形态解锁剧情标志", "Aspect unlock story flag"],
        "QuestStatus": ["命运清单进度", "Prophecy progress"],
        "Cosmetics": ["房屋修整", "House renovations"],
        "CosmeticsAdded": ["已购房屋修整", "Purchased renovations"],
        "GameState": ["长期进度", "Persistent progress"],
        "Gift": ["关系与赠礼", "Relationships and gifts"],
        "Value": ["赠礼进度", "Gift progress"],
        "NewTraits": ["新获信物与效果", "Newly granted traits"],
        "NPCInteractions": ["角色互动次数", "Character interaction counts"],
        "AssistUnlocks": ["伙伴解锁", "Companion unlocks"],
    ]

    func label(_ key: HadesLuaValue, _ locale: String, _ catalog: HadesSaveCatalog) -> String {
        if case .string(let raw) = key, let name = codec.catalog.resourceNames[raw]?[locale] { return name }
        let name = key.display
        // All known IDs are ASCII. Swift would otherwise display e.g.
        // FistKillTrait as FistKillTrait, despite different Lua bytes.
        guard name.utf8.allSatisfy({ $0 < 128 }) else { return name }
        return catalog.names[name]?[locale] ?? Self.labels[name]?[locale == "zh-CN" ? 0 : 1] ?? name
    }

    func relationship(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (2...5).contains(keys.count), case .string(let state) = keys[0], state.elementsEqual("GameState".utf8),
              case .string(let ownerKey) = keys[1], let root = Self.relationshipRoots.first(where: { ownerKey.elementsEqual($0.utf8) })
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

    /// A stored row belongs to its immediate table unless the editor treats
    /// an ancestor (e.g. one numbered run) as the whole paging unit.
    func storedRow(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool,
                   catalog: HadesSaveCatalog, entity: Int?) -> SaveObject {
        let depth = keys.count
        let zh = language == "zh-CN"
        let titles = keys.map { label($0, language, catalog) }
        let table = item.kind == "table"
        var row: SaveObject = [
            "id": path.last!, "baselineGeneration": generation, "name": titles.last!,
            "englishName": label(keys.last!, "en", catalog), "groupId": path[depth - 1],
            "group": titles.dropLast().last ?? (zh ? "全局状态" : "Global state"),
            "owner": titles.dropLast().joined(separator: " › "), "ownerId": path[depth - 1],
            "valueType": item.kind, "displayValue": item.display, "hasChildren": table, "editable": !table,
            "operations": table ? [] : ["set"], "warning": Self.physicalWarning(language),
        ]
        if let entity, depth >= entity {
            let rootDepth = keys[0].display == "GameState" ? 2 : 1
            row["owner"] = titles[entity - 1]
            row["ownerId"] = path[entity]
            if depth <= entity + 1 {
                row["group"] = titles[rootDepth - 1]
                row["groupId"] = path[entity]
            }
        }
        if full || !table { row["typedValue"] = item.typed }
        return row
    }

    func ordinaryRow(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        try relationship(item, path: path, keys: keys, full: full)
            ?? resourceRecord(item, path: path, keys: keys, full: full)
            ?? progression(item, path: path, keys: keys, full: full)
            ?? equipment(item, path: path, keys: keys, full: full)
            ?? narrative(item, path: path, keys: keys, full: full)
            ?? runRecord(item, path: path, keys: keys, full: full)
    }

    func matchesSearch(_ row: SaveObject, keys: [HadesLuaValue], words: [Substring],
                       catalog: HadesSaveCatalog, known: Bool = true) throws -> Bool {
        if words.isEmpty { return true }
        var terms = ["name", "englishName", "owner", "group", "displayValue"].compactMap { row[$0] as? String }
        for key in keys { terms += [label(key, "en", catalog), label(key, "zh-CN", catalog)] }
        // Add purpose-specific terms only for recognized records, never
        // for a raw occurrence with a similarly named or invalid field.
        if known {
            let root = keys.first?.display == "GameState" ? keys.dropFirst().first?.display : keys.first?.display
            switch root {
            case "TextLinesRecord" where row["content"] != nil, "CodexStatus": try appendNarrativeText(&terms, keys: keys)
            case "MetaUpgradesSelected":
                if keys.count == 3, case .number(let bits) = keys[2] {
                    terms.append(Self.mirrorSlot(Int(Double(bitPattern: bits))).zh)
                }
            case "Gift":
                if keys.count == 5 { terms.append("新获信物与效果 #" + keys.last!.display) }
            case "RunHistory", "CurrentRun", "RecordLastClearedShrineReward":
                if let labels = Self.runIndexNames(keys) { terms.append(labels.zh) }
            default: break
            }
        }
        let text = HadesCatalog.folded(terms.joined(separator: " "))
        return words.allSatisfy { text.range(of: $0, options: .literal) != nil }
    }

    func ownerPage(_ params: SaveObject, domain: String) throws -> SaveObject {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery",
                                  "Invalid query, owner or page.")
        guard let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit),
              let query = (params["query"] ?? "") as? String, query.unicodeScalars.count <= 256 else { throw invalid }
        let catalog = try HadesSaveCatalog.shared.get()
        let words = HadesCatalog.folded(query).split(whereSeparator: \.isWhitespace)
        var breadcrumbs = [[String: String]]()
        var groups = [String: [SaveObject]](), order = [String](), matches = Set<String>()
        func append(_ row: SaveObject, keys: [HadesLuaValue]) throws {
            let owner = row["ownerId"] as! String
            if groups[owner] == nil { order.append(owner) }
            groups[owner, default: []].append(row)
            if !words.isEmpty, !matches.contains(owner), try matchesSearch(row, keys: keys, words: words, catalog: catalog) {
                matches.insert(owner)
            }
        }
        // A more specific root (Hero, GameplayTime) precedes CurrentRun and
        // already covers its deeper rows. Deduplicate the path, never the key.
        var visitedRoots = Set<String>()
        func visit(_ node: HadesLuaValue, _ path: [String], _ keys: [HadesLuaValue], depth: Int, include: Bool) throws {
            if domain == "all" && visitedRoots.contains(path.last!) { return }
            let fields: SaveObject?
            switch domain {
            case "all": fields = try ordinaryRow(node, path: path, keys: keys, full: false)
            case "equipment":
                if keys.count >= 2, keys[0].display == "CurrentRun", keys[1].display == "Hero" {
                    fields = try runRecord(node, path: path, keys: keys, full: false)
                } else {
                    fields = try equipment(node, path: path, keys: keys, full: false)
                }
            case "progression": fields = try progression(node, path: path, keys: keys, full: false)
            case "resources": fields = try resourceRecord(node, path: path, keys: keys, full: false)
            case "relationships": fields = try relationship(node, path: path, keys: keys, full: false)
            case "narrative": fields = try narrative(node, path: path, keys: keys, full: false)
            default: fields = try runRecord(node, path: path, keys: keys, full: false, domain: domain)
            }
            guard let row = fields else {
                if !include {
                    let ordinary = try domain == "all" ? nil : ordinaryRow(node, path: path, keys: keys, full: false)
                    if ordinary == nil {
                        throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.requiresAdvanced",
                                          "This field has no ordinary purpose descriptor. Open its typed occurrence in Advanced.")
                    }
                    throw invalid
                }
                return
            }
            if include {
                // Top-level balances already have a semantic row when uniquely
                // addressable. A direct visit to the table shows every occurrence.
                if keys.count == 3, keys[1].display == "Resources",
                   groups["resource:" + keys[2].display] != nil { return }
                if keys.count == 3, keys[1].display == "QuestStatus",
                   groups["prophecy:" + keys[2].display]?.contains(where: {
                       $0["id"] as? String == "prophecyStatus:" + keys[2].display
                   }) == true { return }
                if keys.count == 3, keys[1].display == "AssistUnlocks",
                   groups["companionLevel:" + keys[2].display] != nil { return }
                try append(writable(row, keys: keys), keys: keys)
            }
            guard depth > 0 || !query.isEmpty, case .table(_, let entries) = node else { return }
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
            func wants(_ section: String) -> Bool { domain == "all" || domain == section }
            func semantic(_ fields: SaveObject, keys: [HadesLuaValue]) throws {
                var row = fields
                row.removeValue(forKey: "domain")
                row["typedValue"] = row.removeValue(forKey: "value")
                row["baselineGeneration"] = generation
                try append(row, keys: keys)
            }
            // The semantic controls precede all stored occurrences, including
            // controls whose linked physical fields are also browsable.
            if wants("resources") {
                for row in try codec.balances(document, language: language) {
                    let key = (row["id"] as! String).dropFirst("resource:".count)
                    try semantic(row, keys: [.string(Data(key.utf8))])
                }
            }
            if wants("progression") {
                for pair in try HadesSaveMirror.read(document) {
                    try semantic(pair.row(language), keys: pair.keys)
                }
            }
            if wants("equipment") {
                for row in try HadesSaveAspects(file: document, catalog: codec.catalog).rows(language) {
                    let parts = (row["id"] as! String).split(separator: ":")
                    let weapon = String(parts[1])
                    var keys: [HadesLuaValue] = [.string(Data(weapon.utf8))]
                    if parts.count == 3 {
                        let trait = catalog.weapons[weapon]![Int(parts[2])! - 1].trait
                        keys.append(.string(Data(trait.utf8)))
                    }
                    try semantic(row, keys: keys)
                }
            }

            for field in HadesSaveProgress.fields(document, catalog: catalog, domain: domain,
                                                  includeMissing: domain == "equipment" || !words.isEmpty) {
                try semantic(field.row(catalog, language), keys: [.string(Data(field.key.utf8))])
            }

            // Index each root table once. Ambiguous roots have no unique
            // ordinary owner; duplicate entries below a root remain distinct.
            var indices = [String: [Data: Int]]()
            func unique(_ item: HadesLuaValue, at id: String, _ name: String) -> (String, HadesLuaValue)? {
                guard case .table(_, let entries) = item else { return nil }
                if indices[id] == nil {
                    var slots = [Data: Int](), seen = Set<Data>()
                    for (i, entry) in entries.enumerated() {
                        guard case .string(let key) = entry.key else { continue }
                        slots[key] = seen.insert(key).inserted ? i : nil
                    }
                    indices[id] = slots
                }
                guard let i = indices[id]?[Data(name.utf8)] else { return nil }
                return (id + "/\(i * 2 + 1)", entries[i].value)
            }
            let root = prefix + "0"
            func roots(_ keys: [String], under parent: String? = nil) throws {
                var owner = document.values[0], path = [root], ancestors = [HadesLuaValue]()
                if let parent {
                    guard let (id, table) = unique(owner, at: root, parent) else { return }
                    owner = table
                    path.append(id)
                    ancestors.append(.string(Data(parent.utf8)))
                }
                for key in keys {
                    guard let (id, node) = unique(owner, at: path.last!, key) else { continue }
                    try visit(node, path + [id], ancestors + [.string(Data(key.utf8))], depth: 2, include: true)
                    if domain == "all" { visitedRoots.insert(id) }
                }
            }
            if wants("narrative") {
                for reward in try HadesSaveReward.rows(document) {
                    try semantic(reward.row(catalog, resources: codec.catalog, language: language),
                                 keys: [.string(Data(reward.quest.utf8))])
                }
            }
            if wants("resources") { try roots(Self.resourceRoots, under: "GameState") }
            if wants("progression") { try roots(Self.progressionRoots, under: "GameState") }
            if wants("equipment") {
                try roots(Self.equipmentRoots, under: "GameState")
                try roots(["Hero"], under: "CurrentRun")
            }
            if wants("relationships") { try roots(Self.relationshipRoots, under: "GameState") }
            if wants("narrative") {
                try roots(["TextLinesRecord", "CodexStatus"])
                try roots(Self.narrativeRoots, under: "GameState")
            }
            if wants("statistics") {
                try roots(Self.statisticsRoots, under: "GameState")
                try roots(["GameplayTime"], under: "CurrentRun")
            }
            if wants("statistics") || wants("resources") {
                for record in try HadesSaveRecords.read(document, domain: domain) {
                    try semantic(record.row(language), keys: record.searchKeys)
                }
            }
            if wants("history") {
                try roots(["RunHistory"], under: "GameState")
                try roots(["CurrentRun"])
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
