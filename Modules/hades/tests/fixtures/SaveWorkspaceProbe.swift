import Foundation

func saveWorkspace() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let saves = base.appendingPathComponent("saves")
    var hot = true, launchAfterStaging = false
    func hasStagedReplacement() throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: saves.path).contains { $0.hasPrefix(".trainer-hot-save-") }
    }
    let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer"),
                                codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: {
        if launchAfterStaging, try hasStagedReplacement() { hot = true }
        return hot
    })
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
    func stage(_ session: SaveObject, _ amount: Double, entry: String = "resource:MetaPoints") throws -> SaveObject {
        try request("stage", session, ["entryId": entry, "operation": "set",
                                      "value": amount])
    }

    // Exercise the versioned pack contract against the real WorkerSave workspace, not a synthetic row.
    do {
        do {
            _ = try worker.hades("save_editor_open", params: ["source": source, "target": target,
                "contract": TrainerSaveEditorContract.version + 1])
            preconditionFailure("An unsupported Save Editor contract opened a workspace")
        } catch let failure as WorkerFailure {
            precondition(failure.code == "save_editor_contract_unsupported" && failure.presentation == "host.saveEditor.unsupportedContract")
        }
        let opened = try worker.hades("save_editor_open", params: ["source": source, "target": target,
            "language": "en", "contract": TrainerSaveEditorContract.version])
        let domains = opened["domains"] as! [SaveObject]
        precondition(domains.contains { $0["id"] as? String == "resources" && $0["title"] as? String == "Permanent Resources" })
        func pack(_ command: String, _ extra: SaveObject = [:]) throws -> SaveObject {
            var args = extra
            args["workspaceId"] = opened["workspaceId"]
            args["baselineGeneration"] = opened["baselineGeneration"]
            args["language"] = "en"
            return try worker.hades("save_editor_" + command, params: args)
        }
        let page = try pack("query", ["domain": "resources", "offset": 0, "limit": 100])
        let first = (page["rows"] as! [SaveObject]).first { $0["id"] as? String == resource }!
        precondition(first["domain"] as? String == "resources" && first["value"] is NSNumber && first["choices"] is [SaveObject])
        let root = try pack("query", ["domain": "advanced", "limit": 25])
        let table = (root["rows"] as! [SaveObject]).first { $0["navigation"] is String }!
        let defaults = ["key": "", "value": ""]
        precondition(table["appendDefaults"] as? [String: String] == defaults && first["appendDefaults"] == nil)
        let tableDetail = try pack("detail", ["entryId": table["id"]!])["row"] as! SaveObject
        precondition(tableDetail["appendDefaults"] as? [String: String] == defaults)
        let navigation = table["navigation"] as! String
        let nested = try pack("query", ["domain": "advanced", "navigation": navigation])
        let crumbs = nested["breadcrumbs"] as! [[String: String]]
        precondition(crumbs.first?["navigation"] == nil && crumbs.last?["navigation"] == navigation)
        precondition(nested["navigation"] as? String == navigation && (nested["rows"] as! [SaveObject]).count > 0)
        let independent = try worker.hades("save_editor_open", params: ["source": source, "target": target])
        let other = ["workspaceId": independent["workspaceId"]!, "baselineGeneration": independent["baselineGeneration"]!]
        do {
            _ = try worker.hades("save_editor_query", params: other.merging(["domain": "advanced", "navigation": navigation]) { _, v in v })
            preconditionFailure("Physical navigation escaped the workspace that produced it")
        } catch let error as WorkerFailure { precondition(error.presentation == "hades.saveEditor.error.invalidTypedValue") }
        _ = try worker.hades("save_editor_close", params: other)
        let rawBytes = HadesLuaValue.string(Data([0x80, 0xff]))
        let appended = try pack("stage", ["entryId": navigation, "operation": "append",
            "value": ["key": 98765, "value": rawBytes.typed] as SaveObject])
        let appendedAction = (appended["actions"] as! [SaveObject]).first { $0["id"] as? String == navigation }!
        let pair = appendedAction["value"] as! SaveObject
        let sameBytes = try HadesLuaValue.tree(HadesSavePack.toLua(pair["value"]!))
        precondition((pair["key"] as? NSNumber)?.intValue == 98765 && sameBytes.same(rawBytes))
        _ = try pack("cancel")
        let reviewed = try pack("stage", ["entryId": resource, "operation": "set", "value": 123])
        let staged = (reviewed["actions"] as! [SaveObject]).first { $0["id"] as? String == resource }!
        precondition((staged["value"] as? NSNumber)?.doubleValue == 123)
        _ = try pack("cancel")
        _ = try pack("close")
        for opaque in [HadesLuaValue.number(bits: (-0.0).bitPattern), .number(bits: 0x7ff8000000000042),
                       .string(Data([0x80, 0xFF])), .table(arrayCount: 0, entries: [
                        (key: .number(bits: 12.0.bitPattern), value: .string(Data("12".utf8)))])] {
            let encoded = try HadesSavePack.toLua(HadesSavePack.toEditor(opaque.typed))
            let decoded = try HadesLuaValue.tree(encoded)
            precondition(decoded.same(opaque))
        }
        // Verify the complete pack wire on a separate disposable destination.
        let copy = SaveKey(rootID: "main", relativePath: "Profile90.sav")
        let copyURL = saves.appendingPathComponent(copy.relativePath)
        try original.write(to: copyURL, options: .withoutOverwriting)
        let separate = try WorkerSave(dataDirectory: base.appendingPathComponent("trainer-declared"),
                                      codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: { false })
        let writable = try separate.hades("save_editor_open", params: ["source": source, "target": copy.identity])
        let owner = ["workspaceId": writable["workspaceId"]!, "baselineGeneration": writable["baselineGeneration"]!]
        _ = try separate.hades("save_editor_stage", params: owner.merging(["entryId": resource, "operation": "set", "value": 123]) { _, v in v })
        let installed = try separate.hades("save_editor_apply", params: owner)
        let bytes = try Data(contentsOf: copyURL)
        precondition(installed["verified"] as? Bool == true && installed["installedSHA256"] as? String == saveHash(bytes))
        let reopened = try separate.hades("save_editor_open", params: ["source": copy.identity, "target": copy.identity])
        let detail = try separate.hades("save_editor_detail", params: ["workspaceId": reopened["workspaceId"]!,
            "baselineGeneration": reopened["baselineGeneration"]!, "entryId": resource])
        precondition(((detail["row"] as! SaveObject)["value"] as? NSNumber)?.intValue == 123)
        try FileManager.default.removeItem(at: copyURL)
        let unchanged = try Data(contentsOf: sourceURL)
        precondition(unchanged == original && bytes != original)
    }

    let session = try worker.hades("save_editor_open", params: ["source": source, "target": target])
    let reviewed = try stage(session, 18)
    precondition(reviewed["count"] as? Int == 1)
    let backup = try worker.service.manage(.backup(name: nil)).operation!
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

    // Keep the first edit in the workspace even if both live files changed.
    try newerSource.write(to: sourceURL)
    let foreign = try Data(contentsOf: base.appendingPathComponent("external-target-second.sav"))
    try foreign.write(to: targetURL)
    _ = try stage(receipt, 7, entry: "resource:GiftPoints")
    let invalidFlags: [Any] = [NSNull(), 1, "true", [Int](), [String: String]()]
    for invalid in invalidFlags {
        do {
            _ = try request("apply", receipt, ["allowRunning": invalid])
            preconditionFailure("A non-boolean allowRunning was accepted.")
        } catch let failure as WorkerFailure {
            precondition(failure.code == "invalid_request" && failure.diagnostic == "Invalid allowRunning.", "\(failure)")
        }
    }
    let retained = try request("review", receipt)
    let beforeSecond = try Data(contentsOf: targetURL)
    precondition(retained["count"] as? Int == 1 && beforeSecond == foreign)
    let second = try request("apply", receipt)
    let secondBytes = try Data(contentsOf: targetURL)
    let secondID = second["previousSnapshotId"] as! String
    let secondCheckpoint = try worker.service.read(targetKey, snapshotID: secondID)
    precondition(second["verified"] as? Bool == true && second["hot"] as? Bool == true)
    precondition(second["sourceSHA256"] as? String == saveHash(original) && secondCheckpoint == foreign)
    try secondBytes.write(to: base.appendingPathComponent("second-write.sav"))

    hot = false
    _ = try stage(second, 19)
    let cold = try request("apply", second)
    let coldBytes = try Data(contentsOf: targetURL)
    precondition(cold["verified"] as? Bool == true && cold["hot"] as? Bool == false)
    try coldBytes.write(to: base.appendingPathComponent("cold-write.sav"))

    _ = try stage(cold, 32)
    launchAfterStaging = true
    do {
        _ = try request("apply", cold)
        preconditionFailure("A cold Apply published after a simulated late launch.")
    } catch let failure as WorkerFailure {
        precondition(failure.code == "save_target_running" && hot, "\(failure)")
    }
    launchAfterStaging = false
    let untouched = try Data(contentsOf: targetURL)
    let pendingAfterLaunch = try request("review", cold)
    let stageRemains = try hasStagedReplacement()
    precondition(untouched == coldBytes && !stageRemains)
    precondition(pendingAfterLaunch["count"] as? Int == 1 &&
                 pendingAfterLaunch["baselineGeneration"] as? String == cold["baselineGeneration"] as? String)
    let retry = try request("apply", cold)
    let retryBytes = try Data(contentsOf: targetURL)
    precondition(retry["verified"] as? Bool == true && retry["hot"] as? Bool == true &&
                 retry["runtimeReloaded"] as? Bool == false && retry["sourceSHA256"] as? String == saveHash(original))
    try retryBytes.write(to: base.appendingPathComponent("hot-retry.sav"))

    // A backup workspace remains independent of the live source and first editor.
    let backupBytes = try worker.service.read(sourceKey, snapshotID: backupID)
    let backupReview = try stage(backupSession, 81)
    precondition(backupBytes == original && backupReview["count"] as? Int == 1)
    let selected = try request("target", backupSession, ["target": target])
    let restored = try request("apply", selected)
    let previousID = restored["previousSnapshotId"] as! String
    let capturedRetry = try worker.service.read(targetKey, snapshotID: previousID)
    let liveSource = try Data(contentsOf: sourceURL)
    precondition(restored["verified"] as? Bool == true && restored["sourceSHA256"] as? String == saveHash(original))
    precondition(restored["source"] as? [String: String] == backupSession["source"] as? [String: String])
    precondition(capturedRetry == retryBytes && liveSource == newerSource)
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
                               "value": 99]
    _ = try request("stage", authority, ["entryId": physical(authority, "/1"), "operation": "unset"])
    let advanced = try request("apply", authority)
    precondition(advanced["baselineGeneration"] as? String != authority["baselineGeneration"] as? String)
    let page = try request("query", advanced, ["domain": "advanced", "navigation": physical(advanced)])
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
    try refuse(invalidOccurrence, "query", advanced, ["domain": "advanced", "navigation": physical(authority)])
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

