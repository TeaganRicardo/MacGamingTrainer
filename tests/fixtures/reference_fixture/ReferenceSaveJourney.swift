import Foundation

/// The same codec used by the Reference worker, with a fault only when the
/// actual installed file is read back. Candidate validation still runs normally.
private struct ReadbackFault: SaveEditorCodec {
    private let reference = ReferenceSaveCodec()
    let shouldFail: (Data) throws -> Bool

    var defaultTarget: Bool { reference.defaultTarget }
    func sources(_ files: [SaveFile]) -> [SaveObject] { reference.sources(files) }
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { reference.defaultSource(files) }
    func decode(_ bytes: Data) throws -> ReferenceSaveCodec.Document {
        if try shouldFail(bytes) { throw SaveFailure.restore("Fixture readback failure.") }
        return try reference.decode(bytes)
    }
    func encode(_ document: ReferenceSaveCodec.Document) -> Data { reference.encode(document) }
    func domains(_ document: ReferenceSaveCodec.Document, language: String) -> [SaveObject] {
        reference.domains(document, language: language)
    }
    func rows(_ document: ReferenceSaveCodec.Document, language: String) -> [SaveObject] {
        reference.rows(document, language: language)
    }
    func edit(_ draft: inout ReferenceSaveCodec.Document, entryID: String, operation: String, value: Any?) throws {
        try reference.edit(&draft, entryID: entryID, operation: operation, value: value)
    }
    func validate(_ draft: ReferenceSaveCodec.Document) throws { try reference.validate(draft) }
}

