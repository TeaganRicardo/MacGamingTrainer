import Foundation

/// Answers Core's own Save Editor shapes (`TrainerSaveEditorContract`) for a
/// workspace that asked for them. Rules, linked effects and writes stay in
/// `moduleReply`; this file only turns their results into rows and text, so
/// Core never meets a Lua type.
extension WorkerSave where Codec == Hades2SaveCodec {
    func contractReply(_ command: String, params: SaveObject, baseline: String?) throws -> SaveObject {
        try admitSelection(command, params)
        var input = params
        if input["language"] == nil { input["language"] = "en" }
        let language = input["language"] as? String ?? "en"
        switch command {
        case "save_editor_query", "save_editor_detail", "save_editor_review":
            // Core's reads name no baseline; every reply names the one it read.
            input["baselineGeneration"] = baseline
        case "save_editor_open", "save_editor_close": break
        default:
            guard params["baselineGeneration"] as? String == baseline else {
                throw WorkerFailure("stale_baseline", "host.saveEditor.staleBaseline", diagnostic: "Stale baseline.")
            }
        }
        switch command {
        case "save_editor_open":
            // A new workspace has no edits, so Core's own empty review is already in shape.
            var summary = try dispatch(command, params: input)
            summary["domains"] = Hades2SaveCodec.contractDomains(language)
            return summary
        case "save_editor_target":
            // Project first: Core must never retarget behind a reply that failed.
            let review = try contractReview(moduleReply("save_editor_review", params: input), params: input, language)
            var summary = try dispatch(command, params: input)
            summary["domains"] = Hades2SaveCodec.contractDomains(language)
            summary["review"] = review
            return summary
        case "save_editor_query":
            return try dispatch(command, params: input) { codec, document, generation, pending in
                let domains = Hades2SaveCodec.contractDomains(language)
                var queryInput = input
                let navigation = queryInput.removeValue(forKey: "navigation")
                let query = try SaveEditorQuery(queryInput, domains: domains)
                let domain = query.domain ?? domains[0]["id"] as! String
                guard let workspace = input["workspaceId"] as? String, domain == "advanced" || navigation == nil else {
                    throw Hades2SaveAdvanced.invalid
                }
                let rows: [SaveObject]
                var crumbs: [SaveObject] = []
                if domain == "advanced" {
                    let browser = Hades2SaveAdvanced(zh: language == "zh-CN")
                    let route = try Hades2SaveContractNavigation.resolve(navigation, workspace: workspace,
                        baseline: generation, in: document.file, browser: browser)
                    rows = try browser.browse(document.file, path: route.path, search: query.text, offset: 0, limit: Int.max).items
                    crumbs = route.crumbs
                } else {
                    rows = try codec.contractRows(document.file, domain: domain, search: query.text,
                                                  pending: pending, language: language)
                }
                // A page is cut between owners, so each raw row needs its owner first.
                let owned = rows.map { raw -> SaveObject in
                    raw.merging(["ownerId": raw["entityId"] as? String ?? "entry:" + (raw["id"] as! String)]) { $1 }
                }
                var page = query.page(owned) { raw in
                    var row = codec.contractRow(raw, file: document.file, language: language)
                    row["baselineGeneration"] = generation
                    row["domain"] = domain
                    if domain == "advanced" { Hades2SaveContractNavigation.attach(raw, to: &row, workspace: workspace, baseline: generation) }
                    return row
                }
                if domain == "advanced" { page["breadcrumbs"] = crumbs }
                page["baselineGeneration"] = generation
                return page
            }
        case "save_editor_detail":
            return try dispatch(command, params: input) { codec, document, generation, _ in
                guard let id = input["entryId"] as? String else { throw codec.failure(.unknownDetail) }
                if id.hasPrefix("investigate:") {
                    var row = try codec.contractInvestigationDetail(id, file: document.file, language: language)
                    row["baselineGeneration"] = generation
                    return ["row": row]
                }
                guard let raw = try codec.contractEntry(id, document: document, generation: generation, language: language)
                    else { throw codec.failure(.unknownDetail) }
                var row = codec.contractRow(raw, file: document.file, language: language, full: true)
                row["baselineGeneration"] = generation
                // "entities" lists every field that has a meaning, "discover" also raw data.
                row["domain"] = Hades2SaveTypedText.owns(id) ? "discover" : "entities"
                return ["row": row]
            }
        case "save_editor_stage":
            let id = input["entryId"] as? String ?? ""
            let entry = try stageable(id, params: input, language)
            guard let operation = input["operation"] as? String, entry.operations.contains(operation) else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
            }
            if operation == "append" {
                guard Hades2SaveTypedText.owns(id), entry.kinds.contains("addMembership"),
                      let pair = input["value"] as? SaveObject, Set(pair.keys) == ["key", "value"],
                      let key = pair["key"] as? SaveObject, key["luaType"] is String,
                      let value = pair["value"] as? SaveObject, value["luaType"] is String else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
                }
                input["operation"] = "addMembership"
                input["value"] = ["key": key, "value": value]
            } else if operation == "set" {
                if Hades2SaveTypedText.owns(id) { input["value"] = try Hades2SaveTypedText.parse(input["value"]) }
                else if entry.kinds == ["setEnum"] { input["operation"] = "setEnum" }
            }
            return try contractReview(moduleReply(command, params: input), params: input, language)
        case "save_editor_unstage", "save_editor_cancel", "save_editor_review":
            return try contractReview(moduleReply(command, params: input), params: input, language)
        default:
            return try moduleReply(command, params: input)
        }
    }

    /// The operations this contract's row for `id` offers, and the module's own
    /// name for them: Core has one "set", the module tells a choice from a value.
    private func stageable(_ id: String, params: SaveObject, _ language: String) throws -> (operations: [String], kinds: [String]) {
        var entry: (operations: [String], kinds: [String]) = ([], [])
        _ = try dispatch("save_editor_query", params: params) { codec, document, generation, _ in
            guard let raw = try codec.contractEntry(id, document: document, generation: generation, language: language) else { return [:] }
            entry.kinds = raw["mutationKinds"] as? [String] ?? []
            entry.operations = codec.contractRow(raw, file: document.file, language: language)["operations"] as? [String] ?? []
            return [:]
        }
        return entry
    }

    private func contractReview(_ reply: SaveObject, params: SaveObject, _ language: String) throws -> SaveObject {
        try dispatch("save_editor_query", params: params) { codec, document, _, _ in
            codec.contractReview(reply, file: document.file, language: language)
        }
    }
}

