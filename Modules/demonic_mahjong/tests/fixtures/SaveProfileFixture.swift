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
        try InventoryWireFixture.run()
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
        let roleA = #"{"CharacterID":101,"level":1,"activeSkillLevel":1,"passiveSkillLevel":1,"relicPoolEnable":false,"exclusiveRelicPoolEnable":false,"highestDifficulty":0,"skinID":-1}"#
        let roleB = #"{"CharacterID":202,"level":4,"activeSkillLevel":2,"passiveSkillLevel":2,"relicPoolEnable":true,"exclusiveRelicPoolEnable":false,"highestDifficulty":3,"skinID":-1}"#
        let roleAUp = #"{"CharacterID":101,"level":7,"activeSkillLevel":2,"passiveSkillLevel":3,"relicPoolEnable":true,"exclusiveRelicPoolEnable":true,"highestDifficulty":0,"skinID":-1}"#
        let originalText = #"{"Version":9,"AccountGameData":{"currency":{"cashTokenCount":9,"pullTokenCount":1,"fragmentCount":4,"lowTokenCount":25,"premiumTokenCount":17},"achievements":{"ownedRoleSet":[\#(roleA),\#(roleB)],"unlockedFanXinSet":[]}},"TalentList":[{"Level":2}],"CharacterData":[],"Coin":102,"StatisticsMaxTotalScore":10000000000000000037,"Opaque":"lowTokenCount:25 中文"}"#
        let original = Data(originalText.utf8)
        let changedText = originalText.replacingOccurrences(of: #""lowTokenCount":25"#, with: #""lowTokenCount":503"#)
        let changed = Data(changedText.utf8)
        for key in [first, second, anotherAccount, wrongName] {
            let url = root.appendingPathComponent(key.relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try original.write(to: url)
        }

        let evidence = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("evidence/0.2.75-26865333")
        let catalog = try JSONDecoder().decode(DemonicMahjongSavedInventory.Catalog.self,
            from: Data(contentsOf: evidence.appendingPathComponent("saved_inventory_catalog.json")))
        let names = try JSONDecoder().decode(DemonicMahjongInventory.NameTerms.self,
            from: Data(contentsOf: evidence.appendingPathComponent("item_name_terms.json")))
        let codec = DemonicMahjongSaveCodec(catalog: catalog, itemNames: names)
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

        let taken = try service.backup().manifest
        let chinese = (taken["localizedPresentation"] as? SaveObject)?["zh-CN"] as? SaveObject
        try check(taken["namingWarning"] as? String == "" && (taken["files"] as? [Any])?.count == 3
                  && taken["nameDetails"] as? [String] == ["Slot0: Merit 25, Essence 17", "Slot1: Merit 25, Essence 17", "Slot0: Merit 25, Essence 17"]
                  && (chinese?["details"] as? [String])?.first == "Slot0：修为 25，精魄 17", "a backup says what its slots hold: \(taken)")
        let many = saveDescription(createdAt: "2027-01-02T09:18:00") { _ in (1...6).map(String.init) }
        try check(many?["nameDetails"] as? [String] == ["1", "2", "3", "+3"] && many?["defaultName"] as? String == "2027-01-02 09:18",
                  "a backup shows four lines at most")
        try check(saveDescription(createdAt: "2027-01-02T09:18:00") { _ in [] } == nil, "a backup without readable saves keeps its time")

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
        try refuses("outside Int32 representation") { _ = try stage(own, "merit", Int64(Int32.max) + 1) }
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
        let essenceReceipt = try apply(fresh, first)
        try check(essenceReceipt["verified"] as? Bool == true, "second currency persisted")
        let bothText = changedText.replacingOccurrences(of: #""premiumTokenCount":17"#, with: #""premiumTokenCount":999"#)
        let both = Data(bothText.utf8)
        try verify(first, both)
        try verify(second, original)
        try verify(anotherAccount, original)

        let roleWorkspace = try open()
        _ = try target(roleWorkspace, first)
        let rolePage = try call("query", with(roleWorkspace, ["domain": "characters", "language": "zh-CN"]))
        let roleRows = rolePage["rows"] as! [SaveObject]
        try check(roleRows.count == 6 && Set(roleRows.compactMap { $0["ownerId"] as? String }) == ["role:101", "role:202"],
                  "only exact persisted owned roles")
        try refuses("unknown role cannot be created") { _ = try stage(roleWorkspace, "role:999:level", 7) }
        try refuses("character cap exceeded") { _ = try stage(roleWorkspace, "role:101:level", 8) }
        try refuses("skill cap exceeded") { _ = try stage(roleWorkspace, "role:101:activeSkillLevel", 4) }
        let levelReview = try stage(roleWorkspace, "role:101:level", 7)
        try check(levelReview["effectCount"] as? Int == 4, "level skip reviews all four milestones")
        let overrideReview = try stage(roleWorkspace, "role:101:activeSkillLevel", 2)
        try check(overrideReview["effectCount"] as? Int == 3 && overrideReview["count"] as? Int == 2,
                  "explicit independent skill overrides level milestone without hidden duplicate effect")
        let roleReceipt = try apply(roleWorkspace, first)
        try check(roleReceipt["verified"] as? Bool == true && roleReceipt["runtimeReloaded"] as? Bool == false, "role disk receipt")
        let up = Data(bothText.replacingOccurrences(of: roleA, with: roleAUp).utf8)
        try verify(first, up)
        try verify(second, original)
        try verify(anotherAccount, original)
        let lower = try open()
        _ = try target(lower, first)
        _ = try stage(lower, "role:101:level", 1)
        _ = try apply(lower, first)
        try verify(first, both)
        let duplicate = Data(originalText.replacingOccurrences(of: roleB, with: roleA).utf8)
        let duplicateDocument = try codec.decode(duplicate)
        try check(codec.rows(duplicateDocument, language: "en").count == 2, "ambiguous role IDs never disable separate currencies")

        let talentA = #"{"type":200,"Level":1,"tokenCost":200,"needShowUnlock":true}"#
        let talentB = #"{"type":500,"Level":1,"tokenCost":0,"needShowUnlock":false}"#
        let talentC = #"{"type":240,"Level":1,"tokenCost":12,"needShowUnlock":false}"#
        let talentText = bothText.replacingOccurrences(of: #"{"Level":2}"#, with: #"\#(talentA),\#(talentB),\#(talentC)"#)
        try Data(talentText.utf8).write(to: root.appendingPathComponent(first.relativePath))
        let talents = try open()
        _ = try target(talents, first)
        let talentPage = try call("query", with(talents, ["domain": "talents", "language": "zh-CN"]))
        let talentRows = talentPage["rows"] as! [SaveObject]
        try check(talentRows.count == 1 && talentRows[0]["id"] as? String == "talent:200:level", "only ordinary consistent talent rows")
        try check(talentRows[0]["owner"] as? String == "初始金币", "installed talent display name")
        try refuses("special exchange is not ordinary talent") { _ = try stage(talents, "talent:500:level", 1) }
        try refuses("talent native max exceeded") { _ = try stage(talents, "talent:200:level", 5) }
        let talentReview = try stage(talents, "talent:200:level", 4)
        try check(talentReview["effectCount"] as? Int == 1, "cumulative token cost reviewed")
        let talentReceipt = try apply(talents, first)
        try check(talentReceipt["verified"] as? Bool == true && talentReceipt["runtimeReloaded"] as? Bool == false, "talent disk receipt")
        let talentUp = #"{"type":200,"Level":4,"tokenCost":3100,"needShowUnlock":true}"#
        try verify(first, Data(talentText.replacingOccurrences(of: talentA, with: talentUp).utf8))
        try verify(second, original)
        let talentLower = try open()
        _ = try target(talentLower, first)
        _ = try stage(talentLower, "talent:200:level", 1)
        _ = try apply(talentLower, first)
        try verify(first, Data(talentText.utf8))

        let runInventory = #""MapHasUncompletedGame":true,"LingYongSlotNum":5,"XiaoChouRepositorySlot":2,"OfferingSlot":3,"XiaoChouSlotNeedRemove":null,"OfferingSlotNeedRemove":null,"AllXcp":[1,2,10001],"AllXcpRepository":[3,10002],"AllOffering":[{"OfferingID":21,"Level":0},{"OfferingID":21,"Level":1},{"OfferingID":38,"Level":0}],"Coin":102"#
        let runText = originalText.replacingOccurrences(of: #""Coin":102"#, with: runInventory)
        let runBytes = Data(runText.utf8)
        try runBytes.write(to: root.appendingPathComponent(first.relativePath))
        let run = try open()
        _ = try target(run, first)
        let inventoryPage = try call("query", with(run, ["domain": "runInventory", "language": "zh-CN"]))
        let inventoryRows = inventoryPage["rows"] as! [SaveObject]
        let byID = Dictionary(uniqueKeysWithValues: inventoryRows.map { ($0["id"] as! String, $0) })
        try check(byID.count == 5 && byID["offering:0:21:level"]?["value"] as? Int == 1 &&
                  byID["offering:1:21:level"]?["value"] as? Int == 2 &&
                  byID["offering:2:38:level"] == nil, "physical tribute rows use exact one-based presentation")
        let spiritBounds = byID["runCapacity:spiritSlots"]?["constraints"] as? SaveObject
        try check(spiritBounds?["min"] as? Int == 2 && spiritBounds?["max"] as? Int == 8,
                  "actual config cap and exact normal-figurine occupancy predicate")
        try refuses("capacity below actual normal inventory") { _ = try stage(run, "runCapacity:spiritSlots", 1) }
        try refuses("capacity above actual asset cap") { _ = try stage(run, "runCapacity:spiritSlots", 9) }
        try refuses("invalid tribute array index") { _ = try stage(run, "offering:0:21:level", 3) }
        try refuses("other physical tribute") { _ = try stage(run, "offering:0:22:level", 2) }
        _ = try stage(run, "runCapacity:spiritSlots", 8)
        _ = try stage(run, "offering:0:21:level", 2)
        let runReceipt = try apply(run, first)
        try check(runReceipt["verified"] as? Bool == true && runReceipt["runtimeReloaded"] as? Bool == false,
                  "exact stopped run disk receipt")
        let runChanged = runText.replacingOccurrences(of: #""LingYongSlotNum":5"#, with: #""LingYongSlotNum":8"#)
            .replacingOccurrences(of: #"{"OfferingID":21,"Level":0}"#, with: #"{"OfferingID":21,"Level":1}"#)
        try verify(first, Data(runChanged.utf8))
        try verify(second, original)
        try verify(anotherAccount, original)
        let pending = try codec.decode(Data(runText.replacingOccurrences(of: #""XiaoChouSlotNeedRemove":null"#,
            with: #""XiaoChouSlotNeedRemove":1"#).utf8))
        try check(!codec.rows(pending, language: "en").contains { $0["id"] as? String == "runCapacity:spiritSlots" },
                  "pending native removal is separate from capacity edit")
        let inactive = try codec.decode(Data(runText.replacingOccurrences(of: #""MapHasUncompletedGame":true"#,
            with: #""MapHasUncompletedGame":false"#).utf8))
        try check(!codec.rows(inactive, language: "en").contains { $0["domain"] as? String == "runInventory" },
                  "inactive run has no saved inventory authority")

        let stale = try open()
        _ = try target(stale, first)
        _ = try stage(stale, "role:101:level", 3)
        try original.write(to: root.appendingPathComponent(first.relativePath))
        try refuses("stale same-path baseline") { _ = try apply(stale, first) }
        try verify(first, original)

        // Verify v2 -> v3 journal migration and post-ACK settled/settledRefusal retention.
        let lifetime = ProcessLifetime(pid: 4242, identity: "1735500000.123456:demonic-mahjong")
        let journalURL = storage.appendingPathComponent("runtime-recovery.json")
        let legacyKey = OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 7,
                                               requestID: "req-v2", proofContext: Data("ctx".utf8))!
        let legacyJournal = RuntimeRecoveryJournal(
            path: journalURL,
            codec: JournalFormat.availableReceipts(version: 2, previous: .receipts(version: 1))
        )
        let legacyReq = try legacyJournal.begin(lifetime, method: "set_game_speed", requestID: "req-v2", receiptKey: legacyKey)
        try check(try legacyJournal.finish(legacyReq, outcome: .unconfirmed, expectedOutcome: .unknown), "v2 unconfirmed persisted")
        let currentJournal = RuntimeRecoveryJournal(path: journalURL, codec: DemonicMahjongRecoveryJournal.format)
        try check(try currentJournal.unconfirmed(in: lifetime).map(\.requestID) == ["req-v2"], "v3 reads v2 unconfirmed evidence")

        let refusalKey = OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 8,
                                                requestID: "req-refused", proofContext: Data("ctx".utf8))!
        let refusalReq = try currentJournal.begin(lifetime, method: "set_map_economy", requestID: "req-refused", receiptKey: refusalKey)
        try check(try currentJournal.finish(refusalReq, outcome: nil, expectedOutcome: .unknown), "v3 cleanup before settle test")
        let settledKey = OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 10,
                                                requestID: "req-settled", proofContext: Data("ctx".utf8))!
        let session = RuntimeTargetSession<Int, Int>(journal: currentJournal, desired: 0)
        let binding = try session.bind(BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable("/tmp/DemonicMahjong")))
        try session.observe(1, for: binding, verifiedReady: true)
        let refusedTx = try session.beginOnline(binding, method: "set_map_economy", requestID: "req-refused-2",
            receiptKey: OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 9,
                                               requestID: "req-refused-2", proofContext: Data("ctx".utf8))!)
        try session.withdrawOnline(refusedTx, for: binding)
        let refusedRow = try currentJournal.ownedMailboxRow(lifetime, requestID: "req-refused-2")
        try check(refusedRow?.outcome == .settledRefusal && (try currentJournal.matchesTerminal(lifetime, expected: refusedRow!)),
                  "v3 retains exact settledRefusal proof")
        let settledTx = try session.beginOnline(binding, method: "set_game_speed", requestID: "req-settled", receiptKey: settledKey)
        try session.settleOnline(settledTx, for: binding, receipt: .confirmed(["requested": 150, "actual": 150])) {}
        let settledRow = try currentJournal.ownedMailboxRow(lifetime, requestID: "req-settled")
        try check(settledRow?.outcome == .settled && (try currentJournal.matchesTerminal(lifetime, expected: settledRow!)),
                  "v3 retains exact settled proof and replaces prior history")
        try check(try currentJournal.ownedMailboxRow(lifetime, requestID: "req-refused-2") == nil,
                  "next distinct keyed request replaces previous historical entry")
        print("demonic_mahjong_profile_save_ok")
    }
}
