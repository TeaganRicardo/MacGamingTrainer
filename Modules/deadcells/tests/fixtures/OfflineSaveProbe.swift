import Foundation

private func checkCodec() throws {
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let count = Int(CommandLine.arguments[2])!
    var observations = [String]()
    for i in 0..<count {
        let data = try Data(contentsOf: directory.appendingPathComponent("in-\(i)"))
        do {
            let decoded = try DeadCellsSaveContainer(data)
            let unchanged = try decoded.encoded(replacing: decoded.chunks)
            precondition(unchanged == data)
            let result = try decoded.encoded(replacing: [1: decoded.chunks[1]! + Data([0x0, 0xde, 0xad])])
            try result.write(to: directory.appendingPathComponent("out-\(i)"))
            observations.append("ok")
        } catch let error as DeadCellsSaveError {
            observations.append(error.description)
        }
    }
    let layouts = try DeadCellsHXS.EnumLayouts(data: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
    let changes = try TrainerJSON.object(with: Data(contentsOf: directory.appendingPathComponent("edits"))) as! [[[Any]]]
    var reports = [[String: Any]]()
    for (i, edits) in changes.enumerated() {
        let original = try Data(contentsOf: directory.appendingPathComponent("slot-\(i)"))
        do {
            let slot = try DeadCellsSlot(original, layouts: layouts)
            let candidate = try slot.applying(edits.map { ($0[0] as! String, $0[1] as! NSNumber) })
            let entries: [[Any]] = candidate.entries.map { [$0.id, $0.value, $0.nativeName ?? ""] }
            try candidate.bytes.write(to: directory.appendingPathComponent("edited-\(i)"))
            reports.append(["entries": entries])
        } catch let error as DeadCellsSaveError {
            reports.append(["error": error.description])
        }
    }
    let fieldData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4]))
    let fields = try JSONDecoder().decode(DeadCellsSettings.Fields.self, from: fieldData)
    let requests = try TrainerJSON.object(with: Data(contentsOf: directory.appendingPathComponent("changes"))) as! [[Any]]
    var settings = [[String: Any]]()
    for (i, request) in requests.enumerated() {
        let original = try Data(contentsOf: directory.appendingPathComponent("settings-\(i)"))
        do {
            let family: DeadCellsSettings.Family = request[0] as! Bool ? .options : .custom
            let document = try DeadCellsSettings(original, family: family, fields: fields)
            precondition(document.bytes == original)
            let edits = request[1] as! [[Any]]
            let result = try document.applying(edits.map { ($0[0] as! String, $0[1] as! NSNumber) })
            let entries: [[Any]] = result.entries.map { [$0.id, $0.path, $0.field.kind.rawValue, $0.value] }
            try result.bytes.write(to: directory.appendingPathComponent("result-\(i)"))
            settings.append(["entries": entries])
        } catch let error as DeadCellsSaveError {
            settings.append(["error": error.description])
        }
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: [observations, reports, settings]))
}

