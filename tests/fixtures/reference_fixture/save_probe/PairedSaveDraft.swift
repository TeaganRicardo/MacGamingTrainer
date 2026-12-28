import Foundation

// Capacity and current value must be encoded together. A field can also
// update an older mirror, so comparing file bytes cannot detect a no-op.
private struct PairedSaveCodec: SaveEditorCodec {
    typealias Document = [String: Int]
    func sources(_ files: [SaveFile]) -> [SaveObject] { files.map { $0.key.identity } }
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { files.first?.key }
    func domains(_ document: Document, language: String) -> [SaveObject] { [["id": "player"]] }
    func decode(_ bytes: Data) throws -> Document { try JSONDecoder().decode(Document.self, from: bytes) }
    func encode(_ document: Document) throws -> Data {
        guard document["life"]! <= document["maxLife"]!, document["active"]! <= document["absorbed"]! else {
            throw SaveFailure.value("Invalid paired values.")
        }
        return try JSONSerialization.data(withJSONObject: document, options: .sortedKeys)
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        ["life", "maxLife", "active", "absorbed", "resource", "\u{212A}"].map { id in
            let value = document[id] ?? 0
            var row: SaveObject = ["id": id, "name": id, "displayValue": String(value), "value": value,
                                   "operations": ["set"], "valueType": "integer"]
            if id == "resource" { row["beforePresent"] = document[id] != nil }
            return row
        }
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard let value = BackendFiles.integer(value) else { throw SaveFailure.value("Expected integer.") }
        draft[entryID] = value
        if entryID == "life" { draft["mirror"] = value }
    }
}

func exercisePairedDraft(_ service: CoreSaveService, home: URL) throws {
    // Canonically equal owner spellings are different physical owners. Each
    // owner still receives its complete page, in first-seen order.
    let physicalRows: [SaveObject] = [
        ["id": "first", "ownerId": "\u{00E9}"],
        ["id": "second", "ownerId": "e\u{0301}"],
        ["id": "third", "ownerId": "\u{00E9}"],
    ]
    let first = try SaveEditorQuery(["offset": 0, "limit": 1], domains: []).page(physicalRows)
    let second = try SaveEditorQuery(["offset": first["nextOffset"]!, "limit": 1], domains: []).page(physicalRows)
    try SaveTransactionJourney.require((first["rows"] as! [SaveObject]).map { $0["id"] as! String } == ["first", "third"] &&
        first["limit"] as? Int == 2 && first["total"] as? Int == 3 && second["offset"] as? Int == 2 &&
        (second["rows"] as! [SaveObject]).map { $0["id"] as! String } == ["second"], "canonical owners merged or split a page")
    let editor = CoreSaveEditor(service: service, codec: PairedSaveCodec())
    // A versioned caller must not accidentally open the codec's default
    // by supplying an explicit null source. Direct unversioned probes remain supported.
    do {
        _ = try editor.dispatch("save_editor_open", params: ["contract": TrainerSaveEditorContract.version, "source": NSNull()])
        try SaveTransactionJourney.require(false, "ambiguous versioned source opened a default")
    } catch let refusal as SaveFailure {
        try SaveTransactionJourney.require(refusal.code == "invalid_request", "wrong ambiguous source refusal")
    }
    let versioned = try editor.dispatch("save_editor_open", params: ["contract": TrainerSaveEditorContract.version])
    let handle = ["workspaceId": versioned["workspaceId"]!]
    let inventory = try editor.dispatch("save_editor_inventory", params: handle)
    try SaveTransactionJourney.require(inventory["sources"] != nil, "inventory acquired a workspace write precondition")
    _ = try editor.dispatch("save_editor_close", params: handle)
    let doc = try editor.dispatch("save_editor_open", params: [:])
    let identity = doc.filter { ["workspaceId", "baselineGeneration"].contains($0.key) }
    let file = try service.resolve().first!
    let original = try file.data()
    let plan = try TrainerJSON.object(with: Data(contentsOf: home.appendingPathComponent("plan.json"))) as! [SaveObject]
    var answers = [[String]]()
    for var request in plan {
        let command = request.removeValue(forKey: "command") as! String
        do {
            let result = try editor.dispatch("save_editor_" + command, params: identity.merging(request) { _, new in new })
            let actions = result["actions"] as! [SaveObject]
            answers.append(actions.map { ($0["id"] as! String) + "=" + ($0["after"] as! String) })
        } catch is SaveFailure {
            answers.append(["failure"])
        }
    }
    try JSONEncoder().encode(answers).write(to: home.appendingPathComponent("answers.json"))

    // Missing and explicit zero display identically. Only the latter persists a key.
    try SaveTransactionJourney.require(try file.data() == original, "draft/review altered disk before Apply")
    let target = identity.merging(["target": file.key.identity]) { _, new in new }
    _ = try editor.dispatch("save_editor_target", params: target)
    var change = identity.merging(["entryId": "resource", "operation": "set", "value": 0]) { _, new in new }
    func stageCount() throws -> Int {
        try editor.dispatch("save_editor_stage", params: change)["count"] as! Int
    }
    try SaveTransactionJourney.require(try stageCount() == 1, "missing resource treated as an explicit zero")
    let undo = try editor.dispatch("save_editor_unstage", params: change)
    try SaveTransactionJourney.require(undo["count"] as? Int == 0 && file.data() == original, "unstage touched disk")
    // The Kelvin sign and ASCII K compare equal in Swift, but only one is a row ID.
    change["entryId"] = "\u{212A}"
    change["value"] = 7
    try SaveTransactionJourney.require(try stageCount() == 1, "failed to stage physical ID")
    change["entryId"] = "K"
    let untouched = try editor.dispatch("save_editor_unstage", params: change)
    try SaveTransactionJourney.require(untouched["count"] as? Int == 1, "unstage matched a different UTF-8 ID")
    change["entryId"] = "resource"
    change["value"] = 0
    _ = try stageCount()
    // A codec with no position-sensitive records retains the established
    // pinned-source behavior, even with a stopped-only restore policy.
    let updatedTarget = original + Data("\n".utf8)
    try updatedTarget.write(to: file.url)
    let applied = try editor.dispatch("save_editor_apply", params: identity)
    let backup = try service.snapshot(applied["previousSnapshotId"] as! String)
    try SaveTransactionJourney.require(try backup.files.first?.data() == updatedTarget &&
        backup.manifest["origin"] as? String == "automaticPreEdit", "Apply did not capture the current destination")
    try SaveTransactionJourney.require(try PairedSaveCodec().decode(file.data())["resource"] == 0, "missing explicit zero")
    change["baselineGeneration"] = applied["baselineGeneration"]
    try SaveTransactionJourney.require(try stageCount() == 0, "repeated explicit zero should be a no-op")
}
