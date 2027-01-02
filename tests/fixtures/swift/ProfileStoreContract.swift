import Foundation

/// Shared persisted-envelope properties. Pack tests retain their payload migrations,
/// localized Worker errors and emitted settings/shortcut receipts.
func checkProfileStoreContract(_ root: URL) throws {
    typealias Fields = [String: Any]
    let fm = FileManager.default
    func verify(_ condition: Bool, _ label: String) { precondition(condition, label) }
    func expectRefusal(_ label: String, _ run: () throws -> Void) {
        do { try run(); preconditionFailure("Unexpected profile acceptance: \(label)") }
        catch {}
    }
    func encoded(_ fields: Fields) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }
    let payload: Fields = ["count": 7]
    let direct = ProfileStore(root: root.appendingPathComponent("direct"), versions: 1...3,
        payloadKey: "features", gameID: "sample", requireSupportedVersionForEdit: true) { fields, _ in
        guard fields.keys == payload.keys, BackendFiles.integer(fields["count"]) != nil else {
            throw BackendStorageError.invalidPayload
        }
        return fields
    }
    try fm.createDirectory(at: direct.root, withIntermediateDirectories: true)
    func envelope(_ name: String) -> Fields {
        ["name": name, "schemaVersion": 1, "gameID": "sample",
         "features": payload, "updatedAt": "2026-01-01"]
    }
    func retained(_ path: URL, _ bytes: Data) throws { verify(try Data(contentsOf: path) == bytes, path.lastPathComponent) }

    // Approval is byte-conditional, independent of the displayed clock and of
    // whether an unreadable file was omitted from the ordinary list.
    func revision(_ name: String) throws -> String {
        try direct.list(includeRevision: true).first { ($0["name"] as? String) == name }!["revision"] as! String
    }
    let guarded = "Conditional", guardedPath = direct.path(guarded)
    let oldBytes = try encoded(envelope(guarded))
    try oldBytes.write(to: guardedPath)
    let oldRevision = try revision(guarded)
    verify(try direct.list().allSatisfy { $0["revision"] == nil }, "legacy inventory gained revision metadata")
    let changed = envelope(guarded).merging(["features": ["count": 8]]) { _, new in new }
    let changedBytes = try encoded(changed)
    try changedBytes.write(to: guardedPath)
    let changedRevision = try revision(guarded)
    verify(oldRevision != changedRevision, "same timestamp different file revision")
    expectRefusal("new name is now taken") {
        _ = try direct.save(guarded, payload: payload, expectedRevision: BackendProfileRevision.absent)
    }
    expectRefusal("stale replacement") {
        _ = try direct.save(guarded, payload: payload, expectedRevision: oldRevision)
    }
    expectRefusal("stale deletion") {
        _ = try direct.delete(guarded, expectedRevision: oldRevision)
    }
    try retained(guardedPath, changedBytes)
    _ = try direct.save(guarded, payload: payload, expectedRevision: changedRevision)
    let savedRevision = try revision(guarded)
    _ = try direct.delete(guarded, expectedRevision: savedRevision)
    expectRefusal("approved replacement disappeared") {
        _ = try direct.save(guarded, payload: payload, expectedRevision: savedRevision)
    }
    verify(!fm.fileExists(atPath: guardedPath.path), "a stale replacement recreated a missing file")
    _ = try direct.save(guarded, payload: payload, expectedRevision: BackendProfileRevision.absent)
    verify(fm.fileExists(atPath: guardedPath.path), "new name not written")
    _ = try direct.delete(guarded, expectedRevision: revision(guarded))

    let hidden = direct.path("Hidden")
    let hiddenBytes = Data("not an inventory row".utf8)
    try hiddenBytes.write(to: hidden)
    verify(try !direct.list().contains { $0["name"] as? String == "Hidden" }, "malformed row not omitted")
    expectRefusal("unlisted file still occupies the name") {
        _ = try direct.save("Hidden", payload: payload, expectedRevision: BackendProfileRevision.absent)
    }
    try retained(hidden, hiddenBytes)
    try fm.removeItem(at: hidden)

    let futureName = "Conditional Future", futurePath = direct.path(futureName)
    let futureID = futurePath.deletingPathExtension().lastPathComponent
    try Data(#"{"schemaVersion":9,"name":"Conditional Future","opaque":1}"#.utf8).write(to: futurePath)
    let oldFutureRevision = try revision(futureName)
    let changedFuture = Data(#"{"schemaVersion":9,"name":"Conditional Future","opaque":2}"#.utf8)
    try changedFuture.write(to: futurePath)
    expectRefusal("stale opaque deletion") {
        _ = try direct.manageNewer(action: "delete", identifier: futureID, expectedRevision: oldFutureRevision)
    }
    try retained(futurePath, changedFuture)
    _ = try direct.manageNewer(action: "delete", identifier: futureID, expectedRevision: revision(futureName))
    verify(!fm.fileExists(atPath: futurePath.path), "approved opaque delete did not run")

    // The ordinary envelope, opaque newer versions and exact raw-copy semantics.
    let futureNumbers = ["9", "9223372036854775808", "18446744073709551617", String(repeating: "9", count: 350)]
    for (index, version) in futureNumbers.enumerated() {
        let name = "Future \(index)"
        let path = direct.path(name), id = path.deletingPathExtension().lastPathComponent
        let raw = Data("{\"name\":\"\(name)\",\"schemaVersion\":\(version),\"opaque\":{\"name\":\"nested\",\"n\":590295810358705651712}}\r\n".utf8)
        try raw.write(to: path)
        let row = try direct.list().first { $0["id"] as? String == id }
        verify(row?["newerSchemaVersion"] as? String == version, "wide future version")
        expectRefusal(name) { _ = try direct.load(name) }
        expectRefusal(name) { _ = try direct.save(name, payload: payload) }
        expectRefusal(name) { _ = try direct.delete(name) }
        let result = try direct.manageNewer(action: "export", identifier: id)
        verify(result["profileBytes"] as? String == raw.base64EncodedString(), "exact opaque export")
        _ = try direct.manageNewer(action: "copy", identifier: id, name: "Copy")
        let copied = direct.path("Copy")
        try retained(copied, Data(String(decoding: raw, as: UTF8.self).replacingOccurrences(of: "\"name\":\"\(name)\"", with: "\"name\":\"Copy\"").utf8))
        expectRefusal("duplicate copy") { _ = try direct.manageNewer(action: "copy", identifier: id, name: "Copy") }
        _ = try direct.manageNewer(action: "delete", identifier: copied.deletingPathExtension().lastPathComponent)
        verify(!fm.fileExists(atPath: copied.path), "explicit opaque deletion")
        try retained(path, raw)
        try fm.removeItem(at: path)
    }
    expectRefusal("invalid opaque ID") { _ = try direct.manageNewer(action: "export", identifier: "../bad") }

    // The outer profile and its settings are current. A newer shortcut layout
    // is an independent opaque section, including numbers this Worker cannot read.
    for version in ["42", String(repeating: "9", count: 350)] {
        let name = "Newer shortcuts", url = direct.path(name)
        let layout = #"{"other":{"n":1e400, "label":"a } , b"}, "_layoutVersion":\#(version)}"#
        var original = try encoded(envelope(name))
        original.removeLast()
        original += Data(",\"shortcuts\":\(layout)}\n".utf8)
        try original.write(to: url)
        let row = try direct.list().first { $0["name"] as? String == name }
        verify(row != nil, "unreadable future shortcut layout hid the settings")
        let loaded = try direct.load(name)
        let shortcuts = loaded["shortcuts"] as? Fields
        verify(BackendFiles.integer((loaded["features"] as? Fields)?["count"]) == 7, "readable profile settings")
        if let value = Int(version) {
            verify(BackendFiles.integer(shortcuts?["_layoutVersion"]) == value, "future shortcut marker")
        } else {
            verify(shortcuts?["_layoutVersion"] is NSNull, "oversized marker must protect the Host layout")
        }
        try retained(url, original)
        _ = try direct.save(name, payload: ["count": 8], shortcuts: ["_layoutVersion": 1], repairingCorruptJSON: true)
        verify(try Data(contentsOf: url).range(of: Data(layout.utf8)) != nil, "future shortcuts changed on save")
        verify(try BackendFiles.integer((direct.load(name)["features"] as? Fields)?["count"]) == 8, "profile update lost")
        try fm.removeItem(at: url)
    }

    // Only a missing final terminator of a uniquely owned, current-compatible
    // envelope with no opaque future shortcut fields is repairable.
    func truncated(_ fields: Fields, length: Int? = nil) throws -> Data {
        let prefix = try encoded(fields).dropLast()
        return Data(prefix) + Data(repeating: 32, count: (length ?? prefix.count) - prefix.count)
    }
    func merged(_ name: String, _ extra: Fields) -> Fields { envelope(name).merging(extra) { _, new in new } }
    let repair = direct.path("Repair")
    let original = try truncated(merged("Repair", ["shortcuts": ["_layoutVersion": 2]]), length: 64 * 1024)
    try original.write(to: repair)
    let deep = try encoded(envelope("Deep")).dropLast() + Data((",\"extra\":" + String(repeating: "[", count: 1024) + "0" + String(repeating: "]", count: 1024) + "}").utf8)
    let protected: [String: Data] = try [
        "DuplicateMarker": truncated(envelope("DuplicateMarker")) + Data(#","shortcuts":{"_layoutVersion":1,"_layoutVersion":42,"n":1e400}}"#.utf8),
        "BadSetting": Data(#"{"schemaVersion":1,"name":"BadSetting","gameID":"sample","updatedAt":"now","features":{"count":1e400},"shortcuts":{"_layoutVersion":42}}"#.utf8),
        "BadLayout": truncated(envelope("BadLayout")) + Data(#","shortcuts":{"_layoutVersion":42.0,"n":1e400}}"#.utf8),
        "CurrentLayout": truncated(envelope("CurrentLayout")) + Data(#","shortcuts":{"_layoutVersion":1,"n":1e400}}"#.utf8),
        "Deep": Data(deep),
        "TooWide": truncated(envelope("TooWide"), length: 64 * 1024 + 1),
        "EarlyEOF": Data("{\"name\":\"EarlyEOF\",\"features\":{".utf8),
        "WrongGame": encoded(merged("WrongGame", ["gameID": "other"])),
        "UnknownVersionType": encoded(merged("UnknownVersionType", ["schemaVersion": "1"])),
        "UnknownField": encoded(merged("UnknownField", ["futureMetadata": ["keep": true]])),
        "WideEnvelope": truncated(merged("WideEnvelope", Dictionary(uniqueKeysWithValues: (0..<4096).map { ("k\($0)", 0) }))),
        "WrongName": truncated(envelope("Other")),
        "FutureMissingBrace": truncated(merged("FutureMissingBrace", ["schemaVersion": 9])),
        "FutureShortcuts": truncated(merged("FutureShortcuts", ["shortcuts": ["_layoutVersion": 9]])),
        "DuplicateSchema": Data("{\"schemaVersion\":1,".utf8) + truncated(envelope("DuplicateSchema")).dropFirst(),
        "FutureWideNumber": Data(("{\"schemaVersion\":" + String(repeating: "9", count: 350) + ",\"name\":\"FutureWideNumber\"}").utf8),
    ]
    for (name, bytes) in protected {
        let path = direct.path(name)
        try bytes.write(to: path)
        expectRefusal(name) { _ = try direct.save(name, payload: payload, shortcuts: ["_layoutVersion": 2], repairingCorruptJSON: true) }
        try retained(path, bytes)
    }
    let unreadable = direct.path("Unreadable")
    try fm.createDirectory(at: unreadable, withIntermediateDirectories: true)
    try Data("owned".utf8).write(to: unreadable.appendingPathComponent("file"))
    expectRefusal("directory conflict") { _ = try direct.save("Unreadable", payload: payload, shortcuts: nil, repairingCorruptJSON: true) }
    try retained(unreadable.appendingPathComponent("file"), Data("owned".utf8))
    expectRefusal("ordinary load") { _ = try direct.load("Repair") }
    expectRefusal("ordinary delete") { _ = try direct.delete("Repair") }
    try retained(repair, original)
    let stored = try direct.save("Repair", payload: payload, shortcuts: ["_layoutVersion": 2], repairingCorruptJSON: true)
    let backup = stored.recovery!
    try retained(backup, original)
    verify((try fm.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "private repair backup")
    verify(try BackendFiles.integer((direct.load("Repair")["features"] as? Fields)?["count"]) == 7, "exact repaired payload")
    verify(try direct.save("Repair", payload: payload, shortcuts: nil, repairingCorruptJSON: true).recovery == nil, "no second repair")
    verify(try fm.contentsOfDirectory(atPath: direct.root.path).filter { $0.contains(".corrupt-") } == [backup.lastPathComponent], "only known repair copied")
    for (name, bytes) in protected { try retained(direct.path(name), bytes) }

    // A future embedded payload is opaque inside every supported historical
    // outer envelope before the game-specific migration may run.
    enum Future: Error, Equatable { case field(String, String) }
    let nested = ProfileStore(root: root.appendingPathComponent("nested"), versions: 3...7,
        payloadKey: "desired", slugLength: 24, payloadVersion: ("desiredSchemaVersion", 16),
        quarantineCorrupt: true, futureError: { Future.field($0, $1) },
        migrate: { _, _ in preconditionFailure("future payload reached migration") },
        normalize: { fields, _ in fields })
    try fm.createDirectory(at: nested.root, withIntermediateDirectories: true)
    for outer in 3...7 {
        let name = "Nested \(outer)", path = nested.path(name)
        let bytes = try encoded(["name": name, "updatedAt": "2026-01-01", "schemaVersion": outer,
                                 "desiredSchemaVersion": 17, "desired": ["future": true]]) + Data("\r\n".utf8)
        try bytes.write(to: path)
        let row = try nested.list().first { $0["name"] as? String == name }
        verify(row?["newerPayloadVersion"] as? String == "17" && row?["newerSchemaVersion"] == nil, "nested future listing")
        for action in [{ _ = try nested.load(name) }, { _ = try nested.save(name, payload: payload) }, { _ = try nested.delete(name) }] {
            do { try action(); preconditionFailure("future nested payload changed") }
            catch { verify(error as? Future == .field("newerPayloadVersion", "17"), "typed nested refusal") }
            try retained(path, bytes)
        }
    }
    // Reading an opaque document cannot depend on representing a number
    // in a field this Worker does not understand.
    let settings = VersionedDocumentStore(path: root.appendingPathComponent("settings.json"),
                                          versions: 1...3, quarantineCorrupt: true)
    let foreign = Data("{\"schemaVersion\":4,\"opaque\":1e400}".utf8)
    try foreign.write(to: settings.path)
    expectRefusal("future load") { _ = try settings.load() }
    expectRefusal("future save") { try settings.save([:]) }
    try retained(settings.path, foreign)
    // Only a newer header permits an opaque read. Never expose placeholders
    // for the current payload or interpret malformed versions as numbers.
    for version in ["3", "true", "\"4\"", "4.0"] {
        let data = Data("{\"schemaVersion\":\(version),\"opaque\":1e400}".utf8)
        expectRefusal("malformed settings") { _ = try BackendFiles.versionedJSON(data, through: 3) }
    }

    for (key, version) in [("newerSchemaVersion", "8"), ("newerPayloadVersion", "17")] {
        let name = "Opaque \(version)", url = nested.path(name), id = url.deletingPathExtension().lastPathComponent
        let fields = key == "newerSchemaVersion" ? "\"schemaVersion\":8" : "\"schemaVersion\":7,\"desiredSchemaVersion\":17"
        let bytes = Data("{\"name\":\"\(name)\",\(fields),\"opaque\":[1e400]}\n".utf8)
        try bytes.write(to: url)
        let row = try nested.list().first { $0["name"] as? String == name }
        verify(row?[key] as? String == version, "opaque future version")
        let result = try nested.manageNewer(action: "export", identifier: id)
        verify(result["profileBytes"] as? String == bytes.base64EncodedString(), "opaque contents changed")
        expectRefusal(name) { _ = try nested.delete(name) }
        try retained(url, bytes)
    }
    verify(try fm.contentsOfDirectory(atPath: nested.root.path).allSatisfy { !$0.contains(".corrupt-") }, "future payload never quarantined")
}