func saveWorkspaceConflicts() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("conflict-trainer"),
                                codec: HadesSaveResources(catalog: catalog), provider: HadesSaveProvider(), running: { false })
    let source = SaveKey(rootID: "main", relativePath: "Profile5.sav")
    let target = SaveKey(rootID: "main", relativePath: "Profile6.sav")
    let sourceURL = base.appendingPathComponent("saves/Profile5.sav")
    let targetURL = base.appendingPathComponent("saves/Profile6.sav")
    let original = try Data(contentsOf: sourceURL)
    let destination = try Data(contentsOf: targetURL)

    func open(_ key: SaveKey = source) throws -> SaveObject {
        try worker.hades("save_editor_open", params: ["source": key.identity, "target": target.identity])
    }
    func request(_ operation: String, _ session: SaveObject, _ fields: SaveObject = [:]) throws -> SaveObject {
        var input = fields
        input["workspaceId"] = session["workspaceId"]
        input["baselineGeneration"] = session["baselineGeneration"]
        return try worker.hades("save_editor_" + operation, params: input)
    }
    func physical(_ session: SaveObject, _ path: String) -> String {
        "p:\(session["baselineGeneration"] as! String):" + path
    }
    func edit(_ entry: String, _ operation: String, _ value: HadesLuaValue? = nil) -> SaveObject {
        var fields: SaveObject = ["entryId": entry, "operation": operation]
        fields["value"] = value.map { HadesSavePack.toEditor($0.typed) }
        return fields
    }
    func assertOverlap(_ session: SaveObject, _ left: SaveObject, _ right: SaveObject) throws {
        _ = try request("stage", session, left)
        let before = try request("review", session)
        precondition(before["count"] as? Int == 1)
        do {
            _ = try request("stage", session, right)
            preconditionFailure("An ancestor key and its descendant entered the same basket.")
        } catch let failure as WorkerFailure {
            precondition(failure.presentation == "hades.saveEditor.error.overlappingActions", "\(failure)")
        }
        let after = try request("review", session)
        let beforeBytes = try JSONSerialization.data(withJSONObject: before, options: .sortedKeys)
        let afterBytes = try JSONSerialization.data(withJSONObject: after, options: .sortedKeys)
        precondition(beforeBytes == afterBytes, "Rejected overlap changed the retained draft.")
        _ = try request("close", session)
    }

    let marker = HadesLuaValue.string(Data("retained-child-edit".utf8))
    let name = HadesLuaValue.string(Data("RenamedOwner".utf8))
    for operation in ["unset", "set"] {
        for parentFirst in [false, true] {
            let session = try open()
            let ownerKey = edit(physical(session, "0/1/2"), operation, operation == "set" ? name : nil)
            let child = edit(physical(session, "0/1/3/1"), "set", marker)
            try assertOverlap(session, parentFirst ? ownerKey : child, parentFirst ? child : ownerKey)
        }
    }
    for owner in ["0/0", "0/1/0"] {
        for parentFirst in [false, true] {
            let session = try open()
            let ownerKey = edit(physical(session, owner), "unset")
            let balance = edit("resource:MetaPoints", "set", .number(bits: Double(20).bitPattern))
            try assertOverlap(session, parentFirst ? ownerKey : balance, parentFirst ? balance : ownerKey)
        }
    }

    let unchangedSource = try Data(contentsOf: sourceURL)
    let unchangedTarget = try Data(contentsOf: targetURL)
    precondition(unchangedSource == original && unchangedTarget == destination)

    // Neither edit addresses the containing entry. The table key and table
    // value can therefore also be changed together with a sibling.
    let independent = try open(SaveKey(rootID: "main", relativePath: "Profile7.sav"))
    for (path, value) in [("0/1/1/0/1", 11.0), ("0/1/1/1/1", 22.0), ("0/1/1/3", 33.0)] {
        _ = try request("stage", independent, edit(physical(independent, path), "set", .number(bits: value.bitPattern)))
    }
    let staged = try request("review", independent)
    precondition(staged["count"] as? Int == 3)
    let receipt = try request("apply", independent)
    precondition(receipt["applied"] as? Bool == true && receipt["verified"] as? Bool == true &&
                 receipt["changeCount"] as? Int == 3)
    try Data(contentsOf: targetURL).write(to: base.appendingPathComponent("physical-edits.sav"))
    print("hades_swift_save_workspace_physical_key_and_value_overlap_ok")

    let header = "h:completed_runs"
    let completed = "CompletedRunsCache"
    let counter = HadesLuaValue.number(bits: Double(77).bitPattern)
    func assertHeaderEffect(_ reviewed: SaveObject, entry: String, after: String?) {
        let actions = reviewed["actions"] as! [SaveObject]
        let selected = actions.first { $0["id"] as? String == entry }!
        let effects = selected["effects"] as! [SaveObject]
        if let after {
            precondition(effects.count == 1 && effects[0]["id"] as? String == header &&
                         effects[0]["before"] as? String == "2" && effects[0]["after"] as? String == after)
        } else {
            precondition(effects.isEmpty)
        }
    }
    func assertHeaderRefusal(_ session: SaveObject, _ edit: SaveObject) throws {
        func reviewBytes() throws -> Data {
            try JSONSerialization.data(withJSONObject: request("review", session), options: .sortedKeys)
        }
        let before = try reviewBytes()
        do {
            _ = try request("stage", session, edit)
            preconditionFailure("A contradictory header and Lua value entered the same basket.")
        } catch let failure as WorkerFailure {
            precondition(failure.presentation == "hades.saveEditor.error.headerConflict", "\(failure)")
        }
        let after = try reviewBytes()
        precondition(before == after, "A header conflict replaced the retained draft.")
    }
    func applyAndCapture(_ name: String, _ session: SaveObject) throws {
        let applied = try request("apply", session)
        precondition(applied["verified"] as? Bool == true)
        try Data(contentsOf: targetURL).write(to: base.appendingPathComponent("header-\(name).sav"))
        _ = try request("close", session)
    }

    for (slot, name, after) in [(8, "non-effective", nil), (9, "effective", "77"), (10, "remove-effective", "1")]
        as [(Int, String, String?)] {
        let input = SaveKey(rootID: "main", relativePath: "Profile\(slot).sav")
        let session = try open(input)
        let page = try request("query", session, ["domain": "advanced", "navigation": physical(session, "0/1"), "query": completed])
        let rows = page["rows"] as! [SaveObject]
        func occurrence(_ digits: String) -> String {
            rows.first { $0["valueType"] as? String == "number" && $0["displayValue"] as? String == digits }!["id"] as! String
        }
        let id = occurrence(slot == 8 ? "1" : "2")
        let reviewed = try request("stage", session, slot == 10 ? edit(id, "unset") : edit(id, "set", counter))
        precondition(reviewed["count"] as? Int == 1)
        assertHeaderEffect(reviewed, entry: id, after: after)
        if slot == 9 {
            let other = try open(input)
            let contradictory = edit(header, "set", .number(bits: Double(99).bitPattern))
            _ = try request("stage", other, contradictory)
            try assertHeaderRefusal(session, contradictory)
            try assertHeaderRefusal(other, edit(physical(other, "0/1/3"), "set", counter))
            let matching = try request("stage", session, edit(header, "set", counter))
            precondition(matching["count"] as? Int == 2)
            _ = try request("close", other)
        }
        try applyAndCapture(name, session)
    }

    let rename = try open(SaveKey(rootID: "main", relativePath: "Profile11.sav"))
    let discard = physical(rename, "0/1/1"), imported = physical(rename, "0/1/2")
    _ = try request("stage", rename, edit(discard, "unset"))
    let renamed = try request("stage", rename, edit(imported, "set", .string(Data(completed.utf8))))
    assertHeaderEffect(renamed, entry: discard, after: nil)
    assertHeaderEffect(renamed, entry: imported, after: "55")
    try applyAndCapture("rename", rename)
    print("hades_swift_save_workspace_effective_header_projection_ok")
}

