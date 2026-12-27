import Foundation

func saveReadonlyScope() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer"),
                                codec: HadesSaveResources(catalog: catalog),
                                provider: HadesSaveProvider(), running: { false })
    let opened = try worker.hades("save_editor_open", params: [
        "source": ["rootId": "main", "relativePath": "Profile1.sav"],
    ])
    let generation = opened["baselineGeneration"] as! String
    let workspaceID = opened["workspaceId"] as! String
    let requests = try JSONSerialization.jsonObject(with: Data(contentsOf:
        base.appendingPathComponent("scope-queries.json"))) as! [String: SaveObject]
    var answers = [String: SaveObject]()
    for (label, request) in requests {
        let operation = request["operation"] as! String
        precondition(operation == "query" || operation == "detail")
        var params = request["params"] as! SaveObject
        params["workspaceId"] = workspaceID
        params["baselineGeneration"] = generation
        if params["domain"] as? String == "advanced", let parent = params.removeValue(forKey: "parentId"), !(parent is NSNull) {
            params["navigation"] = parent
        }
        for key in ["navigation", "parentId", "entryId"] {
            if let id = params[key] as? String {
                params[key] = id.replacingOccurrences(of: "$generation", with: generation)
            }
        }
        do {
            answers[label] = ["result": try worker.hades("save_editor_" + operation, params: params)]
        } catch let failure as WorkerFailure {
            answers[label] = ["error": failure.fields]
        }
    }
    try JSONSerialization.data(withJSONObject: [
        "baselineGeneration": generation, "workspaceId": workspaceID,
        "sourceSHA256": opened["sourceSHA256"]!, "domains": opened["domains"]!, "answers": answers,
    ]).write(to: base.appendingPathComponent("scope-replies.json"))
}
