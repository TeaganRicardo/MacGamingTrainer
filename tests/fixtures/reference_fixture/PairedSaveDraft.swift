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
    let editor = CoreSaveEditor(service: service, codec: PairedSaveCodec())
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
    let applied = try editor.dispatch("save_editor_apply", params: identity)
    try SaveTransactionJourney.require(try PairedSaveCodec().decode(file.data())["resource"] == 0, "missing explicit zero")
    change["baselineGeneration"] = applied["baselineGeneration"]
    try SaveTransactionJourney.require(try stageCount() == 0, "repeated explicit zero should be a no-op")
}
