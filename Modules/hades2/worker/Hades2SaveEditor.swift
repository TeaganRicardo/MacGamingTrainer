import Foundation

/// Hades II's existing Host consumes entity pages and typed action/change receipts.
/// Core remains the sole owner of workspace identity, staged edits and installation.
extension WorkerSave where Codec == Hades2SaveCodec {
    func hades2(_ command: String, params: SaveObject) throws -> SaveObject {
        if command.hasPrefix("core.save.") { return try dispatch(command, params: params) }
        var input = params
        if input["language"] == nil { input["language"] = "zh-CN" }
        // An explicit null selection must not open the default live profile.
        if ["source", "target", "snapshotId"].contains(where: { input[$0] is NSNull }) {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }
        switch command {
        case "save_editor_inventory", "save_editor_close":
            return try dispatch(command, params: input)
        case "save_editor_open", "save_editor_target":
            if command == "save_editor_target", input["source"] != nil || input["snapshotId"] != nil {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
            }
            // Only a default open binds the same live slot. In particular an
            // explicitly chosen backup has no target until the player picks one.
            if command == "save_editor_open", input["source"] == nil, input["target"] == nil {
                let inventory = try dispatch("save_editor_inventory", params: input)
                if let key = inventory["defaultSource"] as? [String: String] {
                    input["source"] = key
                    let targets = inventory["targets"] as! [SaveObject]
                    if targets.contains(where: { $0["rootId"] as? String == key["rootId"]
                        && $0["relativePath"] as? String == key["relativePath"] }) {
                        input["target"] = key
                    }
                }
            }
            var result = try dispatch(command, params: input)
            let source = result["source"] as! [String: String]
            let path = source["relativePath"]!
            result["profile"] = Hades2SaveCodec.identity(path)!.profile
            result["relativePath"] = path
            result["domains"] = ["entities", "playerStats"]
            result["pendingCount"] = (result.removeValue(forKey: "review") as! SaveObject)["count"]
            return result
        case "save_editor_query", "save_editor_stage", "save_editor_unstage", "save_editor_cancel",
             "save_editor_review", "save_editor_apply":
            break
        default:
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }

        // This slice owns only three stable scalar paths. One read gives their
        // original typed values (the generic review's before/after are display text).
        let request = input.filter { ["workspaceId", "language"].contains($0.key) }
        let original = try dispatch("save_editor_query", params: request)
        guard let baseline = original["baselineGeneration"] as? String,
              input["baselineGeneration"] as? String == baseline else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
        }
        let rows = (original["rows"] as! [SaveObject]).map { raw in
            var row = raw
            row["mutationKinds"] = row.removeValue(forKey: "operations")
            for field in ["displayValue", "ownerId", "baselineGeneration"] { row[field] = nil }
            return row
        }
        if command == "save_editor_query" {
            var result = try statPage(rows, input)
            result["baselineGeneration"] = baseline
            return result
        }
        if command == "save_editor_apply" {
            // Local, unsubmitted text drafts never enter Core's staged batch.
            // Setting a stat cannot retire or re-index any other stat path.
            guard let drafts = (input.removeValue(forKey: "draftEntryIds") ?? [String]()) as? [String],
                  drafts.allSatisfy({ !$0.isEmpty }) else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
            }
            let editable = Set(rows.filter { $0["editable"] as! Bool }.map { $0["id"] as! String })
            var seen = Set<String>()
            let continuous = drafts.filter { editable.contains($0) && seen.insert($0).inserted }
            var result = try dispatch(command, params: input)
            result["continuousDraftEntryIds"] = continuous
            return result
        }
        let review = try dispatch(command, params: input)
        var changes = [SaveObject]()
        let actions = (review["actions"] as! [SaveObject]).map { action -> SaveObject in
            let id = action["id"] as! String
            let row = rows.first { $0["id"] as? String == id }!
            var change: SaveObject = ["id": id, "domain": row["domain"]!, "rawId": row["rawId"]!,
                "operation": action["operation"]!, "before": row["value"]!, "after": action["value"]!]
            changes.append(change)
            change["entryId"] = id
            change["entityId"] = "entry:" + id
            change["entityName"] = row["name"]
            for field in ["name", "englishName", "valueType", "mutationKinds", "constraints"] {
                change[field] = row[field]
            }
            change["choices"] = [String]()
            change["choiceNames"] = [String: String]()
            change["choiceDescriptions"] = SaveObject()
            change["content"] = [String]()
            change["hostName"] = NSNull()
            change["effects"] = [SaveObject]()
            return change
        }
        return ["baselineGeneration": baseline, "count": changes.count, "changes": changes,
                "physicalChangeCount": changes.count, "actionCount": actions.count,
                "actions": actions, "effectCount": 0]
    }

    private func statPage(_ rows: [SaveObject], _ params: SaveObject) throws -> SaveObject {
        guard let domain = params["domain"] as? String, ["playerStats", "entities"].contains(domain),
              let scope = (params["scope"] ?? "all") as? String,
              domain == "playerStats" || ["records", "all"].contains(scope),
              let path = (params["path"] ?? [Any]()) as? [Any], path.isEmpty,
              (params["stateFilter"] ?? "all") as? String == "all",
              let search = (params["search"] ?? "") as? String, search.unicodeScalars.count <= 256,
              let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit) else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }
        let needle = search.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var page: SaveObject = ["domain": domain, "offset": offset, "limit": limit, "nativeEvidenceUnavailable": false]
        if domain == "playerStats" {
            let matches = rows.filter { row in
                needle.isEmpty || ["rawId", "name", "englishName"].contains {
                    (row[$0] as! String).lowercased().contains(needle)
                }
            }
            page["items"] = Array(matches.dropFirst(offset).prefix(limit))
            page["total"] = matches.count
            return page
        }

        // Each statistic is one entity; zero/unavailable rows are searchable
        // but do not appear in an unfiltered browse.
        let words = needle.split(whereSeparator: \.isWhitespace)
        var matches = [(Int, String, SaveObject)]()
        for row in rows {
            let id = row["id"] as! String, title = row["name"] as! String
            let field = Hades2SaveCodec.stats.first { $0.id == id }!
            let terms = [id, "entry:" + id, field.name, field.english, field.chinese].map { $0.lowercased() }
            if words.isEmpty {
                guard let value = row["value"] as? NSNumber, value.doubleValue != 0 else { continue }
            } else if !words.allSatisfy({ word in terms.contains { $0.contains(word) } }) { continue }
            let primary = title.lowercased()
            let rank = primary == needle ? 0 : primary.hasPrefix(needle) ? 1 : primary.contains(needle) ? 2
                : terms.contains { $0.hasPrefix(needle) } ? 3 : 4
            matches.append((rank, primary, ["id": "entry:" + id, "name": title, "items": [row]]))
        }
        matches.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        page["scope"] = scope
        page["entities"] = matches.dropFirst(offset).prefix(limit).map { $0.2 }
        page["total"] = matches.count
        page["hasMore"] = offset < matches.count && matches.count - offset > limit
        return page
    }
}
