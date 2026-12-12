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
            result["domains"] = Hades2SaveCodec.projectedDomains
            result["pendingCount"] = (result.removeValue(forKey: "review") as! SaveObject)["count"]
            return result
        case "save_editor_query":
            return try dispatch(command, params: input) { codec, document, generation, pendingCount in
                guard input["baselineGeneration"] as? String == generation else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
                }
                var page = try codec.project(document, params: input, pendingCount: pendingCount,
                                             language: input["language"] as! String)
                page["baselineGeneration"] = generation
                return page
            }
        case "save_editor_stage", "save_editor_unstage", "save_editor_cancel",
             "save_editor_review", "save_editor_apply":
            break
        default:
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }

        // Read the bounded inventory and statistics together; Core's review
        // carries display strings rather than the original typed values.
        var request = input.filter { ["workspaceId", "language"].contains($0.key) }
        request["limit"] = 200
        let original = try dispatch("save_editor_query", params: request)
        guard let baseline = original["baselineGeneration"] as? String,
              input["baselineGeneration"] as? String == baseline else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
        }
        let rows = (original["rows"] as! [SaveObject]).map { raw in
            var row = raw
            row["mutationKinds"] = row.removeValue(forKey: "operations")
            for field in ["displayValue", "ownerId", "baselineGeneration", "chineseName"] { row[field] = nil }
            return row
        }
        if command == "save_editor_apply" {
            // Local, unsubmitted text drafts never enter Core's staged batch.
            // Named scalar writes preserve all other scalar paths.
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
            if let present = row["beforePresent"] {
                change["beforePresent"] = present
                change["afterPresent"] = true
            }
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
}
