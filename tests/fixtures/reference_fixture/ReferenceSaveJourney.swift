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
}