extension Hades2SaveCodec {
    /// The shared editor's editable fields and evidence pages.
    static func contractDomains(_ language: String) -> [SaveObject] {
        [("entities", "hades2.worker.saveContract.all.content"),
         ("records", "hades2.saveEditor.workbench.section.records"),
         ("resources", "hades2.saveEditor.workbench.section.resources"),
         ("story", "hades2.saveEditor.workbench.section.story"),
         ("growth", "hades2.saveEditor.workbench.section.growth"),
         ("advanced", "hades2.saveEditor.workbench.section.advanced"),
         ("playerStats", "hades2.saveEditor.group.statistics"), ("quests", "hades2.worker.saveContract.quests.and.objectives"),
         ("arcana", "hades2.saveEditor.group.arcana"), ("weapons", "hades2.saveEditor.group.weapons"),
         ("relationships", "hades2.saveEditor.group.characters"), ("flags", "hades2.saveEditor.group.story"),
         ("dialogue", "hades2.worker.saveDialogueReset.dialogue.history"), ("investigate", "hades2.saveEditor.pack.investigation"), ("discover", "hades2.worker.saveContract.search.everything"),
        ].map { ["id": $0, "title": BackendFiles.localizedText($1, language)] }
    }

    func contractRows(_ file: Hades2SaveDocument, domain: String, search: String,
                      pending: Int, language: String) throws -> [SaveObject] {
        let scopes: Set<String> = ["records", "resources", "story", "growth"]
        var params: SaveObject = ["domain": scopes.contains(domain) ? "entities" : domain, "search": search]
        if scopes.contains(domain) { params["scope"] = domain }
        let page = try project(file, params: params, pendingCount: pending, language: language, unpaged: true)
        if let entities = page["entities"] as? [SaveObject] {
            return entities.flatMap { entity in
                (entity["items"] as! [SaveObject]).map { raw in
                    var row = raw
                    row["entityId"] = entity["id"]
                    row["entityName"] = entity["name"]
                    return row
                }
            }
        }
        let items = page["items"] as! [SaveObject]
        if domain == "investigate" {
            return items.flatMap { raw -> [SaveObject] in
                guard raw["canStage"] as? Bool == true, let stageID = raw["stageID"] as? String,
                      stageID.hasPrefix("dialogueReset:") else { return [raw] }
                var reset = Hades2SaveDialogueReset.row(String(stageID.dropFirst("dialogueReset:".count)),
                                                        played: true, editable: true, zh: language == "zh-CN")
                reset["entityId"] = raw["entityId"]
                reset["entityName"] = raw["entityName"]
                reset["group"] = raw["group"]
                return [raw, reset]
            }
        }
        return items
    }

