import Foundation

typealias SelectedWorkerAdapter = GenericSaveEditorWorker

private struct Field {
    let id, domain, english, chinese, owner, ownerEnglish, ownerChinese, group, groupEnglish, groupChinese, type: String
    var choices: [[String]] = []
    var range: ClosedRange<Double>? = nil
    var relativePercentBasis: String? = nil
    var canUnset = false
    var editable = true
    var warning: String? = nil

    var path: [String] {
        if id.hasPrefix("discovered:") {
            return id.dropFirst("discovered:".count).split(separator: "/").map(String.init)
        }
        return id.split(separator: ".").map(String.init)
    }

    func row(_ document: SaveObject, zh: Bool) -> SaveObject {
        let value = path.reduce(document as Any?) { ($0 as? SaveObject)?[$1] }
        let display = saveBool(value).map { $0 ? "true" : "false" } ?? value.map { String(describing: $0) } ?? "∅"
        let raw: SaveObject = ["id": id, "domain": domain, "name": zh ? chinese : english, "englishName": english,
                "ownerId": owner, "owner": zh ? ownerChinese : ownerEnglish,
                "groupId": group, "group": zh ? groupChinese : groupEnglish, "valueType": type,
                "value": value ?? NSNull(), "displayValue": display, "editable": editable,
                "operations": editable ? (canUnset ? ["set", "unset"] : ["set"]) : [],
                "choices": choices.map { ["value": $0[0], "name": zh ? $0[2] : $0[1]] },
                "constraints": range.map { ["min": $0.lowerBound, "max": $0.upperBound] as Any } ?? NSNull(),
                "warning": warning as Any? ?? NSNull(), "hasChildren": false]
        if let relativePercentBasis, let value = value as? NSNumber {
            return relativePercentSaveRow(raw, basis: relativePercentBasis, encoded: value)
        }
        return raw
    }
}

private final class FixtureFaults {
    let base: URL
    var injectLossAfterInstall = false
    var installed = false
    init(_ base: URL) { self.base = base }

    func flag(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: base.appendingPathComponent(name).path)
    }

    func loseDisplacedFile() throws {
        installed = false
        let saves = base.appendingPathComponent("saves")
        let holding = try FileManager.default.contentsOfDirectory(at: saves, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".trainer-hot-save-") }
        precondition(holding.count == 1, "Expected the actual transaction's displaced baseline")
        try FileManager.default.removeItem(at: holding[0])
        throw SaveFailure.restore("Synthetic lost acknowledgement after real install.")
    }
}

private struct SampleJSONCodec: SaveEditorCodec {
    let faults: FixtureFaults
    let defaultTarget = true

    private static let declared: [Field] = [
        Field(id: "player.heroName", domain: "general", english: "Hero Name", chinese: "角色名称",
              owner: "player", ownerEnglish: "Player", ownerChinese: "角色",
              group: "profile", groupEnglish: "Profile", groupChinese: "档案", type: "string"),
        Field(id: "player.hardcore", domain: "general", english: "Hardcore Mode", chinese: "硬核模式",
              owner: "player", ownerEnglish: "Player", ownerChinese: "角色",
              group: "profile", groupEnglish: "Profile", groupChinese: "档案", type: "boolean"),
        Field(id: "player.difficulty", domain: "general", english: "Difficulty", chinese: "难度",
              owner: "rules", ownerEnglish: "Game Rules", ownerChinese: "游戏规则",
              group: "rules", groupEnglish: "Rules", groupChinese: "规则", type: "enum",
              choices: [["normal", "Normal", "普通"], ["hard", "Hard", "困难"]]),
        Field(id: "inventory.gold", domain: "inventory", english: "Gold", chinese: "金币",
              owner: "inventory", ownerEnglish: "Stash", ownerChinese: "仓库",
              group: "currency", groupEnglish: "Currency", groupChinese: "货币", type: "integer", range: 0...999),
        Field(id: "inventory.speed", domain: "inventory", english: "Speed Multiplier", chinese: "速度倍率",
              owner: "inventory", ownerEnglish: "Stash", ownerChinese: "仓库",
              group: "currency", groupEnglish: "Currency", groupChinese: "货币", type: "number", range: 0.5...5, relativePercentBasis: "sampleSpeed"),
        Field(id: "inventory.bonusFlag", domain: "inventory", english: "Bonus Flag", chinese: "额外开关",
              owner: "inventory", ownerEnglish: "Stash", ownerChinese: "仓库",
              group: "currency", groupEnglish: "Currency", groupChinese: "货币", type: "boolean", canUnset: true),
        Field(id: "inventory.bonusPoints", domain: "inventory", english: "Bonus Points", chinese: "额外点数",
              owner: "inventory", ownerEnglish: "Stash", ownerChinese: "仓库",
              group: "currency", groupEnglish: "Currency", groupChinese: "货币", type: "integer", range: 1...500,
              canUnset: true),
        Field(id: "formatVersion", domain: "advanced", english: "Format Version", chinese: "格式版本",
              owner: "meta", ownerEnglish: "Metadata", ownerChinese: "元数据",
              group: "meta", groupEnglish: "Metadata", groupChinese: "元数据", type: "integer", editable: false),
    ]

