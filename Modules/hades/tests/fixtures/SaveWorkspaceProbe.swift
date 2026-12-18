import Foundation

func saveWorkspace() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer"),
                                codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: { true })
    let sourceKey = SaveKey(rootID: "main", relativePath: "Profile1.sav")
    let targetKey = SaveKey(rootID: "main", relativePath: "Profile2.sav")
    let sourceURL = base.appendingPathComponent("saves/\(sourceKey.relativePath)")
    let targetURL = base.appendingPathComponent("saves/\(targetKey.relativePath)")
    let source = sourceKey.identity, target = targetKey.identity
    let original = try Data(contentsOf: sourceURL)
    let newerTarget = try Data(contentsOf: base.appendingPathComponent("external-target.sav"))
    let newerSource = try Data(contentsOf: base.appendingPathComponent("external-source.sav"))
    let resource = "resource:MetaPoints"

    func request(_ operation: String, _ session: SaveObject, _ params: SaveObject = [:]) throws -> SaveObject {
        var input = params
        input["workspaceId"] = session["workspaceId"]
        input["baselineGeneration"] = session["baselineGeneration"]
        return try worker.hades("save_editor_" + operation, params: input)
    }
    func stage(_ session: SaveObject, _ amount: Double) throws -> SaveObject {
        try request("stage", session, ["entryId": resource, "operation": "set",
                                      "value": HadesLuaValue.number(bits: amount.bitPattern).typed])
    }

    let session = try worker.hades("save_editor_open", params: ["source": source, "target": target])
    let reviewed = try stage(session, 18)
    precondition(reviewed["count"] as? Int == 1)
    let backup = try worker.hades("core.save.backup", params: [:])["operation"] as! SaveObject
    let backupID = backup["id"] as! String
    let backupSession = try worker.hades("save_editor_open", params: ["snapshotId": backupID, "source": source])
    precondition(session["workspaceId"] as? String != backupSession["workspaceId"] as? String)
    precondition(backupSession["source"] as? [String: String] ==
                 ["kind": "managedBackup", "rootId": "main", "relativePath": "Profile1.sav", "snapshotId": backupID])
    let initialBackupValue = try request("detail", backupSession, ["entryId": resource])["row"] as! SaveObject
    precondition(initialBackupValue["displayValue"] as? String == "12")

    try newerTarget.write(to: targetURL)
    do {
        _ = try request("apply", session, ["allowRunning": false])
        preconditionFailure("A cold-only write succeeded while the target was running.")
    } catch let failure as WorkerFailure {
        precondition(failure.code == "save_target_running" && failure.presentation == "host.save.error.targetRunning", "\(failure)")
    }
    let unchangedTarget = try Data(contentsOf: targetURL)
    let pending = try request("review", session)
    precondition(unchangedTarget == newerTarget && pending["count"] as? Int == 1)

    let receipt = try request("apply", session, ["allowRunning": true])
    precondition(receipt["applied"] as? Bool == true && receipt["verified"] as? Bool == true &&
                 receipt["hot"] as? Bool == true && receipt["runtimeReloaded"] as? Bool == false &&
                 receipt["changeCount"] as? Int == 1)
    precondition(receipt["target"] as? [String: String] == target)
    precondition(receipt["source"] as? [String: String] ==
                 ["kind": "currentFile", "rootId": "main", "relativePath": "Profile1.sav"])
    precondition(receipt["sourceSHA256"] as? String == saveHash(original))
    let sourceAfterApply = try Data(contentsOf: sourceURL)
    let installed = try Data(contentsOf: targetURL)
    precondition(sourceAfterApply == original)
    precondition(receipt["installedSHA256"] as? String == saveHash(installed))
    let checkpointID = receipt["previousSnapshotId"] as! String
    let captured = try worker.service.read(targetKey, snapshotID: checkpointID)
    precondition(captured == newerTarget, "Apply did not checkpoint the destination's latest bytes.")
    try installed.write(to: base.appendingPathComponent("first-write.sav"))

    let empty = try request("review", receipt)
    precondition(empty["count"] as? Int == 0)
    do {
        _ = try stage(session, 22)
        preconditionFailure("The old baseline could still stage edits after Apply.")
    } catch let failure as WorkerFailure {
        precondition(failure.code == "stale_baseline" && failure.presentation == "host.saveEditor.staleBaseline")
    }

    // A backup workspace remains independent of the live source and first editor.
    try newerSource.write(to: sourceURL)
    let backupBytes = try worker.service.read(sourceKey, snapshotID: backupID)
    let backupReview = try stage(backupSession, 81)
    precondition(backupBytes == original && backupReview["count"] as? Int == 1)
    let selected = try request("target", backupSession, ["target": target])
    let restored = try request("apply", selected)
    let previousID = restored["previousSnapshotId"] as! String
    let capturedFirst = try worker.service.read(targetKey, snapshotID: previousID)
    let liveSource = try Data(contentsOf: sourceURL)
    precondition(restored["verified"] as? Bool == true && restored["sourceSHA256"] as? String == saveHash(original))
    precondition(restored["source"] as? [String: String] == backupSession["source"] as? [String: String])
    precondition(capturedFirst == installed && liveSource == newerSource)
    let input = SaveKey(rootID: "main", relativePath: "Profile3.sav")
    let output = SaveKey(rootID: "main", relativePath: "Profile4.sav")
    func openAuthority() throws -> SaveObject {
        try worker.hades("save_editor_open", params: ["source": input.identity, "target": output.identity])
    }
    func physical(_ state: SaveObject, _ suffix: String = "") -> String {
        "p:\(state["baselineGeneration"] as! String):0/1/1" + suffix
    }
    func refuse(_ key: String, _ op: String, _ state: SaveObject, _ params: SaveObject = [:],
                line: UInt = #line) throws {
        do {
            _ = try request(op, state, params)
            preconditionFailure("Stale control succeeded at line \(line).")
        } catch let failure as WorkerFailure {
            precondition(failure.presentation == key, "Wrong error at line \(line): \(failure)")
        }
    }
    let authority = try openAuthority(), independent = try openAuthority()
    let oldB = try request("detail", authority, ["entryId": physical(authority, "/3")])["row"] as! SaveObject
    precondition(oldB["baselineGeneration"] as? String == authority["baselineGeneration"] as? String)
    precondition(oldB["displayValue"] as? String == "2")
    let oldEdit: SaveObject = ["entryId": oldB["id"]!, "operation": "set",
                               "value": HadesLuaValue.number(bits: Double(99).bitPattern).typed]
    _ = try request("stage", authority, ["entryId": physical(authority, "/1"), "operation": "unset"])
    let advanced = try request("apply", authority)
    precondition(advanced["baselineGeneration"] as? String != authority["baselineGeneration"] as? String)
    let page = try request("query", advanced, ["domain": "advanced", "parentId": physical(advanced)])
    precondition(page["baselineGeneration"] as? String == advanced["baselineGeneration"] as? String)
    let freshB = try request("detail", advanced, ["entryId": physical(advanced, "/1")])["row"] as! SaveObject
    precondition(freshB["displayValue"] as? String == "2")
    let authorityURL = base.appendingPathComponent("saves/\(output.relativePath)")
    try Data(contentsOf: authorityURL).write(to: base.appendingPathComponent("after-unset.sav"))

    let stale = "host.saveEditor.staleBaseline"
    let invalidOccurrence = "hades.saveEditor.error.invalidTypedValue"
    try refuse(stale, "stage", authority, oldEdit)
    try refuse(stale, "stage", authority, ["entryId": resource, "operation": "set", "value": oldEdit["value"]!])
    try refuse(stale, "target", authority, ["target": input.identity])
    try refuse(stale, "cancel", authority)
    try refuse(stale, "unstage", authority, ["entryId": oldB["id"]!])
    try refuse(stale, "apply", authority)
    try refuse(stale, "stage", ["workspaceId": authority["workspaceId"]!], oldEdit)
    try refuse(invalidOccurrence, "stage", advanced, oldEdit)
    try refuse(invalidOccurrence, "detail", advanced, ["entryId": oldB["id"]!])
    try refuse(invalidOccurrence, "query", advanced, ["domain": "advanced", "parentId": physical(authority)])
    try refuse(invalidOccurrence, "stage", independent, oldEdit)

    let replacement = HadesLuaValue.table(arrayCount: 0, entries: [
        (key: .string(Data("Replacement".utf8)), value: .number(bits: Double(17).bitPattern)),
    ])
    _ = try request("stage", advanced, ["entryId": physical(advanced), "operation": "set", "value": replacement.typed])
    let replaced = try request("apply", advanced)
    precondition(replaced["baselineGeneration"] as? String != advanced["baselineGeneration"] as? String)
    precondition(replaced["target"] as? [String: String] == output.identity)
    precondition(replaced["sourceSHA256"] as? String == authority["sourceSHA256"] as? String)
    try refuse(stale, "stage", advanced, oldEdit.merging(["entryId": freshB["id"]!]) { _, fresh in fresh })
    let independentReview = try request("stage", independent, oldEdit.merging(["entryId": physical(independent, "/3")]) { _, fresh in fresh })
    let finalReview = try request("review", replaced)
    precondition(independentReview["count"] as? Int == 1 && finalReview["count"] as? Int == 0)
    print("hades_swift_save_workspace_preserves_source_draft_and_exact_target_checkpoints_ok")
}