    /// The baseline row behind any ID a query returned.
    func contractEntry(_ id: String, document: Document, generation: String, language: String) throws -> SaveObject? {
        if Hades2SaveTypedText.owns(id) {
            return try Hades2SaveAdvanced(zh: language == "zh-CN").resolve(id, original: document.file).row
        }
        if id.hasPrefix("quest:"), let quest = try Hades2SaveQuest(id, state: document.file.gameState()) {
            return quest.row(.init(text, language))
        }
        guard var row = try stagedRows(document, entryIDs: [id], generation: generation, language: language)
            .first(where: { ($0["id"] as! String).utf8.elementsEqual(id.utf8) }) else { return nil }
        row["mutationKinds"] = row["mutationKinds"] ?? row["operations"]
        return row
    }

    func contractRow(_ raw: SaveObject, file: Hades2SaveDocument, language: String, full: Bool = false) -> SaveObject {
        let id = raw["id"] as! String, editable = raw["editable"] as! Bool
        let kinds = raw["mutationKinds"] as? [String] ?? []
        var row: SaveObject = [
            "id": id, "name": raw["name"]!, "englishName": raw["englishName"]!,
            "ownerId": raw["entityId"] as? String ?? "entry:" + id, "owner": raw["entityName"] as? String ?? "",
            "editable": editable, "choices": [SaveObject](),
            "operations": !editable ? [] : kinds.contains("unset") ? ["set", "unset"] : ["set"],
        ]
        row["warning"] = editable ? raw["warning"] : Self.blockReason(raw, language)
        if id.hasPrefix("investigate:") {
            row["valueType"] = "string"
            row["value"] = NSNull()
            row["displayValue"] = Self.investigationStatus(raw["status"] as? String ?? "unknown", language)
            row["hasDetail"] = true
            row["warning"] = Self.investigationBlock(raw, language)
            if let lines = raw["content"] as? [String], !lines.isEmpty {
                row["content"] = lines.map { ["speaker": "", "text": $0] }
            }
            row["group"] = raw["group"] as? String ?? ""
            row["groupId"] = row["group"]
            return row
        }
        if id.hasPrefix("dialogueReset:"), editable {
            row["rowAction"] = ["title": BackendFiles.localizedText("hades2.worker.saveScenes.reset.scene", language),
                                "operation": "set", "value": false] as SaveObject
        }
        var group = raw["group"] as? String ?? ""
        if Hades2SaveTypedText.owns(id) {
            if editable && kinds.contains("addMembership") {
                var operations = row["operations"] as! [String]
                operations.append("append")
                row["operations"] = operations
                let empty: SaveObject = ["luaType": "string", "value": ""]
                row["appendDefaults"] = ["key": empty, "value": empty]
            }
            // A bare key such as "1" says nothing without the table it is in.
            if group.isEmpty { group = Self.pathText((raw["path"] as! [Any]).dropLast()) }
            func stored() -> SaveObject? {
                (try? Hades2SaveAdvanced(zh: language == "zh-CN").resolve(id, original: file)).map { Hades2SaveAdvanced.typed($0.value) }
            }
            row["valueType"] = TrainerSaveEditorContract.typedText
            // A table can be large, so only Detail carries the text itself.
            row["value"] = full ? stored().map { Hades2SaveTypedText.text($0) } as Any? ?? NSNull() : NSNull()
            if id == Hades2SaveAdvanced.rootID {
                row["displayValue"] = Hades2SaveTypedText.children(file.values[0].entries.count, language)
            } else if let count = raw["childCount"] as? Int {
                row["displayValue"] = Hades2SaveTypedText.children(count, language)
            } else {
                // Only a binary string is missing from its own row; looking up
                // every value again would walk its whole table once per row.
                let node = raw["typedValue"] as? SaveObject ?? raw["value"] as? SaveObject
                    ?? (raw["valueType"] as? String == "binary" ? stored() : nil)
                    ?? ["luaType": raw["valueType"]!, "value": raw["value"]!]
                row["displayValue"] = Hades2SaveTypedText.display(node, language: language)
            }
        } else {
            let field = ContractField(raw, language)
            row.merge(field.shape) { _, new in new }
            row["value"] = field.wire(raw["value"])
            row["displayValue"] = field.display(raw["value"])
        }
        row["group"] = group
        row["groupId"] = group
        return row
    }

