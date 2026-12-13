import Foundation

extension WorkerSave where Codec == HadesSaveResources {
    func hades(_ command: String, params: SaveObject) throws -> SaveObject {
        if command.hasPrefix("core.save.") { return try dispatch(command, params: params) }
        if command == "save_editor_detail", let id = params["entryId"] as? String, id.hasPrefix("p:") {
            return try dispatch(command, params: params) { codec, document, generation, _ in
                let browser = HadesLuaBrowser(codec: codec, document: document.file, generation: generation,
                                              language: params["language"] as? String ?? "en")
                return ["row": try browser.detail(id)]
            }
        }
        if command == "save_editor_query", let domain = (params["domain"] ?? "resources") as? String,
           ["resources", "progression", "relationships", "narrative", "statistics", "history"].contains(domain) {
            return try dispatch(command, params: params) { codec, document, generation, _ in
                try HadesLuaBrowser(codec: codec, document: document.file, generation: generation,
                                    language: params["language"] as? String ?? "en").ownerPage(params, domain: domain)
            }
        }
        if command == "save_editor_query", params["domain"] as? String == "advanced" {
            return try dispatch(command, params: params) { codec, document, generation, _ in
                guard let parent = params["parentId"] as? String, (params["query"] ?? "") as? String == "",
                      let offset = BackendFiles.integer(params["offset"] ?? 0),
                      let limit = BackendFiles.integer(params["limit"] ?? 100) else {
                    throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery",
                                      "Select a physical table for direct browsing.")
                }
                let browser = HadesLuaBrowser(codec: codec, document: document.file, generation: generation,
                                              language: params["language"] as? String ?? "en")
                var page = try browser.children(parent, offset: offset, limit: limit)
                page["workspaceId"] = params["workspaceId"]
                return page
            }
        }
        var input = params
        if command == "save_editor_query" {
            if input["limit"] == nil { input["limit"] = 100 }
            if input["domain"] as? String == "equipment", let text = input["query"] as? String, !text.isEmpty {
                guard text.unicodeScalars.count <= 256,
                      let offset = BackendFiles.integer(input["offset"] ?? 0), offset >= 0,
                      let limit = BackendFiles.integer(input["limit"]), (1...200).contains(limit) else {
                    throw WorkerFailure.invalid("Invalid search or page.")
                }
                // Core searches rows individually. For the six weapon groups
                // a hit on one trait must include its selector and siblings.
                input["query"] = ""
                input["offset"] = 0
                input["limit"] = 200
                var page = try dispatch(command, params: input)
                let result = try HadesSaveAspects.filtered(page["rows"] as! [SaveObject], query: text,
                                                          offset: offset, limit: limit)
                page["rows"] = result.rows
                page["total"] = result.total
                page["offset"] = result.start
                page["limit"] = result.rows.count
                page["nextOffset"] = result.start + result.rows.count
                return HadesSaveResources.hostReply(page, language: input["language"] as? String ?? "en")
            }
        }
        if command == "save_editor_inventory" || command == "save_editor_open" {
            if let snapshot = params["snapshotId"], !(snapshot is NSNull || snapshot is String) {
                throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.operationFailed",
                                    diagnostic: "Save Editor snapshot identity must be a string.")
            }
            do {
                let snapshotID = params["snapshotId"] as? String
                if command == "save_editor_inventory" { return try inventory(snapshotID: snapshotID) }
                if params["source"] == nil || params["source"] is NSNull {
                    guard let selected = try inventory(snapshotID: snapshotID)["defaultSource"] as? [String: String] else {
                        throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.selectSource")
                    }
                    input["source"] = selected
                }
            } catch let error as SaveFailure {
                throw WorkerFailure(error.code, error.presentation, diagnostic: error.description)
            }
        }
        if command == "save_editor_apply" {
            // Unsubmitted text stays in the Host. Retain only still-editable,
            // unstaged semantic entries, including the final weapon group.
            guard let drafts = (input.removeValue(forKey: "draftEntryIds") ?? []) as? [String] else {
                throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation")
            }
            var continuous = [String]()
            if !drafts.isEmpty {
                let fields = input.filter { $0.key == "workspaceId" }
                let rows = try dispatch("save_editor_query", params: fields) { codec, document, generation, _ in
                    let ids = drafts.filter { !$0.hasPrefix("p:") }
                    return ["rows": try codec.stagedRows(document, entryIDs: ids, generation: generation, language: "en")]
                }["rows"] as! [SaveObject]
                let actions = try dispatch("save_editor_review", params: fields)["actions"] as! [SaveObject]
                let available = Set(rows.compactMap { $0["id"] as? String })
                    .subtracting(actions.compactMap { $0["id"] as? String })
                continuous = drafts.filter(available.contains)
            }
            var result = try dispatch(command, params: input)
            result["continuousDraftEntryIds"] = continuous
            return result
        }
        let reply: SaveObject
        do {
            let candidate = try dispatch(command, params: input)
            // Stage checks conflicts and unlocks first. A plain default then
            // withdraws this intent; raw IEEE input may materialize missing
            // links despite the identical displayed number.
            if command == "save_editor_stage", let id = input["entryId"] as? String, HadesSaveAspects.owns(id),
               let actions = candidate["actions"] as? [SaveObject], actions.contains(where: { $0["id"] as? String == id }),
               let value = input["value"] as? NSDictionary, value["encoding"] == nil,
               try matchesAspectBaseline(id, value: value, params: input) {
                reply = try dispatch("save_editor_unstage", params: input)
            } else { reply = candidate }
        } catch let error as WorkerFailure where command == "save_editor_stage" &&
                error.presentation == "hades.saveEditor.error.overlappingActions" {
            // Changing one entry back to its baseline withdraws only its own
            // intent, even when a second entry has already moved that value.
            guard let id = input["entryId"] as? String else { throw error }
            let baseline = try dispatch("save_editor_query", params: input) { codec, document, generation, _ in
                if id.hasPrefix("aspectSelection:") {
                    return ["unchanged": try HadesSaveAspects.unchanged(id, value: input["value"], baseline: document.file)]
                }
                if id.hasPrefix("mirror:") {
                    return ["unchanged": try HadesSaveMirror.unchanged(id, value: input["value"], baseline: document.file)]
                }
                if id.hasPrefix("p:") {
                    let browser = HadesLuaBrowser(codec: codec, document: document.file, generation: generation, language: "en")
                    return ["unchanged": try browser.resolve(id).item.sameScalar(as: .typedScalar(input["value"]))]
                }
                guard id.hasPrefix("resource:"),
                      case .number(let bits) = try HadesLuaValue.typedScalar(input["value"]) else { throw error }
                let rows = try codec.stagedRows(document, entryIDs: [id], generation: generation, language: "en")
                let original = rows.first { $0["id"] as? String == id }!["value"]
                return ["unchanged": try HadesLuaValue.typedNumber(original).bitPattern == bits]
            }
            guard saveBool(baseline["unchanged"]) == true else { throw error }
            reply = try dispatch("save_editor_unstage", params: input)
        }
        let language = params["language"] as? String ?? "en"
        var output = HadesSaveResources.hostReply(reply, language: language)
        let review = output["review"] as? SaveObject ?? output
        guard let actions = review["actions"] as? [SaveObject] else { return output }
        let ids = actions.map { $0["id"] as! String }
        let mirror = ids.contains { $0.hasPrefix("mirror:") }
        let aspects = ids.contains(where: HadesSaveAspects.owns)
        let physical = ids.contains { $0.hasPrefix("p:") }
        guard mirror || aspects || physical else { return output }
        let projected = try dispatch("save_editor_query", params: input) { codec, document, generation, _ in
            var paired = mirror ? try HadesSaveMirror.project(review, baseline: document.file, language: language) : review
            if physical {
                let browser = HadesLuaBrowser(codec: codec, document: document.file, generation: generation, language: language)
                var actions = paired["actions"] as! [SaveObject]
                for (index, action) in actions.enumerated() {
                    guard let id = action["id"] as? String, id.hasPrefix("p:") else { continue }
                    let fields = try browser.detail(id, full: false)
                    for key in ["owner", "group", "operations", "hasChildren", "warning"] { actions[index][key] = fields[key] }
                    var header = document.file.header
                    if let effect = try browser.projectHeader(id, keys: browser.resolve(id).keys,
                                                              replacement: .typedScalar(action["typedValue"]), into: &header) {
                        actions[index]["effects"] = [effect]
                        paired["effectCount"] = (paired["effectCount"] as! Int) + 1
                    }
                }
                paired["actions"] = actions
            }
            if !aspects { return paired }
            return try HadesSaveAspects(file: document.file, catalog: codec.catalog).project(paired, language: language)
        }
        if output["review"] == nil { return projected }
        output["review"] = projected
        return output
    }

    private func matchesAspectBaseline(_ id: String, value: NSDictionary, params: SaveObject) throws -> Bool {
        let row = try dispatch("save_editor_detail", params: params) { codec, document, generation, _ in
            // This exact ID was admitted against this baseline by Stage.
            try codec.stagedRows(document, entryIDs: [id], generation: generation, language: "en").first!
        }
        return value.isEqual(row["value"])
    }

    /// Only sources come from a backup. Targets always name live physical service.
    private func inventory(snapshotID: String?) throws -> SaveObject {
        let files = try service.sourceFiles(snapshotID: snapshotID)
        let sources = HadesSaveProvider.editorFiles(files)
        var defaults: [SaveKey] = []
        for file in files where file.key.relativePath == "activeProfile" {
            let marker: Data
            do { marker = try service.read(file.key, snapshotID: snapshotID) }
            catch is SaveFailure where snapshotID == nil { continue }
            guard let slot = HadesSaveProvider.activeSlot(marker) else { continue }
            let key = SaveKey(rootID: file.key.rootID, relativePath: "Profile\(slot).sav")
            if sources.contains(where: { $0["rootId"] == key.rootID && $0["relativePath"] == key.relativePath }) {
                defaults.append(key)
            }
        }
        let selected = defaults.count == 1 ? defaults.first?.identity : nil
        return ["sources": sources, "targets": try HadesSaveProvider.editorFiles(service.resolve()),
                "defaultSource": selected as Any]
    }
}
