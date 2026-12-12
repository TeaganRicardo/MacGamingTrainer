import Foundation

extension WorkerSave where Codec == HadesSaveResources {
    func hades(_ command: String, params: SaveObject) throws -> SaveObject {
        if command.hasPrefix("core.save.") { return try dispatch(command, params: params) }
        if command == "save_editor_detail", let id = params["entryId"] as? String, id.hasPrefix("p:") {
            return try dispatch(command, params: params) { _, document, generation, _ in
                let browser = HadesLuaBrowser(document: document, generation: generation,
                                              language: params["language"] as? String ?? "en")
                return ["row": try browser.detail(id)]
            }
        }
        if command == "save_editor_query", params["domain"] as? String == "advanced" {
            return try dispatch(command, params: params) { _, document, generation, _ in
                guard let parent = params["parentId"] as? String, (params["query"] ?? "") as? String == "",
                      let offset = BackendFiles.integer(params["offset"] ?? 0),
                      let limit = BackendFiles.integer(params["limit"] ?? 100) else {
                    throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery",
                                      "Select a physical table for direct browsing.")
                }
                let browser = HadesLuaBrowser(document: document, generation: generation,
                                              language: params["language"] as? String ?? "en")
                var page = try browser.children(parent, offset: offset, limit: limit)
                page["workspaceId"] = params["workspaceId"]
                return page
            }
        }
        var input = params
        if command == "save_editor_query", input["domain"] == nil { input["domain"] = "resources" }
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
            // Unsubmitted text stays in the Host. A balance edit cannot retire
            // another catalog balance; retain only still-editable, unstaged IDs.
            guard let drafts = (input.removeValue(forKey: "draftEntryIds") ?? []) as? [String] else {
                throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation")
            }
            var continuous = [String]()
            if !drafts.isEmpty {
                let fields = input.filter { $0.key == "workspaceId" }
                let rows = try dispatch("save_editor_query", params: fields)["rows"] as! [SaveObject]
                let actions = try dispatch("save_editor_review", params: fields)["actions"] as! [SaveObject]
                let available = Set(rows.compactMap { $0["id"] as? String })
                    .subtracting(actions.compactMap { $0["id"] as? String })
                continuous = drafts.filter(available.contains)
            }
            var result = try dispatch(command, params: input)
            result["continuousDraftEntryIds"] = continuous
            return result
        }
        let reply = try dispatch(command, params: input)
        let language = params["language"] as? String ?? "en"
        var output = HadesSaveResources.hostReply(reply, language: language)
        let review = output["review"] as? SaveObject ?? output
        guard let actions = review["actions"] as? [SaveObject],
              actions.contains(where: { ($0["id"] as! String).hasPrefix("mirror:") }) else { return output }
        let projected = try dispatch("save_editor_query", params: input) { _, document, _, _ in
            try HadesSaveMirror.project(review, baseline: document, language: language)
        }
        if output["review"] == nil { return projected }
        output["review"] = projected
        return output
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
