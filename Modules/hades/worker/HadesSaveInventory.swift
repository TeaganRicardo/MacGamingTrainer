import Foundation

extension WorkerSave where Codec == HadesSaveResources {
    func hades(_ command: String, params: SaveObject) throws -> SaveObject {
        if command.hasPrefix("core.save.") { return try dispatch(command, params: params) }
        if command == "save_editor_detail", let id = params["entryId"] as? String,
           id.hasPrefix("p:") || id.hasPrefix("h:") {
            return try dispatch(command, params: params) { codec, document, generation, _ in
                let browser = HadesLuaBrowser(codec: codec, document: document, generation: generation,
                                              language: params["language"] as? String ?? "en")
                return ["row": try browser.detail(id)]
            }
        }
        if command == "save_editor_query", let domain = (params["domain"] ?? "resources") as? String,
           HadesSaveResources.ordinaryDomains.contains(domain) {
            return try dispatch(command, params: params) { codec, document, generation, _ in
                try HadesLuaBrowser(codec: codec, document: document, generation: generation,
                                    language: params["language"] as? String ?? "en").ownerPage(params, domain: domain)
            }
        }
        if command == "save_editor_query", params["domain"] as? String == "advanced" {
            return try dispatch(command, params: params) { codec, document, generation, _ in
                try HadesLuaBrowser(codec: codec, document: document, generation: generation,
                                    language: params["language"] as? String ?? "en").advancedPage(params)
            }
        }
        var input = params
        if command == "save_editor_query", input["limit"] == nil { input["limit"] = 100 }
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
            // Physical identities expire at Apply, even for rows now at the same index.
            guard let drafts = (input["draftEntryIds"] ?? []) as? [String] else {
                throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation")
            }
            input["draftEntryIds"] = drafts.filter { !$0.hasPrefix("p:") }
        }
        do {
            return try HadesSaveResources.hostReply(dispatch(command, params: input))
        } catch let failure as WorkerFailure where failure.code == "invalid_request"
                  && failure.presentation == "host.backend.error.invalidRequest" {
            // A valid picker request can outlive a slot. Core still owns
            // membership, snapshot verification and workspace admission.
            let retarget = command == "save_editor_target" && input["target"] != nil && input["snapshotId"] == nil
            guard command == "save_editor_open" || retarget,
                  let language = (input["language"] ?? "en") as? String, ["en", "zh-CN"].contains(language)
            else { throw failure }
            if command == "save_editor_open", let source = input["source"],
               Set((source as? SaveObject ?? [:]).keys) != ["rootId", "relativePath"] {
                throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.selectSource", diagnostic: failure.diagnostic)
            }
            throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.operationFailed", diagnostic: failure.diagnostic)
        }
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
