import Foundation

// Independent Swift worker lifetimes edit and restore one disposable HOME.
@MainActor
func exerciseSaves(_ first: Context, _ second: Context, directory: URL) throws {
    typealias Object = [String: Any]
    let slot = directory.appendingPathComponent("ReferenceFixture/Saves/Slot1.json")
    let alternate = directory.appendingPathComponent("ReferenceFixture/Mirror/Slot1.json")
    func send(_ worker: Context, _ command: String, _ params: Object = [:],
              failure: String? = nil) -> Object {
        let index = worker.messages.count
        worker.send("save-\(index)", command, params)
        wait { worker.messages.count == index + 1 }
        let message = worker.messages[index]
        let error = message["error"] as? Object
        precondition(message["ok"] as? Bool == (failure == nil) && error?["code"] as? String == failure,
                     "Unexpected \(command) reply: \(message)")
        return (message["result"] as? Object) ?? error!
    }
    func reference(_ row: Object) -> Object {
        ["workspaceId": row["workspaceId"]!, "baselineGeneration": row["baselineGeneration"]!]
    }
    func edit(_ workspace: Object, _ amount: Int) -> Object {
        workspace.merging(["entryId": "gold", "operation": "set", "value": amount]) { old, _ in old }
    }
    let source = ["rootId": "main", "relativePath": "Slot1.json"]
    let target = ["rootId": "mirror", "relativePath": "Slot1.json"]
    try first.start()
    _ = send(first, "core.save.list")
    _ = send(first, "save_editor_inventory")
    let a = reference(send(first, "save_editor_open", ["source": source, "language": "zh-CN"]))
    let b = reference(send(first, "save_editor_open", ["source": target]))
    precondition(a["workspaceId"] as! String != b["workspaceId"] as! String)
    let page = send(first, "save_editor_query", a.merging(["language": "zh-CN", "domain": "inventory"]) { _, v in v })
    let fieldRows = page["rows"] as! [Object]
    precondition(fieldRows.count == 1 && fieldRows[0]["id"] as? String == "gold" &&
                 fieldRows[0]["name"] as? String == "金币" && fieldRows[0]["value"] as? Int == 12)
    let detailBefore = send(first, "save_editor_detail", b.merging(["entryId": "gold"]) { _, v in v })
    precondition((detailBefore["row"] as? Object)?["value"] as? Int == 12)
    let invalid = send(first, "save_editor_stage", edit(a, -1))
    precondition((invalid["validationError"] as? Object)?["presentation"] as? String == "referenceFixture.saveEditor.negativeGold")
    let denial = send(first, "save_editor_apply", a, failure: "invalid_request")
    precondition(denial["presentation"] as? String == "referenceFixture.saveEditor.negativeGold")
    _ = send(first, "save_editor_stage", edit(a, 46))
    let review = send(first, "save_editor_review", b)
    precondition(review["count"] as? Int == 0)
    _ = send(first, "save_editor_target", a.merging(["target": target]) { _, v in v })
    let original = try Data(contentsOf: slot)
    let external = Data(#"{"formatVersion":1,"gold":314}"#.utf8)
    try external.write(to: alternate, options: .atomic)
    let receipt = send(first, "save_editor_apply", a)
    precondition(receipt["verified"] as? Bool == true && receipt["runtimeReloaded"] as? Bool == false)
    precondition(receipt["baselineGeneration"] as! String != a["baselineGeneration"] as! String)
    let checkpoint = receipt["previousSnapshotId"] as! String
    let live = try Data(contentsOf: slot)
    let edited = try String(contentsOf: alternate, encoding: .utf8)
    let expected = String(decoding: original, as: UTF8.self).replacingOccurrences(of: #""gold" : 12"#, with: #""gold" : 46"#)
    precondition(live == original && edited == expected)
    _ = send(first, "save_editor_stage", edit(a, 9), failure: "stale_baseline")
    _ = send(first, "save_editor_close", a)
    _ = send(first, "save_editor_review", a, failure: "invalid_request")
    first.stop()
    try second.start()
    _ = send(second, "save_editor_apply", b, failure: "invalid_request")
    let reopened = send(second, "save_editor_open", ["snapshotId": checkpoint, "source": target, "target": source])
    let detail = send(second, "save_editor_detail", reference(reopened).merging(["entryId": "gold"]) { _, v in v })
    precondition((detail["row"] as! Object)["value"] as? Int == 314)
    let restored = send(second, "core.save.restore", ["snapshotId": checkpoint])
    let result = restored["operation"] as! Object
    precondition(result["restored"] as? Bool == true && result["fileCount"] as? Int == 2)
    let recovered = try Data(contentsOf: alternate)
    precondition(recovered == external)
    second.stop()
    try first.start()
    let inventory = send(first, "core.save.list")
    let rows = inventory["snapshots"] as! [Object]
    precondition(rows.count == 2 && rows.allSatisfy { $0["valid"] as? Bool == true })
    _ = send(first, "save_editor_query", b, failure: "invalid_request")
    first.stop()
}