    func acceptsTarget(_ key: SaveKey) -> Bool { key.relativePath.hasPrefix("Slot") && key.relativePath.hasSuffix(".json") }
    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.filter { acceptsTarget($0.key) }.map { file in
            file.key.identity.merging(["label": file.key.relativePath]) { _, label in label }
        }
    }
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { files.first { $0.key.relativePath == "Slot1.json" }?.key }

    func decode(_ bytes: Data) throws -> SaveObject {
        if faults.installed { try faults.loseDisplacedFile() }
        let document = try BackendFiles.json(bytes)
        guard BackendFiles.integer(document["formatVersion"]) == 1 else { throw SaveFailure.value("Bad format version.") }
        return document
    }
    func encode(_ document: SaveObject) throws -> Data {
        try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    }

    func domains(_ document: SaveObject, language: String) -> [SaveObject] {
        let zh = language == "zh-CN"
        return [["id": "general", "title": zh ? "常规" : "General", "icon": "gearshape"],
                ["id": "inventory", "title": zh ? "物品栏" : "Inventory", "icon": "bag"],
                ["id": "advanced", "title": zh ? "高级" : "Advanced", "icon": "wrench"]]
    }

    private func fields(_ document: SaveObject) -> [Field] {
        var fields = Self.declared
        let known = Set(fields.map(\.id))
        func discover(_ object: SaveObject, path: [String]) {
            for key in object.keys.sorted() {
                let children = path + [key]
                if let nested = object[key] as? SaveObject {
                    discover(nested, path: children)
                } else if !known.contains(children.joined(separator: ".")) {
                    if saveBool(object[key]) != nil { fields.append(discovered(children, type: "boolean")) }
                    else if object[key] is String { fields.append(discovered(children, type: "string")) }
                    else if BackendFiles.integer(object[key]) != nil { fields.append(discovered(children, type: "integer")) }
                }
            }
        }
        discover(document, path: [])
        return fields
    }

    private func discovered(_ path: [String], type: String) -> Field {
        Field(id: "discovered:" + path.joined(separator: "/"), domain: "advanced",
              english: path.last!, chinese: path.last!, owner: "discovered", ownerEnglish: "Discovered", ownerChinese: "已发现",
              group: "discovered", groupEnglish: "Discovered", groupChinese: "已发现", type: type, canUnset: true,
              warning: "Unknown impact. Verify the save after editing.")
    }

    func rows(_ document: SaveObject, language: String) -> [SaveObject] {
        fields(document).map { $0.row(document, zh: language == "zh-CN") }
    }

    func stagedRows(_ document: SaveObject, entryIDs: [String], generation: String, language: String) -> [SaveObject] {
        var result = rows(document, language: language)
        // A removed field is still present in the review with an unset after-state.
        for id in entryIDs where id.hasPrefix("discovered:") && !result.contains(where: { $0["id"] as? String == id }) {
            let path = id.dropFirst("discovered:".count).split(separator: "/").map(String.init)
            result.append(discovered(path, type: "string").row(document, zh: language == "zh-CN"))
        }
        return result
    }

    func edit(_ draft: inout SaveObject, entryID: String, operation: String, value: Any?) throws {
        guard let field = fields(draft).first(where: { $0.id == entryID }), field.editable else {
            throw SaveFailure.value("Invalid sample field.")
        }
        if operation == "unset" {
            guard field.canUnset else { throw SaveFailure.value("This field is required.") }
        } else {
            let accepted: Bool
            switch field.type {
            case "boolean": accepted = saveBool(value) != nil
            case "string": accepted = value is String
            case "enum": accepted = field.choices.contains { $0[0] == value as? String }
            case "integer": accepted = BackendFiles.integer(value).map { field.range?.contains(Double($0)) ?? true } ?? false
            case "number": accepted = (value as? NSNumber).map { saveBool(value) == nil && field.range!.contains($0.doubleValue) } ?? false
            default: accepted = false
            }
            guard operation == "set", accepted else { throw SaveFailure.value("Invalid sample value.") }
        }
        func update(_ dict: inout SaveObject, _ components: ArraySlice<String>) {
            let key = components.first!
            if components.count == 1 { dict[key] = operation == "unset" ? nil : value }
            else {
                var bin = dict[key] as! SaveObject
                update(&bin, components.dropFirst())
                dict[key] = bin
            }
        }
        update(&draft, field.path[...])
    }

    func validate(_ document: SaveObject) throws {
        if BackendFiles.integer((document["inventory"] as? SaveObject)?["gold"]) == 666 {
            throw SaveFailure("invalid_request", "sampleJson.saveEditor.invalidGold", "The fixture disallows this Gold value.")
        }
        if faults.injectLossAfterInstall { faults.installed = true }
    }
}

