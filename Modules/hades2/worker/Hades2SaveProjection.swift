import Foundation

/// A read projection over a pinned document. Filtering and paging are presentation only;
/// physical field IDs, not display names or positions, remain the mutation identities.
extension Hades2SaveCodec {
    static let projectedDomains = ["entities", "playerStats", "resources", "progression", "quests", "arcana", "flags", "dialogue", "relationships", "weapons", "overview", "discover", "investigate", "advanced"]
    static let discoveryCoverage: [SaveObject] = [
        ("resources", "supported", "supported", "supported", "verifiedDescriptors"),
        ("playerHistory", "partial", "partial", "partial", "playerHistoryPartial"),
        ("narrative", "supported", "partial", "partial", "narrativePartial"),
        ("relationships", "supported", "partial", "partial", "relationshipsPartial"),
        ("progression", "supported", "partial", "partial", "progressionPartial"),
        ("equipment", "supported", "partial", "partial", "equipmentPartial"),
        ("unknown", "supported", "partial", "supported", "typedAdvanced"),
    ].map { id, discoverability, understanding, write, reason in
        ["id": id, "discoverability": discoverability, "understanding": understanding, "write": write, "reasonCode": reason]
    }
    private static let discoveryFilters = ["observed", "absent", "editable", "readOnly",
                                           "ambiguous", "unsupported", "unknown"]