    private static func investigationStatus(_ value: String, _ language: String) -> String {
        BackendFiles.localizedTextIfPresent("hades2.saveEditor.pack.evidence." + value, language) ?? value
    }
    private static func investigationBlock(_ raw: SaveObject, _ language: String) -> String? {
        if let code = raw["blockReasonCode"] as? String {
            return BackendFiles.localizedTextIfPresent("hades2.saveEditor.investigate.block." + code, language) ?? raw["reason"] as? String
        }
        return raw["reason"] as? String
    }

    /// The details are read-only. A native reset remains a separate row with
    /// its physical dialogueReset identity and the existing verified write rule.
    func contractInvestigationDetail(_ id: String, file: Hades2SaveDocument, language: String) throws -> SaveObject {
        let detail = try investigationDetail(id, file: file, language: language)
        let title = detail["scene"] as! String
        let status = Self.investigationStatus(detail["status"] as! String, language)
        var content: [SaveObject] = []
        func line(_ title: String = "", _ value: String) { content.append(["speaker": title, "text": value]) }
        func label(_ key: String) -> String { BackendFiles.localizedText("hades2.saveEditor.pack." + key, language) }
        func tree(_ row: SaveObject, _ indent: Int) {
            let evidence = Self.investigationStatus(row["evidence"] as? String ?? "unknown", language)
            let observation = (row["observation"] as? String).map { " · " + $0 } ?? ""
            line("", String(repeating: "  ", count: indent) + (row["text"] as! String) + " [" + evidence + observation + "]")
            for child in row["children"] as! [SaveObject] { tree(child, indent + 1) }
        }
        line(label("source"), Self.investigationStatus(detail["sourceStatus"] as! String, language))
        line(label("future"), Self.investigationStatus(detail["futureEligibility"] as! String, language))
        if let block = Self.investigationBlock(detail, language) { line("", block) }
        if let definitions = detail["definitions"] as? [SaveObject] {
            for definition in definitions {
                let file = definition["file"] as! String
                let number = definition["line"] as! Int
                line(label("definition"), "\(file):\(number)")
                for requirement in definition["requirements"] as! [SaveObject] {
                    if let scope = requirement["scope"] as? String { line("", scope) }
                    tree(requirement["tree"] as! SaveObject, 0)
                }
            }
        }
        for entry in detail["lines"] as? [SaveObject] ?? [] {
            let primary = entry[language == "zh-CN" ? "zhCN" : "en"] as! [String]
            let alternate = entry[language == "zh-CN" ? "en" : "zhCN"] as! [String]
            let speaker = entry["speaker"] as! String
            line(label("cue"), entry["cueId"] as! String)
            for text in primary.isEmpty ? alternate : primary { line(speaker, Hades2TextRendering.clean(text)) }
        }
        var result: SaveObject = ["id": id, "domain": "investigate", "name": title, "englishName": title,
            "ownerId": "entry:" + id, "owner": "", "groupId": "investigate", "group": label("investigation"),
            "valueType": "string", "value": NSNull(), "displayValue": status, "editable": false,
            "operations": [String](), "choices": [SaveObject](), "hasDetail": true, "content": content]
        result["warning"] = Self.investigationBlock(detail, language)
        return result
    }

    func contractReview(_ reply: SaveObject, file: Hades2SaveDocument, language: String) -> SaveObject {
        let browser = Hades2SaveAdvanced(zh: language == "zh-CN")
        let actions = (reply["actions"] as! [SaveObject]).map { action -> SaveObject in
            let id = action["id"] as! String, name = action["name"] as! String
            let field = ContractField(action, language)
            var output: SaveObject = ["id": id, "operation": action["operation"] as? String == "unset" ? "unset" : "set"]
            if Hades2SaveTypedText.owns(id) {
                let removed = action["afterPresent"] as? Bool == false
                let before = action["typedBefore"] as! SaveObject, after = action["typedAfter"] as! SaveObject
                output["name"] = (try? browser.resolve(id, original: file)).map { source in
                    source.path.map(\.display).joined(separator: " › ")
                } ?? name
                output["valueType"] = TrainerSaveEditorContract.typedText
                output["value"] = removed ? NSNull() : Hades2SaveTypedText.text(after)
                output["before"] = action["beforePresent"] as? Bool == false ? ContractField.absent
                    : Hades2SaveTypedText.display(before, language: language, review: true)
                output["after"] = removed ? BackendFiles.localizedText("hades2.saveEditor.advanced.removed", language)
                    : Hades2SaveTypedText.display(after, language: language, review: true)
            } else {
                let owner = action["entityName"] as? String ?? name
                output["name"] = name.hasPrefix(owner) ? name : owner + " · " + name
                output["valueType"] = field.type
                output["value"] = field.wire(action["after"])
                output["before"] = field.display(action["before"])
                output["after"] = field.display(action["after"])
            }
            output["effects"] = (action["effects"] as! [SaveObject]).map { effect -> SaveObject in
                let linked = ContractField(effect, language)
                return ["id": effect["id"]!, "name": effect["name"]!,
                        "before": effect["beforeDisplay"] as? String ?? linked.display(effect["before"]),
                        "after": effect["afterDisplay"] as? String ?? linked.display(effect["after"])]
            }
            return output
        }
        return ["baselineGeneration": reply["baselineGeneration"]!, "actions": actions, "count": actions.count,
                "effectCount": actions.reduce(0) { $0 + ($1["effects"] as! [SaveObject]).count }]
    }