func exerciseReferenceSave(home: URL, manifest: URL, expected: URL) throws {
    struct Manifest: Decodable { let id: String; let saveManagement: SaveManagement }
    let spec = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
    let store = try CoreSaveService(gameID: spec.id, spec: spec.saveManagement,
                                    dataDirectory: home.appendingPathComponent("data"), home: home, running: { true })
    let key = SaveKey(rootID: "main", relativePath: "Slot1.json")
    let slot = try store.live(key)
    let original = try slot.data()
    let updated = try Data(contentsOf: expected)
    let reference = ReferenceSaveCodec()
    let text = String(decoding: original, as: UTF8.self)
    try SaveTransactionJourney.require(reference.encode(reference.decode(original)) == original, "Reference no-op changed bytes")
    for invalid in [
        text.replacingOccurrences(of: #""formatVersion":1"#, with: #""formatVersion":2"#),
        text.replacingOccurrences(of: #""formatVersion":1"#, with: #""formatVersion":true"#),
        text.replacingOccurrences(of: #""gold" : 12"#, with: #""gold":1,"gold":12"#),
    ] {
        do { _ = try reference.decode(Data(invalid.utf8)); fatalError("Accepted invalid Reference input") }
        catch is SaveFailure {}
    }

    var failReadback = false
    var observedInstalledCandidate = false
    let codec = ReadbackFault { bytes in
        if failReadback, bytes == updated, try slot.data() == updated {
            observedInstalledCandidate = true
            return true
        }
        return false
    }
    let editor = CoreSaveEditor(service: store, codec: codec)
    var context = SaveObject()
    func open(_ language: String) throws -> SaveObject {
        let opened = try editor.dispatch("save_editor_open", params: ["language": language])
        context = opened.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
        precondition(opened["target"] as? [String: String] == key.identity)
        return opened
    }
    func request(_ command: String, _ values: SaveObject = [:]) throws -> SaveObject {
        try editor.dispatch("save_editor_" + command, params: context.merging(values) { _, new in new })
    }
    func stage(_ value: Int) throws -> SaveObject {
        try request("stage", ["entryId": "gold", "operation": "set", "value": value])
    }

    _ = try open("zh-CN")
    let page = try request("query", ["domain": "inventory", "language": "zh-CN"])
    let rows = page["rows"] as! [SaveObject]
    precondition(rows.count == 1 && rows[0]["id"] as? String == "gold")
    precondition(rows[0]["name"] as? String == "金币" && rows[0]["value"] as? Int == 12)
    let invalid = try stage(-1)
    let validation = invalid["validationError"] as? SaveObject
    precondition(validation?["presentation"] as? String == "referenceFixture.saveEditor.negativeGold")
    do { _ = try request("apply"); fatalError("Accepted the negative draft") }
    catch let failure as SaveFailure {
        precondition(failure.presentation == "referenceFixture.saveEditor.negativeGold")
    }
    try SaveTransactionJourney.require(slot.data() == original, "Negative draft changed the source")

    _ = try stage(46)
    failReadback = true
    do { _ = try request("apply"); fatalError("Acknowledged an unverified write") }
    catch let failure as SaveFailure { precondition(failure.code == "restore_failed") }
    precondition(observedInstalledCandidate)
    try SaveTransactionJourney.require(slot.data() == original, "Readback failure did not roll back exact bytes")

    failReadback = false
    let opened = try open("en")
    _ = try stage(46)
    let applied = try request("apply")
    precondition(applied["applied"] as? Bool == true && applied["verified"] as? Bool == true)
    precondition(applied["hot"] as? Bool == true && applied["runtimeReloaded"] as? Bool == false)
    precondition(applied["changeCount"] as? Int == 1 && applied["installedSHA256"] as? String == saveHash(updated))
    precondition(applied["baselineGeneration"] as? String != opened["baselineGeneration"] as? String)
    let checkpoint = applied["previousSnapshotId"] as! String
    try SaveTransactionJourney.require(slot.data() == updated, "Reference changed bytes outside the edit")
    try SaveTransactionJourney.require(store.read(key, snapshotID: checkpoint) == original, "Reference checkpoint lost old bytes")
    editor.close()
    let restored = try store.restore(checkpoint, preserve: true)
    precondition(restored["restored"] as? Bool == true && restored["snapshotId"] as? String == checkpoint)
    try SaveTransactionJourney.require(slot.data() == original, "Reference did not restore exact original bytes")
    try exerciseHistoricalReferenceSaves(home: home, gameID: spec.id, spec: spec.saveManagement,
                                         original: original, updated: updated)
}

/// Artifact compatibility is distinct from the real Mac worker/Host handoff.
/// Restore exact checkpoints written by old Python without running that oracle.
private func exerciseHistoricalReferenceSaves(home: URL, gameID: String, spec: SaveManagement,
                                              original: Data, updated: Data) throws {
    struct Checkpoint: Decodable { let id: String; let manifestSHA256: String; let memberSHA256: String }
    struct Provenance: Decodable { let pythonApply: Checkpoint; let pythonRestoreOfSwift: Checkpoint }
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("historical_reference_save")
    let archived = try JSONDecoder().decode(Provenance.self, from: Data(contentsOf: fixture.appendingPathComponent("provenance.json")))
    let cases = [
        ("python-pre-apply", archived.pythonApply, updated, original, 46, 12),
        ("python-pre-restore", archived.pythonRestoreOfSwift, original, updated, 12, 46),
    ]
    let key = SaveKey(rootID: "main", relativePath: "Slot1.json")
    for (name, checkpoint, initial, restored, initialGold, restoredGold) in cases {
        let isolated = home.appendingPathComponent(name)
        let store = try CoreSaveService(gameID: gameID, spec: spec,
            dataDirectory: isolated.appendingPathComponent("data"), home: isolated, running: { false })
        let slot = try store.live(key)
        let files = FileManager.default
        try files.createDirectory(at: slot.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try initial.write(to: slot.url)
        try files.createDirectory(at: store.snapshots, withIntermediateDirectories: true)
        let directory = store.snapshots.appendingPathComponent(checkpoint.id)
        try files.copyItem(at: fixture.appendingPathComponent(name), to: directory)

        let metadata = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        precondition(saveHash(metadata) == checkpoint.manifestSHA256 && saveHash(restored) == checkpoint.memberSHA256)
        try SaveTransactionJourney.require(store.read(key, snapshotID: checkpoint.id) == restored, "Historical member did not verify")
        let editor = CoreSaveEditor(service: store, codec: ReferenceSaveCodec())
        func open(_ actual: Data, gold: Int) throws -> SaveObject {
            let opened = try editor.dispatch("save_editor_open", params: ["source": key.identity])
            precondition(opened["sourceSHA256"] as? String == saveHash(actual))
            precondition(opened["recoveryPath"] is NSNull && opened["recoveryUnresolved"] as? Bool == false)
            let context = opened.filter { $0.key == "workspaceId" || $0.key == "baselineGeneration" }
            let page = try editor.dispatch("save_editor_query", params: context.merging(["domain": "inventory"]) { _, new in new })
            let goldRow: SaveObject = [
                "id": "gold", "baselineGeneration": context["baselineGeneration"]!, "domain": "inventory",
                "name": "Gold", "englishName": "Gold", "group": "Currency", "groupId": "currency",
                "owner": "Player", "ownerId": "player", "valueType": "integer", "value": gold, "displayValue": String(gold),
                "editable": true, "operations": ["set"], "choices": [SaveObject](), "constraints": NSNull(),
                "warning": NSNull(), "hasChildren": false,
            ]
            let rows = page["rows"] as! [SaveObject]
            // Compare the entire JSON response, without Foundation's platform-dependent collection bridging.
            let actualRows = try JSONSerialization.data(withJSONObject: rows, options: .sortedKeys)
            let expectedRows = try JSONSerialization.data(withJSONObject: [goldRow], options: .sortedKeys)
            try SaveTransactionJourney.require(actualRows == expectedRows,
                "\(name): historical Gold row mismatch: \(String(decoding: actualRows, as: UTF8.self))")
            try SaveTransactionJourney.require(slot.data() == actual, "Historical query changed bytes")
            return context
        }

        _ = try open(initial, gold: initialGold)
        let result = try store.manage("core.save.restore", params: ["snapshotId": checkpoint.id])
        let receipt = result["operation"] as! SaveObject
        let previous = receipt["previousSnapshotId"] as! String
        precondition(receipt["restored"] as? Bool == true && receipt["snapshotId"] as? String == checkpoint.id)
        precondition((result["snapshots"] as? [SaveObject])?.count == 2)
        try SaveTransactionJourney.require(slot.data() == restored, "Historical restore changed bytes")
        try SaveTransactionJourney.require(store.read(key, snapshotID: previous) == initial, "Historical restore lost the replaced file")

        editor.close()
        let context = try open(restored, gold: restoredGold)
        let stage = context.merging(["entryId": "gold", "operation": "set", "value": initialGold]) { _, new in new }
        let reviewed = try editor.dispatch("save_editor_stage", params: stage)
        precondition(reviewed["count"] as? Int == 1)
        try SaveTransactionJourney.require(slot.data() == restored, "Staging a historical slot wrote to disk")
        let applied = try editor.dispatch("save_editor_apply", params: context)
        precondition(applied["verified"] as? Bool == true && applied["changeCount"] as? Int == 1)
        precondition(applied["runtimeReloaded"] as? Bool == false && applied["installedSHA256"] as? String == saveHash(initial))
        precondition(applied["baselineGeneration"] as? String != context["baselineGeneration"] as? String)
        try SaveTransactionJourney.require(slot.data() == initial, "Swift edit lost historical bytes")
        do { _ = try editor.dispatch("save_editor_stage", params: stage); fatalError("Accepted the retired generation") }
        catch let failure as SaveFailure {
            precondition(failure.code == "stale_baseline" && failure.presentation == "host.saveEditor.staleBaseline")
        }
        editor.close()
        let text = String(decoding: initial, as: UTF8.self)
        for invalid in [
            Data("{".utf8),
            Data(text.replacingOccurrences(of: #""formatVersion":1"#, with: #""formatVersion":2"#).utf8),
            Data(text.replacingOccurrences(of: #""gold" :"#, with: #""gold":0,"gold" :"#).utf8),
        ] {
            try invalid.write(to: slot.url)
            do { _ = try editor.dispatch("save_editor_open", params: ["source": key.identity]); fatalError("Opened invalid historical bytes") }
            catch let failure as SaveFailure {
                precondition(failure.code == "invalid_request" && failure.presentation == "host.backend.error.invalidRequest")
            }
            try SaveTransactionJourney.require(slot.data() == invalid, "Refusing an invalid historical slot changed it")
        }
    }
}
