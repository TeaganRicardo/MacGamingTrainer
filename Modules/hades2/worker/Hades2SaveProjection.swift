import Foundation

/// A read projection over a pinned document. Filtering and paging are presentation only;
/// physical field IDs, not display names or positions, remain the mutation identities.
extension Hades2SaveCodec {
    static let projectedDomains = ["entities", "playerStats", "resources", "progression", "quests", "arcana", "flags", "dialogue", "relationships", "weapons", "overview", "discover", "investigate", "advanced"]
    private static let discoveryFilters = ["observed", "absent", "editable", "readOnly",
                                           "ambiguous", "unsupported", "unknown"]

    func project(_ document: Hades2SaveDocument, params: SaveObject,
                 pendingCount: Int, language: String) throws -> SaveObject {
        guard let domain = params["domain"] as? String,
              Self.projectedDomains.contains(domain),
              let scope = (params["scope"] ?? "all") as? String,
              ["records", "resources", "story", "growth", "all"].contains(scope),
              let path = (params["path"] ?? [Any]()) as? [Any], path.isEmpty || (domain == "advanced" && path.count <= 130),
              let filter = (params["stateFilter"] ?? "all") as? String,
              filter == "all" || (domain == "discover" && Self.discoveryFilters.contains(filter))
                    || (domain == "investigate" && ["recorded", "notRecorded", "ambiguous", "unknown"].contains(filter)),
              let search = (params["search"] ?? "") as? String, search.unicodeScalars.count <= 256,
              let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit) else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }
        var page: SaveObject = ["domain": domain, "offset": offset, "limit": limit]
        let needle = search.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let zh = language == "zh-CN"
        if domain == "investigate" {
            let evidence = try investigationPage(document, language: language, search: search, filter: filter,
                                                 offset: offset, limit: limit)
            return page.merging(evidence) { _, value in value }
        }
        if domain != "discover" { page["nativeEvidenceUnavailable"] = false }
        if domain == "advanced" {
            let result = try Hades2SaveAdvanced(zh: zh).browse(document, path: path, search: search, offset: offset, limit: limit)
            page["items"] = result.items
            page["total"] = result.total
            return page
        }
        let story = domain == "entities" && ["story", "all"].contains(scope)
        var quests = [SaveObject]()
        let progress = domain == "progression"
        if story || domain == "quests" || progress {
            let source = Result { try rewardSources() }
            let captured = try? source.get()
            // The page warning describes a missing packaged declaration.
            // Unverified installed data blocks the grant, not the whole page.
            let declared = captured != nil || hasStoryDeclaration
            page["nativeEvidenceUnavailable"] = !declared
            quests = try Hades2SaveQuest.rows(document.gameState(), .init(text, language),
                story: story, includeAbsent: story && !needle.isEmpty, source: captured)
            if declared {
                quests += try Hades2SaveReward.rows(file: document, source: source,
                    labels: text?.index(language: language).displayNames ?? [:], zh: zh, search: !needle.isEmpty)
            }
        } else if domain == "discover" {
            quests = try Hades2SaveQuest.rows(document.gameState(), .init(text, language),
                story: false, includeAbsent: true, source: nil)
        }
        var cards = [SaveObject]()
        if progress || domain == "arcana" || domain == "discover" || domain == "entities" && ["all", "growth"].contains(scope) {
            if domain == "arcana" { page["nativeEvidenceUnavailable"] = !hasStoryDeclaration }
            cards = try Hades2SaveArcana.rows(document.gameState(), labels: .init(text, language),
                                              search: domain != "discover" && !needle.isEmpty)
        }
        var equipment = [SaveObject]()
        if domain == "weapons" || domain == "discover" || domain == "entities" && ["all", "growth"].contains(scope) {
            equipment = try Hades2SaveEquipment.rows(document.gameState(), .init(text, language))
        }
        var relationships = [SaveObject]()
        if story || domain == "relationships" || domain == "discover" {
            let labels = Hades2SaveRelationships(text, language: language)
            relationships = try labels.counters(document.gameState(), entities: story)
            relationships += try Hades2SaveGift.browse(document, labels)
        }
        let narrative = Hades2SaveNarrative(zh: zh)
        let flags = story || domain == "flags" || domain == "discover"
            ? try narrative.flags(document.gameState()) : []
        var items: [SaveObject]
        if domain == "overview" {
            items = try overview(document.gameState(), pending: pendingCount, zh: zh)
        } else if domain == "quests" || progress {
            // Keep Python's order across page boundaries: statuses, grants, cards, counters.
            let history = Hades2SaveHistory(text: text, zh: zh)
            items = try quests + cards + history.objectives(document.gameState(), includeStored: true)
        } else if domain == "flags" {
            items = flags
        } else if domain == "dialogue" {
            items = try narrative.dialogue(document.gameState())
        } else if domain == "relationships" {
            items = relationships
        } else if domain == "weapons" {
            items = equipment
        } else if domain == "arcana" {
            items = cards
        } else if domain == "entities" && (scope == "story" || scope == "growth") {
            items = []
        } else {
            items = try rows(document, language: language).map { raw in
                var row = raw
                row["mutationKinds"] = row.removeValue(forKey: "operations")
                row["displayValue"] = nil
                row["ownerId"] = nil
                return row
            }
        }
        if domain == "resources" || domain == "entities" && scope == "resources" {
            items.removeAll { $0["domain"] as? String != "resources" }
        }
        if domain == "resources" || domain == "entities" && ["resources", "all"].contains(scope) {
            items += Hades2SaveReward.records(document, text: text, zh: zh)
        }
        if domain == "entities" {
            if scope == "records" { items.removeAll { $0["domain"] as? String != "playerStats" } }
            if scope == "all" || scope == "records" {
                items += try Hades2SaveHistory(text: text, zh: zh).rows(document.gameState())
            }
            items += flags.filter { $0["rawTyped"] == nil }
            items += relationships
            if story && !needle.isEmpty {
                let state = try document.gameState()
                let dialogue = narrative.dialogue(state)
                // Reuse the same request's verified source capture as the quest rows.
                if let source = try? rewardSources() {
                    items += try sceneIndex.present(dialogue, state: state, source: source,
                                                    search: needle, language: language)
                } else {
                    items += dialogue
                }
            }
            items += quests
            items += equipment.filter { $0["id"] as? String != "familiarSelection" }
            items += cards.filter { $0["rawTyped"] == nil }
            page["scope"] = scope
            let (total, entities) = Self.group(items, search: needle, offset: offset, limit: limit)
            page["entities"] = entities
            page["total"] = total
            page["hasMore"] = offset < total && total - offset > limit
            return page
        }
        if domain == "discover" {
            let state = try document.gameState()
            items += quests + cards
            items += try Hades2SaveHistory(text: text, zh: zh).objectives(state, includeStored: true, discovery: true)
            let evidence = try investigationPage(document, language: language, search: search, filter: "all",
                                                 offset: 0, limit: 100_000, includeUnobserved: filter != "all")
            items += evidence["items"] as! [SaveObject]
            items = try discover(items + flags + relationships + equipment, document: document,
                                 search: needle, filter: filter, zh: zh)
        } else {
            items.removeAll { row in
                (!["progression", "quests", "arcana", "dialogue", "resources"].contains(domain) && row["domain"] as? String != domain) || (!needle.isEmpty && !["rawId", "name", "englishName"].contains {
                    (row[$0] as! String).lowercased().range(of: needle, options: .literal) != nil
                })
            }
        }
        page["items"] = items.dropFirst(offset).prefix(limit).map { item in
            var row = item
            row["chineseName"] = nil
            row["_search"] = nil
            return row
        }
        page["total"] = items.count
        return page
    }

    static func group(_ rows: [SaveObject], search: String, offset: Int, limit: Int) -> (Int, [SaveObject]) {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        // A saved gift owner is a byte-exact Lua key. Canonically equivalent
        // names still denote two different entities, even across page boundaries.
        let groups = Dictionary(grouping: rows) { row in
            Data(((row["entityId"] as? String) ?? "entry:" + (row["id"] as! String)).utf8)
        }
        var ranked = [(rank: Int, title: String, id: String)]()
        for (bytes, entries) in groups {
            let key = String(decoding: bytes, as: UTF8.self)
            let title = (entries[0]["entityName"] ?? entries[0]["name"]) as! String
            let primary = title.lowercased()
            var rank = 4
            if words.isEmpty {
                if ["weapons", "relationships"].contains(entries[0]["domain"] as! String) || key.hasPrefix("arcana:"),
                   !entries.contains(where: { $0["editable"] as? Bool == true }) { continue }
                // Keep a whole recorded run even when every measure is zero.
                // Other identities need a populated balance, statistic or objective.
                guard entries.contains(where: { row in
                    if row["domain"] as? String == "history" || row["domain"] as? String == "questObservation" { return true }
                    // Only stored quests enter an unfiltered page; the action's
                    // false value means the reward is still available.
                    if row["domain"] as? String == "questRewards" { return row["editable"] as? Bool == true }
                    if row["domain"] as? String == "advanced" {
                        return row["pathAmbiguous"] as? Bool == false && meaningful(row["value"])
                    }
                    if ["weapons", "relationships"].contains(row["domain"] as! String) { return meaningful(row["value"]) }
                    let visible = row["editable"] as? Bool == true || row["domain"] as? String == "progression"
                    return visible && ((row["value"] as? NSNumber)?.doubleValue ?? 0) != 0
                }) else { continue }
            } else {
                var terms = [key.lowercased(), primary]
                for field in entries {
                    for name in ["name", "id", "rawId", "englishName", "chineseName", "group", "hostName", "entityName"] {
                        if let text = field[name] as? String { terms.append(text.lowercased()) }
                    }
                    terms += (field["_search"] as? [String] ?? []).map { $0.lowercased() }
                }
                // Existing scene IDs can be visually equal and byte-distinct.
                guard words.allSatisfy({ word in terms.contains { $0.range(of: word, options: .literal) != nil } }) else { continue }
                if primary.utf8.elementsEqual(search.utf8) { rank = 0 }
                else if primary.utf8.starts(with: search.utf8) { rank = 1 }
                else if primary.range(of: search, options: .literal) != nil { rank = 2 }
                else if terms.contains(where: { $0.utf8.starts(with: search.utf8) }) { rank = 3 }
            }
            ranked.append((rank, primary, key))
        }
        ranked.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if !$0.title.utf8.elementsEqual($1.title.utf8) {
                return $0.title.utf8.lexicographicallyPrecedes($1.title.utf8)
            }
            return $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
        let selected: [SaveObject] = ranked.dropFirst(offset).prefix(limit).map { _, _, key in
            let entries = groups[Data(key.utf8)]!
            let title = entries[0]["entityName"] ?? entries[0]["name"]!
            let fields = entries.map { item in
                var row = item
                row["chineseName"] = nil
                row["_search"] = nil
                return row
            }
            return ["id": key, "name": title, "items": fields]
        }
        return (ranked.count, selected)
    }

    private func overview(_ state: LuaValue, pending: Int, zh: Bool) throws -> [SaveObject] {
        let known = Set(Self.resourceIDs)
        let resources = try state.child("Resources")?.entries.filter { entry in
            guard let key = entry.key.text, known.contains(key), case .number(let bits) = entry.value else { return false }
            let value = Double(bitPattern: bits)
            return value.isFinite && value.rounded() == value
        }.count ?? 0
        let dialogue = try state.child("TextLinesRecord")?.entries.filter { entry in
            if case .boolean(true) = entry.value { return true }
            return false
        }.count ?? 0
        let flags = try state.child("Flags")?.entries.count ?? 0
        let measures = [
            ("resources", "已记录资源种类", "Recorded resource types", resources, ["GameState", "Resources"]),
            ("dialogue", "已记录对话", "Recorded dialogue entries", dialogue, ["GameState", "TextLinesRecord"]),
            ("flags", "已存储标志", "Stored flags", flags, ["GameState", "Flags"]),
            ("pending", "待提交修改", "Staged changes", pending, []),
        ]
        return measures.map { key, chinese, english, count, path in
            ["id": "overview:" + key, "domain": "overview", "rawId": key, "path": path,
             "name": zh ? chinese : english, "englishName": english, "value": count, "valueType": "integer",
             "editable": false, "mutationKinds": [String](), "readOnlyReason": zh
                ? "这是根据下层记录计算的汇总；请修改对应记录。"
                : "This summary is calculated from underlying records; edit those records directly."]
        }
    }

    private static func meaningful(_ value: Any?) -> Bool {
        if let text = value as? String { return !text.isEmpty }
        return ((value as? NSNumber)?.doubleValue ?? 0) != 0
    }

    private func discover(_ rows: [SaveObject], document: Hades2SaveDocument,
                          search: String, filter: String, zh: Bool) throws -> [SaveObject] {
        let state = try document.gameState()
        let rank = ["observed": 0, "absent": 1, "ambiguous": 2, "unknown": 3]
        let messages = [
            "readOnly": ("当前可识别，但尚无经过验证的独立写入所有权。",
                "Recognized state is read-only because independent write ownership is not verified."),
            "editable": ("已记录，并且原生所有权已验证，可安全编辑。", "Observed with verified native ownership; supported for editing."),
            "editableAbsent": ("原生已知项目当前未记录；其所有权已验证，可通过受支持操作写入。",
                "Native-known state is absent; its verified owner supports the advertised edit."),
            "ambiguousOwner": ("存档中存在重复或歧义所有权；仅允许只读检查。", "Duplicate or ambiguous save ownership is read-only."),
            "unsupportedOwner": ("原生身份已知，但当前存档中的所有者或值不符合受支持结构；仅允许只读检查。",
                "The native identity is known, but its saved owner or value is outside the supported structure; it remains read-only."),
        ]
        var matches = [SaveObject]()
        for var row in rows {
            // Investigation already matched the full bilingual cue corpus.
            // Keep each physical path in the exclusion set below, even if
            // its status or read-only policy hides this row from the page.
            if row["domain"] as? String == "investigate" {
                let status = row["status"] as! String
                let owner = status == "recorded" ? "observed" : status == "notRecorded" ? "absent" : status
                if filter == "all" {
                    if search.isEmpty && owner != "observed" { continue }
                } else if filter != "readOnly" && filter != owner { continue }
                row["state"] = owner
                row["reasonCode"] = row["blockReasonCode"]
                matches.append(row)
                continue
            }
            let absentQuest = row["state"] as? String == "absent" && (row["id"] as! String).hasPrefix("quest:")
            let fields = absentQuest ? ["name", "rawId", "englishName"] : ["name", "rawId", "englishName", "chineseName", "group"]
            let terms = fields.compactMap { row[$0] as? String }
            let aliases = row["_search"] as? [String] ?? []
            if !search.isEmpty && !(terms + aliases).contains(where: { $0.lowercased().range(of: search, options: .literal) != nil }) { continue }
            let owner: String
            if let precise = row["state"] as? String { owner = precise }
            else if let blocked = row["ownerState"] as? String { owner = blocked }
            else if (row["id"] as! String).hasPrefix("quest:") { owner = "observed" }
            else if ["weapons", "relationships", "flags"].contains(row["domain"] as! String) {
                let path = row["path"] as! [String]
                var item: LuaValue? = state
                var unknown = false
                for key in path.dropFirst() {
                    guard let parent = item else { break }
                    guard case .table = parent else { unknown = true; break }
                    item = try parent.child(key)
                }
                owner = unknown ? "unknown" : item != nil || Self.meaningful(row["value"]) ? "observed" : "absent"
            }
            else if (row["id"] as! String).hasPrefix("card:") {
                let path = row["path"] as! [String]
                let record = try state.child(path[1])?.child(path[2])
                if case .null = record { owner = "unknown" }
                else { owner = try record?.child(path[3]) != nil || (row["value"] as? NSNumber)?.doubleValue != 0 ? "observed" : "absent" }
            }
            else if let present = row["beforePresent"] as? Bool { owner = present ? "observed" : "absent" }
            else { owner = try state.child(row["rawId"] as! String) == nil ? "absent" : "observed" }
            let editable = row["editable"] as! Bool
            if filter == "all" {
                if search.isEmpty && owner != "observed" { continue }
            } else if filter != owner && filter != (editable ? "editable" : "readOnly") { continue }
            // Known, unstored quests retain their direct-status explanation.
            if absentQuest {
                matches.append(row)
                continue
            }
            let code = row["blockReasonCode"] as? String ?? (owner == "observed" ? "editable" : "editableAbsent")
            let label = messages[code] ?? messages["readOnly"]!
            row["state"] = owner
            row["reasonCode"] = code
            if messages[code] == nil, let detail = row["blockReasonDiagnostic"] { row["reason"] = detail }
            else { row["reason"] = zh ? label.0 : label.1 }
            matches.append(row)
        }
        // Exclude every semantic path before search/filtering. A hidden semantic
        // owner must not reappear under an independent raw identity.
        if !search.isEmpty && ["all", "unknown", "ambiguous", "readOnly", "editable"].contains(filter) {
            let paths = Set(rows.map { ($0["path"] as! [String]).map(Hades2SaveAdvanced.Key.text) })
            matches += Hades2SaveAdvanced(zh: zh).discover(document.values[0], excluding: paths, search: search, filter: filter)
        }
        // Swift String comparison merges composed/decomposed spellings. Keep
        // Python's scalar order and original occurrence order across pages.
        let keyed = matches.map { row in
            let order = (rank[row["state"] as! String] ?? 4, row["editable"] as! Bool ? 0 : 1)
            let labels = ["group", "name", "rawId"].map {
                (row[$0] as? String ?? "").folding(options: .caseInsensitive, locale: nil)
            }
            return (order: order, labels: labels, row: row)
        }
        return keyed.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            for (a, b) in zip(lhs.labels, rhs.labels) where !a.utf8.elementsEqual(b.utf8) {
                return a.utf8.lexicographicallyPrecedes(b.utf8)
            }
            return false
        }.map(\.row)
    }
}