    private static func pathText(_ path: some Sequence<Any>) -> String {
        path.map { (try? Hades2SaveAdvanced.Key(component: $0))?.display ?? "?" }.joined(separator: " › ")
    }

    private static func blockReason(_ raw: SaveObject, _ language: String) -> Any? {
        if let reason = raw["readOnlyReason"] ?? raw["reason"] { return reason }
        switch raw["blockReasonCode"] as? String {
        case "ambiguousOwner": return BackendFiles.localizedText("hades2.saveEditor.discovery.reason.ambiguousOwner", language)
        case "familiarUpgradeOwnerUnsupported":
            return BackendFiles.localizedText("hades2.saveEditor.discovery.reason.familiarUpgradeOwnerUnsupported", language)
        case "noIndependentToolSelection":
            return BackendFiles.localizedText("hades2.saveEditor.discovery.reason.noIndependentToolSelection", language)
        case nil: return nil
        default: return BackendFiles.localizedText("hades2.saveEditor.discovery.reason.unsupportedOwner", language)
        }
    }

    /// How one semantic field crosses, the same for its row, its staged value
    /// and an effect on it.
    private struct ContractField {
        static let absent = "—"
        let type: String
        private let language: String
        private let choices: [String]
        private let names: [String: String]
        private let recorded: Bool
        private let bounds: SaveObject?

        init(_ row: SaveObject, _ language: String) {
            self.language = language
            type = row["valueType"] as? String ?? ""
            choices = type == "enum" ? row["choices"] as? [String] ?? [] : []
            names = row["choiceNames"] as? [String: String] ?? [:]
            recorded = ["dialogue", "flags"].contains(row["domain"] as? String)
            bounds = row["constraints"] as? SaveObject
        }

        var shape: SaveObject {
            var shape: SaveObject = ["valueType": type, "choices": choices.map { ["value": $0, "name": names[$0] ?? $0] }]
            if let bounds, bounds["min"] != nil || bounds["max"] != nil {
                shape["constraints"] = bounds.filter { ["min", "max"].contains($0.key) }
            }
            return shape
        }

        func wire(_ value: Any?) -> Any {
            if type == "enum" {
                if let choice = value as? String { return choice }
                // A run result is stored as a number, but chosen by name.
                if let code = (value as? NSNumber).flatMap({ Int(exactly: $0) }) { return String(code) }
                // An absent quest status is itself one of the choices.
                return choices.contains("Unrecorded") ? "Unrecorded" : NSNull()
            }
            // Only a stored negative zero reaches a semantic field as a tagged number.
            if let tag = value as? SaveObject, case .number(let number)? = try? Hades2SaveAdvanced.Key(component: tag) { return number }
            return value ?? NSNull()
        }

        func display(_ value: Any?) -> String {
            switch wire(value) {
            case is NSNull: return Self.absent
            case let node as SaveObject: return Hades2SaveTypedText.display(node, language: language, review: true)
            case let text as String: return names[text] ?? (text.isEmpty ? "\"\"" : text)
            case let other:
                if let flag = saveBool(other) {
                    let key = recorded ? (flag ? "hades2.saveEditor.true" : "hades2.saveEditor.false")
                        : (flag ? "hades2.saveEditor.workbench.yes" : "hades2.saveEditor.workbench.no")
                    return BackendFiles.localizedText(key, language)
                }
                return (other as? NSNumber).map { Hades2SaveTypedText.number($0.doubleValue) } ?? Self.absent
            }
        }
    }
}