private struct HadesSaveCaptureObserver: SaveProvider {
    let beforeInstall: ([SaveFile]) throws -> Void

    func restoreBusy(files: [SaveFile]) throws -> Bool {
        try beforeInstall(files)
        return false
    }
}

func saveWorkspaceCaptureRace() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let folder = base.appendingPathComponent("saves")
    let source = SaveKey(rootID: "main", relativePath: "Profile12.sav")
    let target = SaveKey(rootID: "main", relativePath: "Profile13.sav")
    let sourceURL = folder.appendingPathComponent(source.relativePath)
    let targetURL = folder.appendingPathComponent(target.relativePath)
    let companionKey = SaveKey(rootID: "main", relativePath: "Profile13.sjson")
    let companion = folder.appendingPathComponent(companionKey.relativePath)
    let initialSettings = try Data(contentsOf: companion)
    let original = try Data(contentsOf: sourceURL)
    let previous = try Data(contentsOf: targetURL)
    let foreign = try Data(contentsOf: base.appendingPathComponent("external-target-second.sav"))
    let settings = Data("external companion edit".utf8)
    let storage = base.appendingPathComponent("capture-race-trainer")
    let snapshots = storage.appendingPathComponent("saves/snapshots")
    var raced = false
    let provider = HadesSaveCaptureObserver { files in
        // Ignore the admission probe. Only act once the captured checkpoint
        // is published and the replacement has not been staged or installed.
        guard !raced, FileManager.default.fileExists(atPath: snapshots.path) else { return }
        let entries = try FileManager.default.contentsOfDirectory(atPath: snapshots.path)
        guard entries.contains(where: { $0.hasPrefix("snap-") }) else { return }
        let live = try Data(contentsOf: targetURL)
        precondition(files.contains { $0.key == target } && live == previous)
        try foreign.write(to: targetURL, options: .atomic)
        try settings.write(to: companion)
        raced = true
    }
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let worker = try WorkerSave(dataDirectory: storage,
                                codec: HadesSaveResources(catalog: catalog), provider: provider, running: { false })
    let opened = try worker.hades("save_editor_open", params: ["source": source.identity, "target": target.identity])
    let owner: SaveObject = ["workspaceId": opened["workspaceId"]!, "baselineGeneration": opened["baselineGeneration"]!]
    let edit: SaveObject = ["entryId": "resource:MetaPoints", "operation": "set",
                            "value": 55]
    let draft = try worker.hades("save_editor_stage", params: owner.merging(edit) { _, edit in edit })
    do {
        _ = try worker.hades("save_editor_apply", params: owner)
        preconditionFailure("An Apply overwrote the selected file after its capture changed.")
    } catch let failure as WorkerFailure {
        precondition(raced && failure.code == "save_busy", "\(failure)")
    }
    let preserved = try Data(contentsOf: targetURL)
    let untouchedSettings = try Data(contentsOf: companion)
    let review = try worker.hades("save_editor_review", params: owner)
    let expectedReview = try JSONSerialization.data(withJSONObject: draft, options: .sortedKeys)
    let actualReview = try JSONSerialization.data(withJSONObject: review, options: .sortedKeys)
    let state = try worker.service.manage(.list).observation!
    let checkpoints = state.snapshots
    precondition(preserved == foreign && untouchedSettings == settings && actualReview == expectedReview)
    precondition(state.recoveryPaths.isEmpty && checkpoints.count == 1)
    let firstID = checkpoints[0]["id"] as! String
    let captured = try worker.service.read(target, snapshotID: firstID)
    let capturedSettings = try worker.service.read(companionKey, snapshotID: firstID)
    precondition(captured == previous && capturedSettings == initialSettings)

    let retry = try worker.hades("save_editor_apply", params: owner)
    let retryID = retry["previousSnapshotId"] as! String
    let displaced = try worker.service.read(target, snapshotID: retryID)
    let finalSource = try Data(contentsOf: sourceURL)
    let finalSettings = try Data(contentsOf: companion)
    precondition(retry["verified"] as? Bool == true && retryID != firstID && displaced == foreign)
    precondition(finalSource == original && finalSettings == settings)
    print("hades_swift_save_workspace_preserves_selected_target_changed_after_capture_ok")
}

