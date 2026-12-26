import Foundation

extension WorkerSave where Codec == HadesSaveResources {
    func hades(_ command: String, params: SaveObject, declaredPack: Bool = false) throws -> SaveObject {
        if command.hasPrefix("core.save.") { return try dispatch(command, params: params) }
        let input: SaveObject
        do { input = declaredPack ? try HadesSavePack.request(command, params) : params }
        catch let error as SaveFailure { throw WorkerFailure(error.code, error.presentation, diagnostic: error.description) }
        let reply = try editorReply(command, params: input, declaredPack: declaredPack)
        return declaredPack ? HadesSavePack.reply(reply, domain: params["domain"] as? String,
                                                   language: params["language"] as? String ?? "en") : reply
    }

    private func editorReply(_ command: String, params: SaveObject, declaredPack: Bool) throws -> SaveObject {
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
                    guard let selected = try sourceInventory(snapshotID: snapshotID).preferred?.identity else {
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
            let reply = try dispatch(command, params: input)
            return declaredPack ? reply : HadesSaveResources.hostReply(reply)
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

    private func sourceInventory(snapshotID: String?) throws -> (files: [SaveFile], preferred: SaveKey?, missing: [SaveKey]) {
        let files = try service.sourceFiles(snapshotID: snapshotID)
        var defaults: [SaveKey] = []
        var missing: [SaveKey] = []
        for file in files where file.key.relativePath == "activeProfile" {
            let marker: Data
            do { marker = try service.read(file.key, snapshotID: snapshotID) }
            catch is SaveFailure where snapshotID == nil { continue }
            guard let slot = HadesSaveProvider.activeSlot(marker) else { continue }
            let main = SaveKey(rootID: file.key.rootID, relativePath: "Profile\(slot).sav")
            if !files.contains(where: { $0.key == main }) {
                missing.append(main)
            } else if let key = HadesSaveProvider.resumeSource(slot: slot, rootID: main.rootID, files: files) {
                defaults.append(key)
            }
        }
        return (files, defaults.count == 1 ? defaults.first : nil, missing)
    }

    /// Only sources come from a backup. Targets always name live physical files.
    private func inventory(snapshotID: String?) throws -> SaveObject {
        let (files, preferred, missing) = try sourceInventory(snapshotID: snapshotID)
        let liveFiles = snapshotID == nil ? files : try service.resolve()
        var sources = [[String: String]]()
        var issues = missing.map { sourceIssue($0, Self.missingSource) }
        var recoveryTargets = [[String: String]]()
        var readable = Set<SaveKey>()
        for file in files {
            guard let row = HadesSaveProvider.editorFile(file.key) else { continue }
            do {
                let bytes = try file.data()
                if let issue = HadesSaveResources.recoveryDiagnosis(bytes) {
                    issues.append(sourceIssue(file.key, issue.failure))
                    if snapshotID == nil, issue.recoverable { recoveryTargets.append(row) }
                } else {
                    sources.append(row)
                    readable.insert(file.key)
                }
            } catch POSIXError.ENOENT {
                issues.append(sourceIssue(file.key, Self.missingSource))
            } catch {
                issues.append(sourceIssue(file.key, SaveFailure("save_unreadable",
                    "hades.saveEditor.error.sourceUnreadable", SaveFailure.diagnostic(for: error))))
            }
        }
        if snapshotID != nil {
            recoveryTargets = liveFiles.compactMap { file in
                guard let row = HadesSaveProvider.editorFile(file.key), let bytes = try? file.data(),
                      HadesSaveResources.recoveryDiagnosis(bytes)?.recoverable == true else { return nil }
                return row
            }
        }
        let selected = preferred.flatMap { readable.contains($0) ? $0.identity : nil }
        return ["sources": sources, "targets": HadesSaveProvider.editorFiles(liveFiles),
                "defaultSource": selected as Any, "sourceIssues": issues, "recoveryTargets": recoveryTargets]
    }

    private static var missingSource: SaveFailure {
        SaveFailure("save_not_found", "hades.saveEditor.error.sourceMissing", "The selected Hades save file was not found.")
    }

    private func sourceIssue(_ key: SaveKey, _ failure: SaveFailure) -> [String: String] {
        var row = key.identity
        row["code"] = failure.code
        row["presentation"] = failure.presentation
        return row
    }
}

extension HadesSaveResources {
    // Refuse any slot declaring an unknown container version, even when its checksum also fails.
    static func recoveryDiagnosis(_ bytes: Data) -> (failure: SaveFailure, recoverable: Bool)? {
        if let version = HadesSaveDocument.declaredVersion(bytes), version != HadesSaveDocument.version {
            return (SaveFailure("save_unsupported_format", "hades.saveEditor.error.unsupportedVersion",
                                "Only Hades v16 saves are supported."), false)
        }
        do {
            _ = try HadesSaveDocument(decoding: bytes)
            return nil
        } catch let failure as SaveFailure {
            if failure.presentation == "hades.saveEditor.error.checksumMismatch" {
                return (SaveFailure("save_checksum_mismatch", failure.presentation, failure.description), true)
            }
            return (SaveFailure("save_invalid_format", failure.presentation, failure.description), true)
        } catch {
            return (SaveFailure("save_unreadable", "hades.saveEditor.error.sourceUnreadable", SaveFailure.diagnostic(for: error)), false)
        }
    }

    func validateRecoveryTarget(_ bytes: Data) throws {
        if let issue = Self.recoveryDiagnosis(bytes) {
            if issue.recoverable { return }
            throw issue.failure
        }
        throw SaveFailure("save_target_not_damaged", "hades.saveEditor.error.recoveryTargetHealthy",
                          "Slot recovery requires a damaged target.")
    }
}
