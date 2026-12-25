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
        try dispatch(request).wireResponse
    }

    private func dispatch(_ request: WorkerInvocation) throws -> WorkerReply {
        let command = request.command, params = request.moduleParameters()
        try log.write(contentsOf: JSONSerialization.data(withJSONObject: [
            "command": command, "params": request.params.mapValues(\.foundation)]) + Data([10]))
        if command == "status" { return WorkerReply(["connected": false]) }
        if command == "save_editor_open", faults.flag("fail-open") {
            throw WorkerFailure.invalid("Synthetic save_editor_open failure.")
        }
        if command == "save_editor_stage" {
            let deadline = Date().addingTimeInterval(5)
            while faults.flag("hold-stage"), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        }
        let apply = command == "save_editor_apply"
        if apply, faults.flag("fail-rollback-empty") {
            throw WorkerFailure("rollback_failed", "host.save.error.rollbackFailed", diagnostic: "Synthetic rollback without path.")
        }
        faults.injectLossAfterInstall = apply && faults.flag("fail-rollback")
        defer {
            faults.injectLossAfterInstall = false
            faults.installed = false
        }
        var output = try saves.dispatch(command, params: params)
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
        return WorkerReply(output)
    }

    func close() {
        saves.editor.close()
        try? log.close()
    }
}