private func checkProvider() throws {
    let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    struct Manifest: Decodable { let id, steamAppId: String; let saveManagement: SaveManagement }
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: home.appendingPathComponent("module.json")))
    let service = try CoreSaveService(gameID: manifest.id, spec: manifest.saveManagement, dataDirectory: home,
                                      home: home, provider: DeadCellsSaveProvider(), running: { true })
    let members = try service.resolve().map { $0.key.identity }
    let fixture = home.appendingPathComponent("fixture")
    let spec = SaveManagement(roots: [.init(id: "local", path: fixture.path, include: ["*.dat", "*.json"])],
                              hotBackup: true, restorePolicy: "hotPreferred", stagedRestore: true)
    let store = try CoreSaveService(gameID: manifest.id, spec: spec, dataDirectory: home.appendingPathComponent("swift"),
                                    home: home, provider: DeadCellsSaveProvider(), running: { true })
    let codec = try DeadCellsEditor(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
    // This was previously exercised by the legacy-backed workbench journey.
    // Back up both opaque slots plus native options, then read options offline.
    do {
        let backupHome = home.appendingPathComponent("backup-journey", isDirectory: true)
        let backupStore = try CoreSaveService(gameID: manifest.id, spec: manifest.saveManagement,
                                              dataDirectory: backupHome, home: backupHome,
                                              provider: DeadCellsSaveProvider(), running: { false })
        let created = try backupStore.backup(name: nil)
        let state = try backupStore.listState()
        let snapshots = state["snapshots"] as! [SaveObject]
        precondition(snapshots.count == 1 && snapshots[0]["id"] as? String == created.id)
        precondition(snapshots[0]["valid"] as? Bool == true && snapshots[0]["fileCount"] as? Int == 3)

        let backupEditor = CoreSaveEditor(service: backupStore, codec: codec)
        let opened = try backupEditor.dispatch("save_editor_open", params: [:])
        let source = opened["source"] as! [String:String]
        precondition(source["rootId"] == "local" && source["relativePath"] == "dc_options.json")
        let context = opened.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
        let queried = try backupEditor.dispatch("save_editor_query", params: context.merging(["language": "en"]) { _, new in new })
        let rows = queried["rows"] as! [SaveObject]
        let row = rows.first { $0["id"] as? String == "options.showModsUI" }
        precondition(row?["name"] as? String == "Show the mod selection menu" && row?["value"] as? Bool == false)
    }
    let editor = CoreSaveEditor(service: store, codec: codec)
    func identity(_ name: String) -> [String:String] { ["rootId": "local", "relativePath": name] }
    let slot = identity("user_0.dat"), options = identity("dc_options.json"), custom = identity("customGameData_0.json")
    let second = identity("customGameData_1_customPreset_3.json")
    func run(_ command: String, _ doc: SaveObject = [:], _ arguments: SaveObject = [:]) throws -> SaveObject {
        let base = doc.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
        return try editor.dispatch("save_editor_" + command, params: base.merging(arguments) { _, new in new })
    }
    func expect(_ code: String, _ operation: () throws -> SaveObject) throws {
        do { _ = try operation(); fatalError("Expected \(code)") }
        catch let failure as SaveFailure { precondition(failure.code == code, failure.description) }
    }
    func stage(_ doc: SaveObject, _ id: String, _ value: Any) throws -> SaveObject {
        try run("stage", doc, ["entryId": id, "operation": "set", "value": value])
    }
    func requireSameJSON(_ lhs: Any, _ rhs: Any) throws {
        let left = try JSONSerialization.data(withJSONObject: lhs, options: [.sortedKeys])
        let right = try JSONSerialization.data(withJSONObject: rhs, options: [.sortedKeys])
        precondition(left == right)
    }
    // Stage both endpoints and the middle for all six Assist paths.
    do {
        let path = fixture.appendingPathComponent("dc_options.json")
        let original = try Data(contentsOf: path)
        defer { try! original.write(to: path) }
        let keys = ["trapDamage", "enemyHealth", "enemyDamage"]
        let base = Data(#"{"savedAssistMode":{"trapDamage":0.35,"enemyHealth":0.35,"enemyDamage":0.35,"curseHitOnePercent":true,"revealMap":true},"assistMode":{"trapDamage":0.85,"enemyHealth":0.85,"enemyDamage":0.85},"unknown":35}"#.utf8)
        for (domain, rawDomain, initial) in [("assist", "savedAssistMode", "35%"), ("assistCurrent", "assistMode", "85%")] {
            for field in keys {
                let key = "\(domain).\(field)"
                for (factor, displayed) in [(0.2, "20%"), (0.75, "75%"), (1.0, "100%")] {
                    try base.write(to: path)
                    var doc = try run("open", [:], ["source": options])
                    func query(_ language: String) throws -> SaveObject {
                        let page = try run("query", doc, ["domain": domain, "language": language])
                        return (page["rows"] as! [SaveObject]).first { $0["id"] as? String == key }!
                    }
                    if factor == 0.2 {
                        for language in ["en", "zh-CN"] {
                            let row = try query(language)
                            precondition(row["relativePercentBasis"] as? String == field
                                && row["displayValue"] as? String == initial)
                        }
                        for value in [0.1999, 1.0001] {
                            try expect("invalid_request") { try stage(doc, key, value) }
                        }
                        let empty = try run("review", doc)
                        precondition(empty["count"] as? Int == 0)
                    }

                    let english = try stage(doc, key, factor)
                    let chinese = try run("review", doc, ["language": "zh-CN"])
                    for review in [english, chinese] {
                        let actions = review["actions"] as! [SaveObject]
                        precondition(actions.count == 1)
                        let action = actions[0]
                        precondition(action["id"] as? String == key && action["value"] as? Double == factor
                            && action["before"] as? String == initial && action["after"] as? String == displayed)
                    }
                    let stagedBytes = try Data(contentsOf: path)
                    precondition(stagedBytes == base)

                    let language = factor == 0.75 ? "zh-CN" : "en"
                    let fieldNames = language == "en"
                        ? ["trapDamage": "Trap damage", "enemyHealth": "Enemies’ health", "enemyDamage": "Enemies’ damage"]
                        : ["trapDamage": "陷阱伤害", "enemyHealth": "敌人生命", "enemyDamage": "敌人伤害"]
                    let groupName = domain == "assist"
                        ? (language == "en" ? "Saved Assist Mode" : "已保存的辅助模式")
                        : (language == "en" ? "Current Assist Mode" : "当前辅助模式")
                    let receipt = try run("apply", doc, ["language": language])
                    precondition(receipt["displayChanges"] as? [[String:String]] == [
                        ["id": key, "name": groupName + " · " + fieldNames[field]!, "displayValue": displayed],
                    ], "Missing verified Assist percentage receipt.")
                    precondition(receipt["applied"] as? Bool == true && receipt["verified"] as? Bool == true
                        && receipt["changeCount"] as? Int == 1 && receipt["fileCount"] as? Int == 1)
                    var expected = try BackendFiles.json(base)
                    var section = expected[rawDomain] as! SaveObject
                    section[field] = factor
                    expected[rawDomain] = section
                    try requireSameJSON(BackendFiles.json(Data(contentsOf: path)), expected)
                    let saved = try store.read(SaveKey(rootID: "local", relativePath: "dc_options.json"),
                                               snapshotID: (receipt["previousSnapshotId"] as! String))
                    precondition(saved == base)
                    try expect("stale_baseline") { try stage(doc, key, 0.5) }

                    doc = try run("open", [:], ["source": options])
                    let after = try query("en")
                    precondition(after["value"] as? Double == factor && after["displayValue"] as? String == displayed)
                }
            }
        }

        try base.write(to: path)
        let mixed = try run("open", [:], ["source": options])
        _ = try stage(mixed, "assistCurrent.enemyHealth", 0.75)
        _ = try stage(mixed, "assist.enemyHealth", 0.2)
        _ = try stage(mixed, "assist.revealMap", false)
        let mixedReceipt = try run("apply", mixed)
        precondition(mixedReceipt["changeCount"] as? Int == 3)
        precondition(mixedReceipt["displayChanges"] as? [[String:String]] == [
            ["id": "assistCurrent.enemyHealth", "name": "Current Assist Mode · Enemies’ health", "displayValue": "75%"],
            ["id": "assist.enemyHealth", "name": "Saved Assist Mode · Enemies’ health", "displayValue": "20%"],
        ])

        let precise = Data(#"{"savedAssistMode":{"trapDamage":0.234567890123456700000001,"enemyHealth":0.35,"revealMap":true,"curseHitOnePercent":true,"opaque":33},"assistMode":{"trapDamage":0.85}}"#.utf8)
        try precise.write(to: path)
        let doc = try run("open", [:], ["source": options])
        let before = Set(try store.inventory())
        let page = try run("query", doc, ["domain": "assist"])
        let rows = page["rows"] as! [SaveObject]
        precondition(Set(rows.map { $0["id"] as! String }) == [
            "assist.trapDamage", "assist.enemyHealth", "assist.revealMap",
        ])
        let scalar = rows.first { $0["id"] as? String == "assist.trapDamage" }!
        precondition(scalar["value"] as? Double == 0.2345678901234567
            && scalar["displayValue"] as? String == "23.45678901234567%")
        let flag = rows.first { $0["id"] as? String == "assist.revealMap" }!
        precondition(flag["valueType"] as? String == "boolean" && flag["value"] as? Bool == true
            && flag["displayValue"] as? String == "true" && flag["relativePercentBasis"] == nil)
        try expect("invalid_request") { try stage(doc, "assist.enemyDamage", 0.75) }
        try expect("invalid_request") { try stage(doc, "assist.opaque", 0.75) }
        try expect("invalid_request") { try stage(doc, "assist.curseHitOnePercent", false) }
        try expect("invalid_request") { try stage(doc, "assist.revealMap", 0.75) }
        let noOp = try stage(doc, "assist.trapDamage", 0.2345678901234567)
        precondition(noOp["count"] as? Int == 0)

        _ = try stage(doc, "assist.enemyHealth", 0.75)
        let otherDomain = try run("query", doc, ["domain": "assistCurrent"])
        let current = otherDomain["rows"] as! [SaveObject]
        precondition(current.count == 1 && current[0]["id"] as? String == "assistCurrent.trapDamage"
            && current[0]["displayValue"] as? String == "85%")
        let review = try run("review", doc)
        precondition((review["actions"] as! [SaveObject]).map { $0["id"] as! String } == ["assist.enemyHealth"])
        let withToggle = try stage(doc, "assist.revealMap", false)
        let toggle = (withToggle["actions"] as! [SaveObject]).last!
        precondition(toggle["before"] as? String == "true" && toggle["after"] as? String == "false")
        let unstaged = try run("unstage", doc, ["entryId": "assist.enemyHealth"])
        precondition(unstaged["count"] as? Int == 1)
        let cancelled = try run("cancel", doc)
        precondition(cancelled["count"] as? Int == 0)
        try expect("invalid_request") { try run("apply", doc) }
        let after = try Data(contentsOf: path)
        let snapshots = Set(try store.inventory())
        precondition(after == precise && snapshots == before)
    }

    // Its name mentions a percentage but this supported Custom setting is a Boolean.
    do {
        let path = fixture.appendingPathComponent("customGameData_0.json")
        let original = try Data(contentsOf: path)
        defer { try! original.write(to: path) }
        let bytes = Data(#"{"curseHitOnePercent":true,"startingMoney":1,"trapDamage":0.75}"#.utf8)
        try bytes.write(to: path)
        let doc = try run("open", [:], ["source": custom])
        let page = try run("query", doc, ["domain": "custom"])
        let rows = page["rows"] as! [SaveObject]
        precondition(Set(rows.map { $0["id"] as! String }) == ["custom.curseHitOnePercent", "custom.startingMoney"])
        let flag = rows.first { $0["id"] as? String == "custom.curseHitOnePercent" }!
        precondition(flag["valueType"] as? String == "boolean" && flag["value"] as? Bool == true
            && flag["displayValue"] as? String == "true" && flag["relativePercentBasis"] == nil)
        let count = rows.first { $0["id"] as? String == "custom.startingMoney" }!
        precondition(count["valueType"] as? String == "integer" && count["value"] as? Int == 1
            && count["displayValue"] as? String == "1" && count["relativePercentBasis"] == nil)
        try expect("invalid_request") { try stage(doc, "custom.startingMoney", 1.5) }
        try expect("invalid_request") { try stage(doc, "custom.curseHitOnePercent", 0.75) }
        try expect("invalid_request") { try stage(doc, "custom.trapDamage", 0.75) }
        let review = try stage(doc, "custom.curseHitOnePercent", false)
        let pending = (review["actions"] as! [SaveObject]).first!
        precondition(review["count"] as? Int == 1 && pending["before"] as? String == "true"
            && pending["after"] as? String == "false")
        _ = try run("cancel", doc)
        let unchanged = try Data(contentsOf: path)
        precondition(unchanged == bytes)
    }

    // Both files can expose the same field ID. A closed or stale workspace
    // cannot apply the first file's pending edit to the selected second file.
    do {
        let a = SaveKey(rootID: "local", relativePath: "dc_options.json")
        let b = SaveKey(rootID: "steam", relativePath: "12/\(manifest.steamAppId)/remote/dc_options.json")
        let left = try service.live(a)
        let right = try service.live(b)
        let originalLeft = try left.data()
        let originalRight = try right.data()
        let leftBytes = Data(#"{"savedAssistMode":{"enemyHealth":0.35}}"#.utf8)
        let rightBytes = Data(#"{"savedAssistMode":{"enemyHealth":0.85}}"#.utf8)
        try leftBytes.write(to: left.url)
        try rightBytes.write(to: right.url)
        defer {
            try! originalLeft.write(to: left.url)
            try! originalRight.write(to: right.url)
        }
        let switched = CoreSaveEditor(service: service, codec: codec)
        func open(_ key: SaveKey) throws -> SaveObject {
            try switched.dispatch("save_editor_open", params: ["source": key.identity])
        }
        func context(_ doc: SaveObject) -> SaveObject {
            doc.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
        }
        let old = context(try open(a))
        let staged = try switched.dispatch("save_editor_stage", params: old.merging([
            "entryId": "assist.enemyHealth", "operation": "set", "value": 0.75,
        ]) { _, new in new })
        precondition(staged["count"] as? Int == 1)
        let replacement = context(try open(b))
        let review = try switched.dispatch("save_editor_review", params: replacement)
        precondition(review["count"] as? Int == 0)
        try expect("invalid_request") { try switched.dispatch("save_editor_apply", params: replacement) }
        var stale = replacement
        stale["baselineGeneration"] = old["baselineGeneration"]
        try expect("stale_baseline") { try switched.dispatch("save_editor_apply", params: stale) }
        _ = try switched.dispatch("save_editor_close", params: old)
        try expect("invalid_request") { try switched.dispatch("save_editor_apply", params: old) }
        let unchangedLeft = try left.data()
        let unchangedRight = try right.data()
        let snapshots = try service.inventory()
        precondition(unchangedLeft == leftBytes && unchangedRight == rightBytes && snapshots.isEmpty)
    }
    // A Steam destination can disappear after staging. Its return must not
    // silently authorize a write, even when the path and bytes match again.
    do {
        let presets = CoreSaveEditor(service: service, codec: codec)
        let name = "customGameData_3.json"
        let local = SaveKey(rootID: "local", relativePath: name)
        let source = SaveKey(rootID: "steam", relativePath: "003/\(manifest.steamAppId)/remote/\(name)")
        let target = SaveKey(rootID: "steam", relativePath: "12/\(manifest.steamAppId)/remote/\(name)")
        let originals = [
            local: Data(#"{"startingMoney":42}"#.utf8),
            source: Data(#"{"startingMoney":17,"opaque":18446744073709551617}"#.utf8),
            target: Data(#"{"startingMoney":19}"#.utf8),
        ]
        for (key, bytes) in originals { try bytes.write(to: service.live(key).url) }
        let doc = try presets.dispatch("save_editor_open", params: ["source": source.identity, "target": target.identity])
        let sourceIdentity = source.identity.merging(["kind": "currentFile"]) { _, new in new }
        // SHA-256 of the independently authored source bytes above.
        let sourceSHA = "05cb49d1fb8429e6bfed1a4ead2625a7adb154f933cc1acb0c9f6217ff0a4c72"
        precondition(doc["source"] as? [String:String] == sourceIdentity && doc["sourceSHA256"] as? String == sourceSHA)
        let context = doc.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
        func command(_ action: String, _ params: SaveObject = [:]) throws -> SaveObject {
            try presets.dispatch("save_editor_" + action, params: context.merging(params) { _, new in new })
        }
        let staged = try command("stage", ["entryId": "custom.startingMoney", "operation": "set", "value": 321])
        precondition(staged["count"] as? Int == 1)

        let account = service.roots["steam"]!.appendingPathComponent("12")
        let parked = home.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: account, to: parked)
        try expect("save_target_changed") { try command("apply") }
        precondition(!FileManager.default.fileExists(atPath: account.path))
        try FileManager.default.moveItem(at: parked, to: account)
        try expect("invalid_request") { try command("apply") }
        let snapshots = try service.inventory()
        precondition(snapshots.isEmpty)
        func checkFiles(targetBytes: Data) throws {
            for (key, bytes) in originals {
                let current = try service.live(key).data()
                precondition(current == (key == target ? targetBytes : bytes))
            }
        }
        try checkFiles(targetBytes: originals[target]!)

        let selected = try command("target", ["target": target.identity])
        try requireSameJSON(selected["review"]!, staged)
        let receipt = try command("apply")
        precondition(receipt["displayChanges"] == nil)
        precondition(receipt["verified"] as? Bool == true && receipt["target"] as? [String:String] == target.identity)
        precondition(receipt["hot"] as? Bool == true && receipt["runtimeReloaded"] as? Bool == false)
        precondition(receipt["applied"] as? Bool == true && receipt["fileCount"] as? Int == 1
            && receipt["changeCount"] as? Int == 1)
        precondition(receipt["source"] as? [String:String] == sourceIdentity && receipt["sourceSHA256"] as? String == sourceSHA)
        let checkpoint = receipt["previousSnapshotId"] as! String
        let saved = try service.read(target, snapshotID: checkpoint)
        precondition(saved == originals[target])
        let expected = Data(#"{"startingMoney":321,"opaque":18446744073709551617}"#.utf8)
        // SHA-256 of the expected installed bytes, not a digest taken from the receipt.
        let installedSHA = "515dff271fc9eff95690de93d7ade4b3c7a4e491793cf6bb94cf97b4f9abb787"
        precondition(receipt["installedSHA256"] as? String == installedSHA)
        try checkFiles(targetBytes: expected)
        let reopened = try presets.dispatch("save_editor_open", params: ["source": target.identity])
        precondition(reopened["sourceSHA256"] as? String == installedSHA)
        let archived = try presets.dispatch("save_editor_open", params: ["source": target.identity, "snapshotId": checkpoint])
        precondition(archived["target"] is NSNull && archived["sourceSHA256"] as? String ==
            "1cfbbb82f5a0128e3ca2dfbfb91c6d645f222583e6aecd5b86f78321c297cc6b")
    }
    let inventory = try run("inventory")
    precondition(inventory["defaultSource"] as? [String:String] == slot)
    let slotDoc = try run("open")
    let optionsDoc = try run("open", [:], ["source": options, "target": slot])
    let customDoc = try run("open", [:], ["source": custom, "target": options])
    let previous = try store.backup(name: "Before")
    let archived = try run("open", [:], ["source": options, "snapshotId": previous.id, "target": slot])
    precondition(archived["target"] is NSNull)
    var localized = [SaveObject]()
    for (doc, expected) in [(slotDoc,slot), (optionsDoc,options), (customDoc,custom)] {
        precondition(doc["target"] as? [String:String] == expected)
        let key = SaveKey(rootID: "local", relativePath: expected["relativePath"]!)
        let bound = try codec.selected(for: key, snapshotID: nil)
        let source = try bound.decode(store.read(key, snapshotID: nil))
        for language in ["en","zh-CN"] {
            let page = try run("query", doc, ["language": language, "limit": 200])
            for key in ["workspaceId", "baselineGeneration"] {
                precondition(page[key] as! String == doc[key] as! String)
            }
            localized.append(page)
            let rows = bound.rows(source, language: language)
            let selected = [rows.last!["id"] as! String, "unknown"]
            let staged = bound.stagedRows(source, entryIDs: selected, generation: doc["baselineGeneration"] as! String,
                                          language: language)
            try requireSameJSON(staged, [rows.last!])
        }
        for other in [slot,options,custom] where other != expected {
            try expect("invalid_request") { try run("target", doc, ["target": other]) }
        }
    }
    // A one-row page that starts inside a blueprint must return both of its fields.
    let page = try run("query", slotDoc, ["language": "zh-CN", "query": "fixturesword", "offset": 1, "limit": 1])
    let ids = (page["rows"] as! [SaveObject]).map { $0["id"] as! String }
    precondition(ids == ["progression.blueprint.0.unlocked", "progression.blueprint.0.investedCells"])
    precondition(page["offset"] as! Int == 0 && page["nextOffset"] as! Int == 2 && page["total"] as! Int == 2)
    // Both the translated name and its English alias should find the same checkpoint row.
    for term in ["金币", "GOLD"] {
        let answer = try run("query", slotDoc, ["language": "zh-CN", "query": term, "domain": "checkpoint"])
        let hits = (answer["rows"] as! [SaveObject]).map { $0["id"] as! String }
        precondition(hits == ["checkpoint.money"])
    }
    let other = try run("target", customDoc, ["target": second])
    precondition(other["target"] as? [String:String] == second)
    _ = try stage(customDoc, "custom.startingMoney", 42)
    _ = try stage(slotDoc, "checkpoint.money", 321)
    _ = try stage(optionsDoc, "assist.revealMap", true)
    for doc in [optionsDoc,slotDoc,customDoc] {
        let receipt = try run("apply", doc)
        precondition(receipt["applied"] as? Bool == true && receipt["verified"] as? Bool == true)
        precondition(receipt["previousSnapshotId"] is String)
    }
    let savedOptions = try run("query", archived)
    let archivedRows = savedOptions["rows"] as! [SaveObject]
    precondition(archivedRows.first { $0["id"] as? String == "assist.revealMap" }?["value"] as? Bool == false)
    // Force a failed Assist readback after the same transaction installed the
    // actual candidate bytes. The original is recovered without a second write attempt.
    let captured = try store.resolve().map { ($0, try $0.data()) }
    let (selected, oldOptions) = captured.first { $0.0.key.identity == options }!
    let bound = try codec.selected(for: selected.key, snapshotID: nil)
    var candidate = try bound.decode(oldOptions)
    try bound.edit(&candidate, entryID: "assistCurrent.enemyHealth", operation: "set", value: 0.75)
    let replacement = try bound.encode(candidate)
    let checkpoints = Set(try store.inventory())
    var verificationCount = 0
    try expect("restore_failed") {
        try store.replace([selected.key: replacement], expectedPaths: [selected.key: selected.physicalPath]) {
            verificationCount += 1
            let installed = try selected.data()
            let document = try bound.decode(installed)
            let field = bound.rows(document, language: "en").first { $0["id"] as? String == "assistCurrent.enemyHealth" }
            precondition(installed == replacement && installed != oldOptions && field?["displayValue"] as? String == "75%")
            throw SaveFailure.restore("fixture verification fault")
        }
    }
    let assistRecovery = Set(try store.inventory()).subtracting(checkpoints)
    precondition(verificationCount == 1 && assistRecovery.count == 1)
    let backup = try store.read(selected.key, snapshotID: assistRecovery.first!.lastPathComponent)
    precondition(backup == oldOptions)
    for (file, original) in captured {
        let restored = try file.data()
        precondition(restored == original)
    }
    // Eight documents total across all formats. Pin the first; touch the second;
    // the ninth open must evict the third, leaving the pinned draft intact.
    editor.close()
    var docs = [try run("open", [:], ["source": slot])]
    _ = try stage(docs[0], "checkpoint.money", 111)
    for key in [options,custom,slot,options,custom,options,slot] {
        docs.append(try run("open", [:], ["source": key]))
    }
    _ = try run("query", docs[1])
    _ = try run("open", [:], ["source": custom])
    try expect("invalid_request") { try run("query", docs[2]) }
    _ = try run("query", docs[1])
    let pinned = try run("review", docs[0])
    precondition(pinned["count"] as? Int == 1)
    editor.close()
    try expect("invalid_request") { try run("review", docs[0]) }
    for key in [slot,options,custom,slot,options,custom,options,slot] {
        let doc = try run("open", [:], ["source": key])
        if key == slot { _ = try stage(doc, "checkpoint.money", 101) }
        if key == options { _ = try stage(doc, "assist.revealMap", false) }
        if key == custom { _ = try stage(doc, "custom.startingMoney", 55) }
    }
    try expect("workspace_limit") { try run("open", [:], ["source": custom]) }
    var defaults = [Any]()
    for names in [["user_1.dat","user_2.dat","dc_options.json"], ["user_1.dat","user_2.dat"],
                  ["customGameData_0.json"], ["dc_options.json","user_1.dat"]] {
        let files = names.map { SaveFile(key: SaveKey(rootID: "local", relativePath: $0), url: fixture.appendingPathComponent($0)) }
        defaults.append(codec.defaultSource(files)?.relativePath as Any? ?? NSNull())
    }
    // Keep the retired hot-backup and restore receipt assertions without a game.
    // The store's running closure above is a fixed fixture input.
    let hotSnapshot = try store.backup(name: "While running")
    precondition(hotSnapshot.row["hot"] as? Bool == true)
    let optionKey = SaveKey(rootID: "local", relativePath: "dc_options.json")
    let wanted = try store.read(optionKey, snapshotID: nil)
    let changed = Data(#"{"showModsUI":false,"receiptFixture":true}"#.utf8)
    let targetURL = try store.live(optionKey).url
    try changed.write(to: targetURL)
    let restore = try store.restore(hotSnapshot.id, preserve: true)
    precondition(restore["restored"] as? Bool == true && restore["hot"] as? Bool == true)
    precondition(restore["snapshotId"] as? String == hotSnapshot.id)
    let afterRestore = try store.read(optionKey, snapshotID: nil)
    guard let previousID = restore["previousSnapshotId"] as? String else {
        preconditionFailure("Hot restore did not checkpoint the replaced bytes.")
    }
    let replaced = try store.read(optionKey, snapshotID: previousID)
    precondition(afterRestore == wanted && replaced == changed)
    // Replay the old four-edit binary hot Apply as one transaction, after the
    // other fixture cases so its extra slot does not alter their inventories.
    editor.close()
    let batch = identity("user_1.dat")
    let batchInput = home.appendingPathComponent("batch-original.dat")
    let batchFile = fixture.appendingPathComponent(batch["relativePath"]!)
    try FileManager.default.copyItem(at: batchInput, to: batchFile)
    let batchOriginal = try Data(contentsOf: batchInput)
    let batchDoc = try run("open", [:], ["source": batch])
    precondition((batchDoc["source"] as! [String:String])["relativePath"] == batchFile.lastPathComponent)
    let progression = try run("query", batchDoc, ["domain": "progression", "language": "zh-CN"])
    let progressionRows = progression["rows"] as! [SaveObject]
    let rows = Dictionary(uniqueKeysWithValues: progressionRows.map { ($0["id"] as! String, $0) })
    precondition(rows["progression.rune.LadderKey"]?["name"] as? String == "藤蔓符文")
    precondition(rows["progression.forge.1"]?["owner"] as? String == "+")
    precondition(rows["progression.forge.2"] == nil)
    precondition(rows["progression.forge.3"]?["owner"] as? String == "S")
    precondition(rows["progression.blueprint.0.unlocked"]?["owner"] as? String == "FixtureSword")
    let checkpointRows = try run("query", batchDoc, ["domain": "checkpoint"])["rows"] as! [SaveObject]
    let moneyID = checkpointRows.first { $0["id"] as? String == "checkpoint.money" }!["id"] as! String
    let edits: [(String, Any)] = [(moneyID, 4321), ("progression.rune.LadderKey", true),
                                  ("progression.blueprint.0.investedCells", 17), ("progression.forge.1", 333)]
    for (index, edit) in edits.enumerated() {
        let staged = try stage(batchDoc, edit.0, edit.1)
        precondition(staged["count"] as? Int == index + 1)
    }
    let review = try run("review", batchDoc)
    let beforeApply = try Data(contentsOf: batchFile)
    precondition(beforeApply == batchOriginal && review["count"] as? Int == edits.count)
    let applied = try run("apply", batchDoc)
    precondition(applied["applied"] as? Bool == true && applied["verified"] as? Bool == true)
    precondition(applied["hot"] as? Bool == true && applied["changeCount"] as? Int == edits.count)
    let batchKey = SaveKey(rootID: "local", relativePath: batchFile.lastPathComponent)
    let batchSnapshotID = applied["previousSnapshotId"] as! String
    let recovery = try store.read(batchKey, snapshotID: batchSnapshotID)
    precondition(recovery == batchOriginal)
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: [members, localized, defaults]))
}

@main
struct OfflineSaveProbe {
    static func main() throws {
        // Preserve both fixture drivers' argument lists.
        switch CommandLine.arguments.count {
        case 3:
            try checkProvider()
        case 5:
            try checkCodec()
        default:
            preconditionFailure("Expected offline Save provider or codec arguments")
        }
    }
}
