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
        ["life", "maxLife", "active", "absorbed"].map { id in
            let value = document[id]!
            return ["id": id, "name": id, "displayValue": String(value), "value": value,
                    "operations": ["set"], "valueType": "integer"]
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
}
