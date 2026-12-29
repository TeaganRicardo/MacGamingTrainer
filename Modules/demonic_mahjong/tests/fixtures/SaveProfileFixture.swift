import Foundation

enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[2])
    static let identity = BackendProtocolExpectation(gameID: "demonic_mahjong", hostProtocolVersion: 1, moduleProtocolVersion: 1)
    static let backendVersion = "demonic-mahjong-save-fixture"
    static let gameJSON = "{}"
    static let displayName = "Demonic Mahjong fixture"
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw Failure(description: message) }
}

private func refuses(_ label: String, _ action: () throws -> Void) throws {
    var refused = false
    do { try action() } catch { refused = true }
    try check(refused, label)
}

@main struct Fixture {
    static func main() throws {
        try ProgressionWireFixture.run()
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let home = base.appendingPathComponent("home")
        let storage = base.appendingPathComponent("storage")
        let root = home.appendingPathComponent("Library/Application Support/Steam/userdata")
        let manifest = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        let spec = try JSONDecoder().decode(SaveManagement.self, from: JSONSerialization.data(withJSONObject: manifest["saveManagement"]!))
        let first = SaveKey(rootID: "steam", relativePath: "10001/3444020/remote/Slot0.json")
        let second = SaveKey(rootID: "steam", relativePath: "10001/3444020/remote/Slot1.json")
        let anotherAccount = SaveKey(rootID: "steam", relativePath: "10002/3444020/remote/Slot0.json")
        let wrongName = SaveKey(rootID: "steam", relativePath: "10001/3444020/remote/Slot0backup.json")
        let original = Data(#"{"Version":9,"AccountGameData":{"currency":{"cashTokenCount":9,"pullTokenCount":1,"fragmentCount":4,"lowTokenCount":25,"premiumTokenCount":17},"achievements":[]},"TalentList":[{"Level":2}],"CharacterData":[],"Coin":102,"StatisticsMaxTotalScore":10000000000000000037,"Opaque":"lowTokenCount:25 中文"}"#.utf8)
        let changed = Data(String(decoding: original, as: UTF8.self)
            .replacingOccurrences(of: #""lowTokenCount":25"#, with: #""lowTokenCount":503"#).utf8)
        for key in [first, second, anotherAccount, wrongName] {
            let url = root.appendingPathComponent(key.relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try original.write(to: url)
        }

        let codec = DemonicMahjongSaveCodec()
        try check(codec.encode(codec.decode(original)) == original, "unchanged document preserves bytes")
        for text in [#"{ "Version":9, "AccountGameData": {"currency":{"lowTokenCount":1,"lowTokenCount":2,"premiumTokenCount":3}}}"#,
                     #"{"Version":10,"AccountGameData":{"currency":{"lowTokenCount":1,"premiumTokenCount":3}}}"#,
                     #"{"Version":9,"AccountGameData":{"currency":{"lowTokenCount":true,"premiumTokenCount":3}}}"#] {
            try refuses("malformed/wrong schema accepted") { _ = try codec.decode(Data(text.utf8)) }
        }

        var running = false
        let service = try CoreSaveService(gameID: "demonic_mahjong", spec: spec, dataDirectory: storage,
            home: home, provider: DemonicMahjongSaveProvider(), running: { running })
        let editor = CoreSaveEditor(service: service, codec: codec)
        func call(_ suffix: String, _ params: SaveObject = [:]) throws -> SaveObject {
            try editor.dispatch("save_editor_" + suffix, params: params)
        }
        func identity(_ response: SaveObject) -> SaveObject {
            ["workspaceId": response["workspaceId"]!, "baselineGeneration": response["baselineGeneration"]!]
        }
        func with(_ own: SaveObject, _ additions: SaveObject) -> SaveObject {
            own.merging(additions) { _, value in value }
        }
        func open() throws -> SaveObject {
            identity(try call("open", ["contract": 1, "source": first.identity]))
        }
        func target(_ own: SaveObject, _ key: SaveKey) throws -> SaveObject {
            try call("target", with(own, ["target": key.identity]))
        }
        func stage(_ own: SaveObject, _ id: String, _ amount: Any) throws -> SaveObject {
            try call("stage", with(own, ["entryId": id, "operation": "set", "value": amount]))
        }
        func apply(_ own: SaveObject, _ key: SaveKey) throws -> SaveObject {
            try call("apply", with(own, ["expectedTarget": key.identity]))
        }
        func verify(_ key: SaveKey, _ bytes: Data) throws {
            try check(Data(contentsOf: root.appendingPathComponent(key.relativePath)) == bytes, key.relativePath)
        }

        let inventory = try call("inventory")
        try check((inventory["sources"] as? [SaveObject])?.count == 3, "inventory has only exact physical slot names")
        try check(inventory["defaultSource"] is NSNull, "no guessed active save")
        try refuses("unversioned source selection") { _ = try call("open", ["source": first.identity]) }
        let own = try open()
        let page = try call("query", with(own, ["domain": "progression", "language": "zh-CN"]))
        let rows = page["rows"] as! [SaveObject]
        try check(rows.count == 2 && Set(rows.compactMap { $0["id"] as? String }) == ["merit", "essence"], "two local currency rows only")
        try check(rows.first { $0["id"] as? String == "merit" }?["name"] as? String == "修为", "localized currency label")
        try refuses("retargeted sibling") { _ = try target(own, second) }
        try refuses("retargeted account") { _ = try target(own, anotherAccount) }
        _ = try target(own, first)
        try refuses("paid token mutation") { _ = try stage(own, "cashTokenCount", 100) }
        try refuses("negative profile amount") { _ = try stage(own, "merit", -1) }
        try refuses("boolean as number") { _ = try stage(own, "merit", true) }
        _ = try stage(own, "merit", 503)
        try refuses("apply against wrong owner") { _ = try apply(own, second) }
        _ = try target(own, first)
        running = true
        do { _ = try apply(own, first); throw Failure(description: "running edit succeeded") }
        catch let failure as SaveFailure { try check(failure.code == "save_target_running", "running edit refusal reason") }
        try verify(first, original)
        running = false
        let receipt = try apply(own, first)
        try check(receipt["verified"] as? Bool == true && receipt["runtimeReloaded"] as? Bool == false, "disk-only receipt")
        try verify(first, changed)
        try verify(second, original)
        try verify(anotherAccount, original)
        try verify(wrongName, original)

        let fresh = try open()
        _ = try target(fresh, first)
        _ = try stage(fresh, "essence", 999)
        try original.write(to: root.appendingPathComponent(first.relativePath))
        try refuses("stale same-path baseline") { _ = try apply(fresh, first) }
        try verify(first, original)
        print("demonic_mahjong_profile_save_ok")
    }
}
