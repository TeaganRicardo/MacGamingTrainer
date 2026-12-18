import Foundation

/// Restore exact checkpoints written by old Python without running that oracle.
func exerciseHistoricalReferenceSaves(home: URL, fixture: URL, manifest: URL) throws {
    struct Checkpoint: Decodable { let id: String; let manifestSHA256: String; let memberSHA256: String }
    struct Provenance: Decodable { let pythonApply: Checkpoint; let pythonRestoreOfSwift: Checkpoint }
    struct Manifest: Decodable { let id: String; let saveManagement: SaveManagement }
    let manifestData = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
    let gameID = manifestData.id
    let spec = manifestData.saveManagement
    let original = try Data(contentsOf: fixture.appendingPathComponent("python-pre-apply/files/main/Slot1.json"))
    let updated = try Data(contentsOf: fixture.appendingPathComponent("python-pre-restore/files/main/Slot1.json"))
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