    func project(_ document: Hades2SaveDocument, params: SaveObject,
                 pendingCount: Int, language: String, unpaged: Bool = false,
                 historyPages: Hades2SaveHistory.Pages? = nil) throws -> SaveObject {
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
              let limit = unpaged ? .max : BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit) || unpaged else {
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
                quests += try Hades2SaveReward.rows(file: document, source: source, language: language, search: !needle.isEmpty) {
                    text?.index(language: $0).displayNames ?? [:]
                }
            }
        } else if domain == "discover" {
            quests = try Hades2SaveQuest.rows(document.gameState(), .init(text, language),
                story: false, includeAbsent: true, source: nil)
        }
        var cards = [SaveObject]()
        if progress || domain == "arcana" || domain == "discover" || domain == "entities" && ["all", "growth"].contains(scope) {
            if domain == "arcana" { page["nativeEvidenceUnavailable"] = !hasStoryDeclaration }
            // An explicit discovery search should find the same known cards
            // as an Arcana search, even before the first card is recorded.
            cards = try Hades2SaveArcana.rows(document.gameState(), labels: .init(text, language),
                                              search: !needle.isEmpty)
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
        if domain == "entities" && scope == "resources" && !needle.isEmpty {
            let balances = Self.balanceEntries(in: try document.gameState())
            let browser = Hades2SaveAdvanced(zh: zh)
            let duplicates = Hades2SaveAdvanced.duplicateKeys(balances)
            let known = Set(Self.resourceIDs)
            items = items.flatMap { projectBalanceFallback($0, entries: balances, browser: browser) }
            // Search can find a real inventory member without claiming native
            // semantics. Unfiltered pages keep their existing balance list.
            items += balances.enumerated().compactMap { position, entry in
                guard let name = entry.key.text, !known.contains(name) else { return nil }
                let key = Hades2SaveAdvanced.Key(entry.key)
                let ambiguous = duplicates.contains(key)
                var row = browser.physical(Self.balancePath, position, key, entry.value, ambiguous)
                if ambiguous { row["value"] = Hades2SaveAdvanced.scalar(entry.value).wire }
                return row
            }
        }
        if domain == "resources" || domain == "entities" && ["resources", "all"].contains(scope) {
            items += Hades2SaveReward.records(document, text: text, zh: zh)
        }
        if domain == "entities" {
            if scope == "records" { items.removeAll { $0["domain"] as? String != "playerStats" } }
            if scope == "all" || scope == "records" {
                items += try (historyPages ?? .init()).rows(document.gameState(), text: text, zh: zh)
            }
            items += flags.filter { $0["rawTyped"] == nil }
            items += relationships
            if story && !needle.isEmpty {
                // Reuse the same request's verified source capture as the quest rows.
                if let source = try? rewardSources() {
                    items += try sceneIndex.present(document, source: source, search: needle, language: language)
                } else {
                    items += narrative.dialogue(try document.gameState())
                }
            }
            items += quests
            items += equipment.filter { $0["id"] as? String != "familiarSelection" }
            items += cards.filter { $0["rawTyped"] == nil }
            page["scope"] = scope
            let (total, entities) = Hades2SaveEntityPage.group(items, search: needle, offset: offset, limit: limit)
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
            ("resources", BackendFiles.localizedText("hades2.worker.saveProjection.recorded.resource.types", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveProjection.recorded.resource.types", "en"), resources, ["GameState", "Resources"]),
            ("dialogue", BackendFiles.localizedText("hades2.worker.saveProjection.recorded.dialogue.entries", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveProjection.recorded.dialogue.entries", "en"), dialogue, ["GameState", "TextLinesRecord"]),
            ("flags", BackendFiles.localizedText("hades2.worker.saveProjection.stored.flags", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveProjection.stored.flags", "en"), flags, ["GameState", "Flags"]),
            ("pending", BackendFiles.localizedText("hades2.worker.saveProjection.staged.changes", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveProjection.staged.changes", "en"), pending, []),
        ]
        return measures.map { key, chinese, english, count, path in
            ["id": "overview:" + key, "domain": "overview", "rawId": key, "path": path,
             "name": zh ? chinese : english, "englishName": english, "value": count, "valueType": "integer",
             "editable": false, "mutationKinds": [String](), "readOnlyReason": BackendFiles.localizedText("hades2.worker.saveProjection.this.summary.is.calculated.from.underlying.records.edit.those.re", zh ? "zh-CN" : "en")]
        }
    }

    private static let balancePath: [Hades2SaveAdvanced.Key] = [.text("GameState"), .text("Resources")]

    private static func balanceEntries(in state: LuaValue) -> [LuaValue.Entry] {
        let owners = state.entries.filter { $0.key.text == "Resources" }
        return owners.count == 1 ? owners[0].value.entries : []
    }

    /// Discovery can identify a balance without claiming a semantic write owner.
    /// Show duplicate occurrences separately and route a unique malformed value
    /// to the existing physical field editor, not the numeric balance mutation.
    private func projectBalanceFallback(_ field: SaveObject, entries: [LuaValue.Entry],
                                  browser: Hades2SaveAdvanced) -> [SaveObject] {
        guard (field["id"] as! String).hasPrefix("resource:"),
              let owner = field["ownerState"] as? String else { return [field] }
        let key = Hades2SaveAdvanced.Key.text(field["rawId"] as! String)
        let matches = entries.enumerated().filter { Hades2SaveAdvanced.Key($0.element.key) == key }
        let duplicate = matches.count > 1
        guard duplicate || (owner == "unsupported" && matches.count == 1) else { return [field] }
        return matches.map { position, entry in
            var row = browser.physical(Self.balancePath, position, key, entry.value, duplicate)
            for label in ["name", "englishName", "chineseName", "group"] { row[label] = field[label] }
            row["state"] = duplicate ? "ambiguous" : "observed"
            if duplicate {
                row["blockReasonCode"] = "ambiguousOwner"
                row["value"] = Hades2SaveAdvanced.scalar(entry.value).wire
            }
            return row
        }
    }

    private func discover(_ rows: [SaveObject], document: Hades2SaveDocument,
                          search: String, filter: String, zh: Bool) throws -> [SaveObject] {
        let state = try document.gameState()
        func cardOwner(_ path: [String], displayed: Any?) throws -> String {
            // A default level of one does not establish card ownership.
            // Explicit Lua nil cannot be traversed as a table.
            guard let cards = try state.child(path[1]) else { return "absent" }
            guard case .table = cards else { return "unknown" }
            guard let record = try cards.child(path[2]) else { return "absent" }
            guard case .table = record else { return "unknown" }
            return try record.child(path[3]) != nil || Hades2SaveEntityPage.meaningful(displayed) ? "observed" : "absent"
        }
        let rank = ["observed": 0, "absent": 1, "ambiguous": 2, "unknown": 3]
        let messages = [
            "readOnly": (BackendFiles.localizedText("hades2.worker.saveProjection.recognized.state.is.read.only.because.independent.write.ownershi", "zh-CN"),
                BackendFiles.localizedText("hades2.worker.saveProjection.recognized.state.is.read.only.because.independent.write.ownershi", "en")),
            "editable": (BackendFiles.localizedText("hades2.worker.saveProjection.observed.with.verified.native.ownership.supported.for.editing", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveProjection.observed.with.verified.native.ownership.supported.for.editing", "en")),
            "editableAbsent": (BackendFiles.localizedText("hades2.worker.saveProjection.native.known.state.is.absent.its.verified.owner.supports.the.adv", "zh-CN"),
                BackendFiles.localizedText("hades2.worker.saveProjection.native.known.state.is.absent.its.verified.owner.supports.the.adv", "en")),
            "ambiguousOwner": (BackendFiles.localizedText("hades2.worker.saveProjection.duplicate.or.ambiguous.save.ownership.is.read.only", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveProjection.duplicate.or.ambiguous.save.ownership.is.read.only", "en")),
            "unsupportedOwner": (BackendFiles.localizedText("hades2.worker.saveProjection.the.native.identity.is.known.but.its.saved.owner.or.value.is.out", "zh-CN"),
                BackendFiles.localizedText("hades2.worker.saveProjection.the.native.identity.is.known.but.its.saved.owner.or.value.is.out", "en")),
        ]
        let browser = Hades2SaveAdvanced(zh: zh)
        let balances = Self.balanceEntries(in: state)
        var matches = [SaveObject]()
        for var row in rows.flatMap({ projectBalanceFallback($0, entries: balances, browser: browser) }) {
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
                owner = unknown ? "unknown" : item != nil || Hades2SaveEntityPage.meaningful(row["value"]) ? "observed" : "absent"
            }
            else if (row["id"] as! String).hasPrefix("card:") {
                owner = try cardOwner(row["path"] as! [String], displayed: row["value"])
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
            matches += browser.discover(document.values[0], excluding: paths, search: search, filter: filter)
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