final class GenericSaveEditorWorker: WorkerAdapter {
    private let faults: FixtureFaults
    private let saves: WorkerSave<SampleJSONCodec>
    private let log: FileHandle

    init(dataDirectory: URL) throws {
        let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let faults = FixtureFaults(base)
        self.faults = faults
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: SampleJSONCodec(faults: faults),
                               running: { faults.flag("target-running") })
        let path = base.appendingPathComponent("commands.jsonl")
        if !FileManager.default.fileExists(atPath: path.path) { try Data().write(to: path) }
        log = try FileHandle(forWritingTo: path)
        try log.seekToEnd()
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        let command = request.command
        var params = request.moduleParameters()
        var recorded: [String: Any] = ["command": command, "params": request.params.mapValues(\.foundation)]
        if faults.flag("advanced-navigation"), command == "save_editor_stage",
           case .object(let pair)? = request.params["value"], case .object(let item)? = pair["value"], item["wide"] != nil {
            // Inspect actual inbound token kinds before the Foundation bridge.
            if case .real(let key)? = pair["key"], case .real(let zero)? = item["zero"], case .unsigned(let wide)? = item["wide"] {
                recorded["appendDefaultKindsExact"] = key == 1.0 && zero.bitPattern == (-0.0 as Double).bitPattern && wide == UInt64.max
            } else { recorded["appendDefaultKindsExact"] = false }
        }
        try log.write(contentsOf: JSONSerialization.data(withJSONObject: recorded) + Data([10]))
        if command == "status" { return WorkerReply(["connected": false]).wireResponse }
        if command.hasPrefix("core.save.") {
            return try saves.service.managementReply(command, fields: request.params)
        }
        if command == "save_editor_open", faults.flag("fail-open") {
            throw WorkerFailure.invalid("Synthetic save_editor_open failure.")
        }
        if command == "save_editor_stage" {
            let deadline = Date().addingTimeInterval(5)
            while faults.flag("hold-stage"), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        }
        // Optional protocol-only fixture: actual flat Save service still owns
        // workspace/baseline/target and disk behavior. Test an opaque route
        // that cannot be represented by a rounded Double or normalized String.
        let navigationTest = faults.flag("advanced-navigation") && command == "save_editor_query"
        let navigation = navigationTest ? params.removeValue(forKey: "navigation") as? [String: Any] : nil
        let token: [String: Any] = ["ordinal": UInt64.max, "path": ["e\u{0301}", "\u{00E9}"], "opaque": ["enabled": true]]
        if navigationTest, let navigation {
            guard (navigation["ordinal"] as? NSNumber)?.uint64Value == UInt64.max,
                  let strings = navigation["path"] as? [String], strings.count == 2,
                  strings[0].utf8.elementsEqual("e\u{0301}".utf8), strings[1].utf8.elementsEqual("\u{00E9}".utf8),
                  (navigation["opaque"] as? [String: Bool])?["enabled"] == true else {
                throw WorkerFailure.invalid("Navigation token changed on its way through Core.")
            }
            if faults.flag("reject-navigation") { throw WorkerFailure.invalid("Synthetic rejected route.") }
            let deadline = Date().addingTimeInterval(5)
            while faults.flag("hold-navigation"), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        }
        let apply = command == "save_editor_apply"
        let continuityTest = faults.flag("draft-continuity")
        let sentDrafts = continuityTest && apply ? params.removeValue(forKey: "draftEntryIds") as? [String] : nil
        if apply, faults.flag("fail-rollback-empty") {
            throw WorkerFailure("rollback_failed", "host.save.error.rollbackFailed", diagnostic: "Synthetic rollback without path.")
        }
        faults.injectLossAfterInstall = apply && faults.flag("fail-rollback")
        defer {
            faults.injectLossAfterInstall = false
            faults.installed = false
        }
        var output = try saves.dispatch(command, params: params)
        // The production structural codec decides which rows are continuous.
        // This fixture selects one prior intent for the model's receipt fence;
        // the actual flat Save service still applies the real disk write.
        if command == "save_editor_stage", faults.flag("old-review") { output["baselineGeneration"] = "earlier" }
        if apply, faults.flag("unverified-receipt") { output["verified"] = false }
        if continuityTest && command == "save_editor_open" { output["retainsDrafts"] = true }
        if continuityTest && apply {
            output["continuousDraftEntryIds"] = (sentDrafts ?? []).filter { $0 == "player.heroName" }
        }
        if navigationTest, var rows = output["rows"] as? [SaveObject] {
            var crumbs: [SaveObject] = [["title": "All"]]
            if navigation != nil {
                crumbs.append(["title": "Nested", "navigation": token])
                if let i = rows.firstIndex(where: { $0["id"] as? String == "player.hardcore" }) {
                    rows[i]["rowAction"] = ["title": "Admit Sample", "operation": "set", "value": true]
                }
            } else if !rows.isEmpty {
                rows[0]["navigation"] = token
                rows[0]["operations"] = ["set", "append"]
                rows[0]["appendDefaults"] = ["key": "", "value": ""]
                if let i = rows.firstIndex(where: { $0["id"] as? String == "player.hardcore" }) {
                    rows[i]["editable"] = false
                    rows[i]["operations"] = [String]()
                    rows[i]["hasDetail"] = true
                }
            }
            output["rows"] = rows
            if !faults.flag("omit-navigation-breadcrumbs") { output["breadcrumbs"] = crumbs }
        }
        if faults.flag("advanced-navigation") && command == "save_editor_detail" && params["entryId"] as? String == "player.hardcore", var row = output["row"] as? SaveObject {
            row["editable"] = false
            row["operations"] = [String]()
            row["hasDetail"] = true
            row["content"] = [["speaker": "Evidence", "text": "Worker-owned condition"]]
            output["row"] = row
        }
        // The fixture-specific localization message binds an argument in the Host.
        func withValidationArgument(_ review: SaveObject) -> SaveObject {
            guard var notice = review["validationError"] as? SaveObject,
                  notice["presentation"] as? String == "sampleJson.saveEditor.invalidGold" else { return review }
            notice["arguments"] = ["666"]
            return review.merging(["validationError": notice]) { _, updated in updated }
        }
        output = withValidationArgument(output)
        if let review = output["review"] as? SaveObject { output["review"] = withValidationArgument(review) }
        if apply, faults.flag("target-running") { output["maintenanceWarning"] = "staging_cleanup_failed" }
        return WorkerReply(output).wireResponse
    }

    func close() {
        saves.editor.close()
        try? log.close()
    }
}
