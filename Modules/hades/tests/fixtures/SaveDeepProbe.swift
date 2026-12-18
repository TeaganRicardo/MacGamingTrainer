import Foundation

func saveDeep() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer"),
                                codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: { false })
    let depths = try JSONDecoder().decode([Int].self,
        from: Data(contentsOf: base.appendingPathComponent("depths.json")))
    for depth in depths {
        let source = "Profile\(depth).sav", destination = "Profile\(depth)_Temp.sav"
        let input = try Data(contentsOf: base.appendingPathComponent("saves/\(source)"))
        let roundTrip = try HadesSaveDocument(decoding: input).encoded()
        precondition(roundTrip == input, "Deep save \(depth) changed without an edit")

        let session = try worker.hades("save_editor_open", params: [
            "source": ["rootId": "main", "relativePath": source],
            "target": ["rootId": "main", "relativePath": destination],
        ])
        let generation = session["baselineGeneration"] as! String
        let identity: SaveObject = ["workspaceId": session["workspaceId"]!, "baselineGeneration": generation]
        let entryID = "p:\(generation):1"
        var detailRequest = identity
        detailRequest["entryId"] = entryID
        let detail = try worker.hades("save_editor_detail", params: detailRequest)
        let typedValue = (detail["row"] as! SaveObject)["typedValue"]!
        try JSONSerialization.data(withJSONObject: typedValue)
            .write(to: base.appendingPathComponent("detail-\(depth).json"))
        let edit = try TrainerJSON.object(with: Data(contentsOf: base.appendingPathComponent("edit-\(depth).json")))
        var stage = identity
        stage["entryId"] = entryID
        stage["operation"] = "set"
        stage["value"] = edit
        let reviewed = try worker.hades("save_editor_stage", params: stage)
        precondition(reviewed["count"] as? Int == 1, "Expected one physical edit at depth \(depth)")
        let receipt = try worker.hades("save_editor_apply", params: identity)
        precondition(receipt["verified"] as? Bool == true && receipt["changeCount"] as? Int == 1,
                     "No verified write at depth \(depth)")
    }
}