private final class HadesActiveMarkerObserver: SaveProvider {
    private var enumerations = 0
    private(set) var lookups = 0
    var armed = false
    private(set) var removed = false

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        lookups += 1
        if armed, let marker = declared.first(where: { $0.key.relativePath == "activeProfile" }) {
            enumerations += 1
            if enumerations == 2 {
                // A live marker can disappear after inventory lists it but
                // before the service resolves it again for the advisory read.
                try FileManager.default.removeItem(at: marker.url)
                removed = true
                return declared.map(\.key).filter { $0 != marker.key }
            }
        }
        return declared.map(\.key)
    }
}

func saveWorkspaceMarkerRotation() throws {
    let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
    let key = SaveKey(rootID: "main", relativePath: "Profile12.sav")
    let provider = HadesActiveMarkerObserver()
    let catalog = try HadesCatalog(directory: base.appendingPathComponent("data"))
    let worker = try WorkerSave(dataDirectory: base.appendingPathComponent("marker-rotation-trainer"),
                                codec: HadesSaveResources(catalog: catalog), provider: provider, running: { false })
    let initial = try worker.hades("save_editor_inventory", params: [:])
    precondition(initial["defaultSource"] as? [String: String] == key.identity)
    let sources = initial["sources"] as! [[String: String]]
    precondition(sources.contains { $0["relativePath"] == key.relativePath })

    func refusedOpen(_ params: SaveObject) throws -> WorkerFailure? {
        do {
            _ = try worker.hades("save_editor_open", params: params)
            return nil
        } catch let failure as WorkerFailure { return failure }
    }
    // A future contract or an explicit null is not a request for the default slot. Neither may list files.
    let version = TrainerSaveEditorContract.version
    let lookups = provider.lookups
    let future = try refusedOpen(["contract": version + 1])
    precondition(future?.presentation == "host.saveEditor.unsupportedContract")
    for field in ["source", "target", "snapshotId"] {
        let ambiguous = try refusedOpen(["contract": version, field: NSNull()])
        precondition(ambiguous?.presentation == "hades.saveEditor.error.selectSource")
    }
    precondition(provider.lookups == lookups, "A refused request listed the save files.")

    // A selected slot that disappears is missing. Only an omitted source opens the active slot.
    let vanished = SaveKey(rootID: "main", relativePath: "Profile91.sav")
    let vanishedURL = base.appendingPathComponent("saves/" + vanished.relativePath)
    try FileManager.default.copyItem(at: base.appendingPathComponent("saves/" + key.relativePath), to: vanishedURL)
    let listed = try worker.hades("save_editor_inventory", params: [:])["sources"] as! [[String: String]]
    precondition(listed.contains { $0["relativePath"] == vanished.relativePath })
    try FileManager.default.removeItem(at: vanishedURL)
    let missing = try refusedOpen(["contract": version, "source": vanished.identity])
    precondition(missing?.code == "save_not_found" && missing?.presentation == "hades.saveEditor.error.sourceMissing")
    let active = try worker.hades("save_editor_open", params: ["contract": version])
    precondition((active["source"] as? [String: String])?["relativePath"] == key.relativePath)

    provider.armed = true
    let partial = try worker.hades("save_editor_inventory", params: [:])
    let encoded = try JSONSerialization.data(withJSONObject: partial)
    let wire = try JSONSerialization.jsonObject(with: encoded) as! SaveObject
    precondition(provider.removed, "The advisory marker was not removed between listing and reading.")
    precondition(wire["defaultSource"] is NSNull && wire["sources"] as? [[String: String]] == sources,
                 "Only the advisory default should be lost when its marker rotates.")
    do {
        _ = try worker.hades("save_editor_open", params: [:])
        preconditionFailure("An automatic open guessed a slot after its marker was removed.")
    } catch let failure as WorkerFailure {
        precondition(failure.presentation == "hades.saveEditor.error.selectSource", "\(failure)")
    }
    let opened = try worker.hades("save_editor_open", params: ["source": key.identity])
    let raw = try Data(contentsOf: base.appendingPathComponent("saves/" + key.relativePath))
    precondition(opened["sourceSHA256"] as? String == saveHash(raw))
    precondition(opened["source"] as? [String: String] ==
                 ["kind": "currentFile", "rootId": key.rootID, "relativePath": key.relativePath])
    print("hades_swift_save_workspace_advisory_marker_rotation_ok")
}
